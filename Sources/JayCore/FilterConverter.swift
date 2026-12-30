import Foundation

/// Turns Adblock Plus style lists (EasyList, EasyPrivacy) into WebKit content rule lists.
public struct FilterConverter {
    public struct Output: Sendable {
        /// Each string is one JSON rule list, small enough for WebKit's limit.
        public var lists: [String] = []
        public var converted = 0
        public var skipped = 0
    }

    private struct Rule {
        var trigger: [String: Any]
        var action: [String: Any]
    }

    public static func convert(_ text: String, perList: Int = 40_000) -> Output {
        var out = Output()
        var blocks: [Rule] = [], exceptions: [Rule] = [], pageExceptions: [Rule] = []
        var generic: [String] = [], specific: [(String, [String], [String])] = [], unhide: [String: [String]] = [:]

        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("[") { continue }
            if let c = cosmetic(line) {
                switch c {
                case .hide(let sel, let on, let off):
                    if on.isEmpty && off.isEmpty { generic.append(sel) } else { specific.append((sel, on, off)) }
                    out.converted += 1
                case .unhide(let sel, let on):
                    unhide[sel, default: []] += on
                    out.converted += 1
                case .unsupported: out.skipped += 1
                }
                continue
            }
            guard let (rule, kind) = network(line) else { out.skipped += 1; continue }
            out.converted += 1
            switch kind {
            case .block: blocks.append(rule)
            case .exception: exceptions.append(rule)
            case .page: pageExceptions.append(rule)
            }
        }

        var hides: [Rule] = []
        for s in Set(generic).sorted() {
            var t: [String: Any] = ["url-filter": ".*"]
            if let ex = unhide[s], !ex.isEmpty { t["unless-domain"] = ex.map { "*" + $0 } }
            hides.append(Rule(trigger: t, action: ["type": "css-display-none", "selector": s]))
        }
        for (s, on, off) in specific {
            var t: [String: Any] = ["url-filter": ".*"]
            let dropped = Set(unhide[s] ?? [])
            let keep = on.filter { !dropped.contains($0) }
            if on.isEmpty { t["unless-domain"] = Set(off).union(dropped).sorted().map { "*" + $0 } }
            else if keep.isEmpty { continue }
            else { t["if-domain"] = keep.map { "*" + $0 } }
            hides.append(Rule(trigger: t, action: ["type": "css-display-none", "selector": s]))
        }

        // Going to a page on purpose is never blocked, only what a page loads.
        let topLevel = Rule(trigger: ["url-filter": ".*", "resource-type": ["document"], "load-context": ["top-frame"]], action: ["type": "ignore-previous-rules"])
        func emit(_ rules: [Rule]) {
            let objects = rules.map { ["trigger": $0.trigger, "action": $0.action] }
            if let d = try? JSONSerialization.data(withJSONObject: objects, options: [.withoutEscapingSlashes]) { out.lists.append(String(decoding: d, as: UTF8.self)) }
        }
        for start in stride(from: 0, to: blocks.count, by: perList) {
            emit(Array(blocks[start..<min(start + perList, blocks.count)]) + [topLevel] + exceptions + pageExceptions)
        }
        for start in stride(from: 0, to: hides.count, by: perList) {
            emit(Array(hides[start..<min(start + perList, hides.count)]) + pageExceptions)
        }
        return out
    }

    // MARK: Element hiding

    private enum Cosmetic { case hide(String, [String], [String]), unhide(String, [String]), unsupported }

    private static func cosmetic(_ line: String) -> Cosmetic? {
        for mark in ["#@#", "#?#", "#$#", "#@?#", "#@$#", "##"] {
            guard let r = line.range(of: mark) else { continue }
            let head = line[..<r.lowerBound]
            // A "##" inside a URL pattern would follow a slash or a separator.
            if head.contains("/") || head.contains("^") || head.contains("$") { continue }
            let selector = String(line[r.upperBound...])
            guard mark == "##" || mark == "#@#", isPlainSelector(selector) else { return .unsupported }
            var on: [String] = [], off: [String] = []
            for d in head.split(separator: ",") {
                let neg = d.hasPrefix("~")
                guard let name = domain(neg ? d.dropFirst() : d) else { continue }
                if neg { off.append(name) } else { on.append(name) }
            }
            if !head.isEmpty && on.isEmpty && off.isEmpty { return .unsupported }
            if mark == "#@#" { return on.isEmpty ? .unsupported : .unhide(selector, on) }
            return .hide(selector, on, off)
        }
        return nil
    }

    private static func isPlainSelector(_ s: String) -> Bool {
        guard !s.isEmpty, s.utf8.allSatisfy({ $0 < 128 }), !s.hasPrefix("+js"), !s.hasPrefix("^"), !s.contains("{") else { return false }
        for bad in [":has-text", ":contains", ":matches-", ":upward", ":xpath", ":-abp-", ":style(", ":remove", ":min-text", ":watch-attr", ":nth-ancestor", ":others", ":if("] where s.contains(bad) {
            return false
        }
        return true
    }

    private static func domain<S: StringProtocol>(_ s: S) -> String? {
        let d = s.lowercased()
        guard !d.isEmpty, !d.contains("*"), !d.hasPrefix("/"), d.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        return d
    }

    // MARK: Network rules

    private enum Kind { case block, exception, page }

    private static func network(_ raw: String) -> (Rule, Kind)? {
        var line = Substring(raw)
        let exception = line.hasPrefix("@@")
        if exception { line = line.dropFirst(2) }
        if line.hasPrefix("/"), line.dropFirst().contains("/"), line.hasSuffix("/") || line.contains("/$") { return nil }  // regular expressions

        var options: [Substring] = []
        if let i = line.lastIndex(of: "$"), i != line.startIndex || line.count > 1 {
            let tail = line[line.index(after: i)...]
            if tail.first.map({ $0.isLetter || $0 == "~" }) == true, !tail.contains("/") || tail.contains("domain=") {
                options = tail.split(separator: ",")
                line = line[..<i]
            }
        }

        var trigger: [String: Any] = [:]
        var types: Set<String> = [], notTypes: Set<String> = [], subframe = false, page = false
        for o in options {
            let neg = o.hasPrefix("~")
            let name = (neg ? o.dropFirst() : o).lowercased()
            if name.hasPrefix("domain=") {
                var on: [String] = [], off: [String] = []
                for d in name.dropFirst(7).split(separator: "|") {
                    let n = d.hasPrefix("~")
                    guard let v = domain(n ? d.dropFirst() : d) else { continue }
                    if n { off.append("*" + v) } else { on.append("*" + v) }
                }
                // WebKit takes one or the other. The positive list is the narrower promise.
                if !on.isEmpty { trigger["if-domain"] = on } else if !off.isEmpty { trigger["unless-domain"] = off } else { return nil }
                continue
            }
            let mapped: [String]
            switch name {
            case "third-party", "3p": trigger["load-type"] = [neg ? "first-party" : "third-party"]; continue
            case "first-party", "1p": trigger["load-type"] = [neg ? "third-party" : "first-party"]; continue
            case "match-case": trigger["url-filter-is-case-sensitive"] = true; continue
            case "important", "all": continue
            case "script": mapped = ["script"]
            case "image": mapped = ["image"]
            case "stylesheet", "css": mapped = ["style-sheet"]
            case "font": mapped = ["font"]
            case "media": mapped = ["media"]
            // Never "raw", which is all of these at once: EasyPrivacy's "*$ping,third-party" would stop every fetch.
            case "xmlhttprequest", "xhr": mapped = ["fetch"]
            case "websocket": mapped = ["websocket"]
            case "ping": mapped = ["ping"]
            case "other", "object": mapped = ["other"]
            case "popup": mapped = ["popup"]
            case "subdocument", "frame":
                if neg { notTypes.insert("document") } else { subframe = true }
                continue
            case "document", "doc", "elemhide", "ehide", "generichide", "ghide", "specifichide", "genericblock":
                guard exception, !neg else { return nil }
                page = true
                continue
            default: return nil  // csp, redirect, removeparam and others have no WebKit form
            }
            if neg { notTypes.formUnion(mapped) } else { types.formUnion(mapped) }
        }

        guard let filter = pattern(line) else { return nil }
        trigger["url-filter"] = filter
        if page {
            trigger["resource-type"] = ["document"]
            return (Rule(trigger: trigger, action: ["type": "ignore-previous-rules"]), .page)
        }
        if subframe {
            if types.isEmpty { trigger["load-context"] = ["child-frame"] }
            types.insert("document")
        }
        if types.isEmpty, !notTypes.isEmpty {
            types = Set(["document", "image", "style-sheet", "script", "font", "fetch", "websocket", "ping", "other", "svg-document", "media", "popup"]).subtracting(notTypes)
        }
        if !types.isEmpty { trigger["resource-type"] = types.sorted() }
        return (Rule(trigger: trigger, action: ["type": exception ? "ignore-previous-rules" : "block"]), exception ? .exception : .block)
    }

    static func pattern(_ p: Substring) -> String? {
        var s = p, out = ""
        guard s.utf8.allSatisfy({ $0 < 128 && $0 > 32 }) else { return nil }
        if s.hasPrefix("||") { out = "^[a-z-]+://([^/:]+\\.)?"; s = s.dropFirst(2) }
        else if s.hasPrefix("|") { out = "^"; s = s.dropFirst() }
        let end = s.hasSuffix("|")
        if end { s = s.dropLast() }
        while s.hasPrefix("*") { s = s.dropFirst() }
        while s.hasSuffix("*") { s = s.dropLast() }
        if s.isEmpty { return p == "*" || p.isEmpty ? ".*" : nil }
        // Very short unanchored patterns would match half the web.
        if out.isEmpty && !end && s.filter({ $0.isLetter || $0.isNumber }).count < 3 { return nil }
        for ch in s {
            switch ch {
            case "*": out += ".*"
            case "^": out += "[^a-zA-Z0-9_.%-]"
            case ".", "?", "+", "(", ")", "[", "]", "{", "}", "\\", "$", "|": out += "\\" + String(ch)
            default: out.append(ch)
            }
        }
        return end ? out + "$" : out
    }
}
