import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AluminumApp()
    app.setActivationPolicy(.regular)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
