import SwiftUI
import JayCore
import UniformTypeIdentifiers

/// Now and Earlier in one list. A closed tab keeps its id, so its row travels down instead of vanishing.
struct ColumnView: View {
    @Bindable var model: WindowModel
    let openMemory: () -> Void
    @State private var dragging: UUID?
    private var browser: Browser { model.browser }

    enum Item: Identifiable {
        case head(String, Date?), tab(Tab), earlier(EarlierTab, Int), more, hint
        var id: String {
            switch self {
            case .head(let s, _): "h" + s
            case .tab(let t): t.id.uuidString
            case .earlier(let e, _): e.id.uuidString
            case .more: "more"
            case .hint: "hint"
            }
        }
    }

    private var items: [Item] {
        var out: [Item] = [.head("Now", nil)]
        out += model.tabs.map { .tab($0) }
        guard !model.isPrivate else { return out }
        let c = Calendar.current, open = Set(model.tabs.map(\.id))
        var last: Date?
        for e in browser.earlier where !open.contains(e.id) {
            let day = c.startOfDay(for: e.closedAt)
            if day != last { out.append(.head(Self.name(day), day)); last = day }
            out.append(.earlier(e, c.dateComponents([.day], from: day, to: Date()).day ?? 0))
        }
        if last == nil { out.append(.hint) }
        if browser.earlier.count >= browser.earlierLimit { out.append(.more) }
        return out
    }

    static func name(_ d: Date) -> String {
        let c = Calendar.current
        if c.isDateInToday(d) { return "Earlier today" }
        if c.isDateInYesterday(d) { return "Yesterday" }
        return d.formatted(c.isDate(d, equalTo: Date(), toGranularity: .year) ? .dateTime.weekday(.wide).day().month(.wide) : .dateTime.day().month(.wide).year())
    }

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 44).contentShape(.rect).gesture(WindowDragGesture())
                .overlay(alignment: .trailing) { IconButton(symbol: "plus", label: "New tab (Command-T)") { model.openRecall() }.padding(.trailing, 8) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(items) { row($0) }
                }
                .padding(.horizontal, 8).padding(.bottom, 12)
                .animation(Theme.settle, value: model.tabs.map(\.id))
            }
            .scrollIndicators(.never)
            foot
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Now and Earlier")
    }

    @ViewBuilder private func row(_ i: Item) -> some View {
        switch i {
        case .head(let s, let day):
            Text(s).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(day == nil ? Color.ink : Color.faint)
                .padding(.leading, 8).padding(.top, day == nil ? 2 : 18).padding(.bottom, 5).accessibilityAddTraits(.isHeader)
        case .tab(let t):
            NowRow(tab: t, on: t.id == model.selectedID, model: model)
                .opacity(dragging == t.id ? 0.4 : 1)
                .onDrag { dragging = t.id; return NSItemProvider(object: t.id.uuidString as NSString) }
                .onDrop(of: [.text], delegate: Reorder(target: t.id, model: model, dragging: $dragging))
        case .earlier(let e, let days): EarlierRow(item: e, days: days, model: model)
        case .hint:
            VStack(alignment: .leading, spacing: 6) {
                Text("Earlier").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.faint)
                Text("Close a tab and it moves down here. Click it to bring it back.").font(.system(size: 12.5)).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
            }.padding(.horizontal, 8).padding(.top, 20)
        case .more:
            Button("Show more") { browser.earlierLimit += 300; Task { await browser.refreshEarlier() } }.buttonStyle(.plain).font(.system(size: 12.5)).foregroundStyle(Color.jay).padding(8)
        }
    }

    private var foot: some View {
        Group {
            if model.isPrivate {
                Label("Private. Nothing here is saved.", systemImage: "eye.slash").font(.system(size: 12)).foregroundStyle(Color.quiet).padding(.horizontal, 16)
            } else { HStack(spacing: 0) {
                Button(action: openMemory) {
                    HStack(spacing: 7) {
                        Circle().fill(browser.settings.memoryEnabled && browser.pausedUntil == nil ? Color.jay : Color.faint).frame(width: 7, height: 7)
                        Text(browser.pausedUntil != nil ? "Memory paused" : !browser.settings.memoryEnabled ? "Memory off" : browser.pageCount == 1 ? "1 page remembered" : "\(browser.pageCount.formatted()) pages remembered")
                            .font(.system(size: 12)).foregroundStyle(Color.quiet).lineLimit(1)
                        Spacer(minLength: 0)
                    }.padding(.leading, 16).frame(maxHeight: .infinity).contentShape(.rect)
                }.buttonStyle(.plain).help("Open Memory")
                if browser.settings.updateNotice, let v = browser.updates.newer { UpdateNote(model: model, version: v) } }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).frame(height: 36)
    }
}

private struct Reorder: DropDelegate {
    let target: UUID, model: WindowModel
    @Binding var dragging: UUID?
    func dropEntered(info: DropInfo) { if let d = dragging { withAnimation(Theme.quick) { model.move(d, before: target) } } }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { dragging = nil; return true }
}

private struct NowRow: View {
    let tab: Tab, on: Bool, model: WindowModel
    @State private var over = false
    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                SiteIcon(image: tab.icon, host: WebAddress.displayHost(tab.liveURL)).opacity(tab.isLoading ? 0.25 : 1)
                if tab.isLoading { ProgressView().controlSize(.mini) }
            }.frame(width: 16, height: 16)
            Text(tab.displayTitle).font(.system(size: 13, weight: on ? .medium : .regular)).foregroundStyle(Color.ink).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            if tab.isPlaying { Image(systemName: "speaker.wave.2.fill").font(.system(size: 10)).foregroundStyle(Color.jay).accessibilityLabel("Playing sound") }
            if over {
                Button { model.close(tab) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.quiet).frame(width: 18, height: 18).background(Color.line.opacity(0.7), in: .rect(cornerRadius: 5)) }
                    .buttonStyle(.plain).help("Close. It stays in Earlier.").accessibilityLabel("Close \(tab.displayTitle)")
            } else if tab.pinned { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(Color.faint).accessibilityLabel("Pinned") }
        }
        .padding(.leading, 8).padding(.trailing, 6).frame(height: 31)
        .background(on ? Color.raised : over ? Color.hover : .clear, in: .rect(cornerRadius: 8))
        .overlay { if on { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.line) } }
        .contentShape(.rect).onHover { over = $0 }
        .onTapGesture { model.select(tab) }
        .help(tab.displayTitle)
        .contextMenu {
            Button(tab.pinned ? "Unpin" : "Pin") { model.togglePin(tab) }
            Button("Duplicate") { if let u = tab.liveURL { model.open(u, from: tab) } }
            Button("Copy Address") { if let u = tab.liveURL { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(u.absoluteString, forType: .string) } }
            Divider()
            Button("Close") { model.close(tab) }
            Button("Close Others") { for t in model.tabs where t !== tab && !t.pinned { model.close(t) } }
        }
        .accessibilityElement(children: .combine).accessibilityLabel(tab.displayTitle + (tab.isPlaying ? ", playing sound" : "") + (tab.pinned ? ", pinned" : ""))
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.select(tab) }.accessibilityAction(named: "Close") { model.close(tab) }
    }
}

private struct EarlierRow: View {
    let item: EarlierTab, days: Int, model: WindowModel
    @State private var over = false
    /// Quieter with age, and never below 4.5 to 1.
    private var tone: Color { over ? .ink : days < 1 ? .quiet : .faint }
    var body: some View {
        let url = URL(string: item.url), host = url?.host() ?? ""
        HStack(spacing: 9) {
            SiteIcon(image: model.browser.icon(for: host), host: WebAddress.displayHost(url)).saturation(days < 1 ? 0.8 : 0.35).opacity(days < 1 ? 0.9 : 0.75)
            Text(item.title).font(.system(size: 13)).foregroundStyle(tone).lineLimit(1)
            Spacer(minLength: 0)
            if over { Text(item.closedAt.formatted(date: .omitted, time: .shortened)).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(Color.faint).fixedSize() }
        }
        .padding(.horizontal, 8).frame(height: 28)
        .background(over ? Color.hover : .clear, in: .rect(cornerRadius: 8)).contentShape(.rect).onHover { over = $0 }
        .onTapGesture { model.browser.bringBack(item, in: model) }
        .help("\(item.title)\n\(WebAddress.displayHost(url))")
        .contextMenu {
            Button("Bring Back") { model.browser.bringBack(item, in: model) }
            Button("Bring Back Behind This Tab") { model.browser.bringBack(item, in: model, select: false) }
            Button("Copy Address") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(item.url, forType: .string) }
            Divider()
            Button("Forget This Page") { if let url { Task { await model.browser.forget(.page(WebAddress.normalize(url))); model.browser.earlier.removeAll { $0.id == item.id }; _ = try? await model.browser.store.takeEarlier(item.id) } } }
            Button("Never Remember \(WebAddress.displayHost(url))") { neverRemember(WebAddress.displayHost(url), model) }
        }
        .task { if model.browser.icon(for: host) == nil { _ = await model.browser.loadIcon(host: host, from: nil, isPrivate: false) } }
        .accessibilityElement(children: .combine).accessibilityLabel("\(item.title), closed \(ago(item.closedAt))").accessibilityAddTraits(.isButton)
        .accessibilityAction { model.browser.bringBack(item, in: model) }
    }
}

@MainActor func neverRemember(_ host: String, _ model: WindowModel) {
    guard !host.isEmpty else { return }
    if !model.browser.settings.excludedSites.contains(host) { model.browser.settings.excludedSites.append(host) }
    Task { let n = await model.browser.forget(.site(host)); model.say("Jay will not remember \(host)." + (n > 0 ? " \(n) saved \(n == 1 ? "page was" : "pages were") deleted." : "")) }
}
