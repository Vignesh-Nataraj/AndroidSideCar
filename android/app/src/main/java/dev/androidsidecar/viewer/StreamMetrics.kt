package dev.androidsidecar.viewer

import android.os.SystemClock
import java.nio.ByteBuffer

/** Estimates capture-to-surface submission using a round-trip clock exchange. */
internal class StreamMetrics(private val send: (Int, ByteArray) -> Unit) {
    @Volatile private var offset = Long.MIN_VALUE
    @Volatile private var rtt = Long.MAX_VALUE
    private var lastPing = 0L
    private var lastReport = SystemClock.elapsedRealtimeNanos()
    private var frames = 0
    private var dropped = 0

    fun ping() {
        val now = SystemClock.elapsedRealtimeNanos()
        if (lastPing != 0L && now - lastPing < 2_000_000_000L) return
        lastPing = now
        send(13, ByteBuffer.allocate(8).putLong(now).array())
    }

    fun pong(data: ByteArray) {
        require(data.size == 16)
        val fields = ByteBuffer.wrap(data)
        val sent = fields.long
        val remote = fields.long
        val now = SystemClock.elapsedRealtimeNanos()
        val elapsed = now - sent
        if (elapsed in 0..1_000_000_000L) {
            offset = remote - (sent + elapsed / 2)
            rtt = elapsed
        }
    }

    @Synchronized
    fun surface(stampUs: Long, discarded: Int, rendered: Boolean) {
        if (rendered) frames++
        dropped += discarded + if (rendered) 0 else 1
        val now = SystemClock.elapsedRealtimeNanos()
        val elapsed = now - lastReport
        val clockOffset = offset
        if (elapsed < 1_000_000_000L || clockOffset == Long.MIN_VALUE) return
        val age = now + clockOffset - stampUs * 1000
        if (age in 0..5_000_000_000L) {
            val fps10 = (frames * 10_000_000_000L / elapsed).toInt()
            send(15, ByteBuffer.allocate(16)
                .putInt((rtt / 1_000_000).toInt())
                .putInt((age / 1_000_000).toInt())
                .putInt(fps10.coerceIn(0, 1200)).putInt(dropped).array())
        }
        frames = 0
        dropped = 0
        lastReport = now
    }
}
