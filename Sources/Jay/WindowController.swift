import AppKit
import SwiftUI
import WebKit
import JayCore

/// Lays the pieces out by hand: column, bar, page, and whatever sits on top.
@MainActor final class RootView: NSView {
    let column: NSView, bar: NSView, page = PageBox(), grip = Grip()
    var over: [NSView] = []
    var columnWidth: CGFloat = 240 { didSet { needsLayout = true } }
    var columnShown = true
    var onLayout: () -> Void = {}

    init(column: NSView, bar: NSView) {
        self.column = column; self.bar = bar
        super.init(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        wantsLayer = true
        for v in [column, page, bar, grip] { addSubview(v) }
        grip.moved = { [weak self] x in guard let self else { return }; columnWidth = min(420, max(180, x)) }
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Theme.paper.cgColor }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true; page.needsDisplay = true }

    override func layout() {
        super.layout()
        let w = columnShown ? columnWidth : 0, b = bounds
        column.frame = NSRect(x: w - columnWidth, y: 0, width: columnWidth, height: b.height)
        column.isHidden = !columnShown
        bar.frame = NSRect(x: w, y: 0, width: b.width - w, height: 44)
        let inset: CGFloat = 8, left = columnShown ? w : inset
        page.frame = NSRect(x: left, y: 44, width: b.width - left - inset, height: b.height - 44 - inset)
        grip.frame = NSRect(x: w - 3, y: 44, width: 6, height: b.height - 44); grip.isHidden = !columnShown
        for v in over { v.frame = b }
        onLayout()
    }
}

/// The page, with its corners rounded inside the window.
final class PageBox: NSView {
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.cornerRadius = 9; layer?.cornerCurve = .continuous; layer?.masksToBounds = true; layer?.borderWidth = 0.5 }
    required init?(coder: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Theme.page.cgColor; layer?.borderColor = Theme.line.cgColor }
    override func resizeSubviews(withOldSize s: NSSize) { for v in subviews { v.frame = bounds } }
}

final class Grip: NSView {
    var moved: (CGFloat) -> Void = { _ in }, ended: () -> Void = {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with e: NSEvent) {}
    override func mouseDragged(with e: NSEvent) { if let s = superview { moved(s.convert(e.locationInWindow, from: nil).x) } }
    override func mouseUp(with e: NSEvent) { ended() }
}

/// Lets clicks through wherever its SwiftUI content draws nothing.
final class GlassHost<V: View>: NSHostingView<V> {
    var blocks = false
    override func hitTest(_ p: NSPoint) -> NSView? { let v = super.hitTest(p); return blocks || v !== self ? v : nil }
}

final class JayWindow: NSWindow {
    var afterLayout: () -> Void = {}
    override func layoutIfNeeded() { super.layoutIfNeeded(); afterLayout() }
    /// Shortcuts that belong to an extension, after Jay's own menus and the page had their turn.
    var otherKeys: (NSEvent) -> Bool = { _ in false }
    override func performKeyEquivalent(with e: NSEvent) -> Bool { super.performKeyEquivalent(with: e) || otherKeys(e) }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor final class WindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    let browser: Browser
    let model: WindowModel
    private var root: RootView!
    private var recallHost: NSView?
    private var emptyHost: NSView?

    init(browser: Browser, isPrivate: Bool, frame: NSRect?) {
        self.browser = browser
        model = WindowModel(browser: browser, isPrivate: isPrivate)
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var f = frame.flatMap { $0.width > 300 ? $0 : nil } ?? NSRect(x: 0, y: 0, width: min(1280, screen.width * 0.86), height: min(860, screen.height * 0.9))
        if frame == nil || !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(f) }) {
            f.origin = NSPoint(x: screen.midX - f.width / 2, y: screen.midY - f.height / 2)
            if let last = browser.windows.last?.window { f.origin = NSPoint(x: last.frame.minX + 24, y: last.frame.minY - 24) }
        }
        let w = JayWindow(contentRect: f, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init(window: w)
        w.setFrame(f, display: false)
        w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden
        w.isReleasedWhenClosed = false; w.tabbingMode = .disallowed; w.minSize = NSSize(width: 640, height: 420)
        w.collectionBehavior = [.fullScreenPrimary]; w.backgroundColor = Theme.paper
        if isPrivate { w.appearance = NSAppearance(named: .darkAqua) }
        w.delegate = self
        model.window = w

        let col = NSHostingView(rootView: ColumnView(model: model) { [weak self] in self?.showMemory(nil) })
        let bar = NSHostingView(rootView: TopBar(model: model))
        for h in [col as NSView, bar as NSView] { h.autoresizingMask = [] }
        col.sizingOptions = []; bar.sizingOptions = []; col.safeAreaRegions = []; bar.safeAreaRegions = []
        root = RootView(column: col, bar: bar)
        root.columnWidth = browser.settings.columnWidth
        root.grip.ended = { [weak self] in guard let self else { return }; browser.settings.columnWidth = root.columnWidth }
        w.afterLayout = { [weak self] in self?.placeLights() }  // AppKit puts the buttons back when the title changes.
        root.onLayout = { [weak self] in self?.placeLights() }
        w.contentView = root
        w.otherKeys = { [weak self] e in
            guard let self, !model.isPrivate else { return false }
            if NSApp.mainMenu?.performKeyEquivalent(with: e) == true { return true }
            if #available(macOS 15.4, *) { return self.browser.extensions?.runCommand(e) ?? false }
            return false
        }

        let glass = GlassHost(rootView: Glass(model: model))
        glass.sizingOptions = []; glass.safeAreaRegions = []
        root.over = [glass]; root.addSubview(glass)
        model.onSelect = { [weak self] in self?.sync() }
        sync()
    }
    required init?(coder: NSCoder) { nil }

    /// Where an extension's popup hangs: its button, or the end of the bar.
    func anchor(for id: UUID) -> NSView { model.anchors[id]?.view.flatMap { $0.window == nil ? nil : $0 } ?? root.bar.subviews.last ?? root.bar }

    func show() { window?.makeKeyAndOrderFront(nil); placeLights() }

    /// Centres the traffic lights in Jay's 44 point bar.
    private func placeLights() {
        guard let w = window, !w.styleMask.contains(.fullScreen), let close = w.standardWindowButton(.closeButton), let bar = close.superview else { return }
        for (i, k) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            guard let b = w.standardWindowButton(k) else { continue }
            let p = NSPoint(x: 15 + CGFloat(i) * 20, y: bar.bounds.height - 22 - b.frame.height / 2)
            if b.frame.origin != p { b.setFrameOrigin(p) }
        }
    }

    /// Puts the selected tab's page in the window.
    func sync() {
        if root.columnShown != model.columnVisible { root.columnShown = model.columnVisible; root.needsLayout = true }
        let v = model.selected?.webView
        for s in root.page.subviews where s !== v { s.removeFromSuperview() }
        if let v {
            if v.superview !== root.page { v.frame = root.page.bounds; root.page.addSubview(v) }
            if model.recall == nil, !model.finding, !model.welcome { window?.makeFirstResponder(v) }
        } else if !(root.page.subviews.first is NSHostingView<EmptyPage>) {
            let e = NSHostingView(rootView: EmptyPage(model: model))
            e.sizingOptions = []; e.frame = root.page.bounds
            root.page.addSubview(e)
        }
        window?.title = model.selected?.displayTitle ?? (model.isPrivate ? "Private" : "Jay")
    }

    // MARK: Window events

    func windowWillClose(_ n: Notification) { browser.windowClosed(self) }
    func windowDidResize(_ n: Notification) { placeLights(); browser.sessionChanged() }
    func windowDidMove(_ n: Notification) { browser.sessionChanged() }
    func windowDidBecomeKey(_ n: Notification) { placeLights(); browser.tell(.focused, self); model.selected?.lastActive = Date() }
    func windowDidExitFullScreen(_ n: Notification) { placeLights() }

    // MARK: Menu actions

    @objc func newTab(_ s: Any?) { model.openRecall() }
    @objc func openLocation(_ s: Any?) { model.openRecall(model.selected?.liveURL?.absoluteString ?? "", inNewTab: model.selected == nil) }
    @objc func openRecall(_ s: Any?) { if model.recall != nil { model.closeRecall() } else { model.openRecall() } }
    @objc func closeTab(_ s: Any?) { if model.recall != nil { model.closeRecall() } else if let t = model.selected { model.close(t) } else { window?.performClose(nil) } }
    @objc func reopenTab(_ s: Any?) { browser.reopenLast(in: model) }
    @objc func nextTab(_ s: Any?) { model.step(1) }
    @objc func previousTab(_ s: Any?) { model.step(-1) }
    @objc func pickTab(_ s: NSMenuItem) { let i = s.tag == 9 ? model.tabs.count - 1 : s.tag - 1; if model.tabs.indices.contains(i) { model.select(model.tabs[i]) } }
    @objc func goBackward(_ s: Any?) { model.selected?.webView?.goBack() }
    @objc func goOnward(_ s: Any?) { model.selected?.webView?.goForward() }
    @objc func reloadPage(_ s: Any?) { model.selected?.reload() }
    @objc func reloadFresh(_ s: Any?) { model.selected?.webView?.reloadFromOrigin() }
    @objc func stopLoad(_ s: Any?) { model.selected?.webView?.stopLoading() }
    @objc func toggleColumn(_ s: Any?) { model.columnVisible.toggle(); sync(); browser.sessionChanged() }
    @objc func toggleStar(_ s: Any?) { model.toggleStar() }
    @objc func togglePin(_ s: Any?) { if let t = model.selected { model.togglePin(t) } }
    @objc func findOnPage(_ s: Any?) { if model.selected?.webView != nil { model.finding = true } }
    @objc func findNext(_ s: Any?) { model.find() }
    @objc func findPrevious(_ s: Any?) { model.find(backwards: true) }
    @objc func zoomIn(_ s: Any?) { if let t = model.selected, let z = t.webView?.pageZoom { t.setZoom(z * 1.1) } }
    @objc func zoomOut(_ s: Any?) { if let t = model.selected, let z = t.webView?.pageZoom { t.setZoom(z / 1.1) } }
    @objc func zoomReset(_ s: Any?) { model.selected?.setZoom(1) }
    @objc func openReader(_ s: Any?) { model.selected?.openReader() }
    @objc func viewSource(_ s: Any?) { model.selected?.viewSource() }
    @objc func openInspector(_ s: Any?) {
        // WebKit has no public call for this. If the private one goes away, the menu item does nothing.
        guard let w = model.selected?.webView, w.responds(to: Selector(("_inspector"))), let i = w.perform(Selector(("_inspector")))?.takeUnretainedValue() as? NSObject, i.responds(to: Selector(("show"))) else { return }
        i.perform(Selector(("show")))
    }
    @objc func printPage(_ s: Any?) {
        guard let window else { return }
        printing(NSPrintInfo.shared.copy() as! NSPrintInfo)?.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }
    func printing(_ info: NSPrintInfo) -> NSPrintOperation? {
        guard let v = model.selected?.webView else { return nil }
        info.horizontalPagination = .fit; info.isVerticallyCentered = false
        let o = v.printOperation(with: info)
        o.view?.frame = NSRect(x: 0, y: 0, width: 612, height: 792)
        return o
    }
    @objc func copyAddress(_ s: Any?) { if let u = model.selected?.liveURL { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(u.absoluteString, forType: .string); model.say("Address copied.") } }
    @objc func showMemory(_ s: Any?) { (NSApp.delegate as? AppDelegate)?.showMemory(s) }

    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        let t = model.selected
        switch i.action {
        case #selector(goBackward): return t?.canGoBack == true
        case #selector(goOnward): return t?.canGoForward == true
        case #selector(reloadPage), #selector(reloadFresh), #selector(copyAddress), #selector(printPage), #selector(findOnPage), #selector(zoomIn), #selector(zoomOut), #selector(zoomReset), #selector(viewSource), #selector(openInspector): return t != nil
        case #selector(openReader): return t?.canRead == true || t?.isReader == true
        case #selector(stopLoad): return t?.isLoading == true
        case #selector(toggleStar): i.title = t?.starred == true ? "Remove Star" : "Star This Page"; return t != nil && !model.isPrivate
        case #selector(togglePin): i.title = t?.pinned == true ? "Unpin Tab" : "Pin Tab"; return t != nil
        case #selector(toggleColumn): i.title = model.columnVisible ? "Hide Column" : "Show Column"; return true
        case #selector(pickTab): return i.tag == 9 ? !model.tabs.isEmpty : model.tabs.count >= i.tag
        case #selector(findNext), #selector(findPrevious): return !model.findText.isEmpty
        default: return true
        }
    }
}

/// Everything drawn over the page.
struct Glass: View {
    @Bindable var model: WindowModel
    var body: some View {
        GeometryReader { g in
            let left = model.columnVisible ? model.browser.settings.columnWidth : 0
            ZStack(alignment: .top) {
                if model.finding { FindBar(model: model).frame(maxWidth: .infinity, alignment: .trailing).padding(.top, 44) }
                if let r = model.recall {
                    Color.black.opacity(0.001).contentShape(.rect).onTapGesture { model.closeRecall() }.accessibilityHidden(true)
                    let w = min(860, g.size.width - left - 32)
                    RecallView(model: r, width: w, height: g.size.height - 150).padding(.top, 5).padding(.leading, left)
                }
                if let m = model.message {
                    Text(m).font(.system(size: 13)).foregroundStyle(Color.ink).multilineTextAlignment(.center).padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Color.raised, in: .rect(cornerRadius: 10)).overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.line) }.shadow(color: .black.opacity(0.15), radius: 12, y: 4)
                        .frame(maxHeight: .infinity, alignment: .bottom).padding(.leading, left).padding(.bottom, 26).transition(.opacity)
                }
                if model.welcome { Welcome(model: model) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(Theme.quick, value: model.message)
        }
    }
}

struct EmptyPage: View {
    let model: WindowModel
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.isPrivate ? "A private window" : "Nothing open right now").font(.system(size: 26, weight: .semibold, design: .serif)).foregroundStyle(Color.ink)
            Text(model.isPrivate ? "Pages you open here are not remembered, and cookies are thrown away when you close the window. Your internet provider and the sites themselves can still see your visits."
                 : "Everything you closed is in Earlier. Everything you read can be found by any words you remember from it.")
                .font(.system(size: 14)).lineSpacing(3).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 18) {
                hint("⌘T", model.isPrivate ? "Open a page" : "Open or recall a page")
                if !model.isPrivate { hint("⇧⌘T", "Bring back the last tab") }
            }.padding(.top, 6)
        }.frame(maxWidth: 440, alignment: .leading).padding(32).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: Theme.page))
    }
    private func hint(_ k: String, _ s: String) -> some View {
        HStack(spacing: 7) { Text(k).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.jay); Text(s).font(.system(size: 13)).foregroundStyle(Color.quiet) }
    }
}
