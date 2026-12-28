package dev.androidsidecar.viewer

import android.util.Base64
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.EOFException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** A pairing code lives only in the current viewer session. */
internal class WirelessEndpoint(val host: String, val code: String)

internal class StreamConnection private constructor(
    val socket: Socket, val input: InputStream, val output: OutputStream
) {
    companion object {
        fun open(endpoint: WirelessEndpoint?, service: Byte, usbPort: Int,
                 direct: DirectUsbBridge? = null, onSocket: (Socket) -> Unit): StreamConnection {
            if (direct != null) {
                val socket = direct.openChannel(service.toInt())
                onSocket(socket)
                return StreamConnection(socket, socket.getInputStream(), socket.getOutputStream())
            }
            val socket = Socket()
            onSocket(socket)
            try {
                socket.tcpNoDelay = true
                socket.connect(InetSocketAddress(endpoint?.host ?: "127.0.0.1",
                    if (endpoint == null) usbPort else 47825), 3000)
                if (endpoint == null) return StreamConnection(socket, socket.getInputStream(), socket.getOutputStream())
                socket.soTimeout = 8000
                val secret = Base64.decode(endpoint.code, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
                require(secret.size == 32) { "Invalid wireless pairing code" }
                val input = DataInputStream(socket.getInputStream())
                val output = DataOutputStream(socket.getOutputStream())
                val nonce = ByteArray(32).also { SecureRandom().nextBytes(it) }
                val prefix = "ASC1".toByteArray() + byteArrayOf(service) + nonce
                output.write(prefix + hmac(secret, prefix))
                output.flush()
                val serverNonce = ByteArray(32).also { input.readFully(it) }
                val tag = ByteArray(32).also { input.readFully(it) }
                val transcript = prefix + serverNonce
                require(MessageDigest.isEqual(tag, hmac(secret, transcript))) { "Mac authentication failed" }
                output.write(hmac(secret, "finish".toByteArray() + transcript))
                output.flush()
                val prk = hmac(nonce + serverNonce, secret)
                val info = "AndroidSideCar wireless v1".toByteArray() + byteArrayOf(service)
                val first = hmac(prk, info + byteArrayOf(1))
                val second = hmac(prk, first + info + byteArrayOf(2))
                socket.soTimeout = 0
                return StreamConnection(socket, RecordInput(input, second), RecordOutput(output, first))
            } catch (e: Exception) {
                try { socket.close() } catch (_: Exception) {}
                throw e
            }
        }

        private fun hmac(key: ByteArray, data: ByteArray): ByteArray =
            Mac.getInstance("HmacSHA256").run {
                init(SecretKeySpec(key, "HmacSHA256"))
                doFinal(data)
            }
    }
}

private const val RECORD_SIZE = 32768

private fun crypt(mode: Int, key: ByteArray, counter: Long, data: ByteArray): ByteArray {
    check(counter >= 0) { "Wireless session expired" }
    val nonce = ByteBuffer.allocate(12).putInt(0).putLong(counter).array()
    return Cipher.getInstance("AES/GCM/NoPadding").run {
        init(mode, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        doFinal(data)
    }
}

private class RecordInput(private val source: DataInputStream, private val key: ByteArray) : InputStream() {
    private var counter = 0L
    private var buffer = ByteArray(0)
    private var position = 0

    override fun read(): Int {
        val one = ByteArray(1)
        return if (read(one, 0, 1) < 0) -1 else one[0].toInt() and 255
    }

    override fun read(destination: ByteArray, offset: Int, length: Int): Int {
        if (length == 0) return 0
        if (position == buffer.size) {
            val size = try { source.readInt() } catch (_: EOFException) { return -1 }
            require(size in 17..RECORD_SIZE + 16) { "Invalid wireless record" }
            val encrypted = ByteArray(size).also { source.readFully(it) }
            buffer = crypt(Cipher.DECRYPT_MODE, key, counter++, encrypted)
            position = 0
        }
        val count = minOf(length, buffer.size - position)
        System.arraycopy(buffer, position, destination, offset, count)
        position += count
        return count
    }
}

private class RecordOutput(private val sink: DataOutputStream, private val key: ByteArray) : OutputStream() {
    private var counter = 0L
    override fun write(value: Int) = write(byteArrayOf(value.toByte()), 0, 1)

    @Synchronized
    override fun write(data: ByteArray, offset: Int, length: Int) {
        var position = offset
        val end = offset + length
        while (position < end) {
            val next = minOf(end, position + RECORD_SIZE)
            val encrypted = crypt(Cipher.ENCRYPT_MODE, key, counter++, data.copyOfRange(position, next))
            val packet = ByteBuffer.allocate(4 + encrypted.size).putInt(encrypted.size).put(encrypted).array()
            sink.write(packet)
            position = next
        }
    }

    override fun flush() = sink.flush()
}
