package com.qmtdlt.orbit

import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.Socket
import java.nio.ByteBuffer
import java.security.SecureRandom
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import org.bouncycastle.crypto.digests.SHA256Digest
import org.bouncycastle.crypto.generators.HKDFBytesGenerator
import org.bouncycastle.crypto.modes.ChaCha20Poly1305
import org.bouncycastle.crypto.params.*
import org.bouncycastle.crypto.signers.Ed25519Signer

internal class ClipIdentity(val root: String, val key: String, val sign: (ByteArray) -> String)

@Serializable private data class ClipHello(val key: String, val ephemeral: String)
@Serializable private data class ClipProof(val signature: String)

private const val version = "orbit-clip-v1"
private const val handshakeLimit = 4096
private const val packetLimit = 524288

/** One reader and one serialized writer per authenticated connection. Never reuse a session on reconnect. */
internal class ClipWire(private val socket: Socket) {
    private val input = DataInputStream(socket.getInputStream().buffered())
    private val output = DataOutputStream(socket.getOutputStream().buffered())
    private val writer = Mutex()
    private lateinit var transmit: Direction
    private lateinit var receive: Direction

    private class Direction(val key: ByteArray, val encrypt: Boolean) {
        private var sequence = 0L
        fun transform(data: ByteArray): ByteArray {
            require(sequence >= 0L && (encrypt || data.size >= 16))
            val nonce = ByteBuffer.allocate(12).putInt(0).putLong(sequence++).array()
            val cipher = ChaCha20Poly1305()
            cipher.init(encrypt, AEADParameters(KeyParameter(key), 128, nonce))
            val bytes = ByteArray(cipher.getOutputSize(data.size))
            val n = cipher.processBytes(data, 0, data.size, bytes, 0)
            require(n + cipher.doFinal(bytes, n) == bytes.size)
            return bytes
        }
    }

    private fun frame(limit: Int): ByteArray {
        val n = input.readInt()
        require(n in 1..limit)
        return ByteArray(n).also { input.readFully(it) }
    }
    private fun write(bytes: ByteArray, limit: Int) {
        require(bytes.size in 1..limit)
        output.writeInt(bytes.size)
        output.write(bytes)
        output.flush()
    }
    private inline fun <reified T> exchange(data: T): T {
        write(json.encodeToString(data).encodeToByteArray(), handshakeLimit)
        return strictWire.decodeFromString(frame(handshakeLimit).decodeToString(throwOnInvalidSequence = true))
    }

    fun authenticate(local: ClipIdentity, expectedKey: String?, authorized: (String) -> Boolean): String {
        val ephemeral = X25519PrivateKeyParameters(SecureRandom())
        val me = ClipHello(local.key, ephemeral.generatePublicKey().encoded.base64())
        val other = exchange(me)
        require(other.key != local.key && (expectedKey == null || other.key == expectedKey) && authorized(other.key))
        val remote = other.ephemeral.unbase64()
        val publicKey = other.key.unbase64()
        require(remote.size == 32 && remote.base64() == other.ephemeral && publicKey.size == 32 && publicKey.base64() == other.key)
        val initiator = expectedKey != null
        val a = if (initiator) me else other
        val b = if (initiator) other else me
        val transcript = "$version:${local.root}:${a.key}:${a.ephemeral}:${b.key}:${b.ephemeral}".encodeToByteArray()
        val secret = ByteArray(32)
        val keys = ByteArray(64)
        try {
            ephemeral.generateSecret(X25519PublicKeyParameters(remote, 0), secret, 0)
            val proof = exchange(ClipProof(local.sign(transcript))).signature.unbase64()
            require(proof.size == 64 && Ed25519Signer().run {
                init(false, Ed25519PublicKeyParameters(publicKey, 0))
                update(transcript, 0, transcript.size)
                verifySignature(proof)
            })
            HKDFBytesGenerator(SHA256Digest()).apply {
                init(HKDFParameters(secret, transcript.sha256(), version.encodeToByteArray()))
                generateBytes(keys, 0, keys.size)
            }
            val first = keys.copyOfRange(0, 32)
            val second = keys.copyOfRange(32, 64)
            transmit = Direction(if (initiator) first else second, true)
            receive = Direction(if (initiator) second else first, false)
        } finally {
            keys.fill(0)
            secret.fill(0)
        }
        return other.key
    }

    suspend fun read(): ClipMessage = withContext(Dispatchers.IO) {
        strictWire.decodeFromString<ClipMessage>(receive.transform(frame(packetLimit)).decodeToString(throwOnInvalidSequence = true))
    }
    suspend fun send(message: ClipMessage) = writer.withLock {
        withContext(Dispatchers.IO) {
            try {
                write(transmit.transform(json.encodeToString(message).encodeToByteArray()), packetLimit)
            } catch (e: Exception) {
                close()
                throw e
            }
        }
    }
    fun close() { runCatching { socket.close() } }
}
