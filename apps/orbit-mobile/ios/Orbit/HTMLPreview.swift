import SwiftUI
import WebKit

extension URL {
    var localReplyPath: String? {
        guard let parts = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return nil }
        let scheme = parts.scheme?.lowercased()
        var path = parts.path.replacingOccurrences(of: "\\", with: "/")
        if let drive = parts.scheme, drive.count == 1, path.hasPrefix("/") {
            path = drive + ":" + path
        } else if scheme != nil && scheme != "file" {
            return nil
        }
        guard parts.host == nil || parts.host == "" || (scheme == "file" && parts.host == "localhost"),
              !path.hasPrefix("//") else { return nil }
        if path.range(of: #"^/[A-Za-z]:/"#, options: .regularExpression) != nil { path.removeFirst() }
        path = path.replacingOccurrences(of: #":\d+(?::\d+)?$"#, with: "", options: .regularExpression)
        return path
    }
}

struct ProjectHTML: Identifiable {
    let path: String
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }

    init?(link: URL) {
        guard let path = link.localReplyPath, ["htm", "html"].contains((path as NSString).pathExtension.lowercased()) else { return nil }
        self.path = path
    }

    var previewURL: URL? {
        var parts = URLComponents()
        parts.scheme = "orbit-project-html"
        parts.host = "preview"
        parts.queryItems = [URLQueryItem(name: "path", value: path)]
        return parts.url
    }

    init?(previewURL: URL) {
        guard previewURL.scheme == "orbit-project-html", previewURL.host == "preview",
              let path = URLComponents(url: previewURL, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "path" })?.value
        else { return nil }
        self.path = path
    }
}

struct HTMLPreview: View {
    let core: Connection
    let projectID: String
    let file: ProjectHTML
    @Environment(\.dismiss) private var dismiss
    @State private var data: Data?
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            Group {
                if let data {
                    HTMLDocument(data: data)
                } else if let error {
                    ContentUnavailableView {
                        Label("无法预览", systemImage: "doc")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("重试") { attempt += 1 }
                    }
                } else {
                    ProgressView("正在从电脑读取文件")
                }
            }
            .navigationTitle(file.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
        }
        .presentationDragIndicator(.visible)
        .task(id: attempt) {
            error = nil
            do {
                let (bytes, _) = try await core.fetch("v1/projects/\(projectID)/html-preview", ["path": file.path])
                data = bytes
            } catch {
                if !Task.isCancelled {
                    self.error = !core.htmlPreview && (error as? OrbitFailure)?.status == 404
                        ? "请先更新电脑上的 Orbit Core，再打开 HTML 文件。"
                        : error.localizedDescription
                }
            }
        }
    }
}

private struct HTMLDocument: UIViewRepresentable {
    let data: Data
    // A virtual, offline origin. Only the native Connection handles paired requests.
    static let url = URL(string: "https://orbit-preview.invalid/index.html")!

    func makeCoordinator() -> Navigation { Navigation() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        let policy = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; media-src data: blob:; font-src data:; base-uri 'none'; form-action 'none'"
        let response = HTTPURLResponse(url: Self.url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/html; charset=utf-8", "Content-Security-Policy": policy])!
        view.loadSimulatedRequest(URLRequest(url: Self.url), response: response, responseData: data)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    final class Navigation: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let target = action.request.url?.absoluteString.components(separatedBy: "#").first
            decisionHandler(action.targetFrame?.isMainFrame == true && target == HTMLDocument.url.absoluteString ? .allow : .cancel)
        }
    }
}
