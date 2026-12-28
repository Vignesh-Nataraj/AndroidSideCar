package dev.androidsidecar.viewer

import android.hardware.usb.UsbAccessory
import android.hardware.usb.UsbManager
import android.os.ParcelFileDescriptor
import android.util.Log
import java.io.ByteArrayOutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.atomic.AtomicBoolean

/** Multiplexes the viewer's video and audio over one Android accessory connection. */
internal class DirectUsbBridge(
    manager: UsbManager, accessory: UsbAccessory, private val onClosed: () -> Unit
) {
    private val descriptor = manager.openAccessory(accessory) ?: error("Cannot open USB accessory")
    private val input = ParcelFileDescriptor.AutoCloseInputStream(
        ParcelFileDescriptor.dup(descriptor.fileDescriptor))
    private val output = ParcelFileDescriptor.AutoCloseOutputStream(descriptor)
    private val active = AtomicBoolean(true)
    private val channels = mutableMapOf<Int, Socket>()
    private val writeLock = Any()
    private val channelLock = Any()
    val isOpen: Boolean get() = active.get()

    init {
        Thread({ readUsb() }, "sidecar-usb-reader").start()
    }

    fun openChannel(service: Int): Socket {
        require(service == 1 || service == 2)
        val viewer: Socket
        val bridge: Socket
        ServerSocket(0, 1, InetAddress.getLoopbackAddress()).use { listener ->
            viewer = Socket(InetAddress.getLoopbackAddress(), listener.localPort)
            bridge = listener.accept()
        }
        viewer.tcpNoDelay = true
        bridge.tcpNoDelay = true
        synchronized(channelLock) {
            if (!active.get() || channels.containsKey(service)) {
                viewer.close(); bridge.close()
                error("USB channel unavailable")
            }
            channels[service] = bridge
            try { sendFrame(3, byteArrayOf(service.toByte())) }
            catch (e: Exception) {
                channels.remove(service)
                viewer.close(); bridge.close()
                throw e
            }
        }
        Thread({
            try {
                val source = bridge.getInputStream()
                val buffer = ByteArray(16376)
                while (active.get()) {
                    val count = source.read(buffer)
                    if (count < 0) break
                    if (count > 0) sendFrame(service, buffer.copyOf(count))
                }
            } catch (_: Exception) {
            } finally {
                synchronized(channelLock) {
                    if (channels[service] === bridge) {
                        channels.remove(service)
                        if (active.get()) {
                            try { sendFrame(3, byteArrayOf((service or 0x80).toByte())) } catch (_: Exception) {}
                        }
                    }
                }
                try { bridge.close() } catch (_: Exception) {}
            }
        }, "sidecar-usb-channel-$service").start()
        return viewer
    }

    private fun sendFrame(channel: Int, payload: ByteArray) {
        require(payload.size in 1..16376)
        val size = payload.size
        val frameSize = size + 5
        val frame = ByteArray(frameSize + if (frameSize % 64 == 0) 1 else 0)
        frame[0] = channel.toByte()
        frame[1] = (size ushr 24).toByte()
        frame[2] = (size ushr 16).toByte()
        frame[3] = (size ushr 8).toByte()
        frame[4] = size.toByte()
        payload.copyInto(frame, 5)
        synchronized(writeLock) {
            check(active.get()) { "USB disconnected" }
            output.write(frame)
        }
    }

    private fun readUsb() {
        val buffer = ByteArray(16384)
        var pending = ByteArray(0)
        try {
            while (active.get()) {
                // The accessory API requires a buffer large enough for a full USB transfer.
                val count = input.read(buffer)
                if (count < 0) break
                if (count == 0) continue
                pending += buffer.copyOf(count)
                var offset = 0
                while (offset < pending.size) {
                    val channel = pending[offset].toInt() and 255
                    if (channel == 0) { offset++; continue }
                    if (pending.size - offset < 5) break
                    val length = ((pending[offset + 1].toInt() and 255) shl 24) or
                        ((pending[offset + 2].toInt() and 255) shl 16) or
                        ((pending[offset + 3].toInt() and 255) shl 8) or
                        (pending[offset + 4].toInt() and 255)
                    require(channel in 1..3 && length in 1..16376) { "Invalid USB frame" }
                    if (pending.size - offset < length + 5) break
                    val payload = pending.copyOfRange(offset + 5, offset + 5 + length)
                    offset += length + 5
                    if (channel == 3) {
                        require(payload.size == 1)
                        val command = payload[0].toInt() and 255
                        require(command == 0x81 || command == 0x82)
                        synchronized(channelLock) { channels.remove(command and 0x7f)?.close() }
                    } else {
                        val socket = synchronized(channelLock) { channels[channel] }
                        // A channel can close while data is still in flight.
                        try { socket?.getOutputStream()?.write(payload) }
                        catch (_: Exception) { try { socket?.close() } catch (_: Exception) {} }
                    }
                }
                if (offset > 0) pending = pending.copyOfRange(offset, pending.size)
            }
        } catch (e: Exception) {
            if (active.get()) Log.w("AndroidSideCar", "Direct USB disconnected", e)
        } finally {
            close()
        }
    }

    fun close() {
        if (!active.compareAndSet(true, false)) return
        synchronized(channelLock) {
            channels.values.forEach { try { it.close() } catch (_: Exception) {} }
            channels.clear()
        }
        try { input.close() } catch (_: Exception) {}
        try { output.close() } catch (_: Exception) {}
        onClosed()
    }
}
