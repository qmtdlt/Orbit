import SwiftUI
import Photos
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

struct DraftImagePreview: View {
    let image: DraftImage
    let side: CGFloat
    let remove: () -> Void
    @State private var expanded = false

    var body: some View {
        if let preview = UIImage(data: image.jpeg) {
            ZStack(alignment: .topTrailing) {
                Button { expanded = true } label: {
                    Image(uiImage: preview)
                        .resizable().scaledToFill()
                        .frame(width: side, height: side)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("预览待发送图片")

                Button(action: remove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(.black.opacity(0.65), in: Circle())
                        .padding(5)
                        .frame(width: 44, height: 44, alignment: .topTrailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("移除图片")
            }
            .sheet(isPresented: $expanded) { ChatImageSheet(image: preview) }
        }
    }
}

struct ChatImagePicker: View {
    let limit: Int
    @Binding var images: [DraftImage]
    @Binding var notice: String?
    @Binding var loading: Bool
    @State private var selection: [PhotosPickerItem] = []
    @State private var showActions = false
    @State private var screenshot: PHAsset?

    var body: some View {
        Button { showActions = true } label: {
            Image(systemName: "plus").frame(width: 44, height: 44)
        }
        .accessibilityLabel("添加图片")
        .disabled(loading || (limit > 1 && images.count >= limit))
        .popover(isPresented: $showActions, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                RecentScreenshotButton { asset in
                    screenshot = asset
                    showActions = false
                }
                PhotosPicker(selection: $selection, maxSelectionCount: max(1, limit - images.count),
                             selectionBehavior: .ordered, matching: .images) {
                    Label("从照片选择", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                Button {
                    showActions = false
                    guard let data = UIPasteboard.general.image?.pngData() else {
                        notice = "剪贴板里没有图片。"; return
                    }
                    do { try append(DraftImage(data)); notice = nil } catch { notice = error.localizedDescription }
                } label: {
                    Label("粘贴图片", systemImage: "doc.on.clipboard")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
            }
            .font(.body)
            .buttonStyle(.plain)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .frame(minWidth: 180)
            .presentationCompactAdaptation(.popover)
        }
        .task(id: screenshot) {
            guard let screenshot else { return }
            loading = true
            defer { loading = false }
            do {
                let options = PHImageRequestOptions()
                options.isNetworkAccessAllowed = true
                let data: Data? = await withCheckedContinuation { continuation in
                    PHImageManager.default().requestImageDataAndOrientation(for: screenshot, options: options) { data, _, _, _ in
                        continuation.resume(returning: data)
                    }
                }
                try Task.checkCancellation()
                guard let data else { throw OrbitFailure(message: "无法读取这张截图，请从照片中选择。") }
                let image = try await Task.detached { try DraftImage(data) }.value
                try Task.checkCancellation()
                try append(image)
                notice = nil
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
            self.screenshot = nil
        }
        .task(id: selection) {
            guard !selection.isEmpty else { return }
            showActions = false
            loading = true
            defer { loading = false }
            var failed = 0
            for photo in selection {
                do {
                    try Task.checkCancellation()
                    guard let data = try await photo.loadTransferable(type: Data.self) else {
                        throw OrbitFailure(message: "无法读取所选照片。")
                    }
                    let item = try await Task.detached { try DraftImage(data) }.value
                    try Task.checkCancellation()
                    try append(item)
                } catch {
                    guard !Task.isCancelled else { return }
                    failed += 1
                    notice = "有 \(failed) 张未添加。\(error.localizedDescription)"
                }
            }
            if failed == 0 { notice = nil }
            selection = []
        }
    }

    private func append(_ picture: DraftImage) throws {
        if limit == 1 { images = [picture]; return }
        guard images.count < limit else { throw OrbitFailure(message: "每条消息最多 \(limit) 张图片。") }
        let total = images.reduce(picture.jpeg.count) { $0 + $1.jpeg.count }
        guard total <= 20 << 20 else { throw OrbitFailure(message: "图片合计最多 20 MiB。") }
        images.append(picture)
    }
}

private struct RecentScreenshotButton: View {
    let select: (PHAsset) -> Void
    @State private var preview: (asset: PHAsset, image: UIImage)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let preview {
                Button { select(preview.asset) } label: {
                    HStack(spacing: 12) {
                        Image(uiImage: preview.image)
                            .resizable().scaledToFit()
                            .frame(width: 54, height: 70)
                        Text("最近截图")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("添加最近截图")
                Divider()
            }
        }
        .task {
            var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            if status == .notDetermined {
                status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            }
            guard !Task.isCancelled, status == .authorized || status == .limited else { return }
            let now = Date()
            let fetch = PHFetchOptions()
            fetch.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate <= %@ AND (mediaSubtypes & %d) != 0",
                                          now.addingTimeInterval(-120) as NSDate, now as NSDate,
                                          PHAssetMediaSubtype.photoScreenshot.rawValue)
            fetch.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            fetch.fetchLimit = 1
            guard let asset = PHAsset.fetchAssets(with: .image, options: fetch).firstObject,
                  let date = asset.creationDate else { return }
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true
            let thumbnail: UIImage? = await withCheckedContinuation { continuation in
                PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 162, height: 210),
                                                      contentMode: .aspectFit, options: options) { image, _ in
                    continuation.resume(returning: image)
                }
            }
            let remaining = date.addingTimeInterval(120).timeIntervalSinceNow
            guard !Task.isCancelled, let thumbnail, remaining > 0 else { return }
            preview = (asset, thumbnail)
            try? await Task.sleep(for: .seconds(remaining))
            preview = nil
        }
    }
}

struct ConversationImage: View {
    let core: Connection
    let path: String
    var reference: String? = nil
    var thumbnailBounds = CGSize(width: 260, height: 200)
    var localJPEG: Data?
    @State private var image: UIImage?
    @State private var failed = false
    @State private var reload = 0
    @State private var expanded = false
    var body: some View {
        Group {
            if let image {
                let width = min(thumbnailBounds.width, thumbnailBounds.height * image.size.width / image.size.height)
                Button { expanded = true } label: {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: width)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }.accessibilityLabel("查看聊天图片")
            } else if failed {
                Button { reload += 1 } label: {
                    Label(reference.map { "重新载入 " + ($0 as NSString).lastPathComponent } ?? "重新载入图片",
                          systemImage: "arrow.clockwise")
                }
            } else { ProgressView("正在载入图片") }
        }
        .task(id: reload) {
            guard image == nil else { return }
            if let localJPEG, let preview = UIImage(data: localJPEG) {
                image = preview
                return
            }
            failed = false
            do {
                let data = try await core.fetch(path, reference.map { ["path": $0] }).0
                try Task.checkCancellation()
                image = UIImage(data: data)
                failed = image == nil
            } catch { failed = !Task.isCancelled }
        }
        .sheet(isPresented: $expanded) {
            if let image { ChatImageSheet(image: image) }
        }
    }
}

private struct ChatImageSheet: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZoomableChatImage(image: image)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
        }
    }
}

private struct ZoomableChatImage: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> ImageScrollView { ImageScrollView() }

    func updateUIView(_ view: ImageScrollView, context: Context) {
        if view.photo.image !== image {
            view.photo.image = image
            view.fittedSize = .zero
            view.setNeedsLayout()
        }
    }

    final class ImageScrollView: UIScrollView, UIScrollViewDelegate {
        let photo = UIImageView()
        var fittedSize: CGSize = .zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            delegate = self
            maximumZoomScale = 5
            contentInsetAdjustmentBehavior = .never
            showsHorizontalScrollIndicator = false
            showsVerticalScrollIndicator = false
            photo.isAccessibilityElement = true
            photo.accessibilityLabel = "图片预览"
            addSubview(photo)
            let tap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
            tap.numberOfTapsRequired = 2
            addGestureRecognizer(tap)
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let size = photo.image?.size, size.width > 0, size.height > 0,
                  bounds.width > 0, bounds.height > 0 else { return }
            if fittedSize != bounds.size {
                fittedSize = bounds.size
                setZoomScale(1, animated: false)
                let fit = min(bounds.width / size.width, bounds.height / size.height)
                photo.frame = CGRect(origin: .zero, size: CGSize(width: size.width * fit, height: size.height * fit))
                contentSize = photo.frame.size
            }
            let horizontal = max(0, (bounds.width - photo.frame.width) / 2)
            let vertical = max(0, (bounds.height - photo.frame.height) / 2)
            let insets = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
            if contentInset != insets { contentInset = insets }
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }

        @objc private func toggleZoom(_ tap: UITapGestureRecognizer) {
            if zoomScale > minimumZoomScale + 0.01 {
                setZoomScale(minimumZoomScale, animated: true)
            } else {
                let point = tap.location(in: photo)
                let size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
                zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                width: size.width, height: size.height), animated: true)
            }
        }
    }
}
