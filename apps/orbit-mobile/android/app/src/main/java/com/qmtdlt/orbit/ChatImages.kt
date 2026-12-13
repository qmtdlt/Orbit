@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.qmtdlt.orbit

import android.content.ContentResolver
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.net.Uri
import android.util.LruCache
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.*
import coil.compose.AsyncImage
import coil.decode.ImageDecoderDecoder
import coil.request.CachePolicy
import coil.request.ImageRequest
import java.io.ByteArrayOutputStream
import kotlin.math.roundToInt
import kotlinx.coroutines.*
import kotlinx.serialization.Serializable

fun base64Size(data: String) = (data.length / 4) * 3 - data.takeLast(2).count { it == '=' }
@Serializable data class DraftImage(val encoded: String, val mimeType: String = "image/jpeg") {
    val data by lazy { encoded.unbase64() }
    val size get() = base64Size(encoded)
    val digest by lazy { data.sha256().hex() }
    companion object {
        fun queued(data: ByteArray): DraftImage {
            val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(data, 0, data.size, options)
            if (data.size > (8 shl 20) || options.outWidth < 1 || options.outMimeType !in listOf("image/jpeg", "image/png", "image/gif"))
                fail("无法读取排队消息中的图片。")
            return DraftImage(data.base64(), options.outMimeType)
        }
        fun fromBytes(data: ByteArray) = fromSource(ImageDecoder.createSource(java.nio.ByteBuffer.wrap(data)))
        fun read(resolver: ContentResolver, uri: Uri): DraftImage {
            try { return fromSource(ImageDecoder.createSource(resolver, uri)) }
            catch (_: java.io.IOException) {
                // Some clip providers expose a stream but no seekable file descriptor.
                val input = resolver.openInputStream(uri) ?: fail("无法读取图片，请选择另一张。")
                val bytes = input.use { source ->
                    val result = ByteArrayOutputStream()
                    val buffer = ByteArray(65536)
                    while (true) {
                        val n = source.read(buffer)
                        if (n < 0) break
                        if (result.size() + n > (20 shl 20)) fail("无法读取图片，请选择另一张。")
                        result.write(buffer, 0, n)
                    }
                    result.toByteArray()
                }
                return fromBytes(bytes)
            }
        }
        fun capture(file: java.io.File): DraftImage {
            if (file.length() <= 0) fail("相机没有返回照片。")
            return fromSource(ImageDecoder.createSource(file))
        }
        private fun fromSource(source: ImageDecoder.Source): DraftImage {
            val bitmap = ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
                val w = info.size.width
                val h = info.size.height
                val ratio = minOf(1f, 2400f / maxOf(w, h))
                decoder.setTargetSize(maxOf(1, (w * ratio).roundToInt()), maxOf(1, (h * ratio).roundToInt()))
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            }
            return try { fromPreview(bitmap) } finally { bitmap.recycle() }
        }
        private fun fromPreview(bitmap: Bitmap): DraftImage {
            val output = ByteArrayOutputStream()
            if (!bitmap.compress(Bitmap.CompressFormat.JPEG, 84, output) || output.size() > (8 shl 20))
                fail("无法压缩这张图片，请选择另一张。")
            return DraftImage(output.toByteArray().base64())
        }
    }
}

class ChatImageStore {
    data class Asset(val data: ByteArray, val created: Long = System.currentTimeMillis()) {
        init {
            val info = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(data, 0, data.size, info)
            if (info.outWidth <= 0 || info.outHeight <= 0) fail("无法读取图片。")
        }
    }
    private val cache = object : LruCache<String, Asset>(40 shl 20) {
        override fun sizeOf(key: String, value: Asset) = value.data.size
    }
    private val loading = mutableMapOf<String, Deferred<Asset?>>()
    private val failures = mutableMapOf<String, Long>()
    fun invalidate() {
        loading.values.toList().forEach { it.cancel() }
        loading.clear()
        failures.clear()
        cache.evictAll()
    }
    fun cached(path: String, reference: String?) = cache.get(path + "\n" + reference.orEmpty())
        ?.takeIf { reference == null || System.currentTimeMillis() - it.created < 10000 }
    suspend fun load(core: Connection, path: String, reference: String?, local: ByteArray?, retry: Boolean): Asset? {
        val key = path + "\n" + reference.orEmpty()
        cached(path, reference)?.let { return it }
        loading[key]?.let { return it.await() }
        if (!retry && local == null && (failures[key] ?: 0L) > System.currentTimeMillis()) return null
        val task = core.scope.async(start = CoroutineStart.LAZY) {
            try {
                val data = local ?: core.fetch(path, reference?.let { fields("path" to it) }).data
                if (data.isEmpty() || data.size > (8 shl 20)) fail("图片大小不符合要求。")
                if (!core.isPaired) return@async null
                val asset = withContext(Dispatchers.Default) { Asset(data) }
                if (!core.isPaired) return@async null
                failures.remove(key)
                cache.put(key, asset)
                if (cache.snapshot().size > 48) cache.remove(cache.snapshot().keys.first())
                asset
            } catch (_: Exception) {
                failures.entries.removeAll { it.value <= System.currentTimeMillis() }
                failures[key] = System.currentTimeMillis() + 10000
                null
            } finally { loading.remove(key) }
        }
        loading[key] = task
        return task.await()
    }
}
@Composable fun PrivateImage(bytes: ByteArray, label: String, modifier: Modifier, crop: Boolean = false, full: Boolean = false) {
    val context = LocalContext.current
    val request = remember(bytes, full) {
        ImageRequest.Builder(context).data(bytes).decoderFactory(ImageDecoderDecoder.Factory())
            .memoryCachePolicy(CachePolicy.DISABLED).diskCachePolicy(CachePolicy.DISABLED)
            .size(if (full) 4096 else 800).build()
    }
    AsyncImage(request, label, modifier, contentScale = if (crop) ContentScale.Crop else ContentScale.Fit)
}
@Composable fun ConversationImage(core: Connection, path: String, reference: String? = null, local: ByteArray? = null,
                                  compact: Boolean = false, user: Boolean = false) {
    var asset by remember(core, path, reference) { mutableStateOf(core.chatImages.cached(path, reference)) }
    var reload by remember { mutableIntStateOf(0) }
    var expanded by remember { mutableStateOf(false) }
    var failed by remember { mutableStateOf(false) }
    LaunchedEffect(path, reference, reload) {
        failed = false
        asset = core.chatImages.load(core, path, reference, local, reload > 0)
        failed = asset == null
    }
    val bytes = asset?.data?.takeIf { core.isPaired }
    if (bytes != null) {
        val modifier = if (compact) Modifier.size(32.dp) else Modifier.sizeIn(maxWidth = if (user) 220.dp else 260.dp,
            maxHeight = if (user) 176.dp else 200.dp)
        PrivateImage(bytes, "查看聊天图片", modifier.clip(RoundedCornerShape(if (compact) 6.dp else 10.dp)).clickable { expanded = true }, compact)
        if (expanded) ChatImageSheet(bytes) { expanded = false }
    } else if (failed) ActionIcon(Icons.Rounded.Refresh, "重新载入图片") { reload++ }
    else Spinner(18)
}
private class ImageViewport {
    var scale by mutableFloatStateOf(1f)
    var offset by mutableStateOf(Offset.Zero)
    var size by mutableStateOf(IntSize.Zero)
    var aspect by mutableFloatStateOf(1f)

    fun updateUIView(next: IntSize) {
        if (size == next) return
        size = next
        scale = 1f
        offset = Offset.Zero
    }
    fun layoutSubviews(pan: Offset, zoom: Float, centroid: Offset) {
        if (size.width == 0 || size.height == 0) return
        val oldScale = scale
        scale = (scale * zoom).coerceIn(1f, 5f)
        val fitWidth = minOf(size.width.toFloat(), size.height * aspect)
        val fitHeight = fitWidth / aspect
        val x = ((fitWidth * scale - size.width) / 2).coerceAtLeast(0f)
        val y = ((fitHeight * scale - size.height) / 2).coerceAtLeast(0f)
        val focus = centroid - Offset(size.width / 2f, size.height / 2f)
        val target = (offset - focus) * (scale / oldScale) + focus + pan
        offset = Offset(target.x.coerceIn(-x, x), target.y.coerceIn(-y, y))
    }
    fun toggleZoom(point: Offset) {
        if (scale > 1.01f) layoutSubviews(Offset.Zero, 1f / scale, point)
        else layoutSubviews(Offset(size.width / 2f, size.height / 2f) - point, 2.5f, point)
    }
    fun viewForZooming() = Modifier.fillMaxSize().onSizeChanged(::updateUIView)
        .pointerInput(this) { detectTapGestures(onDoubleTap = ::toggleZoom) }
        .pointerInput(this) { detectTransformGestures { center, pan, zoom, _ -> layoutSubviews(pan, zoom, center) } }
        .graphicsLayer { scaleX = scale; scaleY = scale; translationX = offset.x; translationY = offset.y }
}

@Composable private fun makeUIView(bytes: ByteArray): ImageViewport {
    val viewport = remember(bytes) { ImageViewport() }
    LaunchedEffect(bytes) {
        viewport.aspect = withContext(Dispatchers.Default) {
            val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
            options.outWidth.coerceAtLeast(1).toFloat() / options.outHeight.coerceAtLeast(1)
        }
    }
    return viewport
}
@Composable fun ChatImageSheet(bytes: ByteArray, close: () -> Unit) {
    FullScreen(close) {
        val viewport = makeUIView(bytes)
        Box(Modifier.fillMaxSize().background(Color.Black)) {
            PrivateImage(bytes, "图片预览", viewport.viewForZooming(), full = true)
            ActionIcon(Icons.Rounded.Close, "关闭", color = Color.White, click = close)
        }
    }
}

@Composable fun DraftImagePreview(image: DraftImage, side: Dp, remove: () -> Unit) {
    var expanded by remember(image) { mutableStateOf(false) }
    Box(Modifier.size(side).clip(RoundedCornerShape(16.dp))) {
        PrivateImage(image.data, "预览待发送图片", Modifier.fillMaxSize().clickable { expanded = true }, true)
        Box(Modifier.align(Alignment.TopEnd).padding(5.dp).size(24.dp).background(Color.Black.copy(.65f), CircleShape)
            .clickable(onClick = remove), contentAlignment = Alignment.Center) {
            Glyph(Icons.Rounded.Close, "移除图片", 16, Color.White)
        }
    }
    if (expanded) ChatImageSheet(image.data) { expanded = false }
}
