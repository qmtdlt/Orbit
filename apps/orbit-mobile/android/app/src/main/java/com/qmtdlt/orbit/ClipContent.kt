package com.qmtdlt.orbit

import android.content.*
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.PersistableBundle
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import androidx.core.content.FileProvider
import java.io.*
import java.util.UUID
import kotlinx.serialization.Serializable

internal const val clipBlock = 262144
internal const val previewLimit = 96 * 1024
internal const val clipLimit = 1L shl 30
internal const val ownCopy = "com.qmtdlt.orbit.sharedClipboard"
internal const val directCopy = "com.qmtdlt.orbit.directCopy"
// Keep text well below Binder's shared transaction buffer after UTF-16 conversion.
internal const val clipboardTextBudget = 400 * 1024
internal const val clipSensitive = "android.content.extra.IS_SENSITIVE"

// On returning to Orbit a newly observed clipboard item may already be
// older than another device's copy. Keep the source time for the merge.
internal fun clipPublishTime(copiedAt: Long?, previous: Long?, now: Long): Long {
    val base = copiedAt?.takeIf { it in 1L..now } ?: now
    if (copiedAt != null && previous != null && base < previous) return base
    return maxOf(base, (previous ?: 0L) + 1).coerceAtMost(now + 300000L)
}

@Serializable internal data class ClipMessage(val op: String, val id: String? = null, val at: Long? = null,
    val kind: String? = null, val name: String? = null, val size: Long? = null,
    val request: String? = null, val offset: Long? = null, val data: String? = null, val message: String? = null)

internal fun validClipID(id: String) = id.length == 36 && runCatching { UUID.fromString(id).toString() == id }.getOrDefault(false)
private fun validName(name: String) = name.isNotBlank() && name !in listOf(".", "..") &&
    name.encodeToByteArray().size <= 255 && name.none {
        it == '/' || it == '\\' || it.isISOControl() || it in '\u202a'..'\u202e' || it in '\u2066'..'\u2069'
    }

// Bad metadata (including excessive clock skew) invalidates this offer, not
// the authenticated connection. Reconnecting would just replay the same item.
internal fun ClipMessage.offerFrom(source: String): ClipOffer? {
    if (op != "offer") return null
    return try {
        ClipOffer(source, id ?: return null, at ?: return null, kind ?: return null, name.orEmpty(), size ?: return null)
    } catch (_: IllegalArgumentException) { null }
}

internal data class ClipOffer(val source: String, val id: String, val at: Long, val kind: String, val name: String, val size: Long) {
    init {
        require(validClipID(id) && at > 0 && at <= System.currentTimeMillis() + 300000 && size >= 0)
        require(kind in listOf("text", "image", "file", "clear"))
        require(if (name.isEmpty()) kind != "file" else validName(name))
        require(kind != "clear" || size == 0L)
    }
    val filename get() = name.ifEmpty { if (kind == "image") "图片.png" else "剪贴板.txt" }
    fun newerThan(old: ClipOffer?) = old == null || (id != old.id && (at > old.at || (at == old.at && id > old.id)))
    fun packet() = ClipMessage("offer", id, at, kind, name, size)
}

private fun credential(text: String) = text.contains("orbit://", true) || text.contains("#pair=", true) ||
    text.contains("easycopy1:", true) || text.contains("otpauth://", true) ||
    text.contains("private key-----", true) || text.trimStart().startsWith("file://", true)

internal fun decodeClipText(data: ByteArray): String {
    val text = data.decodeToString(throwOnInvalidSequence = true)
    if (credential(text)) fail("配对和邀请信息不能通过剪贴板共享。")
    return text
}

internal fun clipImageInfo(data: ByteArray, preview: Boolean = false): String {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(data, 0, data.size, bounds)
    if (bounds.outWidth < 1 || bounds.outHeight < 1) fail("图片格式无法识别。")
    if (bounds.outWidth.toLong() * bounds.outHeight > (if (preview) 1_000_000L else 40_000_000L))
        fail(if (preview) "图片预览过大。" else "图片超过 4000 万像素，无法添加到对话。")
    return bounds.outMimeType ?: fail("图片格式无法识别。")
}

/** Capture a content URI and file metadata only. Bytes are read solely for a peer's current request. */
internal class ClipContent private constructor(val kind: String, val name: String, val size: Long,
    private val uri: Uri? = null, private val text: String? = null, private val modified: Long? = null) {
    companion object {
        fun fromClipboard(app: Context, clip: ClipData?): ClipContent? {
            if (clip == null || clip.itemCount != 1 || clip.description.extras?.getBoolean(clipSensitive) == true ||
                clip.description.extras?.getBoolean(ownCopy) == true) return null
            val item = clip.getItemAt(0)
            item.uri?.let { return fromUri(app, it) }
            return item.text?.toString()?.let { fromText(it) }
        }
        fun fromText(text: String): ClipContent? {
            if (text.isEmpty() || credential(text)) return null
            return ClipContent("text", "", text.encodeToByteArray().size.toLong(), text = text)
        }
        fun fromUri(app: Context, uri: Uri, asFile: Boolean = false): ClipContent {
            if (uri.scheme != ContentResolver.SCHEME_CONTENT || uri.authority == app.packageName + ".camera")
                fail("仅支持有读取权限的单个文件或图片。")
            val resolver = app.contentResolver
            val mime = resolver.getType(uri)
            if (mime == DocumentsContract.Document.MIME_TYPE_DIR) fail("暂不支持文件夹。")
            val image = !asFile && mime?.startsWith("image/") == true
            var length: Long? = null
            var filename: String? = null
            var stamp: Long? = null
            resolver.query(uri, null, null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    fun index(key: String) = cursor.getColumnIndex(key).takeIf { it >= 0 && !cursor.isNull(it) }
                    filename = index(OpenableColumns.DISPLAY_NAME)?.let { cursor.getString(it) }
                    length = index(OpenableColumns.SIZE)?.let { cursor.getLong(it) }
                    stamp = index(DocumentsContract.Document.COLUMN_LAST_MODIFIED)?.let { cursor.getLong(it) }
                }
            }
            val size = length?.takeIf { it >= 0 } ?: resolver.openAssetFileDescriptor(uri, "r")?.use { it.length }
                ?.takeIf { it >= 0 } ?: fail("无法确定文件大小，请选择保存在本机的文件。")
            val name = filename?.takeIf(::validName) ?: if (image) "图片." +
                (android.webkit.MimeTypeMap.getSingleton().getExtensionFromMimeType(mime) ?: "png")
                else fail("文件名无效，请更名后重新选择。")
            return ClipContent(if (image) "image" else "file", name, size, uri, modified = stamp)
        }
    }

    fun read(app: Context, preview: Boolean, offset: Long, cursor: ClipCursor): ByteArray {
        require(size <= clipLimit && (offset in 0L until size || (offset == 0L && size == 0L)) && (!preview || offset == 0L))
        if (text != null) {
            if (preview) return text.substring(0, text.offsetByCodePoints(0, minOf(160, text.codePointCount(0, text.length)))).encodeToByteArray()
            return text.encodeToByteArray().copyOfRange(offset.toInt(), minOf(size, offset + clipBlock).toInt())
        }
        val source = requireNotNull(uri)
        val now = fromUri(app, source, kind == "file")
        if (now.size != size || now.name != name || now.modified != modified || now.kind != kind) fail("来源文件已变化，请重新复制。")
        if (preview) {
            require(kind == "image")
            val scaled = ImageDecoder.decodeBitmap(ImageDecoder.createSource(app.contentResolver, source)) { decoder, info, _ ->
                val dimension = maxOf(info.size.width, info.size.height)
                decoder.setTargetSampleSize(maxOf(1, (dimension + 191) / 192))
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            }
            try {
                val output = ByteArrayOutputStream()
                require(scaled.compress(Bitmap.CompressFormat.JPEG, 76, output) && output.size() <= previewLimit)
                return output.toByteArray()
            } finally { scaled.recycle() }
        }
        return cursor.read(this, offset) { app.contentResolver.openInputStream(source) ?: fail("无法读取来源文件。") }
    }
}

// SAF providers may expose a non-seekable pipe. Keep one cursor per peer rather than
// reopening the provider and discarding all previous bytes on every chunk.
internal class ClipCursor {
    private class Part(val content: ClipContent, val input: InputStream, var offset: Long)
    private val current = java.util.concurrent.atomic.AtomicReference<Part?>()
    fun reset() { runCatching { current.getAndSet(null)?.input?.close() } }
    fun read(content: ClipContent, offset: Long, open: () -> InputStream): ByteArray {
        val existing = current.get()
        val part = if (existing != null && existing.content === content && existing.offset == offset) existing else {
            reset()
            Part(content, open(), 0).also { current.set(it) }
        }
        try {
            while (part.offset < offset) {
                val n = part.input.skip(offset - part.offset)
                if (n <= 0) fail("无法定位文件内容。")
                part.offset += n
            }
            val result = ByteArray(minOf(clipBlock.toLong(), content.size - offset).toInt())
            DataInputStream(part.input).readFully(result)
            part.offset += result.size
            if (part.offset == content.size) {
                if (part.input.read() != -1) fail("来源文件已变化，请重新复制。")
                reset()
            }
            return result
        } catch (e: Exception) { reset(); throw e }
    }
}

internal fun ClipOffer.writeSystemClipboard(app: Context, file: File) {
    val data = when (kind) {
        "text" -> {
            if (size > clipboardTextBudget) fail("文字过长，请另存为文件。")
            ClipData.newPlainText("Orbit", decodeClipText(file.readBytes()))
        }
        else -> {
            val uri = FileProvider.getUriForFile(app, app.packageName + ".camera", file)
            ClipData.newUri(app.contentResolver, filename, uri)
        }
    }
    data.description.extras = PersistableBundle().apply { putBoolean(ownCopy, true); putBoolean(clipSensitive, true) }
    requireNotNull(app.getSystemService(ClipboardManager::class.java)).setPrimaryClip(data)
}
