import AppKit
import WebKit

final class Smoke: NSObject, NSApplicationDelegate {
    var bridge: EditorBridge!
    var window: NSWindow!
    var messages: [[String: Any]] = []
    var started = false
    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 1040, height: 740), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        bridge = EditorBridge { [weak self] message in
            guard let self else { return }
            self.messages.append(message)
            if message["type"] as? String == "error" { self.die("JS: \(message)") }
            if message["type"] as? String == "ready", !self.started { self.started = true; Task { await self.runTests() } }
        }
        window.contentView = bridge.view
        window.orderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { self.die("timed out; \(self.messages.suffix(8))") }
    }
    func die(_ text: String) -> Never { fputs("FAIL: \(text)\n", stderr); exit(1) }
    func expect(_ condition: Bool, _ label: String) { if !condition { die(label) }; print("PASS: \(label)") }

    @MainActor func js(_ source: String) async -> Any? {
        do { return try await bridge.view.evaluateJavaScript(source) }
        catch { die("\(error.localizedDescription) | \(source)") }
    }
    @MainActor func check(_ expression: String, _ label: String) async { expect(await js(expression) as? Bool == true, label) }
    @MainActor func pause(_ ms: UInt64 = 150) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
    func send(_ type: String, _ data: [String: Any] = [:]) { var message = data; message["type"] = type; bridge.send(message) }
    func latest(_ token: String) -> String? { messages.last { $0["token"] as? String == token }?["text"] as? String }

    @MainActor func runTests() async {
        await check("typeof window.Aluminum.receive === 'function'", "local ES modules boot under CSP")
        _ = await js("""
        globalThis.violations=[];
        document.addEventListener('securitypolicyviolation', e => violations.push(e.effectiveDirective));
        const remote = document.createElement('img'); remote.src='https://example.com/forbidden.png'; document.body.append(remote);
        fetch('https://example.com/aluminum-test').catch(() => {}); true;
        """)
        await pause()
        await check("violations.includes('img-src') && violations.includes('connect-src')", "CSP blocks HTTPS images and fetch")
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let inside = root.appendingPathComponent("Fixtures/InVault/Notes/表示確認.md")
        let outside = root.appendingPathComponent("Fixtures/OutsideVault/表示確認.md")
        guard let original = try? String(contentsOf: inside, encoding: .utf8), let vault = LocalDocumentResources.vault(for: inside) else { die("fixture unavailable") }
        let short = "first\n\nsecond"
        bridge.register(id: "inside", url: inside, vault: vault)
        bridge.register(id: "outside", url: outside, vault: nil)
        send("settings", ["font":"LINE Seed JP_TTF","size":18,"minimap":true]);
        send("open", ["id":"inside","text":original,"source":false,"inVault":true,"large":false]);
        send("open", ["id":"outside","text":short,"source":true,"inVault":false,"large":true]);
        send("activate", ["id":"inside"]);
        await pause(400)
        await check("document.querySelectorAll('.cm-editor').length === 1", "one CodeMirror view")
        await check("!!document.querySelector('.cm-content table')", "table/property widgets")
        await check("!!document.querySelector('input[type=checkbox]')", "task widget")
        await check("!!document.querySelector('canvas')", "minimap enabled")
        // An app-generated link stays a DOM mark, not a navigating anchor.
        await check("!document.querySelector('a[href^=https]')", "no WebView external navigation anchors")
        _ = await js("document.querySelector('input[type=checkbox]').click(); true")
        await pause()
        send("requestText", ["id":"inside","token":"check"]); await pause()
        expect(latest("check")?.contains("- [x] 未完了") == true, "checkbox edits original Markdown")
        send("activate", ["id":"outside"]); await pause()
        await check("!document.querySelector('#large-notice').hidden && document.querySelector('#editor').classList.contains('source')", "large file notice and tab-specific source mode")
        send("activate", ["id":"inside"]); await pause()
        await check("document.querySelector('#large-notice').hidden && !document.querySelector('#editor').classList.contains('source')", "live mode restored on tab switch")
        send("command", ["name":"undo"]); await pause()
        send("requestText", ["id":"inside","token":"undo"]); await pause()
        expect(latest("undo") == original, "undo history retained across tabs")
        send("command", ["name":"redo"]); await pause()
        send("requestText", ["id":"inside","token":"redo"]); await pause()
        expect(latest("redo") == latest("check"), "redo retained across tabs")
        send("saved", ["id":"inside","text":latest("redo")!]); await pause()
        let change = messages.last { $0["type"] as? String == "changed" }
        expect(change?["dirty"] as? Bool == false, "saved baseline clears dirty state")
        send("settings", ["minimap":false]); await pause()
        await check("!document.querySelector('canvas')", "minimap disposes canvas on disable")
        send("command", ["name":"find"]); await pause()
        await check("!!document.querySelector('.cm-search')", "CodeMirror search panel")
        send("command", ["name":"replace"]); await pause()
        await check("document.activeElement?.name === 'replace'", "replace focuses replacement field")
        send("command", ["name":"closeSearch"]); await pause()
        _ = await js("document.querySelector('.cm-scroller').scrollTop = document.querySelector('.cm-scroller').scrollHeight; true"); await pause(400)
        _ = await js("document.querySelector('[data-al-local-image]')?.scrollIntoView({block:'center'}); true"); await pause(800)
        let imageState = await js("JSON.stringify({hidden:document.hidden,scroll:document.querySelector('.cm-scroller').scrollTop,images:[...document.querySelectorAll('[data-al-local-image]')].map(el=>[el.dataset.alImageStatus,el.getBoundingClientRect().y,el.querySelector('img')?.naturalWidth,el.title])})")
        await check("[...document.querySelectorAll('img')].some(x=> x.naturalWidth > 0 && x.naturalWidth <= 800)", "visible image delivered by ImageIO at at most 800 px: \(imageState ?? "?")")
        _ = await js("document.querySelector('.cm-scroller').scrollTop = 0; true"); await pause(350)
        await check("![...document.images].some(x=>x.naturalWidth > 0)", "image bitmap removed after scrolling away")
        // Check native vault precedence without modifying the fixture.
        let first = await withCheckedContinuation { c in LocalDocumentResources.resolve("Target", kind:"wiki", from:inside, vault:vault) { c.resume(returning:$0) } }
        let start = vault.appendingPathComponent("Start/リンク起点.md")
        let shortest = await withCheckedContinuation { c in LocalDocumentResources.resolve("Target", kind:"wiki", from:start, vault:vault) { c.resume(returning:$0) } }
        expect(first?.path == vault.appendingPathComponent("Notes/Target.md").path, "vault same-directory precedence")
        expect(shortest?.path == vault.appendingPathComponent("Target.md").path, "vault shortest path precedence")
        print("WebKit smoke tests passed")
        exit(0)
    }
}

@main struct Main {
    static func main() {
        let app = NSApplication.shared
        let smoke = Smoke()
        app.setActivationPolicy(.accessory)
        app.delegate = smoke
        app.run()
    }
}
