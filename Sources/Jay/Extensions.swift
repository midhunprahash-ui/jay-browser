import AppKit
import WebKit
import JayCore
import Observation

/// Browser extensions, run by WebKit. An extension gets what its permissions say and nothing of Jay's own:
/// no private windows, no memory, no saved copies, no files.
@available(macOS 15.4, *)
@MainActor @Observable final class Extensions: NSObject, WKWebExtensionControllerDelegate {
    struct Entry: Codable, Identifiable, Equatable {
        var id: UUID, name: String, version: String, file: String, on: Bool
        /// What the person agreed to. Only these are granted.
        var permissions: [String], sites: [String]
    }

    private(set) var entries: [Entry] = []
    private(set) var problems: [UUID: String] = [:]
    /// Goes up when a button changes its picture or badge.
    private(set) var changes = 0
    @ObservationIgnored let controller: WKWebExtensionController
    @ObservationIgnored private(set) var contexts: [UUID: WKWebExtensionContext] = [:]
    @ObservationIgnored private unowned let browser: Browser
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private(set) var shown: (id: UUID, action: WKWebExtension.Action)?
    /// Tests answer questions here.
    @ObservationIgnored var answer: ((String, String) -> Bool)?
    static let folder = Home.folder.appending(path: "Extensions", directoryHint: .isDirectory)

    init(browser: Browser) {
        self.browser = browser
        // Test runs keep what extensions store in memory, like website data.
        let c: WKWebExtensionController.Configuration = Home.isTest ? .nonPersistent() : .default()
        c.defaultWebsiteDataStore = browser.websiteData
        controller = WKWebExtensionController(configuration: c)
        super.init()
        controller.delegate = self
        entries = (try? Data(contentsOf: Home.folder.appending(path: "extensions.json"))).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        starting = Task { for e in entries where e.on { await start(e) } }
    }

    /// Pages wait for this, so that an extension is there before the first page it should change.
    func ready() async { await starting?.value }

    var running: [Entry] { entries.filter { $0.on && contexts[$0.id] != nil } }
    private func save() { if let d = try? JSONEncoder().encode(entries) { Home.writePrivately(d, to: "extensions.json") } }
    private func id(_ c: WKWebExtensionContext) -> UUID? { contexts.first { $0.value === c }?.key }

    // MARK: Add, turn on and off, remove

    /// Copies the extension, says what it wants, and loads it only after a yes. Returns nil after a no.
    @discardableResult
    func add(_ source: URL, over window: NSWindow?) async throws -> Entry? {
        let new = UUID(), dir = Self.folder
        let isFolder = (try? source.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        let copy = dir.appending(path: new.uuidString + (isFolder ? "" : ".zip"))
        try await Task.detached {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if isFolder { try ExtensionPackage.check(folder: source); try FileManager.default.copyItem(at: source, to: copy) }
            else { try ExtensionPackage.zip(from: Data(contentsOf: source)).write(to: copy) }
        }.value
        do {
            let x = try await WKWebExtension(resourceBaseURL: copy)
            guard let name = x.displayName, !name.isEmpty else { throw ExtensionPackage.Problem.notAnArchive }
            let old = entries.first { $0.name == name }
            let permissions = x.requestedPermissions.map(\.rawValue).filter { $0 != "nativeMessaging" }.sorted(), sites = x.allRequestedMatchPatterns.map(\.string).sorted()
            guard await confirm("Add \(name)\(x.displayVersion.map { " " + $0 } ?? "")?", Self.explain(x, permissions, sites, replaces: old), icon: x.icon(for: CGSize(width: 64, height: 64)), yes: old == nil ? "Add Extension" : "Replace", over: window) else {
                try? FileManager.default.removeItem(at: copy)
                return nil
            }
            if let old { stop(old.id); delete(old) }
            let e = Entry(id: old?.id ?? new, name: name, version: x.displayVersion ?? "", file: copy.lastPathComponent, on: true, permissions: permissions, sites: sites)
            if let i = entries.firstIndex(where: { $0.id == e.id }) { entries[i] = e } else { entries.append(e) }
            save()
            await start(e, x)
            return e
        } catch { try? FileManager.default.removeItem(at: copy); throw error }
    }

    private static func explain(_ x: WKWebExtension, _ permissions: [String], _ sites: [String], replaces: Entry?) -> String {
        let can = ExtensionPackage.words(permissions: permissions, sites: sites)
        let missing = ExtensionPackage.missing((x.manifest["permissions"] as? [Any] ?? []).compactMap { $0 as? String })
        var s = can.isEmpty ? "It does not ask to see any pages." : "It will be able to:\n" + can.map { "•  " + $0 }.joined(separator: "\n")
        s += "\n\nIt cannot see private windows or what Jay remembers. Jay has not checked this extension, so add it only if you trust where it came from."
        if !missing.isEmpty { s += "\n\nParts of it may not work, because Jay does not offer: \(missing.joined(separator: ", "))." }
        if let r = replaces { s += "\n\nThis replaces version \(r.version), and keeps its settings." }
        return s
    }

    func set(_ id: UUID, on: Bool) async {
        guard let i = entries.firstIndex(where: { $0.id == id }), entries[i].on != on else { return }
        entries[i].on = on
        save()
        if on { await start(entries[i]) } else { stop(id) }
    }

    /// Takes away the extension, its files and everything it stored.
    func remove(_ id: UUID) async {
        guard let e = entries.first(where: { $0.id == id }) else { return }
        if contexts[id] == nil { await start(e) }  // Its data can only be found while it is loaded.
        if let c = contexts[id] {
            let all = WKWebExtensionController.allExtensionDataTypes
            if let r = await controller.dataRecord(ofTypes: all, for: c) { await controller.removeData(ofTypes: all, from: [r]) }
        }
        stop(id)
        entries.removeAll { $0.id == id }
        problems[id] = nil
        delete(e)
        save()
    }

    private func delete(_ e: Entry) { if !e.file.isEmpty, !e.file.contains("/") { try? FileManager.default.removeItem(at: Self.folder.appending(path: e.file)) } }

    private func start(_ e: Entry, _ loaded: WKWebExtension? = nil) async {
        problems[e.id] = nil
        do {
            let x: WKWebExtension
            if let loaded { x = loaded } else { x = try await WKWebExtension(resourceBaseURL: Self.folder.appending(path: e.file)) }
            let c = WKWebExtensionContext(for: x)
            // The same every time, or WebKit would lose what the extension stored.
            c.uniqueIdentifier = e.id.uuidString
            c.baseURL = URL(string: "webkit-extension://\(e.id.uuidString.lowercased())")!
            c.isInspectable = true
            // WebKit counts the in-memory store of a test run as private. Real private windows never get the controller.
            c.hasAccessToPrivateData = Home.isTest
            for p in e.permissions { c.setPermissionStatus(.grantedExplicitly, for: WKWebExtension.Permission(rawValue: p)) }
            for s in e.sites { if let p = try? WKWebExtension.MatchPattern(string: s) { c.setPermissionStatus(.grantedExplicitly, for: p) } }
            if let files = try? WKWebExtension.MatchPattern(string: "file:///*") { c.setPermissionStatus(.deniedExplicitly, for: files) }
            contexts[e.id] = c
            try controller.load(c)
            if let w = c.errors.first ?? x.errors.first { problems[e.id] = w.localizedDescription }
        } catch {
            contexts[e.id] = nil
            problems[e.id] = "It could not be started. \(error.localizedDescription)"
        }
        changes += 1
    }

    private func stop(_ id: UUID) {
        guard let c = contexts[id] else { return }
        browser.eachTab { t in if t.url.map({ self.owns(c, $0) }) == true { t.owner?.close(t) } }
        if shown?.id == id { shown?.action.closePopup(); shown = nil }
        try? controller.unload(c)
        contexts[id] = nil
        changes += 1
    }

    // MARK: Pages

    private func owns(_ c: WKWebExtensionContext, _ u: URL) -> Bool { u.scheme == c.baseURL.scheme && u.host() == c.baseURL.host() }
    /// Where an extension may send a tab.
    fileprivate func mayOpen(_ u: URL, _ c: WKWebExtensionContext) -> Bool { ["http", "https"].contains(u.scheme?.lowercased() ?? "") || u.absoluteString == "about:blank" || owns(c, u) }
    /// An extension's own page needs the web view settings that belong to it.
    func configuration(for u: URL) -> WKWebViewConfiguration? { contexts.values.first { owns($0, u) }?.webViewConfiguration }

    // MARK: Buttons

    func hasButton(_ e: Entry) -> Bool { contexts[e.id].map { c in ["action", "browser_action", "page_action"].contains { c.webExtension.manifest[$0] != nil } } ?? false }
    func action(_ e: Entry, _ t: Tab?) -> WKWebExtension.Action? { contexts[e.id]?.action(for: t.flatMap { $0.isPrivate ? nil : $0 }) }
    /// A second press closes the popup, like any toolbar button.
    func press(_ e: Entry, _ t: Tab?) {
        if let s = shown, s.action.popupPopover?.isShown == true { s.action.closePopup(); shown = nil; if s.id == e.id { return } }
        contexts[e.id]?.performAction(for: t.flatMap { $0.isPrivate ? nil : $0 })
    }
    func hasOptions(_ e: Entry) -> Bool { contexts[e.id]?.optionsPageURL != nil }
    func openOptions(_ e: Entry) {
        guard let u = contexts[e.id]?.optionsPageURL else { return }
        let w = browser.windows.last { !$0.model.isPrivate } ?? browser.newWindow()
        w.model.open(u, from: nil)
        w.window?.makeKeyAndOrderFront(nil)
    }
    func runCommand(_ e: NSEvent) -> Bool { contexts.values.contains { $0.performCommand(for: e) } }

    func webExtensionController(_ controller: WKWebExtensionController, didUpdate action: WKWebExtension.Action, forExtensionContext context: WKWebExtensionContext) { changes += 1 }

    func webExtensionController(_ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let pop = action.popupPopover, let w = front, let id = id(context) else { return completionHandler(CocoaError(.featureUnsupported)) }
        let v = w.anchor(for: id)
        pop.show(relativeTo: v.bounds, of: v, preferredEdge: v.isFlipped ? .maxY : .minY)
        shown = (id, action)
        completionHandler(nil)
    }

    // MARK: Windows and tabs, as WebKit asks for them

    private var front: WindowController? { browser.keyWindow.flatMap { $0.model.isPrivate ? nil : $0 } ?? browser.windows.last { !$0.model.isPrivate } }

    func webExtensionController(_ controller: WKWebExtensionController, openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        let all = browser.windows.filter { !$0.model.isPrivate }
        return all.filter { $0 === front } + all.filter { $0 !== front }
    }
    func webExtensionController(_ controller: WKWebExtensionController, focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        // While a private window is in front, extensions are told that none is.
        browser.keyWindow?.model.isPrivate == true ? nil : front
    }

    func webExtensionController(_ controller: WKWebExtensionController, openNewWindowUsing configuration: WKWebExtension.WindowConfiguration, for extensionContext: WKWebExtensionContext, completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void) {
        guard !configuration.shouldBePrivate, configuration.tabURLs.allSatisfy({ mayOpen($0, extensionContext) }) else { return completionHandler(nil, CocoaError(.featureUnsupported)) }
        let w = browser.newWindow()
        for u in configuration.tabURLs.isEmpty ? [URL(string: "about:blank")!] : configuration.tabURLs { w.model.open(u, from: nil) }
        completionHandler(w, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration, for extensionContext: WKWebExtensionContext, completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        let u = configuration.url ?? URL(string: "about:blank")!
        guard mayOpen(u, extensionContext) else { return completionHandler(nil, CocoaError(.featureUnsupported)) }
        let w = configuration.window as? WindowController ?? front ?? browser.newWindow()
        guard !w.model.isPrivate else { return completionHandler(nil, CocoaError(.featureUnsupported)) }
        let t = w.model.open(u, from: configuration.parentTab as? Tab, select: configuration.shouldBeActive)
        if configuration.shouldBePinned { w.model.togglePin(t) }
        completionHandler(t, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, openOptionsPageFor extensionContext: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        if let e = entries.first(where: { $0.id == id(extensionContext) }) { openOptions(e) }
        completionHandler(nil)
    }

    // MARK: Asking for more later

    private func confirm(_ title: String, _ text: String, icon: NSImage?, yes: String, over window: NSWindow?) async -> Bool {
        if let answer { return answer(title, text) }
        let a = NSAlert()
        a.messageText = title; a.informativeText = text
        if let icon { a.icon = icon }
        a.addButton(withTitle: yes); a.addButton(withTitle: "Cancel")
        // Return should not agree to this by accident.
        a.buttons[0].keyEquivalent = ""
        if let window { return await a.beginSheetModal(for: window) == .alertFirstButtonReturn }
        return a.runModal() == .alertFirstButtonReturn
    }

    private func askMore(_ c: WKWebExtensionContext, _ can: [String]) async -> Bool {
        guard let i = id(c), let e = entries.first(where: { $0.id == i }), !can.isEmpty else { return false }
        return await confirm("\(e.name) asks for more", "It would also be able to:\n" + can.map { "•  " + $0 }.joined(separator: "\n"), icon: c.webExtension.icon(for: CGSize(width: 64, height: 64)), yes: "Allow", over: front?.window)
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissions permissions: Set<WKWebExtension.Permission>, in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        let want = permissions.filter { $0.rawValue != "nativeMessaging" }, names = want.map(\.rawValue)
        Task {
            let words = ExtensionPackage.words(permissions: names, sites: [])
            // Things like storage need no question.
            guard !want.isEmpty else { return completionHandler([], nil) }
            guard words.isEmpty ? true : await askMore(extensionContext, words) else { return completionHandler([], nil) }
            if let i = entries.firstIndex(where: { $0.id == id(extensionContext) }) { entries[i].permissions = Array(Set(entries[i].permissions + names)).sorted(); save() }
            completionHandler(want, nil)
        }
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>, in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
        let names = matchPatterns.map(\.string)
        Task {
            guard await askMore(extensionContext, ExtensionPackage.words(permissions: [], sites: names)) else { return completionHandler([], nil) }
            if let i = entries.firstIndex(where: { $0.id == id(extensionContext) }) { entries[i].sites = Array(Set(entries[i].sites + names)).sorted(); save() }
            completionHandler(matchPatterns, nil)
        }
    }

    /// One page at a time, and only until Jay quits.
    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionToAccess urls: Set<URL>, in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Set<URL>, Date?) -> Void) {
        let web = urls.filter { ["http", "https"].contains($0.scheme ?? "") }
        Task {
            guard !web.isEmpty, await askMore(extensionContext, ["Read and change pages on " + Set(web.compactMap { $0.host() }).sorted().joined(separator: ", ")]) else { return completionHandler([], nil) }
            completionHandler(web, nil)
        }
    }
}

// MARK: What an extension can learn about a tab

/// Jay's own pages, such as a saved copy or the reader, look like an empty tab.
@available(macOS 15.4, *)
extension Tab: WKWebExtensionTab {
    private static var no: any Error { CocoaError(.featureUnsupported) }

    func window(for c: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { owner?.window?.windowController as? WindowController }
    func indexInWindow(for c: WKWebExtensionContext) -> Int { owner?.tabs.firstIndex { $0 === self } ?? NSNotFound }
    func parentTab(for c: WKWebExtensionContext) -> (any WKWebExtensionTab)? { opener.flatMap { o in owner?.tabs.first { $0.id == o } } }
    func webView(for c: WKWebExtensionContext) -> WKWebView? { isInternal || isPrivate ? nil : webView }
    func title(for c: WKWebExtensionContext) -> String? { isInternal || isPrivate ? "" : displayTitle }
    func url(for c: WKWebExtensionContext) -> URL? { isInternal || isPrivate ? nil : url }
    func isPinned(for c: WKWebExtensionContext) -> Bool { pinned }
    func isPlayingAudio(for c: WKWebExtensionContext) -> Bool { isPlaying }
    func isLoadingComplete(for c: WKWebExtensionContext) -> Bool { !isLoading }
    func isSelected(for c: WKWebExtensionContext) -> Bool { owner?.selected === self }
    func shouldGrantPermissionsOnUserGesture(for c: WKWebExtensionContext) -> Bool { !isInternal && !isPrivate }
    func shouldBypassPermissions(for c: WKWebExtensionContext) -> Bool { false }
    func setPinned(_ on: Bool, for c: WKWebExtensionContext, completionHandler done: @escaping ((any Error)?) -> Void) { if pinned != on { owner?.togglePin(self) }; done(nil) }
    func loadURL(_ u: URL, for c: WKWebExtensionContext, completionHandler done: @escaping ((any Error)?) -> Void) {
        guard !isPrivate, browser.extensions?.mayOpen(u, c) == true else { return done(Self.no) }
        load(u); done(nil)
    }
    func reload(fromOrigin: Bool, for c: WKWebExtensionContext, completionHandler done: @escaping ((any Error)?) -> Void) { if fromOrigin { _ = webView?.reloadFromOrigin() } else { reload() }; done(nil) }
    func activate(for c: WKWebExtensionContext, completionHandler done: @escaping ((any Error)?) -> Void) { owner?.select(self); done(nil) }
    func close(for c: WKWebExtensionContext, completionHandler done: @escaping ((any Error)?) -> Void) { owner?.close(self); done(nil) }
    func duplicate(using k: WKWebExtension.TabConfiguration, for c: WKWebExtensionContext, completionHandler done: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        guard let url, !isInternal, let owner else { return done(nil, Self.no) }
        done(owner.open(url, from: self, select: k.shouldBeActive), nil)
    }
}

@available(macOS 15.4, *)
extension WindowController: WKWebExtensionWindow {
    func tabs(for c: WKWebExtensionContext) -> [any WKWebExtensionTab] { model.isPrivate ? [] : model.tabs }
    func activeTab(for c: WKWebExtensionContext) -> (any WKWebExtensionTab)? { model.isPrivate ? nil : model.selected }
    func isPrivate(for c: WKWebExtensionContext) -> Bool { model.isPrivate }
    func windowType(for c: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    func windowState(for c: WKWebExtensionContext) -> WKWebExtension.WindowState { window?.isMiniaturized == true ? .minimized : window?.styleMask.contains(.fullScreen) == true ? .fullscreen : .normal }
    func frame(for c: WKWebExtensionContext) -> CGRect { window?.frame ?? .null }
    func screenFrame(for c: WKWebExtensionContext) -> CGRect { window?.screen?.frame ?? .null }
    func focus(for c: WKWebExtensionContext, completionHandler done: @escaping ((any Error)?) -> Void) { window?.makeKeyAndOrderFront(nil); done(nil) }
    func close(for c: WKWebExtensionContext, completionHandler done: @escaping ((any Error)?) -> Void) { window?.performClose(nil); done(nil) }
}

// MARK: Telling extensions what happened

enum TabEvent { case opened, closed(windowToo: Bool), activated(from: Tab?), moved(from: Int), title, address, loading, pinned, sound }

extension Browser {
    @available(macOS 15.4, *) var extensions: Extensions? { extensionBox as? Extensions }

    func extensionsReady() async { if #available(macOS 15.4, *) { await extensions?.ready() } }

    func tell(_ e: TabEvent, _ t: Tab, in m: WindowModel?) {
        guard #available(macOS 15.4, *), !t.isPrivate, let x = extensions, !x.contexts.isEmpty else { return }
        let c = x.controller
        switch e {
        case .opened: c.didOpenTab(t)
        case .closed(let w): c.didCloseTab(t, windowIsClosing: w)
        case .activated(let old): c.didActivateTab(t, previousActiveTab: old)
        case .moved(let i): c.didMoveTab(t, from: i, in: nil)
        case .title: c.didChangeTabProperties(.title, for: t)
        case .address: c.didChangeTabProperties(.URL, for: t)
        case .loading: c.didChangeTabProperties(.loading, for: t)
        case .pinned: c.didChangeTabProperties(.pinned, for: t)
        case .sound: c.didChangeTabProperties(.playingAudio, for: t)
        }
    }

    enum WindowEvent { case opened, closed, focused }
    func tell(_ e: WindowEvent, _ w: WindowController) {
        guard #available(macOS 15.4, *), let x = extensions, !x.contexts.isEmpty else { return }
        if w.model.isPrivate { if e == .focused { x.controller.didFocusWindow(nil) }; return }
        switch e { case .opened: x.controller.didOpenWindow(w); case .closed: x.controller.didCloseWindow(w); case .focused: x.controller.didFocusWindow(w) }
    }
}
