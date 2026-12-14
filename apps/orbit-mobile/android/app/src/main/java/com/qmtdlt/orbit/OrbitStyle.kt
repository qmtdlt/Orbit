@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.qmtdlt.orbit

import androidx.compose.animation.core.animateDpAsState
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.*

val Ink: Color @Composable get() = MaterialTheme.colorScheme.onBackground
val Muted: Color @Composable get() = MaterialTheme.colorScheme.onSurfaceVariant
val Paper: Color @Composable get() = MaterialTheme.colorScheme.background
val Group: Color @Composable get() = MaterialTheme.colorScheme.surfaceVariant
val Panel: Color @Composable get() = MaterialTheme.colorScheme.surface
val Rail: Color @Composable get() = Ink.copy(alpha = .075f)
val Accent: Color @Composable get() = if (isSystemInDarkTheme()) Color(0xffff9f0a) else Color(0xffab4a0a)
val Blue: Color @Composable get() = if (isSystemInDarkTheme()) Color(0xff0a84ff) else Color(0xff007aff)
val Danger = Color(0xffff453a)
val Success = Color(0xff34c759)
val Orange = Color(0xffff9500)

internal val HomeBarHeight = 58.dp
private val LocalInSheet = staticCompositionLocalOf { false }

@Composable internal fun Modifier.pageSize() = if (LocalInSheet.current) fillMaxWidth() else fillMaxSize()

@Composable fun OrbitTheme(dark: Boolean = isSystemInDarkTheme(), content: @Composable () -> Unit) {
    val black = Color.Black
    val white = Color.White
    val colors = if (dark) darkColorScheme(primary = white, onPrimary = black, background = black, onBackground = white,
        surface = Color(0xff1c1c1e), surfaceVariant = black, onSurface = white, onSurfaceVariant = Color(0xff99999f),
        surfaceContainer = Color(0xff2c2c2e), surfaceContainerHigh = Color(0xff2c2c2e))
    else lightColorScheme(primary = black, onPrimary = white, background = white, onBackground = black,
        surface = white, surfaceVariant = Color(0xfff2f2f7), onSurface = black, onSurfaceVariant = Color(0xff737379),
        surfaceContainer = white, surfaceContainerHigh = white)
    MaterialTheme(colorScheme = colors) {
        CompositionLocalProvider(LocalContentColor provides colors.onBackground) {
            ProvideTextStyle(TextStyle(fontSize = 17.sp, lineHeight = 22.sp, color = Color.Unspecified)) { content() }
        }
    }
}

@Composable fun Glyph(icon: ImageVector, label: String? = null, size: Int = 21, color: Color = Ink) {
    Icon(icon, label, Modifier.size(size.dp), tint = color)
}
@Composable fun ActionIcon(icon: ImageVector, label: String, enabled: Boolean = true, color: Color = Ink,
                           size: Int = 22, circle: Boolean = false, modifier: Modifier = Modifier, click: () -> Unit) {
    Box(modifier.size(44.dp).clip(CircleShape).then(if (circle) Modifier.background(Panel)
        .border(.65.dp, Ink.copy(.09f), CircleShape) else Modifier).clickable(enabled = enabled, onClick = click),
        contentAlignment = Alignment.Center) {
        Glyph(icon, label, size, if (enabled) color else color.copy(alpha = .28f))
    }
}
@Composable fun LinkText(title: String, color: Color = Ink, enabled: Boolean = true, size: Int = 16, click: () -> Unit) {
    Box(Modifier.defaultMinSize(44.dp, 44.dp).clip(RoundedCornerShape(10.dp)).clickable(enabled = enabled, onClick = click)
        .padding(horizontal = 6.dp), contentAlignment = Alignment.Center) {
        Text(title, color = if (enabled) color else Muted.copy(.5f), fontSize = size.sp, fontWeight = FontWeight.Medium)
    }
}
@Composable fun TopBar(title: String = "", back: (() -> Unit)? = null, close: Boolean = false,
                       actions: @Composable RowScope.() -> Unit = {}) {
    Box(Modifier.fillMaxWidth().height(58.dp).padding(horizontal = 14.dp), contentAlignment = Alignment.Center) {
        if (title.isNotEmpty()) Text(title, Modifier.padding(horizontal = 54.dp), fontSize = 17.sp,
            fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (back != null) Row(Modifier.align(Alignment.CenterStart)) {
            ActionIcon(if (close) Icons.Rounded.Close else Icons.Rounded.ChevronLeft, if (close) "关闭" else "返回",
                size = if (close) 21 else 27, circle = true, click = back)
        }
        Row(Modifier.align(Alignment.CenterEnd), verticalAlignment = Alignment.CenterVertically, content = actions)
    }
}
@Composable fun Form(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    Column(modifier.pageSize().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp), content = content)
}
@Composable fun Section(title: String? = null, icon: ImageVector? = null, footer: String? = null,
                        content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(7.dp)) {
        if (!title.isNullOrEmpty()) sectionTitle(title, icon)
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(Panel), content = content)
        if (!footer.isNullOrEmpty()) Text(footer, Modifier.padding(horizontal = 14.dp), color = Muted, fontSize = 13.sp, lineHeight = 18.sp)
    }
}
@Composable fun sectionTitle(title: String, icon: ImageVector? = null) {
    Row(Modifier.padding(horizontal = 14.dp), horizontalArrangement = Arrangement.spacedBy(7.dp), verticalAlignment = Alignment.CenterVertically) {
        if (icon != null) Glyph(icon, size = 19, color = Muted)
        Text(title, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = Muted)
    }
}
@Composable fun Separator() = HorizontalDivider(Modifier.padding(start = 16.dp), thickness = .5.dp, color = Ink.copy(.13f))
@Composable fun FormRow(title: String, detail: String? = null, color: Color = Ink, icon: ImageVector? = null,
                        click: (() -> Unit)? = null, leading: @Composable (() -> Unit)? = null,
                        trailing: @Composable RowScope.() -> Unit = {}) {
    Row(Modifier.fillMaxWidth().then(if (click != null) Modifier.clickable(onClick = click) else Modifier)
        .heightIn(min = 48.dp).padding(horizontal = 16.dp, vertical = 9.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        if (leading != null) leading() else if (icon != null) Glyph(icon, size = 20, color = color)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(title, color = color, fontSize = 17.sp, lineHeight = 22.sp)
            if (!detail.isNullOrEmpty()) Text(detail, color = Muted, fontSize = 13.sp, lineHeight = 17.sp)
        }
        trailing()
    }
}
@Composable fun NavRow(title: String, detail: String? = null, icon: ImageVector? = null, click: () -> Unit) {
    FormRow(title, detail, icon = icon, click = click) { Glyph(Icons.Rounded.ChevronRight, size = 18, color = Muted.copy(.6f)) }
}
@Composable fun ToggleRow(title: String, value: Boolean, detail: String? = null, change: (Boolean) -> Unit) {
    FormRow(title, detail, click = { change(!value) }) { OrbitSwitchStyle.makeBody(value) }
}
object OrbitSwitchStyle {
    @Composable fun makeBody(value: Boolean) {
        val position by animateDpAsState(if (value) 22.dp else 3.dp, label = "switch")
        Box(Modifier.size(51.dp, 31.dp).background(if (!value) Ink.copy(.14f) else if (isSystemInDarkTheme()) Success else Ink, CircleShape)) {
            Box(Modifier.padding(top = 3.dp, start = position).size(26.dp, 25.dp).background(Color.White, CircleShape))
        }
    }
}
object OrbitProminentButtonStyle {
    @Composable fun makeBody(title: String, icon: ImageVector?, enabled: Boolean, full: Boolean, tint: Color, action: () -> Unit) {
        val contentColor = if (enabled) Paper else Muted
        Row(Modifier.then(if (full) Modifier.fillMaxWidth() else Modifier).clip(if (full) RoundedCornerShape(16.dp) else CircleShape)
            .background(tint.copy(alpha = if (enabled) 1f else .25f)).clickable(enabled, onClick = action)
            .heightIn(min = if (full) 52.dp else 42.dp).padding(horizontal = 18.dp, vertical = 7.dp),
            horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically) {
            if (icon != null) { Glyph(icon, color = contentColor); Spacer(Modifier.width(8.dp)) }
            Text(title, color = contentColor, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
        }
    }
}
@Composable fun ConnectionAction(title: String, icon: ImageVector? = null, enabled: Boolean = true, full: Boolean = true,
                                 tint: Color = Ink, action: () -> Unit) =
    OrbitProminentButtonStyle.makeBody(title, icon, enabled, full, tint, action)

@Composable fun ConnectionHeader(title: String, detail: String, icon: ImageVector? = null) {
    Column(Modifier.fillMaxWidth().padding(vertical = 6.dp), horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Box(Modifier.padding(bottom = 4.dp).size(56.dp).clip(RoundedCornerShape(14.dp)).background(Ink), contentAlignment = Alignment.Center) {
            if (icon != null) Glyph(icon, size = 26, color = Paper)
            else Image(painterResource(R.drawable.orbit_mark), "Orbit", Modifier.fillMaxSize())
        }
        Text(title, fontSize = 22.sp, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
        Text(detail, fontSize = 15.sp, lineHeight = 20.sp, color = Muted, textAlign = TextAlign.Center)
    }
}
@Composable fun Field(value: String, placeholder: String, modifier: Modifier = Modifier, end: Boolean = false,
                      secret: Boolean = false, lines: Int = 1, onChange: (String) -> Unit) {
    val align = if (end) TextAlign.End else TextAlign.Start
    BasicTextField(value, onChange, modifier.fillMaxWidth(), singleLine = lines == 1, maxLines = lines,
        textStyle = TextStyle(color = Ink, fontSize = 17.sp, textAlign = align, lineHeight = 22.sp),
        keyboardOptions = if (secret) androidx.compose.foundation.text.KeyboardOptions(
            keyboardType = androidx.compose.ui.text.input.KeyboardType.Password, autoCorrectEnabled = false)
            else androidx.compose.foundation.text.KeyboardOptions.Default,
        visualTransformation = if (secret) PasswordVisualTransformation() else VisualTransformation.None,
        cursorBrush = SolidColor(Ink), decorationBox = { inner ->
            Box(contentAlignment = if (end) Alignment.CenterEnd else Alignment.CenterStart) {
                if (value.isEmpty()) Text(placeholder, fontSize = 17.sp, color = Muted.copy(.65f), textAlign = align)
                inner()
            }
        })
}
@Composable fun InputRow(label: String, value: String, hint: String, secret: Boolean = false,
                         fieldModifier: Modifier = Modifier, suffix: @Composable () -> Unit = {}, change: (String) -> Unit) {
    Row(Modifier.padding(horizontal = 16.dp).heightIn(min = 49.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(label, fontSize = 17.sp)
        Field(value, hint, fieldModifier.weight(1f).padding(start = 8.dp), true, secret, onChange = change)
        suffix()
    }
}
@Composable fun <T> PickerRow(title: String, selected: T, options: List<T>, label: (T) -> String,
                             enabled: (T) -> Boolean = { true }, change: (T) -> Unit) {
    var open by remember { mutableStateOf(false) }
    FormRow(title, click = { open = true }) {
        Box(Modifier.weight(1f, false)) {
            Text(label(selected), color = Muted, fontSize = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            DropdownMenu(open, { open = false }) {
                options.forEach { item ->
                    DropdownMenuItem({ Text(label(item)) }, { open = false; change(item) }, enabled = enabled(item),
                        trailingIcon = { if (item == selected) Glyph(Icons.Rounded.Check) })
                }
            }
        }
        Glyph(Icons.Rounded.UnfoldMore, size = 17, color = Muted)
    }
}
@Composable fun EmptyView(title: String, detail: String, icon: ImageVector = Icons.Rounded.DesktopWindows,
                         action: @Composable () -> Unit = {}) {
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        // Empty states inside a lazy list already scroll with their parent.
        val scroll = if (LocalInSheet.current && constraints.hasBoundedHeight)
            Modifier.verticalScroll(rememberScrollState()) else Modifier
        Column(scroll.fillMaxWidth().padding(horizontal = 24.dp, vertical = 64.dp),
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Glyph(icon, size = 54, color = Muted)
            Text(title, fontSize = 22.sp, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
            Text(detail, fontSize = 15.sp, color = Muted, textAlign = TextAlign.Center)
            action()
        }
    }
}
@Composable fun Spinner(size: Int = 20) = CircularProgressIndicator(Modifier.size(size.dp), color = Muted, strokeWidth = 2.dp)
@Composable fun Hint(message: String?, color: Color = Muted) {
    if (!message.isNullOrBlank()) Text(message, color = color, fontSize = 14.sp, lineHeight = 19.sp)
}
@Composable fun Alert(title: String, detail: String, close: () -> Unit, ok: String = "好", danger: Boolean = false,
                     action: (() -> Unit)? = null) {
    AlertDialog(onDismissRequest = close, title = { Text(title, fontSize = 19.sp, fontWeight = FontWeight.SemiBold) },
        text = { Text(detail, fontSize = 15.sp) }, dismissButton = { if (action != null) LinkText("取消", click = close) },
        confirmButton = { LinkText(ok, color = if (danger) Danger else Blue) { close(); action?.invoke() } })
}
@Composable fun RenameAlert(title: String, detail: String, initial: String, close: () -> Unit, save: (String) -> Unit) {
    var name by remember { mutableStateOf(initial) }
    AlertDialog(onDismissRequest = close, title = { Text(title, fontSize = 19.sp, fontWeight = FontWeight.SemiBold) },
        text = { Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(detail, fontSize = 14.sp)
            Field(name, "名称", Modifier.background(Rail, RoundedCornerShape(10.dp)).padding(10.dp)) { name = it }
        } }, dismissButton = { LinkText("取消", click = close) }, confirmButton = { LinkText("保存", color = Blue) { close(); save(name) } })
}
@Composable fun RefreshArea(load: suspend () -> Unit, content: @Composable BoxScope.() -> Unit) {
    val scope = rememberCoroutineScope()
    var refreshing by remember { mutableStateOf(false) }
    PullToRefreshBox(refreshing, {
        if (!refreshing) scope.launch { refreshing = true; try { load() } finally { refreshing = false } }
    }, Modifier.pageSize(), content = content)
}
@Composable fun FullScreen(close: () -> Unit, content: @Composable () -> Unit) {
    Dialog(onDismissRequest = close, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        Box(Modifier.fillMaxSize().background(Paper).systemBarsPadding().imePadding()) { content() }
    }
}
// Let lists and pull-to-refresh consume the gesture first. A downward fling that
// reaches the start of a list must not continue into the sheet's dismiss gesture.
private object SheetContentScroll : NestedScrollConnection {
    override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource) =
        Offset(0f, available.y.coerceAtLeast(0f))

    override suspend fun onPostFling(consumed: Velocity, available: Velocity) =
        Velocity(0f, available.y.coerceAtLeast(0f))
}

@Composable fun Sheet(close: () -> Unit, content: @Composable ColumnScope.() -> Unit) {
    ModalBottomSheet(
        onDismissRequest = close,
        // Reserve the whole home bar before Material measures the sheet and its handle.
        modifier = Modifier.windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top))
            .padding(top = HomeBarHeight),
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = Group, contentColor = Ink, dragHandle = {
            Box(Modifier.padding(vertical = 8.dp).size(36.dp, 4.dp).background(Ink.copy(.18f), CircleShape))
        }
    ) {
        CompositionLocalProvider(LocalInSheet provides true) {
            // Keep direct drags on non-scrolling content local, leaving the handle draggable.
            Column(Modifier.fillMaxWidth().nestedScroll(SheetContentScroll).pointerInput(Unit) {
                detectVerticalDragGestures { change, _ -> change.consume() }
            }, content = content)
        }
    }
}
