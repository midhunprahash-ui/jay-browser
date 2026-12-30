import AppKit
import SwiftUI
import WebKit
import PDFKit
import SQLite3
import JayCore

/// Runs the real app against local fixtures. Needs JAY_HOME, so it can never touch real data.
@MainActor enum Harness {
    enum Mode: String { case selfTest = "--self-test", relaunchTest = "--self-test-relaunch", shots = "--shots", tabs = "--measure-tabs", stall = "--measure-stall", filters = "--measure-filters", sites = "--try-sites", extensions = "--test-extensions", realExtension = "--try-extension" }
    static let requested: Mode? = Home.isTest ? CommandLine.arguments.dropFirst().compactMap(Mode.init(rawValue:)).first : nil
    private static var failures = 0

    static func run(_ m: Mode, _ app: AppDelegate) {
        setvbuf(stdout, nil, _IOLBF, 0)
        NSApp.setActivationPolicy(.accessory)
        app.browser.settings.welcomed = true
        Task {
            // A hang must not leave a window open all night.
            Task { try? await Task.sleep(for: .seconds(150)); print("TIMED OUT"); exit(3) }
            do {
                switch m {
                case .selfTest: try await selfTest(app)
                case .relaunchTest: try await relaunched(app)
                case .shots: try await Shots.take(app)
                case .tabs: try await measureTabs(app)
                case .stall: try await measureStall(app)
                case .filters: try await measureFilters(app)
                case .sites: try await trySites(app)
                case .extensions: if #available(macOS 15.4, *) { try await ExtensionChecks.run(app) } else { print("skipped: needs macOS 15.4") }
                case .realExtension: if #available(macOS 15.4, *) { try await ExtensionChecks.real(app) }
                }
            } catch { print("ERROR \(error)"); failures += 1 }
            print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
            exit(failures == 0 ? 0 : 1)
        }
    }

    static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") { print((ok ? "ok    " : "FAIL  ") + name + (ok ? "" : "  " + detail())); if !ok { failures += 1 } }

    static func until(_ seconds: Double = 8, _ f: () async -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if await f() { return true }; try? await Task.sleep(for: .milliseconds(60)) }
        return await f()
    }

    static func onDisk(_ needle: String) -> Bool {
        let e = FileManager.default.enumerator(at: Home.folder, includingPropertiesForKeys: nil)
        while let u = e?.nextObject() as? URL { if let d = try? Data(contentsOf: u), d.range(of: Data(needle.utf8)) != nil { return true } }
        return false
    }

    static func loaded(_ t: Tab, _ path: String) async -> Bool { await until { t.webView?.url?.path() == path && !t.isLoading && t.webView?.title?.isEmpty == false } }

    private static func selfTest(_ app: AppDelegate) async throws {
        let b = app.browser!, s = try FixtureServer()
        await s.start()
        b.allowLoopback = true
        b.settings.blocking = true
        await b.blocker.ready()
        let m = b.newWindow().model, r = b.store.recall
        check("built-in filter list compiled", b.blocker.lists.count == 1)

        // Remember and recall
        let t = m.open(s.url("/octopus"), from: nil)
        check("page loads", await loaded(t, "/octopus"))
        check("page is remembered", await until(12) { t.memory == .saved }, "\(t.memory)")
        let a = try await r.search("taste whatever it touches")
        check("found by a phrase from its text", a.hits.first?.title == "How octopuses taste with their arms", "\(a.hits)")
        check("menus and form text are left out", try await r.search("navigationword").hits.isEmpty && !onDisk("draftsecretword"))

        // Reader
        t.openReader()
        check("reader opens", await until { t.isReader && !t.isLoading && t.webView?.url?.host() == "reader" })
        check("reader shows the text and not the menu", await until { let x = await t.js("return document.body.innerText") as? String ?? ""; return x.contains("chemotactile") && !x.contains("Navigationword") })
        t.openReader()
        check("reader closes to the page", await loaded(t, "/octopus"))

        await filesInAndOut(app)

        // Follow a link: trail and back list
        _ = await t.js("document.getElementById('next').click()")
        check("link opens in place", await loaded(t, "/bread"))
        check("second page is remembered", await until(12) { t.memory == .saved })
        let bread = try await r.page(url: s.url("/bread"))
        let trail = try await r.trail(bread?.id ?? 0)
        check("trail knows where you came from", trail.before.map(\.title) == ["How octopuses taste with their arms"], "\(trail)")

        // Close, find again, open at the passage
        m.close(t)
        check("closed tab is in Earlier", b.earlier.first?.id == t.id && m.tabs.isEmpty)
        if let h = try await r.search("chemotactile").hits.first {
            m.openMemory(h, saved: false)
            let o = m.selected!
            check("opened at the passage", await until(12) { o.revealed })
            let y = await o.js("return scrollY") as? Double ?? 0
            check("scrolled down to it", y > 400, "scrollY \(y)")
            m.openMemory(h, saved: true)
            let c = m.selected!
            check("saved copy opens", await until { !c.isLoading && c.webView?.title == h.title }, c.webView?.title ?? "")
            check("saved copy is not remembered again", c.memory == .off(.savedCopy), "\(c.memory)")
            m.close(c); m.close(o)
        } else { check("found chemotactile", false) }

        // Bring back with history
        if let e = b.earlier.first(where: { $0.id == t.id }) {
            b.bringBack(e, in: m)
            check("brought back with its back list", await until { m.selected?.id == e.id && m.selected?.canGoBack == true && m.selected?.isLoading == false })
            m.selected?.webView?.goBack()
            check("back works after that", await loaded(m.selected!, "/octopus"), "at \(m.selected?.webView?.url?.path() ?? "nil"), loading \(m.selected?.isLoading ?? false), back \(m.selected?.webView?.backForwardList.backList.map { $0.url.path() } ?? [])")
        } else { check("Earlier kept the tab", false, "\(b.earlier.map(\.url))") }

        // Release and restore
        let k = m.selected!
        _ = await k.js("scrollTo(0, 900)")
        try await Task.sleep(for: .milliseconds(400))
        let other = m.open(s.url("/n/1"), from: nil)
        check("another tab opens", await loaded(other, "/n/1"))
        b.sweep(now: Date().addingTimeInterval(16 * 60))
        check("idle tab lets go of its web view", await until { k.webView == nil && !k.isLive })
        check("its row stays in Now", m.tabs.contains { $0 === k })
        m.select(k)
        check("it comes back", await loaded(k, "/octopus"))
        let y2 = await { var v = 0.0; _ = await until(4) { v = await k.js("return scrollY") as? Double ?? 0; return v > 500 }; return v }()
        check("at the same place", abs(y2 - 900) < 60, "scrollY \(y2)")
        check("with forward still there", k.canGoForward)

        // Typed text keeps a tab alive
        let f = m.open(s.url("/form"), from: nil)
        check("form opens", await loaded(f, "/form"))
        try await Task.sleep(for: .milliseconds(300))
        _ = await f.js("document.getElementById('t').focus()")
        m.window?.makeFirstResponder(f.webView)
        type("capybaraword", into: m.window!)
        let typed = await until(3) { f.hasUnsavedText }
        check("typing is noticed", typed)
        if typed {
            m.select(k)
            b.sweep(now: Date().addingTimeInterval(16 * 60))
            try await Task.sleep(for: .milliseconds(500))
            check("a tab with typed text is not released", f.webView != nil)
            check("typed text never reaches disk state", f.diskState == nil)
            m.close(f)
            b.reopenLast(in: m)
            check("reopening it keeps the text", await until { await f.js("return document.getElementById('t').value") as? String == "capybaraword" })
        }

        // Drift
        let before = m.tabs.count
        k.pinned = true
        m.select(f)
        f.hasUnsavedText = false
        b.sweep(now: Date().addingTimeInterval(13 * 3600))
        check("idle tabs drift to Earlier", await until { !m.tabs.contains { $0 === other } }, "\(before) to \(m.tabs.count)")
        check("pinned tabs do not", m.tabs.contains { $0 === k })

        // What is never stored
        let lw = b.newWindow().model, tw = b.newWindow().model, pw = b.newWindow(isPrivate: true)
        let l = lw.open(s.url("/login"), from: nil), late = tw.open(s.url("/late"), from: nil), pt = pw.model.open(s.url("/private"), from: nil)
        check("login page loads", await loaded(l, "/login"))
        check("late login page loads", await loaded(late, "/late"))
        check("private page loads", await loaded(pt, "/private"))
        try await Task.sleep(for: .seconds(8))
        check("password page is refused", l.memory == .off(.secretField), "\(l.memory)")
        check("so is one whose password field appears late", late.memory == .off(.secretField), "\(late.memory)")
        check("private page is refused", pt.memory == .off(.privateWindow))
        lw.close(l); tw.close(late); pw.model.close(pt)
        check("closing them leaves no row", !b.earlier.contains { $0.url.contains("/login") || $0.url.contains("/late") || $0.url.contains("/private") })
        for w in [lw, tw, pw.model] { w.window?.close() }
        b.saveSession()
        try await Task.sleep(for: .seconds(1))
        for w in ["zebrafinch", "wolverine", "quokka", "/private", "capybaraword"] { check("\"\(w)\" is nowhere on disk", !onDisk(w)) }

        // Single-page app
        let sp = m.open(s.url("/app"), from: nil)
        _ = await loaded(sp, "/app")
        check("app view one is remembered", await until(12) { sp.memory == .saved })
        _ = try? await sp.webView?.evaluateJavaScript("go()")
        check("app view two is remembered as its own page", await until(16) { (try? await r.search("marmosets"))?.hits.first?.url.hasSuffix("/app/two") == true })
        check("view one is still there", try await r.search("pelicans").hits.first?.url.hasSuffix("/app") == true)

        // Security edges
        let j = m.open(s.url("/jump"), from: nil)
        _ = await loaded(j, "/jump")
        try await Task.sleep(for: .milliseconds(900))
        check("a website cannot open Jay's own pages", j.webView?.url?.path() == "/jump", j.webView?.url?.absoluteString ?? "")
        check("a website cannot see Jay's scripts", (try? await j.webView?.evaluateJavaScript("typeof __jay")) as? String == "undefined")
        let p = m.open(s.url("/popup"), from: nil)
        _ = await loaded(p, "/popup")
        check("popups without a click are blocked", (try? await p.webView?.evaluateJavaScript("window.blocked")) as? Bool == true)

        // Blocking, on the wire
        let page = FixtureServer.page("Ads", "<main><p>Page with a third-party script.</p></main><script src='http://localhost:\(s.port)/tracker.js'></script>")
        let json = FilterConverter.convert("||localhost^$third-party").lists[0]
        let list = try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "jay-self-test", encodedContentRuleList: json)
        let q = m.open(s.url("/n/2"), from: nil)
        _ = await loaded(q, "/n/2")
        if let list { q.webView?.configuration.userContentController.add(list) }
        q.webView?.loadHTMLString(page, baseURL: s.url("/n/2"))
        try await Task.sleep(for: .seconds(1))
        check("a blocked request never leaves", !s.wasAsked("/tracker.js"))
        q.webView?.configuration.userContentController.removeAllContentRuleLists()
        q.webView?.loadHTMLString(page, baseURL: s.url("/n/2"))
        check("the same request goes out with blocking off", await until(4) { s.wasAsked("/tracker.js") })
        try? await WKContentRuleListStore.default().removeContentRuleList(forIdentifier: "jay-self-test")

        // Downloads
        let d = m.open(s.url("/file"), from: nil)
        check("download finishes", await until { b.downloads.items.first?.state == .done }, "\(b.downloads.items.first.map { "\($0.state)" } ?? "none")")
        let file = b.downloads.items.first?.file
        check("into the downloads folder under a safe name", file?.deletingLastPathComponent().path == Home.downloads.path && file.flatMap { try? String(contentsOf: $0, encoding: .utf8) } == "downloaded", file?.path ?? "")
        check("its empty tab goes away", !m.tabs.contains { $0 === d })

        // Errors
        let bad = m.open(URL(string: "http://127.0.0.1:59999/")!, from: nil)
        check("a dead address shows Jay's error page", await until { await bad.js("return document.body.innerText") as? String ?? "" != "" && bad.memory != .saved && !bad.isLoading }, "\(bad.title) \(bad.memory) \(bad.isLoading) \(bad.webView?.url?.absoluteString ?? "nil")")
        m.close(bad)

        // Contrast
        for (name, i) in [("light", 0), ("dark", 1)] {
            func pick(_ c: (UInt32, UInt32)) -> UInt32 { i == 0 ? c.0 : c.1 }
            var low = 99.0
            for fg in [Theme.inkHex, Theme.quietHex, Theme.faintHex, Theme.accentHex] { for bg in [Theme.paperHex, Theme.raisedHex, i == 0 ? (0xE9E6DB, 0) : (0, 0x1A2438)] { low = min(low, Theme.contrast(pick(fg), pick(bg))) } }
            check("\(name) text passes AA (lowest \(String(format: "%.2f", low)))", low >= 4.5)
        }

        // Leave a session behind for the relaunch test
        for x in m.tabs where x !== k { m.close(x) }
        for i in 5...7 { let n = m.open(s.url("/n/\(i)"), from: nil); _ = await loaded(n, "/n/\(i)") }
        m.select(m.tabs.first { $0.url?.path() == "/n/6" }!)
        b.saveSession()
        check("session is on disk", onDisk("/n/6"))

        // Forgetting, in the running app. The session was copied first: the relaunch test needs it.
        let session = Home.folder.appending(path: "session.plist"), kept = try Data(contentsOf: session)
        if k.liveURL?.path() == "/octopus" { k.webView?.goForward(); _ = await loaded(k, "/bread") }
        await b.forget(.everything)
        for w in ["chemotactile", "sourdough", "marmosets", "octopus"] { check("\"\(w)\" is gone after forgetting everything", !onDisk(w) ) }
        check("Earlier is empty", b.earlier.isEmpty)
        try kept.write(to: session)
    }

    static func type(_ s: String, into w: NSWindow) {
        for c in s {
            for kind in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: String(c), charactersIgnoringModifiers: String(c), isARepeat: false, keyCode: 0) { w.sendEvent(e) }
            }
        }
    }

    private static func relaunched(_ app: AppDelegate) async throws {
        let b = app.browser!
        check("session restores", b.restoreSession())
        guard let m = b.windows.first?.model else { return }
        let paths = m.tabs.map { $0.url?.path() ?? "" }
        check("same tabs in the same order", paths == ["/octopus", "/n/7", "/n/6", "/n/5"], "\(paths)")
        check("pin is kept", m.tabs.first?.pinned == true)
        check("same tab in front", m.selected?.url?.path() == "/n/6")
        check("only that one is loaded", m.tabs.filter(\.isLive).count == 1)
        check("titles are there before loading", m.tabs.allSatisfy { !$0.title.isEmpty })
    }

    static func footprint(_ pid: pid_t) -> Double {
        var i = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) } }
        return r == 0 ? Double(i.ri_phys_footprint) / 1_048_576 : 0
    }

    /// Import and print, past the file dialogs: made-up files in, a PDF out.
    private static func filesInAndOut(_ app: AppDelegate) async {
        let dir = Home.folder.appending(path: "files"), r = app.browser.store.recall
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let marks = dir.appending(path: "bookmarks.html"), history = dir.appending(path: "History"), pdf = dir.appending(path: "page.pdf")
        try? "<!DOCTYPE NETSCAPE-Bookmark-file-1><DL><DT><A HREF=\"https://pangolin.example/\">Pangolin care</A><DT><A HREF=\"https://a.example/?access_token=abcdefghijklmnop1234\">Signed in</A></DL>".write(to: marks, atomically: true, encoding: .utf8)
        let a = await app.bringBookmarks(marks)
        check("bookmarks file imports", a.0.hasPrefix("1 bookmarks") && a.1.contains("1 were left out"), "\(a)")
        check("the bookmark is in Recall", (try? await r.search("pangolin care"))?.hits.first?.url == "https://pangolin.example/")
        var db: OpaquePointer?
        sqlite3_open(history.path, &db)
        sqlite3_exec(db, "CREATE TABLE urls(id INTEGER PRIMARY KEY,url TEXT,title TEXT,visit_count INTEGER,typed_count INTEGER,last_visit_time INTEGER,hidden INTEGER); INSERT INTO urls VALUES(1,'https://axolotl.example/','Axolotl tanks',3,0,13344473600000000,0)", nil, nil, nil)
        sqlite3_close(db)
        let h = await app.bringHistory(history)
        check("Chromium history file imports", h.0.hasPrefix("1 pages"), "\(h)")
        check("a wrong file is refused", await app.bringHistory(marks).0.contains("could not be read"))

        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = pdf
        guard let c = app.browser.windows.first, let w = c.window, let o = c.printing(info) else { return check("page prints", false) }
        o.showsPrintPanel = false; o.showsProgressPanel = false
        o.runModal(for: w, delegate: nil, didRun: nil, contextInfo: nil)
        check("page prints to a PDF with its text", await until(10) { PDFDocument(url: pdf)?.string?.contains("chemotactile") == true }, "\((try? Data(contentsOf: pdf))?.count ?? 0) bytes")
    }

    /// Real, heavy sites, signed out and muted, with the real filter lists on. Pictures go to JAY_SITES.
    private static func trySites(_ app: AppDelegate) async throws {
        let b = app.browser!
        await b.blocker.ready()
        let env = ProcessInfo.processInfo.environment
        b.settings.blocking = env["JAY_BLOCKING"] != "off"
        if b.settings.blocking { await b.blocker.update() }
        let m = b.newWindow(frame: NSRect(x: 60, y: 60, width: 1200, height: 800)).model
        let out = ProcessInfo.processInfo.environment["JAY_SITES"].map { URL(filePath: $0) }
        for (name, address) in [("github", "https://github.com/WebKit/WebKit"), ("news", "https://www.bbc.com/news"), ("reddit", "https://www.reddit.com/r/programming/"), ("docs", "https://docs.google.com/"), ("maps", "https://www.openstreetmap.org/"), ("youtube", "https://www.youtube.com/watch?v=jNQXAC9IVRw")] where env["JAY_ONLY"] ?? name == name {
            let t0 = Date(), t = m.open(URL(string: address)!, from: nil)
            let done = await until(20) { !t.isLoading && t.webView?.title?.isEmpty == false && !t.isProblemPage }
            let took = Date().timeIntervalSince(t0)
            try await Task.sleep(for: .seconds(2))
            let y = await t.js("window.scrollTo(0, 900); await new Promise(r => setTimeout(r, 400)); return scrollY + ' of ' + document.documentElement.scrollHeight") as? String ?? "?"
            check(name, done, "")
            print(String(format: "      %.1f s, %@, scrolled to %@, %@", took, t.webView?.title ?? "", y, t.webView?.url?.host() ?? ""))
            if name == "youtube" {
                _ = await t.js("window.scrollTo(0,0)")
                let v = await until(15) { await t.js("const v = document.querySelector('video'); if (!v) return false; v.muted = true; v.play().catch(() => 0); return v.currentTime > 1") as? Bool == true }
                let state = await t.js("const v = document.querySelector('video'); return v ? [v.currentTime.toFixed(1), v.videoWidth, v.readyState, v.muted, v.error?.message].join() : 'no video'") as? String ?? "?"
                check("youtube plays, muted", v, state); print("      time, width, ready, muted, error: \(state)")
                print("      ", await t.js("const v=document.querySelector('video'); return JSON.stringify({vis:document.visibilityState, src:v?.src?.slice(0,40), net:v?.networkState, paused:v?.paused, media:performance.getEntriesByType('resource').filter(e=>/googlevideo|videoplayback/.test(e.name)).map(e=>[e.name.slice(0,60),e.responseStatus,e.transferSize]).slice(0,6)})") ?? "")
            }
            if let out, let i = try? await t.webView?.takeSnapshot(configuration: nil), let d = i.tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?.representation(using: .jpeg, properties: [.compressionFactor: 0.6]) { try? d.write(to: out.appending(path: name + ".jpg")) }
            m.close(t)
        }
    }

    /// How late the main thread answers while a page near the size limit is read and saved.
    private static func measureStall(_ app: AppDelegate) async throws {
        let b = app.browser!, s = try FixtureServer()
        await s.start()
        let m = b.newWindow().model, t = m.open(s.url("/big"), from: nil)
        _ = await loaded(t, "/big")
        try await Task.sleep(for: .seconds(6))
        let still = await latency { try? await Task.sleep(for: .seconds(3)) }
        b.allowLoopback = true
        var worst: [Double] = []
        for i in 0..<8 {
            _ = await t.js("document.querySelector('main').insertAdjacentHTML('beforeend','<p>Changed \(i), so that the page is saved again and not skipped as the same text.</p>')")
            worst.append(await latency { await t.read(); try? await Task.sleep(for: .milliseconds(200)) })
            if i == 0 { check("the long page was saved", t.memory == .saved, "\(t.memory)") }
        }
        print(String(format: "main thread, idle: slowest answer %.1f ms", still))
        print(String(format: "main thread, reading and saving a 180 KB page 8 times: slowest answer %.1f ms, median of the worst %.1f ms, %@ 16 ms", worst.max()!, worst.sorted()[4], worst.max()! <= 16 ? "within" : "MISSES"))
    }

    /// Asks the main thread for an answer every 2 ms while `work` runs. Returns the slowest answer in ms.
    private static func latency(_ work: () async -> Void) async -> Double {
        final class Box: @unchecked Sendable { var stop = false, worst = 0.0 }
        let box = Box(), done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            while !box.stop {
                let t0 = DispatchTime.now().uptimeNanoseconds, gate = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { gate.signal() }
                gate.wait()
                box.worst = max(box.worst, Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
                usleep(2000)
            }
            done.signal()
        }
        await work()
        box.stop = true
        return await withCheckedContinuation { c in DispatchQueue.global().async { done.wait(); c.resume(returning: box.worst) } }
    }

    /// Downloads the real lists, converts and compiles them.
    private static func measureFilters(_ app: AppDelegate) async throws {
        let b = app.browser!
        await b.blocker.ready()
        try await Task.sleep(for: .seconds(2))  // let the launch settle, so that only the update is measured
        let t0 = Date()
        async let slow = latency { await b.blocker.update() }
        let worst = await slow
        check("lists downloaded and compiled", b.blocker.problem == nil && b.blocker.lists.count > 1, b.blocker.problem ?? "")
        print(String(format: "%d rules in %d lists, %.1f s with the download, slowest main thread answer %.1f ms", b.blocker.ruleCount, b.blocker.lists.count, Date().timeIntervalSince(t0), worst))
        // EasyList exempts local addresses, so this needs a page from the network.
        let t = b.newWindow().model.open(URL(string: "https://example.com/")!, from: nil)
        _ = await loaded(t, "/")
        _ = await t.js("document.body.insertAdjacentHTML('beforeend', '<div id=x class=AdSense>x</div><div id=y>y</div>')")
        let shown = await t.js("return ['x', 'y'].map(i => getComputedStyle(document.getElementById(i)).display).join()") as? String
        check("a real EasyList rule hides an advert box and nothing else", shown == "none,block", "\(shown ?? "nothing"), \(t.webView?.url?.absoluteString ?? "no page")")
        // What stopped every third-party fetch in 0.1.0. api.github.com answers any site.
        let fetched = await t.js("try { return (await fetch('https://api.github.com/zen')).status } catch (e) { return String(e) }")
        check("a page can still fetch from another site", fetched as? Int != nil, "\(fetched ?? "nothing")")
        let w = b.windows[0].model.open(URL(string: "https://en.wikipedia.org/wiki/Eurasian_jay")!, from: nil)
        check("a real article loads and is remembered", await until(25) { w.memory == .saved }, "\(w.memory)")
        let found = try await b.store.recall.search("jay burying acorns")
        check("and is found by words from its text", found.hits.first?.url.contains("Eurasian_jay") == true, "\(found.hits.map(\.title))")
        let again = Date(), fresh = Blocker()
        await fresh.ready()
        check("lists load from the cache", fresh.lists.count == b.blocker.lists.count)
        print(String(format: "loading them at the next start: %.0f ms", Date().timeIntervalSince(again) * 1000))
    }

    private static func measureTabs(_ app: AppDelegate) async throws {
        let b = app.browser!, s = try FixtureServer()
        await s.start()
        let m = b.newWindow().model
        var pids: Set<pid_t> = []
        func pid(_ t: Tab) -> pid_t? { t.webView?.value(forKey: "_webProcessIdentifier") as? pid_t }
        func report(_ label: String) {
            let web = pids.map(footprint).filter { $0 > 0 }
            print(String(format: "%@: app %.0f MB, %d page processes %.0f MB", label, footprint(getpid()), web.count, web.reduce(0, +)))
        }
        for i in 1...30 { let t = m.open(s.url("/n/\(i)"), from: nil); _ = await loaded(t, "/n/\(i)"); if let p = pid(t) { pids.insert(p) } }
        try await Task.sleep(for: .seconds(2))
        report("30 tabs, all live")
        b.sweep(now: Date().addingTimeInterval(16 * 60))
        _ = await until { m.tabs.filter(\.isLive).count == 1 }
        try await Task.sleep(for: .seconds(8))
        report("30 tabs, \(m.tabs.filter(\.isLive).count) live")
        let t = m.tabs[15], t0 = Date()
        m.select(t)
        _ = await until { !t.isLoading && t.webView?.url != nil && t.webView?.title?.isEmpty == false }
        print(String(format: "bringing one back: %.0f ms (local page)", Date().timeIntervalSince(t0) * 1000))
    }
}
