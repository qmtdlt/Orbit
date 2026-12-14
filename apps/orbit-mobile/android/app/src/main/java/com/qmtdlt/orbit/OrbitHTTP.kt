package com.qmtdlt.orbit

import android.util.Log
import java.io.IOException
import java.net.*
import java.util.concurrent.TimeUnit
import javax.net.ssl.*
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.*
import kotlinx.serialization.json.*
import okhttp3.*
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import okio.BufferedSink

class Invitation(input: String) {
    val origin: String
    val token: String
    init {
        val url = runCatching { URI(input.trim()) }.getOrNull()
        if (url == null || !url.scheme.equals("https", true) || url.host.isNullOrEmpty() ||
            url.userInfo != null || url.query != null || url.rawPath !in listOf("", "/") ||
            url.rawFragment?.startsWith("pair=") != true || url.port == 0 || url.port > 65535)
            fail("请使用电脑生成的完整 HTTPS 配对链接。")
        token = url.rawFragment.drop(5)
        if (!token.matches(Regex("[a-zA-Z0-9_-]+"))) fail("配对链接缺少有效邀请码。")
        origin = "https://${url.rawAuthority}"
    }
}

object OrbitHTTP {
    private val pairingSession by lazy { makeSession() }
    data class Reply(val data: ByteArray, val status: Int, val mime: String?)
    fun route(path: String): String {
        val parts = path.split("/").toMutableList()
        if (parts.size >= 3 && parts[1] in listOf("projects", "sessions")) parts[2] = "{id}"
        if (parts.size == 5 && parts[3] == "images") parts[4] = "{image}"
        return parts.joinToString("/")
    }
    fun makeSession(endpoint: OrbitEndpoint? = null): OkHttpClient {
        val builder = NoRedirect.urlSession(OkHttpClient.Builder())
            .retryOnConnectionFailure(false).cookieJar(CookieJar.NO_COOKIES)
            .readTimeout(105, TimeUnit.SECONDS).writeTimeout(105, TimeUnit.SECONDS)
            .connectTimeout(10, TimeUnit.SECONDS)
        if (endpoint != null) NoRedirect.urlSession(builder, endpoint)
        return builder.build()
    }
    fun readTimeout(path: String, body: JsonObject?): Long? = when (route(path)) {
        "v1/host" -> if (body == null) 7000L else null
        "v1/sessions/{id}/images/{image}" -> if (body == null) 45000L else null
        "v1/sessions/{id}/reply-image" -> if (body != null) 45000L else null
        "v1/sessions/{id}/outbox/file" -> if (body != null) 105000L else null
        "v1/conversations", "v1/projects", "v1/projects/{id}/sessions" -> if (body == null) 30000L else null
        "v1/sessions/{id}/live" -> if (body != null) 32000L else null
        "v1/sessions/{id}/side" -> if (body?.get("action")?.jsonPrimitive?.content == "read") 15000L else null
        "v1/sessions/{id}/writer" -> if (body == null) 15000L else null
        "v1/sessions/{id}/updates" -> if (body == null) null else if (body["cursor"]?.jsonPrimitive?.content.isNullOrEmpty()) 45000L else 15000L
        else -> null
    }
    fun retryBody(path: String, body: JsonObject?) =
        if (route(path) == "v1/sessions/{id}/live" && body != null) JsonObject(body + ("after" to JsonPrimitive(0))) else body

    fun connectionMessage(error: IOException) = when (error) {
        is LANNotFound -> "局域网内未找到这台电脑。"
        is SSLPeerUnverifiedException -> "无法验证电脑的 HTTPS 证书，请检查 Tailscale 和电脑端口。"
        is SSLHandshakeException -> if (error.cause is java.security.cert.CertificateException)
            "无法验证电脑的 HTTPS 证书，请检查配对和公钥指纹。" else "与电脑建立 TLS 连接失败。"
        is java.io.InterruptedIOException -> "等待电脑响应超时。"
        is UnknownHostException, is NoRouteToHostException -> "当前网络不可用，请检查局域网和 Tailscale。"
        else -> "到电脑的连接中断（${error.javaClass.simpleName}）。"
    }

    suspend inline fun <reified T> pair(path: String, body: JsonObject, origin: String): T {
        val data = fetch(path, body, origin).data
        return json.decodeFromString(data.decodeToString())
    }

    // A command which lost its response must not be replayed, even after a 503.
    private class Transfer(private val data: ByteArray, private val mime: String) : RequestBody() {
        override fun isOneShot() = true
        override fun contentType() = mime.toMediaType()
        override fun contentLength() = data.size.toLong()
        override fun writeTo(sink: BufferedSink) { sink.write(data) }
    }
    suspend fun fetch(path: String, body: JsonObject?, origin: String, ticket: String? = null,
                      session: OkHttpClient = pairingSession, timeout: Long = 105000,
                      pairedOrigin: String = origin, audio: ByteArray? = null): Reply = withContext(Dispatchers.IO) {
        val base = URI(origin)
        if (base.scheme != "https" || base.host == null || base.userInfo != null || base.rawQuery != null ||
            base.rawFragment != null || base.rawPath !in listOf("", "/") ||
            path.split('/').any { it.isBlank() || it == "." || it == ".." || it.any { c -> c in "?#\\%" } })
            fail("电脑地址无效。")
        val req = Request.Builder().url(origin.trimEnd('/') + "/" + path)
        if (ticket != null) req.header("Cookie", "__Host-orbit-device=$ticket")
        if (body != null || audio != null) {
            req.header("Origin", pairedOrigin).header("X-Orbit-Permissions", "1")
            req.post(if (audio != null) Transfer(audio, "audio/mp4") else Transfer(body.toString().toByteArray(), "application/json"))
        }
        val call = session.newCall(req.build())
        call.timeout().timeout(timeout, TimeUnit.MILLISECONDS)
        suspendCancellableCoroutine { cont ->
            cont.invokeOnCancellation { call.cancel() }
            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    if (!call.isCanceled()) Log.w("Orbit", "${route(path)} ${e.javaClass.simpleName}")
                    cont.resumeWithException(e)
                }
                override fun onResponse(call: Call, response: Response) {
                    val result = runCatching {
                        response.use {
                            val bytes = it.body?.bytes() ?: byteArrayOf()
                            if (!it.isSuccessful) {
                                val detail = runCatching { json.parseToJsonElement(bytes.decodeToString()).jsonObject }.getOrNull()
                                throw OrbitFailure(detail?.get("error")?.jsonPrimitive?.contentOrNull ?: "连接失败（HTTP ${it.code}）",
                                    it.code, detail?.get("code")?.jsonPrimitive?.contentOrNull)
                            }
                            Reply(bytes, it.code, it.header("Content-Type")?.substringBefore(';'))
                        }
                    }
                    cont.resumeWith(result)
                }
            })
        }
    }
}
