import AppKit
import WebKit
import JayCore
import Observation

@MainActor @Observable final class Tab: NSObject, Identifiable {
    enum Memory: Equatable {
        case waiting, remembering, saved, off(MemoryVerdict.Reason)
        var isPaused: Bool { self == .off(.paused) || self == .off(.turnedOff) }
    }

    let id: UUID
    let isPrivate: Bool
    @ObservationIgnored unowned let browser: Browser
    @ObservationIgnored weak var owner: WindowModel?
    @ObservationIgnored var opener: UUID?

    var url: URL?
    var title = ""
    var icon: NSImage?
    var pinned = false
    var starred = false
    var isLoading = false
    var progress = 0.0
    var canGoBack = false
    var canGoForward = false
    var isPlaying = false
    var isSecure = false
    var memory = Memory.waiting
    var canRead = false
    /// False once the web view has been let go. The row stays.
    var isLive = false
    var lastActive = Date()

    @ObservationIgnored private(set) var webView: JayWebView?
    @ObservationIgnored var savedState: Data?
    @ObservationIgnored var scroll = 0.0
    @ObservationIgnored var restoreScroll: Double?
    @ObservationIgnored var pendingAnchor: String?
    @ObservationIgnored var hasUnsavedText = false
    /// Something was typed on some page of this tab, so WebKit's saved state may hold it. Such state never goes to disk.
    @ObservationIgnored fileprivate var stateHasSecrets = false
    @ObservationIgnored private var hasSecretField = false
    @ObservationIgnored private(set) var pageID: Int64?
    @ObservationIgnored var cameFrom: Int64?
    @ObservationIgnored fileprivate var typedAddress = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var seconds = 0.0
    @ObservationIgnored private var unflushed = 0.0
    @ObservationIgnored fileprivate var needsReading = false
    @ObservationIgnored private var lookedAt = false
    @ObservationIgnored var isProblemPage = false
    @ObservationIgnored private var showsExtension = false
    @ObservationIgnored fileprivate var failedURL: URL?
    @ObservationIgnored fileprivate var allowedInternal: URL?
    @ObservationIgnored fileprivate var restoring = false
    @ObservationIgnored fileprivate var playingFrames: Set<String> = []
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []
    @ObservationIgnored fileprivate var lastCrash: Date?
    @ObservationIgnored fileprivate var blockingApplied: Bool?
    @ObservationIgnored private var waitingForText: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored var context: (link: URL?, image: URL?, selection: String) = (nil, nil, "")

    init(browser: Browser, isPrivate: Bool, id: UUID = UUID()) {
        self.browser = browser; self.isPrivate = isPrivate; self.id = id
        super.init()
    }

    var liveURL: URL? { InternalPages.liveURL(url) ?? url }
    var isInternal: Bool { url?.scheme == "jay" }
    var isReader: Bool { isInternal && url?.host() == "reader" }
    var displayTitle: String {
        if !title.isEmpty { return title }
        let h = WebAddress.displayHost(url)
        return h.isEmpty ? (url?.lastPathComponent ?? "New tab") : h
    }

    // MARK: Web view

    func makeWebView(_ given: WKWebViewConfiguration? = nil) -> JayWebView {
        if let webView { return webView }
        var own: WKWebViewConfiguration?
        if #available(macOS 15.4, *), given == nil, !isPrivate, let url, Self.isExtensionPage(url) { own = browser.extensions?.configuration(for: url) }
        showsExtension = own != nil
        let c = given ?? own ?? WKWebViewConfiguration()
        if #available(macOS 15.4, *), given == nil, own == nil, !isPrivate { c.webExtensionController = browser.extensions?.controller }
        if given == nil, own == nil {
            c.websiteDataStore = isPrivate ? (owner?.privateData ?? .nonPersistent()) : browser.websiteData
            c.applicationNameForUserAgent = "Version/\(Browser.safariVersion) Safari/605.1.15"
            c.preferences.isElementFullscreenEnabled = true
            c.preferences.javaScriptCanOpenWindowsAutomatically = false
            c.preferences.setValue(true, forKey: "developerExtrasEnabled")
            c.setURLSchemeHandler(browser.pages, forURLScheme: "jay")
            c.upgradeKnownHostsToHTTPS = browser.settings.httpsUpgrade
        }
        // A popup's configuration shares its opener's controller. Each tab needs its own.
        let ucc = WKUserContentController()
        PageScripts.install(in: ucc)
        ucc.add(WeakHandler(self), contentWorld: PageScripts.world, name: "jay")
        c.userContentController = ucc

        let w = JayWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700), configuration: c)
        w.tab = self
        w.navigationDelegate = self; w.uiDelegate = self
        w.allowsBackForwardNavigationGestures = true
        w.allowsMagnification = true
        w.isInspectable = true
        w.underPageBackgroundColor = Theme.page
        webView = w
        isLive = true
        blockingApplied = nil
        applyBlocking()
        watch(w)
        return w
    }

    static func isExtensionPage(_ u: URL) -> Bool { u.scheme == "webkit-extension" }

    private func watch(_ w: WKWebView) {
        func on<V>(_ k: KeyPath<WKWebView, V>, _ f: @escaping @MainActor (Tab, WKWebView) -> Void) {
            observers.append(w.observe(k, options: [.new]) { [weak self] w, _ in MainActor.assumeIsolated { if let self, self.webView === w { f(self, w) } } })
        }
        on(\.title) { t, w in if let s = w.title, !s.isEmpty, !t.isProblemPage { t.title = s; t.browser.sessionChanged(); t.browser.tell(.title, t, in: t.owner) } }
        on(\.isLoading) { t, w in t.isLoading = w.isLoading; t.browser.tell(.loading, t, in: t.owner) }
        on(\.estimatedProgress) { t, w in t.progress = w.estimatedProgress }
        on(\.canGoBack) { t, w in t.canGoBack = w.canGoBack }
        on(\.canGoForward) { t, w in t.canGoForward = w.canGoForward }
        on(\.hasOnlySecureContent) { t, w in t.isSecure = w.hasOnlySecureContent }
        on(\.url) { t, w in t.addressChanged(w.url); t.browser.tell(.address, t, in: t.owner) }
    }

    /// Makes the web view if needed and starts whatever this tab should be showing.
    func wake() {
        lastActive = Date()
        guard webView == nil else { return }
        let w = makeWebView(), state = savedState, target = url
        savedState = nil
        Task {
            await browser.blocker.ready()
            await browser.extensionsReady()
            guard webView === w else { return }
            applyBlocking()
            restoring = true
            if let state { w.interactionState = state }
            // State WebKit cannot read leaves the view empty, so fall back to the address.
            if w.url == nil, !w.isLoading, w.backForwardList.currentItem == nil, let target { load(target) }
        }
    }

    func load(_ u: URL, typed: Bool = false, from: Int64? = nil) {
        url = u
        typedAddress = typed
        if let from { cameFrom = from }
        // An extension's page and a web page need different web views.
        let swap = webView != nil && showsExtension != Self.isExtensionPage(u)
        if swap { drop() }
        let w = makeWebView()
        if swap { applyBlocking(); owner?.onSelect() }
        if u.scheme == "jay" { allowedInternal = u }
        if u.isFileURL { w.loadFileURL(u, allowingReadAccessTo: u.deletingLastPathComponent()) } else { w.load(URLRequest(url: u)) }
    }

    /// Shows given HTML as if it came from this tab's address. For screenshots.
    func simulate(_ html: String) { if let url { makeWebView().loadSimulatedRequest(URLRequest(url: url), responseHTML: html) } }

    func reload() {
        guard let webView else { wake(); return }
        if isProblemPage, let u = failedURL { load(u) } else if webView.url == nil, let url { load(url) } else { webView.reload() }
    }

    /// Lets the web view go and keeps what is needed to bring it back.
    func release(force: Bool = false) {
        guard let w = webView, force || !hasUnsavedText else { return }
        flushDwell()
        savedState = isProblemPage ? nil : w.interactionState as? Data
        restoreScroll = scroll
        drop()
    }

    func discard() { savedState = nil; drop() }

    private func drop() {
        observers = []
        if let w = webView {
            w.stopLoading()
            w.navigationDelegate = nil; w.uiDelegate = nil
            w.configuration.userContentController.removeAllScriptMessageHandlers()
            w.removeFromSuperview()
        }
        webView = nil
        isLive = false; isLoading = false; isPlaying = false; canGoBack = false; canGoForward = false; playingFrames = []; hasUnsavedText = false; canRead = false
        generation += 1
    }

    func quiet() { webView?.removeFromSuperview(); webView?.pauseAllMediaPlayback(completionHandler: nil) }

    /// Playing, recording, downloading or holding typed text.
    func isBusy() async -> Bool {
        guard let w = webView else { return isPlaying }
        if hasUnsavedText || isPlaying || isLoading || browser.downloads.isDownloading(self) { return true }
        if w.cameraCaptureState != .none || w.microphoneCaptureState != .none || w.fullscreenState != .notInFullscreen { return true }
        return await w.requestMediaPlaybackState() == .playing
    }

    func applyBlocking() {
        guard let w = webView else { return }
        let c = w.configuration.userContentController
        c.removeAllContentRuleLists()
        let on = browser.isBlocking(liveURL?.host())
        if on { browser.blocker.lists.forEach(c.add) }
        blockingApplied = on
    }

    // MARK: What may reach the disk

    private var storedVerdict: MemoryVerdict {
        var p = browser.policy
        p.pausedUntil = nil; p.enabled = true  // Pausing stops reading pages. It does not lose your open tabs.
        return p.verdict(url: liveURL, isPrivate: isPrivate, hasSecretField: hasSecretField)
    }

    /// Whether closing this tab may leave a row in Earlier.
    var mayStoreOnDisk: Bool {
        if case .off(.paused) = memory { return false }
        if case .off(.turnedOff) = memory { return false }
        return storedVerdict == .remember
    }

    /// Open tabs come back after a restart. A local address is fine there, a bank is not.
    var mayRestore: Bool {
        if isPrivate { return false }
        switch storedVerdict { case .remember, .never(.localNetwork): return true; default: return url?.isFileURL == true }
    }

    var diskState: Data? {
        guard !stateHasSecrets, !isProblemPage, storedVerdict == .remember else { return nil }
        if let w = webView {
            let p = browser.policy
            var q = p
            q.pausedUntil = nil; q.enabled = true
            for i in w.backForwardList.backList + w.backForwardList.forwardList where i.url.scheme != "jay" {
                if q.verdict(url: i.url, isPrivate: false) != .remember { return nil }
            }
            return w.interactionState as? Data
        }
        return savedState
    }

    // MARK: Remembering

    func updateMemoryStatus() {
        switch browser.policy.verdict(url: url, isPrivate: isPrivate, hasSecretField: hasSecretField) {
        case .never(let r): memory = .off(r)
        case .remember: if case .off = memory { memory = pageID == nil ? .waiting : .remembering; needsReading = true }
        }
    }

    fileprivate func pageBegan(from: Int64?) {
        flushDwell()
        generation += 1
        pageID = nil; seconds = 0; needsReading = true; lookedAt = false; hasSecretField = false
        cameFrom = from
        memory = .waiting
        updateMemoryStatus()
    }

    private func addressChanged(_ u: URL?) {
        guard let u, !isProblemPage else { return }
        let old = url
        url = u
        updateStar()
        // An address that changes without a page load is a single-page app moving on.
        if let w = webView, !w.isLoading, let old, WebAddress.normalize(old) != WebAddress.normalize(u), lookedAt {
            pageBegan(from: pageID)
            look(after: 0.8)
        }
        browser.sessionChanged()
    }

    func updateStar() {
        guard !isPrivate, let u = liveURL else { return }
        Task { starred = (try? await browser.store.isStarred(u)) ?? false }
    }

    func js(_ s: String, _ args: [String: Any] = [:]) async -> Any? {
        guard let w = webView else { return nil }
        return try? await w.callAsyncJavaScript(s, arguments: args, in: nil, contentWorld: PageScripts.world)
    }

    /// A first look, soon after loading: icon, secret fields, and the visit itself.
    fileprivate func look(after delay: Double) {
        let g = generation
        Task {
            try? await Task.sleep(for: .seconds(delay))
            guard g == generation, let d = await js("return __jay.look()") as? [String: Any], g == generation else { return }
            lookedAt = true
            hasSecretField = d["secret"] as? Bool ?? false
            updateMemoryStatus()
            canRead = url?.scheme?.hasPrefix("http") == true
            fetchIcon(d["icon"] as? String)
            await recordVisit()
        }
    }

    private func recordVisit() async {
        guard case .remember = browser.policy.verdict(url: url, isPrivate: isPrivate, hasSecretField: hasSecretField), pageID == nil, let u = url else { return }
        let g = generation
        let id = try? await browser.store.visit(u, title: title, from: cameFrom)
        if g == generation { pageID = id }
        await browser.refreshCount()
    }

    private var isSearchResults: Bool {
        guard let u = url, let h = u.host() else { return false }
        return SearchEngine.allCases.contains { e in
            let s = e.searchURL("x")
            return s.host() == h && s.path() == u.path()
        }
    }

    /// Called every two seconds while this tab is in front.
    func visibleTick(_ s: Double) {
        lastActive = Date()
        guard webView != nil, !isProblemPage, !isInternal else { return }
        seconds += s; unflushed += s
        if unflushed >= 30 { flushDwell() }
        if seconds >= 4, needsReading, !isLoading, lookedAt { needsReading = false; Task { await read() } }
    }

    func read() async {
        guard case .remember = browser.policy.verdict(url: url, isPrivate: isPrivate, hasSecretField: hasSecretField) else { return }
        let g = generation
        let state = signposter.beginInterval("read page")
        defer { signposter.endInterval("read page", state) }
        guard let d = await js("return __jay.read()") as? [String: Any], g == generation, let s = d["url"] as? String, let u = URL(string: s) else { return }
        hasSecretField = d["secret"] as? Bool ?? false
        // Ask again: a sign-in form may have appeared since the first look.
        guard browser.policy.verdict(url: u, isPrivate: isPrivate, hasSecretField: hasSecretField) == .remember else { updateMemoryStatus(); return }
        await recordVisit()
        guard !isSearchResults, let text = d["text"] as? String else { return }
        memory = .remembering
        let c = PageCapture(url: u, title: d["title"] as? String ?? title, headings: d["headings"] as? String ?? "", byline: d["byline"] as? String ?? "",
                            canonical: d["canonical"] as? String, body: text)
        let store = browser.store
        let done = try? await Task.detached(priority: .utility) { try await store.remember(c) }.value
        guard g == generation else { return }
        if case .duplicate(let id)? = done { pageID = id }
        memory = done == nil || done == .empty ? .waiting : .saved
        waitingForText.forEach { $0.resume() }
        waitingForText = []
    }

    /// For the self-test: resolves after the next save.
    func nextSave() async { await withCheckedContinuation { waitingForText.append($0) } }

    func flushDwell() {
        let s = unflushed
        unflushed = 0
        guard s > 0, let pageID else { return }
        Task { try? await browser.store.addDwell(s, to: pageID) }
    }

    func wasForgotten(_ scope: ForgetScope) {
        // This tab's back list may name a page that has just been forgotten, so it stays off the disk from now on.
        stateHasSecrets = true
        let hit: Bool = switch scope {
        case .everything: true
        case .since(let d): lastActive >= d
        case .site(let s): MemoryPolicy.host(liveURL?.host() ?? "", matches: s)
        case .page(let k): liveURL.map { WebAddress.normalize($0) == k } ?? false
        }
        guard hit else { return }
        // Forgotten, and it stays forgotten until the page is opened again.
        pageID = nil; needsReading = false; unflushed = 0; generation += 1; cameFrom = nil
        if case .off = memory {} else { memory = .waiting }
        updateStar()
    }

    // MARK: Icons

    func loadIcon() {
        guard let h = liveURL?.host() else { return }
        Task { if let i = await browser.loadIcon(host: h, from: nil, isPrivate: isPrivate) { icon = i } }
    }

    private func fetchIcon(_ link: String?) {
        guard let h = url?.host() else { return }
        Task {
            guard let i = await browser.loadIcon(host: h, from: link, isPrivate: isPrivate) else { return }
            guard url?.host() == h else { return }
            icon = i
            if mayStoreOnDisk { browser.keepIcon(i, host: h) }
        }
    }

    // MARK: Actions

    fileprivate func revealAnchor() {
        guard let a = pendingAnchor, !a.isEmpty else { return }
        pendingAnchor = nil
        let g = generation
        Task {
            // Pages that build themselves with script may need a moment before the text is there.
            for wait in [0.05, 0.4, 0.8, 1.5, 2.5] {
                try? await Task.sleep(for: .seconds(wait))
                guard g == generation else { return }
                if await js("return __jay.reveal(a)", ["a": a]) as? Bool == true { revealed = true; return }
            }
            owner?.say("That passage is no longer on the live page. Option-Return opens the copy Jay saved.")
        }
    }
    @ObservationIgnored var revealed = false

    func reveal(_ anchor: String) { pendingAnchor = anchor; if webView != nil, !isLoading { revealAnchor() } else { wake() } }

    func openReader() {
        if isReader { webView?.goBack(); return }
        Task {
            guard let d = await js("return __jay.blocks()") as? [String: Any], let html = InternalPages.reader(d) else {
                owner?.say("There is no article to read on this page."); return
            }
            load(browser.pages.hold(html, kind: "reader", live: url))
        }
    }

    func viewSource() {
        guard let u = url, let owner else { return }
        Task {
            guard let s = await js("return document.documentElement.outerHTML") as? String else { return }
            let html = InternalPages.document(title: "Source of \(WebAddress.displayHost(u))", header: "<div class=note>The page as it stands now, after its scripts have run.</div>",
                                              body: "<pre>\(InternalPages.escape(String(s.prefix(3_000_000))))</pre>", wide: true)
            owner.openInternal(browser.pages.hold(html, kind: "source", live: u))
        }
    }

    func setZoom(_ z: Double) {
        guard let w = webView, let h = liveURL?.host() else { return }
        let v = min(5, max(0.3, z))
        w.pageZoom = v
        if !isPrivate { browser.settings.zoom[h] = abs(v - 1) < 0.01 ? nil : v }
    }
}

final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var tab: Tab?
    init(_ t: Tab) { tab = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { tab?.heard(m) }
}

extension Tab {
    fileprivate func heard(_ m: WKScriptMessage) {
        guard let d = m.body as? [String: Any], let kind = d["kind"] as? String else { return }
        switch kind {
        case "media":
            guard let f = d["frame"] as? String else { return }
            if d["playing"] as? Bool == true { playingFrames.insert(f) } else { playingFrames.remove(f) }
            isPlaying = !playingFrames.isEmpty
        case "typed":
            stateHasSecrets = true
            if d["keep"] as? Bool == true { hasUnsavedText = true }
        case "submitted": hasUnsavedText = false
        case "changed" where m.frameInfo.isMainFrame: needsReading = true
        case "context":
            context = ((d["link"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }, (d["image"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }, d["selection"] as? String ?? "")
        default: break
        }
    }
}

// MARK: - Navigation

extension Tab: WKNavigationDelegate {
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, preferences p: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        guard let u = a.request.url, let scheme = u.scheme?.lowercased() else { return (.cancel, p) }
        let main = a.targetFrame?.isMainFrame ?? true
        if scheme == "jay" {
            // Only Jay, the back button and a restored session may open Jay's own pages.
            let ok = main && (u == allowedInternal || restoring || a.navigationType == .backForward || a.navigationType == .reload)
            allowedInternal = nil
            return (ok ? .allow : .cancel, p)
        }
        if !["http", "https", "about", "blob", "data", "file", "webkit-extension"].contains(scheme) {
            if main || a.navigationType == .linkActivated { owner?.openElsewhere(u, asked: a.navigationType == .linkActivated) }
            return (.cancel, p)
        }
        if a.shouldPerformDownload { return (.download, p) }
        if a.navigationType == .linkActivated, a.modifierFlags.contains(.command) || a.buttonNumber == 4 {
            owner?.open(u, from: self, select: a.modifierFlags.contains(.shift))
            return (.cancel, p)
        }
        if main {
            if browser.isBlocking(u.host()) != blockingApplied {
                url = u
                applyBlocking()
            }
            if #available(macOS 15.2, *) {
                p.preferredHTTPSNavigationPolicy = browser.settings.httpsUpgrade && !WebAddress.isPrivateNetwork(u.host() ?? "") ? .automaticFallbackToHTTP : .keepAsRequested
            }
        }
        return (.allow, p)
    }

    func webView(_ w: WKWebView, decidePolicyFor r: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if let h = r.response as? HTTPURLResponse, h.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") == true { return .download }
        return r.canShowMIMEType ? .allow : .download
    }

    func webView(_ w: WKWebView, navigationAction: WKNavigationAction, didBecome d: WKDownload) { browser.downloads.adopt(d, from: self) }
    func webView(_ w: WKWebView, navigationResponse: WKNavigationResponse, didBecome d: WKDownload) {
        browser.downloads.adopt(d, from: self)
        // A tab opened only to download has nothing to show.
        if w.backForwardList.currentItem == nil { owner?.close(self) } else { url = w.url }
    }

    func webView(_ w: WKWebView, didCommit n: WKNavigation!) {
        let from = typedAddress ? nil : (pageID ?? cameFrom)
        typedAddress = false
        isProblemPage = failedURL != nil && w.url == failedURL && isProblemPage
        if !isProblemPage { failedURL = nil }
        url = w.url
        playingFrames = []; isPlaying = false; hasUnsavedText = false; canRead = false; revealed = false
        if icon != nil, let h = url?.host(), browser.icon(for: h) == nil { icon = nil }
        pageBegan(from: from)
        if isProblemPage { needsReading = false; memory = .off(.notWeb) }
        w.pageZoom = browser.settings.zoom[liveURL?.host() ?? ""] ?? 1
        updateStar()
    }

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        restoring = false
        if let t = w.title, !t.isEmpty { title = t } else if !isProblemPage { title = "" }
        browser.sessionChanged()
        guard !isProblemPage else { return }
        if let y = restoreScroll, y > 0, pendingAnchor == nil { w.evaluateJavaScript("if (scrollY < 2) scrollTo(0, \(y))", in: nil, in: PageScripts.world) }
        restoreScroll = nil
        if !isInternal { look(after: 0.5) }
        revealAnchor()
    }

    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { restoring = false; if (e as NSError).code != NSURLErrorCancelled { look(after: 0.5) } }

    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
        restoring = false
        let e = e as NSError
        // Cancelled, or handed over to a download.
        if e.code == NSURLErrorCancelled || (e.domain == "WebKitErrorDomain" && e.code == 102) { if w.url != nil { url = w.url }; return }
        problem(e, at: e.userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? url)
    }

    private func problem(_ e: NSError, at u: URL?) {
        guard let w = webView, let u else { return }
        isProblemPage = true; failedURL = u; url = u
        title = WebAddress.displayHost(u)
        w.loadSimulatedRequest(URLRequest(url: u), responseHTML: InternalPages.problem(e, url: u))
    }

    func webViewWebContentProcessDidTerminate(_ w: WKWebView) {
        log.error("web content process ended")
        if let l = lastCrash, Date().timeIntervalSince(l) < 20 { problem(NSError(domain: "Jay", code: -9999), at: url); return }
        lastCrash = Date()
        if owner?.selected === self { w.reload() } else { release(force: true) }
    }

    func webView(_ w: WKWebView, respondTo c: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let kind = c.protectionSpace.authenticationMethod
        guard [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM].contains(kind) else { return (.performDefaultHandling, nil) }
        guard c.previousFailureCount < 4, let owner, let got = await owner.askSignIn(host: c.protectionSpace.host, realm: c.protectionSpace.realm ?? "", again: c.previousFailureCount > 0, secure: c.protectionSpace.receivesCredentialSecurely) else {
            return (.cancelAuthenticationChallenge, nil)
        }
        stateHasSecrets = true
        return (.useCredential, URLCredential(user: got.0, password: got.1, persistence: .forSession))
    }
}

// MARK: - Dialogs, popups and permissions

extension Tab: WKUIDelegate {
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let owner else { return nil }
        let t = Tab(browser: browser, isPrivate: isPrivate)
        t.owner = owner
        t.cameFrom = pageID
        t.url = a.request.url
        let v = t.makeWebView(c)
        owner.insert(t, after: self, select: true)
        return v
    }

    func webViewDidClose(_ w: WKWebView) { owner?.close(self) }

    private func siteName(_ f: WKFrameInfo) -> String { f.securityOrigin.host.isEmpty ? "This page" : f.securityOrigin.host }

    func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo) async { _ = await owner?.ask("\(siteName(f)) says", m, buttons: ["OK"]) }
    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo) async -> Bool { await owner?.ask("\(siteName(f)) asks", m, buttons: ["OK", "Cancel"]) == 0 }
    func webView(_ w: WKWebView, runJavaScriptTextInputPanelWithPrompt m: String, defaultText: String?, initiatedByFrame f: WKFrameInfo) async -> String? {
        await owner?.askText("\(siteName(f)) asks", m, start: defaultText ?? "")
    }

    func webView(_ w: WKWebView, runOpenPanelWith p: WKOpenPanelParameters, initiatedByFrame f: WKFrameInfo) async -> [URL]? {
        guard let win = owner?.window else { return nil }
        let o = NSOpenPanel()
        o.allowsMultipleSelection = p.allowsMultipleSelection; o.canChooseDirectories = p.allowsDirectories
        return await o.beginSheetModal(for: win) == .OK ? o.urls : nil
    }

    func webView(_ w: WKWebView, decideMediaCapturePermissionsFor o: WKSecurityOrigin, initiatedBy f: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        let (what, key) = switch type { case .camera: ("camera", "camera"); case .microphone: ("microphone", "microphone"); default: ("camera and microphone", "both") }
        let k = "\(o.host) \(key)"
        if !isPrivate, let c = browser.settings.permissions[k] { return c == .allow ? .grant : .deny }
        guard let r = await owner?.ask("Let \(o.host) use your \(what)?", "You can change this later in Settings.", buttons: ["Don't Allow", "Allow Once", "Always Allow"]) else { return .deny }
        if r == 2, !isPrivate { browser.settings.permissions[k] = .allow }
        if r == 0, !isPrivate { browser.settings.permissions[k] = .deny }
        return r == 0 ? .deny : .grant
    }
}

// MARK: - Web view

/// Adds Jay's items to WebKit's own context menu.
final class JayWebView: WKWebView {
    weak var tab: Tab?

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard let tab else { return }
        let remove: Set<String> = ["WKMenuItemIdentifierDownloadLinkedFile", "WKMenuItemIdentifierDownloadImage", "WKMenuItemIdentifierDownloadMedia", "WKMenuItemIdentifierSearchWeb", "WKMenuItemIdentifierOpenLink"]
        var linkAt: Int?, imageAt: Int?
        for i in menu.items.reversed() {
            let id = i.identifier?.rawValue ?? ""
            if id == "WKMenuItemIdentifierOpenLinkInNewWindow" { i.title = "Open Link in New Tab" }
            if id == "WKMenuItemIdentifierOpenImageInNewWindow" { i.title = "Open Image in New Tab" }
            if remove.contains(id) { menu.removeItem(i) }
        }
        for (n, i) in menu.items.enumerated() {
            if i.identifier?.rawValue == "WKMenuItemIdentifierOpenLinkInNewWindow" { linkAt = n + 1 }
        }
        func item(_ t: String, _ s: Selector, _ u: Any) -> NSMenuItem { let i = NSMenuItem(title: t, action: s, keyEquivalent: ""); i.target = self; i.representedObject = u; return i }
        if let l = tab.context.link, let at = linkAt {
            menu.insertItem(item("Open Link in Background Tab", #selector(openBehind), l), at: at)
            menu.insertItem(item("Download Linked File", #selector(saveFile), l), at: at + 1)
        }
        for (n, i) in menu.items.enumerated() where i.identifier?.rawValue == "WKMenuItemIdentifierOpenImageInNewWindow" { imageAt = n + 1 }
        if let im = tab.context.image, let at = imageAt { menu.insertItem(item("Download Image", #selector(saveFile), im), at: at) }
        let sel = tab.context.selection.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sel.isEmpty, tab.context.link == nil {
            let short = sel.count > 24 ? sel.prefix(24) + "…" : Substring(sel)
            menu.insertItem(item("Find \u{201C}\(short)\u{201D} in What You Read", #selector(recallText), sel), at: 0)
            menu.insertItem(item("Search \(tab.browser.settings.searchEngine.name) for \u{201C}\(short)\u{201D}", #selector(searchText), sel), at: 1)
            menu.insertItem(.separator(), at: 2)
        }
    }

    @objc private func openBehind(_ i: NSMenuItem) { if let u = i.representedObject as? URL { tab?.owner?.open(u, from: tab, select: false) } }
    @objc private func saveFile(_ i: NSMenuItem) {
        guard let u = i.representedObject as? URL, let tab else { return }
        startDownload(using: URLRequest(url: u)) { d in tab.browser.downloads.adopt(d, from: tab) }
    }
    @objc private func searchText(_ i: NSMenuItem) { if let s = i.representedObject as? String, let tab { tab.owner?.open(tab.browser.settings.searchEngine.searchURL(s), from: tab) } }
    @objc private func recallText(_ i: NSMenuItem) { if let s = i.representedObject as? String { tab?.owner?.openRecall(s) } }
}
