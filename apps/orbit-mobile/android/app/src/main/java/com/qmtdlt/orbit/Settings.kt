@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.qmtdlt.orbit

import android.Manifest
import android.content.Intent
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.*
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import kotlinx.coroutines.*
import kotlinx.serialization.Serializable

@Composable fun SettingsView(home: HomeState, modal: Boolean = false) {
    val store = home.store
    val context = LocalContext.current
    val notifications = store.notifications
    val close: () -> Unit = { home.settingsPage = null }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        notifications.refresh(request = true, granted = granted)
    }
    BackHandler(home.settingsPage != null, close)
    Column(Modifier.pageSize().background(Group)) {
        when (home.settingsPage) {
            "通讯方式" -> ConnectionSettingsView(store, close)
            "设备与授权" -> WorkspaceView(store, close)
            "共享剪贴板" -> ClipboardView(store, close, modal = false)
            "朗读方式与音色" -> SpeechSettingsView(store, close)
            "用量与限额" -> UsageSettingsView(store, close)
            else -> {
                TopBar("设置") { if (modal) LinkText("完成") { home.settingsPresented = false } }
                Form {
                    Section("对话", Icons.Rounded.ChatBubbleOutline,
                        if (store.sendMode == ChatSendMode.immediate) "回复期间，新消息会加入当前任务。部分对话只支持排队。" else "新消息会等本轮回复结束后再发送。") {
                        NavRow("快捷提示词") { home.settingsPage = "快捷提示词" }
                        Separator()
                        PickerRow("默认发送方式", store.sendMode, ChatSendMode.entries, { it.title }) {
                            store.sendMode = it
                            store.defaults.edit().putString(ChatSendMode.preferenceKey, it.value).apply()
                        }
                    }
                    Section("语音朗读", Icons.AutoMirrored.Rounded.VolumeUp, if (store.autoRead) "仅在当前对话打开时朗读。" else null) {
                        ToggleRow("自动朗读新回复", store.autoRead) {
                            store.autoRead = it
                            store.defaults.edit().putBoolean("orbit.autoRead", it).apply()
                        }
                        Separator()
                        NavRow("朗读方式与音色") { home.settingsPage = "朗读方式与音色" }
                    }
                    Section("任务完成通知", Icons.Rounded.NotificationsNone,
                        "由本机向已配对电脑查询进度。后台检查可能延迟。开启详情后，助手、项目、对话标题和回复节选可能出现在锁屏上。") {
                        val system = notifications.denied || notifications.enabled
                        FormRow(if (system) "系统通知设置" else "开启通知", notifications.status, click = {
                            if (system) context.startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                                .putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName))
                            else if (Build.VERSION.SDK_INT >= 33) permission.launch(Manifest.permission.POST_NOTIFICATIONS)
                            else notifications.refresh(true)
                        }) { Glyph(if (system) Icons.Rounded.NorthEast else Icons.Rounded.NotificationsActive, color = Muted) }
                        Separator()
                        ToggleRow("显示任务详情", notifications.showDetails) {
                            notifications.showDetails = it
                            store.defaults.edit().putBoolean("orbit.pushDetails", it).apply()
                        }
                    }
                    Section("连接与用量", Icons.Rounded.Language) {
                        NavRow("设备与授权") { home.settingsPage = "设备与授权" }
                        Separator()
                        NavRow("通讯方式") { home.settingsPage = "通讯方式" }
                        Separator()
                        NavRow("共享剪贴板") { home.settingsPage = "共享剪贴板" }
                        Separator()
                        NavRow("用量与限额") { home.settingsPage = "用量与限额" }
                    }
                    Text("Orbit " + BuildConfig.VERSION_NAME, Modifier.fillMaxWidth(), textAlign = TextAlign.Center, color = Muted, fontSize = 13.sp)
                }
            }
        }
    }
    if (home.settingsPage == "快捷提示词") Sheet(close) { QuickPromptSettings(store, close) }
}
@Composable private fun ConnectionSettingsView(store: DeviceStore, close: () -> Unit) {
    var error by remember { mutableStateOf<String?>(null) }
    fun policy(core: Connection, option: ConnectionPolicy) {
        try { core.setPolicy(option) } catch (e: Exception) { error = e.reason() }
    }
    TopBar("通讯方式", close)
    if (!store.loaded) EmptyView("无法读取设备", store.notice ?: "请解锁后重试。") { LinkText("重新读取设备") { store.restore() } }
    else if (store.devices.isEmpty()) EmptyView("尚未配对电脑", "先在「设备管理」中添加电脑，再为它选择通讯方式。")
    else Form {
        store.devices.forEach { core ->
            val hint = when {
                !core.lanReady -> "请先通过 Tailscale 连接已更新的 Orbit Core，验证电脑身份后即可使用局域网。"
                core.policy == ConnectionPolicy.automatic -> "优先使用局域网，无法直连时自动使用 Tailscale。"
                core.policy == ConnectionPolicy.lanOnly && core.routeLabel == null -> "请确认这台设备与电脑在同一子网。"
                else -> null
            }
            Section(core.name, footer = hint) {
                PickerRow("通讯方式", core.policy, ConnectionPolicy.entries, { it.title }, { it != ConnectionPolicy.lanOnly || core.lanReady }) { policy(core, it) }
                Separator()
                FormRow("当前连接") { Text(core.routeLabel ?: "未连接", color = Muted) }
                Separator()
                key(core, core.policy) { ConnectionCheck(core) }
            }
        }
    }
    error?.let { Alert("无法保存通讯方式", it, { error = null }) }
}

class OrbitScannerActivity : com.journeyapps.barcodescanner.CaptureActivity()

@Composable fun Scanner(found: (String) -> Unit, failed: (String) -> Unit): () -> Unit {
    val current by rememberUpdatedState(found)
    val failure by rememberUpdatedState(failed)
    var scanning by remember { mutableStateOf(false) }
    fun dataScanner(result: com.journeyapps.barcodescanner.ScanIntentResult) {
        scanning = false
        result.contents?.takeIf { it.isNotEmpty() }?.let(current)
    }
    val scanner = rememberLauncherForActivityResult(ScanContract(), ::dataScanner)
    fun makeCoordinator() = ScanOptions().setDesiredBarcodeFormats(ScanOptions.QR_CODE)
        .setCaptureActivity(OrbitScannerActivity::class.java).setOrientationLocked(false)
        .setBeepEnabled(false).setPrompt("扫描配对二维码")
    fun makeUIViewController() { scanner.launch(makeCoordinator()) }
    fun updateUIViewController(granted: Boolean) {
        if (!granted) failure("可在系统设置中允许 Orbit 使用相机，或直接粘贴配对链接。")
        else if (!scanning) {
            scanning = true
            try { makeUIViewController() } catch (_: Exception) {
                scanning = false
                failure("相机暂时不可用，请粘贴配对链接。")
            }
        }
    }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission(), ::updateUIViewController)
    fun scan() { if (!scanning) permission.launch(Manifest.permission.CAMERA) }
    return ::scan
}
@Serializable private data class Claim(val ticket: String, val code: String)
@Composable fun PairView(home: HomeState) {
    val store = home.store
    val scope = rememberCoroutineScope()
    var link by remember { mutableStateOf("") }
    var name by remember { mutableStateOf(Build.MODEL) }
    var pending by remember { mutableStateOf<Pair<Credentials, String>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var sending by remember { mutableStateOf(false) }
    fun acceptInvitation(value: String) {
        store.workspace.routedLink = value
        home.pairing = false
        home.workspacePresented = true
    }
    suspend fun claim() {
        if (sending || pending != null) return
        val input = link.trim()
        if (input.startsWith(SpaceInvite.prefix) || input.startsWith(JoinLink.request) || input.startsWith(JoinLink.response)) {
            acceptInvitation(input)
            return
        }
        if (name.isBlank()) { error = "请填写设备名称。"; return }
        sending = true
        try {
            val invite = Invitation(input)
            val result = OrbitHTTP.pair<Claim>("pair/request", fields("invite" to invite.token, "name" to name.trim()), invite.origin)
            error = null
            link = ""
            pending = Credentials(invite.origin, result.ticket) to result.code
        } catch (e: Exception) { error = e.reason() }
        finally { sending = false }
    }
    val scan = Scanner({ link = it; scope.launch { claim() } }, { error = it })
    TopBar("添加设备", { home.pairing = false }, true)
    Form {
        val request = pending
        if (request != null) {
            ConnectionHeader("等待电脑批准", "请在电脑上核对确认码，勾选所需权限后点「确认配对」。", Icons.Rounded.Lock)
            Section {
                SelectionContainer { Text(request.second, Modifier.fillMaxWidth().padding(vertical = 20.dp),
                    fontSize = 34.sp, fontWeight = FontWeight.Bold, fontFamily = FontFamily.Monospace, textAlign = TextAlign.Center) }
            }
            Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) { LinkText("取消配对") { pending = null; error = null } }
        } else {
            if (!store.workspace.hasIdentity) Section { NavRow("接受设备邀请", icon = Icons.Rounded.Devices) { acceptInvitation("") } }
            ConnectionHeader("连接到电脑", "在电脑的 Orbit 管理页生成配对邀请，\n并在这台设备上打开 Tailscale。")
            Section {
                InputRow("设备名称", name, "Android") { name = it }
                Separator()
                InputRow("配对或邀请链接", link, "粘贴链接", fieldModifier = Modifier.testTag("invite"), suffix = {
                    if (link.isNotEmpty()) ActionIcon(Icons.Rounded.QrCodeScanner, "重新扫码", click = scan)
                }) { link = it }
            }
            if (link.isEmpty() && !sending) ConnectionAction("扫描二维码", Icons.Rounded.QrCodeScanner, action = scan)
            else ConnectionAction(if (sending) "正在申请…" else if (link.startsWith(SpaceInvite.prefix)) "查看邀请" else "申请配对",
                enabled = !sending && name.isNotBlank()) { scope.launch { claim() } }
        }
        error?.takeIf { it.isNotBlank() }?.let { message ->
            Section { Text(message, Modifier.padding(horizontal = 16.dp, vertical = 12.dp), color = Danger, fontSize = 14.sp, lineHeight = 19.sp) }
        }
    }
    LaunchedEffect(pending, store.backgrounded) {
        if (store.backgrounded) return@LaunchedEffect
        val pair = pending?.first ?: return@LaunchedEffect
        while (isActive) {
            try {
                val result = OrbitHTTP.pair<Map<String, String>>("pair/status", fields("ticket" to pair.ticket), pair.origin)
                error = null
                if (result["status"] == "paired") {
                    store.add(PairedHost(pair, result["name"], os = result["os"], lan = LANIdentity.from(result)))
                    home.pairing = false
                    break
                }
            } catch (e: Exception) {
                error = e.reason()
                if (e is OrbitFailure && e.status == 403) { pending = null; break }
            }
            delay(2000)
        }
    }
}
