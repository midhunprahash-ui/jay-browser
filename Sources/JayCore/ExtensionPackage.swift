import Foundation

/// Checks an extension someone picked before WebKit reads it, and says in plain words what it asks for.
public enum ExtensionPackage {
    public enum Problem: Error, Equatable, LocalizedError {
        case notAnArchive, unsafe, tooBig
        public var errorDescription: String? {
            switch self {
            case .notAnArchive: "It is not a zip or crx file that Jay can read."
            case .unsafe: "It contains links to files outside itself, so Jay will not open it."
            case .tooBig: "It is larger than an extension should be."
            }
        }
    }
    public static let limit = 300_000_000

    /// A .crx file is a zip with a signed header in front. Returns the zip, once it has been checked.
    public static func zip(from d: Data) throws -> Data {
        let d = Data(d)
        guard d.count > 22 else { throw Problem.notAnArchive }
        guard d.count < limit else { throw Problem.tooBig }
        var z = d
        if d.starts(with: Data("Cr24".utf8)) {
            let start: Int
            switch int(d, 4, 4) {
            case 2: start = 16 + int(d, 8, 4) + int(d, 12, 4)
            case 3: start = 12 + int(d, 8, 4)
            default: throw Problem.notAnArchive
            }
            guard start < d.count - 22 else { throw Problem.notAnArchive }
            z = Data(d[start...])
        }
        try check(z)
        return z
    }

    private static func int(_ d: Data, _ at: Int, _ n: Int) -> Int { (0..<n).reduce(0) { $0 | Int(d[at + $1]) << (8 * $1) } }

    /// Reads the list of files at the end of a zip and refuses links, paths that climb out, and huge contents.
    private static func check(_ d: Data) throws {
        guard d.count > 22, d.starts(with: [0x50, 0x4B, 3, 4]),
              let end = stride(from: d.count - 22, through: max(0, d.count - 65_557), by: -1).first(where: { d[$0] == 0x50 && int(d, $0, 4) == 0x06054b50 }) else { throw Problem.notAnArchive }
        var at = int(d, end + 16, 4), total = 0
        for _ in 0..<int(d, end + 10, 2) {
            guard at + 46 <= d.count, int(d, at, 4) == 0x02014b50 else { throw Problem.notAnArchive }
            let name = int(d, at + 28, 2), mode = int(d, at + 38, 4) >> 16
            guard at + 46 + name <= d.count else { throw Problem.notAnArchive }
            let path = String(decoding: d[(at + 46)..<(at + 46 + name)], as: UTF8.self)
            if mode & 0xF000 == 0xA000 || path.hasPrefix("/") || path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains("..") { throw Problem.unsafe }
            total += int(d, at + 24, 4)
            if total > limit { throw Problem.tooBig }
            at += 46 + name + int(d, at + 30, 2) + int(d, at + 32, 2)
        }
    }

    /// An unpacked extension: no links that lead elsewhere, and a sane size.
    public static func check(folder: URL) throws {
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .fileSizeKey]
        guard FileManager.default.fileExists(atPath: folder.appending(path: "manifest.json").path) else { throw Problem.notAnArchive }
        var total = 0
        let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys)
        while let u = all?.nextObject() as? URL {
            let v = try u.resourceValues(forKeys: Set(keys))
            if v.isSymbolicLink == true { throw Problem.unsafe }
            total += v.fileSize ?? 0
            if total > limit { throw Problem.tooBig }
        }
    }

    // MARK: Words

    private static let known: [String: String] = [
        "activeTab": "Read and change the page in front when you click its button",
        "tabs": "See the address and title of your open tabs",
        "webNavigation": "See which pages you go to",
        "webRequest": "See what the pages you open load",
        "cookies": "Read and change cookies on those sites, which can include being signed in",
        "declarativeNetRequest": "Block or change what pages load",
        "declarativeNetRequestWithHostAccess": "Block or change what pages load",
        "declarativeNetRequestFeedback": "See which of its blocking rules were used",
        "clipboardWrite": "Put things on the clipboard",
    ]
    /// Harmless enough not to list, but supported.
    private static let quiet: Set<String> = ["alarms", "contextMenus", "menus", "scripting", "storage", "unlimitedStorage"]

    public static func words(permissions: [String], sites: [String]) -> [String] {
        var out: [String] = []
        let hosts = sites.map(host)
        if hosts.contains(nil) { out.append("Read and change everything on every site you open") }
        else if !hosts.isEmpty {
            let h = Set(hosts.compactMap { $0 }).sorted()
            out.append("Read and change pages on " + (h.count > 6 ? h.prefix(6).joined(separator: ", ") + " and \(h.count - 6) more" : h.joined(separator: ", ")))
        }
        for p in permissions.sorted() { if let w = known[p], !out.contains(w) { out.append(w) } }
        return out
    }

    /// Asked for in the manifest, but not something Jay or WebKit offers.
    public static func missing(_ asked: [String]) -> [String] {
        asked.filter { known[$0] == nil && !quiet.contains($0) && !$0.contains("/") && $0 != "<all_urls>" }.sorted()
    }

    /// The host in a match pattern. Nil means every site.
    static func host(_ pattern: String) -> String? {
        guard let r = pattern.range(of: "://") else { return nil }
        let h = pattern[r.upperBound...].prefix { $0 != "/" }
        let s = h.hasPrefix("*.") ? String(h.dropFirst(2)) : String(h)
        // "*.com" is as good as everywhere.
        return s == "*" || s.isEmpty || !(s.contains(".") || s == "localhost") ? nil : s
    }
}

public enum Version {
    public static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int]? {
            let p = s.drop { $0 == "v" }.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            return p.isEmpty || p.contains(nil) ? nil : p.compactMap { $0 } + Array(repeating: 0, count: max(0, 4 - p.count))
        }
        guard let x = parts(a), let y = parts(b) else { return false }
        return y.lexicographicallyPrecedes(x)
    }
}
