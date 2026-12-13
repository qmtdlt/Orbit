package com.qmtdlt.orbit

import android.media.*
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import androidx.compose.runtime.*
import java.text.BreakIterator
import java.util.Locale
import kotlinx.coroutines.*

class ReplyReader(private val store: DeviceStore) {
    var active by mutableStateOf<String?>(null)
        private set
    var error by mutableStateOf<String?>(null)
    private var work: Job? = null
    private var engine: TextToSpeech? = null
    private var player: MediaPlayer? = null
    private val audio = requireNotNull(store.app.getSystemService(AudioManager::class.java))
    private val attributes = AudioAttributes.Builder().setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
        .setUsage(AudioAttributes.USAGE_MEDIA).build()
    private val focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
        .setAudioAttributes(attributes).setOnAudioFocusChangeListener { if (it < 0) stop() }.build()
    private var ownsFocus = false
    fun stop() {
        work?.cancel()
        work = null
        engine?.stop()
        player?.release()
        player = null
        active = null
        if (ownsFocus) audio.abandonAudioFocusRequest(focus)
        ownsFocus = false
    }
    fun dispose() { stop(); engine?.shutdown(); engine = null }
    fun toggle(id: String, text: String, core: Connection? = null, preferences: SpeechPreferences? = null) {
        val already = active == id
        stop()
        error = null
        if (already) return
        val spoken = spokenText(text)
        if (spoken.isBlank()) return
        active = id
        work = store.scope.launch {
            try {
                val settings = preferences ?: SpeechPreferences.load(store.vault)
                ownsFocus = audio.requestAudioFocus(focus) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
                if (!ownsFocus) throw OrbitFailure("系统暂时无法播放语音。")
                if (settings.provider == SpeechPreferences.Provider.system) speechSynthesizer(spoken)
                else playNext(chunks(spoken, settings.provider == SpeechPreferences.Provider.openAI), core, settings)
                if (isActive) stop()
            } catch (e: Exception) { if (isActive) fail(e) }
        }
    }
    private fun fail(cause: Exception) { error = cause.reason(); stop() }
    private suspend fun speechSynthesizer(text: String) {
        val tts = engine ?: run {
            val initialized = CompletableDeferred<Int>()
            val pending = TextToSpeech(store.app) { initialized.complete(it) }
            try {
                if (withTimeoutOrNull(10000) { initialized.await() } != TextToSpeech.SUCCESS)
                    throw OrbitFailure("本机语音引擎不可用。")
                currentCoroutineContext().ensureActive()
                engine = pending
                pending
            } finally {
                if (engine !== pending) pending.shutdown()
            }
        }
        tts.setAudioAttributes(attributes)
        if (text.any { it in '\u4e00'..'\u9fff' } && tts.isLanguageAvailable(Locale.SIMPLIFIED_CHINESE) >= 0)
            tts.language = Locale.SIMPLIFIED_CHINESE
        else tts.language = Locale.getDefault()
        for (part in chunks(text)) {
            val id = uuid()
            val done = CompletableDeferred<Unit>()
            tts.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                override fun onStart(utteranceId: String) = Unit
                override fun onDone(utteranceId: String) { if (utteranceId == id) done.complete(Unit) }
                @Deprecated("Android callback")
                override fun onError(utteranceId: String) {
                    if (utteranceId == id) done.completeExceptionally(OrbitFailure("本机语音播放失败。"))
                }
            })
            if (tts.speak(part, TextToSpeech.QUEUE_FLUSH, null, id) == TextToSpeech.ERROR) throw OrbitFailure("本机语音播放失败。")
            done.await()
        }
    }
    private suspend fun prepare(part: String, core: Connection?, settings: SpeechPreferences) =
        if (settings.provider == SpeechPreferences.Provider.openAI)
            core?.speech(part, settings.openAIVoice) ?: throw OrbitFailure("请先连接配置了 OpenAI 语音的电脑。")
        else MicrosoftSpeech.audio(part, settings)
    private suspend fun playNext(parts: List<String>, core: Connection?, settings: SpeechPreferences) = coroutineScope {
        var prepared: Deferred<ByteArray>? = null
        parts.forEachIndexed { i, part ->
            val bytes = prepared?.await() ?: prepare(part, core, settings)
            ensureActive()
            val done = CompletableDeferred<Unit>()
            val next = MediaPlayer()
            player = next
            next.setAudioAttributes(attributes)
            next.setDataSource(object : MediaDataSource() {
                override fun getSize() = bytes.size.toLong()
                override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
                    if (position !in 0L until bytes.size.toLong()) return -1
                    val count = minOf(size, bytes.size - position.toInt())
                    bytes.copyInto(buffer, offset, position.toInt(), position.toInt() + count)
                    return count
                }
                override fun close() = Unit
            })
            next.setOnPreparedListener { if (player === it) it.start() }
            next.setOnCompletionListener { audioPlayerDidFinishPlaying(it, done) }
            next.setOnErrorListener { source, _, _ -> audioPlayerDecodeErrorDidOccur(source, done); true }
            next.prepareAsync()
            prepared = if (settings.provider == SpeechPreferences.Provider.openAI && i < parts.lastIndex)
                async { prepare(parts[i + 1], core, settings) } else null
            done.await()
            next.release()
            player = null
        }
    }
    private fun audioPlayerDidFinishPlaying(source: MediaPlayer, done: CompletableDeferred<Unit>) {
        if (source === player) done.complete(Unit)
    }
    private fun audioPlayerDecodeErrorDidOccur(source: MediaPlayer, done: CompletableDeferred<Unit>) {
        if (source === player) done.completeExceptionally(OrbitFailure("无法解码朗读音频。"))
    }
    companion object {
        private val blockPrefix = Regex("""^\s*(?:#{1,6}|[-*+>]|\d+[.)])\s+""")
        private val inlineMarkup = Regex("""\*\*|__|`|~~|(?<!\w)\*|\*(?!\w)""")

        fun spokenText(markdown: String): String {
            var fence = 0
            return markdown.lineSequence().mapNotNull { line ->
                val ticks = line.trimStart().takeWhile { it == '`' }.length
                if (ticks >= 3 && (fence == 0 || ticks >= fence)) {
                    fence = if (fence == 0) ticks else 0
                    return@mapNotNull null
                }
                if (fence > 0) return@mapNotNull line
                val prose = line.replaceFirst(blockPrefix, "")
                AnswerParser.links.replace(prose) { it.groupValues[1] }
                    .replace(inlineMarkup, "").takeUnless(String::isBlank)
            }.joinToString("\n")
        }

        // Some older break iterators split a family emoji at each joiner.
        private fun nextCharacter(text: String, from: Int, breaks: BreakIterator): Int {
            var end = breaks.following(from)
            while (end in 1 until text.length) {
                val next = text.codePointAt(end)
                if (text.codePointBefore(end) != 0x200d && next != 0x200d &&
                    next !in 0x1f3fb..0x1f3ff && next !in 0xfe00..0xfe0f) break
                end = breaks.following(end)
            }
            return end
        }
        fun chunks(text: String, openAI: Boolean = false): List<String> {
            val result = mutableListOf<String>()
            val boundaries = BreakIterator.getCharacterInstance().apply { setText(text) }
            var start = 0
            while (start < text.length) {
                val limit = if (!openAI) 600 else if (result.isEmpty()) 64 else 160
                var end = start
                for (i in 0 until limit) {
                    val boundary = nextCharacter(text, end, boundaries)
                    if (boundary == BreakIterator.DONE) break
                    if (openAI && end > start && text.codePointCount(start, boundary) > 512) break
                    end = boundary
                }
                if (end <= start) break
                if (end < text.length) {
                    val prefix = text.substring(start, end)
                    val i = prefix.indexOfLast { it in "。！？.!?\n" }.takeIf { it >= 0 } ?: prefix.indexOfLast { it.isWhitespace() }
                    if (i >= 0) end = start + i + 1
                }
                text.substring(start, end).trim().takeIf { it.isNotEmpty() }?.let(result::add)
                start = end
            }
            return result
        }
    }
}
