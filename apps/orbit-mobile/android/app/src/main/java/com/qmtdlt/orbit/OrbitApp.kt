@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.qmtdlt.orbit

import android.content.Intent
import android.os.Bundle
import android.view.KeyEvent
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.*
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.*
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.*
import kotlinx.coroutines.*

class MainActivity : ComponentActivity() {
    private val store: DeviceStore by viewModels()
    private val home get() = store.home
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        if (savedInstanceState == null) handleIntent(intent)
        setContent { OrbitTheme { OrbitHome(home) } }
    }
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0 &&
            (event.isCtrlPressed || event.isMetaPressed) && !event.isAltPressed && !event.isShiftPressed &&
            home.terminal == null && !home.workspacePresented && !home.pairing && !home.settingsPresented) {
            val width = resources.configuration.screenWidthDp
            when (event.keyCode) {
                KeyEvent.KEYCODE_COMMA -> if (width >= 600) { home.settingsPresented = true; return true }
                KeyEvent.KEYCODE_BACKSLASH -> if (width >= 600) {
                    if (width >= 960) home.sidebarCollapsed = !home.sidebarCollapsed
                    else home.tab = HomeTab.devices
                    return true
                }
                KeyEvent.KEYCODE_W -> if (home.link != null && (width >= 600 || home.tab == HomeTab.conversations)) {
                    home.path = null
                    home.clearConversation()
                    return true
                }
            }
        }
        return super.dispatchKeyEvent(event)
    }
    override fun onNewIntent(intent: Intent) { super.onNewIntent(intent); handleIntent(intent) }
    private fun handleIntent(intent: Intent) {
        if (intent.action == Intent.ACTION_VIEW) {
            val link = intent.dataString ?: return
            if (listOf(SpaceInvite.prefix, JoinLink.request, JoinLink.response).any { link.startsWith(it) }) {
                store.workspace.routedLink = link
                home.pairing = false
                if (home.settingsPage != "设备与授权" || (home.tab != HomeTab.settings && !home.settingsPresented)) home.workspacePresented = true
            }
        } else store.notifications.userNotificationCenter(intent)
    }
    override fun onStart() {
        super.onStart()
        store.restore()
        store.setBackgrounded(false)
        store.notifications.refresh()
    }
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) store.clipboard.focus()
    }
    override fun onStop() {
        if (!isChangingConfigurations) store.setBackgrounded(true)
        super.onStop()
    }
    override fun onDestroy() {
        if (isFinishing) store.current?.close()
        super.onDestroy()
    }
}

enum class HomeTab(val title: String) { devices("设备管理"), conversations("对话"), settings("设置") }
data class DeviceDestination(val core: Connection, val agent: ProjectAgent, val projectID: String? = null)
data class OrbitDevicePane(val sidebar: Boolean, val visible: Boolean, val selection: VisitID? = null)
val LocalPane = compositionLocalOf { OrbitDevicePane(false, true) }
class HomeState(val store: DeviceStore) {
    var tab by mutableStateOf(HomeTab.devices)
    var path by mutableStateOf<DeviceDestination?>(null)
    var link by mutableStateOf<ConversationLink?>(null)
    var pairing by mutableStateOf(false)
    var terminal by mutableStateOf<Connection?>(null)
    var settingsPresented by mutableStateOf(false)
    var workspacePresented by mutableStateOf(false)
    var sidebarCollapsed by mutableStateOf(false)
    var routeError by mutableStateOf<String?>(null)
    var settingsPage by mutableStateOf<String?>(null)
    fun clearConversation() {
        store.current?.close()
        store.current = null
        link = null
        sidebarCollapsed = false
        tab = HomeTab.devices
    }
    fun openConversation(row: ConversationLink) {
        if (!row.core.isPaired) return
        if (link?.id != row.id || link?.core !== row.core) {
            store.current?.close()
            link = row
            store.current = Chat(row.core, row.conversation.id)
        }
        settingsPresented = false
        tab = HomeTab.conversations
    }
    fun created(old: Chat, row: Conversation, connected: Chat) {
        val current = link
        if (old !== store.current || current == null) { connected.close(); return }
        val resolved = ConversationLink(old.core, current.project, row, routeID = current.navigationID)
        link = resolved
        store.current = connected
        store.scope.launch { old.core.rememberCreated(row, current.project) }
    }
}

@Composable fun OrbitHome(home: HomeState) {
    val store = home.store
    val notifications = store.notifications
    val deviceIDs = store.devices.map { it.id }
    LaunchedEffect(store.devices.map { it.record.scopeKey to it.policy }) { store.clipboard.updateRoutes() }
    LaunchedEffect(store.backgrounded) {
        if (!store.backgrounded) while (isActive) { store.workspace.sync(); delay(30000) }
    }
    LaunchedEffect(deviceIDs, notifications.enabled, notifications.showDetails, store.backgrounded) {
        if (!store.backgrounded) notifications.sync(store.devices, notifications.showDetails)
    }
    LaunchedEffect(deviceIDs) {
        if (home.path?.core?.isPaired == false) home.path = null
        if (home.link?.core?.isPaired == false) home.clearConversation()
        if (home.terminal?.isPaired == false) home.terminal = null
    }
    LaunchedEffect(notifications.destination, store.backgrounded) {
        if (store.backgrounded) return@LaunchedEffect
        val route = notifications.destination ?: return@LaunchedEffect
        try {
            val core = store.devices.find { it.record.credentials.origin.trimEnd('/') == route.origin } ?: fail("这台电脑尚未配对")
            core.restoreLibrary()
            val row = core.cachedLibrary?.conversations?.find { it.conversation.id == route.session }
                ?: core.library(true).conversations.find { it.conversation.id == route.session } ?: fail("电脑上找不到这条对话")
            home.openConversation(row)
        } catch (e: Exception) { home.routeError = e.reason() }
        notifications.destination = null
    }
    val color = when {
        home.tab == HomeTab.settings -> Group
        home.tab == HomeTab.devices && home.path == null -> if (isSystemInDarkTheme()) Color(0xff040404) else Color(0xfffbfbfb)
        else -> Paper
    }
    BoxWithConstraints(Modifier.fillMaxSize().background(color).systemBarsPadding()) {
        val sidebar = maxWidth >= 600.dp
        val docked = maxWidth >= 960.dp
        val paneWidth = if (sidebar) (maxWidth * .30f).coerceIn(350.dp, 380.dp) else maxWidth
        val imeVisible = WindowInsets.ime.getBottom(LocalDensity.current) > 1
        LaunchedEffect(sidebar) {
            if (sidebar && home.tab == HomeTab.settings) {
                home.tab = if (home.link == null) HomeTab.devices else HomeTab.conversations
                home.settingsPresented = true
            }
        }
        Column(Modifier.fillMaxSize().imePadding()) {
            Box(Modifier.weight(1f)) { workspace(home, sidebar, docked, paneWidth) }
            if (!sidebar && !imeVisible) bottomNavigation(home)
        }
    }
    if (home.pairing) Sheet({ home.pairing = false }) { PairView(home) }
    if (home.settingsPresented) Sheet({ home.settingsPresented = false }) { SettingsView(home, true) }
    WorkspaceURLPresentation(home)
    home.terminal?.let { core -> FullScreen({ home.terminal = null }) { SSHTerminalScreen(core) { home.terminal = null } } }
    home.routeError?.let { Alert("无法打开对话", it, { home.routeError = null }) }
}

@Composable private fun WorkspaceURLPresentation(home: HomeState) {
    if (home.workspacePresented) Sheet({ home.workspacePresented = false }) {
        WorkspaceView(home.store) { home.workspacePresented = false }
    }
}

@Composable private fun workspace(home: HomeState, sidebar: Boolean, docked: Boolean, paneWidth: Dp) {
    val visible = if (docked) !home.sidebarCollapsed else home.tab == HomeTab.devices
    val coversChat = sidebar && !docked && visible
    val pane = OrbitDevicePane(sidebar, visible, home.link?.id.takeIf { sidebar })
    val reading = !home.store.backgrounded && (docked || home.tab == HomeTab.conversations) && !home.settingsPresented
    val holder = rememberSaveableStateHolder()
    val inset by animateDpAsState(if (visible && docked) paneWidth else 0.dp, tween(220), label = "column")
    val drawer by animateDpAsState(if (visible || !sidebar) 0.dp else -paneWidth, tween(220), label = "drawer")
    LaunchedEffect(reading, home.link?.id, home.store.devices) {
        home.store.devices.forEach { core -> core.activity.view(home.link?.takeIf { it.core === core && reading }?.conversation?.id) }
    }
    BackHandler(enabled = !visible || home.path != null || coversChat || home.tab == HomeTab.settings) {
        when {
            home.tab == HomeTab.settings && home.settingsPage != null -> home.settingsPage = null
            visible && home.path != null -> home.path = null
            coversChat -> home.tab = HomeTab.conversations
            else -> { home.sidebarCollapsed = false; home.tab = HomeTab.devices }
        }
    }
    CompositionLocalProvider(LocalPane provides pane) {
        Box(Modifier.fillMaxSize()) {
            if (sidebar || !visible) Box(Modifier.padding(start = inset).fillMaxSize()) {
                holder.SaveableStateProvider(if (sidebar || home.tab == HomeTab.conversations) "chat" else "settings") {
                    tabPages(home, sidebar, docked, visible, coversChat)
                }
            }
            if (coversChat) Box(Modifier.fillMaxSize().background(Color.Black.copy(.22f))
                .clickable { home.tab = HomeTab.conversations }.semantics { contentDescription = "收起侧边栏" })
            if (visible || sidebar) Box(Modifier.width(paneWidth).offset(x = drawer)
                .then(if (sidebar) Modifier.background(Group) else Modifier)) {
                holder.SaveableStateProvider("devices") { devicePane(home, sidebar) }
            }
        }
    }
}
@Composable private fun devicePane(home: HomeState, sidebar: Boolean) {
    Column(Modifier.fillMaxSize()) {
        Box(Modifier.weight(1f)) {
            val route = home.path
            if (route == null) DevicesView(home) else key(route) { ProjectsView(home, route) }
        }
        if (sidebar) {
            HorizontalDivider(color = Rail)
            Row(Modifier.padding(horizontal = 8.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                if (home.path != null) LinkText("设备管理") { home.path = null }
                Row(Modifier.weight(1f).height(44.dp).clickable { home.settingsPresented = true }.padding(horizontal = 10.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    HomeTab.settings.icon(false)
                    Text("设置", fontSize = 15.sp, fontWeight = FontWeight.Medium)
                }
            }
        }
    }
}
@Composable private fun tabPages(home: HomeState, sidebar: Boolean, docked: Boolean, visible: Boolean, covered: Boolean) {
    if (!sidebar && home.tab == HomeTab.settings) { SettingsView(home); return }
    val link = home.link
    val chat = home.store.current
    val toggleSidebar: () -> Unit = {
        if (docked) home.sidebarCollapsed = !home.sidebarCollapsed else home.tab = HomeTab.devices
    }
    Box(Modifier.fillMaxSize().background(Paper)) {
        if (link != null && chat != null) key(link.navigationID) {
            ChatView(home, link, chat, covered, if (sidebar) toggleSidebar else null)
        } else if (sidebar) {
            emptyConversationPlaceholder(home, visible, toggleSidebar)
            ActionIcon(Icons.AutoMirrored.Rounded.ViewSidebar, "切换侧边栏", click = toggleSidebar)
        } else {
            compactEmptyConversationPlaceholder(home)
        }
    }
}
@Composable private fun compactEmptyConversationPlaceholder(home: HomeState) {
    val empty = home.store.devices.isEmpty()
    Column(Modifier.fillMaxSize().padding(32.dp), verticalArrangement = Arrangement.spacedBy(14.dp, Alignment.CenterVertically),
        horizontalAlignment = Alignment.CenterHorizontally) {
        Image(painterResource(R.drawable.orbit_mark), null, Modifier.size(52.dp).clip(RoundedCornerShape(14.dp)).alpha(.88f))
        Text(if (empty) "欢迎使用 Orbit" else "尚未打开对话", fontSize = 20.sp, fontWeight = FontWeight.SemiBold)
        Text(if (empty) "添加电脑后即可开始对话。" else "在「设备管理」中选择项目或最近对话。",
            Modifier.widthIn(max = 280.dp), color = Muted, textAlign = TextAlign.Center)
        Spacer(Modifier.height(2.dp))
        ConnectionAction(if (empty) "添加设备" else "前往设备管理", full = false) {
            if (empty) home.pairing = true else home.tab = HomeTab.devices
        }
    }
}
@Composable private fun emptyConversationPlaceholder(home: HomeState, visible: Boolean, toggle: () -> Unit) {
    val empty = home.store.devices.isEmpty()
    Column(Modifier.fillMaxSize().padding(32.dp), verticalArrangement = Arrangement.spacedBy(14.dp, Alignment.CenterVertically),
        horizontalAlignment = Alignment.CenterHorizontally) {
        Image(painterResource(R.drawable.orbit_mark), null, Modifier.size(56.dp).clip(RoundedCornerShape(14.dp)))
        Text(if (empty) "欢迎使用 Orbit" else "选择一条对话", fontSize = 20.sp, fontWeight = FontWeight.SemiBold)
        Text(if (empty) "添加一台电脑后，可以在这里浏览项目并继续对话。" else if (visible) "在左侧选择最近对话，或进入电脑项目新建会话。"
            else "打开侧边栏选择最近对话，或进入电脑项目新建会话。", Modifier.widthIn(max = 320.dp), color = Muted, textAlign = TextAlign.Center)
        if (empty) ConnectionAction("添加设备", full = false) { home.pairing = true }
        else if (!visible) LinkText("打开侧边栏", click = toggle)
    }
}

@Composable private fun bottomNavigation(home: HomeState) {
    val offset by animateDpAsState((86 * home.tab.ordinal).dp, tween(200), label = "selection")
    Box(Modifier.fillMaxWidth().height(44.dp), contentAlignment = Alignment.Center) {
        HorizontalDivider(Modifier.align(Alignment.TopCenter), thickness = .5.dp, color = Ink.copy(.10f))
        Box(Modifier.width(238.dp), contentAlignment = Alignment.CenterStart) {
            Box(Modifier.offset(x = offset).size(66.dp, 40.dp).background(Muted.copy(.14f), CircleShape))
            Row(horizontalArrangement = Arrangement.spacedBy(20.dp)) {
                HomeTab.entries.forEach { item ->
                    val selected = home.tab == item
                    Box(Modifier.size(66.dp, 44.dp).clip(CircleShape).selectable(selected, role = Role.Tab) {
                        if (selected && item == HomeTab.devices) home.path = null else home.tab = item
                    }.semantics { contentDescription = item.title }, contentAlignment = Alignment.Center) { item.icon(selected) }
                }
            }
        }
    }
}
@Composable private fun HomeTab.icon(selected: Boolean) {
    val ink = if (selected) Ink else Muted
    val inset = Paper
    Canvas(Modifier.size(24.dp)) {
        scale(size.width / 24f, pivot = Offset.Zero) {
            fun draw(path: Path) {
                if (selected) drawPath(path, ink)
                drawPath(path, ink, style = Stroke(1.8f, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }
            fun line(start: Float, end: Float, y: Float, color: Color = ink) {
                drawLine(color, Offset(start, y), Offset(end, y), 1.8f, StrokeCap.Round)
            }
            when (this@icon) {
                HomeTab.devices -> {
                    draw(Path().apply { addRoundRect(RoundRect(Rect(1.45f, 3f, 22.55f, 17.4f), CornerRadius(3.8f))) })
                    line(8.1f, 15.9f, 21f)
                }
                HomeTab.conversations -> {
                    draw(Path().apply {
                        moveTo(2f,11f)
                        cubicTo(2f,5.7f,5.6f,2.5f,12f,2.5f)
                        cubicTo(18.4f,2.5f,22f,5.7f,22f,11f)
                        cubicTo(22f,16.6f,18.2f,19.6f,12f,19.6f)
                        cubicTo(10.8f,19.6f,10f,19.5f,9.1f,19.35f)
                        cubicTo(7.75f,20.4f,6.4f,21f,4.7f,21.3f)
                        quadraticTo(3.8f,21.45f,4.1f,20.55f)
                        quadraticTo(4.8f,19f,4.9f,17.4f)
                        cubicTo(2.95f,15.9f,2f,13.7f,2f,11f)
                        close()
                    })
                    line(8f,16f,9.25f, if (selected) inset else ink)
                    line(8f,13f,13.05f, if (selected) inset else ink)
                }
                HomeTab.settings -> for (center in listOf(Offset(15.8f,7f), Offset(8.2f,17f))) {
                    line(2.5f,center.x-2.8f,center.y)
                    line(center.x+2.8f,21.5f,center.y)
                    draw(Path().apply { addOval(Rect(center,2.8f)) })
                }
            }
        }
    }
}
