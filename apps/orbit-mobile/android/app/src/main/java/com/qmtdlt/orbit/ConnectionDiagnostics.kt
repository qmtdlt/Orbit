package com.qmtdlt.orbit

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.SystemClock
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.io.IOException
import java.io.InterruptedIOException
import java.net.ConnectException
import java.net.InetSocketAddress
import java.net.NoRouteToHostException
import java.net.Proxy
import java.net.UnknownHostException
import java.security.cert.CertificateException
import java.time.OffsetDateTime
import java.time.format.DateTimeFormatter
import javax.net.ssl.SSLException
import javax.net.ssl.SSLPeerUnverifiedException
import kotlinx.coroutines.*
import okhttp3.Call
import okhttp3.EventListener

// Only fixed descriptions and numeric status codes can enter a shared report.
// Exception messages may contain addresses, server responses or invitation data.
internal fun connectionIssue(error: Throwable): String {
    val http = (error as? OrbitFailure) ?: (error.cause as? OrbitFailure)
    if (http != null && http.status > 0) return "HTTP ${http.status}"
    return when {
        error is LANNotFound -> "未找到这台电脑"
        error is UnknownHostException -> "域名解析失败"
        error is NoRouteToHostException -> "没有可用网络路由"
        error is ConnectException -> "无法建立连接"
        error is SSLPeerUnverifiedException || error.cause is CertificateException -> "证书校验失败"
        error is SSLException -> "TLS 连接失败"
        error is InterruptedIOException -> "请求超时或中断"
        error is IOException -> "网络连接中断"
        else -> "请求未完成"
    }
}

private fun networkSummary(context: Context): String = runCatching {
    val manager = requireNotNull(context.getSystemService(ConnectivityManager::class.java))
    val caps = manager.getNetworkCapabilities(manager.activeNetwork) ?: return@runCatching "未发现默认网络"
    buildList {
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) add("Wi-Fi")
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) add("移动网络")
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) add("有线网络")
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) add("系统 VPN 可见")
        else add("默认网络未显示 VPN")
    }.joinToString(" · ")
}.getOrDefault("网络状态未知")

internal class ConnectionReport(private val context: Context, policy: ConnectionPolicy, purpose: String) {
    private val start = SystemClock.elapsedRealtime()
    private val header = "Orbit Android ${BuildConfig.VERSION_NAME} · API ${Build.VERSION.SDK_INT} · $purpose · ${policy.title}\n" +
        OffsetDateTime.now().format(DateTimeFormatter.ISO_OFFSET_DATE_TIME)
    private val events = ArrayDeque<String>()
    private var network = ""
    var details by mutableStateOf("")
        private set

    fun record(event: String) {
        val current = networkSummary(context)
        if (network != current) {
            network = current
            append(network)
        }
        append(event)
        details = events.joinToString("\n")
    }

    private fun append(value: String) {
        if (events.size == 12) events.removeFirst()
        events.addLast("+${SystemClock.elapsedRealtime() - start} ms  $value")
    }

    fun prompt() = """请只读排查下面的 Orbit 安卓连接问题。结合能访问的同一时段电脑端 Core 和 Tailscale 日志，
        |判断卡在网络选路、域名解析、HTTPS、提交申请还是等待管理端回复。区分事实和推断，给一个最有效的下一步。
        |系统 VPN 可见不代表 Tailscale 已连通，电脑缺少未配对接口日志也不能证明请求没到。不要修改配置或索取密钥。
        |
        |$header
        |最近网络 · $network
        |$details""".trimMargin()
}

// A timeout by itself doesn't say whether DNS, TCP, TLS or the server stalled.
private class ProbeProgress : EventListener() {
    @Volatile var stage = "准备请求"
    @Volatile var viaProxy = false
    override fun dnsStart(call: Call, domainName: String) { stage = "域名解析" }
    override fun connectStart(call: Call, inetSocketAddress: InetSocketAddress, proxy: Proxy) {
        viaProxy = proxy.type() != Proxy.Type.DIRECT
        stage = "建立连接"
    }
    override fun secureConnectStart(call: Call) { stage = "TLS 握手" }
    override fun requestHeadersStart(call: Call) { stage = "请求电脑入口" }
}

// Probe each permitted path independently. A healthy LAN must not mask a broken
// Tailscale connection. Never borrow the live chat router or send a device ticket.
private suspend fun probeConnections(context: Context, host: PairedHost, report: ConnectionReport): Unit = coroutineScope {
    report.record("开始检测电脑入口")
    suspend fun check(label: String, progress: ProbeProgress? = null, probe: suspend () -> String) {
        val started = SystemClock.elapsedRealtime()
        val result = try { probe() } catch (e: Exception) {
            currentCoroutineContext().ensureActive()
            (progress?.let { "${it.stage} · " } ?: "") + connectionIssue(e)
        }
        val path = if (progress?.viaProxy == true) "$label（经代理）" else label
        report.record("$path · $result（${SystemClock.elapsedRealtime() - started} ms）")
    }
    if (host.policy != ConnectionPolicy.lanOnly) launch {
        val progress = ProbeProgress()
        check("Tailscale", progress) {
            val remote = OrbitEndpoint(host.credentials.origin)
            val client = OrbitHTTP.makeSession(remote).newBuilder().eventListener(progress).build()
            val result = OrbitHTTP.fetch("orbit/ready", null, remote.url, session = client, timeout = 10000)
            if (result.status == 204) "已连通 · HTTP 204" else "响应异常 · HTTP ${result.status}"
        }
    }
    if (host.policy != ConnectionPolicy.tailscaleOnly) launch {
        check("局域网") {
            when {
                host.lan == null -> "缺少电脑的局域网身份"
                !LANDiscovery.hasLAN(context) -> "没有可用的局域网"
                else -> {
                    val router = HostRouter(context, this)
                    try {
                        router.sessions(host.copy(policy = ConnectionPolicy.lanOnly))
                        "已连通 · HTTP 204"
                    } finally { router.reset() }
                }
            }
        }
    }
}

@Composable internal fun DiagnosticRows(report: ConnectionReport, canCopy: Boolean = true) {
    val clipboard = LocalClipboardManager.current
    var copied by remember(report, report.details) { mutableStateOf(false) }
    Text(report.details, Modifier.padding(horizontal = 16.dp, vertical = 8.dp), color = Muted, fontSize = 13.sp, lineHeight = 18.sp)
    if (!canCopy) return
    FormRow(if (copied) "已复制，可粘贴到对话" else "复制诊断和提示词", icon = Icons.Rounded.ContentCopy, color = Blue, click = {
        clipboard.setText(AnnotatedString(report.prompt()))
        copied = true
    })
}

@Composable internal fun ConnectionCheck(core: Connection) {
    val scope = rememberCoroutineScope()
    var running by remember { mutableStateOf(false) }
    var report by remember { mutableStateOf<ConnectionReport?>(null) }
    FormRow(if (running) "正在检查连接…" else "连接诊断", color = Blue, click = {
        if (!running) {
            val host = core.record
            val next = ConnectionReport(core.store.app, host.policy, "电脑连接检测")
            report = next
            running = true
            scope.launch {
                try { probeConnections(core.store.app, host, next) }
                finally { running = false }
            }
        }
    }) { if (running) Spinner() }
    report?.let { DiagnosticRows(it, canCopy = !running) }
}
