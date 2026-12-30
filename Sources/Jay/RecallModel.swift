import AppKit
import JayCore
import Observation

@MainActor @Observable final class RecallModel {
    enum Row: Identifiable {
        case address(URL), tab(Tab), memory(RecallHit), suggestion(String), search(String)
        var id: String {
            switch self {
            case .address(let u): "a" + u.absoluteString
            case .tab(let t): "t" + t.id.uuidString
            case .memory(let h): "m\(h.id)"
            case .suggestion(let s): "s" + s
            case .search: "web"
            }
        }
    }

    unowned let window: WindowModel
    var inNewTab: Bool
    var text: String
    var rows: [Row] = []
    var selection = 0
    var answer: RecallAnswer?
    var recent: [RecallHit] = []
    var preview: SavedPage?
    var trail: (before: [TrailStep], after: [TrailStep]) = ([], [])
    var focusCount = 0
    var elapsed: Double = 0
    @ObservationIgnored private var touched = false
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var suggestTask: Task<Void, Never>?
    @ObservationIgnored private var suggestions: [String] = []
    @ObservationIgnored private var previewID: Int64?
    var browser: Browser { window.browser }

    init(window: WindowModel, text: String, inNewTab: Bool) {
        self.window = window; self.text = text; self.inNewTab = inNewTab
        if !window.isPrivate { Task { recent = (try? await browser.store.recall.recentPages(limit: 6)) ?? []; if text.isEmpty { rebuild() } } }
        // The current address, ready to be replaced: show nothing until something is typed.
        if WebAddress.parse(text) == nil, !text.isEmpty { changed() }
    }

    func setText(_ s: String) { text = s; changed() }

    var selected: Row? { rows.indices.contains(selection) ? rows[selection] : nil }
    var selectedHit: RecallHit? { if case .memory(let h)? = selected { h } else { nil } }

    func changed() {
        run += 1
        touched = false
        let n = run, q = text
        suggestTask?.cancel()
        suggestions = []
        guard !q.trimmingCharacters(in: .whitespaces).isEmpty else { answer = nil; rebuild(); return }
        let t0 = ContinuousClock.now
        Task {
            let state = signposter.beginInterval("recall")
            let a = try? await browser.store.recall.search(q)
            signposter.endInterval("recall", state)
            guard n == run else { return }
            answer = a
            elapsed = Double((ContinuousClock.now - t0).components.attoseconds) / 1e15
            rebuild()
            // Matching by meaning follows a moment later and never moves a row you have already chosen.
            try? await Task.sleep(for: .milliseconds(90))
            guard n == run, let a, let b = try? await browser.store.recall.deepen(a), n == run, !touched else { return }
            answer = b
            rebuild()
        }
        if browser.settings.suggestions, !window.isPrivate, WebAddress.parse(q) == nil, q.count > 1 {
            suggestTask = Task {
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled, let (d, _) = try? await Self.plain.data(from: browser.settings.searchEngine.suggestURL(q)), !Task.isCancelled else { return }
                suggestions = Array(SearchEngine.parseSuggestions(d).filter { $0.lowercased() != q.lowercased() }.prefix(4))
                rebuild()
            }
        }
    }

    /// No cookies and nothing cached, so typed words are not tied to a sign-in or kept.
    private static let plain: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false; c.httpCookieAcceptPolicy = .never; c.urlCache = nil
        return URLSession(configuration: c)
    }()

    private func matchesTab(_ t: Tab, _ terms: [String]) -> Bool {
        let hay = QueryParser.tokens(t.displayTitle + " " + (t.liveURL?.host() ?? ""))
        return !terms.isEmpty && terms.allSatisfy { w in hay.contains { $0.hasPrefix(w) } }
    }

    private func rebuild() {
        let keep = touched ? selected?.id : nil
        let q = text.trimmingCharacters(in: .whitespaces)
        var out: [Row] = []
        if q.isEmpty {
            out = recent.map { .memory($0) }
            rows = out
            selection = 0
            loadPreview()
            return
        }
        let address = WebAddress.parse(q)
        if let address { out.append(.address(address)) }
        let parsed = answer?.query ?? RecallQuery(raw: q, terms: QueryParser.tokens(q))
        let open = parsed.range == nil ? window.tabs.filter { matchesTab($0, parsed.terms) && $0 !== window.selected }.prefix(3) : []
        out += open.map { .tab($0) }
        let openURLs = Set(open.compactMap { $0.liveURL.map(WebAddress.normalize) })
        out += (answer?.hits ?? []).filter { !openURLs.contains($0.url) }.prefix(9).map { .memory($0) }
        if address == nil {
            out.append(.search(q))
            out += suggestions.map { .suggestion($0) }
        }
        rows = out
        if let keep, let i = rows.firstIndex(where: { $0.id == keep }) { selection = i }
        else if address != nil || !open.isEmpty || answer?.strong == true { selection = 0 }
        // Only a partial match: what was typed is more likely meant for the web.
        else { selection = rows.firstIndex { if case .search = $0 { true } else { false } } ?? 0 }
        loadPreview()
    }

    func move(_ d: Int) {
        guard !rows.isEmpty else { return }
        touched = true
        selection = max(0, min(rows.count - 1, selection + d))
        loadPreview()
    }

    func choose(_ i: Int) { touched = true; selection = i; loadPreview() }

    private func loadPreview() {
        guard let h = selectedHit else { preview = nil; previewID = nil; return }
        guard previewID != h.id else { return }
        previewID = h.id
        Task {
            let r = browser.store.recall
            let p = try? await r.page(h.id), t = try? await r.trail(h.id)
            guard previewID == h.id else { return }
            preview = p ?? nil
            trail = t ?? ([], [])
        }
    }

    func searchWeb() {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        let new = inNewTab
        window.closeRecall()
        window.go(browser.settings.searchEngine.searchURL(q), inNewTab: new)
    }

    func act(saved: Bool = false) {
        guard let row = selected else {
            // Return pressed before the first results came back.
            if let u = WebAddress.parse(text) { let new = inNewTab; window.closeRecall(); window.go(u, inNewTab: new) } else { searchWeb() }
            return
        }
        let w = window, new = inNewTab
        if case .search = row { searchWeb(); return }
        w.closeRecall()
        switch row {
        case .address(let u): w.go(u, inNewTab: new)
        case .tab(let t): w.select(t)
        case .memory(let h): w.openMemory(h, saved: saved)
        case .suggestion(let s): w.go(browser.settings.searchEngine.searchURL(s), inNewTab: new)
        case .search: break
        }
    }
}
