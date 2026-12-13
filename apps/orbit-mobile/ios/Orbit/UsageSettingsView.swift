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
    let plan: String?
    let windows: [Window]?
    let resets: Resets?
    let credits: [Credit]?
    let updatedAt: Int64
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
    let core: Connection
    @ViewBuilder let hostPicker: () -> HostPicker
    @State private var agent = ProjectAgent.codex
    @State private var report: UsageReport?
    @State private var notice: String?
    @State private var loading = true
    @State private var generation = UUID()
    @State private var resetChoice: ResetChoice?
    @State private var resettingID: String?
    @State private var redeemedIDs = Set<String>()
    @State private var resetMessage: String?

    var body: some View {
        List {
            Section {
                hostPicker()
                let agents = core.agents ?? [.codex]
                if agents.count > 1 {
                    Picker("服务", selection: $agent) {
                        ForEach(agents, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                } else {
                    LabeledContent("服务", value: agent.rawValue)
                }
                if let plan = report?.plan { LabeledContent("订阅套餐", value: plan.capitalized) }
            }

            if loading && report == nil { ProgressView("正在读取额度…") }
            if let notice { Section { Text(notice); Button("重新读取") { Task { await load() } } } }

            if let report {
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
                if agent == .codex, let resets = report.resets {
                    resetSection(resets)
                }
                if let credits = report.credits {
                    Section("额度") {
                        ForEach(Array(credits.enumerated()), id: \.offset) { _, credit in
                            LabeledContent(credits.count == 1 ? "剩余额度" : credit.group, value: credit.display)
                        }
                    }
                }
                if windows.isEmpty && report.credits == nil && report.resets == nil {
                    Text("该账户暂未提供额度明细。")
                }
                Text("更新于 \(date(report.updatedAt))").font(.footnote).foregroundStyle(.secondary)
            }
        }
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
        .task(id: agent) {
            resetChoice = nil
            report = nil
            await load()
        }
        .refreshable {
            if resettingID == nil && resetChoice == nil { await load() }
        }
    }

    private func resetSection(_ resets: UsageReport.Resets) -> some View {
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
                                                          count: resets.availableCount, generation: generation)
                            }
                            .buttonStyle(.bordered)
                            .disabled(loading || notice != nil)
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
        guard agent == .codex, generation == choice.generation,
              !loading, notice == nil, !redeemedIDs.contains(choice.creditID),
              let resets = report?.resets, resets.canReset == true, resets.availableCount == choice.count,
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
        await load()
    }

    private func date(_ seconds: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(date: .abbreviated, time: .shortened)
    }

    @MainActor private func load() async {
        let token = UUID()
        let requested = agent
        generation = token
        loading = true
        notice = nil
        defer { if generation == token { loading = false } }
        do {
            let info = try await core.refreshHost()
            guard info["accountUsage"] == "1" else { throw OrbitFailure(message: "请更新这台电脑上的 Orbit Core 以查看额度。") }
            let result: UsageReport = try await core.request("v1/usage/" + requested.rawValue.lowercased())
            if !Task.isCancelled && generation == token && agent == requested { report = result }
        } catch {
            if !Task.isCancelled && generation == token && agent == requested {
                if let failure = error as? OrbitFailure, [401, 403].contains(failure.status) { report = nil }
                notice = error.localizedDescription
            }
        }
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
                                meter("已过 \(Int(elapsed * 100))%", countdown, fraction: elapsed, color: .teal)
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
            meter("已用 \((1 - remaining).formatted(format))", "剩余 \(remaining.formatted(format))",
                  fraction: 1 - remaining, color: remaining == 0 ? .orange : .blue)
        }
        if let amount = window.remainingAmount {
            Text("剩余 \(amount.formatted())").font(.subheadline).foregroundStyle(.secondary)
        } else if window.remainingPercent == nil {
            Text("暂无额度数据").font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func meter(_ leading: String, _ trailing: String, fraction: Double, color: Color) -> some View {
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
            .frame(height: 7)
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
