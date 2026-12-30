import Foundation

public struct RecallQuery: Equatable, Sendable {
    public var raw = ""
    public var terms: [String] = []
    public var range: Range<Date>?
    public var rangeLabel: String?
    public var site: String?
    /// The last word is still being typed, so it matches as a prefix.
    public var lastIsPrefix = true
    public var text: String { terms.joined(separator: " ") }
    public init(raw: String = "", terms: [String] = []) { self.raw = raw; self.terms = terms }
    public var isEmpty: Bool { terms.isEmpty && range == nil && site == nil }
}

public struct QueryParser: Sendable {
    public var calendar: Calendar
    public var now: Date

    public init(now: Date = Date(), calendar: Calendar = .current) {
        self.now = now
        self.calendar = calendar
    }

    static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    static let numbers = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10]

    /// `isKnownSite` tells "on github" (a place you have been) apart from "put on shoes".
    public func parse(_ raw: String, isKnownSite: (String) -> Bool = { _ in false }) -> RecallQuery {
        var q = RecallQuery()
        q.raw = raw
        var words = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        q.lastIsPrefix = !(raw.last?.isWhitespace ?? true)

        if let i = words.firstIndex(where: { $0.lowercased().hasPrefix("site:") && $0.count > 5 }) {
            q.site = cleanSite(String(words[i].dropFirst(5)))
            words.remove(at: i)
        } else if let i = words.lastIndex(where: { ["on", "from"].contains($0.lowercased()) }), i + 1 < words.count {
            let name = words[i + 1].lowercased().trimmingCharacters(in: .punctuationCharacters)
            if !Self.weekdays.contains(name), name.contains(".") && WebAddress.parse(name) != nil || isKnownSite(name) {
                q.site = cleanSite(name)
                words.removeSubrange(i...(i + 1))
            }
        }

        scan: for i in words.indices {
            for n in stride(from: min(4, words.count - i), through: 1, by: -1) {
                let phrase = words[i..<(i + n)].map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ",.?!")) }
                if let (r, label) = timeRange(phrase) {
                    q.range = r
                    q.rangeLabel = label
                    words.removeSubrange(i..<(i + n))
                    break scan
                }
            }
        }
        q.terms = words.flatMap(Self.tokens)
        return q
    }

    private func cleanSite(_ s: String) -> String {
        var h = s.lowercased()
        if let u = URL(string: h), let host = u.host() { h = host }
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h.trimmingCharacters(in: CharacterSet(charactersIn: "/."))
    }

    /// Splits the way FTS5's unicode61 tokenizer does: letters and digits only.
    public static func tokens(_ s: String) -> [String] {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .split { !($0.isLetter || $0.isNumber) }.map(String.init)
    }

    private func day(_ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now))!
    }

    private func unit(_ c: Calendar.Component, _ offset: Int) -> Range<Date> {
        let d = calendar.date(byAdding: c, value: offset, to: now)!
        let i = calendar.dateInterval(of: c, for: d)!
        return i.start..<i.end
    }

    private func month(_ m: Int, year: Int?) -> Range<Date> {
        let c = calendar.dateComponents([.year, .month], from: now)
        // With no year, take the most recent such month that has begun.
        let y = year ?? (m <= c.month! ? c.year! : c.year! - 1)
        let start = calendar.date(from: DateComponents(year: y, month: m, day: 1))!
        return start..<calendar.date(byAdding: .month, value: 1, to: start)!
    }

    private func timeRange(_ w: [String]) -> (Range<Date>, String)? {
        let soon = now.addingTimeInterval(60)
        switch w {
        case ["today"]: return (day(0)..<day(1), "today")
        case ["yesterday"]: return (day(-1)..<day(0), "yesterday")
        case ["this", "morning"]: return (day(0)..<day(0).addingTimeInterval(12 * 3600), "this morning")
        case ["last", "night"]: return (day(0).addingTimeInterval(-6 * 3600)..<day(0).addingTimeInterval(5 * 3600), "last night")
        case ["last", "hour"], ["past", "hour"]: return (now.addingTimeInterval(-3600)..<soon, "in the last hour")
        case ["this", "week"]: return (unit(.weekOfYear, 0), "this week")
        // People say "last week" loosely. Start at the calendar week and run to its end.
        case ["last", "week"]: return (unit(.weekOfYear, -1), "last week")
        case ["past", "week"]: return (day(-7)..<soon, "in the past week")
        case ["this", "month"]: return (unit(.month, 0), "this month")
        case ["last", "month"]: return (unit(.month, -1), "last month")
        case ["past", "month"]: return (day(-30)..<soon, "in the past month")
        case ["this", "year"]: return (unit(.year, 0), "this year")
        case ["last", "year"]: return (unit(.year, -1), "last year")
        default: break
        }
        if w.count == 3, w[2] == "ago", let n = Int(w[0]) ?? Self.numbers[w[0]], n > 0, n < 1000 {
            let label = w.joined(separator: " ")
            switch w[1] {
            case "day", "days": return (day(-n)..<day(-n + 1), label)
            case "week", "weeks": return (unit(.weekOfYear, -n), label)
            case "month", "months": return (unit(.month, -n), label)
            case "year", "years": return (unit(.year, -n), label)
            case "hour", "hours": return (now.addingTimeInterval(-Double(n + 1) * 3600)..<now.addingTimeInterval(-Double(n - 1) * 3600), label)
            default: return nil
            }
        }
        if w.count == 2, w[0] == "on" || w[0] == "last", let i = Self.weekdays.firstIndex(of: w[1]) {
            let today = calendar.component(.weekday, from: now) - 1
            let back = (today - i + 7) % 7 == 0 ? 7 : (today - i + 7) % 7
            return (day(-back)..<day(-back + 1), "on " + w[1].capitalized)
        }
        if w.count >= 2, let i = Self.months.firstIndex(of: w[w.count == 3 ? 1 : (["in", "last", "since"].contains(w[0]) ? 1 : 0)]) {
            let m = i + 1, name = Self.months[i].capitalized
            if w.count == 2, w[0] == "in" || w[0] == "last" { return (month(m, year: nil), "in " + name) }
            if w.count == 2, w[0] == "since" { return (month(m, year: nil).lowerBound..<soon, "since " + name) }
            let y = Int(w[w.count - 1])
            if let y, (1990...2200).contains(y), w.count == 2 || w[0] == "in" { return (month(m, year: y), "in \(name) \(y)") }
        }
        if w.count == 2, w[0] == "in", let y = Int(w[1]), (1990...2200).contains(y) {
            let s = calendar.date(from: DateComponents(year: y, month: 1, day: 1))!
            return (s..<calendar.date(byAdding: .year, value: 1, to: s)!, "in \(y)")
        }
        return nil
    }
}
