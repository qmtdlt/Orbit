import SwiftUI

private struct HostFolder: Decodable {
    let name, path: String
}

private struct FolderListing: Decodable {
    let path: String
    let parent: String?
    let showDrives: Bool?
    let folders: [HostFolder]
}

struct ProjectFolderPicker: View {
    let core: Connection
    let agent: ProjectAgent
    let recentPath: String?
    let onAdd: (Project) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var page: FolderListing?
    @State private var loading = false
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    Section {
                        Text(error).foregroundStyle(.red)
                        if page == nil {
                            Button("重试") { Task { await browse() } }
                        }
                    }
                }
                if let page {
                    Section {
                        if let parent = page.parent {
                            Button("上一级", systemImage: "arrow.up") { Task { await browse(["path": parent]) } }
                        } else if page.showDrives == true {
                            Button("所有驱动器", systemImage: "internaldrive") { Task { await browse(["drives": true]) } }
                        }
                        ForEach(page.folders, id: \.path) { folder in
                            Button {
                                Task { await browse(["path": folder.path]) }
                            } label: {
                                HStack {
                                    Label(folder.name, systemImage: "folder")
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        if page.folders.isEmpty { Text("没有子文件夹").foregroundStyle(.secondary) }
                    } header: {
                        Text(page.path.isEmpty ? core.name : page.path).textCase(nil)
                    }
                }
            }
            .disabled(loading || saving)
            .overlay { if loading || saving { ProgressView().padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
            .safeAreaInset(edge: .bottom) {
                if let page, !page.path.isEmpty {
                    Button { Task { await add(page.path) } } label: {
                        Text("添加此文件夹")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 38)
                    }
                    .buttonStyle(OrbitProminentButtonStyle())
                    .buttonBorderShape(.roundedRectangle(radius: 14))
                    .disabled(loading || saving)
                    .padding()
                    .background(.bar)
                }
            }
            .navigationTitle("\(core.name) 上的文件夹")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(saving)
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .task { await browse() }
    }

    private func browse(_ fields: [String: Any]? = nil) async {
        guard !loading, !saving else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            if fields == nil {
                let info = try await core.refreshHost(force: true)
                guard info["addProject"] == "1" else { throw OrbitFailure(message: "请先更新这台电脑上的 Orbit Core，再添加项目。") }
            }
            page = try await core.request("v1/folders", fields ?? ["near": recentPath ?? ""])
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func add(_ path: String) async {
        guard !loading, !saving else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            let project: Project = try await core.request("v1/projects", ["agent": agent.rawValue, "path": path])
            await core.rememberProject(project)
            onAdd(project)
            dismiss()
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}
