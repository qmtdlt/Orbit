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
    @State private var detent = PresentationDetent.large

    var body: some View {
        NavigationStack {
            searchableList
                .navigationTitle("插件")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭", systemImage: "xmark") { dismiss() }
                            .labelStyle(.iconOnly)
                            .tint(.primary)
                    }
                }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .task(id: attempt) {
            error = nil
            catalog = nil
            do { catalog = try await load() }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    @ViewBuilder private var searchableList: some View {
        if #available(iOS 26.0, *) {
            entries
                .searchable(text: $query, prompt: "搜索插件或技能")
                .toolbar { DefaultToolbarItem(kind: .search, placement: .bottomBar) }
        } else {
            entries.safeAreaInset(edge: .bottom, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").accessibilityHidden(true)
                    TextField("搜索插件或技能", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel("清除搜索")
                    }
                }
                .padding(.leading, 16).padding(.trailing, 4)
                .frame(minHeight: 48)
                .background(.regularMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(.quaternary) }
                .padding(.horizontal, 24).padding(.vertical, 8)
            }
        }
    }

    private var entries: some View {
        let plugins = (catalog?.plugins ?? []).filter { matches([$0.name, $0.title, $0.description]) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let skills = (catalog?.skills ?? []).filter { matches([$0.name, $0.description]) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return List {
            if catalog?.pluginsUnavailable == true {
                Button("暂时无法读取插件，点此重试") { attempt += 1 }
            }
            if !plugins.isEmpty {
                Section {
                    ForEach(plugins) { plugin in
                        PluginRow(title: plugin.title, pluginName: plugin.name, detail: plugin.description) {
                            insert("[$\(plugin.name)](plugin://\(plugin.id))")
                        }
                    }
                } header: {
                    Text("已添加").font(.headline).foregroundStyle(.primary)
                }
            }
            if !skills.isEmpty {
                Section {
                    ForEach(skills) { skill in
                        PluginRow(title: skill.name, pluginName: nil, detail: skill.description) {
                            insert("$" + skill.name)
                        }
                    }
                } header: {
                    Text("当前会话的技能").font(.headline).foregroundStyle(.primary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if let error {
                ContentUnavailableView {
                    Label("无法读取插件", systemImage: "exclamationmark.circle")
                } description: { Text(error) } actions: { Button("重试") { attempt += 1 } }
            } else if catalog == nil {
                ProgressView("正在读取电脑上的插件")
            } else if plugins.isEmpty && skills.isEmpty && (!query.isEmpty || catalog?.pluginsUnavailable == false) {
                if query.isEmpty {
                    ContentUnavailableView("当前会话没有可用的插件或技能", systemImage: "puzzlepiece.extension")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
    }

    private func matches(_ fields: [String?]) -> Bool {
        query.isEmpty || fields.contains { $0?.localizedCaseInsensitiveContains(query) == true }
    }

    private func insert(_ reference: String) {
        select(reference)
        dismiss()
    }
}

private struct PluginRow: View {
    let title: String
    let pluginName: String?
    let detail: String?
    let insert: () -> Void
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 24
    @State private var expanded = false

    var body: some View {
        let description = detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let textInset = iconSize + 12
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Button(action: insert) {
                    HStack(spacing: 12) {
                        icon
                        Text(verbatim: title).font(.body)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 10)
                    .padding(.trailing, description.isEmpty ? 20 : 0)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityHint("将引用插入草稿")
                if !description.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
                    } label: {
                        Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .frame(width: 52, height: 52)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(expanded ? "收起\(title)的说明" : "展开\(title)的说明")
                }
            }
            if expanded && !description.isEmpty {
                Text(verbatim: description)
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, textInset)
                    .padding(.trailing, 20).padding(.bottom, 14)
            }
        }
        .buttonStyle(.plain)
        .alignmentGuide(.listRowSeparatorLeading) { _ in textInset }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width - 20 }
        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 0))
    }

    private var icon: some View {
        let shape = RoundedRectangle(cornerRadius: iconSize / 4, style: .continuous)
        let image = pluginName.flatMap { !$0.contains("/") ? UIImage(named: "PluginIcons/" + $0) : nil }
        return Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .background(.white)
            } else {
                Image(systemName: symbol)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
            }
        }
        .frame(width: iconSize, height: iconSize)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.primary.opacity(image != nil ? 0.08 : 0.12), lineWidth: 0.5) }
        .accessibilityHidden(true)
    }

    private var symbol: String {
        guard let pluginName else { return "command" }
        if title == "Apple Music" { return "music.note" }
        switch pluginName {
        case "cloud-environment": return "cloud"
        case "computer-history": return "clock.arrow.circlepath"
        case "computer-use", "unified-computer-use": return "cursorarrow.click.2"
        case "pages": return "doc.on.doc"
        case "video-tool": return "film"
        default: return "puzzlepiece.extension"
        }
    }
}

#Preview("插件和技能") {
    ChatPluginsSheet(load: {
        ChatPluginCatalog(plugins: [
            .init(id: "browser@demo", name: "browser", title: "Browser", description: "Control the in-app browser"),
            .init(id: "github@demo", name: "github", title: "GitHub", description: "查看代码和拉取请求"),
            .init(id: "local@demo", name: "local", title: "本地插件", description: nil)
        ], skills: [.init(name: "review", description: "审查当前改动")], pluginsUnavailable: false)
    }, select: { _ in })
}

#Preview("插件暂不可用") {
    ChatPluginsSheet(load: {
        ChatPluginCatalog(plugins: nil, skills: [.init(name: "review", description: "审查当前改动")], pluginsUnavailable: true)
    }, select: { _ in })
}
