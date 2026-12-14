@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.qmtdlt.orbit

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.*
import java.util.Locale
import kotlinx.coroutines.*

@Composable fun SpeechSettingsView(store: DeviceStore, close: () -> Unit) {
    val reader = remember { ReplyReader(store) }
    var settings by remember { mutableStateOf(SpeechPreferences()) }
    var loaded by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var showing by remember { mutableStateOf(false) }
    var previewID by remember { mutableStateOf<String?>(null) }
    val core = store.devices.find { it.id == previewID } ?: store.devices.firstOrNull()
    LaunchedEffect(Unit) {
        try { settings = SpeechPreferences.load(store.vault); loaded = true }
        catch (_: Exception) { error = "无法读取朗读方式，请解锁后重试。" }
    }
    LaunchedEffect(settings, core, store.backgrounded) { reader.stop(); reader.error = null; if (loaded) error = null }
    DisposableEffect(Unit) { onDispose { reader.dispose() } }
    TopBar("语音朗读", close) {
        LinkText("保存", enabled = loaded) {
            try {
                val saved = settings.copy(region = settings.region.trim().lowercase(), key = settings.key.trim())
                if (saved.provider == SpeechPreferences.Provider.microsoft) saved.endpoint()
                store.vault.save(saved, SpeechPreferences.vaultKey)
                close()
            } catch (e: Exception) { error = e.reason() }
        }
    }
    Form {
        Section(footer = "停留在对话中时，自动朗读新出现的回复文字。") {
            ToggleRow("自动朗读新回复", store.autoRead) {
                store.autoRead = it
                store.defaults.edit().putBoolean("orbit.autoRead", it).apply()
            }
        }
        Section("朗读方式") {
            PickerRow("朗读方式", settings.provider, SpeechPreferences.Provider.entries, { it.title }) { settings = settings.copy(provider = it) }
        }
        val playing = reader.active == "sample"
        when (settings.provider) {
            SpeechPreferences.Provider.microsoft -> {
                Section("Azure 语音资源", footer = "区域和密钥来自 Azure 语音资源的「密钥和终结点」。密钥保存在本机。朗读时，播报文本会发送给微软。") {
                    InputRow("区域", settings.region, "例如 eastasia", fieldModifier = Modifier.testTag("speech-region")) { settings = settings.copy(region = it) }
                    Separator()
                    InputRow("密钥", settings.key, "Azure 语音密钥", secret = true, fieldModifier = Modifier.testTag("speech-key")) { settings = settings.copy(key = it) }
                }
                Section {
                    val available = settings.region.isNotBlank() && settings.key.isNotBlank()
                    FormRow("音色", click = if (available) ({ reader.stop(); showing = true }) else null) {
                        Text(settings.voice.name, color = Muted)
                        Glyph(Icons.Rounded.ChevronRight, color = Muted)
                    }
                    Separator()
                    FormRow(if (playing) "停止试听" else "试听音色", icon = if (playing) Icons.Rounded.Stop else Icons.AutoMirrored.Rounded.VolumeUp,
                        color = if (available) Ink else Muted, click = if (!available) null else ({
                            reader.toggle("sample", settings.voice.sample, preferences = settings)
                        }))
                }
            }
            SpeechPreferences.Provider.openAI -> Section("OpenAI 语音",
                footer = "朗读时，当前对话所在的电脑会将朗读文本发送给 OpenAI，由 AI 生成语音。试听和朗读都会使用对应电脑的 API 额度。") {
                PickerRow("音色", settings.openAIVoice, SpeechPreferences.openAIVoices, { it.replaceFirstChar(Char::uppercase) }) {
                    settings = settings.copy(openAIVoice = it)
                }
                Separator()
                if (core == null) FormRow("配对电脑后即可试听。", color = Muted)
                else {
                    if (store.devices.size > 1) {
                        PickerRow("试听电脑", core, store.devices, { it.name }) { previewID = it.id }
                        Separator()
                    }
                    FormRow(if (playing) "停止试听" else "试听音色", icon = if (playing) Icons.Rounded.Stop else Icons.AutoMirrored.Rounded.VolumeUp,
                        click = { reader.toggle("sample", SpeechVoice.xiaoxiao.sample, core, settings) })
                }
            }
            SpeechPreferences.Provider.system -> Unit
        }
        (reader.error ?: error)?.takeIf { it.isNotBlank() }?.let { message ->
            Section { Text(message, Modifier.padding(horizontal = 16.dp, vertical = 12.dp), color = Danger, fontSize = 14.sp, lineHeight = 19.sp) }
        }
    }
    if (showing) Sheet({ showing = false }) {
        SpeechVoiceList(store, settings, { showing = false }) { settings = settings.copy(voice = it); showing = false }
    }
}
data class VoiceOption(val voice: SpeechVoice) {
    private val locale = Locale.forLanguageTag(voice.locale)
    val language = if (voice.locale.substringBefore('-') in listOf("zh", "yue", "wuu")) "中文" else locale.getDisplayLanguage(Locale.SIMPLIFIED_CHINESE)
    val region = when (voice.locale.lowercase()) {
        "zh-cn" -> "普通话"
        "zh-hk", "yue-cn" -> "粤语"
        "zh-tw" -> "台湾"
        "zh-cn-guangxi" -> "广西口音"
        "zh-cn-sichuan" -> "四川话"
        "zh-cn-shandong" -> "山东话"
        "zh-cn-liaoning" -> "东北话"
        "zh-cn-henan" -> "河南话"
        "zh-cn-shaanxi" -> "陕西话"
        "zh-cn-shanghai", "wuu-cn" -> "上海话"
        else -> if (voice.locale.count { it == '-' } == 1) locale.getDisplayCountry(Locale.SIMPLIFIED_CHINESE) else voice.locale
    }
    val gender = when (voice.gender?.lowercase()) { "male" -> "男声"; "female" -> "女声"; else -> "未标注" }
    val subtitle = "$language · $region · $gender"
    val searchText = "${voice.name} ${voice.shortName} ${voice.locale} $subtitle"
}
data class VoiceFilters(val query: String = "", val language: String = "", val region: String = "", val gender: String = "") {
    fun matches(option: VoiceOption) = (language.isEmpty() || language == option.language) && (region.isEmpty() || region == option.region) &&
        (gender.isEmpty() || gender == option.gender) && option.searchText.contains(query, true)
}
@Composable private fun SpeechVoiceList(store: DeviceStore, settings: SpeechPreferences, close: () -> Unit, select: (SpeechVoice) -> Unit) {
    var voices by remember { mutableStateOf<List<VoiceOption>>(emptyList()) }
    var draft by remember { mutableStateOf(settings.voice) }
    val duplicates = remember(voices) { voices.groupingBy { it.voice.name }.eachCount().filterValues { it > 1 }.keys }
    var filters by remember { mutableStateOf(VoiceFilters()) }
    var attempt by remember { mutableIntStateOf(0) }
    var error by remember { mutableStateOf<String?>(null) }
    val reader = remember { ReplyReader(store) }
    val valid = voices.any { it.voice.shortName == draft.shortName }
    LaunchedEffect(attempt) {
        error = null
        try {
            val list = MicrosoftSpeech.voices(settings)
            voices = withContext(Dispatchers.Default) { list.map(::VoiceOption) }
            val current = voices.find { it.voice.shortName == draft.shortName }
            if (current != null) draft = current.voice
            filters = VoiceFilters(language = current?.language ?: if (voices.any { it.language == "中文" }) "中文" else "")
        } catch (e: Exception) { error = e.reason() }
    }
    DisposableEffect(Unit) { onDispose { reader.dispose() } }
    LaunchedEffect(filters, store.backgrounded) { reader.stop(); reader.error = null }
    Column(Modifier.fillMaxWidth()) {
        TopBar("选择音色", close, true) { LinkText("完成", enabled = valid) { select(draft) } }
        if (error != null) EmptyView("无法获取音色", error.orEmpty(), Icons.AutoMirrored.Rounded.VolumeOff) { LinkText("重新获取音色") { attempt++ } }
        else if (voices.isEmpty()) Row(Modifier.fillMaxWidth().padding(24.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
            verticalAlignment = Alignment.CenterVertically) {
            Spinner(16); Hint("正在获取该区域的音色…")
        }
        else Column(Modifier.padding(horizontal = 18.dp)) {
            val matches = remember(filters, voices) { voices.filter(filters::matches) }
            Row(Modifier.fillMaxWidth().height(46.dp).background(Panel, RoundedCornerShape(15.dp)).padding(horizontal = 10.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Glyph(Icons.Rounded.Search, color = Muted)
                Field(filters.query, "搜索音色、语言或地区", Modifier.weight(1f).padding(horizontal = 8.dp)) { filters = filters.copy(query = it) }
                if (filters.query.isNotEmpty()) ActionIcon(Icons.Rounded.Cancel, "清除搜索", color = Muted) { filters = filters.copy(query = "") }
            }
            @Composable fun filterRows() {
                Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    filterMenu("语言", voices.map { it.language }, filters.language) { filters = filters.copy(language = it, region = "") }
                    filterMenu("地区", voices.filter { filters.language.isEmpty() || it.language == filters.language }.map { it.region }, filters.region) {
                        filters = filters.copy(region = it)
                    }
                    filterMenu("性别", voices.map { it.gender }, filters.gender) { filters = filters.copy(gender = it) }
                }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Hint("${matches.size} 个音色"); Spacer(Modifier.weight(1f)); LinkText("重置", size = 14) { filters = VoiceFilters() }
                }
            }
            @Composable fun selection() {
                Hint(reader.error, Danger)
                Text(if (valid) "已选 · ${draft.name}" else "当前区域没有「${draft.name}」，请重新选择。", Modifier.padding(14.dp), fontSize = 15.sp)
            }
            BoxWithConstraints(Modifier.fillMaxWidth()) {
                // Keep at least one result accessible when the keyboard leaves little space.
                val compact = maxHeight < 224.dp * LocalDensity.current.fontScale.coerceAtLeast(1f)
                Column {
                    if (!compact) filterRows()
                    LazyColumn(Modifier.weight(1f, fill = false).fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(Panel)) {
                        if (compact) item { Column(Modifier.fillMaxWidth().background(Group)) { filterRows(); selection() } }
                        items(matches, key = { it.voice.shortName }) { option ->
                            voiceRow(option, option.voice.shortName == draft.shortName, option.voice.name in duplicates, reader.active == option.voice.shortName,
                                { draft = option.voice }, { reader.toggle(option.voice.shortName, option.voice.sample, preferences = settings.copy(voice = option.voice)) })
                            Separator()
                        }
                        if (matches.isEmpty()) item { LinkText("清除筛选和搜索") { filters = VoiceFilters() } }
                    }
                    if (!compact) selection()
                }
            }
        }
    }
}
@Composable private fun filterMenu(title: String, values: List<String>, value: String, change: (String) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box(Modifier.padding(top = 12.dp)) {
        Row(Modifier.clip(CircleShape).background(if (value.isEmpty()) Panel else Ink).clickable { open = true }
            .heightIn(min = 44.dp).padding(horizontal = 14.dp), verticalAlignment = Alignment.CenterVertically) {
            val color = if (value.isEmpty()) Ink else Paper
            Text(value.ifEmpty { title }, fontSize = 14.sp, fontWeight = FontWeight.Medium, color = color)
            Glyph(Icons.Rounded.KeyboardArrowDown, size = 16, color = color)
        }
        DropdownMenu(open, { open = false }) {
            (listOf("") + values.distinct().sorted()).forEach { option ->
                DropdownMenuItem({ Text(option.ifEmpty { "全部$title" }) }, { open = false; change(option) })
            }
        }
    }
}
@Composable private fun voiceRow(option: VoiceOption, selected: Boolean, duplicate: Boolean, playing: Boolean, select: () -> Unit, play: () -> Unit) {
    val voice = option.voice
    FormRow(voice.name, option.subtitle + if (duplicate) "\n" + voice.shortName else "", click = select) {
        if (selected) Glyph(Icons.Rounded.Check)
        ActionIcon(if (playing) Icons.Rounded.StopCircle else Icons.Rounded.PlayCircleOutline, "试听" + voice.name, click = play)
    }
}
