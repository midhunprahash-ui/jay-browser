import Foundation

public struct ImportedLink: Equatable, Sendable {
    public var url: URL
    public var title: String
    public var at: Date
    public var visits: Int
}

public enum Importers {
    /// The bookmarks file every major browser can export.
    public static func bookmarks(html: String) -> [ImportedLink] {
        guard let re = try? NSRegularExpression(pattern: "<a\\s([^>]*)>(.*?)</a>", options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        let ns = html as NSString
        return re.matches(in: html, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            let attrs = ns.substring(with: m.range(at: 1))
            guard let href = attribute("href", attrs), let url = URL(string: unescape(href)), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            let title = unescape(ns.substring(with: m.range(at: 2)).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
            let at = attribute("add_date", attrs).flatMap(Double.init).map { Date(timeIntervalSince1970: $0) } ?? Date()
            return ImportedLink(url: url, title: title.trimmingCharacters(in: .whitespacesAndNewlines), at: at, visits: 0)
        }
    }

    private static func attribute(_ name: String, _ s: String) -> String? {
        guard let r = s.range(of: "\\b\(name)\\s*=\\s*\"[^\"]*\"", options: [.regularExpression, .caseInsensitive]) else { return nil }
        let v = s[r]
        guard let q = v.firstIndex(of: "\"") else { return nil }
        return String(v[v.index(after: q)...].dropLast())
    }

    static func unescape(_ s: String) -> String {
        var s = s
        for (a, b) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " "), ("&amp;", "&")] { s = s.replacingOccurrences(of: a, with: b) }
        return s
    }

    /// Reads a Chromium "History" file. Works on a copy, because the browser keeps its own file locked.
    public static func chromiumHistory(file: URL, limit: Int = 50_000) throws -> [ImportedLink] {
        let dir = FileManager.default.temporaryDirectory.appending(path: "jay-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let copy = dir.appending(path: "History")
        try FileManager.default.copyItem(at: file, to: copy)
        let db = try Database(path: copy.path)
        return try db.query("SELECT url,title,visit_count,last_visit_time FROM urls WHERE hidden=0 ORDER BY last_visit_time DESC LIMIT ?", [.int(Int64(limit))]) { r -> ImportedLink? in
            guard let u = URL(string: r.text(0)), ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return nil }
            // Chromium counts microseconds from 1601.
            let t = Double(r.int(3)) / 1_000_000 - 11_644_473_600
            return ImportedLink(url: u, title: r.text(1), at: t > 0 ? Date(timeIntervalSince1970: t) : Date(), visits: Int(r.int(2)))
        }.compactMap { $0 }
    }
}

extension MemoryStore {
    /// Imports go through the same policy as browsing, so a bank in old history stays out.
    public func importLinks(_ links: [ImportedLink], starred: Bool, policy: MemoryPolicy) throws -> Int {
        var rules = policy
        rules.pausedUntil = nil
        rules.enabled = true
        // A bookmark is something you chose to keep, so only secrets in the address stop it.
        let ok = links.filter { starred ? !MemoryPolicy.hasSecretInAddress($0.url) : rules.verdict(url: $0.url, isPrivate: false) == .remember }
        if starred {
            for l in ok { try setStar(l.url, title: l.title, on: true, at: l.at) }
        } else {
            try seed(ok.map { (PageCapture(url: $0.url, title: $0.title), $0.at, 0, []) })
        }
        return ok.count
    }
}
