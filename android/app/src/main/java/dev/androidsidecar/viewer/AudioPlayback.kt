package dev.androidsidecar.viewer

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTimestamp
import android.media.AudioTrack
import android.os.Build
import android.os.Process
import android.os.SystemClock
import android.util.Log
import java.util.ArrayDeque
import java.util.concurrent.LinkedBlockingDeque
import java.util.concurrent.atomic.AtomicBoolean

/** Keep queued PCM close to the live capture time. */
internal class AudioPlayback {
    private data class Packet(val bytes: ByteArray, val capturedAt: Long)
    private data class FrameTime(val first: Long, val end: Long, val capturedAt: Long)
    private val active = AtomicBoolean(true)
    private val packets = LinkedBlockingDeque<Packet>(2)
    private val track: AudioTrack
    private val thread: Thread

    init {
        val minimum = AudioTrack.getMinBufferSize(
            SAMPLE_RATE, AudioFormat.CHANNEL_OUT_STEREO, AudioFormat.ENCODING_PCM_16BIT)
        require(minimum > 0) { "Stereo PCM output unavailable" }
        val builder = AudioTrack.Builder()
            .setAudioAttributes(AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_GAME)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
            .setAudioFormat(AudioFormat.Builder()
                .setSampleRate(SAMPLE_RATE)
                .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO)
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
            .setBufferSizeInBytes(maxOf(minimum, 1024))
            .setTransferMode(AudioTrack.MODE_STREAM)
            .setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
        track = builder.build()
        try {
            // Some devices allocate a much larger buffer than requested.
            // Ask the active track for a smaller usable size after construction.
            val actualSize = track.setBufferSizeInFrames(minOf(track.bufferCapacityInFrames, INITIAL_BUFFER_FRAMES))
            Log.i("AndroidSideCar", "Audio output buffer requested=$INITIAL_BUFFER_FRAMES actual=$actualSize frames; performance=${track.performanceMode}")
            if (Build.VERSION.SDK_INT >= 31) {
                track.setStartThresholdInFrames(minOf(track.bufferSizeInFrames, 256))
            }
            track.play()
        } catch (e: Exception) { track.release(); throw e }
        thread = Thread({
            Process.setThreadPriority(Process.THREAD_PRIORITY_AUDIO)
            var writtenFrames = 0L
            var lastReport = 0L
            var lastTune = SystemClock.elapsedRealtimeNanos()
            var lastUnderruns = track.underrunCount
            var stableChecks = 0
            var requestedBuffer = INITIAL_BUFFER_FRAMES
            val frameTimes = ArrayDeque<FrameTime>()
            val timestamp = AudioTimestamp()
            try {
                while (active.get()) {
                    val packet = packets.takeFirst()
                    if (SystemClock.elapsedRealtimeNanos() - packet.capturedAt > MAX_AGE_NS) continue
                    val played = track.playbackHeadPosition.toLong() and 0xffffffffL
                    if (writtenFrames - played > MAX_TRACK_QUEUE_FRAMES) {
                        // Reset the output queue when it has fallen behind live audio.
                        track.pause()
                        track.flush()
                        writtenFrames = 0
                        frameTimes.clear()
                        track.play()
                    }
                    val firstFrame = writtenFrames
                    var offset = 0
                    while (active.get() && offset < packet.bytes.size) {
                        val written = track.write(packet.bytes, offset, packet.bytes.size - offset, AudioTrack.WRITE_BLOCKING)
                        if (written <= 0) break
                        offset += written
                        writtenFrames += written / BYTES_PER_FRAME
                    }
                    if (writtenFrames > firstFrame) {
                        frameTimes.addLast(FrameTime(firstFrame, writtenFrames, packet.capturedAt))
                    }
                    val now = SystemClock.elapsedRealtimeNanos()
                    if (now - lastTune >= 1_000_000_000L) {
                        lastTune = now
                        val underruns = track.underrunCount
                        if (underruns > lastUnderruns) {
                            requestedBuffer = minOf(MAX_BUFFER_FRAMES, requestedBuffer + BUFFER_STEP_FRAMES)
                            val actual = track.setBufferSizeInFrames(minOf(track.bufferCapacityInFrames, requestedBuffer))
                            Log.i("AndroidSideCar", "Audio buffer increased to $actual frames after underruns")
                            stableChecks = 0
                        } else if (++stableChecks >= 20) {
                            requestedBuffer = maxOf(MIN_BUFFER_FRAMES, requestedBuffer - BUFFER_STEP_FRAMES)
                            track.setBufferSizeInFrames(minOf(track.bufferCapacityInFrames, requestedBuffer))
                            stableChecks = 0
                        }
                        lastUnderruns = underruns
                    }
                    if (now - lastReport >= 5_000_000_000L) {
                        lastReport = now
                        if (track.getTimestamp(timestamp)) {
                            val frame = timestamp.framePosition
                            val span = frameTimes.firstOrNull { frame >= it.first && frame < it.end }
                            if (span != null) {
                                val captured = span.capturedAt + (frame - span.first) * 1_000_000_000L / SAMPLE_RATE
                                val presented = timestamp.nanoTime + (now - System.nanoTime())
                                val ageMs = (presented - captured) / 1_000_000
                                Log.i("AndroidSideCar", "Audio capture-to-output timestamp: ~${ageMs}ms; buffer=${track.bufferSizeInFrames} frames")
                            }
                            while (frameTimes.isNotEmpty() && frameTimes.first.end <= frame) frameTimes.removeFirst()
                        }
                    }
                    // Limit diagnostic bookkeeping even if timestamps are unavailable.
                    while (frameTimes.size > 256) frameTimes.removeFirst()
                }
            } catch (_: InterruptedException) {
            } catch (e: IllegalStateException) {
                Log.w("AndroidSideCar", "Audio output stopped", e)
            } finally {
                try { track.pause(); track.flush() } catch (_: Exception) {}
                track.release()
            }
        }, "sidecar-audio")
        thread.start()
    }

    fun offer(data: ByteArray, capturedAt: Long = SystemClock.elapsedRealtimeNanos()) {
        if (!active.get() || data.size % BYTES_PER_FRAME != 0) return
        if (SystemClock.elapsedRealtimeNanos() - capturedAt > MAX_AGE_NS) return
        val packet = Packet(data, capturedAt)
        if (!packets.offerLast(packet)) {
            packets.pollFirst()
            packets.offerLast(packet)
        }
    }

    fun close() {
        active.set(false)
        thread.interrupt()
        try { thread.join(500) } catch (_: InterruptedException) { Thread.interrupted() }
    }

    companion object {
        private const val SAMPLE_RATE = 48_000
        private const val BYTES_PER_FRAME = 4
        private const val INITIAL_BUFFER_FRAMES = 768
        private const val MIN_BUFFER_FRAMES = 512
        private const val MAX_BUFFER_FRAMES = 1536
        private const val BUFFER_STEP_FRAMES = 256
        private const val MAX_TRACK_QUEUE_FRAMES = 2_400L
        const val MAX_AGE_NS = 120_000_000L
    }
}
