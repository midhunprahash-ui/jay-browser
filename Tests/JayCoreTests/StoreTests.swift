import Foundation
import Testing
@testable import JayCore

@Suite struct StoreTests {
    @Test func findsByBodyWordsAndMarksThem() async throws {
        try await withStore { s, _ in
            for p in [octopus, bread, sqlite] { _ = try await s.visit(p.url, title: p.title); _ = try await s.remember(p) }
            let a = try await s.recall.search("chemotactile recep")
            #expect(a.strong)
            #expect(a.hits.map(\.title) == [octopus.title])
            #expect(a.hits[0].passage.contains("\u{2}chemotactile\u{3}"))
            #expect(octopus.body.contains(a.hits[0].anchor))
            #expect(a.hits[0].url == "https://nature.example/octopus")
        }
    }

    @Test func titleOutranksBody() async throws {
        try await withStore { s, _ in
            let inBody = PageCapture(url: URL(string: "https://a.example/1")!, title: "Garden notes", body: "Somewhere in this long page about soil and tools the word lighthouse appears just once, near the end.")
            let inTitle = PageCapture(url: URL(string: "https://a.example/2")!, title: "The lighthouse keeper", body: "A quiet story about a person who lives by the sea and keeps a lamp burning through the winter storms.")
            for p in [inBody, inTitle] { _ = try await s.remember(p) }
            #expect(try await s.recall.search("lighthouse").hits.map(\.title) == ["The lighthouse keeper", "Garden notes"])
        }
    }

    @Test func findsOtherEndings() async throws {
        try await withStore { s, _ in
            let near = PageCapture(url: URL(string: "https://a.example/near")!, title: "Cuttlefish dream in colour", body: "Its arms twitch while it sleeps on the sand, and the octopus next door does exactly the same thing.")
            for p in [near, octopus, bread] { _ = try await s.remember(p) }
            #expect(try await s.recall.search("octopus arms").hits.map(\.title) == [octopus.title, near.title])
            #expect(try await s.recall.search("feeding starters ").hits.first?.title == bread.title)
            #expect(try await s.recall.search("fermentatio").hits.first?.title == bread.title)
        }
    }

    @Test func firstLettersOfAWord() async throws {
        try await withStore { s, _ in
            for p in [octopus, bread] { _ = try await s.remember(p) }
            let r = s.recall
            #expect(try await r.search("s").hits.first?.title == bread.title)
            #expect(try await r.search("octopus s").hits.map(\.title) == [octopus.title])
            #expect(try await r.search("octopus q").hits.map(\.title) == [octopus.title])
            // Two letters that start no title still look in the text.
            #expect(try await r.search("re").hits.isEmpty == false)
        }
    }

    @Test func savedTextDropsTheRepeatedTitle() {
        #expect(Passages.dropTitle("Menu\nWhy jays hide acorns\nThey forget some.", title: "Why jays hide acorns - Bird Weekly") == "Menu\nThey forget some.")
        #expect(Passages.dropTitle("Why\nText", title: "Why jays") == "Why\nText")
    }

    @Test func recencyBreaksTies() async throws {
        try await withStore { s, _ in
            let now = date("2026-06-15 12:00")
            for (i, d) in ["2026-01-02 09:00", "2026-06-14 09:00"].enumerated() {
                let u = URL(string: "https://site\(i).example/")!
                _ = try await s.visit(u, title: "Quarterly turbine report", at: date(d))
                _ = try await s.remember(PageCapture(url: u, title: "Quarterly turbine report", body: "The turbine produced as much power as expected in site number \(i) over the quarter."), at: date(d))
            }
            #expect(try await s.recall.search("turbine", now: now).hits.map(\.host) == ["site1.example", "site0.example"])
        }
    }

    @Test func correctsTypingSlips() async throws {
        try await withStore { s, _ in
            for p in [octopus, bread] { _ = try await s.remember(p) }
            for typo in ["fermentaton", "refridgerator", "fermnetation "] {
                let a = try await s.recall.search(typo)
                #expect(a.hits.first?.title == bread.title, "\(typo)")
                if case .corrected = a.hits.first?.match {} else { Issue.record("\(typo) was not reported as corrected") }
            }
        }
    }

    @Test func filtersByTimeAndSite() async throws {
        try await withStore { s, _ in
            let now = date("2026-06-17 12:00")
            _ = try await s.visit(octopus.url, title: octopus.title, at: date("2026-06-10 10:00")); _ = try await s.remember(octopus, at: date("2026-06-10 10:00"))
            _ = try await s.visit(sqlite.url, title: sqlite.title, at: date("2026-06-16 10:00")); _ = try await s.remember(sqlite, at: date("2026-06-16 10:00"))
            #expect(try await s.recall.search("last week", now: now).hits.map(\.host) == ["nature.example"])
            #expect(try await s.recall.search("yesterday readers", now: now).hits.map(\.host) == ["docs.github.com"])
            #expect(try await s.recall.search("yesterday suckers", now: now).hits.isEmpty)
            #expect(try await s.recall.search("checkpoint on github", now: now).hits.map(\.host) == ["docs.github.com"])
            #expect(try await s.recall.search("site:github.com", now: now).hits.map(\.host) == ["docs.github.com"])
            #expect(try await s.recall.search("suckers site:github.com", now: now).hits.isEmpty)
        }
    }

    @Test func oddInputNeverThrows() async throws {
        try await withStore { s, _ in
            _ = try await s.remember(octopus)
            for q in ["\"", "a\"b", "AND", "NEAR(", "* ^ -", "title:", "'; DROP TABLE pages;--", "🦑", "", "   ", "NOT", "(a OR", "l'été"] { _ = try await s.recall.search(q) }
            #expect(try await s.stats().pages == 1)
        }
    }

    @Test func duplicatesAndUnchanged() async throws {
        try await withStore { s, _ in
            guard case .stored(let id) = try await s.remember(octopus) else { Issue.record("not stored"); return }
            #expect(try await s.remember(octopus) == .unchanged(id))
            var twin = octopus
            twin.url = URL(string: "https://nature.example/octopus/print")!
            #expect(try await s.remember(twin) == .duplicate(of: id))
            #expect(try await s.remember(PageCapture(url: URL(string: "https://x.example")!, title: "x", body: "short")) == .empty)
        }
    }

    @Test func updatedTextReplacesOld() async throws {
        try await withStore { s, _ in
            _ = try await s.remember(octopus)
            var p = octopus
            p.body = "This page has been rewritten and now talks about cuttlefish camouflage instead of anything else."
            _ = try await s.remember(p)
            #expect(try await s.recall.search("chemotactile receptors let").hits.allSatisfy { !$0.passage.contains("suckers of an") })
            #expect(try await s.recall.search("cuttlefish").hits.count == 1)
        }
    }

    @Test func trailFollowsLinks() async throws {
        try await withStore { s, _ in
            let a = try await s.visit(URL(string: "https://a.example")!, title: "A", at: date("2026-06-01 10:00"))
            let b = try await s.visit(URL(string: "https://b.example")!, title: "B", from: a, at: date("2026-06-01 10:01"))
            let c = try await s.visit(URL(string: "https://c.example")!, title: "C", from: b, at: date("2026-06-01 10:02"))
            _ = try await s.visit(URL(string: "https://d.example")!, title: "D", from: c, at: date("2026-06-01 10:03"))
            let t = try await s.recall.trail(c)
            #expect(t.before.map(\.title) == ["A", "B"])
            #expect(t.after.map(\.title) == ["D"])
        }
    }

    @Test func meaningFindsOtherWords() async throws {
        try await withStore { s, _ in
            guard await s.embedder.isAvailable else { return }
            let pages = [octopus, bread, sqlite,
                         PageCapture(url: URL(string: "https://n.example/cars")!, title: "Electric cars are getting cheaper", body: "Battery prices fell again this year, which makes electric vehicles more affordable for many families.")]
            for p in pages { _ = try await s.remember(p) }
            let first = try await s.recall.search("affordable automobile prices for people")
            let a = try await s.recall.deepen(first)
            #expect(a.hits.first?.host == "n.example")
        }
    }
}

@Suite struct ForgetTests {
    /// Reads every byte Jay wrote and looks for the words.
    static func onDisk(_ dir: URL, _ needle: String) throws -> Bool {
        for f in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            if let d = try? Data(contentsOf: f), d.range(of: Data(needle.utf8)) != nil { return true }
        }
        return false
    }

    @Test(arguments: [ForgetScope.page("https://nature.example/octopus"), .site("nature.example"), .since(date("2026-06-10 09:00")), .everything])
    func leavesNothingOnDisk(scope: ForgetScope) async throws {
        try await withStore { s, dir in
            _ = try await s.visit(bread.url, title: bread.title, at: date("2026-06-01 09:00")); _ = try await s.remember(bread, at: date("2026-06-01 09:00"))
            let id = try await s.visit(octopus.url, title: octopus.title, at: date("2026-06-10 10:00")); _ = try await s.remember(octopus, at: date("2026-06-10 10:00"))
            try await s.close(EarlierTab(id: UUID(), url: "https://nature.example/octopus", title: octopus.title, closedAt: date("2026-06-10 10:05"), lastActive: date("2026-06-10 10:05"), scroll: 0), state: Data("chemotactile state".utf8))
            try await s.setIcon(Data("chemotactile icon".utf8), host: "nature.example")
            #expect(try Self.onDisk(dir, "chemotactile"))
            _ = try await s.recall.search("chemotactle")  // fills the word list
            #expect(try await s.forget(scope) >= 1)
            #expect(try !Self.onDisk(dir, "chemotactile"))
            #expect(try !Self.onDisk(dir, "octopus"))
            for q in ["chemotactile", "chemotactle", "octopuses"] { #expect(try await s.recall.search(q).hits.isEmpty) }
            #expect(try await s.recall.page(id) == nil)
            #expect(try await s.earlier(limit: 10).isEmpty)
            #expect(try await s.recall.search("sourdough").hits.count == (scope == .everything ? 0 : 1))
        }
    }

    @Test func starsSurviveForgettingAnHour() async throws {
        try await withStore { s, dir in
            _ = try await s.visit(octopus.url, title: octopus.title); _ = try await s.remember(octopus)
            try await s.setStar(octopus.url, title: octopus.title, on: true)
            _ = try await s.forget(.since(Date().addingTimeInterval(-3600)))
            #expect(try await s.isStarred(octopus.url))
            #expect(try !Self.onDisk(dir, "chemotactile"))
            try await s.setStar(octopus.url, title: "", on: false)
            #expect(try await s.stats().pages == 0)
        }
    }

    @Test func siteForgetDoesNotTouchLookalikes() async throws {
        try await withStore { s, _ in
            for h in ["example.com", "blog.example.com", "notexample.com"] { _ = try await s.visit(URL(string: "https://\(h)/")!, title: h) }
            #expect(try await s.forget(.site("example.com")) == 2)
            #expect(try await s.recall.search("notexample").hits.count == 1)
        }
    }

    @Test func exportsBothFormats() async throws {
        try await withStore { s, dir in
            for p in [octopus, bread] { _ = try await s.remember(p) }
            let md = dir.appending(path: "e.md"), js = dir.appending(path: "e.json")
            try await s.export(.markdown, to: md); try await s.export(.json, to: js)
            #expect(try String(contentsOf: md, encoding: .utf8).contains("chemotactile"))
            #expect((try JSONSerialization.jsonObject(with: Data(contentsOf: js)) as? [[String: Any]])?.count == 2)
        }
    }

    @Test func earlierRoundTrip() async throws {
        try await withStore { s, _ in
            let id = UUID()
            try await s.close(EarlierTab(id: id, url: "https://a.example/", title: "A", closedAt: Date(), lastActive: Date(), scroll: 120), state: Data([1, 2, 3]))
            #expect(try await s.earlier(limit: 5).first?.scroll == 120)
            #expect(try await s.takeEarlier(id) == Data([1, 2, 3]))
            #expect(try await s.earlier(limit: 5).isEmpty)
        }
    }
}
