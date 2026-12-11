import SwiftUI

private enum HostPlatform {
    case windows, mac, linux, unknown

    init(_ os: String?) {
        switch os {
        case "windows": self = .windows
        case "darwin", "macos": self = .mac
        case "linux": self = .linux
        default: self = .unknown
        }
    }

    var icon: (symbol: String, color: Color, label: String) {
        switch self {
        case .windows: ("square.grid.2x2.fill", .cyan, "Windows")
        case .mac: ("apple.logo", .indigo, "macOS")
        case .linux: ("terminal.fill", .orange, "Linux")
        case .unknown: ("desktopcomputer", .secondary, "电脑")
        }
    }
}

struct DevicesView: View {
    let store: DeviceStore
    let add: () -> Void
    @ScaledMetric(relativeTo: .body) private var cardHeight: CGFloat = 112
    @State private var removing: Connection?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            if let notice = store.notice {
                Text(notice).font(.callout).foregroundStyle(.secondary).padding(.horizontal)
            }
            if !store.loaded {
                Button("重新读取设备") { store.restore() }.padding()
            } else if store.devices.isEmpty {
                ContentUnavailableView {
                    Label("还没有设备", systemImage: "desktopcomputer")
                } description: {
                    Text("添加电脑后，在这里查看它的项目和对话。")
                } actions: {
                    Button("添加第一台设备", action: add).buttonStyle(.borderedProminent)
                }
                .padding(.top, 64)
            } else {
                let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: typeSize.isAccessibilitySize ? 1 : 2)
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(store.devices) { core in
                        let icon = HostPlatform(core.record.os).icon
                        NavigationLink(value: core.id) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(core.name).font(.headline).lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Spacer(minLength: 0)
                                Image(systemName: icon.symbol)
                                    .font(.system(size: 25, weight: .semibold))
                                    .foregroundStyle(icon.color)
                            }
                            .padding(18)
                            .frame(height: cardHeight, alignment: .leading)
                            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
                            .contentShape(.rect(cornerRadius: 22))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(core.name)，\(icon.label)")
                        .accessibilityIdentifier("device-card")
                        .contextMenu {
                            Button("断开这台电脑", systemImage: "link.badge.minus", role: .destructive) { removing = core }
                        }
                        .task {
                            if core.record.os == nil || core.record.name == nil { _ = try? await core.refreshHost() }
                        }
                    }
                }.padding(.horizontal, 20).padding(.vertical, 8)
            }
        }
        .navigationTitle("设备管理")
        .toolbar {
            Button(action: add) { Label("添加设备", systemImage: "plus") }
                .disabled(!store.loaded).accessibilityIdentifier("add-device")
        }
        .confirmationDialog("断开后需要重新配对", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { device in
            Button("断开连接", role: .destructive) { store.remove(device) }
        } message: { device in Text(device.name) }
    }
}
