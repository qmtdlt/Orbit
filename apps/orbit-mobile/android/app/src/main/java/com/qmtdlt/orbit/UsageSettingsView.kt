@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.qmtdlt.orbit

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import java.math.BigDecimal
import java.text.NumberFormat
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.roundToLong
import kotlinx.coroutines.*
import kotlinx.serialization.Serializable

@Serializable internal data class UsageReport(val api: OpenAIUsage? = null, val plan: String? = null,
    val windows: List<Window>? = null, val resets: Resets? = null, val credits: List<Credit>? = null, val updatedAt: Long) {
    @Serializable data class Window(val group: String, val label: String, val remainingPercent: Double? = null,
        val remainingAmount: Long? = null, val resetsAt: Long? = null, val windowDurationMins: Int? = null) {
        val duration: Long? get() = if (windowDurationMins != null) windowDurationMins.takeIf { it > 0 }?.times(60L)
            else when (label) {
                "每周使用限额" -> 7 * 24 * 3600L
                "每日使用限额" -> 24 * 3600L
                "5 小时使用限额" -> 5 * 3600L
                else -> null
            }
    }
    @Serializable data class Credit(val group: String, val balance: String? = null, val unlimited: Boolean) {
        val display get() = when {
            unlimited -> "不限额"
            balance == null -> "暂无数据"
            else -> balance.toBigDecimalOrNull()?.let { NumberFormat.getNumberInstance().format(it) + " 额度" } ?: balance
        }
    }
    @Serializable data class Resets(val availableCount: Int, val credits: List<Credit>? = null, val canReset: Boolean? = null) {
        @Serializable data class Credit(val id: String? = null, val title: String, val expiresAt: Long? = null) {
            val name get() = title.ifEmpty { "限额重置" }
            val expired get() = expiresAt != null && expiresAt <= epochNow()
        }
    }
}
@Serializable internal data class OpenAIUsage(val start: Long, val sections: List<Breakdown>) {
    @Serializable data class Model(val model: String, val requests: Long, val input: Long? = null, val output: Long? = null,
        val characters: Long? = null, val seconds: Double? = null)
    @Serializable data class Breakdown(val kind: String, val through: Long? = null, val usd: String? = null,
        val error: String? = null, val models: List<Model>? = null) {
        val title get() = when (kind) {
            "costs" -> "本月组织费用"
            "completions" -> "模型调用与实时语音"
            "audio_transcriptions" -> "语音转写"
            "audio_speeches" -> "传统语音合成"
            else -> kind
        }
    }
}
private fun Number.formatted() = NumberFormat.getNumberInstance().format(this)
internal fun formatUSD(raw: String): String {
    val value = raw.toBigDecimalOrNull() ?: return "$" + raw
    if (value.signum() == 0) return "$0.00"
    val amount = value.abs()
    val sign = if (value.signum() < 0) "-" else ""
    if (amount < BigDecimal("0.0001")) return sign + "< $0.0001"
    val digits = if (amount < BigDecimal("0.01")) 4 else 2
    return sign + "$" + NumberFormat.getNumberInstance(Locale.US).apply {
        minimumFractionDigits = digits
        maximumFractionDigits = digits
    }.format(amount)
}
private fun localTime(seconds: Long) = Instant.ofEpochSecond(seconds).atZone(ZoneId.systemDefault())
private fun LocalDate.shortDay(year: Boolean) = (if (year) "${this.year}年" else "") + "${monthValue}月${dayOfMonth}日"
internal fun compactDate(seconds: Long): String {
    val target = localTime(seconds)
    return target.toLocalDate().shortDay(target.year != LocalDate.now().year) + target.format(DateTimeFormatter.ofPattern(" HH:mm"))
}
internal fun compactDateRange(start: Long, end: Long?): String {
    val s = localTime(start).toLocalDate()
    val text = s.shortDay(s.year != LocalDate.now().year)
    if (end == null || end <= start) return text
    val e = localTime(end).toLocalDate()
    return when {
        s == e -> text
        s.year == e.year && s.month == e.month -> "$text – ${e.dayOfMonth}日"
        else -> "$text – " + e.shortDay(e.year != s.year)
    }
}
private data class ModelEntry(val kind: String, val model: OpenAIUsage.Model)
private fun metricDetail(entry: ModelEntry): String? {
    val model = entry.model
    val parts = mutableListOf<String>()
    if (model.input != null && model.output != null) parts += "输入 ${model.input.formatted()} · 输出 ${model.output.formatted()} tokens"
    model.seconds?.let {
        val n = it.roundToLong()
        val duration = if (n >= 3600) "%d:%02d:%02d".format(n / 3600, n / 60 % 60, n % 60) else "%d:%02d".format(n / 60, n % 60)
        parts += (if (entry.kind == "audio_transcriptions") "语音转写 · " else "时长 ") + duration
    }
    model.characters?.let { parts += (if (entry.kind == "audio_speeches") "语音合成 · " else "") + it.formatted() + " 字符" }
    return parts.joinToString(" · ").ifEmpty { null }
}
@Composable private fun modelRow(entry: ModelEntry) {
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 13.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(entry.model.model, Modifier.weight(1f), maxLines = 2, fontSize = 17.sp, overflow = TextOverflow.Ellipsis)
            Text(entry.model.requests.formatted() + " 次", color = Muted, fontSize = 15.sp)
        }
        Hint(metricDetail(entry))
    }
}
@Composable private fun externalLink(title: String, url: String) {
    val context = LocalContext.current
    FormRow(title, click = { runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) } }) {
        Glyph(Icons.Rounded.NorthEast, color = Muted, size = 16)
    }
}
@Composable private fun OpenAIUsageSections(usage: OpenAIUsage) {
    val cost = usage.sections.find { it.kind == "costs" }
    val sections = usage.sections.filter { it.kind != "costs" }
    val models = sections.flatMap { section -> section.models.orEmpty().map { ModelEntry(section.kind, it) } }
        .sortedWith(compareByDescending<ModelEntry> { it.model.requests }.thenBy { it.model.model })
    val errors = sections.filter { it.error != null }
    val through = sections.filter { it.error == null }.mapNotNull { it.through }.maxOrNull()
    val end = usage.sections.filter { it.error == null }.mapNotNull { it.through }.maxOrNull()
    Section {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                Hint("本月组织费用")
                Text(compactDateRange(usage.start, end), color = Muted, fontSize = 13.sp)
            }
            when {
                cost?.error != null -> Hint(cost.error)
                cost?.usd != null -> SelectionContainer { Text(formatUSD(cost.usd), fontSize = 28.sp, fontWeight = FontWeight.SemiBold) }
                else -> Text("暂无账单数据", color = Muted, fontSize = 20.sp, fontWeight = FontWeight.Medium)
            }
            if (cost?.error == null && cost?.through != null) Hint("账单统计至 " + compactDate(cost.through))
        }
    }
    Section("模型用量", footer = through?.let { "用量统计至 " + compactDate(it) }) {
        if (models.isEmpty() && errors.isEmpty()) FormRow("本月暂无模型调用记录", color = Muted)
        models.forEachIndexed { index, entry -> if (index > 0) Separator(); modelRow(entry) }
        errors.forEachIndexed { index, item ->
            if (models.isNotEmpty() || index > 0) Separator()
            FormRow(item.title, item.error, Muted, Icons.Rounded.ErrorOutline)
        }
    }
    Section(footer = "包含该 OpenAI 组织本月全部应用用量，Orbit 朗读计入实时语音。费用可能延迟，请以官方账单为准。") {
        externalLink("查看官方用量明细", "https://platform.openai.com/usage")
        Separator()
        externalLink("查看赠送余额与有效期", "https://platform.openai.com/settings/organization/billing/credit-grants")
    }
}

private data class ResetChoice(val creditID: String, val title: String, val count: Int, val generation: String, val key: String = uuid())
@Serializable private data class ResetResult(val outcome: Outcome) {
    @Serializable enum class Outcome { reset, alreadyRedeemed, nothingToReset, noCredit }
}
private data class ServiceUsage(val generation: String = uuid(), val report: UsageReport? = null,
                                val notice: String? = null, val loading: Boolean = true)

@Composable fun UsageSettingsView(store: DeviceStore, close: () -> Unit) {
    var selectedID by remember { mutableStateOf<String?>(null) }
    val host = store.devices.find { it.id == selectedID } ?: store.devices.firstOrNull()
    TopBar("用量与限额", close)
    if (host == null) EmptyView("尚未配对电脑", "先在「设备管理」中配对运行 Orbit Core 的电脑。")
    else key(host.id) {
        HostUsageView(host) { locked ->
            if (store.devices.size > 1) PickerRow("电脑", host, store.devices, { it.name }, { !locked }) { selectedID = it.id }
            else ValueRow("电脑", host.name)
        }
    }
}
@Composable private fun HostUsageView(core: Connection, hostPicker: @Composable (Boolean) -> Unit) {
    val scope = rememberCoroutineScope()
    val agents = core.agents ?: listOf(ProjectAgent.codex)
    var agent by remember { mutableStateOf<ProjectAgent?>(ProjectAgent.codex) }
    val usage = remember { mutableStateMapOf<ProjectAgent?, ServiceUsage>() }
    var resetChoice by remember { mutableStateOf<ResetChoice?>(null) }
    var resettingID by remember { mutableStateOf<String?>(null) }
    val redeemedIDs = remember { mutableStateListOf<String>() }
    var resetMessage by remember { mutableStateOf<String?>(null) }
    val current = usage[agent]
    val report = current?.report
    suspend fun load(requested: ProjectAgent?, ifNeeded: Boolean = false) {
        val previous = usage[requested]
        if (previous?.loading == true || (ifNeeded && previous != null)) return
        var state = ServiceUsage(report = previous?.report)
        usage[requested] = state
        try {
            val info = core.refreshHost()
            currentCoroutineContext().ensureActive()
            if (info["accountUsage"] != "1") fail("请更新这台电脑上的 Orbit Core 以查看额度。")
            if (requested == null && info["apiUsage"] != "1") fail("请更新这台电脑上的 Orbit Core 以查看 OpenAI API 用量。")
            val provider = requested?.title?.lowercase() ?: "openai"
            val result = core.request<UsageReport>("v1/usage/$provider")
            if (requested == null && result.api == null) fail("电脑未返回 OpenAI 用量报表。")
            state = state.copy(report = result)
        } catch (e: CancellationException) {
            if (previous != null) usage[requested] = previous else usage.remove(requested)
            throw e
        } catch (e: Exception) {
            val clear = requested == null || (e as? OrbitFailure)?.status in listOf(401, 403)
            state = state.copy(report = state.report.takeUnless { clear }, notice = e.reason())
        }
        usage[requested] = state.copy(loading = false)
    }
    suspend fun redeem(choice: ResetChoice) {
        if (resettingID != null) return
        val active = usage[ProjectAgent.codex]
        val resets = active?.report?.resets
        if (agent != ProjectAgent.codex || active == null || active.generation != choice.generation ||
            active.loading || active.notice != null || choice.creditID in redeemedIDs || resets?.canReset != true ||
            resets.availableCount != choice.count || resets.credits?.any { it.id == choice.creditID && !it.expired } != true) {
            resetMessage = "额度信息已变化，未提交重置。请刷新后重新确认。"
            return
        }
        resettingID = choice.creditID
        try {
            resetMessage = try {
                val result = core.request<ResetResult>("v1/usage/codex/reset", fields("confirmed" to true,
                    "creditId" to choice.creditID, "availableCount" to choice.count, "idempotencyKey" to choice.key))
                when (result.outcome) {
                    ResetResult.Outcome.reset, ResetResult.Outcome.alreadyRedeemed -> {
                        redeemedIDs.add(choice.creditID)
                        "重置已完成。额度和剩余次数可能需要一点时间才会更新。"
                    }
                    ResetResult.Outcome.nothingToReset -> "当前没有符合条件的限额，未消耗重置次数。"
                    ResetResult.Outcome.noCredit -> "当前账户没有可用的重置次数。"
                }
            } catch (e: Exception) {
                currentCoroutineContext().ensureActive()
                if (e is OrbitFailure && (e.status in 400..499 || e.status == 503)) e.message
                else "重置结果待确认，请核对额度和剩余次数，勿重复提交。"
            }
            // Lost responses are ambiguous. Read the account again, never replay the write.
            load(ProjectAgent.codex)
        } finally { resettingID = null }
    }
    LaunchedEffect(core) { load(ProjectAgent.codex, true) }
    LaunchedEffect(core) { load(null, true) }
    LaunchedEffect(agents) {
        if (agent != null && agent !in agents) agent = agents.firstOrNull()
        if (ProjectAgent.antigravity in agents) load(ProjectAgent.antigravity, true)
    }
    RefreshArea({ if (resetChoice == null && resettingID == null) load(agent) }) {
        Form {
            Section {
                hostPicker(resettingID != null)
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 9.dp).clip(RoundedCornerShape(10.dp))
                    .background(Rail).padding(2.dp)) {
                    (agents + listOf(null)).forEach { service ->
                        Box(Modifier.weight(1f).clip(RoundedCornerShape(8.dp))
                            .background(if (service == agent) Panel else Color.Transparent)
                            .clickable(resettingID == null) { resetChoice = null; agent = service }.padding(vertical = 7.dp),
                            contentAlignment = Alignment.Center) {
                            Text(service?.title ?: "API", fontSize = 13.sp, maxLines = 1,
                                fontWeight = if (service == agent) FontWeight.SemiBold else FontWeight.Normal)
                        }
                    }
                }
                if (report?.plan != null && agent != null) ValueRow("订阅套餐", report.plan.replaceFirstChar { it.titlecase() })
            }
            if (report == null && current?.notice == null) Row(Modifier.fillMaxWidth().padding(vertical = 12.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
                verticalAlignment = Alignment.CenterVertically) {
                Spinner(18); Hint("正在读取用量…")
            }
            current?.notice?.let { message -> Section {
                FormRow(message)
                Separator()
                FormRow("重新读取", color = Blue, click = { if (resettingID == null) scope.launch { load(agent) } })
            } }
            if (agent == null && report?.api != null) OpenAIUsageSections(report.api)
            else if (agent != null && report != null && report.api == null) {
                val windows = report.windows.orEmpty()
                windows.groupBy { it.group }.forEach { (name, rows) ->
                    Section(name) { rows.forEachIndexed { index, w -> if (index > 0) Separator(); QuotaRow(w) } }
                }
                if (agent == ProjectAgent.codex && report.resets != null)
                    resetSection(report.resets, current, resettingID, redeemedIDs) { resetChoice = it }
                report.credits?.let { credits -> Section("额度") {
                    credits.forEachIndexed { index, item ->
                        if (index > 0) Separator()
                        ValueRow(if (credits.size == 1) "剩余额度" else item.group, item.display)
                    }
                } }
                if (windows.isEmpty() && report.credits == null && report.resets == null)
                    Section { FormRow("该账户暂未提供额度明细。", color = Muted) }
                Text("更新于 " + date(report.updatedAt), Modifier.padding(horizontal = 14.dp), color = Muted, fontSize = 13.sp, lineHeight = 18.sp)
            }
        }
    }
    resetChoice?.let { choice ->
        Alert("确认重置 Codex 用量限额？", "将使用「${core.name}」上 Codex 账户的「${choice.title}」。\n\n将消耗 1 次重置机会，使用后剩余 ${choice.count - 1} 次。此操作不可撤销。",
            { resetChoice = null }, "确认重置", true) { scope.launch { redeem(choice) } }
    }
    resetMessage?.let { Alert("Codex 用量重置", it, { resetMessage = null }) }
}
private fun date(seconds: Long) = compactDate(seconds)
@Composable private fun resetSection(resets: UsageReport.Resets, usage: ServiceUsage, resettingID: String?,
                                     redeemed: List<String>, select: (ResetChoice) -> Unit) {
    val footer = when {
        resets.availableCount <= 0 -> null
        resets.canReset == null -> "更新这台电脑的 Orbit Core 后可在手机上重置。"
        !resets.canReset -> "重置需要管理设备或工作空间所有者身份，并已获准提问。"
        resets.credits.orEmpty().none { it.id != null && !it.expired } -> "暂无可用的重置明细，请下拉刷新。"
        else -> null
    }
    Section("用量限额重置", footer = footer) {
        ValueRow("可用重置次数", resets.availableCount.formatted())
        resets.credits.orEmpty().forEach { credit ->
            Separator()
            FormRow(credit.name, credit.expiresAt?.let { "于 ${date(it)} 到期" }) {
                val id = credit.id
                if (resets.canReset == true && resets.availableCount > 0 && !id.isNullOrEmpty()) {
                    when {
                        resettingID == id -> Spinner()
                        id in redeemed -> Hint("已使用")
                        !credit.expired -> LinkText("立即重置", Blue, resettingID == null && !usage.loading && usage.notice == null) {
                            select(ResetChoice(id, credit.name, resets.availableCount, usage.generation))
                        }
                    }
                }
            }
        }
    }
}
@Composable private fun QuotaRow(window: UsageReport.Window) {
    val now by produceState(epochNow(), window.resetsAt) {
        while (window.resetsAt != null && value < window.resetsAt) {
            delay(60000 - System.currentTimeMillis() % 60000)
            value = epochNow()
        }
    }
    Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(window.label, fontSize = 17.sp, fontWeight = FontWeight.Medium)
        val left = window.resetsAt?.minus(now)
        if (left == null || left > 0) {
            window.remainingPercent?.let {
                val remaining = (it / 100.0).coerceIn(0.0, 1.0)
                val format = NumberFormat.getPercentInstance().apply { maximumFractionDigits = 1 }
                val barColor = when {
                    remaining <= 0.05 -> Danger
                    remaining <= 0.2 -> Orange
                    else -> Blue
                }
                meter("已用 ${format.format(1 - remaining)}", "剩余 ${format.format(remaining)}", 1 - remaining, barColor)
            }
            if (window.remainingAmount != null) Hint("剩余 ${window.remainingAmount.formatted()}")
            else if (window.remainingPercent == null) Hint("暂无额度数据")
            if (left != null) {
                val countdown = timeLeft(left) + "后重置"
                val duration = window.duration
                if (duration == null) Hint(countdown)
                else {
                    val elapsed = (1 - left.toDouble() / duration).coerceIn(0.0, 1.0)
                    meter("已过 ${(elapsed * 100).toInt()}%", countdown, elapsed, Muted.copy(.6f), 4.dp)
                }
            }
        } else Hint("已到重置时间，下拉刷新额度")
    }
}
@Composable private fun meter(leading: String, trailing: String, fraction: Double, color: Color, height: Dp = 7.dp) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text(leading, fontSize = 15.sp, fontWeight = FontWeight.Medium)
            Text(trailing, color = Muted, fontSize = 15.sp, textAlign = TextAlign.End)
        }
        Box(Modifier.fillMaxWidth().height(height).clip(CircleShape).background(color.copy(.2f))) {
            Box(Modifier.fillMaxHeight().fillMaxWidth(fraction.toFloat()).background(color))
        }
    }
}
internal fun timeLeft(seconds: Long): String {
    val minutes = (seconds + 59) / 60
    val hours = minutes / 60
    if (hours >= 24) return "${hours / 24} 天" + if (hours % 24 == 0L) "" else " ${hours % 24} 小时"
    if (hours > 0) return "$hours 小时" + if (minutes % 60 == 0L) "" else " ${minutes % 60} 分钟"
    return if (seconds < 60) "不到 1 分钟" else "$minutes 分钟"
}
