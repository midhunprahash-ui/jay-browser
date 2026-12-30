import AppKit
import SwiftUI
import JayCore
import UniformTypeIdentifiers

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    var browser: Browser!
    private var memoryWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var pending: [URL] = []
    private var asked: DispatchSourceSignal?
    static let launchedAt: Date = {
        // When the kernel started this process, so the figure includes loading the binary.
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&mib, 4, &info, &size, nil, 0)
        let t = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1e6)
    }()

    func applicationWillFinishLaunching(_ n: Notification) {
        NSApp.mainMenu = MainMenu.build()
        do { browser = try Browser() } catch {
            let a = NSAlert()
            a.messageText = "Jay cannot open its memory"; a.informativeText = "The file at \(Home.folder.path) could not be read. \(error)"
            a.runModal(); exit(1)
        }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        browser.start()
        // The installer asks a running Jay to quit this way, so tabs are saved as with Cmd-Q.
        signal(SIGTERM, SIG_IGN)
        asked = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        asked?.setEventHandler { NSApp.terminate(nil) }
        asked?.resume()
        if let mode = Harness.requested { Harness.run(mode, self); return }
        if !browser.restoreSession() { browser.newWindow() }
        let w = browser.windows[0]
        if !browser.settings.welcomed { w.model.welcome = true }
        browser.open(pending); pending = []
        if w.model.tabs.isEmpty, !w.model.welcome { w.model.openRecall() }
        let timing = ProcessInfo.processInfo.environment["JAY_TIMING"] != nil
        if !timing { NSApp.activate() }
        if timing {
            CATransaction.flush()
            DispatchQueue.main.async { print(String(format: "window visible after %.0f ms", Date().timeIntervalSince(Self.launchedAt) * 1000)); fflush(stdout); NSApp.terminate(nil) }
        }
    }

    func application(_ a: NSApplication, open urls: [URL]) {
        let ok = urls.filter { ["http", "https", "file"].contains($0.scheme?.lowercased() ?? "") }
        if browser.windows.isEmpty { pending += ok } else { browser.open(ok) }
    }

    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows v: Bool) -> Bool { if browser.windows.isEmpty { browser.newWindow().model.openRecall() }; return true }
    func applicationSupportsSecureRestorableState(_ a: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        guard browser.downloads.running.isEmpty || Harness.requested != nil else {
            let al = NSAlert()
            al.messageText = "A download is still running"; al.informativeText = "Quitting stops it."
            al.addButton(withTitle: "Keep Downloading"); al.addButton(withTitle: "Quit")
            if al.runModal() == .alertFirstButtonReturn { return .terminateCancel }
            return finish()
        }
        return finish()
    }
    private func finish() -> NSApplication.TerminateReply {
        browser.saveSession()
        browser.quitting = true
        return .terminateNow
    }

    // MARK: App-wide actions

    @objc func newWindow(_ s: Any?) { browser.newWindow().model.openRecall() }
    @objc func newPrivateWindow(_ s: Any?) { browser.newWindow(isPrivate: true).model.openRecall() }
    // With no window open these still have to work.
    @objc func newTab(_ s: Any?) { newWindow(s) }
    @objc func openRecall(_ s: Any?) { newWindow(s) }
    @objc func reopenTab(_ s: Any?) { browser.reopenLast(in: browser.newWindow().model) }

    private func panel(_ w: inout NSWindow?, _ title: String, _ v: some View, resizable: Bool) {
        if w == nil {
            let h = NSHostingController(rootView: v), n = NSWindow(contentViewController: h)
            n.title = title; n.isReleasedWhenClosed = false; n.tabbingMode = .disallowed
            n.styleMask = resizable ? [.titled, .closable, .miniaturizable, .resizable] : [.titled, .closable]
            n.center()
            w = n
        }
        w?.makeKeyAndOrderFront(nil)
    }
    var memoryPanel: NSWindow? { memoryWindow }
    var settingsPanel: NSWindow? { settingsWindow }
    @objc func showMemory(_ s: Any?) { panel(&memoryWindow, "Memory", MemoryView(browser: browser), resizable: true) }
    @objc func showSettings(_ s: Any?) { if settingsWindow == nil { settingsWindow = SettingsView.window(browser) }; settingsWindow?.makeKeyAndOrderFront(nil) }
    @objc func pauseMemory(_ s: Any?) { browser.pause(browser.pausedUntil == nil) }
    @objc func openFile(_ s: Any?) { let o = NSOpenPanel(); o.allowedContentTypes = [.html, .pdf, .image, .plainText, .webArchive]; if o.runModal() == .OK { browser.open(o.urls) } }
    @objc func showAbout(_ s: Any?) {
        NSApp.orderFrontStandardAboutPanel(options: [.credits: NSAttributedString(string: "The browser that remembers what you read.\nOpen source under MPL 2.0.", attributes: [.font: NSFont.systemFont(ofSize: 11)])])
    }

    @objc func importBookmarks(_ s: Any?) {
        let o = NSOpenPanel()
        o.allowedContentTypes = [.html]; o.message = "Choose the bookmarks file you exported from another browser."
        guard o.runModal() == .OK, let u = o.url else { return }
        Task { let (a, b) = await bringBookmarks(u); report(a, b) }
    }
    func bringBookmarks(_ u: URL) async -> (String, String) {
        guard let html = try? String(contentsOf: u, encoding: .utf8) else { return ("That file could not be read", "It does not look like a bookmarks file.") }
        return await bring(Importers.bookmarks(html: html), starred: true)
    }
    @objc func importHistory(_ s: Any?) {
        let o = NSOpenPanel()
        o.message = "Choose the file named History from a Chrome, Edge, Brave or Arc profile folder. Jay reads page titles and addresses only."
        o.showsHiddenFiles = true
        guard o.runModal() == .OK, let u = o.url else { return }
        Task { let (a, b) = await bringHistory(u); report(a, b) }
    }
    func bringHistory(_ u: URL) async -> (String, String) {
        guard let l = try? await Task.detached(operation: { try Importers.chromiumHistory(file: u) }).value else { return ("That file could not be read", "It does not look like a Chromium history file.") }
        return await bring(l, starred: false)
    }
    private func bring(_ l: [ImportedLink], starred: Bool) async -> (String, String) {
            let n = (try? await browser.store.importLinks(l, starred: starred, policy: browser.policy)) ?? 0
            await browser.refreshCount()
            return ("\(n.formatted()) \(starred ? "bookmarks" : "pages") imported", l.count > n ? "\((l.count - n).formatted()) were left out because they are private sites or have secrets in their address." : "They are in Recall now.")
    }
    private func report(_ a: String, _ b: String) { let al = NSAlert(); al.messageText = a; al.informativeText = b; al.runModal() }

    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        if i.action == #selector(pauseMemory) { i.title = browser.pausedUntil == nil ? "Pause Memory for an Hour" : "Resume Memory" }
        return true
    }
}

@MainActor enum MainMenu {
    static func build() -> NSMenu {
        let bar = NSMenu()
        func menu(_ t: String, _ items: [NSMenuItem]) -> NSMenu { let m = NSMenu(title: t); items.forEach(m.addItem); let i = NSMenuItem(); i.submenu = m; bar.addItem(i); return m }
        func item(_ t: String, _ a: Selector?, _ k: String = "", _ f: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem { let i = NSMenuItem(title: t, action: a, keyEquivalent: k); i.keyEquivalentModifierMask = f; i.tag = tag; return i }
        let sep = { NSMenuItem.separator() }
        typealias W = WindowController; typealias A = AppDelegate

        let services = item("Services", nil); services.submenu = NSMenu(); NSApp.servicesMenu = services.submenu
        _ = menu("Jay", [item("About Jay", #selector(A.showAbout)), sep(), item("Settings…", #selector(A.showSettings), ","), sep(), services, sep(), item("Hide Jay", #selector(NSApplication.hide), "h"),
                         item("Hide Others", #selector(NSApplication.hideOtherApplications), "h", [.command, .option]), item("Show All", #selector(NSApplication.unhideAllApplications)), sep(), item("Quit Jay", #selector(NSApplication.terminate), "q")])
        _ = menu("File", [item("New Tab", #selector(W.newTab), "t"), item("New Window", #selector(A.newWindow), "n"), item("New Private Window", #selector(A.newPrivateWindow), "n", [.command, .shift]), item("Open Location…", #selector(W.openLocation), "l"),
                          item("Open File…", #selector(A.openFile), "o"), sep(), item("Close Tab", #selector(W.closeTab), "w"), item("Close Window", #selector(NSWindow.performClose), "w", [.command, .shift]), item("Bring Back Last Tab", #selector(W.reopenTab), "t", [.command, .shift]),
                          sep(), item("Import Bookmarks…", #selector(A.importBookmarks)), item("Import History…", #selector(A.importHistory)), sep(), item("Print…", #selector(W.printPage), "p")])
        _ = menu("Edit", [item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "z", [.command, .shift]), sep(), item("Cut", #selector(NSText.cut), "x"), item("Copy", #selector(NSText.copy(_:)), "c"), item("Copy Address", #selector(W.copyAddress), "c", [.command, .shift]),
                          item("Paste", #selector(NSText.paste), "v"), item("Paste as Plain Text", #selector(NSTextView.pasteAsPlainText), "v", [.command, .option, .shift]), item("Select All", #selector(NSText.selectAll), "a"), sep(),
                          item("Find on Page…", #selector(W.findOnPage), "f"), item("Find Next", #selector(W.findNext), "g"), item("Find Previous", #selector(W.findPrevious), "g", [.command, .shift])])
        _ = menu("View", [item("Hide Column", #selector(W.toggleColumn), "\\"), sep(), item("Reload", #selector(W.reloadPage), "r"), item("Reload Without Cache", #selector(W.reloadFresh), "r", [.command, .shift]), item("Stop", #selector(W.stopLoad), "."), sep(),
                          item("Zoom In", #selector(W.zoomIn), "+"), item("Zoom Out", #selector(W.zoomOut), "-"), item("Actual Size", #selector(W.zoomReset), "0"), sep(), item("Reader", #selector(W.openReader), "r", [.command, .option]), sep(),
                          item("View Source", #selector(W.viewSource), "u", [.command, .option]), item("Web Inspector", #selector(W.openInspector), "i", [.command, .option]), sep(), item("Enter Full Screen", #selector(NSWindow.toggleFullScreen), "f", [.command, .control])])
        let go = [item("Back", #selector(W.goBackward), "["), item("Forward", #selector(W.goOnward), "]"), sep(), item("Next Tab", #selector(W.nextTab), "\t", .control), item("Previous Tab", #selector(W.previousTab), "\u{19}", [.control, .shift]), sep()]
        _ = menu("Tabs", go + (1...9).map { item($0 == 9 ? "Last Tab" : "Tab \($0)", #selector(W.pickTab), "\($0)", .command, tag: $0) } + [sep(), item("Pin Tab", #selector(W.togglePin), "p", [.command, .option])])
        _ = menu("Memory", [item("Recall…", #selector(W.openRecall), "k"), item("Star This Page", #selector(W.toggleStar), "d"), sep(), item("Show Memory", #selector(A.showMemory), "y"), item("Pause Memory for an Hour", #selector(A.pauseMemory))])
        NSApp.windowsMenu = menu("Window", [item("Minimize", #selector(NSWindow.performMiniaturize), "m"), item("Zoom", #selector(NSWindow.performZoom)), sep(), item("Bring All to Front", #selector(NSApplication.arrangeInFront))])
        NSApp.helpMenu = menu("Help", [])
        return bar
    }
}
