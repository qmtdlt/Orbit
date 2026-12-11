import SwiftUI
import PhotosUI
import ImageIO

struct DraftImage: Codable {
    let jpeg: Data
    init(_ data: Data) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2400
              ] as CFDictionary),
              let encoded = UIImage(cgImage: thumbnail).jpegData(compressionQuality: 0.84),
              encoded.count <= 8 << 20 else { throw OrbitFailure(message: "无法读取图片，请选择另一张。") }
        jpeg = encoded
    }
}

struct ChatImagePicker: View {
    @Binding var image: DraftImage?
    @Binding var notice: String?
    @Binding var loading: Bool
    @State private var selection: PhotosPickerItem?
    @State private var showPhotos = false
    var body: some View {
        Menu {
            Button("从照片选择", systemImage: "photo.on.rectangle") { showPhotos = true }
            Button("粘贴图片", systemImage: "doc.on.clipboard") {
                guard let data = UIPasteboard.general.image?.pngData() else {
                    notice = "剪贴板里没有图片。"; return
                }
                do { image = try DraftImage(data); notice = nil } catch { notice = error.localizedDescription }
            }
        } label: { Image(systemName: "plus").frame(width: 44, height: 44) }
        .accessibilityLabel("添加图片")
        .photosPicker(isPresented: $showPhotos, selection: $selection, matching: .images)
        .task(id: selection) {
            guard let selection else { return }
            loading = true
            defer { loading = false }
            do {
                guard let data = try await selection.loadTransferable(type: Data.self) else {
                    throw OrbitFailure(message: "无法读取所选照片。")
                }
                let item = try await Task.detached { try DraftImage(data) }.value
                try Task.checkCancellation()
                image = item
                notice = nil
            } catch { if !Task.isCancelled { notice = error.localizedDescription } }
            self.selection = nil
        }
    }
}

struct ConversationImage: View {
    let core: Connection
    let path: String
    @State private var image: UIImage?
    @State private var failed = false
    @State private var reload = 0
    @State private var expanded = false
    var body: some View {
        Group {
            if let image {
                Button { expanded = true } label: {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 260, maxHeight: 200)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }.accessibilityLabel("查看聊天图片")
            } else if failed {
                Button("重新载入图片") { reload += 1 }
            } else { ProgressView("正在载入图片") }
        }
        .task(id: reload) {
            guard image == nil else { return }
            failed = false
            do {
                let data = try await core.fetch(path).0
                image = UIImage(data: data)
                failed = image == nil
            } catch { failed = !Task.isCancelled }
        }
        .sheet(isPresented: $expanded) {
            NavigationStack {
                if let image { Image(uiImage: image).resizable().scaledToFit().toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { expanded = false } }
                } }
            }
        }
    }
}
