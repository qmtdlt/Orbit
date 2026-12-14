@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.qmtdlt.orbit

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.ClickableText
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.*
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.*
import kotlinx.coroutines.*

sealed interface AnswerPart {
    data class Code(val language: String, val value: String) : AnswerPart
    data class Prose(val text: String) : AnswerPart
    data class Image(val path: String) : AnswerPart
}

class AnswerParser {
    private var previous = ""
    private var partialLine = ""
    private val parts = mutableListOf<AnswerPart>()
    private var fence = 0
    private var language = ""
    private var buffer: StringBuilder? = null
    private fun reset() { previous = ""; partialLine = ""; parts.clear(); buffer = null; fence = 0; language = "" }
    fun render(text: String, streaming: Boolean): List<AnswerPart> {
        if (!streaming || !text.startsWith(previous)) reset()
        val lines = (partialLine + text.drop(previous.length)).split('\n')
        lines.dropLast(1).forEach { consume(it) }
        previous = text
        partialLine = lines.last()
        // Never commit the final line. More bytes may extend a fence or its language.
        val display = AnswerParser()
        display.parts.addAll(parts)
        display.fence = fence
        display.language = language
        display.buffer = buffer?.let { StringBuilder(it) }
        display.consume(partialLine)
        display.finishPart()
        if (!streaming) reset()
        return display.parts
    }
    private fun consume(line: String) {
        val trimmed = line.trim()
        val length = trimmed.takeWhile { it == '`' }.length
        if (length >= 3 && (fence == 0 || (length >= fence && trimmed.length == length))) {
            finishPart()
            if (fence == 0) { fence = length; language = trimmed.drop(length) } else fence = 0
        } else if (buffer == null) buffer = StringBuilder(line) else buffer?.append('\n')?.append(line)
    }
    private fun finishPart() {
        val value = buffer?.toString() ?: return
        if (fence == 0) appendProse(value) else parts += AnswerPart.Code(language, value)
        buffer = null
    }
    private fun appendProse(value: String) {
        var from = 0
        for (match in links.findAll(value)) {
            val path = localReplyPath(match.groupValues[2]) ?: continue
            if (path.substringAfterLast('.').lowercase() !in listOf("png", "jpg", "jpeg", "gif")) continue
            if (match.range.first > from) parts += AnswerPart.Prose(value.substring(from, match.range.first))
            parts += AnswerPart.Image(path)
            from = match.range.last + 1
        }
        if (from < value.length) parts += AnswerPart.Prose(value.substring(from))
    }
    companion object {
        val links = Regex("""!?\[([^\]\n]*)]\(([^()\n]+(?:\([^()\n]*\)[^()\n]*)*)\)""")
    }
}
class AnswerLayouts {
    private val cache = object : android.util.LruCache<String, List<AnswerPart>>(2 shl 20) {
        override fun sizeOf(key: String, value: List<AnswerPart>) = key.toByteArray().size
    }
    private fun layout(text: String) = AnswerParser().render(text, false)
    suspend fun prepare(messages: List<Message>) = withContext(Dispatchers.Default) {
        messages.takeLast(12).filter { it.role == "assistant" && !it.append && it.text.toByteArray().size > 4096 }.forEach {
            if (cache.get(it.text) == null) {
                cache.put(it.text, layout(it.text))
                if (cache.snapshot().size > 12) cache.remove(cache.snapshot().keys.first())
            }
        }
    }
    fun parts(text: String) = cache.get(text)
}
private class AnswerRenderer(private val parser: AnswerParser) {
    suspend fun render(text: String, streaming: Boolean) = withContext(Dispatchers.Default) {
        synchronized(parser) { parser.render(text, streaming) }
    }
}
private class RenderedAnswer(source: String, streaming: Boolean, layouts: AnswerLayouts) {
    private val parser = AnswerParser()
    var parts by mutableStateOf(layouts.parts(source) ?: parser.render(source, streaming))
    private val renderer = AnswerRenderer(parser)
    private var previous = source to streaming
    suspend fun update(text: String, streaming: Boolean) {
        if (previous == text to streaming) return
        parts = renderer.render(text, streaming)
        previous = text to streaming
    }
}

private val inlineMarkdown = Regex(AnswerParser.links.pattern + """|`([^`\n]+)`|\*\*([^*]+)\*\*|~~([^~]+)~~|(?<!\*)\*([^*\n]+)\*|https?://[^\s<>）。，]+""")
private fun formatted(value: String, linkColor: Color, fill: Color) = buildAnnotatedString {
    var from = 0
    for (match in inlineMarkdown.findAll(value)) {
        append(value.substring(from, match.range.first))
        val groups = match.groupValues
        when {
            groups[3].isNotEmpty() -> withStyle(SpanStyle(fontFamily = FontFamily.Monospace, background = fill, fontSize = 15.sp)) { append(groups[3]) }
            groups[4].isNotEmpty() -> withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append(groups[4]) }
            groups[5].isNotEmpty() -> withStyle(SpanStyle(textDecoration = TextDecoration.LineThrough)) { append(groups[5]) }
            groups[6].isNotEmpty() -> withStyle(SpanStyle(fontStyle = FontStyle.Italic)) { append(groups[6]) }
            else -> {
                val url = groups[2].ifEmpty { match.value }.removeSurrounding("<", ">")
                pushStringAnnotation("link", ProjectHTML.from(url)?.previewURL ?: url)
                withStyle(SpanStyle(color = linkColor, textDecoration = TextDecoration.Underline)) { append(groups[1].ifEmpty { url }) }
                pop()
            }
        }
        from = match.range.last + 1
    }
    append(value.substring(from))
}
@Suppress("DEPRECATION")
@Composable fun AnswerText(message: Message, chat: Chat, preview: (ProjectHTML) -> Unit) {
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current
    val streaming = chat.live?.messageId == message.id && chat.live?.running == true
    val answer = remember(message.id) { RenderedAnswer(message.text, streaming, chat.layouts) }
    var copied by remember { mutableStateOf<Int?>(null) }
    LaunchedEffect(message.text, streaming) { answer.update(message.text, streaming) }
    LaunchedEffect(copied) { if (copied != null) { delay(2000); copied = null } }
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        answer.parts.forEachIndexed { index, part ->
            when (part) {
                is AnswerPart.Code -> Column(Modifier.fillMaxWidth().background(Muted.copy(.09f), RoundedCornerShape(12.dp))
                    .border(.5.dp, Ink.copy(.06f), RoundedCornerShape(12.dp)).padding(horizontal = 12.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(part.language.ifEmpty { "代码" }, Modifier.weight(1f), color = Muted, fontFamily = FontFamily.Monospace, fontSize = 12.sp)
                        ActionIcon(if (copied == index) Icons.Rounded.Check else Icons.Rounded.ContentCopy, "复制代码",
                            color = if (copied == index) Ink else Muted, size = 16) {
                            clipboard.setText(AnnotatedString(part.value)); copied = index
                        }
                    }
                    SelectionContainer { Text(part.value, Modifier.horizontalScroll(rememberScrollState()).padding(bottom = 10.dp),
                        fontFamily = FontFamily.Monospace, fontSize = 16.sp, lineHeight = 23.sp) }
                }
                is AnswerPart.Image -> ConversationImage(chat.core, chat.base + "reply-image", part.path)
                is AnswerPart.Prose -> {
                    val accent = Accent
                    val fill = Rail
                    val text = remember(part.text, accent, fill) { formatted(part.text, accent, fill) }
                    val style = TextStyle(fontSize = 17.sp, color = Ink, lineHeight = 26.sp)
                    SelectionContainer {
                        if (text.getStringAnnotations("link", 0, text.length).isEmpty()) Text(text, style = style)
                        else ClickableText(text, style = style) { offset ->
                            val url = text.getStringAnnotations("link", offset, offset).firstOrNull()?.item ?: return@ClickableText
                            val file = ProjectHTML.fromPreviewURL(url)
                            if (file != null) preview(file)
                            else if (Uri.parse(url).scheme in listOf("https", "http", "mailto"))
                                runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) }
                                    .onFailure { chat.notice = "没有可打开此链接的应用。" }
                        }
                    }
                }
            }
        }
    }
}
