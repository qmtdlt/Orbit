import SwiftUI

private struct UsageReport: Decodable {
    struct Window: Decodable {
        let group, label: String
        let remainingPercent: Double?
        let remainingAmount, resetsAt: Int64?
        let windowDurationMins: Int?

        var duration: TimeInterval? {
            if let minutes = windowDurationMins {
                return minutes > 0 ? TimeInterval(minutes) * 60 : nil
            }
            // Older Core versions only sent the formatted window label.
            switch label {
            case "每周使用限额": return 7 * 24 * 3600
            case "每日使用限额": return 24 * 3600
            case "5 小时使用限额": return 5 * 3600
            default: return nil
            }
        }
    }
    struct Credit: Decodable {
        let group: String
        let balance: String?
        let unlimited: Bool

        var display: String {
            if unlimited { return "不限额" }
            guard let balance else { return "暂无数据" }
            guard let value = Decimal(string: balance, locale: Locale(identifier: "en_US_POSIX")) else { return balance }
            return value.formatted(.number) + " 额度"
        }
    }
    struct Resets: Decodable {
        struct Credit: Decodable {
            let id: String?
            let title: String
            let expiresAt: Int64?

            var name: String { title.isEmpty ? "限额重置" : title }
            var expired: Bool { expiresAt.map { TimeInterval($0) <= Date.now.timeIntervalSince1970 } ?? false }
        }
        let availableCount: Int
        let credits: [Credit]?
        let canReset: Bool?
    }
    let api: OpenAIUsage?
    let plan: String?
    let windows: [Window]?
    let resets: Resets?
    let credits: [Credit]?
    let updatedAt: Int64
}

private struct OpenAIUsage: Decodable {
    struct Model: Decodable {
        let model: String
        let requests: Int64
        let input, output, characters: Int64?
        let seconds: Double?
    }

    struct Breakdown: Decodable {
        let kind: String
        let through: Int64?
        let usd, error: String?
        let models: [Model]?

        var title: String {
            switch kind {
            case "costs": "本月组织费用"
            case "completions": "模型调用与实时语音"
            case "audio_transcriptions": "语音转写"
            case "audio_speeches": "传统语音合成"
            default: kind
            }
        }
    }

    let start: Int64
    let sections: [Breakdown]
}

private struct OpenAIUsageSections: View {
    private struct ModelEntry: Identifiable {
        let id: String
        let kind: String
        let model: OpenAIUsage.Model
    }

    private struct UsageIssue: Identifiable {
        let id: String
        let title: String
        let message: String
    }

    let usage: OpenAIUsage

    private var costSection: OpenAIUsage.Breakdown? {
        usage.sections.first { $0.kind == "costs" }
    }

    private var usageSections: [OpenAIUsage.Breakdown] {
        usage.sections.filter { $0.kind != "costs" }
    }

    private var activeModels: [ModelEntry] {
        usageSections
            .flatMap { section in
                (section.models ?? []).map {
                    ModelEntry(id: "\(section.kind):\($0.model)", kind: section.kind, model: $0)
                }
            }
            .sorted { lhs, rhs in
                if lhs.model.requests != rhs.model.requests {
                    return lhs.model.requests > rhs.model.requests
                }
                return lhs.model.model < rhs.model.model
            }
    }

    private var usageErrors: [UsageIssue] {
        usageSections.compactMap { section in
            section.error.map { UsageIssue(id: section.kind, title: section.title, message: $0) }
        }
    }

    private var usageThrough: Int64? {
        usageSections
            .filter { $0.error == nil }
            .compactMap(\.through)
            .max()
    }

    private var periodEnd: Int64? {
        usage.sections
            .filter { $0.error == nil }
            .compactMap(\.through)
            .max()
    }

    var body: some View {
        Section {
            costSummary
        }

        Section {
            if activeModels.isEmpty && usageErrors.isEmpty {
                Text("本月暂无模型调用记录")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(activeModels) { entry in
                    modelRow(entry)
                }
                ForEach(usageErrors) { issue in
                    Label("\(issue.title)：\(issue.message)", systemImage: "exclamationmark.circle")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("模型用量")
        } footer: {
            if let through = usageThrough {
                Text("用量统计至 " + compactDate(through))
            }
        }

        Section {
            externalLink("查看官方用量明细", url: "https://platform.openai.com/usage")
            externalLink("查看赠送余额与有效期", url: "https://platform.openai.com/settings/organization/billing/credit-grants")
        } footer: {
            Text("包含该 OpenAI 组织本月全部应用用量，Orbit 朗读计入实时语音。费用可能延迟，请以官方账单为准。")
        }
    }

    private var costSummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("本月组织费用")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(compactDateRange(start: usage.start, end: periodEnd))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            if let error = costSection?.error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let usd = costSection?.usd {
                Text(formatUSD(usd))
                    .font(.title.weight(.semibold))
                    .monospacedDigit()
                    .textSelection(.enabled)
            } else {
                Text("暂无账单数据")
                    .font(.title3.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            if costSection?.error == nil, let through = costSection?.through {
                Text("账单统计至 " + compactDate(through))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func modelRow(_ entry: ModelEntry) -> some View {
        let model = entry.model
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(model.model)
                    .lineLimit(2)
                Spacer(minLength: 4)
                Text(model.requests.formatted() + " 次")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .layoutPriority(1)
            }
            if let detail = metricDetail(for: entry) {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    private func metricDetail(for entry: ModelEntry) -> String? {
        let model = entry.model
        var parts: [String] = []
        if let input = model.input, let output = model.output {
            parts.append("输入 " + input.formatted() + " · 输出 " + output.formatted() + " tokens")
        }
        if let seconds = model.seconds {
            let pattern: Duration.TimeFormatStyle.Pattern = seconds >= 3600 ? .hourMinuteSecond : .minuteSecond
            let formatted = Duration.seconds(seconds).formatted(.time(pattern: pattern))
            let prefix = entry.kind == "audio_transcriptions" ? "语音转写 · " : "时长 "
            parts.append(prefix + formatted)
        }
        if let characters = model.characters {
            let prefix = entry.kind == "audio_speeches" ? "语音合成 · " : ""
            parts.append(prefix + characters.formatted() + " 字符")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func externalLink(_ title: String, url: String) -> some View {
        Link(destination: URL(string: url)!) {
            HStack {
                Text(title)
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
    }

    private func formatUSD(_ raw: String) -> String {
        guard let value = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")) else {
            return "$" + raw
        }
        if value == 0 { return "$0.00" }
        let absValue = value < 0 ? -value : value
        let prefix = value < 0 ? "-$" : "$"
        let us = Locale(identifier: "en_US")
        if absValue >= Decimal(string: "0.01", locale: Locale(identifier: "en_US_POSIX"))! {
            return prefix + absValue.formatted(.number.precision(.fractionLength(2)).locale(us))
        }
        if absValue >= Decimal(string: "0.0001", locale: Locale(identifier: "en_US_POSIX"))! {
            return prefix + absValue.formatted(.number.precision(.fractionLength(4)).locale(us))
        }
        return value < 0 ? "-< $0.0001" : "< $0.0001"
    }
}

private func compactDate(_ seconds: Int64) -> String {
    let target = Date(timeIntervalSince1970: TimeInterval(seconds))
    let cal = Calendar.current
    let parts = cal.dateComponents([.year, .month, .day, .hour, .minute], from: target)
    let nowYear = cal.component(.year, from: .now)
    let time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    let md = "\(parts.month ?? 1)月\(parts.day ?? 1)日"
    if parts.year == nowYear {
        return "\(md) \(time)"
    }
    return "\(parts.year ?? nowYear)年\(md) \(time)"
}

private func compactDateRange(start: Int64, end: Int64?) -> String {
    let cal = Calendar.current
    let startDate = Date(timeIntervalSince1970: TimeInterval(start))
    let s = cal.dateComponents([.year, .month, .day], from: startDate)
    let nowYear = cal.component(.year, from: .now)
    let startPrefix = s.year == nowYear ? "" : "\(s.year ?? nowYear)年"
    let startText = "\(startPrefix)\(s.month ?? 1)月\(s.day ?? 1)日"
    guard let end, end > start else { return startText }
    let endDate = Date(timeIntervalSince1970: TimeInterval(end))
    let e = cal.dateComponents([.year, .month, .day], from: endDate)
    if s.year == e.year && s.month == e.month && s.day == e.day {
        return startText
    }
    if s.year == e.year && s.month == e.month {
        return "\(startText) – \(e.day ?? 1)日"
    }
    let endPrefix = e.year == s.year ? "" : "\(e.year ?? nowYear)年"
    return "\(startText) – \(endPrefix)\(e.month ?? 1)月\(e.day ?? 1)日"
}

private struct ResetChoice {
    let creditID: String
    let title: String
    let count: Int
    let generation: UUID
    let key = UUID()
}

private struct ResetResult: Decodable {
    enum Outcome: String, Decodable { case reset, alreadyRedeemed, nothingToReset, noCredit }
    let outcome: Outcome
}

struct UsageSettingsView: View {
    let store: DeviceStore
    @State private var selectedID: UUID?

    var body: some View {
        Group {
            if let host = store.devices.first(where: { $0.id == selectedID }) ?? store.devices.first {
                HostUsageView(core: host) {
                    if store.devices.count > 1 {
                        Picker("电脑", selection: Binding(get: { host.id }, set: { selectedID = $0 })) {
                            ForEach(store.devices) { Text($0.name).tag($0.id) }
                        }
                    } else {
                        LabeledContent("电脑", value: host.name)
                    }
                }
                .id(host.id)
            } else {
                ContentUnavailableView("尚未配对电脑", systemImage: "desktopcomputer",
                                       description: Text("先在「设备」中配对运行 Orbit Core 的电脑。"))
            }
        }
        .navigationTitle("用量与限额")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }
}

private struct HostUsageView<HostPicker: View>: View {
    private struct ServiceUsage {
        let generation = UUID()
        var report: UsageReport?
        var notice: String?
        var loading = true
    }

    let core: Connection
    @ViewBuilder let hostPicker: () -> HostPicker
    @State private var agent: ProjectAgent? = .codex
    @State private var usage: [ProjectAgent?: ServiceUsage] = [:]
    @State private var resetChoice: ResetChoice?
    @State private var resettingID: String?
    @State private var redeemedIDs = Set<String>()
    @State private var resetMessage: String?

    var body: some View {
        let agents = core.agents ?? [.codex]
        let hasAntigravity = agents.contains(.antigravity)
        let current = usage[agent]
        let report = current?.report
        List {
            Section {
                hostPicker()
                Picker("服务", selection: $agent) {
                    ForEach(agents, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                    Text("API").tag(nil as ProjectAgent?)
                }.pickerStyle(.segmented)
                if let plan = report?.plan, agent != nil {
                    LabeledContent("订阅套餐", value: plan.capitalized)
                }
            }

            if report == nil && current?.notice == nil {
                ProgressView("正在读取用量…")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .listRowBackground(Color.clear)
            }
            if let notice = current?.notice {
                Section {
                    Text(notice)
                    Button("重新读取") { Task { [agent] in await load(agent) } }
                }
            }

            if let report, agent == nil, let api = report.api {
                OpenAIUsageSections(usage: api)
            } else if let report, agent != nil, report.api == nil {
                let windows = report.windows ?? []
                let groups = windows.reduce(into: [String]()) { names, window in
                    if !names.contains(window.group) { names.append(window.group) }
                }
                ForEach(groups, id: \.self) { group in
                    Section(group) {
                        ForEach(Array(windows.filter { $0.group == group }.enumerated()), id: \.offset) { _, window in
                            QuotaRow(window: window)
                        }
                    }
                }
                if agent == .codex, let current, let resets = report.resets {
                    resetSection(resets, usage: current)
                }
                if let credits = report.credits {
                    Section("额度") {
                        ForEach(Array(credits.enumerated()), id: \.offset) { _, credit in
                            LabeledContent(credits.count == 1 ? "剩余额度" : credit.group, value: credit.display)
                        }
                    }
                }
                if windows.isEmpty && report.credits == nil && report.resets == nil {
                    Section {
                        Text("该账户暂未提供额度明细。").foregroundStyle(.secondary)
                    }
                }
                Section {} footer: {
                    Text("更新于 \(date(report.updatedAt))")
                }
            }
        }
        .listSectionSpacing(18)
        .disabled(resettingID != nil)
        .alert("确认重置 Codex 用量限额？", isPresented: Binding(
            get: { resetChoice != nil }, set: { if !$0 { resetChoice = nil } }
        ), presenting: resetChoice) { choice in
            Button("取消", role: .cancel) {}
            Button("确认重置", role: .destructive) {
                Task { await redeem(choice) }
            }
        } message: { choice in
            Text("将使用「\(core.name)」上 Codex 账户的「\(choice.title)」。\n\n将消耗 1 次重置机会，使用后剩余 \(choice.count - 1) 次。此操作不可撤销。")
        }
        .alert("Codex 用量重置", isPresented: Binding(
            get: { resetMessage != nil }, set: { if !$0 { resetMessage = nil } }
        )) {
            Button("好") {}
        } message: {
            Text(resetMessage ?? "")
        }
        .onChange(of: agent) { resetChoice = nil }
        // Keep requests tied to the host, independent of the selected segment.
        .task { await load(.codex, ifNeeded: true) }
        .task { await load(nil, ifNeeded: true) }
        .task(id: hasAntigravity) {
            if hasAntigravity { await load(.antigravity, ifNeeded: true) }
        }
        .refreshable {
            if resettingID == nil && resetChoice == nil { await load(agent) }
        }
    }

    private func resetSection(_ resets: UsageReport.Resets, usage: ServiceUsage) -> some View {
        Section {
            LabeledContent("可用重置次数", value: resets.availableCount.formatted())
            ForEach(Array((resets.credits ?? []).enumerated()), id: \.offset) { _, credit in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(credit.name)
                        if let time = credit.expiresAt {
                            Text("于 \(date(time)) 到期").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if resets.canReset == true, resets.availableCount > 0,
                       let id = credit.id, !id.isEmpty {
                        if resettingID == id {
                            ProgressView().accessibilityLabel("正在重置")
                        } else if redeemedIDs.contains(id) {
                            Text("已使用").foregroundStyle(.secondary)
                        } else if !credit.expired {
                            Button("立即重置") {
                                resetChoice = ResetChoice(creditID: id, title: credit.name,
                                                          count: resets.availableCount, generation: usage.generation)
                            }
                            .buttonStyle(.bordered)
                            .disabled(usage.loading || usage.notice != nil)
                            .accessibilityLabel("使用 \(credit.name) 重置 Codex 用量")
                        }
                    }
                }
            }
        } header: {
            Text("用量限额重置")
        } footer: {
            if resets.availableCount > 0 {
                if resets.canReset == nil {
                    Text("更新这台电脑的 Orbit Core 后可在手机上重置。")
                } else if resets.canReset == false {
                    Text("重置需要管理设备或工作空间所有者身份，并已获准提问。")
                } else if !(resets.credits ?? []).contains(where: { $0.id != nil && !$0.expired }) {
                    Text("暂无可用的重置明细，请下拉刷新。")
                }
            }
        }
    }

    @MainActor private func redeem(_ choice: ResetChoice) async {
        guard resettingID == nil else { return }
        guard agent == .codex, let current = usage[.codex], current.generation == choice.generation,
              !current.loading, current.notice == nil, !redeemedIDs.contains(choice.creditID),
              let resets = current.report?.resets, resets.canReset == true, resets.availableCount == choice.count,
              resets.credits?.contains(where: { $0.id == choice.creditID && !$0.expired }) == true else {
            resetMessage = "额度信息已变化，未提交重置。请刷新后重新确认。"
            return
        }
        resettingID = choice.creditID
        defer { resettingID = nil }
        let message: String
        do {
            let result: ResetResult = try await core.request("v1/usage/codex/reset", [
                "confirmed": true, "creditId": choice.creditID,
                "availableCount": choice.count, "idempotencyKey": choice.key.uuidString
            ])
            switch result.outcome {
            case .reset, .alreadyRedeemed:
                redeemedIDs.insert(choice.creditID)
                message = "重置已完成。额度和剩余次数可能需要一点时间才会更新。"
            case .nothingToReset:
                message = "当前没有符合条件的限额，未消耗重置次数。"
            case .noCredit:
                message = "当前账户没有可用的重置次数。"
            }
        } catch let failure as OrbitFailure where (400...499).contains(failure.status) || failure.status == 503 {
            message = failure.localizedDescription
        } catch {
            message = "重置结果待确认，请核对额度和剩余次数，勿重复提交。"
        }
        resetMessage = message
        // A lost response may mean the credit was already consumed. Only re-read.
        await load(.codex)
    }

    private func date(_ seconds: Int64) -> String {
        compactDate(seconds)
    }

    @MainActor private func load(_ requested: ProjectAgent?, ifNeeded: Bool = false) async {
        let previous = usage[requested]
        guard !Task.isCancelled, previous?.loading != true, !ifNeeded || previous == nil else { return }
        var state = ServiceUsage(report: previous?.report)
        usage[requested] = state
        do {
            let info = try await core.refreshHost()
            try Task.checkCancellation()
            guard info["accountUsage"] == "1" else { throw OrbitFailure(message: "请更新这台电脑上的 Orbit Core 以查看额度。") }
            if requested == nil && info["apiUsage"] != "1" {
                throw OrbitFailure(message: "请更新这台电脑上的 Orbit Core 以查看 OpenAI API 用量。")
            }
            let provider = requested?.rawValue.lowercased() ?? "openai"
            let result: UsageReport = try await core.request("v1/usage/" + provider)
            if requested == nil && result.api == nil {
                throw OrbitFailure(message: "电脑未返回 OpenAI 用量报表。")
            }
            state.report = result
        } catch {
            if requested == nil || [401, 403].contains((error as? OrbitFailure)?.status ?? 0) { state.report = nil }
            state.notice = error.localizedDescription
        }
        state.loading = false
        usage[requested] = Task.isCancelled ? previous : state
    }
}

private struct QuotaRow: View {
    let window: UsageReport.Window

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(window.label).font(.body.weight(.medium))
            if let reset = window.resetsAt {
                TimelineView(.everyMinute) { context in
                    let remaining = TimeInterval(reset) - context.date.timeIntervalSince1970
                    VStack(alignment: .leading, spacing: 12) {
                        if remaining > 0 {
                            usage
                            let countdown = "\(timeLeft(remaining))后重置"
                            if let duration = window.duration {
                                let elapsed = max(0, 1 - remaining / duration)
                                meter("已过 \(Int(elapsed * 100))%", countdown, fraction: elapsed, color: .secondary.opacity(0.6), height: 4)
                            } else {
                                Text(countdown).font(.subheadline).foregroundStyle(.secondary)
                            }
                        } else {
                            Text("已到重置时间，下拉刷新额度").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                usage
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var usage: some View {
        if let percent = window.remainingPercent {
            let remaining = min(1, max(0, percent / 100))
            let format = FloatingPointFormatStyle<Double>.Percent().precision(.fractionLength(0...1))
            let barColor: Color = remaining <= 0.05 ? .red : (remaining <= 0.2 ? .orange : .blue)
            meter("已用 \((1 - remaining).formatted(format))", "剩余 \(remaining.formatted(format))",
                  fraction: 1 - remaining, color: barColor)
        }
        if let amount = window.remainingAmount {
            Text("剩余 \(amount.formatted())").font(.subheadline).foregroundStyle(.secondary)
        } else if window.remainingPercent == nil {
            Text("暂无额度数据").font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func meter(_ leading: String, _ trailing: String, fraction: Double, color: Color, height: CGFloat = 7) -> some View {
        VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(leading).fontWeight(.medium)
                Spacer(minLength: 8)
                Text(trailing).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
            }
            .font(.subheadline)
            .monospacedDigit()

            GeometryReader { geometry in
                color.opacity(0.2)
                    .overlay(alignment: .leading) {
                        color.frame(width: geometry.size.width * fraction)
                    }
                    .clipShape(Capsule())
            }
            .frame(height: height)
            .accessibilityHidden(true)
        }
    }

    private func timeLeft(_ seconds: TimeInterval) -> String {
        let minutes = Int(ceil(seconds / 60))
        let hours = minutes / 60
        if hours >= 24 {
            let days = "\(hours / 24) 天"
            return hours % 24 == 0 ? days : "\(days) \(hours % 24) 小时"
        }
        if hours > 0 {
            return minutes % 60 == 0 ? "\(hours) 小时" : "\(hours) 小时 \(minutes % 60) 分钟"
        }
        return seconds < 60 ? "不到 1 分钟" : "\(minutes) 分钟"
    }
}

#Preview("用量与重置进度") {
    let now = Int64(Date.now.timeIntervalSince1970)
    List {
        Section("Codex") {
            QuotaRow(window: .init(group: "Codex", label: "每周使用限额", remainingPercent: 49,
                                   remainingAmount: nil, resetsAt: now + 143 * 3600, windowDurationMins: nil))
            QuotaRow(window: .init(group: "Codex", label: "5 小时使用限额", remainingPercent: 72,
                                   remainingAmount: nil, resetsAt: now + 95 * 60, windowDurationMins: 300))
        }
        QuotaRow(window: .init(group: "Codex", label: "每周使用限额", remainingPercent: 0,
                               remainingAmount: nil, resetsAt: now - 60, windowDurationMins: 10080))
    }
}
