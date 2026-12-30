import Foundation

public struct RecallHit: Identifiable, Sendable, Equatable {
    public enum Match: Sendable, Equatable { case words, corrected(String), meaning, recent }
    public var id: Int64
    public var url: String
    public var host: String
    public var title: String
    public var lastSeen: Date
    public var starred: Bool
    public var hasText: Bool
    /// The matching passage. Matched words sit between U+0002 and U+0003.
    public var passage: String
    public var match: Match
    public var score: Double

    public var plainPassage: String { passage.filter { $0 != "\u{2}" && $0 != "\u{3}" } }

    /// One line of the passage as it stands on the page, for finding it again there.
    public var anchor: String {
        let lines = passage.split(separator: "\n")
        // The line with the most different matched words, and the earliest of those.
        func matched(_ l: Substring) -> Int { Set(l.split(separator: "\u{2}", omittingEmptySubsequences: false).dropFirst().compactMap { $0.split(separator: "\u{3}").first?.lowercased() }).count }
        let counts = lines.map(matched), most = counts.max() ?? 0
        let line = most > 0 ? lines[counts.firstIndex(of: most)!] : lines.max { $0.count < $1.count } ?? ""
        return line.filter { !"\u{2}\u{3}\u{2026}".contains($0) }.trimmingCharacters(in: .whitespaces)
    }
}

public struct RecallAnswer: Sendable {
    public var query: RecallQuery
    public var hits: [RecallHit]
    /// Every typed word was found. When false, a web search is the better default.
    public var strong: Bool
}

/// Reads the memory on its own connection.
public actor Recall {
    private let db: Database
    private let embedder: Embedder
    private var vocabulary: Vocabulary?
    private var vectors: VectorIndex?
    private var sites: Set<String>?

    init(path: String, embedder: Embedder) throws {
        db = try Database(path: path, readOnly: true)
        try db.exec("PRAGMA cache_size=-16000; PRAGMA mmap_size=268435456")
        self.embedder = embedder
    }

    static let columns = "p.id,p.url,p.host,p.title,p.last_seen,p.starred,p.hash IS NOT NULL,p.visits,p.dwell"
    static let pageSQL = "SELECT id,url,host,title,byline,first_seen,last_seen,visits,dwell,starred,hash IS NOT NULL,body FROM pages"
    static func page(_ r: Database.Row) -> SavedPage {
        SavedPage(id: r.int(0), url: r.text(1), host: r.text(2), title: r.text(3), byline: r.text(4), firstSeen: Date(timeIntervalSince1970: r.real(5)),
                  lastSeen: Date(timeIntervalSince1970: r.real(6)), visits: Int(r.int(7)), dwell: r.real(8), starred: r.int(9) == 1, hasText: r.int(10) == 1, body: r.text(11))
    }

    private struct Candidate { var hit: RecallHit; var visits: Int; var dwell: Double; var lexical: Double }

    private static func candidate(_ r: Database.Row, _ match: RecallHit.Match, lexical: Bool) -> Candidate {
        Candidate(hit: RecallHit(id: r.int(0), url: r.text(1), host: r.text(2), title: r.text(3), lastSeen: Date(timeIntervalSince1970: r.real(4)),
                                 starred: r.int(5) == 1, hasText: r.int(6) == 1, passage: "", match: match, score: 0),
                  visits: Int(r.int(7)), dwell: r.real(8), lexical: lexical ? -r.real(9) : 0)
    }

    // MARK: Upkeep

    func note(_ e: StoreEvent) {
        switch e {
        case .stored(let id):
            guard let p = try? page(id) else { return }
            sites?.insert(p.host)
            if vocabulary != nil {
                for w in Set(QueryParser.tokens(p.title + " " + p.body)) { vocabulary?.insert(w) }
            }
        case .forgot: reload()
        }
    }

    func reload() { vocabulary = nil; vectors = nil; sites = nil }

    func setVectors(_ v: [[Int8]], for id: Int64) {
        guard vectors != nil else { return }
        vectors?.remove([id])
        for (n, x) in v.enumerated() { vectors?.add(page: id, n: n, x) }
    }

    /// Loads what the first search would otherwise wait for. Call it when the app is idle.
    public func warm() async {
        _ = loadedVocabulary()
        _ = loadedVectors()
        _ = knownSites()
        _ = await embedder.vector("warm summer evening")
    }

    private func loadedVocabulary() -> Vocabulary {
        if let vocabulary { return vocabulary }
        var v = Vocabulary()
        for w in (try? db.query("SELECT term FROM pages_vocab", []) { $0.text(0) }) ?? [] { v.insert(w) }
        vocabulary = v
        return v
    }

    private func loadedVectors() -> VectorIndex {
        if let vectors { return vectors }
        var v = VectorIndex()
        _ = try? db.query("SELECT page_id,n,vec FROM vectors") { r in
            if let d = r.blob(2) { v.add(page: r.int(0), n: Int(r.int(1)), d.withUnsafeBytes { Array($0.bindMemory(to: Int8.self)) }) }
        }
        vectors = v
        return v
    }

    private func knownSites() -> Set<String> {
        if let sites { return sites }
        let s = Set((try? db.query("SELECT DISTINCT host FROM pages") { $0.text(0) }) ?? [])
        sites = s
        return s
    }

    // MARK: Search

    public func parse(_ raw: String, now: Date = Date()) -> RecallQuery {
        let hosts = knownSites()
        return QueryParser(now: now).parse(raw) { name in
            name.count > 2 && hosts.contains { $0.split(separator: ".").dropLast().contains(Substring(name)) }
        }
    }

    private static let stopwords: Set<String> = ["the", "a", "an", "and", "or", "of", "to", "in", "is", "it", "that", "this", "for", "on", "with", "about",
                                                 "was", "are", "i", "how", "what", "why", "when", "who", "where", "did", "do", "does", "page", "article", "one", "from", "at", "by"]

    private func match(_ terms: [String], prefixLast: Bool, joiner: String = " AND ") -> String {
        terms.enumerated().map { i, t in
            let last = prefixLast && i == terms.count - 1
            let forms = Self.forms(t).filter { vocabulary?.contains($0) ?? true }
            return "(" + (["\"\(t)\"" + (last ? "*" : "")] + forms.map { "\"\($0)\"" }).joined(separator: " OR ") + ")"
        }.joined(separator: joiner)
    }

    /// Other endings of an English word, so "octopus arms" finds "octopuses" and "arm".
    /// Done at query time: a stemmed index would stop half-typed words from matching.
    static func forms(_ t: String) -> [String] {
        guard t.count >= 3, t.utf8.allSatisfy({ $0 >= 97 && $0 <= 122 }) else { return [] }
        var stems: Set<String> = [t]
        if t.hasSuffix("ies"), t.count > 4 { stems.insert(t.dropLast(3) + "y") }
        if t.hasSuffix("es"), t.count > 4 { stems.insert(String(t.dropLast(2))) }
        if t.hasSuffix("s"), !t.hasSuffix("ss"), !t.hasSuffix("us"), !t.hasSuffix("is"), t.count > 3 { stems.insert(String(t.dropLast())) }
        for end in ["ing", "ed"] where t.hasSuffix(end) && t.count >= end.count + 3 {
            let s = String(t.dropLast(end.count))
            stems.insert(s); stems.insert(s + "e")
            if let a = s.last, s.dropLast().last == a { stems.insert(String(s.dropLast())) }
        }
        var out: Set<String> = []
        for s in stems {
            out.formUnion([s, s + "s", s + "es", s + "ed", s + "ing"])
            if s.hasSuffix("e") { out.formUnion([s + "d", s.dropLast() + "ing"]) }
            if s.hasSuffix("y") { out.insert(s.dropLast() + "ies") }
        }
        out.remove(t)
        return out.sorted()
    }

    private func filter(_ q: RecallQuery) -> (String, [SQLValue]) {
        var sql = "", args: [SQLValue] = []
        if let r = q.range {
            sql += " AND p.id IN (SELECT page_id FROM visits WHERE at>=? AND at<?)"
            args += [.real(r.lowerBound.timeIntervalSince1970), .real(r.upperBound.timeIntervalSince1970)]
        }
        if let s = q.site {
            if s.contains(".") {
                sql += " AND (p.host=? OR p.host LIKE ?)"
                args += [.text(s), .text("%." + s)]
            } else {
                sql += " AND ('.'||p.host) LIKE ?"
                args.append(.text("%." + s + ".%"))
            }
        }
        return (sql, args)
    }

    private func lexical(_ expr: String, _ q: RecallQuery, _ kind: RecallHit.Match, limit: Int = 80) throws -> [Candidate] {
        let (f, args) = filter(q)
        let sql: String
        if f.isEmpty {
            // Rank inside the index first, then read only the winners' rows.
            sql = """
            SELECT \(Self.columns),m.s FROM (SELECT rowid AS r, bm25(pages_fts,8.0,3.0,1.0) AS s FROM pages_fts WHERE pages_fts MATCH ? ORDER BY s LIMIT \(limit)) m
            JOIN pages p ON p.id=m.r
            """
        } else {
            sql = "SELECT \(Self.columns),bm25(pages_fts,8.0,3.0,1.0) AS s FROM pages_fts JOIN pages p ON p.id=pages_fts.rowid WHERE pages_fts MATCH ?\(f) ORDER BY s LIMIT \(limit)"
        }
        return try db.query(sql, [.text(expr)] + args) { Self.candidate($0, kind, lexical: true) }
    }

    /// bm25 decides relevance. Recency, time spent reading and repeat visits nudge pages that are close.
    static func boost(age: TimeInterval, dwell: Double, visits: Int, starred: Bool) -> Double {
        let days = max(0, age / 86400)
        return 1 + 0.35 * exp(-days / 21) + 0.12 * min(1, log1p(dwell / 30) / 3) + 0.1 * min(1, log1p(Double(max(0, visits - 1))) / 3) + (starred ? 0.15 : 0)
    }

    /// Word matches only. This is what runs on every keystroke.
    public func search(_ raw: String, limit: Int = 12, now: Date = Date()) throws -> RecallAnswer {
        var q = parse(raw, now: now)
        var (found, strong) = try words(q, now: now)
        if found.isEmpty, !q.terms.isEmpty, q.range != nil || q.site != nil {
            // Perhaps "last week" was in the text and not a filter.
            var plain = RecallQuery(raw: raw, terms: QueryParser.tokens(raw))
            plain.lastIsPrefix = q.lastIsPrefix
            let again = try words(plain, now: now)
            if again.strong { (found, strong) = again; q = plain }
        }
        var hits = found.prefix(limit).map(\.hit)
        try addPassages(&hits, q)
        return RecallAnswer(query: q, hits: hits, strong: strong)
    }

    private func words(_ q: RecallQuery, now: Date) throws -> (hits: [Candidate], strong: Bool) {
        if q.terms.isEmpty { return (q.isEmpty ? [] : try recent(q), !q.isEmpty) }
        var q = q
        if q.lastIsPrefix, let last = q.terms.last {
            // The first letters of a word match nearly every page. Alone they look at titles only,
            // and after other words a single letter waits until there is more of it.
            if q.terms.count == 1, last.count <= 2 {
                let titles = try lexical("title : " + match(q.terms, prefixLast: true), q, .words)
                if !titles.isEmpty || last.count == 1 { return (rank(titles, now), true) }
            } else if q.terms.count > 1, last.count == 1 { q.terms.removeLast(); q.lastIsPrefix = false }
        }
        var hits = try lexical(match(q.terms, prefixLast: q.lastIsPrefix), q, .words)
        var strong = !hits.isEmpty
        if hits.isEmpty {
            // Fix the words nobody has ever seen.
            var fixed = q.terms, changed = false
            for (i, t) in q.terms.enumerated() where t.count >= 4 {
                let isLast = q.lastIsPrefix && i == q.terms.count - 1
                if try db.query("SELECT 1 FROM pages_fts WHERE pages_fts MATCH ? LIMIT 1", [.text(match([t], prefixLast: isLast))], { _ in 1 }).isEmpty,
                   let c = loadedVocabulary().closest(to: t) { fixed[i] = c; changed = true }
            }
            if changed {
                hits = try lexical(match(fixed, prefixLast: false), q, .corrected(fixed.joined(separator: " ")))
                strong = !hits.isEmpty
            }
            if hits.isEmpty {
                let useful = fixed.filter { !Self.stopwords.contains($0) }
                if useful.count > 1 || (useful.count == 1 && fixed.count > 1) {
                    hits = try lexical(match(useful, prefixLast: q.lastIsPrefix && !changed, joiner: " OR "), q, .words)
                }
            }
        }
        return (rank(hits, now), strong)
    }

    private func rank(_ c: [Candidate], _ now: Date) -> [Candidate] {
        c.map { x in
            var x = x
            x.hit.score = x.lexical * Self.boost(age: now.timeIntervalSince(x.hit.lastSeen), dwell: x.dwell, visits: x.visits, starred: x.hit.starred)
            return x
        }.sorted { $0.hit.score > $1.hit.score }
    }

    private func recent(_ q: RecallQuery, limit: Int = 40) throws -> [Candidate] {
        let (f, args) = filter(q)
        return try db.query("SELECT \(Self.columns) FROM pages p WHERE 1=1\(f) ORDER BY p.last_seen DESC LIMIT \(limit)", args) { Self.candidate($0, .recent, lexical: false) }
    }

    /// Adds pages that mean the same thing in other words, merged by reciprocal rank fusion.
    public func deepen(_ first: RecallAnswer, limit: Int = 12, now: Date = Date()) async throws -> RecallAnswer {
        let q = first.query
        guard q.text.count >= 6, q.terms.count >= 2 || q.text.count >= 8, let v = await embedder.vector(q.text) else { return first }
        let near = loadedVectors().nearest(v, limit: 24, minimum: first.strong ? 0.42 : 0.3)
        guard !near.isEmpty else { return first }
        let (f, args) = filter(q)
        let ids = near.map { String($0.page) }.joined(separator: ",")
        let rows = try db.query("SELECT \(Self.columns) FROM pages p WHERE p.id IN (\(ids))\(f)", args) { Self.candidate($0, .meaning, lexical: false) }
        let byID = Dictionary(rows.map { ($0.hit.id, $0.hit) }, uniquingKeysWith: { a, _ in a })

        // Word matches count for more: people usually do remember the word.
        let wordWeight = first.strong ? 1.0 : 0.6
        var score: [Int64: Double] = [:], hits: [Int64: RecallHit] = [:]
        for (i, h) in first.hits.enumerated() { score[h.id, default: 0] += wordWeight / Double(60 + i); hits[h.id] = h }
        var rank = 0
        for n in near {
            guard var h = byID[n.page] else { continue }
            score[h.id, default: 0] += 0.7 / Double(60 + rank)
            rank += 1
            if hits[h.id] == nil {
                let body = try page(h.id)?.body ?? ""
                let pieces = Passages.chunks(body)
                h.passage = n.n > 0 && n.n <= pieces.count ? pieces[n.n - 1] : String(pieces.first ?? "")
                hits[h.id] = h
            }
        }
        var out = first
        out.hits = hits.values.map { h in var h = h; h.score = score[h.id] ?? 0; return h }
            .sorted { ($0.score, $0.id) > ($1.score, $1.id) }.prefix(limit).map { $0 }
        return out
    }

    private func addPassages(_ hits: inout [RecallHit], _ q: RecallQuery) throws {
        guard !hits.isEmpty else { return }
        let ids = hits.map { String($0.id) }.joined(separator: ",")
        var words = q.terms
        if case .corrected(let fixed) = hits[0].match { words = fixed.split(separator: " ").map(String.init) }
        let useful = words.filter { !Self.stopwords.contains($0) }
        if !useful.isEmpty { words = useful }
        var prefix = q.lastIsPrefix
        // As in `words`: a letter or two is not worth looking for in the text.
        if prefix, let last = words.last, last == q.terms.last, last.count <= (words.count == 1 ? 2 : 1) { words.removeLast(); prefix = false }
        var passages: [Int64: String] = [:]
        if !words.isEmpty {
            // The body only: a title match still shows the start of the text.
            let expr = "body : (" + match(words, prefixLast: prefix, joiner: " OR ") + ")"
            for (id, s) in try db.query("SELECT rowid,snippet(pages_fts,2,char(2),char(3),'…',36) FROM pages_fts WHERE pages_fts MATCH ? AND rowid IN (\(ids))",
                                        [.text(expr)], { ($0.int(0), $0.text(1)) }) { passages[id] = s }
        }
        for (id, s) in try db.query("SELECT id,substr(body,1,220) FROM pages WHERE id IN (\(ids))", [], { ($0.int(0), $0.text(1)) }) where passages[id] == nil {
            passages[id] = s
        }
        for i in hits.indices { hits[i].passage = passages[hits[i].id] ?? "" }
    }

    // MARK: Single pages

    public func page(_ id: Int64) throws -> SavedPage? { try db.query(Self.pageSQL + " WHERE id=?", [.int(id)], Self.page).first }
    public func page(url: URL) throws -> SavedPage? { try db.query(Self.pageSQL + " WHERE url=?", [.text(WebAddress.normalize(url))], Self.page).first }

    public func recentPages(limit: Int = 8) throws -> [RecallHit] {
        var h = try recent(RecallQuery(), limit: limit).map(\.hit)
        try addPassages(&h, RecallQuery())
        return h
    }

    public func starred(limit: Int = 2000) throws -> [RecallHit] {
        try db.query("SELECT \(Self.columns) FROM pages p WHERE starred=1 ORDER BY first_seen DESC LIMIT \(limit)") { Self.candidate($0, .recent, lexical: false).hit }
    }

    /// How you got to a page: the pages before it, nearest last, then where you went next.
    public func trail(_ id: Int64, depth: Int = 3) throws -> (before: [TrailStep], after: [TrailStep]) {
        func step(_ r: Database.Row) -> TrailStep { TrailStep(id: r.int(0), title: r.text(1), url: r.text(2), at: Date(timeIntervalSince1970: r.real(3))) }
        var before: [TrailStep] = [], seen: Set<Int64> = [id], cursor = id, limit = Double.greatestFiniteMagnitude
        while before.count < depth {
            guard let s = try db.query("""
                SELECT p.id,p.title,p.url,v.at FROM visits v JOIN pages p ON p.id=v.from_page WHERE v.page_id=? AND v.at<=? ORDER BY v.at DESC LIMIT 1
                """, [.int(cursor), .real(limit)], step).first, seen.insert(s.id).inserted else { break }
            before.insert(s, at: 0)
            cursor = s.id
            limit = s.at.timeIntervalSince1970
        }
        let after = try db.query("""
            SELECT p.id,p.title,p.url,max(v.at) FROM visits v JOIN pages p ON p.id=v.page_id WHERE v.from_page=? GROUP BY p.id ORDER BY max(v.at) DESC LIMIT 3
            """, [.int(id)], step).filter { !seen.contains($0.id) }
        return (before, after)
    }
}
