package com.qmtdlt.orbit

import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.*
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.*
import okhttp3.*
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody

@Serializable data class SpeechVoice(@SerialName("LocalName") val name: String, @SerialName("ShortName") val shortName: String,
    @SerialName("Locale") val locale: String, @SerialName("Gender") val gender: String? = null) {
    val sample get() = when (locale.substringBefore('-')) {
        "zh", "yue", "wuu" -> "你好，这是 Orbit 的朗读声音。今天的任务已经完成了。"
        "ja" -> "こんにちは。今日のタスクが完了しました。"
        "ko" -> "안녕하세요. 오늘의 작업이 완료되었습니다."
        "fr" -> "Bonjour, la tâche du jour est terminée."
        "de" -> "Hallo, die heutige Aufgabe ist erledigt."
        "es" -> "Hola, la tarea de hoy está terminada."
        else -> "Hello, this is Orbit. Today's task is complete."
    }
    companion object { val xiaoxiao = SpeechVoice("晓晓", "zh-CN-XiaoxiaoNeural", "zh-CN") }
}

@Serializable data class SpeechPreferences(val provider: Provider = Provider.system, val openAIVoice: String = "marin",
    val region: String = "", val key: String = "", val voice: SpeechVoice = SpeechVoice.xiaoxiao) {
    enum class Provider(val title: String) { system("系统语音"), microsoft("微软语音"), openAI("OpenAI") }
    companion object {
        const val vaultKey = "reply-speech-settings"
        val openAIVoices = listOf("marin", "cedar", "alloy", "ash", "ballad", "coral", "echo", "sage", "shimmer", "verse")
        fun load(vault: Vault) = vault.read<JsonObject>(vaultKey)?.let(::decode) ?: SpeechPreferences()
        fun decode(stored: JsonObject): SpeechPreferences {
            val current = json.decodeFromJsonElement<SpeechPreferences>(stored)
            return if (stored["provider"] == null && stored["microsoft"]?.jsonPrimitive?.booleanOrNull == true)
                current.copy(provider = Provider.microsoft) else current
        }
    }
    fun endpoint(): String {
        val resource = region.trim().lowercase()
        if (!resource.matches(Regex("[a-z][a-z0-9]{0,48}"))) fail("请输入 Azure 资源的区域标识，例如 eastasia。")
        if (key.isBlank() || key.trim().any { it.isWhitespace() }) fail("请输入 Azure 语音资源的密钥。")
        val domain = when {
            resource.startsWith("china") -> "azure.cn"
            resource.startsWith("usgov") -> "azure.us"
            else -> "microsoft.com"
        }
        return "https://$resource.tts.speech.$domain/cognitiveservices"
    }
}
object MicrosoftSpeech {
    private val client by lazy { OrbitHTTP.makeSession().newBuilder().callTimeout(40, TimeUnit.SECONDS).build() }
    suspend fun voices(settings: SpeechPreferences): List<SpeechVoice> {
        val data = fetch(request(settings, "voices/list").build())
        return withContext(Dispatchers.Default) {
            val voices = json.decodeFromString<List<SpeechVoice>>(data.decodeToString())
            if (voices.isEmpty()) fail("此区域没有返回可用音色。")
            fun priority(v: SpeechVoice) = if (v.locale == "zh-CN") 0 else if (v.locale.startsWith("zh")) 1 else 2
            voices.sortedWith(compareBy(::priority, { it.locale }, { it.shortName }))
        }
    }
    suspend fun audio(text: String, settings: SpeechPreferences): ByteArray {
        val voice = settings.voice
        val ssml = """<speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" xml:lang="${xml(voice.locale)}"><voice name="${xml(voice.shortName)}">${xml(text)}</voice></speak>"""
        return fetch(request(settings, "v1").header("X-Microsoft-OutputFormat", "audio-24khz-48kbitrate-mono-mp3")
            .post(ssml.toRequestBody("application/ssml+xml; charset=utf-8".toMediaType())).build())
    }
    private fun request(settings: SpeechPreferences, path: String) = Request.Builder().url(settings.endpoint() + "/" + path)
        .header("Ocp-Apim-Subscription-Key", settings.key.trim()).header("User-Agent", "Orbit-Android")
    private suspend fun fetch(request: Request): ByteArray = suspendCancellableCoroutine { cont ->
        val call = client.newCall(request)
        cont.invokeOnCancellation { call.cancel() }
        call.enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) = cont.resumeWithException(e)
            override fun onResponse(call: Call, response: Response) {
                cont.resumeWith(runCatching {
                    response.use {
                        when (it.code) {
                            200 -> it.body?.bytes()?.takeIf { bytes -> bytes.isNotEmpty() } ?: fail("微软未返回朗读音频。")
                            401, 403 -> fail("微软未接受此密钥，请核对密钥与资源区域。")
                            429 -> fail("微软语音额度或请求频率受限，请稍后重试。")
                            400 -> fail("微软无法合成这段语音，请重新选择该区域的音色。")
                            else -> fail("微软语音服务暂不可用，请检查区域和网络后重试。")
                        }
                    }
                })
            }
        })
    }
    fun xml(value: String) = value.filter { it == '\t' || it == '\n' || it == '\r' || it.code in 32..65533 }
        .replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;").replace("'", "&apos;")
}
