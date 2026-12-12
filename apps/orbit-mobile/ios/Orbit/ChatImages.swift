import SwiftUI
import Photos
import ImageIO
import UniformTypeIdentifiers

struct DraftImage: Codable {
    let data: Data
    private var originalMIME: String?
    var mimeType: String { originalMIME ?? "image/jpeg" }
    // Older pending sends use this key and contain only JPEGs.
    private enum CodingKeys: String, CodingKey { case data = "jpeg", originalMIME }

    // Queued images have already been prepared for delivery. Preserve their
    // exact bytes (and content IDs), even after several edits.
    init(queued data: Data) throws {
        guard data.count <= 8 << 20,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source),
              let mime = UTType(type as String)?.preferredMIMEType,
              ["image/jpeg", "image/png", "image/gif"].contains(mime),
              CGImageSourceGetCount(source) > 0 else {
            throw OrbitFailure(message: "无法读取排队消息中的图片。")
        }
        self.data = data
        originalMIME = mime
    }

    init(_ data: Data) throws {
        try self.init(source: CGImageSourceCreateWithData(data as CFData, nil))
    }

    init(contentsOf url: URL) throws {
        try self.init(source: CGImageSourceCreateWithURL(url as CFURL, nil))
    }

    private init(source: CGImageSource?) throws {
        guard let source,
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2400
              ] as CFDictionary) else { throw OrbitFailure(message: "无法读取图片，请选择另一张。") }
        try self.init(preview: UIImage(cgImage: thumbnail))
    }

    init(capture: UIImage) throws {
        let size = capture.size
        guard size.width > 0, size.height > 0 else { throw OrbitFailure(message: "相机没有返回照片。") }
        let scale = min(1, 2400 / max(size.width, size.height))
        let bounds = CGRect(origin: .zero, size: CGSize(width: max(1, (size.width * scale).rounded()),
                                                        height: max(1, (size.height * scale).rounded())))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let upright = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in capture.draw(in: bounds) }
        try self.init(preview: upright)
    }

    private init(preview: UIImage) throws {
        guard let encoded = preview.jpegData(compressionQuality: 0.84), encoded.count <= 8 << 20 else {
            throw OrbitFailure(message: "无法压缩这张图片，请选择另一张。")
        }
        data = encoded
    }
}

struct DraftImagePreview: View {
    let image: DraftImage
    let side: CGFloat
    let remove: () -> Void
    @State private var expanded = false

    var body: some View {
        if let preview = UIImage(data: image.data) {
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

struct RecentScreenshotButton: View {
    static let maximumSize = CGSize(width: 112, height: 240)
    let select: (PHAsset) -> Void
    let notice: (String) -> Void
    @Environment(\.displayScale) private var displayScale
    @State private var preview: (asset: PHAsset, image: UIImage?)?
    @State private var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var requested = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(spacing: 0) {
            if status == .notDetermined {
                Button { requested = true } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "camera.viewfinder").font(.title2)
                        Text("最近截图").font(.caption)
                    }
                    .frame(maxWidth: .infinity, minHeight: 76)
                    .background(.regularMaterial, in: shape)
                }
                .accessibilityLabel("添加最近截图")
            } else if let preview {
                if let image = preview.image {
                    Button { select(preview.asset) } label: {
                        Image(uiImage: image)
                            .resizable().scaledToFit()
                            .clipShape(shape)
                            .overlay { shape.strokeBorder(.primary.opacity(0.16), lineWidth: 1) }
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("添加最近截图")
                } else {
                    ProgressView().frame(width: 48, height: 48)
                        .background(.regularMaterial, in: shape)
                }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        .frame(maxHeight: Self.maximumSize.height, alignment: .bottom)
        .task(id: requested) {
            status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            if requested && status == .notDetermined {
                status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            }
            guard !Task.isCancelled else { return }
            guard status == .authorized || status == .limited else {
                if requested { notice("请在系统设置中允许 Orbit 读取最近截图。") }
                return
            }
            let now = Date()
            let fetch = PHFetchOptions()
            fetch.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate <= %@ AND (mediaSubtypes & %d) != 0",
                                          now.addingTimeInterval(-120) as NSDate, now as NSDate,
                                          PHAssetMediaSubtype.photoScreenshot.rawValue)
            fetch.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            fetch.fetchLimit = 1
            guard let asset = PHAsset.fetchAssets(with: .image, options: fetch).firstObject,
                  let date = asset.creationDate else {
                if requested { notice("最近两分钟没有可添加的截图。") }
                return
            }
            if requested { select(asset); return }
            preview = (asset, nil)
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true
            let targetSize = CGSize(width: Self.maximumSize.width * displayScale,
                                    height: Self.maximumSize.height * displayScale)
            let thumbnail: UIImage? = await withCheckedContinuation { continuation in
                PHImageManager.default().requestImage(for: asset, targetSize: targetSize,
                                                      contentMode: .aspectFit, options: options) { image, info in
                    guard info?[PHImageResultIsDegradedKey] as? Bool != true else { return }
                    continuation.resume(returning: image)
                }
            }
            let remaining = date.addingTimeInterval(120).timeIntervalSinceNow
            guard !Task.isCancelled else { return }
            guard let thumbnail, remaining > 0 else { preview = nil; return }
            preview = (asset, thumbnail)
            do {
                try await Task.sleep(for: .seconds(remaining))
            } catch { return }
            preview = nil
        }
    }
}

// A row may disappear during a keyboard resize. Keep the download alive across
// row lifetimes and share it with the queue thumbnail for this pairing.
@MainActor final class ChatImageStore {
    final class Asset: Sendable {
        let data: Data
        let thumbnail: UIImage
        let created = Date()
        init?(_ data: Data) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceShouldCacheImmediately: true,
                      kCGImageSourceThumbnailMaxPixelSize: 800
                  ] as CFDictionary) else { return nil }
            self.data = data
            thumbnail = UIImage(cgImage: cgImage)
        }
    }

    private let cache = NSCache<NSString, Asset>()
    private var loading = [String: Task<Asset?, Never>]()
    private var failures = [String: Date]()

    init() {
        cache.countLimit = 48
        cache.totalCostLimit = 40 << 20
    }

    func invalidate() {
        for task in loading.values { task.cancel() }
        loading.removeAll()
        failures.removeAll()
        cache.removeAllObjects()
    }

    func cached(path: String, reference: String?) -> Asset? {
        let key = path + "\n" + (reference ?? "")
        // Attachment paths include their content hash. Project files can change.
        guard let asset = cache.object(forKey: key as NSString),
              reference == nil || Date().timeIntervalSince(asset.created) < 10 else { return nil }
        return asset
    }

    func load(core: Connection, path: String, reference: String?, local: Data?, retry: Bool) async -> Asset? {
        let key = path + "\n" + (reference ?? "")
        if let asset = cached(path: path, reference: reference) { return asset }
        if let task = loading[key] { return await task.value }
        if !retry, local == nil, let until = failures[key], until > Date() { return nil }
        let task = Task<Asset?, Never> {
            let data: Data
            if let local { data = local }
            else {
                do { data = try await core.fetch(path, reference.map { ["path": $0] }).0 }
                catch { return nil }
            }
            guard !Task.isCancelled else { return nil }
            return await Task.detached(priority: .userInitiated) { Asset(data) }.value
        }
        loading[key] = task
        let asset = await task.value
        loading[key] = nil
        guard !task.isCancelled, core.isPaired else { return nil }
        if let asset, let pixels = asset.thumbnail.cgImage {
            failures[key] = nil
            cache.setObject(asset, forKey: key as NSString, cost: asset.data.count + pixels.bytesPerRow * pixels.height)
        } else {
            failures = failures.filter { $0.value > Date() }
            failures[key] = Date().addingTimeInterval(10)
        }
        return asset
    }
}

struct ConversationImage: View {
    let core: Connection
    let path: String
    var reference: String? = nil
    var thumbnailBounds = CGSize(width: 260, height: 200)
    var localData: Data?
    var compact = false
    @State private var loaded: (key: String, asset: ChatImageStore.Asset)?
    private var key: String { path + "\n" + (reference ?? "") }
    private var asset: ChatImageStore.Asset? {
        guard core.isPaired else { return nil }
        if loaded?.key == key { return loaded?.asset }
        return core.chatImages.cached(path: path, reference: reference)
    }
    @State private var failed = false
    @State private var reload = 0
    @State private var expanded = false
    @State private var visible = false

    var body: some View {
        if #available(iOS 18.0, *), !compact {
            thumbnail.onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        } else {
            thumbnail
        }
    }

    private var thumbnail: some View {
        ZStack {
            if let image = asset?.thumbnail {
                let width = min(thumbnailBounds.width, thumbnailBounds.height * image.size.width / image.size.height)
                Button { expanded = true } label: {
                    if compact {
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: 32, height: 32)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    } else {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: width)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }.accessibilityLabel("查看聊天图片")
            } else if failed {
                Button { reload += 1 } label: {
                    if compact { Image(systemName: "arrow.clockwise").accessibilityLabel("重新载入图片") }
                    else {
                        Label(reference.map { "重新载入 " + ($0 as NSString).lastPathComponent } ?? "重新载入图片",
                              systemImage: "arrow.clockwise")
                    }
                }
            } else if compact { ProgressView().controlSize(.small) }
            else { ProgressView("正在载入图片") }
        }
        // The loader, failure button and final thumbnail occupy the same row height.
        .frame(width: compact ? 32 : thumbnailBounds.width, height: compact ? 32 : thumbnailBounds.height,
               alignment: reference == nil ? .trailing : .leading)
        .task(id: "\(key)\n\(reload)\n\(visible)\n\(expanded)") {
            if #available(iOS 18.0, *), !compact, !visible {
                // Ignore visibility flicker while the keyboard is animating.
                guard !expanded else { return }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                loaded = nil
                return
            }
            guard !Task.isCancelled, core.isPaired else { return }
            failed = false
            if let hit = core.chatImages.cached(path: path, reference: reference) {
                loaded = (key, hit)
                return
            }
            if loaded?.key == key && (reference == nil || expanded) { return }
            let result = await core.chatImages.load(core: core, path: path, reference: reference,
                                                    local: localData, retry: reload > 0)
            guard !Task.isCancelled, core.isPaired else { return }
            loaded = result.map { (key, $0) }
            failed = result == nil
        }
        .sheet(isPresented: $expanded) {
            if let asset { ChatImageSheet(image: UIImage(data: asset.data) ?? asset.thumbnail) }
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
