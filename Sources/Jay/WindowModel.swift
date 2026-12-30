import AppKit
import WebKit
import JayCore
import Observation

/// One window: its tabs, which one is in front, and what is open over the page.
@MainActor @Observable final class WindowModel {
    let browser: Browser
    let isPrivate: Bool
    var tabs: [Tab] = []
    var selectedID: UUID?
    var columnVisible = true
    var recall: RecallModel?
    var welcome = false
    var finding = false
    var findText = ""
    var findFailed = false
    var message: String?
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var anchors: [UUID: WeakView] = [:]
    @ObservationIgnored var onSelect: () -> Void = {}
    @ObservationIgnored lazy var privateData = WKWebsiteDataStore.nonPersistent()
    @ObservationIgnored private var messageTask: Task<Void, Never>?

    init(browser: Browser, isPrivate: Bool) { self.browser = browser; self.isPrivate = isPrivate }

    var selected: Tab? { tabs.first { $0.id == selectedID } }

    func select(_ t: Tab) {
        let old = selected
        if let old, old !== t { old.flushDwell(); old.lastActive = Date() }
        selectedID = t.id
        if old !== t { browser.tell(.activated(from: old), t, in: self) }
        t.wake()
        finding = false
        onSelect()
        browser.sessionChanged()
    }

    func insert(_ t: Tab, after: Tab? = nil, select s: Bool) {
        t.owner = self
        let firstLoose = tabs.firstIndex { !$0.pinned } ?? tabs.count
        if let after, let i = tabs.firstIndex(where: { $0 === after }) {
            // Beside its opener, after siblings opened just before it.
            var at = max(i + 1, firstLoose)
            while at < tabs.count, tabs[at].opener == after.id { at += 1 }
            t.opener = after.id
            tabs.insert(t, at: at)
        } else { tabs.insert(t, at: t.pinned ? firstLoose : firstLoose) }
        browser.tell(.opened, t, in: self)
        if s { select(t) } else { t.lastActive = Date(); browser.sessionChanged() }
    }

    @discardableResult
    func open(_ u: URL, from: Tab?, select s: Bool = true, anchor: String? = nil, typed: Bool = false) -> Tab {
        let t = Tab(browser: browser, isPrivate: isPrivate)
        t.owner = self
        t.url = u
        t.pendingAnchor = anchor
        t.cameFrom = from?.pageID
        insert(t, after: from, select: false)
        _ = t.makeWebView()
        Task { await browser.blocker.ready(); await browser.extensionsReady(); t.applyBlocking(); t.load(u, typed: typed && from == nil) }
        if s { select(t) }
        return t
    }

    func openInternal(_ u: URL) { let t = Tab(browser: browser, isPrivate: isPrivate); insert(t, after: selected, select: false); t.load(u); select(t) }

    func close(_ t: Tab) {
        guard let i = tabs.firstIndex(where: { $0 === t }) else { return }
        let wasSelected = t.id == selectedID
        tabs.remove(at: i)
        t.owner = nil
        browser.tell(.closed(windowToo: false), t, in: self)
        browser.retire(t, from: self)
        guard wasSelected else { return }
        // Go back to where you came from, otherwise to the neighbour.
        if let next = tabs.first(where: { $0.id == t.opener }) ?? (tabs.indices.contains(i) ? tabs[i] : tabs.last) { select(next) }
        else { selectedID = nil; onSelect(); browser.sessionChanged() }
    }

    func step(_ d: Int) {
        guard let i = tabs.firstIndex(where: { $0.id == selectedID }), tabs.count > 1 else { if let f = tabs.first { select(f) }; return }
        select(tabs[(i + d + tabs.count) % tabs.count])
    }

    func move(_ id: UUID, before target: UUID) {
        guard id != target, let a = tabs.firstIndex(where: { $0.id == id }), let b = tabs.firstIndex(where: { $0.id == target }), tabs[a].pinned == tabs[b].pinned else { return }
        let t = tabs.remove(at: a)
        tabs.insert(t, at: b)
        browser.tell(.moved(from: a), t, in: self)
        browser.sessionChanged()
    }

    func togglePin(_ t: Tab) {
        guard let i = tabs.firstIndex(where: { $0 === t }) else { return }
        tabs.remove(at: i)
        t.pinned.toggle()
        tabs.insert(t, at: tabs.firstIndex { !$0.pinned } ?? tabs.count)
        browser.tell(.pinned, t, in: self); browser.tell(.moved(from: i), t, in: self)
        browser.sessionChanged()
    }

    func toggleStar() {
        guard let t = selected, let u = t.liveURL, u.scheme?.hasPrefix("http") == true, !isPrivate else { NSSound.beep(); return }
        t.starred.toggle()
        let on = t.starred, title = t.displayTitle
        Task { try? await browser.store.setStar(u, title: title, on: on); await browser.refreshCount() }
        say(on ? "Kept. Find it under Starred in Memory." : "No longer starred.")
    }

    // MARK: Recall

    func openRecall(_ text: String = "", inNewTab: Bool = true) {
        if let r = recall { r.inNewTab = inNewTab; r.setText(text); r.focusCount += 1; return }
        recall = RecallModel(window: self, text: text, inNewTab: inNewTab)
    }

    func closeRecall() { recall = nil; if let w = selected?.webView { window?.makeFirstResponder(w) } }

    /// Opens an address from Recall, in this tab or a new one.
    func go(_ u: URL, inNewTab: Bool) {
        if !inNewTab, let t = selected { t.wake(); t.load(u, typed: true) } else { open(u, from: nil, typed: true) }
    }

    func openMemory(_ h: RecallHit, saved: Bool) {
        if saved { openInternal(InternalPages.savedURL(h.id, live: h.url)); return }
        guard let u = URL(string: h.url) else { return }
        let anchor = h.anchor
        if let t = tabs.first(where: { $0.liveURL.map(WebAddress.normalize) == h.url && !$0.isInternal }) { select(t); t.reveal(anchor); return }
        if let e = browser.earlier.first(where: { URL(string: $0.url).map(WebAddress.normalize) == h.url }) { browser.bringBack(e, in: self, anchor: anchor); return }
        open(u, from: nil, anchor: anchor)
    }

    // MARK: Find in page

    func find(backwards: Bool = false) {
        guard let w = selected?.webView, !findText.isEmpty else { findFailed = false; return }
        let c = WKFindConfiguration()
        c.backwards = backwards; c.wraps = true; c.caseSensitive = false
        Task { findFailed = await !((try? w.find(findText, configuration: c).matchFound) ?? false) }
    }

    // MARK: Messages and questions

    func say(_ s: String) {
        message = s
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: s, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        messageTask?.cancel()
        messageTask = Task { try? await Task.sleep(for: .seconds(4)); if !Task.isCancelled { message = nil } }
    }

    private func alert(_ title: String, _ text: String, _ buttons: [String]) -> NSAlert {
        let a = NSAlert()
        a.messageText = title; a.informativeText = String(text.prefix(2000))
        buttons.forEach { a.addButton(withTitle: $0) }
        return a
    }

    /// Returns the index of the button pressed.
    func ask(_ title: String, _ text: String, buttons: [String]) async -> Int {
        guard let window else { return buttons.count - 1 }
        return await alert(title, text, buttons).beginSheetModal(for: window).rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    func askText(_ title: String, _ text: String, start: String) async -> String? {
        guard let window else { return nil }
        let a = alert(title, text, ["OK", "Cancel"]), f = NSTextField(string: start)
        f.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        a.accessoryView = f; a.window.initialFirstResponder = f
        return await a.beginSheetModal(for: window) == .alertFirstButtonReturn ? f.stringValue : nil
    }

    func askSignIn(host: String, realm: String, again: Bool, secure: Bool) async -> (String, String)? {
        guard let window else { return nil }
        let a = alert("Sign in to \(host)", (again ? "That name or password was not accepted. " : "") + (realm.isEmpty ? "" : "The site says: \(realm). ") + (secure ? "" : "The password will be sent without encryption."), ["Sign In", "Cancel"])
        let u = NSTextField(frame: NSRect(x: 0, y: 30, width: 260, height: 24)), p = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        u.placeholderString = "Name"; p.placeholderString = "Password"; u.nextKeyView = p
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 54))
        box.addSubview(u); box.addSubview(p)
        a.accessoryView = box; a.window.initialFirstResponder = u
        return await a.beginSheetModal(for: window) == .alertFirstButtonReturn ? (u.stringValue, p.stringValue) : nil
    }

    /// mailto:, tel: and other links that belong to another app.
    func openElsewhere(_ u: URL, asked: Bool) {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: u), !["javascript", "file", "jay"].contains(u.scheme ?? "") else { return }
        let name = FileManager.default.displayName(atPath: app.path)
        Task {
            if asked, u.scheme == "mailto" { NSWorkspace.shared.open(u); return }
            if await ask("Open this link in \(name)?", u.absoluteString, buttons: ["Open", "Cancel"]) == 0 { NSWorkspace.shared.open(u) }
        }
    }
}
