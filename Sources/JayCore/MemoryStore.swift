import Foundation

public struct PageCapture: Sendable {
    public var url: URL
    public var title: String
    public var headings: String
    public var byline: String
    public var canonical: String?
    public var body: String
    public init(url: URL, title: String, headings: String = "", byline: String = "", canonical: String? = nil, body: String = "") {
        self.url = url; self.title = title; self.headings = headings; self.byline = byline; self.canonical = canonical; self.body = body
    }
}

public struct SavedPage: Identifiable, Sendable, Equatable {
    public var id: Int64
    public var url: String
    public var host: String
    public var title: String
    public var byline: String
    public var firstSeen: Date
    public var lastSeen: Date
    public var visits: Int
    public var dwell: Double
    public var starred: Bool
    public var hasText: Bool
    public var body: String
}

public struct TrailStep: Sendable, Equatable, Identifiable {
    public var id: Int64
    public var title: String
    public var url: String
    public var at: Date
}

public struct MemoryStats: Sendable, Equatable {
    public var pages = 0, withText = 0, starred = 0
    public var bytes: Int64 = 0
    public var oldest: Date?
    public init() {}
}

public struct EarlierTab: Identifiable, Sendable, Equatable {
    public var id: UUID
    public var url: String
    public var title: String
    public var closedAt: Date
    public var lastActive: Date
    public var scroll: Double
    public init(id: UUID, url: String, title: String, closedAt: Date, lastActive: Date, scroll: Double) {
        self.id = id; self.url = url; self.title = title; self.closedAt = closedAt; self.lastActive = lastActive; self.scroll = scroll
    }
}

public enum ForgetScope: Sendable, Equatable {
    case since(Date), site(String), page(String), everything
}

public enum StoreEvent: Sendable { case stored(Int64), forgot }

/// The only writer. Searches run on their own read-only connection, so typing never waits for indexing.
public actor MemoryStore {
    private let db: Database
    public nonisolated let path: String
    public nonisolated let recall: Recall
    public nonisolated let embedder = Embedder()

    public init(folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        path = folder.appending(path: "memory.db").path
        db = try Database(path: path)
        try Self.migrate(db)
        recall = try Recall(path: path, embedder: embedder)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }

    private static func migrate(_ db: Database) throws {
        try db.exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA secure_delete=ON; PRAGMA foreign_keys=ON;")
        try db.exec("""
        CREATE TABLE IF NOT EXISTS pages(
          id INTEGER PRIMARY KEY AUTOINCREMENT, url TEXT NOT NULL UNIQUE, host TEXT NOT NULL, title TEXT NOT NULL DEFAULT '',
          byline TEXT NOT NULL DEFAULT '', canonical TEXT, hash TEXT, first_seen REAL NOT NULL, last_seen REAL NOT NULL,
          visits INTEGER NOT NULL DEFAULT 1, dwell REAL NOT NULL DEFAULT 0, starred INTEGER NOT NULL DEFAULT 0,
          headings TEXT NOT NULL DEFAULT '', body TEXT NOT NULL DEFAULT '');
        CREATE INDEX IF NOT EXISTS pages_seen ON pages(last_seen);
        CREATE INDEX IF NOT EXISTS pages_host ON pages(host, hash);
        CREATE TABLE IF NOT EXISTS visits(
          id INTEGER PRIMARY KEY, page_id INTEGER NOT NULL REFERENCES pages(id) ON DELETE CASCADE, at REAL NOT NULL,
          from_page INTEGER REFERENCES pages(id) ON DELETE SET NULL);
        CREATE INDEX IF NOT EXISTS visits_page ON visits(page_id, at);
        CREATE INDEX IF NOT EXISTS visits_at ON visits(at);
        CREATE INDEX IF NOT EXISTS visits_from ON visits(from_page);
        CREATE TABLE IF NOT EXISTS vectors(
          page_id INTEGER NOT NULL REFERENCES pages(id) ON DELETE CASCADE, n INTEGER NOT NULL, vec BLOB NOT NULL, PRIMARY KEY(page_id, n)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS earlier(
          id TEXT PRIMARY KEY, url TEXT NOT NULL, host TEXT NOT NULL, title TEXT NOT NULL, closed_at REAL NOT NULL, last_active REAL NOT NULL,
          scroll REAL NOT NULL DEFAULT 0, state BLOB);
        CREATE INDEX IF NOT EXISTS earlier_at ON earlier(closed_at);
        CREATE TABLE IF NOT EXISTS icons(host TEXT PRIMARY KEY, png BLOB NOT NULL);
        CREATE VIRTUAL TABLE IF NOT EXISTS pages_fts USING fts5(title, headings, body, content='pages', content_rowid='id',
          tokenize='unicode61 remove_diacritics 2', prefix='2 3 4 5');
        CREATE VIRTUAL TABLE IF NOT EXISTS pages_vocab USING fts5vocab('pages_fts', 'row');
        CREATE TRIGGER IF NOT EXISTS pages_ai AFTER INSERT ON pages BEGIN
          INSERT INTO pages_fts(rowid, title, headings, body) VALUES (new.id, new.title, new.headings, new.body); END;
        CREATE TRIGGER IF NOT EXISTS pages_ad AFTER DELETE ON pages BEGIN
          INSERT INTO pages_fts(pages_fts, rowid, title, headings, body) VALUES ('delete', old.id, old.title, old.headings, old.body); END;
        CREATE TRIGGER IF NOT EXISTS pages_au AFTER UPDATE OF title, headings, body ON pages BEGIN
          INSERT INTO pages_fts(pages_fts, rowid, title, headings, body) VALUES ('delete', old.id, old.title, old.headings, old.body);
          INSERT INTO pages_fts(rowid, title, headings, body) VALUES (new.id, new.title, new.headings, new.body); END;
        """)
        // Removes a deleted word from the index at once instead of leaving a tombstone.
        try db.exec("INSERT INTO pages_fts(pages_fts, rank) VALUES('secure-delete', 1)")
    }

    // MARK: Remembering

    /// Records that a page was opened. Returns its id, which later calls and the next page's trail use.
    @discardableResult
    public func visit(_ url: URL, title: String, from: Int64? = nil, at now: Date = Date()) throws -> Int64 {
        let key = WebAddress.normalize(url), t = now.timeIntervalSince1970
        var id: Int64 = 0
        try db.transaction {
            if let hit = try pageID(key) {
                id = hit
                try db.run("UPDATE pages SET last_seen=max(last_seen,?), visits=visits+1 WHERE id=?", [.real(t), .int(id)])
                if !title.isEmpty {
                    try db.run("UPDATE pages SET title=? WHERE id=? AND title<>?", [.text(title), .int(id), .text(title)])
                }
            } else {
                try db.run("INSERT INTO pages(url,host,title,first_seen,last_seen) VALUES(?,?,?,?,?)",
                           [.text(key), .text(url.host()?.lowercased() ?? ""), .text(title), .real(t), .real(t)])
                id = db.lastInsertID
            }
            let parent = from.flatMap { f in f != id && ((try? db.query("SELECT 1 FROM pages WHERE id=?", [.int(f)]) { _ in 1 })?.isEmpty == false) ? f : nil }
            try db.run("INSERT INTO visits(page_id,at,from_page) VALUES(?,?,?)", [.int(id), .real(t), parent.map { .int($0) } ?? .null])
        }
        recallChanged(.stored(id))
        return id
    }

    public enum Outcome: Sendable, Equatable { case stored(Int64), unchanged(Int64), duplicate(of: Int64), empty }

    /// Saves the readable text of a page that has already been visited.
    @discardableResult
    public func remember(_ capture: PageCapture, at now: Date = Date()) async throws -> Outcome {
        let body = Passages.dropTitle(Passages.clean(capture.body), title: capture.title)
        guard body.count >= 40 else { return .empty }
        let key = WebAddress.normalize(capture.url), hash = Passages.hash(body), t = now.timeIntervalSince1970
        let host = capture.url.host()?.lowercased() ?? ""
        let id = try pageID(key) ?? visit(capture.url, title: capture.title, at: now)
        let old = try db.query("SELECT hash FROM pages WHERE id=?", [.int(id)]) { $0.text(0) }.first ?? ""
        if old == hash { return .unchanged(id) }
        if let twin = try db.query("SELECT id FROM pages WHERE host=? AND hash=? AND id<>? LIMIT 1", [.text(host), .text(hash), .int(id)], { $0.int(0) }).first {
            try db.run("UPDATE pages SET last_seen=max(last_seen,?), visits=visits+1 WHERE id=?", [.real(t), .int(twin)])
            return .duplicate(of: twin)
        }
        try db.run("UPDATE pages SET title=?, headings=?, byline=?, canonical=?, body=?, hash=?, last_seen=max(last_seen,?) WHERE id=?",
                   [.text(capture.title), .text(String(capture.headings.prefix(4000))), .text(capture.byline),
                    capture.canonical.map { .text($0) } ?? .null, .text(body), .text(hash), .real(t), .int(id)])
        recallChanged(.stored(id))
        let vectors = await embedder.vectors(title: capture.title, body: body)
        // The page may have been forgotten or changed while the vectors were being made.
        guard try db.query("SELECT 1 FROM pages WHERE id=? AND hash=?", [.int(id), .text(hash)], { _ in 1 }).first != nil else { return .stored(id) }
        try setVectors(vectors, for: id)
        return .stored(id)
    }

    private func setVectors(_ vectors: [[Int8]], for id: Int64) throws {
        try db.transaction {
            try db.run("DELETE FROM vectors WHERE page_id=?", [.int(id)])
            for (n, v) in vectors.enumerated() where !v.isEmpty {
                try db.run("INSERT INTO vectors(page_id,n,vec) VALUES(?,?,?)", [.int(id), .int(Int64(n)), .blob(v.withUnsafeBytes { Data($0) })])
            }
        }
        let r = recall
        Task { await r.setVectors(vectors, for: id) }
    }

    /// Bulk insert for benchmarks and imports, in one transaction.
    public func seed(_ pages: [(capture: PageCapture, at: Date, dwell: Double, vectors: [[Int8]])]) throws {
        try db.transaction {
            for p in pages {
                let body = Passages.clean(p.capture.body), t = p.at.timeIntervalSince1970
                try db.run("INSERT OR IGNORE INTO pages(url,host,title,headings,byline,body,hash,first_seen,last_seen,dwell) VALUES(?,?,?,?,?,?,?,?,?,?)",
                           [.text(WebAddress.normalize(p.capture.url)), .text(p.capture.url.host()?.lowercased() ?? ""), .text(p.capture.title),
                            .text(p.capture.headings), .text(p.capture.byline), .text(body), body.isEmpty ? .null : .text(Passages.hash(body)),
                            .real(t), .real(t), .real(p.dwell)])
                guard db.changes > 0 else { continue }
                let id = db.lastInsertID
                try db.run("INSERT INTO visits(page_id,at) VALUES(?,?)", [.int(id), .real(t)])
                for (n, v) in p.vectors.enumerated() where !v.isEmpty {
                    try db.run("INSERT INTO vectors(page_id,n,vec) VALUES(?,?,?)", [.int(id), .int(Int64(n)), .blob(v.withUnsafeBytes { Data($0) })])
                }
            }
        }
        recallChanged(.forgot)
    }

    public func addDwell(_ seconds: Double, to id: Int64) throws {
        guard seconds > 0 else { return }
        try db.run("UPDATE pages SET dwell=dwell+? WHERE id=?", [.real(min(seconds, 3600)), .int(id)])
    }

    private func pageID(_ key: String) throws -> Int64? {
        try db.query("SELECT id FROM pages WHERE url=?", [.text(key)]) { $0.int(0) }.first
    }

    // MARK: Stars

    public func setStar(_ url: URL, title: String, on: Bool, at now: Date = Date()) throws {
        let key = WebAddress.normalize(url), t = now.timeIntervalSince1970
        if on {
            try db.run("INSERT INTO pages(url,host,title,first_seen,last_seen,visits,starred) VALUES(?,?,?,?,?,0,1) ON CONFLICT(url) DO UPDATE SET starred=1",
                       [.text(key), .text(url.host()?.lowercased() ?? ""), .text(title), .real(t), .real(t)])
        } else {
            try db.run("UPDATE pages SET starred=0 WHERE url=?", [.text(key)])
            // A page known only as a star has nothing left to keep.
            try db.run("DELETE FROM pages WHERE url=? AND visits=0", [.text(key)])
        }
        recallChanged(.forgot)
    }

    public func isStarred(_ url: URL) throws -> Bool {
        try db.query("SELECT starred FROM pages WHERE url=?", [.text(WebAddress.normalize(url))]) { $0.int(0) == 1 }.first ?? false
    }

    // MARK: Earlier

    public func close(_ tab: EarlierTab, state: Data?) throws {
        let host = URL(string: tab.url)?.host()?.lowercased() ?? ""
        try db.transaction {
            try db.run("DELETE FROM earlier WHERE url=?", [.text(tab.url)])
            try db.run("INSERT OR REPLACE INTO earlier(id,url,host,title,closed_at,last_active,scroll,state) VALUES(?,?,?,?,?,?,?,?)",
                       [.text(tab.id.uuidString), .text(tab.url), .text(host), .text(tab.title), .real(tab.closedAt.timeIntervalSince1970),
                        .real(tab.lastActive.timeIntervalSince1970), .real(tab.scroll), state.map { .blob($0) } ?? .null])
        }
    }

    public func earlier(limit: Int, before: Date = .distantFuture) throws -> [EarlierTab] {
        try db.query("SELECT id,url,title,closed_at,last_active,scroll FROM earlier WHERE closed_at<? ORDER BY closed_at DESC LIMIT ?",
                     [.real(before.timeIntervalSince1970), .int(Int64(limit))]) {
            EarlierTab(id: UUID(uuidString: $0.text(0)) ?? UUID(), url: $0.text(1), title: $0.text(2), closedAt: Date(timeIntervalSince1970: $0.real(3)),
                       lastActive: Date(timeIntervalSince1970: $0.real(4)), scroll: $0.real(5))
        }
    }

    public func takeEarlier(_ id: UUID) throws -> Data? {
        let s = try db.query("SELECT state FROM earlier WHERE id=?", [.text(id.uuidString)]) { $0.blob(0) }.first ?? nil
        try db.run("DELETE FROM earlier WHERE id=?", [.text(id.uuidString)])
        return s
    }

    // MARK: Icons

    public func icon(_ host: String) throws -> Data? { try db.query("SELECT png FROM icons WHERE host=?", [.text(host)]) { $0.blob(0) }.first ?? nil }
    public func setIcon(_ png: Data, host: String) throws { try db.run("INSERT OR REPLACE INTO icons(host,png) VALUES(?,?)", [.text(host), .blob(png)]) }

    // MARK: Forgetting

    /// Deletes the rows, their index entries and vectors, then rewrites the file so nothing is left in free pages.
    /// Stars survive "last hour" and "today" as bare bookmarks. Forgetting a page, a site or everything removes them too.
    @discardableResult
    public func forget(_ scope: ForgetScope, compact: Bool = true) async throws -> Int {
        var count = 0
        try db.transaction {
            switch scope {
            case .since(let d):
                let t = SQLValue.real(d.timeIntervalSince1970)
                let hit = "(last_seen>=?1 OR id IN (SELECT page_id FROM visits WHERE at>=?1))"
                try db.run("DELETE FROM vectors WHERE page_id IN (SELECT id FROM pages WHERE starred=1 AND \(hit))", [t])
                try db.run("DELETE FROM visits WHERE page_id IN (SELECT id FROM pages WHERE starred=1 AND \(hit))", [t])
                try db.run("UPDATE pages SET body='', headings='', byline='', hash=NULL, visits=0, dwell=0 WHERE starred=1 AND last_seen>=?1", [t])
                try db.run("DELETE FROM pages WHERE starred=0 AND \(hit)", [t])
                count = db.changes
                try db.run("DELETE FROM earlier WHERE closed_at>=?1 OR last_active>=?1", [t])
            case .site(let site):
                let s = SQLValue.text(site.lowercased()), like = SQLValue.text("%." + site.lowercased())
                try db.run("DELETE FROM pages WHERE host=? OR host LIKE ?", [s, like])
                count = db.changes
                try db.run("DELETE FROM earlier WHERE host=? OR host LIKE ?", [s, like])
                try db.run("DELETE FROM icons WHERE host=? OR host LIKE ?", [s, like])
            case .page(let key):
                try db.run("DELETE FROM pages WHERE url=?", [.text(key)])
                count = db.changes
                try db.run("DELETE FROM earlier WHERE url=?", [.text(key)])
            case .everything:
                count = Int(try db.query("SELECT count(*) FROM pages") { $0.int(0) }.first ?? 0)
                for t in ["visits", "vectors", "pages", "earlier", "icons"] { try db.run("DELETE FROM \(t)") }
            }
            try db.run("DELETE FROM icons WHERE host NOT IN (SELECT host FROM pages UNION SELECT host FROM earlier)")
        }
        // Other tabs' saved back lists can still name a forgotten page.
        if count > 0 { try db.run("UPDATE earlier SET state=NULL WHERE state IS NOT NULL") }
        await recall.reload()
        if compact { try vacuum() }
        return count
    }

    public func vacuum() throws {
        try db.exec("INSERT INTO pages_fts(pages_fts) VALUES('optimize')")
        db.dropStatements()
        try db.exec("PRAGMA wal_checkpoint(TRUNCATE)")
        try db.exec("VACUUM")
        try db.exec("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    // MARK: Looking

    public func stats() throws -> MemoryStats {
        var s = try db.query("SELECT count(*), coalesce(sum(hash IS NOT NULL),0), coalesce(sum(starred),0), min(first_seen) FROM pages") {
            var s = MemoryStats()
            s.pages = Int($0.int(0)); s.withText = Int($0.int(1)); s.starred = Int($0.int(2))
            s.oldest = $0.isNull(3) ? nil : Date(timeIntervalSince1970: $0.real(3))
            return s
        }.first ?? MemoryStats()
        for suffix in ["", "-wal"] {
            s.bytes += ((try? FileManager.default.attributesOfItem(atPath: path + suffix)[.size]) as? NSNumber)?.int64Value ?? 0
        }
        return s
    }

    public enum ExportFormat: Sendable { case markdown, json }

    public func export(_ format: ExportFormat, to file: URL) throws {
        FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let out = try FileHandle(forWritingTo: file)
        defer { try? out.close() }
        let iso = ISO8601DateFormatter()
        let ids = try db.query("SELECT id FROM pages ORDER BY first_seen") { $0.int(0) }
        try out.write(contentsOf: Data((format == .json ? "[" : "# Jay memory\n\n\(ids.count) pages, exported \(iso.string(from: Date()))\n").utf8))
        let enc = JSONEncoder()
        enc.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        for (i, id) in ids.enumerated() {
            guard let p = try db.query(Recall.pageSQL + " WHERE id=?", [.int(id)], Recall.page).first else { continue }
            switch format {
            case .markdown:
                try out.write(contentsOf: Data("\n---\n\n## \(p.title.isEmpty ? p.url : p.title)\n\n<\(p.url)>\n\(iso.string(from: p.firstSeen)), \(p.visits) visits\(p.starred ? ", starred" : "")\n\n\(p.body.replacingOccurrences(of: "\n", with: "\n\n"))\n".utf8))
            case .json:
                struct Item: Encodable { var url, title, byline, text, firstSeen, lastSeen: String; var visits: Int; var secondsRead: Double; var starred: Bool }
                let item = Item(url: p.url, title: p.title, byline: p.byline, text: p.body, firstSeen: iso.string(from: p.firstSeen),
                                lastSeen: iso.string(from: p.lastSeen), visits: p.visits, secondsRead: p.dwell, starred: p.starred)
                try out.write(contentsOf: Data((i == 0 ? "\n" : ",\n").utf8) + enc.encode(item))
            }
        }
        if format == .json { try out.write(contentsOf: Data("\n]\n".utf8)) }
    }

    private func recallChanged(_ e: StoreEvent) {
        let r = recall
        Task { await r.note(e) }
    }
}
