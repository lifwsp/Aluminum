import AppKit
import UniformTypeIdentifiers

let urls = Array(CommandLine.arguments.dropFirst()).map { URL(fileURLWithPath: $0) }
guard urls.count == 1 || urls.count == 2 else {
    print("usage: swift Scripts/markdown-default.swift <app bundle> [test document]")
    exit(2)
}
let workspace = NSWorkspace.shared
if urls.count == 2 {
    let handler = workspace.urlForApplication(toOpen: urls[1])?.resolvingSymlinksInPath()
    print(handler?.path ?? "No handler")
    exit(handler == urls[0].resolvingSymlinksInPath() ? 0 : 1)
}
let type = UTType(filenameExtension: "md") ?? UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)
workspace.setDefaultApplication(at: urls[0], toOpen: type) { error in
    if let error { print(error.localizedDescription); exit(1) }
    print("Default app set for \(type.identifier)")
    exit(0)
}
DispatchQueue.main.asyncAfter(deadline: .now() + 300) {
    print("Timed out waiting for the macOS default-app confirmation")
    exit(1)
}
RunLoop.main.run()
