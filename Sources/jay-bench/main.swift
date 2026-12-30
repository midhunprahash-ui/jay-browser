import Foundation
import JayCore

// Seeds invented pages and prints how long real operations take. Misses are printed as misses.
struct Dice { var s: UInt64; mutating func next(_ n: Int) -> Int { s = s &* 6364136223846793005 &+ 1442695040888963407; return Int((s >> 33) % UInt64(n)) } }
var dice = Dice(s: 42)
let syllables = ["ka", "lo", "mi", "ren", "tus", "vel", "dor", "an", "shi", "pra", "bel", "cor", "fin", "gal", "hut", "jor", "nem", "ost", "qui", "sar"]
let real = "octopus river engine theory garden winter market signal bridge teacher harbour copper violin planet recipe battery library mountain letter shadow camera forest window kitchen language history science weather village station".split(separator: " ").map(String.init)
let words = real + (0..<24_000).map { _ in (0..<(2 + dice.next(3))).map { _ in syllables[dice.next(syllables.count)] }.joined() }
/// Common words are common and most words are rare, as in real text.
func word() -> String { let a = Double(dice.next(1_000_000)) / 1_000_000; return words[min(words.count - 1, Int(pow(a, 4) * Double(words.count)))] }
func text(_ n: Int) -> String { var o = ""; for i in 0..<n { o += word() + (i % 90 == 89 ? ".\n" : i % 14 == 13 ? ". " : " ") }; return o }

let count = CommandLine.arguments.dropFirst().first.flatMap(Int.init) ?? 10_000
let dir = FileManager.default.temporaryDirectory.appending(path: "jay-bench-\(UUID().uuidString)")
defer { try? FileManager.default.removeItem(at: dir) }
let clock = ContinuousClock()
func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }
func show(_ name: String, _ v: [Double], target: Double? = nil) {
    let s = v.sorted()
    func p(_ q: Double) -> Double { s[min(s.count - 1, Int(Double(s.count) * q))] }
    let verdict = target.map { p(0.95) <= $0 ? "  within \(Int($0)) ms" : "  MISSES \(Int($0)) ms" } ?? ""
    print(String(format: "%@  p50 %.1f  p95 %.1f  max %.1f ms  (%d runs)", name.padding(toLength: 38, withPad: " ", startingAt: 0), p(0.5), p(0.95), s.last!, s.count) + verdict)
}

let store = try MemoryStore(folder: dir)
var t = clock.now
for start in stride(from: 0, to: count, by: 1000) {
    let batch = (start..<min(count, start + 1000)).map { i in
        // Vectors here are random: they cost the same to scan as real ones.
        (capture: PageCapture(url: URL(string: "https://site\(i % 700).example/p/\(i)")!, title: text(7).replacingOccurrences(of: "\n", with: ""), headings: text(12), body: text(300 + dice.next(900))),
         at: Date().addingTimeInterval(-Double(dice.next(400 * 86400))), dwell: Double(dice.next(400)), vectors: (0..<5).map { _ in (0..<300).map { _ in Int8(dice.next(120) - 60) } })
    }
    try await store.seed(batch)
}
let stats = try await store.stats()
print(String(format: "%d pages seeded in %.1f s, %.0f MB on disk", stats.pages, ms(clock.now - t) / 1000, Double(stats.bytes) / 1_048_576))
t = clock.now
await store.recall.warm()
print(String(format: "warming up after launch: %.0f ms, in the background", ms(clock.now - t)))

var slow: [(Double, String)] = []
/// Every keystroke of a query, as Recall runs it.
func keystrokes(_ q: String) async throws -> [Double] {
    var out: [Double] = []
    for n in 1...q.count { let s = clock.now; _ = try await store.recall.search(String(q.prefix(n))); out.append(ms(clock.now - s)); slow.append((out.last!, String(q.prefix(n)))) }
    return out
}
var typing: [Double] = [], common: [Double] = [], typo: [Double] = [], filtered: [Double] = [], meaning: [Double] = []
for _ in 0..<12 { typing += try await keystrokes("\(word()) \(word()) \(word())") }
for i in 0..<40 { let s = clock.now; _ = try await store.recall.search("\(words[i % 12]) \(words[(i + 5) % 12])"); common.append(ms(clock.now - s)) }
for _ in 0..<40 { var w = Array(words[200 + dice.next(3000)] + "kalo"); w.swapAt(1, 2); let s = clock.now; _ = try await store.recall.search(String(w)); typo.append(ms(clock.now - s)) }
for i in 0..<40 { let s = clock.now; _ = try await store.recall.search("\(words[dice.next(300)]) \(["last month", "yesterday", "on site12.example", "in march"][i % 4])"); filtered.append(ms(clock.now - s)) }
for i in 0..<30 { let a = try await store.recall.search("\(real[i % real.count]) \(real[(i + 7) % real.count])"); let s = clock.now; _ = try await store.recall.deepen(a); meaning.append(ms(clock.now - s)) }
show("every keystroke, three-word queries", typing, target: 30)
if CommandLine.arguments.contains("--slowest") { for x in slow.sorted(by: { $0.0 > $1.0 }).prefix(12) { print(String(format: "    %.1f ms  %@", x.0, x.1)) } }
show("the most common words", common, target: 30)
show("misspelled words", typo, target: 30)
show("with a time or site filter", filtered, target: 30)
show("adding matches by meaning, after", meaning)

// Searching while pages are being written.
let writer = Task.detached { for i in 0..<60 { _ = try? await store.remember(PageCapture(url: URL(string: "https://new.example/\(i)")!, title: "New page \(i)", body: String(repeating: "octopus river engine theory \(i) garden winter market. ", count: 120))) } }
var busy: [Double] = []
for i in 0..<60 { let s = clock.now; _ = try await store.recall.search("\(real[i % 20]) \(real[(i + 3) % 20])"); busy.append(ms(clock.now - s)) }
await writer.value
show("searching while saving pages", busy, target: 30)
var saves: [Double] = []
for i in 0..<30 { let body = "The harbour was quiet in the winter morning. " + text(700); let s = clock.now; _ = try await store.remember(PageCapture(url: URL(string: "https://save.example/\(i)")!, title: "Saving \(i)", body: body)); saves.append(ms(clock.now - s)) }
show("saving one page, off the main thread", saves)
t = clock.now
let gone = try await store.forget(.site("site12.example"))
print(String(format: "forgetting one site (%d pages) and rewriting the file: %.1f s", gone, ms(clock.now - t) / 1000))
