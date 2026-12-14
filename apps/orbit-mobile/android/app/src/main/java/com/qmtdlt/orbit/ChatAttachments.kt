@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.qmtdlt.orbit

import android.Manifest
import android.content.ClipboardManager
import android.content.ContentResolver
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts.*
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupPositionProvider
import androidx.compose.ui.window.PopupProperties
import androidx.core.content.FileProvider
import coil.compose.AsyncImage
import java.io.ByteArrayOutputStream
import java.io.File
import kotlinx.coroutines.*
import kotlinx.serialization.Serializable

@Serializable data class DraftFile(val name: String, val encoded: String) {
    val size get() = base64Size(encoded)
}
private sealed interface PickedAttachment {
    data class Picture(val image: DraftImage) : PickedAttachment
    data class Document(val file: DraftFile) : PickedAttachment
    companion object {
        const val byteLimit = 20 shl 20
        fun read(resolver: ContentResolver, uri: Uri, allowFiles: Boolean): PickedAttachment {
            if (uri.scheme != ContentResolver.SCHEME_CONTENT) fail("无法读取此附件。")
            if (!allowFiles || resolver.getType(uri)?.startsWith("image/") == true) {
                try { return Picture(DraftImage.read(resolver, uri)) }
                catch (e: Exception) { if (!allowFiles) fail("无法读取图片，请选择另一张。") }
            }
            val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use {
                if (!it.moveToFirst()) return@use null
                if (it.getLong(1) > byteLimit) fail("请选择不超过 20 MiB 的单个文件。")
                it.getString(0)
            } ?: fail("无法打开这个文件。")
            val output = ByteArrayOutputStream()
            resolver.openInputStream(uri)?.use {
                val buffer = ByteArray(256 shl 10)
                while (true) {
                    val n = it.read(buffer)
                    if (n < 0) break
                    if (output.size() + n > byteLimit) fail("文件超过 20 MiB。")
                    output.write(buffer, 0, n)
                }
            } ?: fail("无法打开这个文件。")
            return Document(DraftFile(name.substringAfterLast('/').substringAfterLast('\\'), output.toByteArray().base64()))
        }
    }
}
@Composable fun DraftAttachmentsView(chat: Chat, compact: Boolean) {
    val side = if (compact) 64.dp else 110.dp
    Row(Modifier.padding(top = 5.dp).heightIn(min = if (chat.images.isEmpty()) 58.dp else side)
        .horizontalScroll(rememberScrollState()).padding(horizontal = 7.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        chat.images.forEachIndexed { index, image ->
            DraftImagePreview(image, side) {
                chat.images = chat.images.filterIndexed { i, _ -> i != index }
            }
        }
        chat.files.forEachIndexed { index, file ->
            Row(Modifier.widthIn(max = 220.dp).heightIn(min = 54.dp).background(Rail, RoundedCornerShape(14.dp)).padding(start = 12.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Glyph(Icons.Rounded.Description, size = 17)
                Column(Modifier.weight(1f).padding(start = 5.dp)) {
                    Text(file.name, fontSize = 15.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    Hint(android.text.format.Formatter.formatShortFileSize(LocalContext.current, file.size.toLong()))
                }
                ActionIcon(Icons.Rounded.Cancel, "移除 ${file.name}", color = Muted) { chat.files = chat.files.filterIndexed { i, _ -> i != index } }
            }
        }
    }
}
private fun Chat.append(attachment: PickedAttachment, limit: Int) {
    val total = if (limit == 1) 0 else images.sumOf { it.size } + files.sumOf { it.size }
    val bytes = when (attachment) {
        is PickedAttachment.Picture -> attachment.image.size
        is PickedAttachment.Document -> attachment.file.size
    }
    if (total + bytes > PickedAttachment.byteLimit) fail("附件合计最多 20 MiB。")
    if (limit == 1) { images = emptyList(); files = emptyList() }
    when (attachment) {
        is PickedAttachment.Picture -> images = images + attachment.image
        is PickedAttachment.Document -> files = files + attachment.file
    }
}
private enum class Source { camera, photos, files, paste, screenshot }

@Composable fun attachments(chat: Chat, show: Boolean, dismiss: () -> Unit, focus: () -> Unit, plugins: () -> Unit,
                            clipboard: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val limit = if (chat.core.multiImage) 9 else 1
    val count = chat.images.size + chat.files.size
    val canAdd = !chat.loadingAttachment && (limit == 1 || count < limit)
    var capture by rememberSaveable { mutableStateOf<String?>(null) }
    var cameraDenied by remember { mutableStateOf(false) }
    fun importItems(items: List<Uri>, source: Source, delete: File? = null) {
        if (chat.loadingAttachment || items.isEmpty()) return
        chat.loadingAttachment = true
        chat.notice = null
        scope.launch {
            try {
                var failed = 0
                for (item in items) {
                    if (limit > 1 && (chat.images.size + chat.files.size) >= limit) { chat.notice = "每条消息最多 $limit 个附件。"; break }
                    try {
                        val attachment = withContext(Dispatchers.IO) {
                            if (source == Source.camera && delete != null) PickedAttachment.Picture(DraftImage.capture(delete))
                            else PickedAttachment.read(context.contentResolver, item, source == Source.files && chat.core.chatFiles)
                        }
                        chat.append(attachment, limit)
                    } catch (e: Exception) {
                        failed++
                        chat.notice = (if (items.size > 1) "有 $failed 个附件未添加。" else "") + e.reason()
                    }
                }
                if (chat.hasAttachments) focus()
            } finally { delete?.delete(); chat.loadingAttachment = false }
        }
    }
    fun imagePickerControllerDidCancel(file: File) {
        file.delete()
        capture = null
    }
    fun imagePickerController(file: File) {
        capture = null
        if (!file.isFile || file.length() == 0L || chat.loadingAttachment) {
            file.delete()
            chat.notice = "相机没有返回照片。"
            return
        }
        importItems(listOf(FileProvider.getUriForFile(context, context.packageName + ".camera", file)), Source.camera, file)
    }
    fun makeCoordinator(): (Boolean) -> Unit = { ok ->
        capture?.let { if (ok) imagePickerController(File(it)) else imagePickerControllerDidCancel(File(it)) }
    }
    val camera = rememberLauncherForActivityResult(TakePicture(), makeCoordinator())
    fun makeUIViewController(): File {
        val dir = File(context.cacheDir, "camera").apply { mkdirs() }
        return File.createTempFile("shot-", ".jpg", dir)
    }
    fun updateUIViewController(file: File) {
        capture = file.path
        camera.launch(FileProvider.getUriForFile(context, context.packageName + ".camera", file))
    }
    fun openCamera() {
        try { updateUIViewController(makeUIViewController()) }
        catch (_: Exception) {
            capture?.let { imagePickerControllerDidCancel(File(it)) }
            chat.notice = "当前设备没有可用的相机。"
        }
    }
    val permission = rememberLauncherForActivityResult(RequestPermission()) { if (it) openCamera() else cameraDenied = true }
    val photo = rememberLauncherForActivityResult(PickVisualMedia()) { importItems(listOfNotNull(it), Source.photos) }
    val photos = rememberLauncherForActivityResult(PickMultipleVisualMedia((limit - count).coerceAtLeast(2))) { importItems(it, Source.photos) }
    val file = rememberLauncherForActivityResult(OpenDocument()) { importItems(listOfNotNull(it), Source.files) }
    val files = rememberLauncherForActivityResult(OpenMultipleDocuments()) { importItems(it, Source.files) }
    fun paste() {
        val clip = (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).primaryClip
        val images = if (clip == null) emptyList() else (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }
            .filter { it.scheme == ContentResolver.SCHEME_CONTENT }
        if (images.isEmpty()) chat.notice = "剪贴板里没有图片。" else importItems(images.take(limit), Source.paste)
    }
    fun addScreenshot(uri: Uri) { dismiss(); importItems(listOf(uri), Source.screenshot) }
    fun presenting(source: Source) {
        when (source) {
            Source.camera -> permission.launch(Manifest.permission.CAMERA)
            Source.photos -> {
                val request = PickVisualMediaRequest(PickVisualMedia.ImageOnly)
                if (limit - count <= 1) photo.launch(request) else photos.launch(request)
            }
            Source.files -> {
                val types = arrayOf(if (chat.core.chatFiles) "*/*" else "image/*")
                if (limit - count <= 1) file.launch(types) else files.launch(types)
            }
            Source.paste -> paste()
            Source.screenshot -> Unit
        }
    }
    fun open(source: Source) {
        dismiss()
        try { presenting(source) }
        catch (_: Exception) { chat.notice = "无法打开选择器，请检查系统设置。" }
    }
    if (cameraDenied) Alert("需要相机权限", "允许 Orbit 使用相机后，就可以在对话中拍照。", { cameraDenied = false }, "打开设置") {
        context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}")))
    }
    if (show) ChatAttachmentPicker(chat, canAdd, ::open, ::addScreenshot, dismiss, focus, plugins, clipboard)
}
@Composable private fun ChatAttachmentPicker(chat: Chat, canAdd: Boolean, open: (Source) -> Unit, addScreenshot: (Uri) -> Unit,
                                            dismiss: () -> Unit, focus: () -> Unit, plugins: () -> Unit, clipboard: () -> Unit) {
    val config = LocalConfiguration.current
    val density = LocalDensity.current
    val availableWidth = (config.screenWidthDp.dp - 22.dp).coerceAtLeast(200.dp)
    val screenshot = minOf(112.dp, availableWidth * .27f)
    val menuWidth = minOf(280.dp, availableWidth - screenshot - 12.dp)
    val width = menuWidth + screenshot + 12.dp
    val maxHeight = (config.screenHeightDp * .68f).dp
    val position = remember(density) { ComposerBounds(with(density) { 8.dp.roundToPx() }) }
    Popup(position, dismiss, PopupProperties(focusable = true)) {
        Row(Modifier.width(width).heightIn(max = maxHeight), verticalAlignment = Alignment.Bottom,
            horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            val shape = RoundedCornerShape(22.dp)
            Column(Modifier.width(menuWidth).shadow(12.dp, shape).background(Panel.copy(.98f), shape)
                .border(.6.dp, Ink.copy(.14f), shape).verticalScroll(rememberScrollState()).padding(vertical = 10.dp)) {
                AttachmentMenuLabel("相机", Icons.Rounded.PhotoCamera, canAdd) { open(Source.camera) }
                AttachmentMenuLabel("照片", Icons.Rounded.Photo, canAdd, modifier = Modifier.testTag("从照片选择")) { open(Source.photos) }
                AttachmentMenuLabel(if (chat.core.chatFiles) "文件" else "从文件选图", Icons.Rounded.AttachFile, canAdd) { open(Source.files) }
                AttachmentMenuLabel("粘贴图片", Icons.Rounded.ContentPaste, canAdd) { open(Source.paste) }
                AttachmentMenuLabel("共享剪贴板", Icons.Rounded.ContentPasteGo) { dismiss(); clipboard() }
                if (chat.canLoadCodexTools || chat.live?.canListPlugins == true) AttachmentMenuLabel("插件", Icons.Rounded.Extension) {
                    dismiss(); choosePlugin(chat, plugins)
                }
                if (chat.canLoadCodexTools || chat.live?.planMode != null)
                    AttachmentMenuLabel("方案模式", Icons.AutoMirrored.Rounded.FormatListBulleted, chat.canChangePlan, chat.live?.planMode == true) {
                        dismiss(); togglePlan(chat)
                    }
                if (chat.canLoadCodexTools || chat.live?.canSetGoal == true) AttachmentMenuLabel("追求目标", Icons.Rounded.GpsFixed) {
                    dismiss()
                    if (chat.hasAttachments) chat.notice = "请先移除附件，目标只支持文字。"
                    else {
                        if (chat.draft.trimStart().takeWhile { !it.isWhitespace() } != "/goal") chat.draft = "/goal " + chat.draft
                        focus()
                    }
                }
            }
            Box(Modifier.width(screenshot)) {
                RecentScreenshotButton(canAdd, addScreenshot) { chat.notice = it; dismiss() }
            }
        }
    }
}

internal class ComposerBounds(private val margin: Int) : PopupPositionProvider {
    fun reduce(anchor: IntRect, window: IntSize, popup: IntSize): IntOffset {
        val x = anchor.left.coerceIn(margin, (window.width - margin - popup.width).coerceAtLeast(margin))
        val y = (anchor.top - popup.height).coerceIn(margin, (window.height - margin - popup.height).coerceAtLeast(margin))
        return IntOffset(x, y)
    }
    override fun calculatePosition(anchorBounds: IntRect, windowSize: IntSize, layoutDirection: LayoutDirection,
                                   popupContentSize: IntSize) = reduce(anchorBounds, windowSize, popupContentSize)
}

@Composable private fun AttachmentMenuLabel(title: String, icon: ImageVector, enabled: Boolean = true,
                                           checked: Boolean = false, modifier: Modifier = Modifier, open: () -> Unit) {
    val color = if (enabled) Ink else Ink.copy(.32f)
    Row(modifier.fillMaxWidth().heightIn(min = 52.dp).clickable(enabled, onClick = open).padding(horizontal = 16.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(15.dp)) {
        Box(Modifier.size(40.dp).background(Ink.copy(.055f), CircleShape), contentAlignment = Alignment.Center) {
            Glyph(icon, size = 19, color = color)
        }
        Text(title, Modifier.weight(1f), fontSize = 17.sp, color = color)
        if (checked) Glyph(Icons.Rounded.Check, "已开启", 18, color)
    }
}
@Composable private fun RecentScreenshotButton(enabled: Boolean, select: (Uri) -> Unit, notice: (String) -> Unit) {
    val context = LocalContext.current
    val permissions = when {
        Build.VERSION.SDK_INT >= 34 -> arrayOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
        Build.VERSION.SDK_INT >= 33 -> arrayOf(Manifest.permission.READ_MEDIA_IMAGES)
        else -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
    }
    var granted by remember { mutableStateOf(permissions.any { context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }) }
    var requested by remember { mutableStateOf(false) }
    var preview by remember { mutableStateOf<Uri?>(null) }
    val request = rememberLauncherForActivityResult(RequestMultiplePermissions()) {
        granted = it.values.any { allowed -> allowed }
        if (!granted) notice("请在系统设置中允许 Orbit 读取最近截图。") else requested = true
    }
    LaunchedEffect(granted, requested) {
        if (!granted) return@LaunchedEffect
        val media = MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        val now = System.currentTimeMillis() / 1000
        val latest = withContext(Dispatchers.IO) {
            runCatching {
                context.contentResolver.query(media, arrayOf("_id", "date_added", "_display_name", "relative_path"),
                    "date_added BETWEEN ? AND ?", arrayOf((now - 120).toString(), now.toString()), "date_added DESC")?.use { cursor ->
                    while (cursor.moveToNext()) {
                        val name = ("${cursor.getString(2)} ${cursor.getString(3)}").lowercase()
                        if (listOf("screenshot", "screen_shot", "截屏", "截图").any { it in name })
                            return@use ContentUris.withAppendedId(media, cursor.getLong(0)) to cursor.getLong(1)
                    }
                    null
                }
            }.getOrNull()
        }
        if (latest == null) { if (requested) notice("最近两分钟没有可添加的截图。"); return@LaunchedEffect }
        if (requested) select(latest.first) else {
            preview = latest.first
            delay((latest.second + 120 - now) * 1000)
            preview = null
        }
    }
    val shape = RoundedCornerShape(16.dp)
    if (!granted) Column(Modifier.fillMaxWidth().heightIn(min = 76.dp).shadow(8.dp, shape)
        .background(Panel, shape).clickable(enabled) { request.launch(permissions) }
        .semantics { contentDescription = "添加最近截图" },
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterVertically)) {
        Glyph(Icons.Rounded.Screenshot, size = 22)
        Text("最近截图", fontSize = 12.sp)
    }
    else preview?.let { uri ->
        AsyncImage(uri, "添加最近截图", Modifier.widthIn(min = 44.dp).heightIn(min = 44.dp, max = 240.dp)
            .shadow(8.dp, shape).clip(shape).border(1.dp, Rail, shape).clickable(enabled) { select(uri) },
            contentScale = ContentScale.Fit)
    }
}
