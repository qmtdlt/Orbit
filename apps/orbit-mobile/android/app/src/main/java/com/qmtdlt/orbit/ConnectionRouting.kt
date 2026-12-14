package com.qmtdlt.orbit

import android.content.Context
import android.net.Network
import android.os.SystemClock
import androidx.compose.runtime.*
import java.io.IOException
import java.net.Proxy
import java.net.SocketTimeoutException
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.security.interfaces.ECPublicKey
import javax.net.ssl.*
import kotlinx.coroutines.*
import kotlinx.serialization.Serializable
import okhttp3.OkHttpClient

@Serializable enum class ConnectionPolicy(val title: String) {
    automatic("智能选择"), lanOnly("仅局域网"), tailscaleOnly("仅 Tailscale");

    data class Plan(val lan: LANIdentity?, val remote: OrbitEndpoint?)
    fun plan(origin: String, lan: LANIdentity?, localInterface: () -> Boolean): Plan {
        val local = lan?.takeIf { this != tailscaleOnly && localInterface() }
        val remote = if (this == lanOnly) null else OrbitEndpoint(origin)
        if (local == null && remote == null) fail("请连接到和电脑相同的局域网。")
        return Plan(local, remote)
    }
}

@Serializable data class LANIdentity(val key: String, val port: Int, val addresses: List<String> = emptyList(), val lastAddress: String? = null) {
    val candidates get() = (listOfNotNull(lastAddress) + addresses).distinct()
    companion object {
        fun from(info: Map<String, String>, previous: LANIdentity? = null): LANIdentity? {
            val key = info["lanKey"]?.takeIf { it.matches(Regex("[a-f0-9]{64}")) } ?: return null
            val port = info["lanPort"]?.toIntOrNull()?.takeIf { it in 1..65535 } ?: return null
            return LANIdentity(key, port, info["lanAddresses"].orEmpty().split(',').filter(String::isNotEmpty).take(8),
                previous?.takeIf { it.key == key }?.lastAddress)
        }
    }
}

data class OrbitEndpoint(val url: String, val key: String? = null, val network: Network? = null) {
    val isLAN get() = key != null
    val label get() = if (isLAN) "局域网" else "Tailscale"
}

object NoRedirect {
    fun urlSession(builder: OkHttpClient.Builder) = builder.followRedirects(false).followSslRedirects(false)
    fun urlSession(builder: OkHttpClient.Builder, endpoint: OrbitEndpoint): OkHttpClient.Builder {
        val pin = endpoint.key ?: return builder
        val trust = object : X509TrustManager {
            override fun getAcceptedIssuers() = emptyArray<X509Certificate>()
            override fun checkClientTrusted(chain: Array<X509Certificate>, authType: String) {
                throw CertificateException()
            }
            override fun checkServerTrusted(chain: Array<X509Certificate>, authType: String) {
                val leaf = chain.firstOrNull() ?: throw CertificateException()
                leaf.checkValidity()
                val ec = leaf.publicKey as? ECPublicKey ?: throw CertificateException()
                if (ec.params.curve.field.fieldSize != 256) throw CertificateException()
                // Core pins the uncompressed ANSI X9.63 point, not SubjectPublicKeyInfo.
                fun coordinate(n: java.math.BigInteger) = (ByteArray(32) + n.toByteArray()).takeLast(32).toByteArray()
                val point = byteArrayOf(4) + coordinate(ec.w.affineX) + coordinate(ec.w.affineY)
                if (point.sha256().hex() != pin) throw CertificateException("局域网电脑公钥不匹配")
                leaf.verify(ec)
            }
        }
        val ssl = SSLContext.getInstance("TLS").apply { init(null, arrayOf<TrustManager>(trust), null) }
        // Keep OkHttp's IP subjectAltName verifier enabled.
        return builder.proxy(Proxy.NO_PROXY).socketFactory(requireNotNull(endpoint.network).socketFactory)
            .sslSocketFactory(ssl.socketFactory, trust)
    }
}

class HostSessions(val endpoint: OrbitEndpoint) {
    enum class Channel {
        live, history, other;
        companion object {
            fun forPath(path: String) = when (OrbitHTTP.route(path)) {
                "v1/sessions/{id}/live" -> live
                "v1/sessions/{id}/updates", "v1/sessions/{id}/writer" -> history
                else -> other
            }
        }
    }
    private val readers = mutableMapOf<Channel, OkHttpClient>()
    val transfers by lazy { OrbitHTTP.makeSession(endpoint) }
    suspend fun checkReady(timeout: Long) {
        try {
            val result = OrbitHTTP.fetch("orbit/ready", null, endpoint.url, session = reader(Channel.other), timeout = timeout)
            if (result.status != 204) throw IOException(OrbitFailure("电脑未返回就绪状态。", result.status))
        } catch (e: OrbitFailure) {
            if (endpoint.isLAN || e.status != 404) throw IOException(e)
        }
    }
    fun reader(channel: Channel) = readers.getOrPut(channel) { OrbitHTTP.makeSession(endpoint) }
    fun retire(channel: Channel, reader: OkHttpClient) { if (readers[channel] === reader) readers.remove(channel) }
    fun cancelReads(only: Channel? = null) {
        readers.forEach { (channel, client) -> if (only == null || channel == only) client.dispatcher.cancelAll() }
    }
}

// All routing state is confined to Main. Only unauthenticated readiness probes race.
class HostRouter(private val context: Context, private val scope: CoroutineScope) {
    var label by mutableStateOf<String?>(null)
        private set
    var active: HostSessions? = null
        private set
    var generation = 0
        private set
    private var nextDiscovery = 0L
    private var selection: Selection? = null
    private var healthCheck: Job? = null

    private class Selection(context: Context) {
        val discovery = LANDiscovery(context)
        val probes = mutableMapOf<String, Job>()
        val tried = mutableSetOf<String>()
        val result = CompletableDeferred<HostSessions>()
        var deadline: Job? = null
        var acceptingLAN = true
        var failure: Exception? = null
    }
    fun reset() {
        generation++
        healthCheck?.cancel()
        healthCheck = null
        selection?.let { finish(it, null) }
        active?.cancelReads()
        active = null
        label = null
        nextDiscovery = 0
    }
    fun connected(sessions: HostSessions) {
        if (active !== sessions) return
        healthCheck?.cancel()
        healthCheck = null
        label = sessions.endpoint.label
    }
    fun failed(sessions: HostSessions, invalidate: Boolean) {
        if (active !== sessions) return
        label = null
        if (invalidate) reset()
    }
    fun checkAfterStall(sessions: HostSessions, onLoss: () -> Unit) {
        if (sessions !== active || healthCheck?.isActive == true) return
        healthCheck = scope.launch {
            try { sessions.checkReady(if (sessions.endpoint.isLAN) 1200 else 2000) }
            catch (_: Exception) { if (isActive && active === sessions) onLoss() }
        }
    }
    suspend fun sessions(host: PairedHost): HostSessions {
        currentCoroutineContext().ensureActive()
        active?.let {
            if (!it.endpoint.isLAN) considerLAN(host)
            return it
        }
        selection?.let { return it.result.await() }
        val plan = host.policy.plan(host.credentials.origin, host.lan) { LANDiscovery.hasLAN(context) }
        if (plan.lan == null) return HostSessions(requireNotNull(plan.remote)).also { active = it }
        val attempt = discover(plan.lan)
        plan.remote?.let { probe(it, attempt) }
        return attempt.result.await()
    }
    fun considerLAN(host: PairedHost, force: Boolean = false) {
        val lan = host.lan ?: return
        if (active?.endpoint?.isLAN != false || host.policy != ConnectionPolicy.automatic ||
            (!force && SystemClock.elapsedRealtime() < nextDiscovery)) return
        if (force) selection?.let { finish(it, null) }
        if (selection != null) return
        nextDiscovery = SystemClock.elapsedRealtime() + 60_000
        if (LANDiscovery.hasLAN(context)) discover(lan)
    }
    private fun discover(lan: LANIdentity): Selection {
        val attempt = Selection(context)
        selection = attempt
        nextDiscovery = SystemClock.elapsedRealtime() + 60_000
        lan.candidates.mapNotNull { LANDiscovery.localURL(context, it, lan.port, lan.key) }.forEach { probe(it, attempt) }
        attempt.discovery.start(lan.key, lan.port) { if (selection === attempt && attempt.acceptingLAN) probe(it, attempt) }
        attempt.deadline = scope.launch {
            delay(1500)
            attempt.acceptingLAN = false
            attempt.discovery.stop()
            finishIfIdle(attempt)
            delay(2500)
            attempt.failure = SocketTimeoutException()
            finish(attempt, null)
        }
        return attempt
    }
    private fun probe(endpoint: OrbitEndpoint, attempt: Selection) {
        if (!attempt.tried.add(endpoint.url)) return
        attempt.probes[endpoint.url] = scope.launch {
            val sessions = HostSessions(endpoint)
            try {
                sessions.checkReady(if (endpoint.isLAN) 1200 else 4000)
                if (!isActive || selection !== attempt) return@launch
                val previous = active
                active = sessions
                connected(sessions)
                if (endpoint.isLAN) {
                    finish(attempt, sessions)
                    previous?.cancelReads(HostSessions.Channel.live)
                } else resume(attempt, sessions)
            } catch (e: Exception) {
                // Retain a LAN probe error when there is no remote result to report.
                if (isActive && (!endpoint.isLAN || (e is IOException && attempt.failure == null))) attempt.failure = e
            } finally {
                attempt.probes.remove(endpoint.url)
                finishIfIdle(attempt)
            }
        }
    }
    private fun finishIfIdle(attempt: Selection) {
        if (!attempt.acceptingLAN && attempt.probes.isEmpty()) {
            if (attempt.tried.isEmpty()) attempt.failure = LANNotFound()
            finish(attempt, null)
        }
    }
    private fun finish(attempt: Selection, winner: HostSessions?) {
        if (selection !== attempt) return
        selection = null
        attempt.deadline?.cancel()
        attempt.discovery.stop()
        attempt.probes.values.toList().forEach { it.cancel() }
        resume(attempt, winner)
    }
    private fun resume(attempt: Selection, winner: HostSessions?) {
        if (winner == null) attempt.result.completeExceptionally(attempt.failure ?: IOException())
        else attempt.result.complete(winner)
    }
}

internal class LANNotFound : IOException()
