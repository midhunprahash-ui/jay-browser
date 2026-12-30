import Foundation
import CryptoKit

public enum Passages {
    public static let maxBody = 200_000

    /// Collapses runs of spaces, keeps one newline between blocks and caps the size.
    public static func clean(_ text: String) -> String {
        var out = "", count = 0
        out.reserveCapacity(min(text.utf8.count, maxBody))
        for line in text.split(whereSeparator: \.isNewline) {
            let l = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if l.isEmpty { continue }
            count += l.utf8.count + 1
            if count > maxBody { break }
            if !out.isEmpty { out += "\n" }
            out += l
        }
        return out
    }

    /// Pages repeat their title as a heading. The saved text does not need it twice.
    public static func dropTitle(_ body: String, title: String) -> String {
        var lines = body.split(separator: "\n", omittingEmptySubsequences: false)
        if let i = lines.prefix(4).firstIndex(where: { $0.count > 7 && title.lowercased().hasPrefix($0.lowercased()) }) { lines.remove(at: i) }
        return lines.joined(separator: "\n")
    }

    public static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.lowercased().utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Paragraph-sized pieces for meaning-based matching. The same body always gives the same pieces.
    public static func chunks(_ body: String, limit: Int = 6) -> [String] {
        var out: [String] = [], current = ""
        for block in body.split(separator: "\n") {
            if block.count < 40 && current.isEmpty { continue }
            if current.count + block.count > 320, !current.isEmpty {
                out.append(current); current = ""
                if out.count == limit { return out }
            }
            current += (current.isEmpty ? "" : " ") + block.prefix(320)
        }
        if !current.isEmpty, out.count < limit { out.append(current) }
        return out
    }
}

/// Finds the closest remembered word to a mistyped one. Kept in memory only, so forgetting a page
/// leaves no list of its words on disk.
public struct Vocabulary: Sendable {
    private var buckets: [Int: [[UInt8]]] = [:]
    private var known: Set<String> = []

    public init() {}
    public var count: Int { known.count }
    /// Short words are not kept, so for them the answer is always yes.
    public func contains(_ w: String) -> Bool { w.utf8.count < 4 || w.utf8.count > 24 || known.contains(w) }

    public mutating func insert(_ word: String) {
        let u = Array(word.utf8)
        guard (4...24).contains(u.count), !u.contains(where: { $0 >= 48 && $0 <= 57 }), known.insert(word).inserted else { return }
        buckets[u.count, default: []].append(u)
    }

    public func closest(to word: String) -> String? {
        let w = Array(word.utf8)
        guard w.count >= 4 else { return nil }
        let allowed = w.count >= 8 ? 2 : 1
        var best: [UInt8]?, bestScore = Double(allowed) + 1
        for n in (w.count - allowed)...(w.count + allowed) {
            for c in buckets[n] ?? [] {
                let d = Self.distance(w, c, limit: allowed)
                guard d <= allowed else { continue }
                // Prefer words that start the same way: most typing slips are not on the first letter.
                let s = Double(d) + (c.first == w.first ? 0 : 0.5) + (c.count == w.count ? 0 : 0.1)
                if s < bestScore { bestScore = s; best = c }
            }
        }
        return best.map { String(decoding: $0, as: UTF8.self) }
    }

    /// Edit distance where swapping two neighbouring letters counts as one slip.
    static func distance(_ a: [UInt8], _ b: [UInt8], limit: Int) -> Int {
        if abs(a.count - b.count) > limit { return limit + 1 }
        return withUnsafeTemporaryAllocation(of: Int.self, capacity: (b.count + 1) * 3) { buf in
            let w = b.count + 1
            var two = 0, one = w, cur = 2 * w
            for j in 0..<w { buf[one + j] = j; buf[two + j] = 0 }
            for i in 1...a.count {
                buf[cur] = i
                var low = i
                for j in 1..<w {
                    let cost = a[i - 1] == b[j - 1] ? 0 : 1
                    var v = min(buf[one + j] + 1, buf[cur + j - 1] + 1, buf[one + j - 1] + cost)
                    if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { v = min(v, buf[two + j - 2] + 1) }
                    buf[cur + j] = v
                    low = min(low, v)
                }
                if low > limit { return limit + 1 }
                (two, one, cur) = (one, cur, two)
            }
            return buf[one + b.count]
        }
    }
}
