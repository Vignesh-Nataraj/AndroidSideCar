package dev.androidsidecar.viewer

import android.os.SystemClock
import android.util.Log
import java.io.BufferedInputStream
import java.io.DataInputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicBoolean

/** Independent USB socket with clock alignment and stale-packet rejection. */
internal class AudioReceiver(private val port: Int) : Thread("sidecar-audio-receiver") {
    private val active = AtomicBoolean(true)
    @Volatile private var socket: Socket? = null

    fun stopReceiver() {
        active.set(false)
        try { socket?.close() } catch (_: Exception) {}
        interrupt()
    }

    override fun run() {
        while (active.get()) {
            var playback: AudioPlayback? = null
            try {
                val connection = Socket()
                socket = connection
                connection.tcpNoDelay = true
                connection.connect(InetSocketAddress("127.0.0.1", port), 2000)
                connection.soTimeout = 3000
                val input = DataInputStream(BufferedInputStream(connection.getInputStream()))
                val sent = SystemClock.elapsedRealtimeNanos()
                connection.getOutputStream().write(0)
                connection.getOutputStream().flush()
                val remote = input.readLong()
                val received = SystemClock.elapsedRealtimeNanos()
                require(received - sent < 250_000_000L) { "Audio clock handshake too slow" }
                val offset = remote - (sent + (received - sent) / 2)
                connection.soTimeout = 0
                playback = AudioPlayback()
                val started = SystemClock.elapsedRealtime()
                var accepted = 0
                var dropped = 0
                var ageSum = 0L
                while (active.get()) {
                    // Refresh the clock estimate periodically to bound clock drift.
                    if (SystemClock.elapsedRealtime() - started > 300_000) break
                    val type = input.readUnsignedByte()
                    val length = input.readInt()
                    require(type == 3 && length in 12..65_536 && (length - 8) % 4 == 0)
                    val stamp = input.readLong()
                    val pcm = ByteArray(length - 8)
                    input.readFully(pcm)
                    val localStamp = stamp - offset
                    val age = SystemClock.elapsedRealtimeNanos() - localStamp
                    if (age > AudioPlayback.MAX_AGE_NS || age < -100_000_000L) {
                        dropped++
                    } else {
                        playback.offer(pcm, localStamp)
                        accepted++
                        ageSum += maxOf(0L, age)
                    }
                    if (accepted + dropped >= 250) {
                        val mean = if (accepted > 0) ageSum / accepted / 1_000_000 else 0
                        Log.i("AndroidSideCar", "Audio capture-to-receive: ~${mean}ms, accepted=$accepted dropped=$dropped")
                        accepted = 0; dropped = 0; ageSum = 0
                    }
                }
            } catch (e: Exception) {
                if (active.get()) Log.w("AndroidSideCar", "Audio connection: ${e.javaClass.simpleName}: ${e.message}", e)
            } finally {
                try { socket?.close() } catch (_: Exception) {}
                socket = null
                playback?.close()
            }
            if (active.get()) {
                try { sleep(1000) } catch (_: InterruptedException) { break }
            }
        }
    }
}
