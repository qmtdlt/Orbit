package com.qmtdlt.orbit

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import java.io.File
import java.security.KeyStore
import java.security.MessageDigest
import java.util.Base64
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlinx.coroutines.CancellationException
import kotlinx.serialization.*
import kotlinx.serialization.json.*

class OrbitFailure(override val message: String, val status: Int = 0, val code: String? = null) : Exception(message)
fun fail(message: String): Nothing = throw OrbitFailure(message)
fun Throwable.reason(): String = when (this) {
    is CancellationException -> throw this
    is OrbitFailure -> message
    is SerializationException -> "电脑响应格式不正确，请检查 Orbit Core 版本。"
    is java.io.IOException -> OrbitHTTP.connectionMessage(this)
    else -> localizedMessage ?: "操作失败，请重试。"
}

fun uuid(): String = UUID.randomUUID().toString()
fun ByteArray.sha256() = MessageDigest.getInstance("SHA-256").digest(this)
fun ByteArray.hex() = joinToString("") { "%02x".format(it) }
fun ByteArray.base64(): String = Base64.getEncoder().encodeToString(this)
fun String.unbase64(): ByteArray = Base64.getDecoder().decode(this)
fun String.digest() = toByteArray().sha256().hex()

@OptIn(ExperimentalSerializationApi::class)
val json = Json { ignoreUnknownKeys = true; explicitNulls = false; encodeDefaults = true; coerceInputValues = true }
inline fun <reified T> T.wire(): JsonElement = json.encodeToJsonElement(this)
inline fun <reified T> JsonElement.decode(): T = json.decodeFromJsonElement(this)
private fun valueOf(value: Any?): JsonElement = when (value) {
    null -> JsonNull
    is JsonElement -> value
    is String -> JsonPrimitive(value)
    is Number -> JsonPrimitive(value)
    is Boolean -> JsonPrimitive(value)
    is Map<*, *> -> buildJsonObject { value.forEach { (k, v) -> if (v != null) put(k as String, valueOf(v)) } }
    is Iterable<*> -> JsonArray(value.map(::valueOf))
    else -> error("请先用 wire() 编码对象 ${value.javaClass.simpleName}")
}
fun fields(vararg values: Pair<String, Any?>): JsonObject = valueOf(values.toMap()).jsonObject

// Keep separate pairings and accounts in the authenticated data, even when
// two files have identical contents. No tickets or private keys in filenames.
class Vault(context: Context) {
    private val root = File(context.noBackupFilesDir, "vault")
    private val alias = "com.qmtdlt.orbit.v1"
    private val secret: SecretKey by lazy {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        store.getKey(alias, null) as? SecretKey ?: KeyGenerator.getInstance("AES", "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256).build())
            generateKey()
        }
    }

    fun query(key: String) = File(root, key.digest())
    inline fun <reified T> load(key: String): T? = runCatching { read<T>(key) }.getOrNull()
    inline fun <reified T> read(key: String): T? = readBytes(key)?.let { json.decodeFromString<T>(it.decodeToString()) }
    inline fun <reified T> save(item: T, key: String) = writeBytes(key, json.encodeToString(item).toByteArray())
    fun remove(key: String) { runCatching { delete(key) } }
    fun delete(key: String) = erase(query(key))
    @Synchronized fun erase(file: File) {
        AtomicFile(file).delete()
        if (file.exists()) fail("无法删除本机配置，请解锁后重试。")
    }

    fun writeBytes(key: String, bytes: ByteArray, file: File = query(key)) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, secret)
        cipher.updateAAD(key.toByteArray())
        val encrypted = cipher.doFinal(bytes)
        synchronized(this) {
            file.parentFile?.mkdirs()
            val atomic = AtomicFile(file)
            val output = atomic.startWrite()
            try {
                output.write(cipher.iv)
                output.write(encrypted)
                atomic.finishWrite(output)
            } catch (e: Exception) {
                atomic.failWrite(output)
                throw e
            }
        }
    }

    fun readBytes(key: String, file: File = query(key)): ByteArray? {
        val data = synchronized(this) {
            try { AtomicFile(file).readFully() } catch (_: java.io.FileNotFoundException) { return null }
        }
        if (data.size < 28) fail("本机资料损坏。")
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, secret, GCMParameterSpec(128, data, 0, 12))
        cipher.updateAAD(key.toByteArray())
        return cipher.doFinal(data, 12, data.size - 12)
    }
}
