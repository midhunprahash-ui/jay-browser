import AppKit
import WebKit
import JayCore
import Observation
import os

let signposter = OSSignposter(subsystem: "io.github.midhunprahash-ui.jay", category: "speed")
let log = Logger(subsystem: "io.github.midhunprahash-ui.jay", category: "app")

/// Everything the windows share.
@MainActor @Observable final class Browser {
    let store: MemoryStore
    var settings: Settings { didSet { if settings != oldValue { settingsChanged(oldValue) } } }
    var pausedUntil: Date?
    var earlier: [EarlierTab] = []
    var earlierLimit = 200
    var pageCount = 0
    var icons: [String: NSImage] = [:]
    let blocker = Blocker()
    let downloads = Downloads()
    let updates = Updates()
    /// Extensions need macOS 15.4. Nil before that.
    @ObservationIgnored private(set) lazy var extensionBox: AnyObject? = { if #available(macOS 15.4, *) { return Extensions(browser: self) }; return nil }()
    var windows: [WindowController] = []
    @ObservationIgnored lazy var pages = InternalPages(browser: self)
    @ObservationIgnored var allowLoopback = false
    @ObservationIgnored var releaseAfter: TimeInterval = 15 * 60
    /// Tabs closed with typed text in them stay alive for five minutes, so reopening loses nothing.
    @ObservationIgnored private var lingering: [UUID: (tab: Tab, until: Date)] = [:]
    /// Order of recent closes for Command-Shift-T, including pages that never reach the disk.
    @ObservationIgnored private var recentlyClosed: [Tab] = []
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var timers: [Timer] = []
    @ObservationIgnored private var iconMisses: Set<String> = []
    @ObservationIgnored var quitting = false
    /// Set by the screenshot run to show a given first-run screen.
    @ObservationIgnored var welcomeStep: Int?

    /// Test runs keep website data in memory: WebKit offers no way to choose its folder.
    @ObservationIgnored let websiteData: WKWebsiteDataStore = Home.isTest ? .nonPersistent() : .default()

    static let safariVersion: String = {
        let v = Bundle(path: "/Applications/Safari.app")?.infoDictionary?["CFBundleShortVersionString"] as? String
        return v ?? "\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion + 3).0"
    }()

    init() throws {
        store = try MemoryStore(folder: Home.folder)
        settings = (try? Data(contentsOf: Home.folder.appending(path: "settings.json"))).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
        blocker.onChange = { [weak self] in self?.eachTab { $0.applyBlocking() } }
    }

    func start() {
        applyAppearance()
        Task { await refreshEarlier(); await refreshCount() }
        let tick = Timer(timeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick(2) } }
        tick.tolerance = 0.5
        let sweep = Timer(timeInterval: 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.sweep() } }
        sweep.tolerance = 15
        timers = [tick, sweep]
        timers.forEach { RunLoop.main.add($0, forMode: .common) }
        Task.detached(priority: .utility) { [store] in
            try? await Task.sleep(for: .seconds(2))
            await store.recall.warm()
        }
        if !Home.isTest {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(25))
                guard let self, settings.blocking, settings.filterUpdates, blocker.isDue else { return }
                await blocker.update()
            }
        }
    }

    // MARK: Settings

    private func settingsChanged(_ old: Settings) {
        if let d = try? JSONEncoder().encode(settings) { Home.writePrivately(d, to: "settings.json") }
        if old.appearance != settings.appearance { applyAppearance() }
        if old.blocking != settings.blocking || old.unblockedSites != settings.unblockedSites { eachTab { $0.applyBlocking() } }
        if old.memoryEnabled != settings.memoryEnabled || old.excludedSites != settings.excludedSites || old.sensitiveSites != settings.sensitiveSites { eachTab { $0.updateMemoryStatus() } }
    }

    private func applyAppearance() {
        NSApp.appearance = switch settings.appearance { case .system: nil; case .light: NSAppearance(named: .aqua); case .dark: NSAppearance(named: .darkAqua) }
    }

    var policy: MemoryPolicy {
        var p = MemoryPolicy(excludedSites: settings.excludedSites, sensitiveSites: settings.sensitiveSites)
        p.enabled = settings.memoryEnabled; p.pausedUntil = pausedUntil; p.allowLoopback = allowLoopback
        return p
    }

    func pause(_ on: Bool) { pausedUntil = on ? Date().addingTimeInterval(3600) : nil; eachTab { $0.updateMemoryStatus() } }

    func isBlocking(_ host: String?) -> Bool {
        guard settings.blocking else { return false }
        return !settings.unblockedSites.contains { MemoryPolicy.host(host ?? "", matches: $0) }
    }

    // MARK: Windows and tabs

    func eachTab(_ f: (Tab) -> Void) { for w in windows { w.model.tabs.forEach(f) } }

    var keyWindow: WindowController? { windows.first { $0.window?.isKeyWindow == true } ?? windows.first { $0.window?.isMainWindow == true } ?? windows.last }

    @discardableResult
    func newWindow(isPrivate: Bool = false, frame: NSRect? = nil) -> WindowController {
        let w = WindowController(browser: self, isPrivate: isPrivate, frame: frame)
        windows.append(w)
        tell(.opened, w)
        w.show()
        return w
    }

    func windowClosed(_ w: WindowController) {
        guard !quitting else { return }
        for t in w.model.tabs { tell(.closed(windowToo: true), t, in: w.model); retire(t, from: w.model) }
        w.model.tabs = []
        windows.removeAll { $0 === w }
        tell(.closed, w)
        sessionChanged()
    }

    func open(_ urls: [URL]) {
        let w = windows.last { !$0.model.isPrivate } ?? newWindow()
        for u in urls { w.model.open(u, from: nil) }
        w.window?.makeKeyAndOrderFront(nil)
    }

    // MARK: Now to Earlier

    /// A tab leaves Now. If its page may be stored it becomes a row in Earlier.
    func retire(_ t: Tab, from m: WindowModel) {
        t.flushDwell()
        guard !m.isPrivate else { t.discard(); return }
        let keepsText = t.hasUnsavedText
        let state = t.diskState
        if t.mayStoreOnDisk, let u = t.liveURL {
            let row = EarlierTab(id: t.id, url: u.absoluteString, title: t.displayTitle, closedAt: Date(), lastActive: t.lastActive, scroll: t.scroll)
            earlier.removeAll { $0.url == row.url }
            earlier.insert(row, at: 0)
            Task { try? await store.close(row, state: state) }
        }
        if keepsText, t.webView != nil {
            t.quiet()
            lingering[t.id] = (t, Date().addingTimeInterval(300))
        } else {
            t.release(force: true)
        }
        recentlyClosed.append(t)
        if recentlyClosed.count > 25 { recentlyClosed.removeFirst() }
        sessionChanged()
    }

    func bringBack(_ e: EarlierTab, in m: WindowModel, select: Bool = true, anchor: String? = nil) {
        earlier.removeAll { $0.id == e.id }
        if let t = recentlyClosed.first(where: { $0.id == e.id }), t.owner == nil {
            recentlyClosed.removeAll { $0 === t }
            lingering[e.id] = nil
            Task { _ = try? await store.takeEarlier(e.id) }
            t.pendingAnchor = anchor
            m.insert(t, select: select)
            return
        }
        let t = Tab(browser: self, isPrivate: m.isPrivate, id: e.id)
        t.title = e.title; t.url = URL(string: e.url); t.scroll = e.scroll; t.restoreScroll = e.scroll; t.pendingAnchor = anchor
        t.loadIcon()
        Task {
            t.savedState = (try? await store.takeEarlier(e.id)) ?? nil
            m.insert(t, select: select)
        }
    }

    func reopenLast(in m: WindowModel) {
        if let t = recentlyClosed.last {
            if let e = earlier.first(where: { $0.id == t.id }) { bringBack(e, in: m) } else {
                recentlyClosed.removeLast(); lingering[t.id] = nil
                m.insert(t, select: true)
            }
        } else if let e = earlier.first { bringBack(e, in: m) }
    }

    func refreshEarlier() async { earlier = (try? await store.earlier(limit: earlierLimit)) ?? [] }
    func refreshCount() async { pageCount = (try? await store.stats().pages) ?? 0 }

    private func tick(_ s: Double) {
        guard NSApp.isActive || Home.isTest else { return }
        for w in windows where w.window?.occlusionState.contains(.visible) == true || Home.isTest { w.model.selected?.visibleTick(s) }
    }

    func sweep(now: Date = Date()) {
        if settings.updateNotice, !Home.isTest { Task { await updates.askIfDue() } }
        for (id, l) in lingering where l.until < now { l.tab.release(force: true); lingering[id] = nil }
        for w in windows {
            for t in w.model.tabs where t !== w.model.selected {
                let idle = now.timeIntervalSince(t.lastActive)
                Task {
                    if await t.isBusy() { return }
                    if let limit = settings.drift.seconds, idle > limit, !t.pinned, !w.model.isPrivate, t.owner === w.model, t !== w.model.selected { w.model.close(t) }
                    else if idle > releaseAfter, t !== w.model.selected { t.release() }
                }
            }
        }
    }

    // MARK: Forgetting

    @discardableResult
    func forget(_ scope: ForgetScope) async -> Int {
        let n = (try? await store.forget(scope)) ?? 0
        eachTab { t in t.wasForgotten(scope) }
        recentlyClosed.removeAll { t in lingering[t.id] == nil }
        if scope == .everything { recentlyClosed = []; lingering = [:]; icons = [:] }
        await refreshEarlier(); await refreshCount()
        saveSession()
        return n
    }

    // MARK: Icons

    func icon(for host: String) -> NSImage? { icons[host] }

    func loadIcon(host: String, from link: String?, isPrivate: Bool) async -> NSImage? {
        if let i = icons[host] { return i }
        if !isPrivate, let d = try? await store.icon(host), let i = NSImage(data: d) { icons[host] = i; return i }
        guard let link, let url = URL(string: link), ["http", "https"].contains(url.scheme ?? ""), !iconMisses.contains(link) else { return nil }
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 10; c.httpShouldSetCookies = false
        let session = URLSession(configuration: c)
        defer { session.finishTasksAndInvalidate() }
        guard let (d, r) = try? await session.data(from: url), (r as? HTTPURLResponse)?.statusCode == 200, d.count < 1_000_000, let raw = NSImage(data: d), raw.isValid else {
            iconMisses.insert(link); return nil
        }
        let small = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { raw.draw(in: $0); return true }
        guard let tiff = small.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]), let i = NSImage(data: png) else { return nil }
        if !isPrivate { icons[host] = i }
        return i
    }

    func keepIcon(_ i: NSImage, host: String) {
        guard let t = i.tiffRepresentation, let png = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) else { return }
        Task { try? await store.setIcon(png, host: host) }
    }

    // MARK: Session

    struct Session: Codable {
        struct Entry: Codable { var id: UUID; var url: String; var title: String; var pinned: Bool; var lastActive: Date; var scroll: Double; var state: Data? }
        struct Window: Codable { var frame: String; var tabs: [Entry]; var selected: UUID?; var column: Bool }
        var windows: [Window]
    }

    func sessionChanged() {
        guard saveTask == nil, !quitting else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            self?.saveTask = nil
            self?.saveSession()
        }
    }

    func saveSession() {
        let s = Session(windows: windows.filter { !$0.model.isPrivate }.map { w in
            Session.Window(frame: NSStringFromRect(w.window?.frame ?? .zero), tabs: w.model.tabs.compactMap { t in
                guard t.mayRestore, let u = t.liveURL else { return nil }
                return Session.Entry(id: t.id, url: u.absoluteString, title: t.displayTitle, pinned: t.pinned, lastActive: t.lastActive, scroll: t.scroll, state: t.diskState)
            }, selected: w.model.selectedID, column: w.model.columnVisible)
        })
        let e = PropertyListEncoder()
        e.outputFormat = .binary
        if let d = try? e.encode(s) { Home.writePrivately(d, to: "session.plist") }
    }

    func restoreSession() -> Bool {
        guard settings.restoreSession, let d = try? Data(contentsOf: Home.folder.appending(path: "session.plist")),
              let s = try? PropertyListDecoder().decode(Session.self, from: d), !s.windows.isEmpty else { return false }
        for w in s.windows {
            let c = newWindow(frame: NSRectFromString(w.frame))
            c.model.columnVisible = w.column
            c.model.tabs = w.tabs.map { e in
                let t = Tab(browser: self, isPrivate: false, id: e.id)
                t.url = URL(string: e.url); t.title = e.title; t.pinned = e.pinned; t.lastActive = e.lastActive; t.scroll = e.scroll
                t.savedState = e.state; t.restoreScroll = e.scroll; t.owner = c.model
                t.loadIcon()
                return t
            }
            // Only the tab in front loads. The others wait until you click them.
            for t in c.model.tabs { tell(.opened, t, in: c.model) }
            if let t = c.model.tabs.first(where: { $0.id == w.selected }) ?? c.model.tabs.first { c.model.select(t) }
        }
        return true
    }
}
