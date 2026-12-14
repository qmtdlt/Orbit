@file:OptIn(
    androidx.compose.foundation.ExperimentalFoundationApi::class,
    androidx.compose.foundation.layout.ExperimentalLayoutApi::class,
    androidx.compose.material3.ExperimentalMaterial3Api::class
)

package com.qmtdlt.orbit

import android.annotation.SuppressLint
import android.content.ClipboardManager
import android.content.Context
import android.content.res.Configuration
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.inputmethod.InputMethodManager
import android.webkit.*
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.*
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import androidx.compose.ui.viewinterop.AndroidView
import java.io.ByteArrayInputStream
import java.net.URI
import kotlinx.coroutines.*
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

@Composable fun SSHTerminalScreen(core: Connection, close: () -> Unit) {
    val context = LocalContext.current
    val config = LocalConfiguration.current
    val scope = rememberCoroutineScope()
    val hasHardwareKeyboard = config.keyboard == Configuration.KEYBOARD_QWERTY &&
        config.hardKeyboardHidden == Configuration.HARDKEYBOARDHIDDEN_NO
    val keyboard = remember(core.id) { SSHKeyboardController(context.applicationContext, scope, hasHardwareKeyboard, core.store.clipboard) }
    LaunchedEffect(core.record.os) { keyboard.syncHostOS(core.record.os) }
    LaunchedEffect(hasHardwareKeyboard) { keyboard.updateHardwareKeyboard(hasHardwareKeyboard) }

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
        keyboard.resetSessionState()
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
        keyboard.resetSessionState()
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
                    Text("SSH · ${destination.label} · ${keyboard.platform.title}", fontSize = 12.sp, color = Muted)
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
                        var connecting by remember(id) { mutableStateOf(false) }
                        key(id) {
                            console(profile, destination, connected, keyboard) { event ->
                                if (id != attemptID || !core.isPaired) return@console
                                when (event) {
                                    SSHTransport.Event.Connecting -> connecting = true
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
                            Text(if (connecting) "正在通过 ${destination.label} 连接…" else "正在启动本机终端…",
                                Modifier.padding(12.dp), color = Color.White, fontSize = 14.sp)
                        }
                        androidx.compose.animation.AnimatedVisibility(
                            visible = keyboard.toast != null,
                            modifier = Modifier.align(Alignment.TopEnd).padding(8.dp),
                            enter = fadeIn(),
                            exit = fadeOut()
                        ) {
                            keyboard.toast?.let { message ->
                                Text(
                                    message,
                                    modifier = Modifier
                                        .clip(CircleShape)
                                        .background(Color(0xee20222a))
                                        .border(0.5.dp, Color.White.copy(0.15f), CircleShape)
                                        .padding(horizontal = 11.dp, vertical = 5.dp),
                                    color = Color(0xfff2f4fa),
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.Medium
                                )
                            }
                        }
                    }
                    if (connected && ended == null) {
                        SSHKeyboardDeck(keyboard)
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
    fun SSHProfile.matchesLogin() = this.lanAddress == address && this.port == number && this.username == user
    val retry = previous?.takeIf { it != saved && it.matchesLogin() }
    val stored = saved?.takeIf { it.fingerprint != null && it.matchesLogin() }
    val secret = password.ifEmpty { (retry ?: stored)?.password.orEmpty() }
    val passwordHint = when {
        retry != null -> "留空使用刚才输入的密码"
        stored != null -> "留空使用已保存密码"
        else -> "账户密码"
    }
    val validIP = address.isEmpty() || address.split('.').let { parts ->
        parts.size == 4 && parts.all { it.toIntOrNull() in 0..255 && it.toInt().toString() == it }
    }
    val fingerprint = saved?.takeIf { it.port == number }?.fingerprint ?: retry?.fingerprint
    val profile = if (validIP && user.isNotEmpty() && secret.isNotEmpty() && number != null && number in 1..65535)
        SSHProfile(address, number, user, secret, fingerprint) else null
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
        Section("登录账户", footer = "登录成功后才会加密保存配置和密码。提前退出不会保存本次输入。") {
            InputRow("用户名", username, "电脑账户") { username = it }
            Separator()
            InputRow("密码", password, passwordHint, true) { password = it }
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
                                keyboard: SSHKeyboardController, receive: (SSHTransport.Event) -> Unit) {
    val current by rememberUpdatedState(receive)
    val renderer = remember { SSHConsole(profile, destination, keyboard) { current(it) } }
    AndroidView(renderer::makeUIView, Modifier.fillMaxSize(), onReset = null, onRelease = renderer::dismantleUIView,
        update = { renderer.updateUIView(it, connected) })
    LaunchedEffect(renderer) { renderer.start() }
}

// Only the packaged terminal has a bridge. Project previews use a separate WebView without one.
private class SSHConsole(val profile: SSHProfile, val destination: SSHDestination,
                         val keyboard: SSHKeyboardController, val receive: (SSHTransport.Event) -> Unit) {
    @Volatile private var transport: SSHTransport? = null
    private var active = false
    private val initialized = CompletableDeferred<Boolean>()
    private val origin = "https://terminal.orbit.invalid/"
    @Volatile private var pending: CompletableDeferred<Unit>? = null

    suspend fun start() {
        // SSHTransport's own deadline begins only after the local terminal is usable.
        val ready = withTimeoutOrNull(8_000L) { initialized.await() }
        val conn = transport ?: return
        if (ready == true) {
            conn.start()
            return
        }
        transport = null
        conn.close()
        val reason = if (ready == null) "本机终端启动超时" else "本机终端加载失败"
        val version = WebView.getCurrentWebViewPackage()?.versionName?.let { "（WebView $it）" }.orEmpty()
        receive(SSHTransport.Event.Closed("$reason$version，尚未连接电脑。请重试，若仍失败请更新系统 WebView。"))
    }

    inner class Coordinator {
        @JavascriptInterface fun send(data: String) {
            transport?.send(keyboard.transformTypedInput(data))
        }
        @JavascriptInterface fun sendRaw(data: String) {
            transport?.send(data.toByteArray())
        }
        @JavascriptInterface fun sizeChanged(columns: Int, rows: Int) { transport?.resize(columns, rows) }
        @JavascriptInterface fun rendered() { pending?.complete(Unit) }
        @JavascriptInterface fun ready() { initialized.complete(true) }
    }
    private fun makeCoordinator() = Coordinator()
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
            override fun onPageFinished(view: WebView, url: String) {
                // The packaged scripts run synchronously. ready() wins on success, even
                // when the main thread has not resumed the waiting coroutine yet.
                if (url == origin + "index.html") initialized.complete(false)
            }
            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                if (request.isForMainFrame) initialized.complete(false)
            }
            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse {
                val file = request.url.toString().removePrefix(origin)
                val type = when (file) {
                    "index.html" -> "text/html"
                    "xterm.css" -> "text/css"
                    "xterm.js", "addon-fit.js", "console.js" -> "application/javascript"
                    else -> return WebResourceResponse("text/plain", "UTF-8", 403, "Forbidden", emptyMap(), ByteArrayInputStream(byteArrayOf()))
                }
                return try {
                    WebResourceResponse(type, "UTF-8", context.assets.open("terminal/$file"))
                } catch (_: java.io.IOException) {
                    initialized.complete(false)
                    WebResourceResponse("text/plain", "UTF-8", 404, "Not Found", emptyMap(), ByteArrayInputStream(byteArrayOf()))
                }
            }
        }
        val web = this
        val conn = SSHTransport(context.applicationContext, profile, destination, { bytes ->
            val wait = CompletableDeferred<Unit>()
            pending = wait
            web.evaluateJavascript("window.feed('${bytes.base64()}')", null)
            wait.await()
        }) { if (transport != null) receive(it) }
        transport = conn
        keyboard.attach(web, conn)
        addJavascriptInterface(makeCoordinator(), "OrbitShell")
        loadUrl(origin + "index.html")
    }
    fun updateUIView(view: WebView, connected: Boolean) {
        if (active == connected) return
        active = connected
        view.evaluateJavascript("window.connected($connected)", null)
        view.evaluateJavascript("window.setScrollMode(${keyboard.scrollMode})", null)
        val im = requireNotNull(view.context.getSystemService(InputMethodManager::class.java))
        if (connected) {
            view.requestFocus()
            view.post { if (active && !keyboard.hardwareKeyboardConnected) im.showSoftInput(view, InputMethodManager.SHOW_IMPLICIT) }
        } else im.hideSoftInputFromWindow(view.windowToken, 0)
    }
    fun dismantleUIView(view: WebView) {
        active = false
        initialized.cancel()
        keyboard.detach(view)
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

// =============================================================================
// SSH Keyboard Deck Model, Controller & Compose UI
// =============================================================================

private enum class SSHKeyPlatform(val title: String, val dotColor: Color) {
    mac("macOS", Color(0xff58a6ff)),
    windows("Windows", Color(0xff38bdf8)),
    linux("Linux", Color(0xff4cd98b));

    val altLabel get() = if (this == mac) "⌥ Opt" else "Alt"
    val altShort get() = if (this == mac) "⌥" else "Alt"
    val next get() = when (this) {
        mac -> windows
        windows -> linux
        linux -> mac
    }

    companion object {
        fun fromHostOS(os: String?) = when (os?.lowercase()) {
            "darwin", "macos" -> mac
            "windows" -> windows
            else -> linux
        }
    }
}

private enum class SSHKeyPage(val title: String) {
    core("常用"),
    symbols("符号"),
    more("更多")
}

private enum class SSHModifierState {
    off, once, locked;
    val isActive get() = this != off
}

private enum class SSHKeyStyle {
    normal, arrow, symbol, danger, modifierOnce, modifierLocked, activeToggle
}

private sealed interface SSHKeyAction {
    class Bytes(val bytes: ByteArray) : SSHKeyAction
    data class Text(val text: String) : SSHKeyAction
    data class Nav(val kind: String) : SSHKeyAction
    data object Escape : SSHKeyAction
    data object ToggleCtrl : SSHKeyAction
    data object ToggleAlt : SSHKeyAction
    data object Paste : SSHKeyAction
    data object Copy : SSHKeyAction
    data object ClearMac : SSHKeyAction
    data object ToggleScrollMode : SSHKeyAction
}

private data class SSHKeySpec(
    val label: String,
    val subtitle: String? = null,
    val style: SSHKeyStyle = SSHKeyStyle.normal,
    val repeats: Boolean = false,
    val action: SSHKeyAction
)

private object SSHEscapeSequences {
    val esc = byteArrayOf(0x1b)
    val tab = byteArrayOf(0x09)
    val ret = byteArrayOf(0x0d)
    val pageUp = byteArrayOf(0x1b, 0x5b, 0x35, 0x7e)
    val pageDown = byteArrayOf(0x1b, 0x5b, 0x36, 0x7e)
}

private class SSHKeyboardController(
    private val appContext: Context,
    private val scope: CoroutineScope,
    initialHardwareKeyboard: Boolean,
    private val sharedClipboard: SharedClipboard
) {
    var platform by mutableStateOf(SSHKeyPlatform.linux)
    var selectedPage by mutableStateOf(SSHKeyPage.core)
    var collapsed by mutableStateOf(initialHardwareKeyboard)
    var hardwareKeyboardConnected by mutableStateOf(initialHardwareKeyboard)
    var ctrlMode by mutableStateOf(SSHModifierState.off)
    var altMode by mutableStateOf(SSHModifierState.off)
    var scrollMode by mutableStateOf(false)
    var toast by mutableStateOf<String?>(null)

    @Volatile private var atomicCtrl = SSHModifierState.off
    @Volatile private var atomicAlt = SSHModifierState.off
    @Volatile private var webView: WebView? = null
    @Volatile private var transport: SSHTransport? = null

    private val mainHandler = Handler(Looper.getMainLooper())
    private var manualPlatformOverride = false
    private var lastCtrlTapMs = 0L
    private var lastAltTapMs = 0L
    private var toastJob: Job? = null

    fun syncHostOS(os: String?) {
        if (!manualPlatformOverride) platform = SSHKeyPlatform.fromHostOS(os)
    }

    fun updateHardwareKeyboard(connected: Boolean) {
        if (hardwareKeyboardConnected == connected) return
        hardwareKeyboardConnected = connected
        collapsed = connected
    }

    fun cyclePlatform() {
        manualPlatformOverride = true
        platform = platform.next
        showToast("已切换为 ${platform.title} 热键")
    }

    fun attach(view: WebView, conn: SSHTransport) {
        webView = view
        transport = conn
    }

    fun detach(view: WebView) {
        if (webView === view) {
            webView = null
            transport = null
        }
    }

    fun resetSessionState() {
        setModifiers(SSHModifierState.off, SSHModifierState.off)
        scrollMode = false
        webView?.evaluateJavascript("window.setScrollMode(false)", null)
    }

    fun clearModifiers() {
        setModifiers(SSHModifierState.off, SSHModifierState.off)
        showToast("已清除修饰键")
    }

    fun toggleSoftwareKeyboard(imeVisible: Boolean) {
        val view = webView ?: return
        val im = appContext.getSystemService(InputMethodManager::class.java) ?: return
        if (imeVisible) {
            im.hideSoftInputFromWindow(view.windowToken, 0)
        } else {
            view.requestFocus()
            view.evaluateJavascript("window.focusTerminal()", null)
            view.post { im.showSoftInput(view, InputMethodManager.SHOW_IMPLICIT) }
        }
    }

    // Runs on WebView's JavaBridge thread for every IME keystroke from xterm.js.
    fun transformTypedInput(data: String): ByteArray {
        val ctrl = atomicCtrl
        val alt = atomicAlt
        if (!ctrl.isActive && !alt.isActive) return data.toByteArray()

        var consumedCtrl = false
        var consumedAlt = false
        val out = when {
            ctrl.isActive && data.length == 1 -> {
                val ctrlByte = controlByte(data[0])
                if (ctrlByte != null) {
                    consumedCtrl = ctrl == SSHModifierState.once
                    if (alt.isActive) {
                        consumedAlt = alt == SSHModifierState.once
                        byteArrayOf(0x1b, ctrlByte)
                    } else {
                        byteArrayOf(ctrlByte)
                    }
                } else if (alt.isActive) {
                    consumedAlt = alt == SSHModifierState.once
                    byteArrayOf(0x1b) + data.toByteArray()
                } else {
                    data.toByteArray()
                }
            }
            alt.isActive && data.isNotEmpty() -> {
                consumedAlt = alt == SSHModifierState.once
                byteArrayOf(0x1b) + data.toByteArray()
            }
            else -> data.toByteArray()
        }

        if (consumedCtrl || consumedAlt) {
            mainHandler.post {
                setModifiers(
                    if (consumedCtrl) SSHModifierState.off else ctrlMode,
                    if (consumedAlt) SSHModifierState.off else altMode
                )
            }
        }
        return out
    }

    fun perform(action: SSHKeyAction) {
        when (action) {
            SSHKeyAction.ToggleCtrl -> {
                val now = SystemClock.uptimeMillis()
                val next = when {
                    ctrlMode == SSHModifierState.off -> SSHModifierState.once
                    ctrlMode == SSHModifierState.once && now - lastCtrlTapMs < 420L -> {
                        showToast("Ctrl 已锁定")
                        SSHModifierState.locked
                    }
                    else -> SSHModifierState.off
                }
                lastCtrlTapMs = now
                setModifiers(next, altMode)
            }
            SSHKeyAction.ToggleAlt -> {
                val now = SystemClock.uptimeMillis()
                val next = when {
                    altMode == SSHModifierState.off -> SSHModifierState.once
                    altMode == SSHModifierState.once && now - lastAltTapMs < 420L -> {
                        showToast("${platform.altShort} 已锁定")
                        SSHModifierState.locked
                    }
                    else -> SSHModifierState.off
                }
                lastAltTapMs = now
                setModifiers(ctrlMode, next)
            }
            SSHKeyAction.Escape -> {
                setModifiers(SSHModifierState.off, SSHModifierState.off)
                transport?.send(SSHEscapeSequences.esc)
            }
            is SSHKeyAction.Bytes -> transport?.send(action.bytes)
            is SSHKeyAction.Text -> transport?.send(transformTypedInput(action.text))
            is SSHKeyAction.Nav -> {
                webView?.evaluateJavascript("window.sendNav('${action.kind}')", null)
            }
            SSHKeyAction.Paste -> {
                val clipboard = appContext.getSystemService(ClipboardManager::class.java)
                val text = clipboard?.primaryClip?.takeIf { it.itemCount > 0 }
                    ?.getItemAt(0)?.coerceToText(appContext)?.toString()
                if (text.isNullOrEmpty()) {
                    showToast("剪贴板为空")
                    return
                }
                val b64 = text.toByteArray().base64()
                webView?.evaluateJavascript("window.pasteBase64('$b64')", null)
                showToast("已粘贴")
            }
            SSHKeyAction.Copy -> {
                val view = webView ?: return
                view.evaluateJavascript("window.copyPayload()") { raw ->
                    if (raw.isNullOrBlank() || raw == "null") {
                        showToast("当前没有可复制内容")
                        return@evaluateJavascript
                    }
                    val parsed = runCatching { Json.parseToJsonElement(raw).jsonObject }.getOrNull()
                    val text = parsed?.get("text")?.jsonPrimitive?.contentOrNull.orEmpty()
                    val kind = parsed?.get("kind")?.jsonPrimitive?.contentOrNull.orEmpty()
                    if (text.isBlank()) {
                        showToast("当前没有可复制内容")
                        return@evaluateJavascript
                    }
                    sharedClipboard.copyText(text)
                    showToast(if (kind == "selection") "已复制选中内容" else "已复制当前屏")
                }
            }
            SSHKeyAction.ClearMac -> {
                transport?.send(byteArrayOf(0x0c))
                webView?.evaluateJavascript("window.clearTerminal()", null)
                showToast("已清屏")
            }
            SSHKeyAction.ToggleScrollMode -> {
                scrollMode = !scrollMode
                webView?.evaluateJavascript("window.setScrollMode($scrollMode)", null)
                showToast(if (scrollMode) "滑屏模式：手势翻阅历史" else "已恢复远端鼠标交互")
            }
        }
    }

    private fun setModifiers(ctrl: SSHModifierState, alt: SSHModifierState) {
        ctrlMode = ctrl
        altMode = alt
        atomicCtrl = ctrl
        atomicAlt = alt
    }

    private fun showToast(message: String) {
        toastJob?.cancel()
        toast = message
        toastJob = scope.launch {
            delay(1350)
            toast = null
        }
    }

    private fun controlByte(ch: Char): Byte? {
        val code = ch.code
        return when (code) {
            in 0x40..0x5f -> (code - 0x40).toByte()
            in 0x61..0x7a -> (code - 0x60).toByte()
            0x20 -> 0x00
            0x2f -> 0x1f
            0x3f -> 0x7f
            else -> null
        }
    }
}

private enum class SSHDeckLayout {
    compact, medium, wide;
    val pagerHeight get() = if (this == compact) 116.dp else 124.dp
    companion object {
        fun from(width: Dp) = when {
            width >= 840.dp -> wide
            width >= 600.dp -> medium
            else -> compact
        }
    }
}

@Composable private fun SSHKeyboardDeck(controller: SSHKeyboardController) {
    val scope = rememberCoroutineScope()
    val haptic = LocalHapticFeedback.current
    val imeVisible = WindowInsets.isImeVisible

    BoxWithConstraints(
        Modifier
            .fillMaxWidth()
            .background(Color(0xff14151a))
    ) {
        val layout = SSHDeckLayout.from(maxWidth)
        val deckWidth = maxWidth
        Column(Modifier.fillMaxWidth()) {
            HorizontalDivider(thickness = 0.5.dp, color = Color.White.copy(0.11f))
            if (controller.collapsed) {
                CollapsedDeckBar(controller, layout, haptic)
            } else {
                val pagerState = rememberPagerState(initialPage = controller.selectedPage.ordinal) { SSHKeyPage.entries.size }
                LaunchedEffect(pagerState.currentPage) {
                    controller.selectedPage = SSHKeyPage.entries[pagerState.currentPage]
                }
                DeckTopGuideBar(
                    controller = controller,
                    activePage = SSHKeyPage.entries[pagerState.currentPage],
                    imeVisible = imeVisible,
                    onSelectPage = { page ->
                        controller.selectedPage = page
                        scope.launch { pagerState.animateScrollToPage(page.ordinal) }
                    },
                    onCollapse = { controller.collapsed = true },
                    onToggleKeyboard = { controller.toggleSoftwareKeyboard(imeVisible) }
                )
                HorizontalPager(
                    state = pagerState,
                    modifier = Modifier.fillMaxWidth().height(layout.pagerHeight)
                ) { pageIndex ->
                    val page = SSHKeyPage.entries[pageIndex]
                    Box(
                        Modifier
                            .fillMaxSize()
                            .padding(horizontal = 8.dp, vertical = 6.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        when (page) {
                            SSHKeyPage.core -> CoreKeyPage(controller, layout, deckWidth, haptic)
                            SSHKeyPage.symbols -> {
                                val (top, bottom) = symbolKeyRows(controller.platform, layout == SSHDeckLayout.wide)
                                TwoRowKeyGrid(top, bottom, if (layout == SSHDeckLayout.wide) 8.dp else 5.dp,
                                    Modifier.fillMaxHeight().then(
                                        if (layout == SSHDeckLayout.wide) Modifier.widthIn(max = 900.dp).fillMaxWidth() else Modifier.fillMaxWidth()
                                    ), controller, haptic)
                            }
                            SSHKeyPage.more -> {
                                val (top, bottom) = moreKeyRows(controller.platform, controller.altMode, controller.scrollMode)
                                TwoRowKeyGrid(top, bottom, if (layout == SSHDeckLayout.wide) 8.dp else 6.dp,
                                    Modifier.fillMaxHeight().then(
                                        if (layout == SSHDeckLayout.wide) Modifier.widthIn(max = 760.dp).fillMaxWidth() else Modifier.fillMaxWidth()
                                    ), controller, haptic)
                            }
                        }
                    }
                }
                Row(
                    Modifier.fillMaxWidth().padding(bottom = 5.dp),
                    horizontalArrangement = Arrangement.spacedBy(5.dp, Alignment.CenterHorizontally),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    SSHKeyPage.entries.forEachIndexed { idx, _ ->
                        val active = idx == pagerState.currentPage
                        Box(
                            Modifier
                                .width(if (active) 16.dp else 5.dp)
                                .height(4.5.dp)
                                .clip(CircleShape)
                                .background(Color.White.copy(if (active) 0.75f else 0.20f))
                        )
                    }
                }
            }
        }
    }
}

@Composable private fun DeckTopGuideBar(
    controller: SSHKeyboardController,
    activePage: SSHKeyPage,
    imeVisible: Boolean,
    onSelectPage: (SSHKeyPage) -> Unit,
    onCollapse: () -> Unit,
    onToggleKeyboard: () -> Unit
) {
    Row(
        Modifier
            .fillMaxWidth()
            .height(34.dp)
            .padding(horizontal = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        Row(
            Modifier.weight(1f).horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(2.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            SSHKeyPage.entries.forEach { page ->
                val selected = page == activePage
                Box(
                    Modifier
                        .height(24.dp)
                        .clip(RoundedCornerShape(6.dp))
                        .background(if (selected) Color.White.copy(0.13f) else Color.Transparent)
                        .clickable { onSelectPage(page) }
                        .padding(horizontal = 9.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        page.title,
                        color = if (selected) Color.White else Color(0xff8c91a0),
                        fontSize = 12.sp,
                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                        maxLines = 1
                    )
                }
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
            if (controller.ctrlMode.isActive || controller.altMode.isActive) {
                ModifierStatusChip(controller)
            }
            OSPlatformBadge(controller, 24.dp)
            Box(
                Modifier
                    .size(28.dp, 24.dp)
                    .clip(RoundedCornerShape(6.dp))
                    .clickable(onClick = onCollapse)
                    .semantics { contentDescription = "折叠热键区" },
                contentAlignment = Alignment.Center
            ) {
                Icon(Icons.Rounded.KeyboardArrowDown, null, Modifier.size(18.dp), tint = Color(0xffa6abb8))
            }
            if (!controller.hardwareKeyboardConnected) {
                Box(
                    Modifier
                        .size(28.dp, 24.dp)
                        .clip(RoundedCornerShape(6.dp))
                        .background(if (imeVisible) Color.Transparent else Color(0x384e9cff))
                        .clickable(onClick = onToggleKeyboard)
                        .semantics { contentDescription = if (imeVisible) "收起系统键盘" else "打开系统键盘" },
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        if (imeVisible) Icons.Rounded.KeyboardHide else Icons.Rounded.Keyboard,
                        null,
                        Modifier.size(16.dp),
                        tint = if (imeVisible) Color(0xffadb2bf) else Color(0xffb8d7ff)
                    )
                }
            }
        }
    }
    HorizontalDivider(thickness = 0.5.dp, color = Color.White.copy(0.06f))
}

@Composable private fun ModifierStatusChip(controller: SSHKeyboardController) {
    val locked = controller.ctrlMode == SSHModifierState.locked || controller.altMode == SSHModifierState.locked
    val text = buildList {
        if (controller.ctrlMode.isActive) add(if (controller.ctrlMode == SSHModifierState.locked) "CTRL🔒" else "CTRL")
        if (controller.altMode.isActive) {
            val name = controller.platform.altShort
            add(if (controller.altMode == SSHModifierState.locked) "$name🔒" else name)
        }
    }.joinToString("+")
    Box(
        Modifier
            .height(22.dp)
            .clip(RoundedCornerShape(5.dp))
            .background(if (locked) Color(0xff4e9cff) else Color(0x384e9cff))
            .border(0.75.dp, Color(0x8c4e9cff), RoundedCornerShape(5.dp))
            .clickable { controller.clearModifiers() }
            .padding(horizontal = 6.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(
            text,
            color = if (locked) Color(0xff061326) else Color(0xffcce3ff),
            fontFamily = FontFamily.Monospace,
            fontSize = 10.5.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1
        )
    }
}

@Composable private fun OSPlatformBadge(controller: SSHKeyboardController, height: Dp) {
    val shape = RoundedCornerShape(if (height > 28.dp) 8.dp else 6.dp)
    Row(
        Modifier
            .height(height)
            .clip(shape)
            .background(Color.White.copy(0.08f))
            .border(0.5.dp, Color.White.copy(0.09f), shape)
            .clickable { controller.cyclePlatform() }
            .padding(horizontal = 7.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(Modifier.size(6.dp).clip(CircleShape).background(controller.platform.dotColor))
        Text(controller.platform.title, color = Color(0xffd4d8e4), fontSize = 11.sp, fontWeight = FontWeight.Medium, maxLines = 1)
    }
}

@Composable private fun CollapsedDeckBar(
    controller: SSHKeyboardController,
    layout: SSHDeckLayout,
    haptic: androidx.compose.ui.hapticfeedback.HapticFeedback
) {
    val p = controller.platform
    Row(
        Modifier
            .fillMaxWidth()
            .height(46.dp)
            .padding(horizontal = 8.dp, vertical = 5.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        SSHKeyCap(SSHKeySpec("Esc", action = SSHKeyAction.Escape), Modifier.weight(1f).fillMaxHeight(), true, controller, haptic)
        SSHKeyCap(SSHKeySpec("Tab", action = SSHKeyAction.Bytes(SSHEscapeSequences.tab)), Modifier.weight(1f).fillMaxHeight(), true, controller, haptic)
        SSHKeyCap(SSHKeySpec("Ctrl", style = modifierStyle(controller.ctrlMode), action = SSHKeyAction.ToggleCtrl), Modifier.weight(1f).fillMaxHeight(), true, controller, haptic)
        if (layout == SSHDeckLayout.wide) {
            SSHKeyCap(SSHKeySpec(p.altShort, style = modifierStyle(controller.altMode), action = SSHKeyAction.ToggleAlt), Modifier.weight(1f).fillMaxHeight(), true, controller, haptic)
        }
        SSHKeyCap(SSHKeySpec("^C", style = SSHKeyStyle.danger, action = SSHKeyAction.Bytes(byteArrayOf(0x03))), Modifier.weight(1f).fillMaxHeight(), true, controller, haptic)
        SSHKeyCap(SSHKeySpec(if (p == SSHKeyPlatform.mac) "⌘V" else "粘贴", action = SSHKeyAction.Paste), Modifier.weight(1f).fillMaxHeight(), true, controller, haptic)
        SSHKeyCap(SSHKeySpec("↑", style = SSHKeyStyle.arrow, repeats = true, action = SSHKeyAction.Nav("up")), Modifier.width(38.dp).fillMaxHeight(), true, controller, haptic)
        SSHKeyCap(SSHKeySpec("↓", style = SSHKeyStyle.arrow, repeats = true, action = SSHKeyAction.Nav("down")), Modifier.width(38.dp).fillMaxHeight(), true, controller, haptic)
        if (layout == SSHDeckLayout.wide) {
            OSPlatformBadge(controller, 34.dp)
        }
        Box(
            Modifier
                .height(34.dp)
                .clip(RoundedCornerShape(8.dp))
                .background(Color(0x2e4e9cff))
                .border(0.75.dp, Color(0x614e9cff), RoundedCornerShape(8.dp))
                .clickable { controller.collapsed = false }
                .padding(horizontal = 10.dp),
            contentAlignment = Alignment.Center
        ) {
            Text("展开 ▴", color = Color(0xffcde2ff), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
        }
    }
}

@Composable private fun CoreKeyPage(
    controller: SSHKeyboardController,
    layout: SSHDeckLayout,
    deckWidth: Dp,
    haptic: androidx.compose.ui.hapticfeedback.HapticFeedback
) {
    val p = controller.platform
    val esc = SSHKeySpec("Esc", "取消", action = SSHKeyAction.Escape)
    val tab = SSHKeySpec("Tab", "补全", action = SSHKeyAction.Bytes(SSHEscapeSequences.tab))
    val ctrl = SSHKeySpec("Ctrl", modifierSubtitle(controller.ctrlMode), modifierStyle(controller.ctrlMode), action = SSHKeyAction.ToggleCtrl)
    val ctrlC = SSHKeySpec("^C", "中断", SSHKeyStyle.danger, action = SSHKeyAction.Bytes(byteArrayOf(0x03)))
    val paste = SSHKeySpec(if (p == SSHKeyPlatform.mac) "⌘V" else "粘贴", if (p == SSHKeyPlatform.mac) "粘贴" else "剪贴板", action = SSHKeyAction.Paste)
    val copy = SSHKeySpec(if (p == SSHKeyPlatform.mac) "⌘C" else "复制", if (p == SSHKeyPlatform.mac) "复制" else "输出", action = SSHKeyAction.Copy)
    val clearKey = clearQuickKey(p)
    val lineStart = lineStartKey(p)
    val lineEnd = lineEndKey(p)
    val deleteLine = deleteLineKey(p)

    when (layout) {
        SSHDeckLayout.wide -> {
            val gap = 7.dp
            val divider = 14.dp
            val usable = minOf(900.dp, (deckWidth - 16.dp).coerceAtLeast(320.dp))
            val keyW = ((usable - gap * 6 - divider) / 8f).coerceAtLeast(44.dp)
            Row(Modifier.fillMaxHeight(), horizontalArrangement = Arrangement.spacedBy(divider)) {
                TwoRowKeyGrid(listOf(esc, tab, ctrl, lineStart, lineEnd), listOf(ctrlC, paste, copy, clearKey, deleteLine), gap,
                    Modifier.width(keyW * 5 + gap * 4).fillMaxHeight(), controller, haptic)
                DPadKeyBlock(gap, Modifier.width(keyW * 3 + gap * 2).fillMaxHeight(), controller, haptic)
            }
        }
        SSHDeckLayout.medium -> {
            val gap = 7.dp
            val divider = 12.dp
            val usable = minOf(680.dp, (deckWidth - 16.dp).coerceAtLeast(320.dp))
            val keyW = ((usable - gap * 5 - divider) / 7f).coerceAtLeast(44.dp)
            Row(Modifier.fillMaxHeight(), horizontalArrangement = Arrangement.spacedBy(divider)) {
                TwoRowKeyGrid(listOf(esc, tab, ctrl, lineStart), listOf(ctrlC, paste, clearKey, lineEnd), gap,
                    Modifier.width(keyW * 4 + gap * 3).fillMaxHeight(), controller, haptic)
                DPadKeyBlock(gap, Modifier.width(keyW * 3 + gap * 2).fillMaxHeight(), controller, haptic)
            }
        }
        SSHDeckLayout.compact -> {
            Row(Modifier.fillMaxSize(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                TwoRowKeyGrid(listOf(esc, tab, ctrl), listOf(ctrlC, paste, clearKey), 5.dp,
                    Modifier.weight(1f).fillMaxHeight(), controller, haptic)
                DPadKeyBlock(5.dp, Modifier.weight(1f).fillMaxHeight(), controller, haptic)
            }
        }
    }
}

@Composable private fun DPadKeyBlock(
    spacing: Dp,
    modifier: Modifier,
    controller: SSHKeyboardController,
    haptic: androidx.compose.ui.hapticfeedback.HapticFeedback
) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(Modifier.weight(1f).fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(spacing)) {
            Spacer(Modifier.weight(1f).fillMaxHeight())
            SSHKeyCap(SSHKeySpec("↑", style = SSHKeyStyle.arrow, repeats = true, action = SSHKeyAction.Nav("up")), Modifier.weight(1f).fillMaxHeight(), false, controller, haptic)
            Spacer(Modifier.weight(1f).fillMaxHeight())
        }
        Row(Modifier.weight(1f).fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(spacing)) {
            SSHKeyCap(SSHKeySpec("←", style = SSHKeyStyle.arrow, repeats = true, action = SSHKeyAction.Nav("left")), Modifier.weight(1f).fillMaxHeight(), false, controller, haptic)
            SSHKeyCap(SSHKeySpec("↓", style = SSHKeyStyle.arrow, repeats = true, action = SSHKeyAction.Nav("down")), Modifier.weight(1f).fillMaxHeight(), false, controller, haptic)
            SSHKeyCap(SSHKeySpec("→", style = SSHKeyStyle.arrow, repeats = true, action = SSHKeyAction.Nav("right")), Modifier.weight(1f).fillMaxHeight(), false, controller, haptic)
        }
    }
}

@Composable private fun TwoRowKeyGrid(
    top: List<SSHKeySpec>,
    bottom: List<SSHKeySpec>,
    spacing: Dp,
    modifier: Modifier,
    controller: SSHKeyboardController,
    haptic: androidx.compose.ui.hapticfeedback.HapticFeedback
) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(Modifier.weight(1f).fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(spacing)) {
            top.forEach { spec -> SSHKeyCap(spec, Modifier.weight(1f).fillMaxHeight(), false, controller, haptic) }
        }
        Row(Modifier.weight(1f).fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(spacing)) {
            bottom.forEach { spec -> SSHKeyCap(spec, Modifier.weight(1f).fillMaxHeight(), false, controller, haptic) }
        }
    }
}

@Composable private fun SSHKeyCap(
    spec: SSHKeySpec,
    modifier: Modifier,
    compact: Boolean,
    controller: SSHKeyboardController,
    haptic: androidx.compose.ui.hapticfeedback.HapticFeedback
) {
    val interactionSource = remember { MutableInteractionSource() }
    val pressed by interactionSource.collectIsPressedAsState()
    var didRepeat by remember { mutableStateOf(false) }

    LaunchedEffect(pressed, spec.repeats) {
        if (!spec.repeats) return@LaunchedEffect
        if (!pressed) return@LaunchedEffect
        didRepeat = false
        delay(360)
        while (true) {
            didRepeat = true
            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
            controller.perform(spec.action)
            delay(85)
        }
    }

    val shape = RoundedCornerShape(if (compact) 8.dp else 10.dp)
    val bg = keyBackground(spec.style)
    val border = keyBorder(spec.style)
    val fg = keyForeground(spec.style)
    val subColor = keySubtitleColor(spec.style)
    val a11y = spec.subtitle?.let { "${spec.label}，$it" } ?: spec.label

    Column(
        modifier
            .graphicsLayer {
                val scale = if (pressed) 0.95f else 1f
                scaleX = scale
                scaleY = scale
            }
            .clip(shape)
            .background(bg)
            .background(if (pressed) Color.White.copy(0.12f) else Color.Transparent)
            .border(0.75.dp, border, shape)
            .clickable(interactionSource = interactionSource, indication = null) {
                if (didRepeat) {
                    didRepeat = false
                } else {
                    haptic.performHapticFeedback(
                        if (spec.style == SSHKeyStyle.danger) HapticFeedbackType.LongPress else HapticFeedbackType.TextHandleMove
                    )
                    controller.perform(spec.action)
                }
            }
            .semantics { contentDescription = a11y }
            .padding(horizontal = 3.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center
    ) {
        Text(
            spec.label,
            color = fg,
            fontFamily = if (spec.style == SSHKeyStyle.symbol) FontFamily.Monospace else FontFamily.Default,
            fontSize = when (spec.style) {
                SSHKeyStyle.symbol -> if (compact) 15.sp else 17.sp
                SSHKeyStyle.arrow -> if (compact) 16.sp else 18.sp
                else -> if (compact) 12.sp else 13.sp
            },
            fontWeight = FontWeight.SemiBold,
            lineHeight = 15.sp,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
        if (!compact && !spec.subtitle.isNullOrEmpty()) {
            Text(
                spec.subtitle,
                color = subColor,
                fontSize = 9.5.sp,
                lineHeight = 11.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

// =============================================================================
// Key Tables (focused 3-page layout, 100% parity with iOS / iPadOS)
// =============================================================================

private fun clearQuickKey(platform: SSHKeyPlatform) = when (platform) {
    SSHKeyPlatform.mac -> SSHKeySpec("⌘K", "清屏", action = SSHKeyAction.ClearMac)
    SSHKeyPlatform.windows -> SSHKeySpec("cls", "清屏", action = SSHKeyAction.Bytes("cls\r".toByteArray()))
    SSHKeyPlatform.linux -> SSHKeySpec("^L", "清屏", action = SSHKeyAction.Bytes(byteArrayOf(0x0c)))
}

private fun lineStartKey(platform: SSHKeyPlatform) = when (platform) {
    SSHKeyPlatform.mac -> SSHKeySpec("⌘←", "行首", action = SSHKeyAction.Bytes(byteArrayOf(0x01)))
    SSHKeyPlatform.windows -> SSHKeySpec("Home", "行首", action = SSHKeyAction.Nav("home"))
    SSHKeyPlatform.linux -> SSHKeySpec("^A", "行首", action = SSHKeyAction.Bytes(byteArrayOf(0x01)))
}

private fun lineEndKey(platform: SSHKeyPlatform) = when (platform) {
    SSHKeyPlatform.mac -> SSHKeySpec("⌘→", "行尾", action = SSHKeyAction.Bytes(byteArrayOf(0x05)))
    SSHKeyPlatform.windows -> SSHKeySpec("End", "行尾", action = SSHKeyAction.Nav("end"))
    SSHKeyPlatform.linux -> SSHKeySpec("^E", "行尾", action = SSHKeyAction.Bytes(byteArrayOf(0x05)))
}

private fun deleteLineKey(platform: SSHKeyPlatform) = when (platform) {
    SSHKeyPlatform.mac -> SSHKeySpec("⌘⌫", "删整行", action = SSHKeyAction.Bytes(byteArrayOf(0x15)))
    SSHKeyPlatform.windows -> SSHKeySpec("清行", "删整行", action = SSHKeyAction.Escape)
    SSHKeyPlatform.linux -> SSHKeySpec("^U", "删整行", action = SSHKeyAction.Bytes(byteArrayOf(0x15)))
}

private fun symbolKeyRows(platform: SSHKeyPlatform, wide: Boolean): Pair<List<SSHKeySpec>, List<SSHKeySpec>> {
    val top = if (platform == SSHKeyPlatform.windows) {
        listOf("\\", ":", "-", "_", "|", ">", "/") + if (wide) listOf("<") else emptyList()
    } else {
        listOf("/", "~", "-", "_", "|", ">", "<") + if (wide) listOf("&") else emptyList()
    }
    val bottom = if (platform == SSHKeyPlatform.windows) {
        listOf("%", "[", "]", "{", "}", "$", ";") + if (wide) listOf("\"") else emptyList()
    } else {
        listOf("\\", "[", "]", "{", "}", "`", "$") + if (wide) listOf("*") else emptyList()
    }
    return top.map { SSHKeySpec(it, style = SSHKeyStyle.symbol, action = SSHKeyAction.Text(it)) } to
        bottom.map { SSHKeySpec(it, style = SSHKeyStyle.symbol, action = SSHKeyAction.Text(it)) }
}

private fun moreKeyRows(
    platform: SSHKeyPlatform,
    altMode: SSHModifierState,
    scrollMode: Boolean
): Pair<List<SSHKeySpec>, List<SSHKeySpec>> {
    val altKey = SSHKeySpec(platform.altLabel, modifierSubtitle(altMode), modifierStyle(altMode), action = SSHKeyAction.ToggleAlt)
    val copyKey = SSHKeySpec(if (platform == SSHKeyPlatform.mac) "⌘C" else "复制", if (platform == SSHKeyPlatform.mac) "复制" else "当前屏", action = SSHKeyAction.Copy)
    val scrollKey = SSHKeySpec(
        if (scrollMode) "滑屏中" else "滑屏",
        if (scrollMode) "手势翻历史" else "翻历史",
        if (scrollMode) SSHKeyStyle.activeToggle else SSHKeyStyle.normal,
        action = SSHKeyAction.ToggleScrollMode
    )
    val top = listOf(
        lineStartKey(platform),
        lineEndKey(platform),
        deleteLineKey(platform),
        copyKey,
        SSHKeySpec("PgUp", "上翻页", action = SSHKeyAction.Bytes(SSHEscapeSequences.pageUp))
    )
    val bottom = listOf(
        altKey,
        SSHKeySpec("^R", "搜历史", action = SSHKeyAction.Bytes(byteArrayOf(0x12))),
        SSHKeySpec("↵", "回车", action = SSHKeyAction.Bytes(SSHEscapeSequences.ret)),
        scrollKey,
        SSHKeySpec("PgDn", "下翻页", action = SSHKeyAction.Bytes(SSHEscapeSequences.pageDown))
    )
    return top to bottom
}

private fun modifierStyle(state: SSHModifierState) = when (state) {
    SSHModifierState.off -> SSHKeyStyle.normal
    SSHModifierState.once -> SSHKeyStyle.modifierOnce
    SSHModifierState.locked -> SSHKeyStyle.modifierLocked
}

private fun modifierSubtitle(state: SSHModifierState) = when (state) {
    SSHModifierState.off -> "组合键"
    SSHModifierState.once -> "一次"
    SSHModifierState.locked -> "已锁定"
}

private fun keyBackground(style: SSHKeyStyle) = when (style) {
    SSHKeyStyle.normal, SSHKeyStyle.symbol -> Color(0xff272932)
    SSHKeyStyle.arrow -> Color(0xff2e323f)
    SSHKeyStyle.danger -> Color(0x28ff6b63)
    SSHKeyStyle.modifierOnce -> Color(0x3b4e9cff)
    SSHKeyStyle.modifierLocked -> Color(0xff4e9cff)
    SSHKeyStyle.activeToggle -> Color(0x334cd98b)
}

private fun keyBorder(style: SSHKeyStyle) = when (style) {
    SSHKeyStyle.normal, SSHKeyStyle.symbol -> Color.White.copy(0.09f)
    SSHKeyStyle.arrow -> Color.White.copy(0.14f)
    SSHKeyStyle.danger -> Color(0x52ff6b63)
    SSHKeyStyle.modifierOnce -> Color(0x994e9cff)
    SSHKeyStyle.modifierLocked -> Color(0xff8bc4ff)
    SSHKeyStyle.activeToggle -> Color(0x804cd98b)
}

private fun keyForeground(style: SSHKeyStyle) = when (style) {
    SSHKeyStyle.danger -> Color(0xffffb8b3)
    SSHKeyStyle.modifierOnce -> Color(0xffdcecff)
    SSHKeyStyle.modifierLocked -> Color(0xff061326)
    SSHKeyStyle.activeToggle -> Color(0xffa6f2c7)
    else -> Color(0xfff3f5fa)
}

private fun keySubtitleColor(style: SSHKeyStyle) = when (style) {
    SSHKeyStyle.danger -> Color(0xffe28e88)
    SSHKeyStyle.modifierOnce -> Color(0xff9fc7ff)
    SSHKeyStyle.modifierLocked -> Color(0xff0b264a)
    SSHKeyStyle.activeToggle -> Color(0xff7ee3ab)
    else -> Color(0xff8f95a6)
}
