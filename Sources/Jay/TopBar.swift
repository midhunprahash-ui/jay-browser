import SwiftUI
import JayCore

struct TopBar: View {
    @Bindable var model: WindowModel
    @State private var showMemory = false
    @State private var showDownloads = false
    @State private var overPill = false
    private var browser: Browser { model.browser }
    private var tab: Tab? { model.selected }

    var body: some View {
        HStack(spacing: 2) {
            if !model.columnVisible { Color.clear.frame(width: 72, height: 1) }
            IconButton(symbol: "sidebar.left", label: model.columnVisible ? "Hide the column (Command-\\)" : "Show the column (Command-\\)") { withAnimation(Theme.quick) { model.columnVisible.toggle() }; model.onSelect() }
            IconButton(symbol: "chevron.left", label: "Back") { tab?.webView?.goBack() }.disabled(tab?.canGoBack != true)
            IconButton(symbol: "chevron.right", label: "Forward") { tab?.webView?.goForward() }.disabled(tab?.canGoForward != true)
            if tab?.isLoading == true { IconButton(symbol: "xmark", label: "Stop", size: 12) { tab?.webView?.stopLoading() } }
            else { IconButton(symbol: "arrow.clockwise", label: "Reload", size: 13) { tab?.reload() }.disabled(tab == nil) }
            Spacer(minLength: 8)
            pill
            Spacer(minLength: 8)
            IconButton(symbol: tab?.isReader == true ? "doc.plaintext.fill" : "doc.plaintext", label: "Reader", active: tab?.isReader == true) { tab?.openReader() }
                .disabled(tab?.canRead != true && tab?.isReader != true)
            IconButton(symbol: tab?.starred == true ? "star.fill" : "star", label: tab?.starred == true ? "Remove star" : "Star this page (Command-D)", active: tab?.starred == true) { model.toggleStar() }
                .disabled(tab == nil || model.isPrivate)
            if #available(macOS 15.4, *), !model.isPrivate, let x = browser.extensions { ExtensionButtons(model: model, extensions: x) }
            if !browser.downloads.items.isEmpty {
                IconButton(symbol: browser.downloads.running.isEmpty ? "arrow.down.circle" : "arrow.down.circle.fill", label: "Downloads", active: browser.downloads.unseen) { showDownloads.toggle(); browser.downloads.unseen = false }
                    .popover(isPresented: $showDownloads, arrowEdge: .bottom) { DownloadsView(downloads: browser.downloads) }
            }
        }
        .padding(.horizontal, 8).frame(height: 44)
        .background { Color.clear.contentShape(.rect).gesture(WindowDragGesture()).onTapGesture(count: 2) { model.window?.performZoom(nil) } }
    }

    private var pill: some View {
        HStack(spacing: 0) {
            if let tab, !tab.isInternal { MemoryDot(tab: tab, open: $showMemory).popover(isPresented: $showMemory, arrowEdge: .bottom) { SitePanel(tab: tab, model: model) } }
            Button { model.openRecall(tab?.liveURL?.absoluteString ?? "", inNewTab: tab == nil) } label: {
                HStack(spacing: 6) {
                    if let tab, let u = tab.url {
                        if u.scheme == "http", !WebAddress.isPrivateNetwork(u.host() ?? "") { Text("Not secure").foregroundStyle(Color(nsColor: Theme.dynamic(0xA8341F, 0xFF9C88))) }
                        Text(tab.isInternal ? label(u) : WebAddress.displayHost(u)).foregroundStyle(Color.ink)
                        if !tab.title.isEmpty, !tab.isInternal, tab.title != WebAddress.displayHost(u) { Text(tab.title).foregroundStyle(Color.faint) }
                    } else { Text("Address, search, or anything you remember").foregroundStyle(Color.faint) }
                }.font(.system(size: 12.5)).lineLimit(1).frame(maxWidth: .infinity).padding(.trailing, tab == nil ? 0 : 30).frame(height: 30).contentShape(.rect)
            }.buttonStyle(.plain).accessibilityLabel("Address and Recall. \(tab?.displayTitle ?? "")")
        }
        .padding(.horizontal, 4)
        .frame(minWidth: 160, maxWidth: 620)
        .background(overPill ? Color.raised : Color.raised.opacity(0.75), in: .rect(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Color.line) }
        .overlay(alignment: .bottomLeading) {
            if let tab, tab.isLoading { GeometryReader { g in Rectangle().fill(Color.jay).frame(width: g.size.width * tab.progress, height: 2).animation(Theme.quick, value: tab.progress) }.frame(height: 2).clipShape(.rect(cornerRadius: 1)).padding(.horizontal, 9).accessibilityHidden(true) }
        }
        .onHover { overPill = $0 }
    }

    private func label(_ u: URL) -> String {
        let h = WebAddress.displayHost(InternalPages.liveURL(u))
        return switch u.host() { case "saved": "Saved copy, \(h)"; case "reader": "Reader, \(h)"; case "source": "Source, \(h)"; default: "Jay" }
    }
}

private struct MemoryDot: View {
    let tab: Tab
    @Binding var open: Bool
    @State private var over = false
    var body: some View {
        Button { open.toggle() } label: {
            ZStack {
                switch tab.memory {
                case .saved, .remembering: Circle().fill(Color.jay).frame(width: 8, height: 8)
                case .waiting: Circle().strokeBorder(Color.jay, lineWidth: 1.5).frame(width: 8, height: 8)
                case .off(let r):
                    if r == .paused || r == .turnedOff { Image(systemName: "pause.fill").font(.system(size: 9)).foregroundStyle(Color.quiet) }
                    else { Image(systemName: "circle.slash").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.quiet) }
                }
            }.frame(width: 26, height: 24).background(over ? Color.hover : .clear, in: .rect(cornerRadius: 6)).contentShape(.rect)
        }.buttonStyle(.plain).onHover { over = $0 }.help(Self.state(tab)).accessibilityLabel("Memory: \(Self.state(tab))")
    }
    static func state(_ t: Tab) -> String {
        switch t.memory {
        case .saved: "Remembered"
        case .remembering: "Remembering"
        case .waiting: "Will be remembered once you have read it for a few seconds"
        case .off(.paused): "Paused"
        case .off: "Not on this page"
        }
    }
}

private struct SitePanel: View {
    let tab: Tab, model: WindowModel
    @Environment(\.dismiss) private var dismiss
    private var browser: Browser { model.browser }
    private var host: String { WebAddress.displayHost(tab.url) }
    private var why: String { if case .off(let r) = tab.memory { r.explanation } else { MemoryDot.state(tab) + "." } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(heading).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.ink)
                Text(why).font(.system(size: 12)).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
            }
            if !model.isPrivate {
                VStack(alignment: .leading, spacing: 2) {
                    action("Forget this page", "trash") { if let u = tab.url { Task { await browser.forget(.page(WebAddress.normalize(u))); model.say("Forgotten.") } } }
                    if browser.settings.excludedSites.contains(host) { action("Remember \(host) again", "arrow.uturn.backward") { browser.settings.excludedSites.removeAll { $0 == host } } }
                    else { action("Never remember \(host)", "circle.slash") { neverRemember(host, model) } }
                    if browser.pausedUntil != nil { action("Resume now", "play") { browser.pause(false) } } else { action("Pause for an hour", "pause") { browser.pause(true) } }
                }
            }
            Divider()
            Toggle(isOn: Binding(get: { browser.isBlocking(tab.url?.host()) }, set: { on in
                if on { browser.settings.unblockedSites.removeAll { MemoryPolicy.host(host, matches: $0) } } else { browser.settings.unblockedSites.append(host) }
                tab.reload()
            })) { Text("Block ads and trackers on \(host)").font(.system(size: 12)).foregroundStyle(Color.ink) }
                .toggleStyle(.switch).controlSize(.mini).disabled(!browser.settings.blocking)
            HStack(spacing: 6) {
                Image(systemName: tab.isSecure && tab.url?.scheme == "https" ? "lock.fill" : "lock.open").font(.system(size: 10))
                Text(tab.isSecure && tab.url?.scheme == "https" ? "Encrypted connection" : "Not encrypted").font(.system(size: 12))
            }.foregroundStyle(Color.quiet)
        }.padding(16).frame(width: 290, alignment: .leading)
    }
    private var heading: String { switch tab.memory { case .saved: "Remembered"; case .remembering: "Remembering"; case .waiting: "Reading"; case .off(.paused): "Paused"; case .off: "Not on this page" } }
    private func action(_ s: String, _ i: String, _ f: @escaping () -> Void) -> some View {
        Button { dismiss(); f() } label: { Label(s, systemImage: i).font(.system(size: 12.5)).foregroundStyle(Color.ink).frame(maxWidth: .infinity, alignment: .leading).frame(height: 24).contentShape(.rect) }.buttonStyle(.plain)
    }
}

struct DownloadsView: View {
    let downloads: Downloads
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Text("Downloads").font(.system(size: 13, weight: .semibold)); Spacer(); Button("Clear") { downloads.clear() }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Color.jay) }
            if downloads.items.isEmpty { Text("Files you download show up here.").font(.system(size: 12)).foregroundStyle(Color.quiet) }
            ScrollView { VStack(alignment: .leading, spacing: 8) { ForEach(downloads.items) { row($0) } } }.frame(maxHeight: 320)
        }.padding(14).frame(width: 320)
    }
    private func row(_ i: DownloadItem) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(for: .init(filenameExtension: (i.name as NSString).pathExtension) ?? .data)).resizable().frame(width: 28, height: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(i.name).font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
                switch i.state {
                case .running: ProgressView(value: i.total > 0 ? i.fraction : nil).controlSize(.small)
                case .done: Text("\(ByteCountFormatter.string(fromByteCount: max(i.received, 0), countStyle: .file)) from \(i.source)").font(.system(size: 11)).foregroundStyle(Color.faint).lineLimit(1)
                case .failed(let e): Text(e).font(.system(size: 11)).foregroundStyle(Color.quiet).lineLimit(2)
                case .cancelled: Text("Cancelled").font(.system(size: 11)).foregroundStyle(Color.faint)
                }
            }
            Spacer(minLength: 0)
            if i.state == .running { IconButton(symbol: "xmark", label: "Cancel", size: 10) { downloads.cancel(i) } }
            else if i.state == .done, let f = i.file { IconButton(symbol: "magnifyingglass", label: "Show in Finder", size: 11) { NSWorkspace.shared.activateFileViewerSelecting([f]) } }
        }.contentShape(.rect).onTapGesture(count: 2) { if i.state == .done, let f = i.file { NSWorkspace.shared.open(f) } }
    }
}

struct FindBar: View {
    @Bindable var model: WindowModel
    @FocusState private var focus: Bool
    var body: some View {
        HStack(spacing: 4) {
            TextField("Find on this page", text: $model.findText).textFieldStyle(.plain).font(.system(size: 13)).focused($focus).onSubmit { model.find(backwards: NSEvent.modifierFlags.contains(.shift)) }
                .onChange(of: model.findText) { model.find() }.onExitCommand { model.finding = false; model.onSelect() }
            if model.findFailed, !model.findText.isEmpty { Text("Not found").font(.system(size: 11)).foregroundStyle(Color.quiet) }
            IconButton(symbol: "chevron.up", label: "Previous match", size: 11) { model.find(backwards: true) }
            IconButton(symbol: "chevron.down", label: "Next match", size: 11) { model.find() }
            IconButton(symbol: "xmark", label: "Close find", size: 10) { model.finding = false; model.onSelect() }
        }
        .padding(.leading, 12).padding(.trailing, 4).frame(width: 330, height: 38).background(Color.raised, in: .rect(cornerRadius: 10)).overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.line) }
        .shadow(color: .black.opacity(0.15), radius: 10, y: 3).padding(12).onAppear { focus = true }
    }
}
