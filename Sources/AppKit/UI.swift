import AppKit
import CryptoKit
import Darwin
import UniformTypeIdentifiers

// The browser owns the working text and per-tab editing state. Native code owns
// file identity, the last accepted disk revision, and decisions about writes.
private enum DiskRevision: Equatable {
    case missing
    case bytes(SHA256.Digest)
}

private struct DiskStamp: Equatable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let mode: mode_t
    let modificationSeconds: Int
    let modificationNanos: Int
    let changeSeconds: Int
    let changeNanos: Int

    static func at(_ url: URL) -> Self? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return Self(device: info.st_dev, inode: info.st_ino, size: info.st_size, mode: info.st_mode,
                    modificationSeconds: info.st_mtimespec.tv_sec, modificationNanos: info.st_mtimespec.tv_nsec,
                    changeSeconds: info.st_ctimespec.tv_sec, changeNanos: info.st_ctimespec.tv_nsec)
    }
}

private struct DiskImage {
    let data: Data?
    let stamp: DiskStamp?

    static func read(_ url: URL) throws -> Self {
        // Avoid reading special files. If another process swaps or writes the
        // file while it is being read, do not treat those bytes as a revision.
        for _ in 0..<3 {
            let before = DiskStamp.at(url)
            do {
                if let before, before.mode & S_IFMT != S_IFREG { throw CocoaError(.fileReadUnknown) }
                let data = try Data(contentsOf: url)
                if let before, DiskStamp.at(url) == before { return Self(data: data, stamp: before) }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                if DiskStamp.at(url) == nil { return Self(data: nil, stamp: nil) }
            }
        }
        throw CocoaError(.fileReadUnknown)
    }

    var revision: DiskRevision {
        data.map { .bytes(SHA256.hash(data: $0)) } ?? .missing
    }

    func markdown() throws -> (text: String, format: MarkdownFormat) {
        guard let data else { throw CocoaError(.fileReadNoSuchFile) }
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        let hasBOM = data.starts(with: bom)
        guard let original = String(data: hasBOM ? data.dropFirst(bom.count) : data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        // CodeMirror uses LF internally. Keep the file's existing newline
        // convention and UTF-8 BOM on explicit saves.
        let newline = original.contains("\r\n") ? "\r\n" : original.contains("\r") ? "\r" : "\n"
        let text = original.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return (text, MarkdownFormat(bom: hasBOM, newline: newline))
    }
}

private struct MarkdownFormat {
    let bom: Bool
    let newline: String

    func encode(_ text: String) -> Data {
        var bytes = Data()
        if bom { bytes.append(contentsOf: [0xEF, 0xBB, 0xBF]) }
        let normalized = newline == "\n" ? text : text.replacingOccurrences(of: "\n", with: newline)
        bytes.append(contentsOf: normalized.utf8)
        return bytes
    }
}

private final class EditorDocument {
    let id = UUID().uuidString
    var url: URL?
    var vault: URL?
    let large: Bool
    /// まだディスクに無いときのタブ名。保存後はファイル名を使う。
    private let untitledName: String
    var displayName: String { url?.lastPathComponent ?? untitledName }
    var revision: DiskRevision
    var stamp: DiskStamp?
    var format: MarkdownFormat
    var editorBaseline: SHA256.Digest
    var dirty = false
    var conflict = false
    var offeredRevision: DiskRevision?
    var initialText: String?
    var source: Bool

    init(url: URL, vault: URL?, image: DiskImage, text: String, format: MarkdownFormat) {
        self.url = url
        self.vault = vault
        self.untitledName = url.lastPathComponent
        self.large = (image.data?.count ?? 0) > 1_000_000
        self.source = large
        self.revision = image.revision
        self.stamp = image.stamp
        self.format = format
        self.initialText = text
        self.editorBaseline = Self.digest(text)
    }

    /// ディスクに書かず、空の本文だけを持つ。保存したときに初めてパスが付く。
    init(untitled name: String) {
        url = nil
        vault = nil
        untitledName = name
        large = false
        source = false
        revision = .missing
        stamp = nil
        format = MarkdownFormat(bom: false, newline: "\n")
        initialText = ""
        editorBaseline = Self.digest("")
    }

    static func digest(_ text: String) -> SHA256.Digest { SHA256.hash(data: Data(text.utf8)) }
}

@MainActor
private final class TabScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) <= abs(event.scrollingDeltaX) {
            super.scrollWheel(with: event)
            return
        }
        let maxX = max(0, (documentView?.bounds.width ?? 0) - contentView.bounds.width)
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 12)
        contentView.scroll(to: NSPoint(x: min(maxX, max(0, contentView.bounds.minX - delta)), y: 0))
        reflectScrolledClipView(contentView)
    }
}

@MainActor
private final class TabItem: NSView {
    let id: String
    let titleButton = NSButton()
    let closeButton = NSButton()
    private let background = NSBox()
    private var widthConstraint: NSLayoutConstraint!

    init(document: EditorDocument, target: EditorWindow) {
        id = document.id
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        background.boxType = .custom
        background.cornerRadius = 5
        background.borderWidth = 0
        background.translatesAutoresizingMaskIntoConstraints = false
        addSubview(background)
        titleButton.isBordered = false
        titleButton.alignment = .left
        titleButton.lineBreakMode = .byTruncatingMiddle
        titleButton.font = .systemFont(ofSize: 12)
        titleButton.target = target
        titleButton.action = #selector(EditorWindow.selectTab(_:))
        titleButton.translatesAutoresizingMaskIntoConstraints = false
        titleButton.addGestureRecognizer(NSPanGestureRecognizer(target: target, action: #selector(EditorWindow.dragTab(_:))))
        addSubview(titleButton)
        closeButton.isBordered = false
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "タブを閉じる")
        closeButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        closeButton.target = target
        closeButton.action = #selector(EditorWindow.closeTabButton(_:))
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(closeButton)
        widthConstraint = widthAnchor.constraint(equalToConstant: 130)
        NSLayoutConstraint.activate([
            widthConstraint, heightAnchor.constraint(equalToConstant: 26),
            background.leadingAnchor.constraint(equalTo: leadingAnchor), background.trailingAnchor.constraint(equalTo: trailingAnchor),
            background.topAnchor.constraint(equalTo: topAnchor), background.bottomAnchor.constraint(equalTo: bottomAnchor),
            titleButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9), titleButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -3),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5), closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 19), closeButton.heightAnchor.constraint(equalToConstant: 21),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func update(_ document: EditorDocument, selected: Bool) {
        let name = document.displayName
        let title = (document.dirty ? "● " : "") + name
        titleButton.title = title
        titleButton.setAccessibilityLabel(name + (document.dirty ? "、未保存" : "") + (selected ? "、選択中" : ""))
        titleButton.toolTip = (document.url?.path ?? "未保存") + (document.conflict ? "\nディスク上で変更されました" : "")
        closeButton.setAccessibilityLabel("\(name) を閉じる")
        background.fillColor = selected ? .selectedContentBackgroundColor.withAlphaComponent(0.20) : .controlBackgroundColor.withAlphaComponent(0.70)
        widthConstraint.constant = min(225, max(94, ceil((title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width) + 40))
    }
}

@MainActor
private final class EditorInputShield: NSView {
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
}

@MainActor
private final class EditorWindow: NSWindowController, NSWindowDelegate {
    private unowned let app: AluminumApp
    private let root = NSView()
    private let tabs = NSStackView()
    private let tabScroll = TabScrollView()
    private let editorArea = NSView()
    private let inputShield = EditorInputShield()
    private let emptyLabel = NSTextField(labelWithString: "⌘O で Markdown ファイルを開く")
    private let notice = NSTextField(wrappingLabelWithString: "")
    private var noticeGeneration = 0
    private let dropMarker = NSBox()
    private var tabItems: [String: TabItem] = [:]
    private var bridge: EditorBridge?
    private var bridgeReady = false
    private var textRequests: [String: (id: String, reply: (String?) -> Void)] = [:]
    private(set) var documents: [EditorDocument] = []
    private(set) var selectedID: String?
    private(set) var busy = false
    private var webLocked = false
    private var forceClose = false

    var selectedDocument: EditorDocument? { documents.first { $0.id == selectedID } }

    init(app: AluminumApp) {
        self.app = app
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 690),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Aluminum"
        window.minSize = NSSize(width: 420, height: 260)
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("Aluminum Window")
        super.init(window: window)
        window.delegate = self
        configureContent(window)
    }

    required init?(coder: NSCoder) { nil }

    private func configureContent(_ window: NSWindow) {
        window.contentView = root
        let bar = NSVisualEffectView()
        bar.material = .headerView
        bar.blendingMode = .withinWindow
        let separator = NSBox()
        separator.boxType = .separator
        for view in [bar, separator, editorArea] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        tabs.orientation = .horizontal
        tabs.alignment = .centerY
        tabs.spacing = 3
        tabs.edgeInsets = NSEdgeInsets(top: 0, left: 7, bottom: 0, right: 7)
        tabs.detachesHiddenViews = false
        tabs.translatesAutoresizingMaskIntoConstraints = false
        tabScroll.drawsBackground = false
        tabScroll.borderType = .noBorder
        tabScroll.hasHorizontalScroller = false
        tabScroll.hasVerticalScroller = false
        tabScroll.documentView = tabs
        tabScroll.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(tabScroll)
        dropMarker.boxType = .custom
        dropMarker.borderWidth = 0
        dropMarker.fillColor = .controlAccentColor
        dropMarker.isHidden = true
        tabs.addSubview(dropMarker)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.font = .systemFont(ofSize: 16)
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        editorArea.addSubview(emptyLabel)
        inputShield.translatesAutoresizingMaskIntoConstraints = false
        inputShield.isHidden = true
        editorArea.addSubview(inputShield)
        notice.font = .systemFont(ofSize: 12, weight: .medium)
        notice.backgroundColor = .windowBackgroundColor
        notice.drawsBackground = true
        notice.alignment = .center
        notice.isHidden = true
        notice.translatesAutoresizingMaskIntoConstraints = false
        editorArea.addSubview(notice)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor), bar.leadingAnchor.constraint(equalTo: root.leadingAnchor), bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 34),
            tabScroll.topAnchor.constraint(equalTo: bar.topAnchor), tabScroll.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            tabScroll.leadingAnchor.constraint(equalTo: bar.leadingAnchor), tabScroll.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            tabs.topAnchor.constraint(equalTo: tabScroll.contentView.topAnchor),
            tabs.leadingAnchor.constraint(equalTo: tabScroll.contentView.leadingAnchor),
            tabs.widthAnchor.constraint(greaterThanOrEqualTo: tabScroll.contentView.widthAnchor),
            tabs.heightAnchor.constraint(equalTo: tabScroll.contentView.heightAnchor),
            separator.topAnchor.constraint(equalTo: bar.bottomAnchor), separator.leadingAnchor.constraint(equalTo: root.leadingAnchor), separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            editorArea.topAnchor.constraint(equalTo: separator.bottomAnchor), editorArea.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            editorArea.leadingAnchor.constraint(equalTo: root.leadingAnchor), editorArea.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: editorArea.centerXAnchor), emptyLabel.centerYAnchor.constraint(equalTo: editorArea.centerYAnchor),
            inputShield.topAnchor.constraint(equalTo: editorArea.topAnchor), inputShield.bottomAnchor.constraint(equalTo: editorArea.bottomAnchor),
            inputShield.leadingAnchor.constraint(equalTo: editorArea.leadingAnchor), inputShield.trailingAnchor.constraint(equalTo: editorArea.trailingAnchor),
            notice.topAnchor.constraint(equalTo: editorArea.topAnchor, constant: 5), notice.centerXAnchor.constraint(equalTo: editorArea.centerXAnchor),
            notice.widthAnchor.constraint(lessThanOrEqualTo: editorArea.widthAnchor, constant: -24),
        ])
        bar.isHidden = true
    }

    func add(_ document: EditorDocument) {
        documents.append(document)
        let item = TabItem(document: document, target: self)
        tabItems[document.id] = item
        tabs.addArrangedSubview(item)
        tabScroll.superview?.isHidden = false
        if bridge == nil { createBridge() }
        bridge?.register(id: document.id, url: document.url, vault: document.vault)
        if bridgeReady { sendOpen(document) }
        activate(document.id)
    }

    private func createBridge() {
        let newBridge = EditorBridge { [weak self] message in
            self?.receive(message)
        }
        bridge = newBridge
        let view = newBridge.view
        view.translatesAutoresizingMaskIntoConstraints = false
        editorArea.addSubview(view, positioned: .below, relativeTo: inputShield)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: editorArea.topAnchor), view.bottomAnchor.constraint(equalTo: editorArea.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: editorArea.leadingAnchor), view.trailingAnchor.constraint(equalTo: editorArea.trailingAnchor),
        ])
        emptyLabel.isHidden = true
    }

    private func sendOpen(_ document: EditorDocument) {
        guard let text = document.initialText else { return }
        bridge?.send(["type": "open", "id": document.id, "text": text, "source": document.source,
                      "large": document.large, "inVault": document.vault != nil])
        document.initialText = nil
    }

    private func receive(_ message: [String: Any]) {
        switch message["type"] as? String {
        case "ready":
            guard !bridgeReady else { return }
            bridgeReady = true
            updateSettings()
            documents.forEach(sendOpen)
            if let selectedID { bridge?.send(["type": "activate", "id": selectedID]) }
        case "changed":
            guard let id = message["id"] as? String, let flag = message["dirty"] as? Bool,
                  let document = documents.first(where: { $0.id == id }) else { return }
            document.dirty = flag
            updateChrome()
        case "mode":
            guard let id = message["id"] as? String, let source = message["source"] as? Bool else { return }
            documents.first(where: { $0.id == id })?.source = source
        case "text":
            guard let token = message["token"] as? String, let request = textRequests[token],
                  (message["id"] as? String) == request.id else { return }
            textRequests.removeValue(forKey: token)
            request.reply(message["text"] as? String)
        case "link":
            guard let id = message["id"] as? String, let target = message["target"] as? String,
                  let kind = message["kind"] as? String, let document = documents.first(where: { $0.id == id }) else { return }
            follow(target, kind: kind, from: document)
        case "error":
            showNotice(message["text"] as? String ?? "エディタでエラーが発生しました")
        default:
            break
        }
    }

    private func follow(_ target: String, kind: String, from document: EditorDocument) {
        guard !busy, !webLocked else { return }
        if kind == "external" {
            if let url = URL(string: target), url.scheme?.lowercased() == "https", url.host != nil {
                NSWorkspace.shared.open(url)
            }
            return
        }
        guard kind == "wiki" || kind == "markdown" else { return }
        if kind == "wiki", document.vault == nil {
            showNotice(document.url == nil ? "保存するとリンクを開けます" : "ボルト外のファイルです")
            return
        }
        guard let from = document.url else {
            showNotice("保存するとリンクを開けます")
            return
        }
        LocalDocumentResources.resolve(target, kind: kind, from: from, vault: document.vault) { [weak self, weak document] url in
            guard let self, let document, self.documents.contains(where: { $0 === document }) else { return }
            if let url { self.app.openFiles([url], preferred: self) }
            else { self.showNotice("ノートが見つかりません") }
        }
    }

    func updateSettings() {
        guard bridgeReady else { return }
        bridge?.send(["type": "settings", "font": app.fontFamily, "size": app.fontSize, "minimap": app.minimap,
                     "limitWidth": app.limitWidth, "wrap": app.wrap,
                     "status": app.statusBar, "statusHover": app.statusHover])
    }

    func command(_ name: String) {
        guard !busy, !webLocked, bridgeReady, let selectedDocument else { return }
        if name == "source" { selectedDocument.source.toggle() }
        bridge?.send(["type": "command", "name": name])
    }

    func activate(_ id: String) {
        guard documents.contains(where: { $0.id == id }) else { return }
        if selectedID != id {
            selectedID = id
            if bridgeReady { bridge?.send(["type": "activate", "id": id]) }
        }
        updateChrome()
        if let item = tabItems[id] {
            root.layoutSubtreeIfNeeded()
            item.scrollToVisible(item.bounds)
        }
        focusEditor()
    }

    private func focusEditor() {
        if !webLocked, let view = bridge?.view { window?.makeFirstResponder(view) }
    }

    func stepTab(_ offset: Int) {
        guard let index = documents.firstIndex(where: { $0.id == selectedID }) else { return }
        activate(documents[(index + offset + documents.count) % documents.count].id)
    }

    func selectTab(at index: Int) {
        guard documents.indices.contains(index) else { return }
        activate(documents[index].id)
    }

    @objc func selectTab(_ sender: NSButton) {
        guard !busy, !webLocked, let item = sender.superview as? TabItem else { return }
        activate(item.id)
    }

    @objc func closeTabButton(_ sender: NSButton) {
        guard let item = sender.superview as? TabItem, let document = documents.first(where: { $0.id == item.id }) else { return }
        closeTab(document)
    }

    @objc func dragTab(_ gesture: NSPanGestureRecognizer) {
        guard !busy, !webLocked, let item = gesture.view?.superview as? TabItem,
              let index = documents.firstIndex(where: { $0.id == item.id }) else {
            dropMarker.isHidden = true
            return
        }
        let point = gesture.location(in: tabs)
        let clipBounds = tabScroll.contentView.bounds
        let inside = clipBounds.insetBy(dx: 0, dy: -4).contains(point)
        let others = documents.filter { $0.id != item.id }
        let destination = others.firstIndex { (tabItems[$0.id]?.frame.midX ?? 0) > point.x } ?? others.count
        switch gesture.state {
        case .began, .changed:
            dropMarker.isHidden = !inside || destination == index
            if !dropMarker.isHidden {
                let x: CGFloat
                if destination < others.count { x = (tabItems[others[destination].id]?.frame.minX ?? 0) - 2 }
                else { x = (others.last.flatMap { tabItems[$0.id]?.frame.maxX } ?? 0) + 2 }
                dropMarker.frame = NSRect(x: x, y: 6, width: 2, height: 22)
            }
        case .ended:
            dropMarker.isHidden = true
            guard inside, destination != index else { return }
            let moved = documents.remove(at: index)
            documents.insert(moved, at: destination)
            // NSStackView columns keep the same views and browser document IDs.
            tabs.removeArrangedSubview(item)
            tabs.insertArrangedSubview(item, at: destination)
        default:
            dropMarker.isHidden = true
        }
    }

    private func updateChrome() {
        for document in documents { tabItems[document.id]?.update(document, selected: document.id == selectedID) }
        window?.title = selectedDocument?.displayName ?? "Aluminum"
        window?.representedURL = selectedDocument?.url
        window?.isDocumentEdited = documents.contains(where: \.dirty)
    }

    func showNotice(_ text: String) {
        notice.stringValue = "  \(text)  "
        notice.isHidden = false
        noticeGeneration += 1
        let generation = noticeGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.noticeGeneration == generation else { return }
            self.notice.isHidden = true
        }
    }

    private func remove(_ document: EditorDocument) {
        guard let index = documents.firstIndex(where: { $0 === document }) else { return }
        bridge?.unregister(id: document.id)
        if bridgeReady { bridge?.send(["type": "close", "id": document.id]) }
        documents.remove(at: index)
        if let item = tabItems.removeValue(forKey: document.id) { item.removeFromSuperview() }
        if documents.isEmpty {
            selectedID = nil
            bridge?.view.removeFromSuperview()
            bridge = nil
            bridgeReady = false
            tabScroll.superview?.isHidden = true
            emptyLabel.isHidden = false
            noticeGeneration += 1
            notice.isHidden = true
        } else if selectedID == document.id {
            activate(documents[min(index, documents.count - 1)].id)
        }
        updateChrome()
    }

    private func requestText(_ document: EditorDocument, reply: @escaping (String?) -> Void) {
        if let initial = document.initialText { reply(initial); return }
        guard bridgeReady, let bridge else { reply(nil); return }
        let token = UUID().uuidString
        textRequests[token] = (document.id, reply)
        bridge.send(["type": "requestText", "id": document.id, "token": token])
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.textRequests.removeValue(forKey: token)?.reply(nil)
        }
    }

    func lockEditor(_ locked: Bool) {
        webLocked = locked
        if locked {
            (window?.firstResponder as? NSTextInputClient)?.unmarkText()
            window?.makeFirstResponder(nil)
        }
        inputShield.isHidden = !locked
        if !locked, window?.isKeyWindow == true { focusEditor() }
    }

    private func endOperation() {
        busy = false
        if !app.terminating { app.drainOpens() }
    }

    func saveSelected(choosingLocation: Bool = false) {
        guard !busy, !webLocked, let document = selectedDocument else { return }
        busy = true
        save(document, approved: nil, choosingLocation: choosingLocation) { [weak self] _ in self?.endOperation() }
    }

    // Save always obtains the latest browser text, then verifies the exact disk
    // bytes immediately before the atomic replacement. An approval only applies
    // to the revision shown by the conflict alert, never to a subsequent edit.
    private func save(_ document: EditorDocument, approved: DiskRevision?, choosingLocation: Bool = false, completion: @escaping (Bool) -> Void) {
        requestText(document) { [weak self] text in
            guard let self else { completion(false); return }
            guard let text else {
                self.showNotice("エディタの本文を取得できませんでした。保存していません。")
                completion(false)
                return
            }
            if choosingLocation || document.url == nil {
                let suggested = document.url?.lastPathComponent ?? document.displayName
                self.chooseSaveLocation(suggestedName: suggested, directory: document.url?.deletingLastPathComponent(), title: choosingLocation ? "名前をつけて保存" : "保存") { chosen in
                    guard let chosen else { completion(false); return }
                    let destination = chosen.standardizedFileURL.resolvingSymlinksInPath()
                    if destination == document.url?.standardizedFileURL.resolvingSymlinksInPath() {
                        self.save(document, approved: nil, completion: completion)
                        return
                    }
                    if self.app.hasDocument(at: destination, otherThan: document) {
                        self.showNotice("そのファイルは別のタブで開いています")
                        completion(false)
                        return
                    }
                    self.writeInitial(document, to: destination, text: text, completion: completion)
                }
                return
            }
            guard let url = document.url else { completion(false); return }
            do {
                let image = try DiskImage.read(url)
                let current = image.revision
                if current != document.revision, current != approved {
                    self.resolveConflict(document, image: image, completion: completion)
                    return
                }
                let digest = EditorDocument.digest(text)
                if digest == document.editorBaseline, current == document.revision {
                    completion(true)
                    return
                }
                let data = document.format.encode(text)
                // Preparing the outgoing bytes may take time for a large file.
                // Check again if the path changed in the meantime.
                if DiskStamp.at(url) != image.stamp {
                    self.save(document, approved: approved, completion: completion)
                    return
                }
                try data.write(to: url, options: .atomic)
                document.revision = .bytes(SHA256.hash(data: data))
                document.stamp = nil
                document.editorBaseline = digest
                document.offeredRevision = nil
                document.conflict = false
                if self.bridgeReady { self.bridge?.send(["type": "saved", "id": document.id, "text": text]) }
                else { document.dirty = false }
                self.updateChrome()
                completion(true)
            } catch {
                self.showError("ファイルを保存できませんでした", error: error, completion: { completion(false) })
            }
        }
    }

    private func chooseSaveLocation(suggestedName: String, directory: URL?, title: String, completion: @escaping (URL?) -> Void) {
        guard let window else { completion(nil); return }
        let panel = NSSavePanel()
        panel.title = title
        panel.canCreateDirectories = true
        panel.directoryURL = directory
        panel.allowedContentTypes = LocalDocumentResources.noteExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
        let stem = (suggestedName as NSString).pathExtension.isEmpty ? suggestedName : (suggestedName as NSString).deletingPathExtension
        panel.nameFieldStringValue = stem + ".md"
        panel.beginSheetModal(for: window) { response in
            completion(response == .OK ? panel.url : nil)
        }
    }

    private func writeInitial(_ document: EditorDocument, to url: URL, text: String, completion: @escaping (Bool) -> Void) {
        do {
            let data = document.format.encode(text)
            try data.write(to: url, options: .atomic)
            document.url = url
            document.vault = LocalDocumentResources.vault(for: url)
            if let vault = document.vault { LocalDocumentResources.prime(vault) }
            document.revision = .bytes(SHA256.hash(data: data))
            document.stamp = nil
            document.editorBaseline = EditorDocument.digest(text)
            document.offeredRevision = nil
            document.conflict = false
            bridge?.register(id: document.id, url: url, vault: document.vault)
            if bridgeReady { bridge?.send(["type": "saved", "id": document.id, "text": text]) }
            else { document.dirty = false }
            updateChrome()
            completion(true)
        } catch {
            showError("ファイルを保存できませんでした", error: error, completion: { completion(false) })
        }
    }

    func checkDisk() {
        guard !busy, !webLocked else { return }
        for document in documents {
            guard let url = document.url else { continue }
            let stamp = DiskStamp.at(url)
            if let stamp, stamp == document.stamp {
                guard document.conflict, document.offeredRevision == nil,
                      document.dirty, window?.isKeyWindow == true else { continue }
            }
            guard let image = try? DiskImage.read(url) else { continue }
            let revision = image.revision
            if document.offeredRevision != revision { document.offeredRevision = nil }
            document.stamp = image.stamp
            if revision == document.revision {
                if document.conflict {
                    document.conflict = false
                    document.offeredRevision = nil
                    updateChrome()
                }
                continue
            }
            // A missing file cannot be silently reloaded. Retain the text; later
            // recreation or an explicit save can reconcile it.
            if image.data == nil, !document.dirty {
                if !document.conflict { document.conflict = true; updateChrome() }
                continue
            }
            if document.dirty {
                document.conflict = true
                updateChrome()
                guard window?.isKeyWindow == true, window?.attachedSheet == nil,
                      document.offeredRevision != revision else { continue }
                busy = true
                resolveConflict(document, image: image) { [weak self] _ in self?.endOperation() }
                return
            }
            // Drain the working text before a reload so an edit whose `changed`
            // message is in flight does not get replaced by the external change.
            busy = true
            let selected = document.id == selectedID
            if selected { lockEditor(true) }
            requestText(document) { [weak self] text in
                guard let self else { return }
                defer {
                    if selected { self.lockEditor(false) }
                    self.endOperation()
                }
                guard let text else { document.stamp = nil; return }
                if EditorDocument.digest(text) != document.editorBaseline {
                    document.dirty = true
                    document.conflict = true
                    document.stamp = nil
                    self.updateChrome()
                    return
                }
                do {
                    let newest = try DiskImage.read(url)
                    if newest.revision == document.revision {
                        document.stamp = newest.stamp
                        document.conflict = false
                        document.offeredRevision = nil
                        self.updateChrome()
                    } else {
                        try self.reload(document, image: newest)
                    }
                } catch {
                    document.conflict = true
                    self.updateChrome()
                }
            }
            return
        }
    }

    private func reload(_ document: EditorDocument, image: DiskImage) throws {
        let content = try image.markdown()
        document.revision = image.revision
        document.stamp = image.stamp
        document.format = content.format
        document.editorBaseline = EditorDocument.digest(content.text)
        document.dirty = false
        document.conflict = false
        document.offeredRevision = nil
        if bridgeReady { bridge?.send(["type": "replace", "id": document.id, "text": content.text]) }
        else { document.initialText = content.text }
        updateChrome()
    }

    private func resolveConflict(_ document: EditorDocument, image: DiskImage, completion: @escaping (Bool) -> Void) {
        guard let window else { completion(false); return }
        let revision = image.revision
        document.conflict = true
        document.offeredRevision = revision
        updateChrome()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "ディスク上で変更されました"
        alert.informativeText = image.data == nil
            ? "「\(document.displayName)」が見つかりません。自分の変更で上書きすると、ファイルを作り直します。"
            : "「\(document.displayName)」のディスク上の内容と、エディタの編集内容が異なります。"
        let reloadButton = alert.addButton(withTitle: "読み込み直す")
        reloadButton.isEnabled = image.data != nil
        let overwriteButton = alert.addButton(withTitle: "自分の変更で上書き")
        overwriteButton.hasDestructiveAction = true
        alert.addButton(withTitle: "キャンセル").keyEquivalent = "\u{1b}"
        if image.data == nil { reloadButton.keyEquivalent = "" }
        alert.beginSheetModal(for: window) { [weak self] result in
            guard let self else { completion(false); return }
            switch result {
            case .alertFirstButtonReturn:
                do {
                    guard let url = document.url else { completion(false); return }
                    try self.reload(document, image: DiskImage.read(url))
                    completion(true)
                } catch {
                    self.showError("ファイルを読み込み直せませんでした", error: error, completion: { completion(false) })
                }
            case .alertSecondButtonReturn:
                self.save(document, approved: revision, completion: completion)
            default:
                completion(false)
            }
        }
    }

    func closeSelected() {
        if let selectedDocument { closeTab(selectedDocument) }
        else { window?.performClose(nil) }
    }

    private func closeTab(_ document: EditorDocument) {
        guard !busy, !webLocked, window?.attachedSheet == nil else { return }
        busy = true
        lockEditor(true)
        confirmClose(document) { [weak self] confirmed in
            guard let self else { return }
            if confirmed { self.remove(document) }
            self.lockEditor(false)
            self.endOperation()
        }
    }

    private func confirmClose(_ document: EditorDocument, completion: @escaping (Bool) -> Void) {
        requestText(document) { [weak self] text in
            guard let self, let window = self.window else { completion(false); return }
            guard let text else {
                self.showNotice("エディタの本文を取得できませんでした。開いたままにします。")
                completion(false)
                return
            }
            guard EditorDocument.digest(text) != document.editorBaseline else { completion(true); return }
            document.dirty = true
            self.updateChrome()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "変更を保存しますか？"
            alert.informativeText = "「\(document.displayName)」に保存されていない変更があります。"
            alert.addButton(withTitle: "保存")
            alert.addButton(withTitle: "保存しない").hasDestructiveAction = true
            alert.addButton(withTitle: "キャンセル").keyEquivalent = "\u{1b}"
            alert.beginSheetModal(for: window) { [weak self] result in
                switch result {
                case .alertFirstButtonReturn:
                    guard let self else { completion(false); return }
                    self.save(document, approved: nil, completion: completion)
                case .alertSecondButtonReturn:
                    completion(true)
                default:
                    completion(false)
                }
            }
        }
    }

    func confirmCloseAll(completion: @escaping (Bool) -> Void) {
        func next(_ index: Int) {
            guard index < documents.count else { completion(true); return }
            confirmClose(documents[index]) { confirmed in
                if confirmed { next(index + 1) }
                else { completion(false) }
            }
        }
        next(0)
    }

    private func showError(_ title: String, error: Error, completion: @escaping () -> Void) {
        guard let window else { completion(); return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window) { _ in completion() }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if forceClose || documents.isEmpty && !app.terminating { return true }
        guard !busy, !webLocked, sender.attachedSheet == nil else { return false }
        busy = true
        lockEditor(true)
        confirmCloseAll { [weak self] confirmed in
            guard let self else { return }
            if confirmed {
                self.forceClose = true
                self.window?.close()
            } else {
                self.lockEditor(false)
            }
            self.endOperation()
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        for document in documents { bridge?.unregister(id: document.id) }
        bridge = nil
        textRequests.removeAll()
        app.didClose(self)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        app.didFocus(self)
    }
}

@MainActor
final class AluminumApp: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var editors: [EditorWindow] = []
    private weak var lastEditor: EditorWindow?
    private var timer: Timer?
    private var didFinishLaunching = false
    fileprivate private(set) var terminating = false
    private var choosingFiles = false
    private var pendingOpens: [(urls: [URL], preferred: EditorWindow?)] = []
    private let defaults = UserDefaults.standard
    private let markdownExtensions = LocalDocumentResources.noteExtensions

    fileprivate var fontFamily: String { defaults.string(forKey: "editorFontFamily") ?? "LINE Seed JP_TTF" }
    fileprivate var fontSize: Double { (defaults.object(forKey: "editorFontSize") as? NSNumber)?.doubleValue ?? 18 }
    fileprivate var minimap: Bool { defaults.object(forKey: "editorMinimap") as? Bool ?? true }
    fileprivate var limitWidth: Bool { defaults.object(forKey: "editorLimitWidth") as? Bool ?? false }
    fileprivate var wrap: Bool { defaults.object(forKey: "editorWrap") as? Bool ?? true }
    fileprivate var statusBar: Bool { defaults.object(forKey: "editorStatusBar") as? Bool ?? true }
    fileprivate var statusHover: Bool { defaults.object(forKey: "editorStatusHover") as? Bool ?? false }
    private var settingsWindow: SettingsWindow?
    private var current: EditorWindow? {
        editors.first { $0.window?.isKeyWindow == true } ?? editors.first { $0.window?.isMainWindow == true } ?? lastEditor ?? editors.last
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        installMenus()
        didFinishLaunching = true
        drainOpens()
        if editors.isEmpty { openFreshNote() }
        timer = Timer.scheduledTimer(withTimeInterval: 0.85, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.terminating, !self.choosingFiles else { return }
                for editor in self.editors { editor.checkDisk() }
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        openFiles(urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, !terminating {
            if let current { current.window?.deminiaturize(nil); current.showWindow(nil) }
            else { openFreshNote() }
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !choosingFiles, !terminating, !editors.contains(where: { $0.busy || $0.window?.attachedSheet != nil }) else { return .terminateCancel }
        guard editors.contains(where: { !$0.documents.isEmpty }) else { return .terminateNow }
        terminating = true
        let windows = editors
        windows.forEach { $0.lockEditor(true) }
        // Always answer .terminateLater first, even if every document turns
        // out to be clean and all callbacks complete synchronously.
        DispatchQueue.main.async { [weak self] in
            guard let self else { sender.reply(toApplicationShouldTerminate: true); return }
            @MainActor func next(_ index: Int) {
                if index == windows.count {
                    sender.reply(toApplicationShouldTerminate: true)
                } else {
                    windows[index].confirmCloseAll { confirmed in
                        if confirmed { next(index + 1) }
                        else {
                            self.terminating = false
                            windows.forEach { $0.lockEditor(false) }
                            sender.reply(toApplicationShouldTerminate: false)
                            self.drainOpens()
                        }
                    }
                }
            }
            next(0)
        }
        return .terminateLater
    }

    /// ファイルを指定せずに起動・再表示したとき、ディスクには書かず空の編集状態を開く。
    private func openFreshNote() {
        let used = Set(editors.flatMap(\.documents).filter { $0.url == nil }.map(\.displayName))
        var name = "無題"
        var number = 2
        while used.contains(name) {
            name = "無題 \(number)"
            number += 1
        }
        makeWindow().add(EditorDocument(untitled: name))
    }

    private func makeWindow() -> EditorWindow {
        let editor = EditorWindow(app: self)
        if let previous = current?.window, let window = editor.window {
            let topLeft = NSPoint(x: previous.frame.minX, y: previous.frame.maxY)
            window.cascadeTopLeft(from: topLeft)
        } else {
            editor.window?.center()
        }
        editors.append(editor)
        lastEditor = editor
        editor.showWindow(nil)
        return editor
    }

    fileprivate func hasDocument(at url: URL, otherThan document: EditorDocument) -> Bool {
        editors.contains { $0.documents.contains { $0 !== document && $0.url == url } }
    }

    fileprivate func didFocus(_ editor: EditorWindow) { lastEditor = editor }

    fileprivate func didClose(_ editor: EditorWindow) {
        editors.removeAll { $0 === editor }
        if lastEditor === editor { lastEditor = editors.last }
    }

    fileprivate func openFiles(_ urls: [URL], preferred: EditorWindow? = nil) {
        guard !urls.isEmpty else { return }
        pendingOpens.append((urls, preferred))
        drainOpens()
    }

    fileprivate func drainOpens() {
        guard didFinishLaunching, !terminating, !choosingFiles, !pendingOpens.isEmpty else { return }
        let request = pendingOpens[0]
        let preferred = request.preferred.flatMap { editor in editors.contains { $0 === editor } ? editor : nil }
        let target = preferred ?? current ?? makeWindow()
        let urls = request.urls.filter(\.isFileURL).map { $0.standardizedFileURL.resolvingSymlinksInPath() }
        guard !target.busy, target.window?.attachedSheet == nil,
              !editors.contains(where: { editor in
                  (editor.busy || editor.window?.attachedSheet != nil) && editor.documents.contains { document in
                      document.url.map { urls.contains($0) } ?? false
                  }
              }) else { return }
        pendingOpens.removeFirst()
        for url in urls {
            if let owner = editors.first(where: { $0.documents.contains { $0.url == url } }),
               let document = owner.documents.first(where: { $0.url == url }) {
                owner.window?.deminiaturize(nil)
                owner.window?.makeKeyAndOrderFront(nil)
                owner.activate(document.id)
                continue
            }
            guard markdownExtensions.contains(url.pathExtension.lowercased()) else {
                target.showNotice("Markdown ファイルを選んでください")
                continue
            }
            do {
                let image = try DiskImage.read(url)
                let content = try image.markdown()
                let vault = LocalDocumentResources.vault(for: url)
                if let vault { LocalDocumentResources.prime(vault) }
                target.add(EditorDocument(url: url, vault: vault, image: image, text: content.text, format: content.format))
                target.window?.makeKeyAndOrderFront(nil)
            } catch {
                target.showNotice("「\(url.lastPathComponent)」を開けませんでした: \(error.localizedDescription)")
            }
        }
        drainOpens()
    }

    @objc private func newWindow(_ sender: Any?) { _ = makeWindow() }

    @objc private func chooseFiles(_ sender: Any?) {
        guard !choosingFiles, !terminating else { return }
        let target = current ?? makeWindow()
        guard let window = target.window, !target.busy, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Markdown ファイルを開く"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = markdownExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
        panel.directoryURL = target.selectedDocument?.url?.deletingLastPathComponent()
        choosingFiles = true
        panel.beginSheetModal(for: window) { [weak self, weak target] response in
            guard let self else { return }
            self.choosingFiles = false
            if response == .OK { self.openFiles(panel.urls, preferred: target) }
            self.drainOpens()
        }
    }

    @objc private func save(_ sender: Any?) { current?.saveSelected() }
    @objc private func saveAs(_ sender: Any?) { current?.saveSelected(choosingLocation: true) }
    @objc private func closeTab(_ sender: Any?) { current?.closeSelected() }
    @objc private func closeWindow(_ sender: Any?) { current?.window?.performClose(nil) }
    @objc private func previousTab(_ sender: Any?) { current?.stepTab(-1) }
    @objc private func nextTab(_ sender: Any?) { current?.stepTab(1) }
    @objc private func selectNumberedTab(_ sender: NSMenuItem) { current?.selectTab(at: sender.tag) }
    @objc private func editorCommand(_ sender: NSMenuItem) {
        if let command = sender.representedObject as? String { current?.command(command) }
    }

    @objc private func showSettings(_ sender: Any?) {
        if settingsWindow == nil { settingsWindow = SettingsWindow(app: self) }
        settingsWindow?.refresh()
        settingsWindow?.showWindow(nil)
        settingsWindow?.window?.makeKeyAndOrderFront(nil)
    }

    fileprivate var fontDisplayName: String {
        let font = defaults.string(forKey: "editorFontName").flatMap { NSFont(name: $0, size: fontSize) }
            ?? NSFont(name: fontFamily, size: fontSize)
        return font?.displayName ?? fontFamily
    }

    @objc fileprivate func showFonts(_ sender: Any?) {
        let manager = NSFontManager.shared
        manager.target = self
        let font = defaults.string(forKey: "editorFontName").flatMap { NSFont(name: $0, size: fontSize) }
            ?? NSFont(name: fontFamily, size: fontSize)
            ?? NSFontManager.shared.availableMembers(ofFontFamily: fontFamily)?.first?.first.flatMap {
                ($0 as? String).flatMap { NSFont(name: $0, size: fontSize) }
            }
            ?? NSFont.systemFont(ofSize: fontSize)
        manager.setSelectedFont(font, isMultiple: false)
        manager.orderFrontFontPanel(sender)
    }

    @objc private func changeFont(_ sender: NSFontManager) {
        let font = sender.convert(sender.selectedFont ?? NSFont.systemFont(ofSize: fontSize))
        sender.setSelectedFont(font, isMultiple: false)
        defaults.set(font.familyName ?? font.fontName, forKey: "editorFontFamily")
        defaults.set(font.fontName, forKey: "editorFontName")
        changeSize(to: font.pointSize)
    }

    @objc private func zoomIn(_ sender: Any?) { changeSize(to: fontSize + 1) }
    @objc private func zoomOut(_ sender: Any?) { changeSize(to: fontSize - 1) }
    @objc private func resetZoom(_ sender: Any?) { changeSize(to: 18) }
    fileprivate func changeSize(to proposed: Double) {
        defaults.set(min(72, max(8, proposed.rounded())), forKey: "editorFontSize")
        settingsChanged()
    }

    @objc private func toggleMinimap(_ sender: Any?) {
        defaults.set(!minimap, forKey: "editorMinimap")
        settingsChanged()
    }

    @objc private func toggleLimitWidth(_ sender: Any?) {
        defaults.set(!limitWidth, forKey: "editorLimitWidth")
        settingsChanged()
    }

    @objc private func toggleWrap(_ sender: Any?) {
        defaults.set(!wrap, forKey: "editorWrap")
        settingsChanged()
    }

    @objc private func toggleStatusBar(_ sender: Any?) {
        defaults.set(!statusBar, forKey: "editorStatusBar")
        settingsChanged()
    }

    @objc private func setStatusVisibility(_ sender: NSMenuItem) {
        defaults.set(sender.tag == 1, forKey: "editorStatusHover")
        settingsChanged()
    }

    private func settingsChanged() {
        editors.forEach { $0.updateSettings() }
        settingsWindow?.refresh()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let action = menuItem.action
        let editor = current
        if action == #selector(editorCommand(_:)), menuItem.representedObject as? String == "source" {
            menuItem.state = editor?.selectedDocument?.source == true ? .on : .off
        }
        if action == #selector(toggleWrap(_:)) { menuItem.state = wrap ? .on : .off }
        if action == #selector(toggleLimitWidth(_:)) {
            menuItem.state = limitWidth ? .on : .off
            return wrap // The width limit only sets where lines wrap.
        }
        if action == #selector(toggleMinimap(_:)) { menuItem.state = minimap ? .on : .off }
        if action == #selector(toggleStatusBar(_:)) { menuItem.state = statusBar ? .on : .off }
        if action == #selector(setStatusVisibility(_:)) {
            menuItem.state = (menuItem.tag == 1) == statusHover ? .on : .off
            return statusBar
        }
        if terminating { return false }
        if action == #selector(save(_:)) || action == #selector(saveAs(_:)) || action == #selector(editorCommand(_:)) {
            return editor?.selectedDocument != nil && editor?.busy == false && editor?.window?.attachedSheet == nil
        }
        if action == #selector(selectNumberedTab(_:)) {
            return (editor?.documents.count ?? 0) > menuItem.tag && editor?.busy == false && editor?.window?.attachedSheet == nil
        }
        if action == #selector(previousTab(_:)) || action == #selector(nextTab(_:)) {
            return (editor?.documents.count ?? 0) > 1 && editor?.busy == false && editor?.window?.attachedSheet == nil
        }
        if action == #selector(closeTab(_:)) || action == #selector(closeWindow(_:)) {
            return editor != nil && editor?.busy == false && editor?.window?.attachedSheet == nil
        }
        if action == #selector(chooseFiles(_:)) { return !choosingFiles && editor?.busy != true && editor?.window?.attachedSheet == nil }
        return true
    }

    private func installMenus() {
        let main = NSMenu()
        func section(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            let menu = NSMenu(title: title)
            item.submenu = menu
            main.addItem(item)
            return menu
        }
        @discardableResult func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "",
                                    modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = target
            item.keyEquivalentModifierMask = modifiers
            menu.addItem(item)
            return item
        }
        func command(_ menu: NSMenu, _ title: String, _ name: String, _ key: String,
                     modifiers: NSEvent.ModifierFlags = .command) {
            add(menu, title, #selector(editorCommand(_:)), key, modifiers: modifiers, target: self).representedObject = name
        }

        let application = section("Aluminum")
        add(application, "Aluminum について", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), target: NSApp)
        application.addItem(.separator())
        add(application, "設定…", #selector(showSettings(_:)), ",", target: self)
        application.addItem(.separator())
        add(application, "Aluminum を隠す", #selector(NSApplication.hide(_:)), "h", target: NSApp)
        add(application, "ほかを隠す", #selector(NSApplication.hideOtherApplications(_:)), "h", modifiers: [.command, .option], target: NSApp)
        add(application, "すべてを表示", #selector(NSApplication.unhideAllApplications(_:)), target: NSApp)
        application.addItem(.separator())
        add(application, "Aluminum を終了", #selector(NSApplication.terminate(_:)), "q", target: NSApp)

        let file = section("ファイル")
        add(file, "新規ウィンドウ", #selector(newWindow(_:)), "n", modifiers: [.command, .shift], target: self)
        add(file, "開く…", #selector(chooseFiles(_:)), "o", target: self)
        file.addItem(.separator())
        add(file, "保存", #selector(save(_:)), "s", target: self)
        add(file, "名前をつけて保存…", #selector(saveAs(_:)), "s", modifiers: [.command, .shift], target: self)
        add(file, "タブを閉じる", #selector(closeTab(_:)), "w", target: self)
        add(file, "ウィンドウを閉じる", #selector(closeWindow(_:)), "w", modifiers: [.command, .shift], target: self)

        let edit = section("編集")
        command(edit, "取り消す", "undo", "z")
        command(edit, "やり直す", "redo", "z", modifiers: [.command, .shift])
        edit.addItem(.separator())
        add(edit, "カット", #selector(NSText.cut(_:)), "x")
        add(edit, "コピー", #selector(NSText.copy(_:)), "c")
        add(edit, "ペースト", #selector(NSText.paste(_:)), "v")
        add(edit, "すべて選択", #selector(NSText.selectAll(_:)), "a")
        edit.addItem(.separator())
        command(edit, "検索…", "find", "f")
        command(edit, "置換…", "replace", "f", modifiers: [.command, .option])
        edit.addItem(.separator())
        command(edit, "太字", "bold", "b")
        command(edit, "斜体", "italic", "i")
        command(edit, "リンク", "link", "k")

        let view = section("表示")
        command(view, "ソースモード", "source", "e")
        view.addItem(.separator())
        add(view, "文章を折り返す", #selector(toggleWrap(_:)), target: self)
        add(view, "本文の幅を制限する(全角40字程度)", #selector(toggleLimitWidth(_:)), target: self)
        add(view, "ミニマップ", #selector(toggleMinimap(_:)), target: self)
        add(view, "ステータスバー", #selector(toggleStatusBar(_:)), target: self)
        for (index, title) in ["常に表示", "ポインタを置いたときだけ表示"].enumerated() {
            let item = add(view, title, #selector(setStatusVisibility(_:)), target: self)
            item.tag = index
            item.indentationLevel = 1
        }
        view.addItem(.separator())
        add(view, "文字を拡大", #selector(zoomIn(_:)), "+", target: self)
        let equal = add(view, "文字を拡大", #selector(zoomIn(_:)), "=", target: self)
        equal.isHidden = true
        equal.allowsKeyEquivalentWhenHidden = true
        add(view, "文字を縮小", #selector(zoomOut(_:)), "-", target: self)
        add(view, "文字サイズを元に戻す", #selector(resetZoom(_:)), "0", target: self)
        view.addItem(.separator())
        add(view, "フルスクリーン", #selector(NSWindow.toggleFullScreen(_:)), "f", modifiers: [.command, .control])

        let windows = section("ウィンドウ")
        add(windows, "しまう", #selector(NSWindow.performMiniaturize(_:)), "m")
        windows.addItem(.separator())
        add(windows, "前のタブ", #selector(previousTab(_:)), "[", modifiers: [.command, .shift], target: self)
        add(windows, "次のタブ", #selector(nextTab(_:)), "]", modifiers: [.command, .shift], target: self)
        for index in 0..<9 {
            let item = add(windows, "\(index + 1) 番目のタブ", #selector(selectNumberedTab(_:)), String(index + 1), target: self)
            item.tag = index
        }
        windows.addItem(.separator())
        add(windows, "すべてを手前に移動", #selector(NSApplication.arrangeInFront(_:)), target: NSApp)
        NSApp.mainMenu = main
        NSApp.windowsMenu = windows
    }
}

// Settings that apply to every window. Values live in UserDefaults; AluminumApp
// owns the writes so the editors and this window stay in step.
@MainActor
private final class SettingsWindow: NSWindowController {
    private unowned let app: AluminumApp
    private let fontLabel = NSTextField(labelWithString: "")
    private let sizeField = NSTextField()
    private let sizeStepper = NSStepper()

    init(app: AluminumApp) {
        self.app = app
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 120),
                              styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = "設定"
        window.isReleasedWhenClosed = false
        super.init(window: window)

        let chooseFont = NSButton(title: "変更…", target: app, action: #selector(AluminumApp.showFonts(_:)))
        fontLabel.lineBreakMode = .byTruncatingTail
        sizeField.formatter = {
            let f = NumberFormatter(); f.minimum = 8; f.maximum = 72; f.maximumFractionDigits = 0; return f
        }()
        sizeField.target = self
        sizeField.action = #selector(sizeEdited(_:))
        sizeField.widthAnchor.constraint(equalToConstant: 48).isActive = true
        sizeStepper.minValue = 8
        sizeStepper.maxValue = 72
        sizeStepper.increment = 1
        sizeStepper.valueWraps = false
        sizeStepper.target = self
        sizeStepper.action = #selector(sizeStepped(_:))

        let fontRow = NSStackView(views: [fontLabel, chooseFont])
        let sizeRow = NSStackView(views: [sizeField, NSTextField(labelWithString: "pt"), sizeStepper])
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "本文のフォント:"), fontRow],
            [NSTextField(labelWithString: "文字の大きさ:"), sizeRow],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 12
        grid.columnSpacing = 8
        grid.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
            grid.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -28),
            fontLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 220),
        ])
        window.contentView = content
        window.center()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func refresh() {
        fontLabel.stringValue = app.fontDisplayName
        sizeField.integerValue = Int(app.fontSize)
        sizeStepper.integerValue = Int(app.fontSize)
    }

    @objc private func sizeEdited(_ sender: NSTextField) { app.changeSize(to: sender.doubleValue) }
    @objc private func sizeStepped(_ sender: NSStepper) { app.changeSize(to: sender.doubleValue) }
}
