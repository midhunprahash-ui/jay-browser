import Foundation

public enum SearchEngine: String, Codable, CaseIterable, Sendable {
    case duckduckgo, google, kagi, brave, ecosia

    public var name: String {
        switch self {
        case .duckduckgo: "DuckDuckGo"
        case .google: "Google"
        case .kagi: "Kagi"
        case .brave: "Brave Search"
        case .ecosia: "Ecosia"
        }
    }

    private static func encode(_ q: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return q.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    public func searchURL(_ q: String) -> URL {
        let e = Self.encode(q)
        let s = switch self {
        case .duckduckgo: "https://duckduckgo.com/?q=\(e)"
        case .google: "https://www.google.com/search?q=\(e)"
        case .kagi: "https://kagi.com/search?q=\(e)"
        case .brave: "https://search.brave.com/search?q=\(e)"
        case .ecosia: "https://www.ecosia.org/search?q=\(e)"
        }
        return URL(string: s)!
    }

    /// Used only when the person turns suggestions on. All of these answer in OpenSearch JSON.
    public func suggestURL(_ q: String) -> URL {
        let e = Self.encode(q)
        let s = switch self {
        case .duckduckgo: "https://duckduckgo.com/ac/?type=list&q=\(e)"
        case .google: "https://suggestqueries.google.com/complete/search?client=firefox&q=\(e)"
        case .kagi: "https://kagi.com/api/autosuggest?q=\(e)"
        case .brave: "https://search.brave.com/api/suggest?q=\(e)"
        case .ecosia: "https://ac.ecosia.org/?type=list&q=\(e)"
        }
        return URL(string: s)!
    }

    public static func parseSuggestions(_ data: Data) -> [String] {
        guard let a = try? JSONSerialization.jsonObject(with: data) as? [Any], a.count > 1 else { return [] }
        return (a[1] as? [String]) ?? []
    }
}

public enum WebAddress {
    /// Turns typed text into a URL when it looks like an address, or nil when it is a search.
    public static func parse(_ raw: String) -> URL? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains(where: \.isWhitespace) else { return nil }
        if let c = URLComponents(string: s), let scheme = c.scheme?.lowercased() {
            if ["http", "https"].contains(scheme) { return (c.host ?? "").isEmpty ? nil : c.url }
            if scheme == "file" || (scheme == "about" && s.lowercased() == "about:blank") { return c.url }
        }
        // "site:github.com" is a filter, not an address.
        if s.lowercased().hasPrefix("site:") { return nil }
        let hostPort = s.prefix { !"/?#".contains($0) }
        guard !hostPort.contains("@") else { return nil }
        let parts = hostPort.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 2, let host = parts.first.map(String.init), !host.isEmpty else { return nil }
        if parts.count == 2, UInt16(parts[1]) == nil { return nil }
        if isLoopback(host) || isIPv4(host) { return URL(string: "http://" + s) }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }),
              let tld = labels.last, tld.count >= 2, tld.allSatisfy(\.isLetter),
              host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }) else { return nil }
        // Names such as "main.swift" or "notes.md" are far more often files than sites.
        if labels.count == 2, s == String(host), fileExtensions.contains(tld.lowercased()) { return nil }
        return URL(string: "https://" + s)
    }

    private static let fileExtensions: Set<String> = [
        "swift", "js", "ts", "tsx", "json", "txt", "pdf", "png", "jpg", "html", "css", "cpp", "yml", "yaml", "toml", "csv", "doc", "docx",
    ]

    public static func isLoopback(_ host: String) -> Bool {
        let h = host.lowercased()
        return h == "localhost" || h.hasSuffix(".localhost") || h.hasPrefix("127.") || h == "::1" || h == "[::1]" || h == "0.0.0.0"
    }

    static func octets(_ host: String) -> [UInt8]? {
        let p = host.split(separator: ".", omittingEmptySubsequences: false)
        guard p.count == 4 else { return nil }
        let o = p.compactMap { UInt8($0) }
        return o.count == 4 ? o : nil
    }

    static func isIPv4(_ host: String) -> Bool { octets(host) != nil }

    public static func isPrivateNetwork(_ host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if isLoopback(h) { return true }
        for s in [".local", ".internal", ".lan", ".home", ".home.arpa", ".test", ".intranet", ".corp"] where h.hasSuffix(s) { return true }
        if let o = octets(h) {
            return o[0] == 10 || o[0] == 0 || (o[0] == 172 && (16...31).contains(o[1])) || (o[0] == 192 && o[1] == 168)
                || (o[0] == 169 && o[1] == 254) || (o[0] == 100 && (64...127).contains(o[1]))
        }
        if h.contains(":") { return h.hasPrefix("fc") || h.hasPrefix("fd") || h.hasPrefix("fe8") || h.hasPrefix("fe9") || h.hasPrefix("fea") || h.hasPrefix("feb") }
        return !h.contains(".")
    }

    private static let trackingParams: Set<String> = [
        "fbclid", "gclid", "dclid", "msclkid", "mc_cid", "mc_eid", "igshid", "yclid", "_hsenc", "_hsmi", "ref_src", "vero_id", "wickedid", "twclid",
    ]

    /// The key a page is remembered under: no tracking parameters, and no in-page fragment.
    public static func normalize(_ url: URL) -> String {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url.absoluteString }
        c.scheme = c.scheme?.lowercased()
        c.host = c.host?.lowercased()
        if let f = c.fragment, !(f.hasPrefix("/") || f.hasPrefix("!")) { c.fragment = nil }
        if let items = c.percentEncodedQueryItems {
            let kept = items.filter { !$0.name.lowercased().hasPrefix("utm_") && !trackingParams.contains($0.name.lowercased()) }
            if kept.count != items.count { c.percentEncodedQueryItems = kept.isEmpty ? nil : kept }
        }
        if c.path.isEmpty { c.path = "/" }
        return c.string ?? url.absoluteString
    }

    public static func displayHost(_ url: URL?) -> String {
        guard let h = url?.host() else { return "" }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }
}
