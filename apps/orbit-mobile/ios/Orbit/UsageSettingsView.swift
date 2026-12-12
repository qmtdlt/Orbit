import SwiftUI

private struct UsageReport: Decodable {
    struct Window: Decodable {
        let group, label: String
        let remainingPercent: Double?
        let remainingAmount, resetsAt: Int64?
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
        struct Credit: Decodable { let title: String; let expiresAt: Int64? }
        let availableCount: Int
        let credits: [Credit]?
    }
    let plan: String?
    let windows: [Window]?
    let resets: Resets?
    let credits: [Credit]?
    let updatedAt: Int64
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
                            quotaRow(window)
                        }
                    }
                }
                if let resets = report.resets {
                    Section("用量限额重置") {
                        LabeledContent("可用重置次数", value: resets.availableCount.formatted())
                        ForEach(Array((resets.credits ?? []).enumerated()), id: \.offset) { _, credit in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(credit.title.isEmpty ? "限额重置" : credit.title)
                                if let time = credit.expiresAt { Text("于 \(date(time)) 到期").font(.footnote).foregroundStyle(.secondary) }
                            }
                        }
                    }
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
        .task(id: agent) {
            report = nil
            await load()
        }
        .refreshable { await load() }
    }

    private func date(_ seconds: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(date: .abbreviated, time: .shortened)
    }

    private func quotaRow(_ window: UsageReport.Window) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent(window.label) {
                if let percent = window.remainingPercent {
                    Text("剩余 \((percent / 100).formatted(.percent.precision(.fractionLength(0...1))))")
                } else if let amount = window.remainingAmount {
                    Text("剩余 \(amount.formatted())")
                } else { Text("暂无数据") }
            }
            if let percent = window.remainingPercent {
                ProgressView(value: percent, total: 100).tint(percent == 0 ? .orange : .accentColor)
                if let amount = window.remainingAmount { Text("剩余 \(amount.formatted())").font(.footnote) }
            }
            if let reset = window.resetsAt {
                Text("于 \(date(reset)) 重置").font(.footnote).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 4)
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
