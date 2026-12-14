@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.qmtdlt.orbit

import android.annotation.SuppressLint
import android.content.Context
import android.view.inputmethod.InputMethodManager
import android.webkit.*
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import androidx.compose.ui.viewinterop.AndroidView
import java.io.ByteArrayInputStream
import java.net.URI
import kotlinx.coroutines.*

@Composable fun SSHTerminalScreen(core: Connection, close: () -> Unit) {
    var saved by remember { mutableStateOf<SSHProfile?>(null) }
    var attempt by remember { mutableStateOf<SSHProfile?>(null) }
    var destinations by remember { mutableStateOf<List<SSHDestination>>(emptyList()) }
    var attemptID by remember { mutableStateOf(uuid()) }
    var fingerprint by remember { mutableStateOf<String?>(null) }
    var connected by remember { mutableStateOf(false) }
    var ended by remember { mutableStateOf<String?>(null) }
    var warning by remember { mutableStateOf<String?>(null) }
    var editing by remember { mutableStateOf(false) }
    var confirmEdit by remember { mutableStateOf(false) }
    var loadError by remember { mutableStateOf<String?>(null) }
    val vault = core.store.vault
    fun connect(profile: SSHProfile) {
        attemptID = uuid()
        attempt = profile
        destinations = emptyList()
        fingerprint = null
        connected = false
        ended = null
        warning = null
        editing = false
    }
    fun load() {
        loadError = null
        try {
            saved = vault.read<SSHProfile>(core.record.sshKey)
            saved?.let(::connect) ?: run { editing = true }
        } catch (e: Exception) { loadError = e.reason() }
    }
    fun edit() {
        attemptID = uuid()
        editing = true
        connected = false
        fingerprint = null
    }
    fun forget() {
        vault.delete(core.record.sshKey)
        saved = null
        attempt = null
        core.store.workspace.schedule()
    }
    LaunchedEffect(core) { load() }
    LaunchedEffect(core.isPaired) { if (!core.isPaired) close() }
    val profile = attempt
    val destination = destinations.firstOrNull()
    val hash = fingerprint
    val id = attemptID
    val inTerminal = loadError == null && !editing && profile != null && destination != null && hash == null
    val darkChrome = Color(0xff141416)
    OrbitTheme(dark = inTerminal || isSystemInDarkTheme()) {
        Column(Modifier.fillMaxSize().background(if (inTerminal) Color.Black else Group)) {
            Box(Modifier.fillMaxWidth().background(if (inTerminal) darkChrome else Color.Transparent), contentAlignment = Alignment.Center) {
                TopBar(if (editing) "SSH 配置" else if (destination != null && hash == null) "" else core.name, close, true) {
                    if (!editing && profile != null) ActionIcon(Icons.Rounded.Settings, "修改配置") {
                        if (connected) confirmEdit = true else edit()
                    }
                }
                if (!editing && destination != null && hash == null) Column(Modifier.padding(horizontal = 70.dp),
                    horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(core.name, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text("SSH · ${destination.label}", fontSize = 12.sp, color = Muted)
                }
            }
            when {
                loadError != null -> EmptyView("无法读取 SSH 配置", loadError.orEmpty(), Icons.Rounded.Lock) { LinkText("重试", click = ::load) }
                editing -> SSHSettings(core, saved, profile, ::connect, ::forget)
                profile == null -> Spinner()
                destination == null && ended != null -> EmptyView("局域网不可用", ended.orEmpty(), Icons.Rounded.WifiOff) {
                    LinkText("重新连接", Blue) { connect(profile) }
                    LinkText("修改配置", click = ::edit)
                }
                destination == null -> {
                    FormRow("正在查找电脑…") { Spinner() }
                    LaunchedEffect(id) {
                        val routes = SSHDestination.routes(core, profile)
                        if (!core.isPaired || id != attemptID) return@LaunchedEffect
                        destinations = routes
                        if (routes.isEmpty()) ended = "请确认这台设备与电脑在同一局域网，或在 SSH 配置中填写局域网地址。"
                    }
                }
                hash != null -> verification(profile, destination, hash, ::edit) {
                    attempt = profile.copy(fingerprint = hash)
                    attemptID = uuid()
                    fingerprint = null
                }
                else -> {
                    warning?.let { Text(it, Modifier.fillMaxWidth().background(Orange.copy(.18f)).padding(10.dp), fontSize = 13.sp) }
                    Box(Modifier.weight(1f).fillMaxWidth().background(Color.Black).padding(horizontal = 6.dp, vertical = 4.dp),
                        contentAlignment = Alignment.Center) {
                        key(id) {
                            console(profile, destination, connected) { event ->
                                if (id != attemptID || !core.isPaired) return@console
                                when (event) {
                                    is SSHTransport.Event.Verify -> fingerprint = event.fingerprint
                                    SSHTransport.Event.Unreachable -> {
                                        if (destinations.size > 1 && core.policy == ConnectionPolicy.automatic) {
                                            attemptID = uuid()
                                            destinations = destinations.drop(1)
                                        } else ended = "无法通过 ${destination.label} 连接，请检查网络、端口和电脑的 SSH 服务。"
                                    }
                                    SSHTransport.Event.Connected -> {
                                        connected = true
                                        if (saved != profile) try {
                                            vault.save(profile, core.record.sshKey)
                                            saved = profile
                                            core.store.workspace.schedule()
                                        } catch (e: Exception) { warning = e.reason() }
                                    }
                                    is SSHTransport.Event.Closed -> { connected = false; ended = event.message }
                                }
                            }
                        }
                        if (!connected && ended == null) Column(horizontalAlignment = Alignment.CenterHorizontally) {
                            Spinner()
                            Text("正在通过 ${destination.label} 连接…", Modifier.padding(12.dp), color = Color.White, fontSize = 14.sp)
                        }
                    }
                    ended?.let { message ->
                        Column(Modifier.fillMaxWidth().background(darkChrome).padding(16.dp), horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(12.dp)) {
                            Text(message, color = Muted, fontSize = 14.sp, textAlign = TextAlign.Center)
                            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                LinkText("修改配置", click = ::edit)
                                ConnectionAction("重新连接", full = false) { connect(profile) }
                            }
                        }
                    }
                }
            }
        }
    }
    if (confirmEdit) Alert("修改配置会结束当前 SSH 会话", "要断开连接并修改配置吗？", { confirmEdit = false }, "断开并修改", true, ::edit)
}
@Composable private fun verification(profile: SSHProfile, destination: SSHDestination, fingerprint: String,
                                      edit: () -> Unit, trust: () -> Unit) {
    Form {
        ConnectionHeader("确认主机指纹", "请与电脑上的 SSH 主机指纹核对。\n确认一致后再连接，届时才会发送密码。", Icons.Rounded.Key)
        Section("SSH 主机指纹") {
            ValueRow(destination.label, "${destination.host}:${profile.port}")
            Separator()
            SelectionContainer { Text(fingerprint, Modifier.padding(16.dp), fontFamily = FontFamily.Monospace, fontSize = 15.sp) }
        }
        ConnectionAction("信任并连接", action = trust)
        Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) { LinkText("返回配置", click = edit) }
    }
}
@Composable private fun SSHSettings(core: Connection, saved: SSHProfile?, previous: SSHProfile?,
                                    connect: (SSHProfile) -> Unit, forget: () -> Unit) {
    val original = previous ?: saved
    var lanAddress by remember { mutableStateOf(original?.lanAddress.orEmpty()) }
    var port by remember { mutableStateOf((original?.port ?: core.workspaceSSH?.port ?: 22).toString()) }
    var username by remember { mutableStateOf(original?.username ?: core.workspaceSSH?.username.orEmpty()) }
    var password by remember { mutableStateOf("") }
    var confirmForget by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val address = lanAddress.trim()
    val user = username.trim()
    val number = port.toIntOrNull()
    val sameHost = saved?.lanAddress == address && saved.port == number
    val canReuse = sameHost && saved?.username == user && saved.fingerprint != null
    val secret = if (canReuse && password.isEmpty()) saved?.password.orEmpty() else password
    val validIP = address.isEmpty() || address.split('.').let { parts ->
        parts.size == 4 && parts.all { it.toIntOrNull() in 0..255 && it.toInt().toString() == it }
    }
    val profile = if (validIP && user.isNotEmpty() && secret.isNotEmpty() && number != null && number in 1..65535)
        SSHProfile(address, number, user, secret, saved?.takeIf { it.port == number }?.fingerprint) else null
    Form {
        ConnectionHeader(core.name, "通讯方式 · ${core.policy.title}", Icons.Rounded.Terminal)
        Section("连接地址") {
            if (core.policy != ConnectionPolicy.tailscaleOnly) {
                InputRow("局域网 IP", lanAddress, "自动发现") { lanAddress = it }
                Separator()
            }
            if (core.policy != ConnectionPolicy.lanOnly) {
                ValueRow("Tailscale", URI(core.record.credentials.origin).host)
                Separator()
            }
            InputRow("端口", port, "22") { port = it.filter(Char::isDigit).take(5) }
        }
        Section("登录账户", footer = "连接成功后，配置和密码会加密保存在本机。") {
            InputRow("用户名", username, "电脑账户") { username = it }
            Separator()
            InputRow("密码", password, if (canReuse) "留空使用已保存密码" else "账户密码", true) { password = it }
        }
        ConnectionAction("连接并记住配置", enabled = profile != null) { profile?.let(connect) }
        if (saved != null) Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
            LinkText("忘记 SSH 配置", Danger) { confirmForget = true }
        }
        error?.takeIf { it.isNotBlank() }?.let { message ->
            Section { Text(message, Modifier.padding(horizontal = 16.dp, vertical = 12.dp), color = Danger, fontSize = 14.sp, lineHeight = 19.sp) }
        }
    }
    if (confirmForget) Alert("删除这台电脑保存的密码和主机指纹？", "下次连接需要重新核对主机指纹。", { confirmForget = false }, "忘记配置", true) {
        try {
            forget()
            lanAddress = ""
            port = "22"
            username = ""
            password = ""
            error = null
        } catch (e: Exception) { error = e.reason() }
    }
}

@Composable private fun console(profile: SSHProfile, destination: SSHDestination, connected: Boolean,
                                receive: (SSHTransport.Event) -> Unit) {
    val current by rememberUpdatedState(receive)
    val renderer = remember { SSHConsole(profile, destination) { current(it) } }
    AndroidView(renderer::makeUIView, Modifier.fillMaxSize(), onReset = null, onRelease = renderer::dismantleUIView,
        update = { renderer.updateUIView(it, connected) })
}

// Only the packaged terminal has a bridge. Project previews use a separate WebView without one.
private class SSHConsole(val profile: SSHProfile, val destination: SSHDestination, val receive: (SSHTransport.Event) -> Unit) {
    @Volatile private var transport: SSHTransport? = null
    private var active = false
    private var started = false
    private val origin = "https://terminal.orbit.invalid/"
    @Volatile private var pending: CompletableDeferred<Unit>? = null

    inner class Coordinator(val view: WebView) {
        @JavascriptInterface fun send(data: String) { transport?.send(data.toByteArray()) }
        @JavascriptInterface fun sizeChanged(columns: Int, rows: Int) { transport?.resize(columns, rows) }
        @JavascriptInterface fun rendered() { pending?.complete(Unit) }
        @JavascriptInterface fun ready() {
            view.post { if (!started) { started = true; transport?.start() } }
        }
    }
    private fun makeCoordinator(view: WebView) = Coordinator(view)
    @SuppressLint("SetJavaScriptEnabled")
    fun makeUIView(context: Context) = WebView(context).apply {
        setBackgroundColor(android.graphics.Color.BLACK)
        settings.apply {
            javaScriptEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            javaScriptCanOpenWindowsAutomatically = false
            domStorageEnabled = false
            cacheMode = WebSettings.LOAD_NO_CACHE
        }
        webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = true
            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse {
                val file = request.url.toString().removePrefix(origin)
                val type = when (file) {
                    "index.html" -> "text/html"
                    "xterm.css" -> "text/css"
                    "xterm.js", "addon-fit.js", "console.js" -> "application/javascript"
                    else -> return WebResourceResponse("text/plain", "UTF-8", 403, "Forbidden", emptyMap(), ByteArrayInputStream(byteArrayOf()))
                }
                return WebResourceResponse(type, "UTF-8", context.assets.open("terminal/$file"))
            }
        }
        val web = this
        transport = SSHTransport(context.applicationContext, profile, destination, { bytes ->
            val wait = CompletableDeferred<Unit>()
            pending = wait
            web.evaluateJavascript("window.feed('${bytes.base64()}')", null)
            wait.await()
        }) { if (transport != null) receive(it) }
        addJavascriptInterface(makeCoordinator(web), "OrbitShell")
        loadUrl(origin + "index.html")
    }
    fun updateUIView(view: WebView, connected: Boolean) {
        if (active == connected) return
        active = connected
        view.evaluateJavascript("window.connected($connected)", null)
        val im = requireNotNull(view.context.getSystemService(InputMethodManager::class.java))
        if (connected) {
            view.requestFocus()
            view.post { if (active) im.showSoftInput(view, InputMethodManager.SHOW_IMPLICIT) }
        } else im.hideSoftInputFromWindow(view.windowToken, 0)
    }
    fun dismantleUIView(view: WebView) {
        active = false
        transport?.close()
        transport = null
        pending?.cancel()
        releaseRenderer(view)
    }
    private fun releaseRenderer(view: WebView) {
        view.removeJavascriptInterface("OrbitShell")
        view.stopLoading()
        view.destroy()
    }
}
