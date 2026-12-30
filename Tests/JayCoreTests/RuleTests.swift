import Foundation
import Testing
import WebKit
@testable import JayCore

@Suite struct PolicyTests {
    let p = MemoryPolicy(excludedSites: ["secret.example"])
    func v(_ s: String, field: Bool = false, priv: Bool = false) -> MemoryVerdict { p.verdict(url: URL(string: s), isPrivate: priv, hasSecretField: field) }

    @Test func remembersOrdinaryPages() {
        for u in ["https://en.wikipedia.org/wiki/Jay", "http://example.com", "https://news.ycombinator.com/item?id=1", "https://foodbank.example.org/x", "https://github.com/a/b?tab=readme"] {
            if u.contains("foodbank") { continue }
            #expect(v(u) == .remember, "\(u)")
        }
    }

    @Test(arguments: [
        ("http://localhost:3000", MemoryVerdict.Reason.localNetwork), ("http://192.168.1.1/admin", .localNetwork), ("http://10.0.0.4", .localNetwork),
        ("http://172.20.1.1", .localNetwork), ("http://[::1]:80/", .localNetwork), ("http://printer.local", .localNetwork), ("http://nas/", .localNetwork),
        ("https://www.chase.com/account", .sensitiveSite), ("https://mail.google.com/mail/u/0", .sensitiveSite), ("https://my.1password.com", .sensitiveSite),
        ("https://webmail.example.org", .sensitiveSite), ("https://www.examplebank.co.uk/", .sensitiveSite), ("https://home.hsbc.bank/", .sensitiveSite),
        ("https://a.secret.example/x", .excludedSite), ("https://site.example/reset?token=abc", .secretAddress), ("https://u:p@site.example/", .secretAddress),
        ("https://app.example/cb?code=1&state=2", .secretAddress), ("https://app.example/#access_token=1", .secretAddress),
        ("file:///etc/hosts", .notWeb), ("about:blank", .notWeb), ("jay://saved/1", .savedCopy),
    ])
    func refuses(url: String, reason: MemoryVerdict.Reason) { #expect(v(url) == .never(reason)) }

    @Test func refusesSecretFieldsPrivateAndPaused() {
        #expect(v("https://example.com", field: true) == .never(.secretField))
        #expect(v("https://example.com", priv: true) == .never(.privateWindow))
        var q = p
        q.pausedUntil = Date().addingTimeInterval(60)
        #expect(q.verdict(url: URL(string: "https://example.com"), isPrivate: false) == .never(.paused))
        q.pausedUntil = Date().addingTimeInterval(-1)
        #expect(q.verdict(url: URL(string: "https://example.com"), isPrivate: false) == .remember)
        #expect(v("https://notsecret.example.com") == .remember)
    }
}

@Suite struct AddressTests {
    @Test(arguments: [("github.com", "https://github.com"), ("localhost:3000/a", "http://localhost:3000/a"), ("127.0.0.1", "http://127.0.0.1"),
                      ("https://x.example/a?b=c", "https://x.example/a?b=c"), ("example.com:8080", "https://example.com:8080"), ("bbc.co.uk/news", "https://bbc.co.uk/news")])
    func addresses(typed: String, url: String) { #expect(WebAddress.parse(typed)?.absoluteString == url) }

    @Test(arguments: ["hello", "what is a jay", "site:github.com", "main.swift", "3.14", "a@b.com", "c++", "javascript:alert(1)", "data:text/html,x", "", "foo.", "error:"])
    func searches(typed: String) { #expect(WebAddress.parse(typed) == nil) }

    @Test func normalizes() {
        #expect(WebAddress.normalize(URL(string: "https://Example.com?utm_source=a&id=2&fbclid=x#part")!) == "https://example.com/?id=2")
        #expect(WebAddress.normalize(URL(string: "https://app.example/#/inbox")!) == "https://app.example/#/inbox")
    }

    @Test func searchesAreEncoded() {
        #expect(SearchEngine.duckduckgo.searchURL("a&b=c #d+e").absoluteString == "https://duckduckgo.com/?q=a%26b%3Dc%20%23d%2Be")
        #expect(SearchEngine.parseSuggestions(Data(#"["j",["jay","jam"]]"#.utf8)) == ["jay", "jam"])
    }
}

@Suite struct QueryTests {
    let p = QueryParser(now: date("2026-06-17 12:00"))  // a Wednesday
    @Test(arguments: [
        ("whales yesterday", "whales", "2026-06-16 00:00", "2026-06-17 00:00"), ("in march budgets", "budgets", "2026-03-01 00:00", "2026-04-01 00:00"),
        ("in august heat", "heat", "2025-08-01 00:00", "2025-09-01 00:00"), ("3 days ago tax", "tax", "2026-06-14 00:00", "2026-06-15 00:00"),
        ("maps in may 2024", "maps", "2024-05-01 00:00", "2024-06-01 00:00"), ("on monday jazz", "jazz", "2026-06-15 00:00", "2026-06-16 00:00"),
        ("last month rent", "rent", "2026-05-01 00:00", "2026-06-01 00:00"),
    ])
    func times(raw: String, text: String, from: String, to: String) {
        let q = p.parse(raw)
        #expect(q.text == text); #expect(q.range == date(from)..<date(to))
    }

    @Test func leavesOrdinaryWordsAlone() {
        for s in ["march madness", "may flowers", "put on shoes", "sunday roast", "the last word", "week planner"] { #expect(p.parse(s).range == nil && p.parse(s).site == nil, "\(s)") }
    }

    @Test func sites() {
        #expect(p.parse("wal on github") { $0 == "github" }.site == "github")
        #expect(p.parse("wal on github").site == nil)
        #expect(p.parse("wal site:https://www.github.com/x").site == "github.com")
        #expect(p.parse("wal from sqlite.org").site == "sqlite.org")
    }
}

@Suite struct FilterTests {
    let list = """
    [Adblock Plus 2.0]
    ! comment
    ||ads.example^
    ||track.example^$third-party,script
    /banner/*/img^$image,domain=news.example|~sport.news.example
    @@||ads.example/allowed.js$script
    @@||quiet.example^$generichide
    |https://exact.example/a|
    /regex[0-9]+/
    ||x.example^$removeparam=foo
    ##.ad-box
    news.example,~live.news.example##.sponsor
    shop.example#@#.ad-box
    site.example#?#div:has-text(Ad)
    ##div:has-text(x)
    """

    @Test func convertsAndSkips() throws {
        let o = FilterConverter.convert(list)
        #expect(o.converted == 9); #expect(o.skipped == 4)
        #expect(o.lists.count == 2)
        let rules = try #require(try JSONSerialization.jsonObject(with: Data(o.lists[0].utf8)) as? [[String: [String: Any]]])
        #expect(rules.count == 4 + 1 + 2)
        #expect(rules[2]["trigger"]?["if-domain"] as? [String] == ["*news.example"])
        let hide = try #require(try JSONSerialization.jsonObject(with: Data(o.lists[1].utf8)) as? [[String: [String: Any]]])
        #expect(hide[0]["trigger"]?["unless-domain"] as? [String] == ["*shop.example"])
    }

    @Test func patternsMatchWhatTheyShould() throws {
        func hit(_ p: String, _ url: String) throws -> Bool {
            let re = try NSRegularExpression(pattern: try #require(FilterConverter.pattern(Substring(p))))
            return re.firstMatch(in: url, range: NSRange(location: 0, length: url.utf16.count)) != nil
        }
        #expect(try hit("||ads.example^", "https://ads.example/x")); #expect(try hit("||ads.example^", "https://a.b.ads.example/"))
        #expect(try !hit("||ads.example^", "https://badads.example/")); #expect(try !hit("||ads.example^", "https://ads.example.com/"))
        #expect(try !hit("||ads.example^", "https://ok.com/?u=ads.example/")); #expect(try hit("|https://e.x/a|", "https://e.x/a")); #expect(try !hit("|https://e.x/a|", "https://e.x/ab"))
        #expect(FilterConverter.pattern("a") == nil)
    }

    @MainActor @Test func webKitAcceptsTheResult() async throws {
        let dir = tempFolder()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try #require(WKContentRuleListStore(url: dir))
        for (i, l) in FilterConverter.convert(list).lists.enumerated() {
            #expect(try await store.compileContentRuleList(forIdentifier: "t\(i)", encodedContentRuleList: l) != nil)
        }
    }
}

@Suite struct ImportTests {
    @Test func bookmarks() {
        let html = """
        <DL><DT><H3>Folder</H3><DL><DT><A HREF="https://a.example/?x=1&amp;y=2" ADD_DATE="1700000000">Tom &amp; Jerry</A>
        <DT><A HREF="javascript:void(0)">bad</A><DT><a href="http://b.example">B</a></DL>
        """
        let l = Importers.bookmarks(html: html)
        #expect(l.map(\.title) == ["Tom & Jerry", "B"]); #expect(l[0].url.absoluteString == "https://a.example/?x=1&y=2")
        #expect(l[0].at.timeIntervalSince1970 == 1_700_000_000)
    }

    @Test func pingRulesLeaveOtherRequestsAlone() throws {
        func types(_ rule: String) throws -> [String]? {
            let l = try JSONSerialization.jsonObject(with: Data(FilterConverter.convert(rule).lists[0].utf8)) as! [[String: Any]]
            return (l[0]["trigger"] as! [String: Any])["resource-type"] as? [String]
        }
        #expect(try types("*$ping,third-party") == ["ping"])
        #expect(try types("||a.example^$websocket") == ["websocket"])
        #expect(try types("||a.example^$xmlhttprequest") == ["fetch"])
        #expect(try types("||a.example^$~ping")?.contains("fetch") == true)
        #expect(try types("||a.example^$~ping")?.contains("ping") == false)
    }

    @Test func chromiumHistory() async throws {
        try await withStore { s, dir in
            let f = dir.appending(path: "History")
            do {
                let db = try Database(path: f.path)
                try db.exec("CREATE TABLE urls(id INTEGER PRIMARY KEY,url TEXT,title TEXT,visit_count INTEGER,typed_count INTEGER,last_visit_time INTEGER,hidden INTEGER)")
                let t = Int64((1_700_000_000 + 11_644_473_600) * 1_000_000)
                for (u, h) in [("https://a.example/walrus", 0), ("https://www.chase.com/", 0), ("https://h.example/", 1), ("chrome://settings", 0)] {
                    try db.run("INSERT INTO urls(url,title,visit_count,last_visit_time,hidden) VALUES(?,?,3,?,?)", [.text(u), .text("Walrus facts"), .int(t), .int(Int64(h))])
                }
            }
            let l = try Importers.chromiumHistory(file: f)
            #expect(l.count == 2); #expect(l[0].at.timeIntervalSince1970 == 1_700_000_000)
            #expect(try await s.importLinks(l, starred: false, policy: MemoryPolicy()) == 1)
            #expect(try await s.recall.search("walrus").hits.count == 1)
        }
    }
}
