@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.qmtdlt.orbit

import android.content.Intent
import android.media.*
import android.os.*
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.compose.foundation.*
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
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.unit.*
import java.io.File
import java.io.IOException
import java.io.OutputStream
import kotlin.math.log10
import kotlinx.coroutines.*

private class DictationClip(dir: File) {
    val file = File.createTempFile("orbit-dictation-", ".m4a", dir)
    suspend fun audio() = withContext(Dispatchers.IO) {
        if (file.length() !in 1L..(20L shl 20)) fail("录音为空或超过 20 MiB。")
        file.readBytes()
    }
    // Android's on-device recognition service consumes signed 16-bit PCM, not AAC.
    suspend fun decode(output: OutputStream) = withContext(Dispatchers.IO) {
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(file.path)
            extractor.selectTrack(0)
            val format = extractor.getTrackFormat(0)
            val decoder = MediaCodec.createDecoderByType(requireNotNull(format.getString(MediaFormat.KEY_MIME)))
            try {
                decoder.configure(format, null, null, 0)
                decoder.start()
                val info = MediaCodec.BufferInfo()
                var eof = false
                while (isActive) {
                    if (!eof) {
                        val index = decoder.dequeueInputBuffer(10000)
                        if (index >= 0) {
                            val buffer = requireNotNull(decoder.getInputBuffer(index))
                            buffer.clear()
                            val n = extractor.readSampleData(buffer, 0)
                            eof = n < 0
                            decoder.queueInputBuffer(index, 0, maxOf(0, n), if (eof) 0L else extractor.sampleTime,
                                if (eof) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0)
                            if (!eof) extractor.advance()
                        }
                    }
                    val frame = decoder.dequeueOutputBuffer(info, 10000)
                    if (frame >= 0) {
                        if (info.size > 0) {
                            val pcm = ByteArray(info.size)
                            requireNotNull(decoder.getOutputBuffer(frame)).get(pcm)
                            output.write(pcm)
                        }
                        decoder.releaseOutputBuffer(frame, false)
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
                    }
                }
            } finally { decoder.release() }
        } finally { extractor.release() }
    }
}

class ChatDictation(private val store: DeviceStore) {
    enum class Phase { idle, authorizing, recording, transcribing, recognizing, failed }
    var phase by mutableStateOf(Phase.idle)
    var error by mutableStateOf<String?>(null)
    val levels = mutableStateListOf<Float>()
    private var recorder: MediaRecorder? = null
    private var clip: DictationClip? = null
    private var work: Job? = null
    private var started = 0L
    fun begin(stopReading: () -> Unit, onNotice: (String) -> Unit) {
        if (phase != Phase.idle) return
        phase = Phase.authorizing
        stopReading()
        try { startRecording() }
        catch (_: Exception) { cancel(); onNotice("录音启动失败，请检查麦克风和可用空间。") }
    }
    @Suppress("DEPRECATION")
    private fun startRecording() {
        val capture = DictationClip(store.app.cacheDir)
        clip = capture
        val rec = if (Build.VERSION.SDK_INT >= 31) MediaRecorder(store.app) else MediaRecorder()
        recorder = rec
        rec.setAudioSource(MediaRecorder.AudioSource.MIC)
        rec.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
        rec.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
        rec.setAudioSamplingRate(24000)
        rec.setAudioChannels(1)
        rec.setAudioEncodingBitRate(48000)
        rec.setOutputFile(capture.file)
        rec.setOnErrorListener { _, _, _ -> interrupt() }
        rec.prepare()
        rec.start()
        started = SystemClock.elapsedRealtime()
        phase = Phase.recording
        work = store.scope.launch {
            while (isActive) {
                delay(60)
                val power = runCatching { rec.maxAmplitude }.getOrNull() ?: break
                levels.add(((20f * log10(maxOf(1, power) / 32768f) + 55f) / 48f).coerceIn(0f, 1f))
                if (levels.size > 128) levels.removeAt(0)
                if (capture.file.length() >= (19L shl 20)) {
                    stopCapture()
                    error = "录音已达上传长度上限，已保留录制内容。"
                    phase = Phase.failed
                    return@launch
                }
            }
            if (isActive) interrupt()
        }
    }
    fun finish(core: Connection, onDevice: Boolean, onText: (String) -> Unit) {
        val recording = clip ?: return
        val retry = phase == Phase.failed
        if (!retry && phase != Phase.recording) return
        work?.cancel()
        if (!retry) {
            stopCapture()
            if (SystemClock.elapsedRealtime() - started < 250) {
                error = "录音太短，请取消后重新录音。"
                phase = Phase.failed
                return
            }
        }
        phase = if (onDevice) Phase.recognizing else Phase.transcribing
        work = store.scope.launch {
            try {
                val result = if (onDevice) recognize(recording) else transcribe(recording, core, retry)
                ensureActive()
                if (result.isBlank()) fail("没有识别到语音。")
                work = null
                cancelClip()
                onText(result.trim())
            } catch (e: Exception) {
                if (isActive) {
                    error = if (e is OrbitFailure) e.message else "语音转写失败，请重试。"
                    phase = Phase.failed
                }
            }
        }
    }
    private suspend fun transcribe(clip: DictationClip, core: Connection, retry: Boolean): String {
        try {
            if (core.hostInfo["transcription"] != "1") core.refreshHost(retry)
            if (core.hostInfo["transcription"] == "1") return core.transcribe(clip.audio())
        } catch (_: IOException) { currentCoroutineContext().ensureActive() }
        return recognize(clip)
    }
    private suspend fun recognize(clip: DictationClip): String {
        phase = Phase.recognizing
        if (Build.VERSION.SDK_INT < 33 || !SpeechRecognizer.isOnDeviceRecognitionAvailable(store.app))
            fail("本机中文识别不可用，请连接电脑后重试。")
        val recognizer = SpeechRecognizer.createOnDeviceSpeechRecognizer(store.app)
        val result = CompletableDeferred<String>()
        val pipe = ParcelFileDescriptor.createPipe()
        try {
            recognizer.setRecognitionListener(object : RecognitionListener {
                override fun onReadyForSpeech(params: Bundle?) = Unit
                override fun onBeginningOfSpeech() = Unit
                override fun onRmsChanged(rmsdB: Float) = Unit
                override fun onBufferReceived(buffer: ByteArray?) = Unit
                override fun onEndOfSpeech() = Unit
                override fun onPartialResults(partialResults: Bundle?) = Unit
                override fun onEvent(eventType: Int, params: Bundle?) = Unit
                override fun onError(error: Int) { result.completeExceptionally(OrbitFailure("本机未能识别这段录音。")) }
                override fun onResults(results: Bundle?) {
                    result.complete(results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty())
                }
            })
            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                .putExtra(RecognizerIntent.EXTRA_LANGUAGE, "zh-CN")
                .putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
                .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE, pipe[0])
                .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
                .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_CHANNEL_COUNT, 1)
                .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_SAMPLING_RATE, 24000)
                .putStringArrayListExtra(RecognizerIntent.EXTRA_BIASING_STRINGS,
                    arrayListOf("Orbit", "Codex", "Antigravity", "GitHub", "Tailscale", "OpenAI", "commit", "push"))
            recognizer.startListening(intent)
            return coroutineScope {
                val decode = launch(Dispatchers.IO) {
                    try { ParcelFileDescriptor.AutoCloseOutputStream(pipe[1]).use { clip.decode(it) } }
                    catch (_: Exception) { if (isActive) result.completeExceptionally(OrbitFailure("本机未能识别这段录音。")) }
                }
                try { withTimeoutOrNull(75000) { result.await() } ?: fail("本机识别超时。") }
                finally { recognizer.cancel(); pipe[0].close(); decode.cancel() }
            }
        } finally {
            recognizer.destroy()
            pipe.forEach { runCatching { it.close() } }
        }
    }
    private fun stopCapture() {
        recorder?.let { runCatching { it.stop() }; it.release() }
        recorder = null
    }
    fun interrupt() {
        if (phase == Phase.idle || phase == Phase.failed) return
        if (phase == Phase.authorizing) { cancel(); return }
        work?.cancel()
        stopCapture()
        error = "语音输入已中断，录音已保留。"
        phase = Phase.failed
    }
    private fun cancelClip() {
        stopCapture()
        clip?.file?.delete()
        clip = null
        levels.clear()
        error = null
        phase = Phase.idle
    }
    fun cancel() { work?.cancel(); work = null; cancelClip() }
}
@Composable fun ChatDictationBar(dictation: ChatDictation, canSend: Boolean, stop: () -> Unit, send: () -> Unit, recognizeLocally: () -> Unit) {
    val shape = RoundedCornerShape(22.dp)
    Column(Modifier.fillMaxWidth().clip(shape).background(Paper).border(.8.dp, Ink.copy(.19f), shape).padding(horizontal = 2.dp, vertical = 2.dp)) {
        if (dictation.phase == ChatDictation.Phase.failed) Box(Modifier.padding(start = 14.dp, end = 14.dp, top = 6.dp)) { Hint(dictation.error, Danger) }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
            DictationControl(Icons.Rounded.Close, "取消语音输入", action = dictation::cancel)
            when (dictation.phase) {
                ChatDictation.Phase.recording -> {
                    RecordingWaveform(dictation, Modifier.weight(1f))
                    DictationControl(Icons.Rounded.Stop, "停止录音并转成草稿", action = stop)
                    DictationControl(Icons.Rounded.ArrowUpward, "转写后发送", canSend, true, send)
                }
                ChatDictation.Phase.failed -> {
                    Spacer(Modifier.weight(1f))
                    LinkText("本机识别", click = recognizeLocally)
                    LinkText("重试转写", Accent, click = stop)
                }
                else -> Loading(when (dictation.phase) {
                    ChatDictation.Phase.authorizing -> "正在开启麦克风…"
                    ChatDictation.Phase.recognizing -> "正在本机识别…"
                    else -> "正在转文字…"
                })
            }
        }
    }
}

@Composable private fun DictationControl(icon: androidx.compose.ui.graphics.vector.ImageVector, label: String,
                                         enabled: Boolean = true, send: Boolean = false, action: () -> Unit) {
    Box(Modifier.size(44.dp).clip(CircleShape).clickable(enabled = enabled, onClick = action), contentAlignment = Alignment.Center) {
        Box(Modifier.size(32.dp).background(if (send) (if (enabled) Accent else Muted) else Rail, CircleShape),
            contentAlignment = Alignment.Center) {
            Glyph(icon, label, if (send) 21 else 17, if (send) Paper else Ink)
        }
    }
}
@Composable private fun RecordingWaveform(dictation: ChatDictation, modifier: Modifier) {
    val wave = Accent.copy(.85f)
    Canvas(modifier.height(32.dp)) {
        val count = (size.width / 5.dp.toPx()).toInt().coerceIn(1, 128)
        val step = size.width / count
        repeat(count) { i ->
            val level = dictation.levels.getOrNull(dictation.levels.size - count + i) ?: 0f
            val bar = maxOf(1.dp.toPx(), level * size.height * .42f)
            val x = (i + .5f) * step
            drawLine(wave, Offset(x, center.y - bar), Offset(x, center.y + bar), 2.5.dp.toPx(), StrokeCap.Round)
        }
    }
}
