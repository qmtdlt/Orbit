import SwiftUI

struct ChatPluginCatalog: Decodable {
    struct Plugin: Decodable, Identifiable {
        let id, name, title: String
        let description: String?
    }
    struct Skill: Decodable, Identifiable {
        let name: String
        let description: String?
        var id: String { name }
    }
    let plugins: [Plugin]?
    let skills: [Skill]?
    let pluginsUnavailable: Bool
}

struct ChatPluginsSheet: View {
    let load: () async throws -> ChatPluginCatalog
    let select: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var catalog: ChatPluginCatalog?
    @State private var query = ""
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            Group {
                if let catalog {
                    entries(catalog)
                } else if let error {
                    ContentUnavailableView {
                        Label("无法读取插件", systemImage: "exclamationmark.circle")
                    } description: { Text(error) } actions: { Button("重试") { attempt += 1 } }
                } else { ProgressView("正在读取电脑上的插件") }
            }
            .navigationTitle("插件").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .searchable(text: $query, prompt: "搜索插件或技能")
            .task(id: attempt) {
                error = nil
                catalog = nil
                do { catalog = try await load() }
                catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder private func entries(_ catalog: ChatPluginCatalog) -> some View {
        let plugins = (catalog.plugins ?? []).filter { matches([$0.name, $0.title, $0.description]) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let skills = (catalog.skills ?? []).filter { matches([$0.name, $0.description]) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if plugins.isEmpty && skills.isEmpty && !catalog.pluginsUnavailable {
            if query.isEmpty { ContentUnavailableView("当前会话没有可用的插件或技能", systemImage: "puzzlepiece.extension") }
            else { ContentUnavailableView.search(text: query) }
        } else {
            List {
                if catalog.pluginsUnavailable {
                    Button("暂时无法读取插件，点此重试") { attempt += 1 }
                }
                if !plugins.isEmpty {
                    Section("已启用的插件") {
                        ForEach(plugins) { plugin in
                            row(plugin.title, detail: plugin.description, reference: "[$\(plugin.name)](plugin://\(plugin.id))")
                        }
                    }
                }
                if !skills.isEmpty {
                    Section("当前会话的技能") {
                        ForEach(skills) { skill in row(skill.name, detail: skill.description, reference: "$" + skill.name) }
                    }
                }
            }
        }
    }

    private func matches(_ fields: [String?]) -> Bool {
        query.isEmpty || fields.contains { $0?.localizedCaseInsensitiveContains(query) == true }
    }

    private func row(_ title: String, detail: String?, reference: String) -> some View {
        Button {
            select(reference)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title).font(.headline)
                if let detail, !detail.isEmpty {
                    Text(verbatim: detail).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
