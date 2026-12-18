import AppKit
import ImageIO
import UniformTypeIdentifiers
import WebKit

final class LocalDocumentResources {
    private struct Index {
        var byName: [String: [URL]] = [:]
        var byPath: [String: URL] = [:]
    }
    private static let queue = DispatchQueue(label: "local.aluminum.vault", qos: .utility)
    private static var indexes: [URL: Index] = [:] // queue only
    static let noteExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "mdwn", "mdtxt", "mdtext"]
    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "jpe", "gif", "webp", "avif", "heic", "heif", "tif", "tiff", "bmp", "ico", "svg"]

    static func vault(for url: URL) -> URL? {
        var directory = url.resolvingSymlinksInPath().deletingLastPathComponent()
        while true {
            var isDirectory = ObjCBool(false)
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent(".obsidian").path, isDirectory: &isDirectory), isDirectory.boolValue { return directory }
            let parent = directory.deletingLastPathComponent()
            if directory.path == "/" || parent.path == directory.path { return nil }
            directory = parent
        }
    }

    private static func folded(_ text: String) -> String { text.precomposedStringWithCanonicalMapping.lowercased() }
    private static func relativePath(_ url: URL, in vault: URL) -> String { String(url.path.dropFirst(vault.path.count + 1)) }
    private static func index(_ vault: URL) -> Index {
        if let found = indexes[vault] { return found }
        var index = Index()
        if let entries = FileManager.default.enumerator(at: vault, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            for case let url as URL in entries {
                let ext = url.pathExtension.lowercased()
                guard noteExtensions.contains(ext) || imageExtensions.contains(ext),
                      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                let path = folded(relativePath(url, in: vault))
                index.byPath[path] = url
                index.byName[folded(url.lastPathComponent), default: []].append(url)
                if noteExtensions.contains(ext) { index.byName[folded(url.deletingPathExtension().lastPathComponent), default: []].append(url) }
            }
        }
        indexes[vault] = index
        return index
    }
    static func prime(_ vault: URL) { queue.async { _ = index(vault) } }

    static func resolve(_ target: String, kind: String, from url: URL, vault: URL?, completion: @escaping (URL?) -> Void) {
        lookup(target, kind: kind, from: url, vault: vault, image: false, completion: completion)
    }

    static func lookup(_ target: String, kind: String, from url: URL, vault: URL?, image: Bool, completion: @escaping (URL?) -> Void) {
        queue.async {
            let result = candidate(target, kind: kind, from: url, vault: vault, image: image)
            DispatchQueue.main.async { completion(result) }
        }
    }

    private static func candidate(_ raw: String, kind: String, from url: URL, vault: URL?, image: Bool) -> URL? {
        let extensions = image ? imageExtensions : noteExtensions
        func allowed(_ url: URL) -> URL? {
            guard extensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey]), values.isRegularFile == true else { return nil }
            return url
        }
        let stripped = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let head = stripped.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let path = head.removingPercentEncoding ?? head
        guard !path.isEmpty, !path.contains("\0"), !path.hasPrefix("/"), !path.hasPrefix("~"), URLComponents(string: path)?.scheme == nil else { return nil }
        if kind == "markdown" {
            return allowed(url.deletingLastPathComponent().appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath())
        }
        guard kind == "wiki", let vault else { return nil }
        let clean = path.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let key = folded(clean)
        let data = index(vault)
        if clean.contains("/") {
            if let exact = data.byPath[key].flatMap(allowed) { return exact }
            if !image {
                for ext in noteExtensions.sorted() { if let exact = data.byPath[key + "." + ext].flatMap(allowed) { return exact } }
            }
            // A vault-relative path may also be explicitly relative to the current note.
            let relative = url.deletingLastPathComponent().appendingPathComponent(clean).standardizedFileURL
            if relative.path.hasPrefix(vault.path + "/") {
                let relKey = folded(relativePath(relative, in: vault))
                if let exact = data.byPath[relKey].flatMap(allowed) { return exact }
                if !image {
                    for ext in noteExtensions.sorted() { if let exact = data.byPath[relKey + "." + ext].flatMap(allowed) { return exact } }
                }
            }
            return nil
        }
        let folder = url.resolvingSymlinksInPath().deletingLastPathComponent()
        return data.byName[key]?.compactMap(allowed).min { a, b in
            let aNear = a.deletingLastPathComponent() == folder, bNear = b.deletingLastPathComponent() == folder
            if aNear != bNear { return aNear }
            let ap = relativePath(a, in: vault), bp = relativePath(b, in: vault)
            return ap.count != bp.count ? ap.count < bp.count : ap < bp
        }
    }
}

private final class LocalWebResources: NSObject, WKURLSchemeHandler {
    struct Document { var url: URL?; var vault: URL? }
    var documents: [String: Document] = [:]
    private let folder: URL
    private var tasks: [ObjectIdentifier: WKURLSchemeTask] = [:]
    private let worker = DispatchQueue(label: "local.aluminum.thumbnail", qos: .userInitiated)
    private let assetTypes = ["html": "text/html; charset=utf-8", "js": "text/javascript; charset=utf-8", "css": "text/css; charset=utf-8"]

    init(folder: URL) { self.folder = folder }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, task.request.httpMethod == "GET" else { task.didFailWithError(URLError(.unsupportedURL)); return }
        let key = ObjectIdentifier(task as AnyObject)
        tasks[key] = task
        switch (url.scheme, url.host) {
        case ("aluminum", "app"):
            let components = url.path.split(separator: "/")
            guard !components.isEmpty, components.allSatisfy({ $0 != "." && $0 != ".." && $0.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.").contains($0) } }),
                  let mime = assetTypes[url.pathExtension], (url.pathExtension != "html" || url.path == "/index.html"),
                  let data = try? Data(contentsOf: folder.appendingPathComponent(components.joined(separator: "/")), options: .mappedIfSafe) else { finish(key, status: 404); return }
            finish(key, data: data, mime: mime)
        case ("aluminum-image", "image"):
            let id = String(url.path.dropFirst())
            guard let document = documents[id], let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let kind = parts.queryItems?.first(where: { $0.name == "kind" })?.value,
                  let target = parts.queryItems?.first(where: { $0.name == "target" })?.value,
                  ["markdown", "wiki"].contains(kind) else { finish(key, status: 404); return }
            guard let from = document.url else { finish(key, status: 404); return }
            LocalDocumentResources.lookup(target, kind: kind, from: from, vault: document.vault, image: true) { [weak self] image in
                guard let self, self.tasks[key] != nil else { return }
                guard let image else { self.finish(key, status: 404); return }
                self.worker.async {
                    let output = Self.thumbnail(image)
                    DispatchQueue.main.async { [weak self] in
                        guard let output else { self?.finish(key, status: 404); return }
                        self?.finish(key, data: output.data, mime: output.mime, noStore: true)
                    }
                }
            }
        default: finish(key, status: 404)
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { tasks.removeValue(forKey: ObjectIdentifier(task as AnyObject)) }

    private func finish(_ key: ObjectIdentifier, data: Data = Data(), mime: String = "text/plain", status: Int = 200, noStore: Bool = false) {
        guard let task = tasks.removeValue(forKey: key), let url = task.request.url else { return }
        let headers = ["Content-Type": mime, "Content-Length": String(data.count), "Access-Control-Allow-Origin": "*", "Cache-Control": noStore ? "no-store" : "max-age=3600"]
        if let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) {
            task.didReceive(response)
            if !data.isEmpty { task.didReceive(data) }
            task.didFinish()
        } else { task.didFailWithError(URLError(.badServerResponse)) }
    }

    private static func thumbnail(_ url: URL) -> (data: Data, mime: String)? {
        autoreleasepool {
            let opts = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(url as CFURL, opts),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 800,
                    kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary) else { return nil }
            let hasAlpha = [.first, .last, .premultipliedFirst, .premultipliedLast].contains(image.alphaInfo)
            let type = hasAlpha ? UTType.png : .jpeg
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dest, image, hasAlpha ? nil : [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { return nil }
            return (data as Data, hasAlpha ? "image/png" : "image/jpeg")
        }
    }
}

final class EditorBridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    let view: WKWebView
    private let resources: LocalWebResources
    private let onMessage: ([String: Any]) -> Void

    init(onMessage: @escaping ([String: Any]) -> Void) {
        self.onMessage = onMessage
        resources = LocalWebResources(folder: Bundle.main.resourceURL!.appendingPathComponent("Web", isDirectory: true))
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(resources, forURLScheme: "aluminum")
        config.setURLSchemeHandler(resources, forURLScheme: "aluminum-image")
        config.preferences.isElementFullscreenEnabled = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        view = WKWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(WeakMessageHandler(self), name: "aluminum")
        view.navigationDelegate = self
        view.uiDelegate = self
        #if DEBUG
        if #available(macOS 13.3, *) { view.isInspectable = true }
        #endif
        view.load(URLRequest(url: URL(string: "aluminum://app/index.html")!))
    }

    func register(id: String, url: URL?, vault: URL?) { resources.documents[id] = .init(url: url, vault: vault) }
    func unregister(id: String) { resources.documents[id] = nil }

    func send(_ payload: [String: Any]) {
        // JSON is passed as data to a fixed entry point, never interpolated as a JS expression.
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let jsonLiteral = try? JSONSerialization.data(withJSONObject: [String(decoding: data, as: UTF8.self)]),
              let string = String(data: jsonLiteral, encoding: .utf8) else { return }
        view.evaluateJavaScript("window.Aluminum.receive(JSON.parse(\(string)[0]))") { _, error in
            if let error { NSLog("Aluminum Web bridge: %@", error.localizedDescription) }
        }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.scheme == "aluminum", let data = message.body as? [String: Any] else { return }
        onMessage(data)
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.targetFrame?.isMainFrame == true && action.request.url?.absoluteString == "aluminum://app/index.html" ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { NSLog("Aluminum page: %@", error.localizedDescription) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onMessage(["type": "error", "text": "エディタのプロセスが終了しました。"]); }
}

private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var bridge: EditorBridge?
    init(_ bridge: EditorBridge) { self.bridge = bridge }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) { bridge?.userContentController(controller, didReceive: message) }
}
