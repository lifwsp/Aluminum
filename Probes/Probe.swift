import AppKit
import WebKit

final class Probe: NSObject, NSApplicationDelegate, WKScriptMessageHandler {
    var window: NSWindow!
    var web: WKWebView!
    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1100, height: 760), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Aluminum preflight"
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(self, name: "result")
        web = WKWebView(frame: .zero, configuration: config)
        window.contentView = web
        window.orderFront(nil)
        let folder = Bundle.main.resourceURL!
        web.loadFileURL(folder.appendingPathComponent("probe.html"), allowingReadAccessTo: folder)
    }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if let text = message.body as? String { print(text); fflush(stdout) }
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = Probe()
app.delegate = delegate
app.run()
