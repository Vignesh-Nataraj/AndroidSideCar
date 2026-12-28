package dev.androidsidecar.viewer

import android.app.Activity
import android.app.AlertDialog
import android.graphics.Color
import android.graphics.Bitmap
import android.graphics.Rect
import android.graphics.RenderEffect
import android.graphics.Shader
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.view.PixelCopy
import android.view.inputmethod.InputMethodManager
import android.widget.LinearLayout
import android.widget.ImageView
import android.content.Context
import android.content.BroadcastReceiver
import android.content.Intent
import android.content.IntentFilter
import android.app.PendingIntent
import android.hardware.usb.UsbAccessory
import android.hardware.usb.UsbManager
import android.graphics.Typeface
import android.media.MediaCodec
import android.media.MediaCodecList
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.os.Build
import android.os.SystemClock
import android.os.Bundle
import android.view.Gravity
import android.view.MotionEvent
import android.text.InputType
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.EditText
import android.widget.Toast
import android.widget.TextView
import java.io.BufferedInputStream
import java.io.DataInputStream
import java.net.Socket
import java.io.DataOutputStream
import java.nio.ByteBuffer
import java.util.concurrent.LinkedBlockingDeque
import java.util.concurrent.atomic.AtomicBoolean

/** USB viewer. The Mac listener is reached through adb reverse. */
class ViewerActivity : Activity(), SurfaceHolder.Callback {
    private lateinit var surfaceView: SurfaceView
    private lateinit var root: FrameLayout
    private lateinit var waiting: FrameLayout
    private lateinit var statusLabel: TextView
    private lateinit var controls: GlassSurface
    private var panelOverlay: FrameLayout? = null
    private var panelGlass: GlassSurface? = null
    private var streamDescription = "Waiting for stream"
    private val mainHandler = Handler(Looper.getMainLooper())
    private var scrolling = false
    private var lastX = 0f
    private var lastY = 0f
    private var surface: Surface? = null
    private var resumed = false
    private var worker: ViewerConnection? = null
    private var wirelessEndpoint: WirelessEndpoint? = null
    private var directBridge: DirectUsbBridge? = null
    private var directRequested = false
    private var destroyed = false
    private val usbPermissionAction get() = packageName + ".USB_PERMISSION"
    private val usbManager get() = getSystemService(Context.USB_SERVICE) as UsbManager
    private val usbReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                usbPermissionAction -> {
                    val accessory = matchingAccessory()
                    if (accessory != null && usbManager.hasPermission(accessory)) connectAccessory(accessory)
                    else statusLabel.text = "USB accessory permission was denied."
                }
                UsbManager.ACTION_USB_ACCESSORY_DETACHED -> {
                    if (directRequested && matchingAccessory() == null) {
                        stopWorker()
                        val old = directBridge
                        directBridge = null
                        old?.close()
                        startIfReady()
                    }
                }
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        hideSystemUI()
        root = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }
        surfaceView = SurfaceView(this)
        root.addView(surfaceView, FrameLayout.LayoutParams(-1, -1))
        surfaceView.holder.addCallback(this)
        surfaceView.setOnTouchListener { view, event ->
            handleTouch(view.width, view.height, event)
            true
        }
        buildWaitingScreen()
        controls = GlassSurface(this, 24).apply {
            contentDescription = "Display controls"
            isFocusable = true
            foreground = ripple(this@ViewerActivity, 24)
            addView(ControlGlyph(this@ViewerActivity), FrameLayout.LayoutParams(dp(22), dp(22), Gravity.CENTER))
            setOnClickListener { showControls() }
            visibility = View.GONE
        }
        root.addView(controls, FrameLayout.LayoutParams(dp(54), dp(44), Gravity.TOP or Gravity.END).apply {
            topMargin = dp(16); marginEnd = dp(18)
        })
        setContentView(root)
        val filter = IntentFilter(usbPermissionAction).apply { addAction(UsbManager.ACTION_USB_ACCESSORY_DETACHED) }
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(usbReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        else @Suppress("DEPRECATION") registerReceiver(usbReceiver, filter)
        handleAccessoryIntent(intent)
        reportDisplayCapabilities()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleAccessoryIntent(intent)
    }

    private fun matchingAccessory(): UsbAccessory? = usbManager.accessoryList?.firstOrNull {
        it.manufacturer == "AndroidSideCar" && it.model == "AndroidSideCar" && it.version == "1"
    }

    private fun handleAccessoryIntent(intent: Intent) {
        if (intent.action == UsbManager.ACTION_USB_ACCESSORY_ATTACHED) requestDirectUsb()
    }

    private fun requestDirectUsb() {
        directRequested = true
        wirelessEndpoint = null
        stopWorker()
        val accessory = matchingAccessory()
        if (accessory == null) {
            statusLabel.text = "Waiting for the Mac to start direct USB mode."
        } else if (usbManager.hasPermission(accessory)) {
            connectAccessory(accessory)
        } else {
            statusLabel.text = "Approve AndroidSideCar USB access on the tablet."
            val intent = Intent(usbPermissionAction).setPackage(packageName)
            val permission = PendingIntent.getBroadcast(this, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            usbManager.requestPermission(accessory, permission)
        }
    }

    private fun connectAccessory(accessory: UsbAccessory) {
        if (directBridge?.isOpen == true) { startIfReady(); return }
        try {
            directBridge = DirectUsbBridge(usbManager, accessory) {
                mainHandler.post {
                    if (!destroyed && directBridge?.isOpen == false) {
                        directBridge = null
                        stopWorker()
                        startIfReady()
                    }
                }
            }
            startIfReady()
        } catch (e: Exception) {
            statusLabel.text = "Could not open USB accessory. Reconnect the cable."
            android.util.Log.w("AndroidSideCar", "USB accessory open failed", e)
        }
    }

    private fun leaveDirectUsb() {
        directRequested = false
        val old = directBridge
        directBridge = null
        old?.close()
    }

    private fun reportDisplayCapabilities() {
        @Suppress("DEPRECATION")
        val display = windowManager.defaultDisplay
        val modes = display.supportedModes.joinToString { "${it.physicalWidth}x${it.physicalHeight}@${it.refreshRate}" }
        android.util.Log.i("AndroidSideCar", "Display modes: $modes; active: ${display.mode.refreshRate} Hz")
        for (mime in listOf(MediaFormat.MIMETYPE_VIDEO_HEVC, MediaFormat.MIMETYPE_VIDEO_AVC)) {
            for (info in MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos) {
                if (info.isEncoder || !info.supportedTypes.any { it.equals(mime, true) }) continue
                for ((w, h) in listOf(2800 to 1980, 1980 to 2800, 1400 to 990)) {
                    val range = try { info.getCapabilitiesForType(mime).videoCapabilities.getSupportedFrameRatesFor(w, h).toString() }
                        catch (_: Exception) { "unsupported size" }
                    android.util.Log.i("AndroidSideCar", "${info.name} ${w}x$h rate range: $range")
                }
            }
            for ((w, h, fps) in listOf(Triple(2800, 1980, 120), Triple(2800, 1980, 60), Triple(2800, 1980, 30), Triple(1400, 990, 120))) {
                val names = decoderCandidates(mime, w, h, fps, requireRate = true).joinToString { it.name }
                android.util.Log.i("AndroidSideCar", "$mime ${w}x$h@$fps decoders: ${names.ifEmpty { "none reported" }}")
            }
        }
    }

    private fun requestRefreshRate(rate: Int, frameRate: Int) {
        @Suppress("DEPRECATION")
        val display = windowManager.defaultDisplay
        val current = display.mode
        val mode = display.supportedModes.filter {
            it.physicalWidth == current.physicalWidth && it.physicalHeight == current.physicalHeight &&
                it.refreshRate <= rate + 0.5f
        }.maxByOrNull { it.refreshRate }
        if (mode != null) {
            val attributes = window.attributes
            attributes.preferredDisplayModeId = mode.modeId
            window.attributes = attributes
        }
        if (Build.VERSION.SDK_INT >= 30 && surfaceView.holder.surface.isValid) {
            try { surfaceView.holder.surface.setFrameRate(frameRate.toFloat(), Surface.FRAME_RATE_COMPATIBILITY_FIXED_SOURCE) }
            catch (_: Exception) {}
        }
        surfaceView.postDelayed({
            @Suppress("DEPRECATION")
            val actual = windowManager.defaultDisplay.mode.refreshRate
            android.util.Log.i("AndroidSideCar", "Requested panel $rate Hz, stream $frameRate fps; active panel $actual Hz")
        }, 2000)
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density + 0.5f).toInt()

    private fun label(value: String, size: Float, color: Int, bold: Boolean = false): TextView =
        TextView(this).apply {
            text = value
            textSize = size
            setTextColor(color)
            if (bold) typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            includeFontPadding = false
        }

    private fun buildWaitingScreen() {
        waiting = FrameLayout(this).apply {
            background = GradientDrawable(GradientDrawable.Orientation.TL_BR,
                intArrayOf(0xFF273D70.toInt(), 0xFF17274E.toInt(), 0xFF10293B.toInt()))
        }
        val stack = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(dp(24), dp(16), dp(24), dp(16))
        }
        stack.addView(ImageView(this).apply {
            setImageResource(R.drawable.icon_foreground)
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            scaleType = ImageView.ScaleType.FIT_CENTER
        }, LinearLayout.LayoutParams(dp(172), dp(132)))
        stack.addView(label("AndroidSideCar", 28f, Color.WHITE, true).apply {
            gravity = Gravity.CENTER
            isSingleLine = true
            setAutoSizeTextTypeUniformWithConfiguration(16, 28, 1, android.util.TypedValue.COMPLEX_UNIT_SP)
        }, LinearLayout.LayoutParams(-1, -2))
        stack.addView(label("Your Mac, extended", 16f, 0xFFBBD4F4.toInt()).apply {
            gravity = Gravity.CENTER
            setPadding(0, dp(6), 0, dp(20))
        })
        statusLabel = label("Waiting for Mac over USB", 15f, 0xFFE4F8F5.toInt(), true).apply {
            gravity = Gravity.CENTER
            background = roundedBackground(this@ViewerActivity, 0x4438C5BB, 24, 0x665FE9D7)
            setPadding(dp(18), dp(10), dp(18), dp(10))
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
        stack.addView(statusLabel)
        stack.addView(label("Connect to the Mac host over USB or Wi-Fi.", 14f, 0xFFC2CFE4.toInt()).apply {
            gravity = Gravity.CENTER
            setPadding(0, dp(14), 0, 0)
        })
        panelAction(stack, "Connect over Wi-Fi", true) { wirelessDialog() }
        panelAction(stack, "Direct USB") { requestDirectUsb() }
        panelAction(stack, "Privacy") { privacyDialog() }
        waiting.addView(stack, FrameLayout.LayoutParams(-1, -2, Gravity.CENTER))
        root.addView(waiting, FrameLayout.LayoutParams(-1, -1))
    }

    private fun privacyDialog() {
        AlertDialog.Builder(this).setTitle("Privacy and touch")
            .setMessage("AndroidSideCar streams your screen and optional audio directly between your Mac and tablet. " +
                "The app does not save or publish your screen, audio, touch events or pairing codes. " +
                "Touch requires Mac control permission and an explicit session pairing code. " +
                "Wi-Fi sends encrypted traffic to the Mac on your local network. Keep the pairing code private.")
            .setPositiveButton("Done", null).show()
    }

    private fun wirelessDialog() {
        val fields = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(24), dp(8), dp(24), 0)
        }
        val host = EditText(this).apply {
            hint = "Mac IP address"
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            setSingleLine()
        }
        val code = EditText(this).apply {
            hint = "Wireless pairing code"
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
            setSingleLine()
        }
        fields.addView(host)
        fields.addView(code)
        val dialog = AlertDialog.Builder(this).setTitle("Connect over Wi-Fi")
            .setMessage("Enable wireless on your Mac, start the display, then enter its address and session code.")
            .setView(fields).setNegativeButton("Cancel", null).setPositiveButton("Connect", null).create()
        dialog.setOnShowListener {
            dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                val address = host.text.toString().trim()
                val token = code.text.toString().trim()
                if (!address.matches(Regex("[A-Za-z0-9.:-]{1,253}"))) {
                    host.error = "Enter the Mac address"
                } else if (!token.matches(Regex("[A-Za-z0-9_-]{43}"))) {
                    code.error = "Enter the complete 43 character code"
                } else {
                    leaveDirectUsb()
                    wirelessEndpoint = WirelessEndpoint(address, token)
                    dialog.dismiss()
                    stopWorker()
                    startIfReady()
                }
            }
        }
        dialog.show()
    }

    private fun dismissControls() {
        panelOverlay?.let { root.removeView(it) }
        panelOverlay = null
        panelGlass = null
        if (::controls.isInitialized && waiting.visibility == View.GONE) controls.visibility = View.VISIBLE
    }

    private fun addPanelLabel(column: LinearLayout, value: String, size: Float, color: Int,
                              bold: Boolean = false, top: Int = 0): TextView {
        return label(value, size, color, bold).also {
            it.setPadding(0, dp(top), 0, 0)
            column.addView(it, LinearLayout.LayoutParams(-1, -2))
        }
    }

    private fun panelAction(column: LinearLayout, title: String, primary: Boolean = false, action: () -> Unit) {
        val button = label(title, 16f, if (primary) 0xFF082E35.toInt() else Color.WHITE, true).apply {
            gravity = Gravity.CENTER
            background = roundedBackground(this@ViewerActivity,
                if (primary) 0xFF72E5D4.toInt() else 0x445C789D, 22,
                if (primary) 0xFFB8FCEF.toInt() else 0x557C9BC3)
            foreground = ripple(this@ViewerActivity, 22)
            isFocusable = true
            setOnClickListener { action() }
        }
        column.addView(button, LinearLayout.LayoutParams(-1, dp(46)).apply { topMargin = dp(12) })
    }

    private fun showControls(pairing: Boolean = false) {
        dismissControls()
        if (waiting.visibility == View.VISIBLE) return
        val overlay = FrameLayout(this).apply {
            setBackgroundColor(0x22071228)
            setOnClickListener { dismissControls() }
        }
        val glass = GlassSurface(this, 28).apply {
            isClickable = true
            elevation = dp(12).toFloat()
        }
        panelOverlay = overlay
        panelGlass = glass
        controls.visibility = View.INVISIBLE
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(18), dp(20), dp(20))
        }
        glass.addView(column, FrameLayout.LayoutParams(-1, -2))
        addPanelLabel(column, if (pairing) "Pair tablet touch" else "Display controls", 23f, Color.WHITE, true)
        if (pairing) {
            addPanelLabel(column, "Enter the 8-digit code shown on your Mac.", 14f, 0xFFC6D9F1.toInt(), top = 8)
            val entry = EditText(this).apply {
                hint = "Pairing code"
                setHintTextColor(0xFFACC1DB.toInt())
                setTextColor(Color.WHITE)
                textSize = 18f
                inputType = InputType.TYPE_CLASS_NUMBER
                filters = arrayOf(android.text.InputFilter.LengthFilter(8))
                background = roundedBackground(this@ViewerActivity, 0x445C789D, 16, 0x667C9BC3)
                setPadding(dp(14), 0, dp(14), 0)
                isSingleLine = true
            }
            column.addView(entry, LinearLayout.LayoutParams(-1, dp(48)).apply { topMargin = dp(16) })
            panelAction(column, "Pair", true) {
                val code = entry.text.toString()
                if (code.length == 8) {
                    (getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager)
                        .hideSoftInputFromWindow(entry.windowToken, 0)
                    worker?.pair(code)
                    dismissControls()
                } else entry.error = "Enter all 8 digits"
            }
            panelAction(column, "Cancel") { showControls() }
        } else {
            addPanelLabel(column, "●  Connected to Mac", 14f, 0xFF83EFDB.toInt(), true, 10)
            addPanelLabel(column, streamDescription, 14f, 0xFFD1E0F5.toInt(), top = 12)
            panelAction(column, if (worker?.touchEnabled == true) "Disable touch" else "Pair touch", true) {
                if (worker?.touchEnabled == true) {
                    worker?.disableTouch()
                    dismissControls()
                } else showControls(pairing = true)
            }
            panelAction(column, "Connection") {
                dismissControls()
                AlertDialog.Builder(this).setTitle("Connection")
                    .setItems(arrayOf("Connect over Wi-Fi", "Direct USB", "USB (ADB fallback)", "Privacy")) { _, which ->
                        when (which) {
                            0 -> wirelessDialog()
                            1 -> requestDirectUsb()
                            2 -> { leaveDirectUsb(); wirelessEndpoint = null; stopWorker(); startIfReady() }
                            3 -> privacyDialog()
                        }
                    }.show()
            }
            panelAction(column, "Close") { dismissControls() }
        }
        overlay.addView(glass, FrameLayout.LayoutParams(dp(320), -2, Gravity.TOP or Gravity.END).apply {
            topMargin = dp(16); marginEnd = dp(18)
        })
        root.addView(overlay, FrameLayout.LayoutParams(-1, -1))
        glass.post { updateGlassBackdrop(glass) }
    }

    private fun updateGlassBackdrop(glass: GlassSurface) {
        if (Build.VERSION.SDK_INT < 31 || panelGlass !== glass || !surfaceView.holder.surface.isValid) return
        val rect = Rect(glass.left, glass.top, glass.right, glass.bottom)
        if (rect.width() > 0 && rect.height() > 0 && rect.left >= 0 && rect.top >= 0 &&
            rect.right <= surfaceView.width && rect.bottom <= surfaceView.height) {
            val bitmap = Bitmap.createBitmap(maxOf(1, rect.width() / 4), maxOf(1, rect.height() / 4), Bitmap.Config.ARGB_8888)
            try {
                PixelCopy.request(surfaceView, rect, bitmap, { result ->
                    if (result == PixelCopy.SUCCESS && panelGlass === glass) {
                        glass.backdrop.setImageBitmap(bitmap)
                        if (Build.VERSION.SDK_INT >= 31) {
                            glass.backdrop.setRenderEffect(RenderEffect.createBlurEffect(
                                dp(12).toFloat(), dp(12).toFloat(), Shader.TileMode.CLAMP))
                        }
                    }
                }, mainHandler)
            } catch (_: IllegalArgumentException) { }
        }
        mainHandler.postDelayed({ updateGlassBackdrop(glass) }, 300)
    }

    @Deprecated("Android back navigation")
    override fun onBackPressed() {
        if (panelOverlay != null) dismissControls() else super.onBackPressed()
    }

    private fun handleTouch(width: Int, height: Int, event: MotionEvent) {
        val connection = worker ?: return
        if (!connection.touchEnabled || width <= 0 || height <= 0) return
        val x = (event.x / width).coerceIn(0f, 1f)
        val y = (event.y / height).coerceIn(0f, 1f)
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                scrolling = false
                connection.touch(0, x, y)
            }
            MotionEvent.ACTION_POINTER_DOWN -> {
                if (!scrolling && event.pointerCount >= 2) {
                    connection.touch(4, x, y)
                    scrolling = true
                    lastX = (event.getX(0) + event.getX(1)) / 2
                    lastY = (event.getY(0) + event.getY(1)) / 2
                }
            }
            MotionEvent.ACTION_MOVE -> {
                if (scrolling && event.pointerCount >= 2) {
                    val cx = (event.getX(0) + event.getX(1)) / 2
                    val cy = (event.getY(0) + event.getY(1)) / 2
                    connection.touch(3, x, y, cx - lastX, cy - lastY)
                    lastX = cx
                    lastY = cy
                } else if (!scrolling) connection.touch(1, x, y)
            }
            MotionEvent.ACTION_UP -> {
                if (!scrolling) connection.touch(2, x, y)
                scrolling = false
            }
            MotionEvent.ACTION_CANCEL -> {
                connection.touch(4, x, y)
                scrolling = false
            }
        }
    }

    private fun hideSystemUI() {
        @Suppress("DEPRECATION")
        window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_FULLSCREEN or
            View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY or
            View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION or
            View.SYSTEM_UI_FLAG_LAYOUT_STABLE
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) hideSystemUI()
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        startIfReady()
    }

    override fun onPause() {
        resumed = false
        stopWorker()
        super.onPause()
    }

    override fun onDestroy() {
        destroyed = true
        unregisterReceiver(usbReceiver)
        leaveDirectUsb()
        super.onDestroy()
    }

    override fun surfaceCreated(holder: SurfaceHolder) {
        surface = holder.surface
        startIfReady()
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}
    override fun surfaceDestroyed(holder: SurfaceHolder) {
        surface = null
        stopWorker()
    }

    private fun startIfReady() {
        val target = surface ?: return
        if (!resumed || worker != null || !target.isValid) return
        if (directRequested && directBridge?.isOpen != true) {
            statusLabel.text = "Waiting for direct USB accessory connection."
            return
        }
        lateinit var connection: ViewerConnection
        connection = ViewerConnection(target, wirelessEndpoint, directBridge, { text ->
            runOnUiThread {
                if (worker === connection) {
                    statusLabel.text = text.ifEmpty { "Connected" }
                    waiting.visibility = if (text.isEmpty()) View.GONE else View.VISIBLE
                    controls.visibility = if (text.isEmpty()) View.VISIBLE else View.GONE
                    if (text.isNotEmpty()) dismissControls()
                }
            }
        }, { _, notice ->
            runOnUiThread {
                if (worker === connection) {
                    if (notice.isNotEmpty()) Toast.makeText(this, notice, Toast.LENGTH_SHORT).show()
                }
            }
        }, { rate, fps ->
            runOnUiThread { if (worker === connection) {
                streamDescription = "Stream · $fps fps  /  Panel · $rate Hz"
                requestRefreshRate(rate, fps)
            } }
        })
        worker = connection
        connection.start()
    }

    private fun stopWorker() {
        dismissControls()
        worker?.stopConnection()
        worker = null
        val attributes = window.attributes
        attributes.preferredDisplayModeId = 0
        window.attributes = attributes
        if (Build.VERSION.SDK_INT >= 30 && surfaceView.holder.surface.isValid) {
            try { surfaceView.holder.surface.setFrameRate(0f, Surface.FRAME_RATE_COMPATIBILITY_DEFAULT) }
            catch (_: Exception) {}
        }
    }
}

private class ViewerConnection(
    private val surface: Surface,
    private val endpoint: WirelessEndpoint?,
    private val direct: DirectUsbBridge?,
    private val status: (String) -> Unit,
    private val touchState: (Boolean, String) -> Unit,
    private val streamRate: (Int, Int) -> Unit
) : Thread("sidecar-viewer") {
    private val active = AtomicBoolean(true)
    @Volatile private var socket: Socket? = null
    @Volatile var connected = false
        private set
    @Volatile var touchEnabled = false
        private set
    private val outgoing = LinkedBlockingDeque<ByteArray>(128)

    private fun enqueue(type: Int, payload: ByteArray, important: Boolean) {
        val packet = ByteBuffer.allocate(5 + payload.size)
            .put(type.toByte()).putInt(payload.size).put(payload).array()
        if (!outgoing.offerLast(packet) && important) {
            outgoing.clear()
            outgoing.offerLast(packet)
        }
    }

    private fun acknowledgeFrame(stamp: Long) {
        enqueue(12, ByteBuffer.allocate(8).putLong(stamp).array(), false)
    }

    fun pair(code: String) {
        if (connected && code.length == 8 && code.all { it.isDigit() }) {
            enqueue(5, code.toByteArray(Charsets.UTF_8), true)
        } else touchState(false, "Enter the 8-digit code while connected.")
    }

    fun disableTouch() {
        touch(4, 0f, 0f)
        touchEnabled = false
        touchState(false, "Touch disabled")
    }

    fun touch(action: Int, x: Float, y: Float, dx: Float = 0f, dy: Float = 0f) {
        if (!touchEnabled || !connected) return
        val payload = ByteBuffer.allocate(17).put(action.toByte())
            .putFloat(x).putFloat(y).putFloat(dx).putFloat(dy).array()
        enqueue(4, payload, action != 1 && action != 3)
    }

    fun stopConnection() {
        active.set(false)
        try { socket?.close() } catch (_: Exception) {}
        interrupt()
    }

    override fun run() {
        while (active.get() && surface.isValid) {
            var decoder: VideoDecoder? = null
            var audio: AudioPlayback? = null
            var audioReceiver: AudioReceiver? = null
            var writer: Thread? = null
            try {
                status(if (endpoint == null) "Connecting to Mac over USB…" else "Connecting to Mac over Wi-Fi…")
                val stream = StreamConnection.open(endpoint, 1, 47821, direct) { socket = it }
                val connection = stream.socket
                outgoing.clear()
                connected = true
                writer = Thread({
                    try {
                        val output = DataOutputStream(stream.output)
                        while (active.get() && !connection.isClosed) {
                            output.write(outgoing.takeFirst())
                            output.flush()
                        }
                    } catch (_: Exception) {
                        try { connection.close() } catch (_: Exception) {}
                    }
                }, "sidecar-input-writer")
                writer.start()
                val input = DataInputStream(BufferedInputStream(stream.input))
                var config: ByteArray? = null
                var configType = 0
                var spec = VideoSpec(1400, 990, 60, false)
                var displaying = false
                var videoClockOffset = Long.MAX_VALUE
                var lastKeyFrameRequest = 0L
                var paced = false
                var metricsEnabled = false
                val metrics = StreamMetrics { type, payload -> enqueue(type, payload, false) }
                while (active.get()) {
                    val type = input.readUnsignedByte()
                    val length = input.readInt()
                    require(length in 1..16_777_216) { "Invalid packet size" }
                    val data = ByteArray(length)
                    input.readFully(data)
                    when (type) {
                        8 -> {
                            require(data.size in 16..32 && data.size % 4 == 0) { "Invalid stream metadata" }
                            val fields = ByteBuffer.wrap(data)
                            val w = fields.int
                            val h = fields.int
                            val fps = fields.int
                            val hevc = fields.int == 1
                            val refresh = if (fields.hasRemaining()) fields.int else fps
                            val audioPort = if (fields.hasRemaining()) fields.int else 0
                            paced = fields.hasRemaining() && fields.int == 1
                            metricsEnabled = fields.hasRemaining() && fields.int == 1
                            if (paced) acknowledgeFrame(0)
                            if (metricsEnabled) metrics.ping()
                            require(audioPort == 0 || audioPort == 47824)
                            if (audioPort != 0 && audioReceiver == null) {
                                audioReceiver = AudioReceiver(audioPort, endpoint, direct).also { it.start() }
                            }
                            val next = VideoSpec(w, h, fps, hevc, refresh)
                            require(next.width in 1..4096 && next.height in 1..4096 &&
                                next.fps in 1..120 && next.refresh in 1..120)
                            if (next != spec) {
                                decoder?.close()
                                decoder = null
                                config = null
                                displaying = false
                                spec = next
                            }
                            streamRate(next.refresh, next.fps)
                        }
                        1, 7 -> {
                            val hevc = type == 7
                            val actual = spec.copy(hevc = hevc)
                            if (decoder == null || config == null || configType != type || !config.contentEquals(data)) {
                                decoder?.close()
                                val replacement = try {
                                    VideoDecoder(surface, data, actual) { stamp, discarded, rendered ->
                                        if (paced) acknowledgeFrame(stamp)
                                        if (metricsEnabled) metrics.surface(stamp, discarded, rendered)
                                    }
                                } catch (e: Exception) {
                                    decoder = null
                                    throw e
                                }
                                decoder = replacement
                                config = data
                                configType = type
                            }
                        }
                        9 -> {
                            if (metricsEnabled) metrics.ping()
                            require(data.size > 12)
                            val fields = ByteBuffer.wrap(data)
                            val captured = fields.long
                            val now = SystemClock.elapsedRealtimeNanos()
                            val offset = now - captured
                            videoClockOffset = minOf(videoClockOffset, offset)
                            val extraDelay = offset - videoClockOffset
                            if (extraDelay > 120_000_000L || decoder == null) {
                                if (paced) acknowledgeFrame(captured / 1000)
                                if (extraDelay > 120_000_000L) {
                                    decoder?.close()
                                    decoder = null
                                }
                                if (now - lastKeyFrameRequest > 500_000_000L) {
                                    enqueue(11, byteArrayOf(0), true)
                                    lastKeyFrameRequest = now
                                }
                                continue
                            }
                            val frame = ByteArray(fields.remaining())
                            fields.get(frame)
                            decoder?.decode(frame, captured / 1000, videoClockOffset)
                            if (!displaying) {
                                status("")
                                displaying = true
                            }
                        }
                        2 -> {
                            val current = decoder ?: continue
                            current.decode(data)
                            if (!displaying) {
                                status("")
                                displaying = true
                            }
                        }
                        3 -> {
                            if (audio == null) {
                                audio = try { AudioPlayback() } catch (e: Exception) {
                                    android.util.Log.w("AndroidSideCar", "Audio unavailable", e)
                                    null
                                }
                            }
                            audio?.offer(data)
                        }
                        6 -> {
                            touchEnabled = data.size == 1 && data[0].toInt() == 1
                            touchState(touchEnabled, if (touchEnabled) "Touch paired" else "Pairing rejected. Check Mac settings and code.")
                        }
                        14 -> if (metricsEnabled) metrics.pong(data)
                        else -> error("Unknown packet type")
                    }
                }
            } catch (e: Exception) {
                if (active.get()) {
                    android.util.Log.w("AndroidSideCar", "Viewer connection failed", e)
                    status(if (e is UnsupportedVideoMode) "Video mode unsupported. Choose a lower mode on the Mac."
                        else if (endpoint != null) "Wi-Fi connection failed. Check the Mac address, code and network permission."
                        else "Waiting for Mac. Check USB and start the host.")
                }
            } finally {
                connected = false
                touchEnabled = false
                touchState(false, "")
                try { socket?.close() } catch (_: Exception) {}
                writer?.interrupt()
                audioReceiver?.stopReceiver()
                audio?.close()
                decoder?.close()
                outgoing.clear()
                socket = null
            }
            if (active.get()) {
                try { sleep(1000) } catch (_: InterruptedException) { break }
            }
        }
    }
}

private data class VideoSpec(val width: Int, val height: Int, val fps: Int, val hevc: Boolean, val refresh: Int = fps)
private class UnsupportedVideoMode : Exception("No decoder supports the requested video size")

private fun decoderCandidates(mime: String, width: Int, height: Int, fps: Int,
                              requireRate: Boolean): List<MediaCodecInfo> {
    return MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.filter { info ->
        !info.isEncoder && info.supportedTypes.any { it.equals(mime, ignoreCase = true) } &&
            try {
                val caps = info.getCapabilitiesForType(mime).videoCapabilities
                if (requireRate) caps.areSizeAndRateSupported(width, height, fps.toDouble())
                else caps.isSizeSupported(width, height)
            } catch (_: Exception) { false }
    }.sortedBy { if (Build.VERSION.SDK_INT >= 29 && it.isHardwareAccelerated) 0 else 1 }
}

private class VideoDecoder(
    surface: Surface, config: ByteArray, private val spec: VideoSpec,
    private val onConsumed: (Long, Int, Boolean) -> Unit
) {
    private val mime = if (spec.hevc) MediaFormat.MIMETYPE_VIDEO_HEVC else MediaFormat.MIMETYPE_VIDEO_AVC
    private val codec: MediaCodec
    private val active = AtomicBoolean(true)
    private val output: Thread
    private var frameNumber = 0L
    @Volatile private var clockOffset = Long.MIN_VALUE

    init {
        val candidates = decoderCandidates(mime, spec.width, spec.height, spec.fps, true)
            .ifEmpty { decoderCandidates(mime, spec.width, spec.height, spec.fps, false) }
        val chosen = candidates.firstOrNull() ?: throw UnsupportedVideoMode()
        codec = MediaCodec.createByCodecName(chosen.name)
        try {
            val units = splitAnnexB(config)
            val format = MediaFormat.createVideoFormat(mime, spec.width, spec.height)
            format.setInteger(MediaFormat.KEY_FRAME_RATE, spec.fps)
            if (spec.hevc) {
                require(listOf(32, 33, 34).all { kind -> units.any { ((it[4].toInt() shr 1) and 63) == kind } }) {
                    "Missing HEVC parameter sets"
                }
                format.setByteBuffer("csd-0", ByteBuffer.wrap(config))
            } else {
                val sps = units.firstOrNull { (it[4].toInt() and 31) == 7 } ?: error("Missing SPS")
                val pps = units.firstOrNull { (it[4].toInt() and 31) == 8 } ?: error("Missing PPS")
                format.setByteBuffer("csd-0", ByteBuffer.wrap(sps))
                format.setByteBuffer("csd-1", ByteBuffer.wrap(pps))
            }
            if (Build.VERSION.SDK_INT >= 30) {
                val capabilities = codec.codecInfo.getCapabilitiesForType(mime)
                if (capabilities.isFeatureSupported(MediaCodecInfo.CodecCapabilities.FEATURE_LowLatency)) {
                    format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
                }
            }
            codec.configure(format, surface, null, 0)
            codec.start()
        } catch (e: Exception) {
            codec.release()
            throw e
        }
        output = Thread({
            val info = MediaCodec.BufferInfo()
            var frames = 0
            var since = SystemClock.elapsedRealtime()
            try {
                while (active.get()) {
                    var index = codec.dequeueOutputBuffer(info, 10_000)
                    if (index >= 0) {
                        var stamp = info.presentationTimeUs
                        var discarded = 0
                        // Release older decoded frames before submitting the newest one
                        // to the display surface. The codec still receives every dependency.
                        for (attempt in 0 until 4) {
                            val next = codec.dequeueOutputBuffer(info, 0)
                            if (next < 0) break
                            codec.releaseOutputBuffer(index, false)
                            discarded++
                            index = next
                            stamp = info.presentationTimeUs
                        }
                        val offset = clockOffset
                        val stale = offset != Long.MIN_VALUE &&
                            SystemClock.elapsedRealtimeNanos() - (stamp * 1000 + offset) > 80_000_000L
                        codec.releaseOutputBuffer(index, !stale)
                        if (offset != Long.MIN_VALUE) onConsumed(stamp, discarded, !stale)
                        if (!stale) frames++
                    }
                    val now = SystemClock.elapsedRealtime()
                    if (now - since >= 5000) {
                        val fps = frames * 1000.0 / (now - since)
                        android.util.Log.i("AndroidSideCar", "Decoder output: %.1f fps (%s)".format(fps, codec.name))
                        frames = 0
                        since = now
                    }
                }
            } catch (_: IllegalStateException) {
                active.set(false)
            }
        }, "sidecar-decoder-output")
        output.start()
    }

    fun decode(data: ByteArray, presentationUs: Long? = null, offset: Long = Long.MIN_VALUE) {
        check(active.get()) { "Decoder stopped" }
        var index: Int
        do {
            index = codec.dequeueInputBuffer(10_000)
            check(active.get()) { "Decoder stopped" }
        } while (index < 0)
        val buffer = codec.getInputBuffer(index) ?: error("No decoder input buffer")
        require(buffer.capacity() >= data.size) { "Frame exceeds decoder input size" }
        buffer.clear()
        buffer.put(data)
        clockOffset = offset
        val timestamp = presentationUs ?: (frameNumber++ * 1_000_000L / spec.fps)
        codec.queueInputBuffer(index, 0, data.size, timestamp, 0)
    }

    fun close() {
        active.set(false)
        try { output.join(500) } catch (_: InterruptedException) { Thread.interrupted() }
        try { codec.stop() } catch (_: Exception) {}
        codec.release()
    }
}

/** The host emits four-byte Annex-B start codes. Keep them for MediaCodec CSD. */
private fun splitAnnexB(bytes: ByteArray): List<ByteArray> {
    val starts = mutableListOf<Int>()
    var i = 0
    while (i + 4 < bytes.size) {
        if (bytes[i] == 0.toByte() && bytes[i + 1] == 0.toByte() &&
            bytes[i + 2] == 0.toByte() && bytes[i + 3] == 1.toByte()) {
            starts.add(i)
            i += 4
        } else i++
    }
    return starts.mapIndexedNotNull { index, start ->
        val end = starts.getOrNull(index + 1) ?: bytes.size
        if (end > start + 4) bytes.copyOfRange(start, end) else null
    }
}
