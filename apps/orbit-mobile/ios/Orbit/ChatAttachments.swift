import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct DraftFile: Codable {
    let name: String
    let data: Data
    var video: DraftVideo?
}

struct DraftAttachmentsView: View {
    @Binding var images: [DraftImage]
    @Binding var files: [DraftFile]
    let side: CGFloat

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(Array(images.enumerated()), id: \.offset) { index, image in
                    DraftImagePreview(image: image, side: side) {
                        if images.indices.contains(index) { images.remove(at: index) }
                    }
                }
                ForEach(Array(files.enumerated()), id: \.offset) { index, file in
                    HStack(spacing: 5) {
                        Image(systemName: file.video == nil ? "doc" : "film")
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: file.name).font(.subheadline).lineLimit(2)
                            Text(Int64(file.video?.size ?? file.data.count), format: .byteCount(style: .file))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Button {
                            if files.indices.contains(index) { files.remove(at: index) }
                        } label: {
                            Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain).accessibilityLabel("移除 \(file.name)")
                    }
                    .padding(.leading, 12).frame(maxWidth: 220, minHeight: 54)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            .padding(.horizontal, 7)
        }
        .frame(minHeight: images.isEmpty ? 58 : side)
        .scrollIndicators(.hidden)
        .padding(.top, 5)
    }
}

private enum PickedAttachment {
    case image(DraftImage)
    case file(DraftFile)

    static let byteLimit = 20 << 20

    static func read(_ url: URL, allowFiles: Bool) throws -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<Self, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { local in
            result = Result {
                let values = try local.resourceValues(forKeys: [.contentTypeKey, .isRegularFileKey, .fileSizeKey])
                if values.contentType?.conforms(to: .image) == true {
                    if !allowFiles { return .image(try DraftImage(contentsOf: local)) }
                    if let image = try? DraftImage(contentsOf: local) { return .image(image) }
                }
                guard allowFiles else { throw OrbitFailure(message: "这台电脑只支持图片附件。") }
                guard values.isRegularFile == true, (values.fileSize ?? 0) <= byteLimit else {
                    throw OrbitFailure(message: "请选择不超过 20 MiB 的单个文件。")
                }
                let handle = try FileHandle(forReadingFrom: local)
                defer { try? handle.close() }
                var data = Data()
                while let chunk = try handle.read(upToCount: 256 << 10), !chunk.isEmpty {
                    data.append(chunk)
                    guard data.count <= byteLimit else { throw OrbitFailure(message: "文件超过 20 MiB。") }
                }
                return .file(DraftFile(name: url.lastPathComponent, data: data))
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw OrbitFailure(message: "无法打开这个文件。") }
        return try result.get()
    }
}

struct AttachmentMenuLabel: View {
    let title, icon: String
    var checked = false

    init(_ title: String, icon: String, checked: Bool = false) {
        self.title = title
        self.icon = icon
        self.checked = checked
    }

    var body: some View {
        HStack(spacing: 15) {
            Image(systemName: icon)
                .font(.title3.weight(.medium))
                .frame(width: 40, height: 40)
                .background(.primary.opacity(0.055), in: Circle())
                .accessibilityHidden(true)
            Text(title)
            Spacer(minLength: 0)
            if checked { Image(systemName: "checkmark").accessibilityHidden(true) }
        }
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct ChatAttachmentPicker: View {
    let bounds: CGRect
    let size: CGSize
    let limit: Int
    let allowFiles: Bool
    let allowVideos: Bool
    @Binding var isOpen: Bool
    @Binding var images: [DraftImage]
    @Binding var files: [DraftFile]
    @Binding var notice: String?
    @Binding var loading: Bool
    let planMode: Bool?
    let canChangePlan: Bool
    let togglePlan: () -> Void
    let showClipboard: (() -> Void)?
    let choosePlugin: (() -> Void)?
    let pursueGoal: (() -> Void)?

    private enum Source { case camera, photos, files }
    @State private var source: Source?
    @State private var selection: [PhotosPickerItem] = []
    @State private var cameraDenied = false
    @State private var work: Task<Void, Never>?
    @Environment(\.openURL) private var openURL

    private var count: Int { images.count + files.count }
    private var canAdd: Bool { !loading && (limit == 1 || count < limit) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if isOpen {
                Color.black.opacity(0.08).ignoresSafeArea()
                    .contentShape(Rectangle()).onTapGesture { isOpen = false }
                    .accessibilityHidden(true)
                menu
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .photosPicker(isPresented: presenting(.photos), selection: $selection,
                      maxSelectionCount: max(1, limit - count), selectionBehavior: .ordered,
                      matching: allowVideos ? .any(of: [.images, .videos]) : .images,
                      preferredItemEncoding: allowVideos ? .current : .automatic)
        .onChange(of: selection) { _, picked in
            guard !picked.isEmpty else { return }
            selection = []
            importItems(picked) { photo in
                if photo.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }),
                   !photo.supportedContentTypes.contains(where: { $0.conforms(to: .livePhoto) }) {
                    guard allowVideos else { throw OrbitFailure(message: "当前电脑不支持发送视频。") }
                    guard let movie = try await photo.loadTransferable(type: PickedMovie.self) else {
                        throw OrbitFailure(message: "无法读取视频，请检查是否已从 iCloud 下载。")
                    }
                    return .file(movie.file)
                }
                guard let data = try await photo.loadTransferable(type: Data.self) else {
                    throw OrbitFailure(message: "无法读取所选照片。")
                }
                return try await Task.detached { .image(try DraftImage(data)) }.value
            }
        }
        .fileImporter(isPresented: presenting(.files), allowedContentTypes: allowFiles ? [.data] : [.image],
                      allowsMultipleSelection: limit > 1) { result in
            do {
                let urls = try result.get()
                importItems(urls) { url in
                    try await Task.detached { try PickedAttachment.read(url, allowFiles: allowFiles) }.value
                }
            } catch where (error as NSError).domain == NSCocoaErrorDomain && (error as NSError).code == NSUserCancelledError {
                return
            } catch { notice = error.localizedDescription }
        }
        .fullScreenCover(isPresented: presenting(.camera)) {
            ChatCamera { result in
                source = nil
                switch result {
                case .success(let photo):
                    importItems([photo]) { image in
                        try await Task.detached { .image(try DraftImage(capture: image)) }.value
                    }
                case .failure(let error): notice = error.localizedDescription
                case nil: break
                }
            }.ignoresSafeArea()
        }
        .alert("需要相机权限", isPresented: $cameraDenied) {
            Button("打开设置") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
            Button("取消", role: .cancel) {}
        } message: { Text("允许 Orbit 使用相机后，就可以在对话中拍照。") }
        .onDisappear { work?.cancel(); loading = false; isOpen = false }
    }

    private var menu: some View {
        let inset = max(8, bounds.minX)
        let bottom = max(0, min(size.height - 4, bounds.maxY - 42))
        let availableWidth = max(0, size.width - inset * 2)
        let gap: CGFloat = 12
        let screenshotWidth = min(RecentScreenshotButton.maximumSize.width, availableWidth * 0.27)
        let menuWidth = max(0, min(280, availableWidth - gap - screenshotWidth))

        return HStack(alignment: .bottom, spacing: gap) {
            ViewThatFits(in: .vertical) {
                rows.fixedSize(horizontal: false, vertical: true)
                ScrollView { rows }.scrollBounceBehavior(.basedOnSize)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(width: menuWidth)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.primary.opacity(0.14), lineWidth: 0.6) }
            .shadow(color: .black.opacity(0.15), radius: 15, y: 5)

            RecentScreenshotButton(select: addScreenshot) { message in
                isOpen = false
                notice = message
            }
            .frame(width: screenshotWidth)
            .disabled(!canAdd)
        }
        .padding(.leading, inset)
        .frame(height: bottom, alignment: .bottomLeading)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { isOpen = false }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                Button { openCamera() } label: { AttachmentMenuLabel("相机", icon: "camera") }
                Button { open(.photos) } label: {
                    AttachmentMenuLabel(allowVideos ? "照片和视频" : "照片", icon: "photo")
                }
                    .accessibilityIdentifier("从照片选择")
                Button { open(.files) } label: { AttachmentMenuLabel(allowFiles ? "文件" : "从文件选图", icon: "paperclip") }
                    .accessibilityHint(allowFiles ? "从文件 App 选择附件" : "从文件 App 选择图片")
                HStack(spacing: 10) {
                    PasteButton(supportedContentTypes: [.image]) { providers in
                        pasteImages(providers)
                    }
                    .accessibilityLabel("粘贴图片")
                    Text("仅图片").font(.caption).foregroundStyle(.secondary)
                }
                .frame(minHeight: 50)
            }
            .disabled(!canAdd)
            if let showClipboard {
                Button { isOpen = false; showClipboard() } label: {
                    AttachmentMenuLabel("共享剪贴板", icon: "square.on.square")
                }
            }
            if let choosePlugin {
                Button { isOpen = false; choosePlugin() } label: { AttachmentMenuLabel("插件", icon: "puzzlepiece.extension") }
            }
            if let planMode {
                Button { isOpen = false; togglePlan() } label: {
                    AttachmentMenuLabel("方案模式", icon: "list.bullet", checked: planMode)
                }
                .accessibilityValue(planMode ? "已开启" : "已关闭")
                .disabled(!canChangePlan)
            }
            if let pursueGoal {
                Button { isOpen = false; pursueGoal() } label: { AttachmentMenuLabel("追求目标", icon: "scope") }
            }
        }
        .font(.body).foregroundStyle(.primary).buttonStyle(.plain)
    }

    private func presenting(_ kind: Source) -> Binding<Bool> {
        Binding(get: { source == kind }, set: { visible in
            if visible { source = kind } else if source == kind { source = nil }
        })
    }

    private func open(_ kind: Source) {
        isOpen = false
        source = kind
    }

    private func openCamera() {
        isOpen = false
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .denied { cameraDenied = true; return }
        if status == .restricted { notice = "这台设备限制了相机使用。"; return }
        guard UIImagePickerController.isSourceTypeAvailable(.camera),
              UIImagePickerController.availableMediaTypes(for: .camera)?.contains(UTType.image.identifier) == true else {
            notice = "当前设备没有可用的相机。"; return
        }
        work?.cancel()
        work = Task {
            let allowed = status == .notDetermined ? await AVCaptureDevice.requestAccess(for: .video) : status == .authorized
            guard !Task.isCancelled else { return }
            if allowed { source = .camera }
            else { cameraDenied = true }
        }
    }

    private func pasteImages(_ providers: [NSItemProvider]) {
        isOpen = false
        guard !providers.isEmpty else { notice = "剪贴板里没有图片。"; return }
        importItems(limit == 1 ? Array(providers.prefix(1)) : providers) { provider in
            let type = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true } ?? UTType.image.identifier
            let data: Data = try await withCheckedThrowingContinuation { continuation in
                provider.loadDataRepresentation(forTypeIdentifier: type) { data, error in
                    if let data { continuation.resume(returning: data) }
                    else { continuation.resume(throwing: error ?? OrbitFailure(message: "无法读取剪贴板图片。")) }
                }
            }
            return try await Task.detached { .image(try DraftImage(data)) }.value
        }
    }

    private func addScreenshot(_ asset: PHAsset) {
        isOpen = false
        importItems([asset]) { asset in
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true
            let data: Data? = await withCheckedContinuation { continuation in
                PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, info in
                    guard info?[PHImageResultIsDegradedKey] as? Bool != true else { return }
                    continuation.resume(returning: data)
                }
            }
            guard let data else { throw OrbitFailure(message: "无法读取这张截图，请从照片中选择。") }
            return try await Task.detached { .image(try DraftImage(data)) }.value
        }
    }

    private func importItems<T>(_ items: [T], read: @escaping (T) async throws -> PickedAttachment) {
        guard !loading, !items.isEmpty else { return }
        loading = true
        notice = nil
        work = Task { @MainActor in
            defer { if !Task.isCancelled { loading = false } }
            var failed = 0
            for item in items {
                do {
                    try Task.checkCancellation()
                    guard limit == 1 || count < limit else {
                        notice = "每条消息最多 \(limit) 个附件。"; break
                    }
                    let attachment = try await read(item)
                    try Task.checkCancellation()
                    try append(attachment)
                } catch {
                    guard !Task.isCancelled else { return }
                    failed += 1
                    notice = items.count > 1 ? "有 \(failed) 个附件未添加。\(error.localizedDescription)" : error.localizedDescription
                }
            }
        }
    }

    private func append(_ attachment: PickedAttachment) throws {
        var total = limit == 1 ? 0 : images.reduce(0) { $0 + $1.data.count } + files.reduce(0) { $0 + $1.data.count }
        switch attachment {
        case .image(let image): total += image.data.count
        case .file(let file): total += file.data.count
        }
        guard total <= PickedAttachment.byteLimit else { throw OrbitFailure(message: "附件合计最多 20 MiB。") }
        if limit == 1 { images = []; files = [] }
        switch attachment {
        case .image(let image): images.append(image)
        case .file(let file): files.append(file)
        }
    }
}

private struct ChatCamera: UIViewControllerRepresentable {
    let finish: (Result<UIImage, Error>?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        camera.mediaTypes = [UTType.image.identifier]
        camera.cameraCaptureMode = .photo
        camera.delegate = context.coordinator
        return camera
    }

    func updateUIViewController(_ camera: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let finish: (Result<UIImage, Error>?) -> Void
        init(finish: @escaping (Result<UIImage, Error>?) -> Void) { self.finish = finish }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { finish(nil) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { finish(.success(image)) }
            else { finish(.failure(OrbitFailure(message: "相机没有返回照片，请重新拍摄。"))) }
        }
    }
}
