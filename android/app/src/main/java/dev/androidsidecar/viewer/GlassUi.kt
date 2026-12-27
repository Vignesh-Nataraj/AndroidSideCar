package dev.androidsidecar.viewer

import android.content.Context
import android.graphics.*
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.content.res.ColorStateList
import android.view.View
import android.widget.FrameLayout
import android.widget.ImageView
import kotlin.math.min

internal fun Context.dp(value: Int): Int = (value * resources.displayMetrics.density + 0.5f).toInt()

internal fun roundedBackground(context: Context, color: Int, radius: Int, stroke: Int = 0): GradientDrawable =
    GradientDrawable().apply {
        setColor(color)
        cornerRadius = context.dp(radius).toFloat()
        if (stroke != 0) setStroke(context.dp(1), stroke)
    }

internal fun ripple(context: Context, radius: Int): RippleDrawable = RippleDrawable(
    ColorStateList.valueOf(0x33FFFFFF), null, roundedBackground(context, Color.WHITE, radius))

/** A tinted, highlighted control surface. The optional backdrop is a blurred video snapshot. */
internal class GlassSurface(context: Context, private val radius: Int) : FrameLayout(context) {
    val backdrop = ImageView(context).apply {
        scaleType = ImageView.ScaleType.FIT_XY
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }
    private val tint = object : View(context) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        override fun onDraw(canvas: Canvas) {
            paint.shader = LinearGradient(0f, 0f, width.toFloat(), height.toFloat(),
                intArrayOf(0xE83B4F78.toInt(), 0xDB1C2B4B.toInt(), 0xE51C3650.toInt()),
                floatArrayOf(0f, .55f, 1f), Shader.TileMode.CLAMP)
            canvas.drawRect(0f, 0f, width.toFloat(), height.toFloat(), paint)
            paint.shader = null
        }
    }
    private val edge = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE }
    init {
        background = roundedBackground(context, 0x00233557, radius)
        clipToOutline = true
        addView(backdrop, LayoutParams(-1, -1))
        addView(tint, LayoutParams(-1, -1))
    }
    override fun dispatchDraw(canvas: Canvas) {
        super.dispatchDraw(canvas)
        val half = resources.displayMetrics.density / 2
        edge.strokeWidth = resources.displayMetrics.density
        edge.shader = LinearGradient(0f, 0f, 0f, height.toFloat(),
            intArrayOf(0xB3E0F5FF.toInt(), 0x45B9DFFF, 0x307FB5D8),
            floatArrayOf(0f, .45f, 1f), Shader.TileMode.CLAMP)
        val r = context.dp(radius).toFloat()
        canvas.drawRoundRect(half, half, width - half, height - half, r, r, edge)
        edge.shader = null
    }
}

internal class ControlGlyph(context: Context, private val close: Boolean = false) : View(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = 0xFFF0F8FF.toInt()
        strokeWidth = 2f
        strokeCap = Paint.Cap.ROUND
        style = Paint.Style.STROKE
    }
    override fun onDraw(canvas: Canvas) {
        val s = min(width, height).toFloat() / 24
        canvas.save()
        canvas.translate((width - 24*s)/2, (height - 24*s)/2)
        canvas.scale(s, s)
        if (close) {
            canvas.drawLine(6f, 6f, 18f, 18f, paint)
            canvas.drawLine(18f, 6f, 6f, 18f, paint)
        } else {
            canvas.drawLine(3f, 7f, 21f, 7f, paint)
            canvas.drawLine(3f, 17f, 21f, 17f, paint)
            paint.style = Paint.Style.FILL
            canvas.drawCircle(9f, 7f, 3f, paint)
            canvas.drawCircle(15f, 17f, 3f, paint)
            paint.style = Paint.Style.STROKE
        }
        canvas.restore()
    }
}
