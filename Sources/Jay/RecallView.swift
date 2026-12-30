import SwiftUI
import JayCore

/// NSTextField, because the arrow keys, Return and Escape must reach Recall first.
struct RecallField: NSViewRepresentable {
    @Bindable var model: RecallModel
    let close: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField(string: model.text)
        f.isBordered = false; f.drawsBackground = false; f.focusRingType = .none
        f.font = .systemFont(ofSize: 17); f.textColor = Theme.ink
        f.placeholderAttributedString = NSAttributedString(string: "Address, search, or anything you remember", attributes: [.foregroundColor: Theme.faint, .font: NSFont.systemFont(ofSize: 17)])
        f.cell?.isScrollable = true; f.cell?.wraps = false; f.cell?.usesSingleLineMode = true
        f.delegate = context.coordinator
        f.setAccessibilityLabel("Recall: address, search, or anything you remember")
        DispatchQueue.main.async { f.window?.makeFirstResponder(f); f.currentEditor()?.selectAll(nil) }
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        if f.stringValue != model.text { f.stringValue = model.text }
        if context.coordinator.seen != model.focusCount { context.coordinator.seen = model.focusCount; f.window?.makeFirstResponder(f); f.currentEditor()?.selectAll(nil) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        let parent: RecallField
        var seen = 0
        init(_ p: RecallField) { parent = p; seen = p.model.focusCount }
        func controlTextDidChange(_ n: Notification) { if let f = n.object as? NSTextField { parent.model.setText(f.stringValue) } }
        func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
            let m = parent.model
            switch s {
            case #selector(NSResponder.moveDown), #selector(NSResponder.insertTab): m.move(1)
            case #selector(NSResponder.moveUp), #selector(NSResponder.insertBacktab): m.move(-1)
            case #selector(NSResponder.insertNewline):
                if NSApp.currentEvent?.modifierFlags.contains(.command) == true { m.searchWeb() } else { m.act() }
            case #selector(NSResponder.insertNewlineIgnoringFieldEditor): m.act(saved: true)
            case #selector(NSResponder.cancelOperation): parent.close()
            default: return false
            }
            return true
        }
    }
}

func marked(_ s: String, base: Color, strong: Color = .ink) -> AttributedString {
    var out = AttributedString(), on = false
    for part in s.replacingOccurrences(of: "\n", with: " ").split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\u{2}" || $0 == "\u{3}" }) {
        var a = AttributedString(String(part))
        a.foregroundColor = on ? strong : base
        if on { a.backgroundColor = .mark }
        out += a
        on.toggle()
    }
    return out
}

func ago(_ d: Date) -> String {
    let c = Calendar.current
    if c.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
    if c.isDateInYesterday(d) { return "Yesterday" }
    let days = c.dateComponents([.day], from: d, to: Date()).day ?? 0
    if days < 7 { return d.formatted(.dateTime.weekday(.wide)) }
    return d.formatted(c.isDate(d, equalTo: Date(), toGranularity: .year) ? .dateTime.day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year())
}

struct RecallView: View {
    @Bindable var model: RecallModel
    let width: CGFloat, height: CGFloat
    @State private var grown = false
    @Environment(\.accessibilityReduceMotion) private var still

    private var hasPreview: Bool { width > 700 && model.selectedHit != nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .medium)).foregroundStyle(Color.jay).accessibilityHidden(true)
                RecallField(model: model) { model.window.closeRecall() }.frame(height: 24)
                if let l = model.answer?.query.rangeLabel { chip(l) }
                if let s = model.answer?.query.site { chip("on " + s) }
            }.padding(.horizontal, 16).frame(height: 50)
            if !model.rows.isEmpty || model.text.isEmpty {
                Divider().overlay(Color.line)
                HStack(spacing: 0) {
                    results.frame(maxWidth: .infinity)
                    if hasPreview {
                        Rectangle().fill(Color.line).frame(width: 1)
                        PreviewPane(model: model).frame(width: width * 0.44)
                    }
                }.frame(height: min(height, 430))
                Divider().overlay(Color.line)
                footer
            }
        }
        .frame(width: width)
        .background(Color.raised, in: .rect(cornerRadius: 14))
        .clipShape(.rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Color.line) }
        .shadow(color: .black.opacity(0.22), radius: 30, y: 12)
        .scaleEffect(x: grown ? 1 : 0.86, y: grown ? 1 : 0.7, anchor: .top)
        .opacity(grown ? 1 : 0)
        .onAppear { if still { grown = true } else { withAnimation(.spring(duration: 0.2, bounce: 0.14)) { grown = true } } }
        .accessibilityElement(children: .contain).accessibilityLabel("Recall")
    }

    private func chip(_ s: String) -> some View {
        Text(s).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.jay).padding(.horizontal, 8).frame(height: 22).background(Color.jay.opacity(0.12), in: .capsule).fixedSize()
    }

    @ViewBuilder private var results: some View {
        if model.rows.isEmpty { empty } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if model.text.isEmpty { heading("Lately") }
                        ForEach(Array(model.rows.enumerated()), id: \.element.id) { i, row in
                            if case .memory = row, i == 0 || !isMemory(model.rows[i - 1]), !model.text.isEmpty { heading("You read this") }
                            RowView(row: row, on: i == model.selection, model: model)
                                .id(row.id)
                                .onTapGesture { model.choose(i); model.act(saved: NSEvent.modifierFlags.contains(.option)) }
                        }
                    }.padding(8)
                }
                .scrollIndicators(.never)
                .onChange(of: model.selection) { if let r = model.selected { proxy.scrollTo(r.id) } }
            }
        }
    }

    private func isMemory(_ r: RecallModel.Row) -> Bool { if case .memory = r { true } else { false } }
    private func heading(_ s: String) -> some View { Text(s).font(.system(size: 11, weight: .medium)).foregroundStyle(Color.faint).padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 3) }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.window.isPrivate ? "Private window" : "Type any words you remember from a page").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.ink)
            Text(model.window.isPrivate ? "You can still find things you read before. Nothing you do here is added." : "Read something for a few seconds and Jay can find it again. You can add when or where:")
                .font(.system(size: 13)).foregroundStyle(Color.quiet)
            if !model.window.isPrivate {
                ForEach(["octopus arms last week", "sourdough yesterday", "write-ahead log on github"], id: \.self) { s in
                    Text(s).font(.system(size: 15, design: .serif)).foregroundStyle(Color.ink)
                }
            }
        }.padding(22).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            key("↩", model.selectedHit != nil ? "Open at the passage" : "Open")
            if model.selectedHit?.hasText == true { key("⌥↩", "Saved copy") }
            if !model.text.isEmpty { key("⌘↩", "Search \(model.browser.settings.searchEngine.name)") }
            Spacer()
        }.padding(.horizontal, 16).frame(height: 32).background(Color.paper)
    }

    private func key(_ k: String, _ s: String) -> some View {
        HStack(spacing: 5) { Text(k).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.quiet); Text(s).font(.system(size: 11)).foregroundStyle(Color.faint) }.fixedSize()
    }
}

private struct RowView: View {
    let row: RecallModel.Row, on: Bool
    let model: RecallModel
    var body: some View {
        content.padding(.horizontal, 10).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? Color.jay.opacity(0.13) : .clear, in: .rect(cornerRadius: 8)).contentShape(.rect)
            .accessibilityElement(children: .combine).accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var content: some View {
        switch row {
        case .address(let u): line("globe", "Go to \(u.absoluteString)")
        case .search(let q): line("magnifyingglass", "Search \(model.browser.settings.searchEngine.name) for \u{201C}\(q)\u{201D}")
        case .suggestion(let s): line("magnifyingglass", s)
        case .tab(let t):
            HStack(spacing: 9) {
                SiteIcon(image: t.icon, host: WebAddress.displayHost(t.liveURL))
                Text(t.displayTitle).lineLimit(1).foregroundStyle(Color.ink)
                Spacer(minLength: 6)
                Text("Open now").font(.system(size: 11)).foregroundStyle(Color.jay)
            }.font(.system(size: 13))
        case .memory(let h):
            HStack(alignment: .top, spacing: 9) {
                SiteIcon(image: model.browser.icon(for: h.host), host: h.host).padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(h.title.isEmpty ? h.url : h.title).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.ink).lineLimit(1)
                        if h.starred { Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(Color.jay).accessibilityLabel("Starred") }
                        Spacer(minLength: 6)
                        Text(ago(h.lastSeen)).font(.system(size: 11)).foregroundStyle(Color.faint).fixedSize()
                    }
                    if !h.passage.isEmpty { Text(marked(h.passage, base: .quiet)).font(.system(size: 13, design: .serif)).lineLimit(2).lineSpacing(1.5) }
                    Text(note(h)).font(.system(size: 11)).foregroundStyle(Color.faint).lineLimit(1)
                }
            }.task { if model.browser.icon(for: h.host) == nil { _ = await model.browser.loadIcon(host: h.host, from: nil, isPrivate: false) } }
        }
    }

    private func note(_ h: RecallHit) -> String {
        let host = h.host.hasPrefix("www.") ? String(h.host.dropFirst(4)) : h.host
        return switch h.match {
        case .corrected(let s): "\(host), matching \u{201C}\(s)\u{201D}"
        case .meaning: "\(host), similar in meaning"
        default: host
        }
    }

    private func line(_ symbol: String, _ s: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(Color.faint).frame(width: 16).accessibilityHidden(true)
            Text(s).font(.system(size: 13)).foregroundStyle(Color.ink).lineLimit(1)
        }
    }
}

private struct PreviewPane: View {
    let model: RecallModel
    private struct Para: Identifiable { let id: Int; let text: AttributedString; let hit: Bool }

    private func paragraphs(_ p: SavedPage, _ h: RecallHit) -> [Para] {
        let anchor = h.anchor
        // The words to mark are the ones the index marked in the passage.
        var words: Set<String> = []
        for (i, s) in h.passage.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\u{2}" || $0 == "\u{3}" }).enumerated() where i % 2 == 1 { words.insert(String(s).lowercased()) }
        let all = p.body.split(separator: "\n").map(String.init)
        let at = all.firstIndex { !anchor.isEmpty && $0.contains(anchor) }
        let from = max(0, (at ?? 0) - 60)
        return all[from..<min(all.count, from + 200)].enumerated().map { i, s in
            var a = AttributedString(s)
            for w in words where w.count > 1 {
                var r = a.startIndex..<a.endIndex
                while let f = a[r].range(of: w, options: [.caseInsensitive, .diacriticInsensitive]) { a[f].backgroundColor = .mark; r = f.upperBound..<a.endIndex }
            }
            return Para(id: from + i, text: a, hit: from + i == at)
        }
    }

    var body: some View {
        if let h = model.selectedHit, let p = model.preview, p.id == h.id {
            let paras = paragraphs(p, h)
            VStack(alignment: .leading, spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 11) {
                            Text(p.title).font(.system(size: 19, weight: .semibold, design: .serif)).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true)
                            if paras.isEmpty { Text("Jay remembers this address but has no saved text for it.").font(.system(size: 13)).foregroundStyle(Color.quiet) }
                            ForEach(paras) { x in
                                Text(x.text).font(.system(size: 14, design: .serif)).lineSpacing(3.5).foregroundStyle(x.hit || model.text.isEmpty ? Color.ink : Color.quiet).id(x.id).textSelection(.enabled)
                            }
                        }.padding(18)
                    }
                    .onChange(of: h.id, initial: true) { if let x = paras.first(where: \.hit), isFarDown(x.id, paras) { DispatchQueue.main.async { proxy.scrollTo(x.id, anchor: UnitPoint(x: 0, y: 0.35)) } } }
                }
                if let s = trailText { Divider().overlay(Color.line); Text(s).font(.system(size: 11.5)).foregroundStyle(Color.quiet).lineLimit(2).padding(.horizontal, 18).padding(.vertical, 9) }
            }
        } else { Color.clear }
    }

    /// A passage that is already in view stays put, so the title keeps its place at the top.
    private func isFarDown(_ id: Int, _ paras: [Para]) -> Bool { paras.prefix { $0.id != id }.reduce(0) { $0 + String($1.text.characters).count } > 500 }

    private var trailText: String? {
        let b = model.trail.before.map { short($0.title, $0.url) }, a = model.trail.after.prefix(2).map { short($0.title, $0.url) }
        if b.isEmpty && a.isEmpty { return nil }
        var parts: [String] = []
        if !b.isEmpty { parts.append("You got here from " + b.joined(separator: ", then ") + ".") }
        if !a.isEmpty { parts.append((b.isEmpty ? "From here you went to " : "Next you opened ") + a.joined(separator: " and ") + ".") }
        return parts.joined(separator: " ")
    }
    private func short(_ t: String, _ u: String) -> String { let s = t.isEmpty ? WebAddress.displayHost(URL(string: u)) : t; return s.count > 42 ? s.prefix(40) + "…" : s }
}
