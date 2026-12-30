import AppKit
import SwiftUI
import WebKit
import JayCore

/// Writes pictures of Jay's own windows, from invented pages on example domains. Needs no screen recording permission.
@MainActor enum Shots {
    static let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["JAY_SHOTS"] ?? Home.folder.appending(path: "shots").path, isDirectory: true)

    static func picture(_ w: NSWindow, pageIn box: NSView? = nil, web: WKWebView? = nil, glass: NSView? = nil, _ name: String) async {
        w.displayIfNeeded()
        let frame = w.contentView!.superview!
        guard let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
        frame.cacheDisplay(in: frame.bounds, to: rep)
        if let web, let box, let img = try? await web.takeSnapshot(configuration: nil), let c = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = c
            let r = box.convert(box.bounds, to: frame)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: r, xRadius: 9, yRadius: 9).addClip()
            img.draw(in: r)
            NSGraphicsContext.restoreGraphicsState()
            // Whatever floats over the page has to go back on top of it.
            if let glass, let g = glass.bitmapImageRepForCachingDisplay(in: glass.bounds) {
                glass.cacheDisplay(in: glass.bounds, to: g)
                g.draw(in: glass.convert(glass.bounds, to: frame), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        try? rep.representation(using: .png, properties: [:])?.write(to: out.appending(path: name + ".png"))
        print("wrote \(name) \(rep.pixelsWide)x\(rep.pixelsHigh)")
    }

    static func shoot(_ c: WindowController, _ name: String) async {
        if let e = c.window?.firstResponder as? NSTextView, e.isFieldEditor { e.setSelectedRange(NSRange(location: e.string.count, length: 0)) }
        let root = c.window!.contentView as! RootView
        try? await Task.sleep(for: .milliseconds(550))
        await picture(c.window!, pageIn: root.page, web: c.model.selected?.webView, glass: root.over.first, name)
        // Pictures show the buttons where people see them.
        Harness.check("window buttons are in place, \(name)", c.window?.standardWindowButton(.closeButton).map { $0.frame.minX == 15 } ?? false)
    }

    struct Fake { let host, path, title, body: String; let hours: Double; let hue: UInt32 }
    static let pages: [Fake] = [
        Fake(host: "tidewater.example", path: "/octopus-arms", title: "How octopuses taste with their arms", body: "Put a crab in a jar and hand it to an octopus, and something odd happens. The animal does not look at the jar for long. It reaches.\nThe suckers carry chemotactile receptors that let the animal taste whatever it touches, even in the dark and even inside a crevice it cannot see into.\nEach arm holds more nerve cells than the brain does. Researchers at the marine station found that a single arm can decide on its own whether to hold on or let go.\nThat makes the arm less like a limb and more like a very curious tongue with opinions.\nThe team is now asking whether two arms ever disagree, and what the animal does about it when they do.", hours: 0.1, hue: 0x1F7A8C),
        Fake(host: "ovenandstone.example", path: "/slow-sourdough", title: "Sourdough for patient people", body: "The best loaf I make takes two days and about twenty minutes of work.\nA slow overnight fermentation in the refrigerator gives the loaf a darker crust and a gently sour flavour that you cannot rush.\nFeed the starter with rye flour the evening before you bake.", hours: 0.4, hue: 0xB5651D),
        Fake(host: "docs.lanternorm.example", path: "/guide/write-ahead-log", title: "Write-ahead logging in practice", body: "Readers do not block the writer and the writer does not block readers.\nA checkpoint moves pages from the log back into the database file.", hours: 0.8, hue: 0x4B5D8A),
        Fake(host: "northline.example", path: "/kyoto-in-november", title: "Kyoto in November, without the crowds", body: "The temples are busiest when the maple leaves turn red. Go at seven in the morning, or go to Ohara.\nBook the night bus early and carry coins for the small shrines.", hours: 2, hue: 0xA23B3B),
        Fake(host: "tidewater.example", path: "/cuttlefish", title: "Cuttlefish dream in colour", body: "Asleep on the sand, a cuttlefish flickers through the patterns it wore that day.\nIts arms twitch, and the octopus next door does the same.", hours: 5, hue: 0x1F7A8C),
        Fake(host: "fieldnotes.example", path: "/standing-desks", title: "I measured my standing desk for a year", body: "The short answer is that I stood for eleven minutes a day.\nThe longer answer has charts.", hours: 26, hue: 0x5F7F3A),
        Fake(host: "smallweb.example", path: "/rss-is-fine", title: "RSS is fine, actually", body: "You can follow four hundred writers without an algorithm. It takes one afternoon to set up and then it never bothers you again.", hours: 29, hue: 0xD0782A),
        Fake(host: "harbourledger.example", path: "/ferry-timetable-history", title: "Why the ferry leaves at 7:12", body: "The timetable was set in 1931 by the shift bell at the cannery, and nobody has had the nerve to change it.", hours: 31, hue: 0x35607A),
        Fake(host: "quietmachines.example", path: "/heat-pumps", title: "What a heat pump does on the coldest day", body: "It still moves more heat than it uses, only less of it.\nThe question to ask an installer is what happens at minus ten.", hours: 75, hue: 0x6C4F8B),
        Fake(host: "northline.example", path: "/night-trains", title: "Night trains worth staying awake for", body: "The line along the coast is best seen between four and six, when the light comes up over the water.", hours: 78, hue: 0xA23B3B),
    ]

    static func html(_ f: Fake) -> String {
        let hex = String(format: "#%06x", f.hue)
        return "<!doctype html><html><head><meta charset=utf-8><title>\(f.title)</title><meta name=color-scheme content='light dark'><style>body{margin:0;font:18px/1.65 Georgia,serif;color:#222;background:#fff}@media(prefers-color-scheme:dark){body{color:#dfe3ea;background:#14181f}}header{height:210px;background:linear-gradient(160deg,\(hex),color-mix(in srgb,\(hex) 45%,#0b1220));display:flex;align-items:end}header b{color:#fff;font:600 13px -apple-system;padding:18px 40px}main{max-width:620px;margin:0 auto;padding:36px 32px 90px}h1{font-size:38px;line-height:1.15;margin:0 0 22px;letter-spacing:-.01em}</style></head><body><header><b>\(f.host.split(separator: ".").first!.capitalized)</b></header><main><h1>\(f.title)</h1>" + f.body.split(separator: "\n").map { "<p>\($0)</p>" }.joined() + "</main></body></html>"
    }

    static func icon(_ f: Fake) -> NSImage {
        NSImage(size: NSSize(width: 32, height: 32), flipped: false) { r in
            Theme.rgb(f.hue).setFill(); NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8).fill()
            let s = NSAttributedString(string: String(f.host.first!).uppercased(), attributes: [.font: NSFont.systemFont(ofSize: 19, weight: .bold), .foregroundColor: NSColor.white])
            s.draw(at: NSPoint(x: 16 - s.size().width / 2, y: 16 - s.size().height / 2)); return true
        }
    }

    static func take(_ app: AppDelegate) async throws {
        let b = app.browser!
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for f in pages { b.icons[f.host] = icon(f) }
        var last: Int64?, trail: Int64?
        for f in pages.reversed() {
            // The octopus piece was reached from the ferry one, by way of the cuttlefish.
            let linked = ["/cuttlefish", "/octopus-arms"].contains(f.path)
            let u = URL(string: "https://\(f.host)\(f.path)")!, at = Date().addingTimeInterval(-f.hours * 3600)
            last = try await b.store.visit(u, title: f.title, from: linked ? trail : nil, at: at)
            if ["/ferry-timetable-history", "/cuttlefish"].contains(f.path) { trail = last }
            _ = try await b.store.remember(PageCapture(url: u, title: f.title, body: f.body), at: at)
        }
        for f in pages.dropFirst(3) {
            let at = Date().addingTimeInterval(-f.hours * 3600)
            try await b.store.close(EarlierTab(id: UUID(), url: "https://\(f.host)\(f.path)", title: f.title, closedAt: at, lastActive: at, scroll: 0), state: nil)
        }
        await b.refreshEarlier(); await b.refreshCount()

        b.settings.appearance = .light
        let c = b.newWindow(frame: NSRect(x: 80, y: 80, width: 1240, height: 800)), m = c.model
        for f in pages.prefix(3).reversed() {
            let t = Tab(browser: b, isPrivate: false)
            t.url = URL(string: "https://\(f.host)\(f.path)"); t.title = f.title; t.icon = icon(f)
            m.insert(t, select: false)
            t.simulate(html(f))
        }
        m.select(m.tabs[0])
        _ = await Harness.until(6) { m.tabs.allSatisfy { !$0.isLoading } }
        try await Task.sleep(for: .seconds(1))
        m.tabs[0].memory = .saved; m.tabs[0].isSecure = true
        await shoot(c, "main-light")
        m.openRecall("octopus arms"); try await Task.sleep(for: .milliseconds(700)); await shoot(c, "recall-light")
        m.recall?.setText("fermentaton yesterday"); try await Task.sleep(for: .milliseconds(500)); m.recall?.setText("refrigeratr loaf"); try await Task.sleep(for: .milliseconds(700)); await shoot(c, "recall-typo-light")
        m.closeRecall(); m.openRecall(); try await Task.sleep(for: .milliseconds(500)); await shoot(c, "recall-empty-light"); m.closeRecall()
        m.finding = true; await shoot(c, "find-light"); m.finding = false
        b.settings.appearance = .dark; try await Task.sleep(for: .milliseconds(500))
        await shoot(c, "main-dark")
        m.openRecall("suckers taste"); try await Task.sleep(for: .milliseconds(700)); await shoot(c, "recall-dark"); m.closeRecall()
        m.columnVisible = false; c.sync(); await shoot(c, "column-hidden-dark"); m.columnVisible = true; c.sync()
        b.settings.appearance = .light
        m.openInternal(InternalPages.savedURL(last ?? 1, live: "https://\(pages[0].host)\(pages[0].path)")); _ = await Harness.until(4) { m.selected?.isLoading == false }; await shoot(c, "saved-copy-light"); m.close(m.selected!)

        app.showMemory(nil); try await Task.sleep(for: .milliseconds(700)); if let w = app.memoryPanel { await picture(w, "memory-light"); w.close() }
        app.showSettings(nil); try await Task.sleep(for: .milliseconds(700)); if let w = app.settingsPanel { await picture(w, "settings-light"); w.close() }
        if #available(macOS 15.4, *), let x = b.extensions {
            let d = Home.folder.appending(path: "sample"), s = try FixtureServer()
            await s.start()
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            for (n, t) in ExtensionChecks.files { try t.replacingOccurrences(of: "\"Fixture\"", with: "\"Sample extension\"").write(to: d.appending(path: n), atomically: true, encoding: .utf8) }
            x.answer = { _, _ in true }
            let e = try await x.add(d, over: nil)
            b.updates.source = s.url("/latest"); b.updates.current = "0.1.0"; await b.updates.askIfDue()
            m.select(m.tabs[0]); await shoot(c, "extension-light")
            app.showSettings(nil)
            if let w = app.settingsPanel, let t = w.contentViewController as? NSTabViewController { t.selectedTabViewItemIndex = 3; try await Task.sleep(for: .milliseconds(900)); await picture(w, "settings-extensions-light"); w.close() }
            let n = NSHostingView(rootView: UpdateNote.card(version: "0.2.0")); n.frame.size = n.fittingSize
            let w = NSWindow(contentRect: n.frame, styleMask: [.titled], backing: .buffered, defer: false); w.isReleasedWhenClosed = false; w.contentView = n
            w.orderFront(nil); try await Task.sleep(for: .milliseconds(300)); await picture(w, "update-light"); w.close()
            b.updates.hide()
            if let e { await x.remove(e.id) }
        }
        for i in 0..<3 { b.welcomeStep = i; m.welcome = true; await shoot(c, "first-run-\(i + 1)"); m.welcome = false; try await Task.sleep(for: .milliseconds(200)) }
        for t in m.tabs { m.close(t) }
        b.icons = Dictionary(uniqueKeysWithValues: Set(pages.map(\.host)).map { h in (h, icon(pages.first { $0.host == h }!)) })
        await shoot(c, "nothing-open-light")
        let p = b.newWindow(isPrivate: true, frame: NSRect(x: 120, y: 60, width: 1000, height: 640)); await shoot(p, "private")
        let bad = m.open(URL(string: "https://no-such-place.invalid/")!, from: nil); _ = await Harness.until(8) { bad.webView?.title?.isEmpty == false && !bad.isLoading }; await shoot(c, "error-light")
    }
}
