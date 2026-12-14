import CryptoKit
import SwiftUI

enum QueueAction: String {
    case sendNow, retry, remove, edit
    var command: String { self == .edit ? "remove" : rawValue }
}

struct QueuedMessage: Identifiable, Decodable {
    struct FileRef: Decodable { let name: String; let id: String?; var videoSize: Int? }
    let id, mode, text: String
    let image: String?
    var images: [String]?
    var files: [FileRef]?
    var imageIDs: [String] { images ?? image.map { [$0] } ?? [] }
    var failed: Bool?
    var sendNow: Bool?
    var settings: [String: String]?
    var settingsFailed: Bool?

    var summary: String {
        if !text.isEmpty { return text.split(whereSeparator: \.isNewline).joined(separator: " ") }
        if let first = files?.first { return first.name }
        return "\(imageIDs.count) 张图片"
    }
}

// Keep recently uploaded attachments handy. Eviction and reopening the chat
// both fall back to the session-scoped originals on Core.
final class QueuedAttachments {
    let images: [DraftImage]
    let files: [DraftFile]

    init(images: [DraftImage], files: [DraftFile]) {
        self.images = images
        self.files = files
    }

    var byteCount: Int {
        images.reduce(0) { $0 + $1.data.count } + files.reduce(0) { $0 + ($1.video?.size ?? $1.data.count) }
    }

    @MainActor static func load(_ item: QueuedMessage, core: Connection, base: String, lease: String) async throws -> QueuedAttachments {
        let refs = item.files ?? []
        if !refs.isEmpty, core.hostInfo["outboxFile"] != "1" {
            let host = try await core.refreshHost(force: true)
            guard host["outboxFile"] == "1" else {
                throw OrbitFailure(message: "请更新电脑端 Orbit Core 后再编辑带文件的消息。")
            }
        }
        var images: [DraftImage] = []
        var files: [DraftFile] = []
        var total = 0
        func check(_ data: Data, id: String?) throws {
            total += data.count
            guard total <= 20 << 20,
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == id else {
                throw OrbitFailure(message: "排队消息的附件不完整，请重试。")
            }
        }
        for id in item.imageIDs {
            let data = try await core.fetch(base + "images/" + id).0
            try check(data, id: id)
            images.append(try DraftImage(queued: data))
        }
        for (index, ref) in refs.enumerated() {
            if let size = ref.videoSize {
                let video = try await DraftVideo.download(core: core, base: base, lease: lease, message: item.id,
                                                          index: index, id: ref.id, size: size)
                files.append(DraftFile(name: ref.name, data: Data(), video: video))
                continue
            }
            let data = try await core.fetch(base + "outbox/file", ["lease": lease, "id": item.id, "index": index]).0
            try check(data, id: ref.id)
            files.append(DraftFile(name: ref.name, data: data))
        }
        return QueuedAttachments(images: images, files: files)
    }
}

struct ChatQueueView<Thumbnail: View>: View {
    let items: [QueuedMessage]
    let delivering: String?
    let editing: String?
    let canGuide: Bool
    let rowLimit: Int
    var attachedToComposer = true
    let thumbnail: (QueuedMessage, String) -> Thumbnail
    let select: (QueueAction, QueuedMessage) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var scaledHeight: CGFloat = 44
    private var rowHeight: CGFloat { max(44, scaledHeight) }

    var body: some View {
        let limit = typeSize.isAccessibilitySize ? 1 : rowLimit
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(items) { item in
                    row(item)
                        .frame(height: rowHeight)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("queue-row-\(item.id)")
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .defaultScrollAnchor(.bottom)
        .frame(height: CGFloat(min(items.count, limit)) * rowHeight)
        .font(.subheadline)
        .buttonStyle(.plain)
        .padding(.top, 3)
        .padding(.bottom, attachedToComposer ? 22 : 6)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.horizontal, 7)
        .padding(.bottom, attachedToComposer ? -22 : 4)
        .accessibilityIdentifier("chat-queue")
    }

    private func row(_ item: QueuedMessage) -> some View {
        let sending = delivering == item.id
        let failed = item.failed == true
        return HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: failed ? "exclamationmark.triangle" : "text.append")
                    .foregroundStyle(failed ? Color.orange : .secondary)
                    .accessibilityLabel(failed ? "投递未确认" : "排队中")
                if let first = item.imageIDs.first {
                    thumbnail(item, first)
                        .frame(width: 32, height: 32)
                        .overlay(alignment: .bottomTrailing) {
                            if item.imageIDs.count > 1, !item.text.isEmpty || item.files?.isEmpty == false {
                                Text("\(item.imageIDs.count)").font(.caption2.bold())
                                    .padding(.horizontal, 3).foregroundStyle(.white)
                                    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4))
                                    .allowsHitTesting(false)
                            }
                        }
                }
                if let files = item.files, !files.isEmpty {
                    Image(systemName: "paperclip")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(files.map(\.name).joined(separator: "，"))
                }
                if item.settingsFailed == true {
                    Text("设置未生效，请编辑重发").font(.caption).foregroundStyle(.orange)
                }
                Text(verbatim: item.summary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            HStack(spacing: 0) {
                if editing == item.id || sending {
                    ProgressView().controlSize(.small)
                        .frame(width: 44)
                        .accessibilityLabel(sending ? "正在投递" : "正在取回消息")
                } else if failed {
                    Button { select(.retry, item) } label: {
                        Text("重试").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                } else if item.mode == "steer" || item.sendNow == true {
                    Text("等待插队").font(.caption)
                } else if canGuide && item.settings == nil && !ChatSendMode.requiresIdle(item.text) {
                    Button { select(.sendNow, item) } label: {
                        HStack(spacing: 4) {
                            if !typeSize.isAccessibilitySize { Image(systemName: "arrow.turn.down.right") }
                            Text("引导")
                        }
                        .frame(minWidth: 56, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("引导")
                    .accessibilityHint("插队补充到当前任务")
                }
                Button(role: .destructive) { select(.remove, item) } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.red.opacity(0.85))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }.accessibilityLabel("删除排队消息")
                Button { select(.edit, item) } label: {
                    Image(systemName: "pencil").frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("编辑排队消息")
                 .accessibilityHint("从队列取回文字和附件，放入输入框")
            }
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(sending)
        }
    }
}

#Preview("排队消息") {
    ChatQueueView(items: [
        QueuedMessage(id: "1", mode: "queue", text: "先看看这两张图", image: nil, images: ["first", "second"], failed: false),
        QueuedMessage(id: "2", mode: "queue", text: "再检查输入框的布局", image: nil, failed: false),
        QueuedMessage(id: "3", mode: "queue", text: "请重试这条", image: nil, failed: true)
    ], delivering: nil, editing: nil, canGuide: true, rowLimit: 4,
    thumbnail: { _, _ in Image(systemName: "photo") }, select: { _, _ in })
    .padding()
}
