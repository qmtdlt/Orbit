package com.qmtdlt.orbit

import android.animation.ValueAnimator
import android.content.res.AssetManager
import android.graphics.BitmapFactory
import android.os.SystemClock
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.MotionDurationScale
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.currentStateAsState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlin.math.roundToInt

private val cell = IntSize(150, 120)
private const val columns = 10
private const val posterColumns = 5
private const val fps = 24

@Serializable private data class StatusSpec(val frames: Int, val poster: Int, val loop: Boolean)
private data class StatusPoster(val spec: StatusSpec, val image: ImageBitmap)

// The transcript can retain many rows. Share a single poster atlas and only the last animation.
private object StatusArt {
    private var index: Map<String, StatusSpec>? = null
    private var posters: ImageBitmap? = null
    private var lastSheet: Pair<String, ImageBitmap>? = null

    private fun decode(assets: AssetManager, name: String, width: Int, height: Int): ImageBitmap? {
        val path = "codex-status/$name.png"
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        assets.open(path).use { BitmapFactory.decodeStream(it, null, options) }
        if (options.outWidth != width || options.outHeight != height) return null
        return assets.open(path).use { BitmapFactory.decodeStream(it) }?.asImageBitmap()
    }

    suspend fun poster(assets: AssetManager, id: String): StatusPoster? = withContext(Dispatchers.IO) {
        synchronized(this@StatusArt) {
            runCatching {
                val specs = index ?: assets.open("codex-status/index.json").bufferedReader().use {
                    json.decodeFromString<Map<String, StatusSpec>>(it.readText())
                }.also { index = it }
                val spec = specs[id] ?: return@runCatching null
                if (spec.frames !in 1..150 || spec.poster < 0) return@runCatching null
                // Several animations share a poster, so entry count need not match atlas size.
                val rows = specs.values.maxOf { it.poster } / posterColumns + 1
                val image = posters ?: decode(assets, "posters", cell.width * posterColumns, cell.height * rows)
                    ?.also { posters = it } ?: return@runCatching null
                StatusPoster(spec, image)
            }.getOrNull()
        }
    }

    suspend fun sheet(assets: AssetManager, id: String, frames: Int): ImageBitmap? = withContext(Dispatchers.IO) {
        synchronized(this@StatusArt) {
            lastSheet?.takeIf { it.first == id }?.second ?: runCatching {
                val rows = (frames + columns - 1) / columns
                decode(assets, id, cell.width * columns, cell.height * rows)?.also { lastSheet = id to it }
            }.getOrNull()
        }
    }
}

// Track increments in the same mounted plan. Consume changes even while hidden, so
// scrolling back or re-enabling motion never replays a past completion.
@Composable private fun playPlan(id: String, completed: Int, enabled: Boolean): Boolean {
    var previous by remember { mutableIntStateOf(completed) }
    val advance = remember(id, completed, enabled) { enabled && completed > previous }
    SideEffect { previous = completed }
    return advance
}

@Composable internal fun CodexStatusIcon(id: String, active: Boolean, fallback: ImageVector,
                                        iconSize: DpSize, planCompleted: Int? = null) {
    val assets = LocalContext.current.assets
    var visible by remember { mutableStateOf(false) }
    var poster by remember(id) { mutableStateOf<StatusPoster?>(null) }
    var sheet by remember(id, planCompleted) { mutableStateOf<ImageBitmap?>(null) }
    var frame by if (planCompleted == null) {
        rememberSaveable(id) { mutableIntStateOf(0) }
    } else {
        // Consecutive completions can use the same planNext strip.
        remember(id, planCompleted) { mutableIntStateOf(0) }
    }
    val lifecycle by LocalLifecycleOwner.current.lifecycle.currentStateAsState()
    val scale = rememberCoroutineScope().coroutineContext[MotionDurationScale]?.scaleFactor ?: 1f
    val enabled = active && visible &&
        lifecycle == Lifecycle.State.RESUMED && LocalWindowInfo.current.isWindowFocused &&
        scale > 0f && ValueAnimator.areAnimatorsEnabled()
    val play = if (planCompleted == null) enabled else playPlan(id, planCompleted, enabled)
    LaunchedEffect(id, visible) {
        if (visible && poster == null) poster = StatusArt.poster(assets, id)
    }
    val still = poster
    LaunchedEffect(id, play, still, planCompleted) {
        sheet = null
        val spec = still?.spec ?: return@LaunchedEffect
        if (!play || (!spec.loop && frame >= spec.frames)) return@LaunchedEffect
        sheet = StatusArt.sheet(assets, id, spec.frames) ?: return@LaunchedEffect
        val first = frame
        val start = SystemClock.uptimeMillis()
        while (isActive) {
            val elapsed = SystemClock.uptimeMillis() - start
            val tick = elapsed * fps / 1000
            val index = first + tick
            if (!spec.loop && index >= spec.frames) {
                frame = spec.frames
                sheet = null
                break
            }
            frame = (index % spec.frames).toInt()
            delay(((tick + 1) * 1000 + fps - 1) / fps - elapsed)
        }
    }

    val muted = Muted
    val tint = remember(muted) { ColorFilter.tint(muted) }
    Box(Modifier.size(iconSize.width, iconSize.height).onGloballyPositioned { visible = !it.boundsInWindow().isEmpty },
        contentAlignment = Alignment.Center) {
        if (still == null) Glyph(fallback, size = minOf(18, iconSize.height.value.roundToInt()), color = muted)
        else Canvas(Modifier.matchParentSize()) {
            // Only drawing observes the changing frame. No transcript relayout or bitmap cropping.
            val strip = sheet
            val count = if (strip == null) posterColumns else columns
            val index = if (strip == null) still.spec.poster else frame
            drawImage(strip ?: still.image,
                srcOffset = IntOffset(index % count * cell.width, index / count * cell.height),
                srcSize = cell, dstSize = IntSize(size.width.roundToInt(), size.height.roundToInt()),
                colorFilter = tint)
        }
    }
}
