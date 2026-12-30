import AppKit
import WebKit
import JayCore

/// Loads a small extension written here into the real app and checks what it can and cannot do.
@available(macOS 15.4, *)
@MainActor enum ExtensionChecks {
    static let files: [String: String] = [
        "manifest.json": #"{"manifest_version":3,"name":"Fixture","version":"1.2","description":"For tests","permissions":["storage","tabs","scripting","history"],"optional_permissions":["webNavigation"],"host_permissions":["<all_urls>"],"action":{"default_popup":"popup.html","default_title":"Fixture button"},"options_ui":{"page":"options.html","open_in_tab":true},"background":{"service_worker":"back.js"},"content_scripts":[{"matches":["<all_urls>"],"js":["page.js"],"run_at":"document_start"}]}"#,
        "back.js": """
        const events = [];
        chrome.tabs.onCreated.addListener(() => events.push('created'));
        chrome.tabs.onRemoved.addListener(() => events.push('removed'));
        chrome.tabs.onActivated.addListener(() => events.push('activated'));
        chrome.tabs.onUpdated.addListener((id, c) => { if (c.url) events.push('url') });
        const jobs = {
          tabs: async () => (await chrome.tabs.query({})).map(t => ({ id: t.id, url: t.url, title: t.title, active: t.active, index: t.index, private: t.incognito })),
          windows: async () => (await chrome.windows.getAll({ populate: true })).map(w => w.tabs.length),
          open: async a => (await chrome.tabs.create({ url: a, active: false })).id,
          close: async a => { await chrome.tabs.remove(+a); return 'closed' },
          count: async () => { const n = ((await chrome.storage.local.get('n')).n || 0) + 1; await chrome.storage.local.set({ n }); return n },
          badge: async a => { await chrome.action.setBadgeText({ text: a }); return a },
          run: async a => (await chrome.scripting.executeScript({ target: { tabId: +a }, func: () => document.body.innerText })).map(r => r.result),
          shot: async () => (await chrome.tabs.captureVisibleTab()).slice(0, 14),
          app: async () => await chrome.runtime.sendNativeMessage('x', {}),
          fetch: async a => (await (await fetch(a)).text()).slice(0, 200),
          events: async () => events,
        };
        chrome.runtime.onMessage.addListener((m, s, reply) => { jobs[m.do](m.with).then(value => reply({ value }), e => reply({ error: String(e) })); return true });
        """,
        "page.js": """
        const root = document.documentElement;
        root.dataset.early = document.body ? 'no' : 'yes';
        root.dataset.jay = String(!!(globalThis.webkit?.messageHandlers?.jay));
        document.addEventListener('fixture-ask', async () => {
          const m = JSON.parse(root.dataset.ask);
          let r;
          try { r = m.do === 'here' ? { value: (await (await fetch(m.with)).text()).slice(0, 200) } : await chrome.runtime.sendMessage(m) } catch (e) { r = { error: String(e) } }
          root.dataset.answer = JSON.stringify(r ?? { error: 'no answer' });
        });
        """,
        "popup.html": "<!doctype html><meta charset=utf-8><body style='width:220px;height:90px'><p id=p>waiting</p><script src=popup.js></script>",
        "popup.js": "chrome.tabs.query({ active: true, currentWindow: true }).then(t => { document.getElementById('p').textContent = 'In front: ' + t[0]?.title })",
        "options.html": "<!doctype html><meta charset=utf-8><title>Fixture options</title><p id=p>waiting</p><script src=options.js></script>",
        "options.js": "chrome.storage.local.get('n').then(v => { document.getElementById('p').textContent = 'Stored ' + v.n })",
    ]

    private static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") { Harness.check(name, ok, detail()) }

    private static func ask(_ t: Tab, _ what: String, _ with: String = "") async -> (value: Any?, error: String?) {
        let q = String(decoding: try! JSONSerialization.data(withJSONObject: ["do": what, "with": with]), as: UTF8.self)
        _ = await t.js("document.documentElement.dataset.answer = ''; document.documentElement.dataset.ask = q; document.dispatchEvent(new Event('fixture-ask'))", ["q": q])
        var s = ""
        _ = await Harness.until(6) { s = await t.js("return document.documentElement.dataset.answer") as? String ?? ""; return !s.isEmpty }
        let o = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
        return (o?["value"], o?["error"] as? String ?? (s.isEmpty ? "no answer" : nil))
    }

    static func run(_ app: AppDelegate) async throws {
        let b = app.browser!, s = try FixtureServer()
        await s.start()
        b.allowLoopback = true
        let x = b.extensions!, m = b.newWindow().model
        let dir = Home.folder.appending(path: "fixture", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (n, t) in files { try t.write(to: dir.appending(path: n), atomically: true, encoding: .utf8) }

        // Something in memory that no extension may reach.
        let secret = m.open(s.url("/octopus"), from: nil)
        check("a page is remembered first", await Harness.until(12) { secret.memory == .saved }, "\(secret.memory)")
        let hit = try await b.store.recall.search("chemotactile").hits.first

        var asked = ""
        x.answer = { a, t in asked = a + "\n" + t; return false }
        let refused = try await x.add(dir, over: nil)
        check("nothing is loaded after a no", refused == nil && x.entries.isEmpty && ((try? FileManager.default.contentsOfDirectory(atPath: Extensions.folder.path)) ?? []).isEmpty)
        check("the question says what it can do", asked.contains("Add Fixture 1.2?") && asked.contains("every site") && asked.contains("address and title") && asked.contains("does not offer: history"), asked)
        try FileManager.default.createSymbolicLink(at: dir.appending(path: "peek"), withDestinationURL: Home.folder.appending(path: "memory.db"))
        var stopped: (any Error)?
        do { try await x.add(dir, over: nil) } catch { stopped = error }
        check("a folder with a link to Jay's files is refused", stopped as? ExtensionPackage.Problem == .unsafe, "\(String(describing: stopped))")
        try FileManager.default.removeItem(at: dir.appending(path: "peek"))

        // As a crx, which is how most are handed out.
        let zip = Home.folder.appending(path: "fixture.zip"), crx = Home.folder.appending(path: "fixture.crx")
        let p = Process(); p.executableURL = URL(filePath: "/usr/bin/ditto"); p.arguments = ["-c", "-k", "--norsrc", dir.path, zip.path]; try p.run(); p.waitUntilExit()
        try (Data("Cr24".utf8) + Data([3, 0, 0, 0, 3, 0, 0, 0, 1, 2, 3]) + Data(contentsOf: zip)).write(to: crx)
        x.answer = { _, _ in true }
        guard let e = try await x.add(crx, over: nil) else { return check("extension loads", false) }
        check("extension loads from a crx", x.running == [e] && x.problems[e.id] == nil, x.problems[e.id] ?? "")
        check("its button is in the bar", x.hasButton(e) && x.action(e, m.selected)?.label == "Fixture button", x.action(e, m.selected)?.label ?? "none")

        let t = m.open(s.url("/bread"), from: nil)
        _ = await Harness.loaded(t, "/bread")
        let marks = await t.js("return [document.documentElement.dataset.early, document.documentElement.dataset.jay].join()") as? String
        check("content script runs before the page, without Jay's channel", marks == "yes,false", marks ?? "nothing")

        func tabs() async -> [[String: Any]] { await ask(t, "tabs").value as? [[String: Any]] ?? [] }
        let seen = await tabs(), front = seen.first { $0["active"] as? Bool == true }
        check("tabs are listed with address and title", seen.count == 2 && seen.map { $0["index"] as? Int } == [0, 1] && front?["url"] as? String == s.url("/bread").absoluteString && front?["title"] as? String == "Sourdough for patient people", "\(seen)")
        let n1 = await ask(t, "count").value as? Int, n2 = await ask(t, "count").value as? Int
        check("storage works", n1 == 1 && n2 == 2, "\(String(describing: n1)) \(String(describing: n2))")
        let id = await ask(t, "open", s.url("/n/7").absoluteString)
        check("it can open a tab", await Harness.until { m.tabs.contains { $0.url?.path() == "/n/7" && $0.title == "Page number 7" } }, id.error ?? "")
        let text = await ask(t, "run", "\(id.value as? Int ?? 0)")
        check("it can run a script in a tab", ((text.value as? [Any])?.first as? String)?.contains("lighthouse 7") == true, "\(text)")
        _ = await ask(t, "close", "\(id.value as? Int ?? 0)")
        check("it can close a tab", await Harness.until { !m.tabs.contains { $0.url?.path() == "/n/7" } })
        _ = await ask(t, "badge", "12")
        check("badge shows", await Harness.until { x.action(e, m.selected)?.badgeText == "12" })
        let shot = await ask(t, "shot")
        check("it can picture the page in front", (shot.value as? String)?.hasPrefix("data:image/") == true, shot.error ?? "")
        let ev = await ask(t, "events").value as? [String] ?? []
        check("it hears about tabs", Set(ev).isSuperset(of: ["created", "removed"]), "\(ev)")
        check("no way to talk to other programs", await ask(t, "app").error != nil)

        // What is Jay's stays Jay's.
        let own = InternalPages.savedURL(hit?.id ?? 1, live: hit?.url ?? "")
        for (how, u) in [("fetch", own.absoluteString), ("here", own.absoluteString), ("fetch", Home.folder.appending(path: "memory.db").absoluteString), ("here", Home.folder.appending(path: "memory.db").absoluteString)] {
            let r = await ask(t, how, u)
            check("cannot read \(u.hasPrefix("file") ? "Jay's files" : "a saved copy") from \(how == "fetch" ? "its background" : "a page")", r.error != nil && r.value == nil, "\(r)")
        }
        check("cannot open a saved copy", await ask(t, "open", own.absoluteString).error != nil)
        check("cannot open a file", await ask(t, "open", Home.folder.appending(path: "settings.json").absoluteString).error != nil)
        check("files are out of reach", x.contexts[e.id]?.hasAccess(to: Home.folder.appending(path: "memory.db")) == false)
        if let hit {
            m.openMemory(hit, saved: true)
            let c = m.selected!
            _ = await Harness.until { !c.isLoading && c.webView?.title == hit.title }
            let l = await tabs()
            let row = l.first { $0["active"] as? Bool == true }
            check("a saved copy looks like an empty tab", row != nil && (row?["url"] as? String ?? "").isEmpty && (row?["title"] as? String ?? "").isEmpty, "\(l)")
            let peek = await ask(t, "run", "\(row?["id"] as? Int ?? 0)")
            check("and cannot be read", peek.error != nil || (peek.value as? [Any])?.first is NSNull || (peek.value as? [Any])?.isEmpty == true, "\(peek)")
            check("nor pictured", await ask(t, "shot").error != nil)
            m.close(c)
        }

        // Private windows
        let pw = b.newWindow(isPrivate: true).model, q = pw.open(s.url("/private"), from: nil)
        _ = await Harness.loaded(q, "/private")
        let mark = await q.js("return document.documentElement.dataset.early ?? 'none'") as? String
        check("does not run in a private window", mark == "none", mark ?? "nothing")
        let all = await tabs(), wins = await ask(t, "windows").value as? [Int] ?? []
        check("private tabs and windows are not listed", !all.contains { ($0["url"] as? String ?? "").contains("/private") } && wins.count == 1, "\(all) \(wins)")
        pw.window?.performClose(nil)

        // Popup and options
        m.window?.makeKeyAndOrderFront(nil)
        m.select(t)
        x.press(e, t)
        _ = await Harness.until(4) { x.shown != nil }
        let a = x.shown?.action
        var said = ""
        let ok = await Harness.until { said = (try? await a?.popupWebView?.evaluateJavaScript("document.body.innerText")) as? String ?? ""; return said.contains("In front: Sourdough") }
        check("popup opens and knows the tab in front", ok && a?.popupPopover?.isShown == true, "\(said), shown \(a?.popupPopover?.isShown ?? false)")
        x.press(e, t)
        check("a second press closes it", await Harness.until(3) { a?.popupPopover?.isShown != true })
        x.openOptions(e)
        let o = m.selected!
        check("options page opens in a tab", await Harness.until { o.title == "Fixture options" }, "\(o.title) \(o.webView?.url?.absoluteString ?? "no page")")
        var body = ""
        let stored = await Harness.until { body = await o.js("return document.body.innerText") as? String ?? ""; return body.contains("Stored 2") }
        check("and reads its storage", stored, body)
        check("an extension's page is not remembered", o.memory == .off(.notWeb), "\(o.memory)")
        o.load(s.url("/n/3"))
        check("a web page can follow in the same tab", await Harness.loaded(o, "/n/3"))

        // Off, on, gone
        await x.set(e.id, on: false)
        let f = m.open(s.url("/n/4"), from: nil)
        _ = await Harness.loaded(f, "/n/4")
        check("off means off", await f.js("return document.documentElement.dataset.early ?? 'none'") as? String == "none" && x.running.isEmpty)
        await x.set(e.id, on: true)
        f.reload()
        check("and on again", await Harness.until { await f.js("return document.documentElement.dataset.early ?? 'none'") as? String == "yes" })
        let again = Extensions(browser: b)
        await again.ready()
        check("it is there after a restart", again.running.map(\.name) == ["Fixture"] && again.entries == x.entries, "\(again.problems)")
        await x.remove(e.id)
        check("removing takes its files too", x.entries.isEmpty && ((try? FileManager.default.contentsOfDirectory(atPath: Extensions.folder.path)) ?? ["?"]).isEmpty)

        await updateNotice(b)
    }

    private static func updateNotice(_ b: Browser) async {
        let u = Updates()
        let s = try! FixtureServer(); await s.start()
        u.source = s.url("/latest"); u.current = "0.1.1"
        await u.askIfDue()
        check("a newer version is noticed", u.newer == "9.9.9", u.newer ?? "none")
        check("without saying anything about you", s.headers.allSatisfy { !$0.lowercased().contains("cookie") } && s.headers.contains("User-Agent: Jay"), "\(s.headers)")
        let n = s.count("/latest")
        await u.askIfDue(); await u.askIfDue(now: Date().addingTimeInterval(80_000))
        check("asked at most once a day", n == 1 && s.count("/latest") == 1)
        await u.askIfDue(now: Date().addingTimeInterval(90_000))
        check("and again the next day", s.count("/latest") == 2)
        u.hide()
        check("a skipped version stays quiet", u.newer == nil)
    }

    /// A real extension from a file: JAY_EXTENSION is the zip, JAY_PAGE the page to open, JAY_SITES where the pictures go.
    static func real(_ app: AppDelegate) async throws {
        let env = ProcessInfo.processInfo.environment, b = app.browser!, x = b.extensions!, m = b.newWindow(frame: NSRect(x: 60, y: 60, width: 1200, height: 800)).model
        b.settings.blocking = false
        func shoot(_ w: WKWebView?, _ name: String) async {
            guard let out = env["JAY_SITES"], let i = try? await w?.takeSnapshot(configuration: nil), let d = i.tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?.representation(using: .png, properties: [:]) else { return }
            try? d.write(to: URL(filePath: out).appending(path: name + ".png"))
        }
        x.answer = { a, t in print(a + "\n" + t); return true }
        guard let path = env["JAY_EXTENSION"], let e = try await x.add(URL(filePath: path), over: nil) else { return Harness.check("extension file", false) }
        Harness.check("\(e.name) \(e.version) loads", x.running.contains(e))
        try await Task.sleep(for: .seconds(4))
        for w in (x.contexts[e.id]?.errors ?? []) + (x.contexts[e.id]?.webExtension.errors ?? []) { print("      note:", w.localizedDescription) }
        let t = m.open(URL(string: env["JAY_PAGE"] ?? "https://example.com/")!, from: nil)
        _ = await Harness.until(20) { !t.isLoading && !t.title.isEmpty }
        try await Task.sleep(for: .seconds(3))
        m.select(t)
        print("      tabs:", m.tabs.map(\.displayTitle), "badge:", x.action(e, t)?.badgeText ?? "")
        print("      body:", await t.js("const c = getComputedStyle(document.documentElement), d = getComputedStyle(document.body); return [c.backgroundColor, d.backgroundColor, d.color, document.documentElement.getAttributeNames().join(' ')].join(' | ')") ?? "")
        if let probe = env["JAY_PROBE"] { print("      probe:", await t.js(probe) ?? "nothing") }
        await shoot(t.webView, "ext-page")
        m.window?.makeKeyAndOrderFront(nil)
        x.press(e, t)
        try await Task.sleep(for: .seconds(3))
        let a = x.shown?.action
        let said = (try? await a?.popupWebView?.evaluateJavaScript("document.body.innerText")) as? String ?? ""
        Harness.check("its popup opens", a?.popupPopover?.isShown == true && !said.isEmpty, said)
        print("      popup:", said.replacingOccurrences(of: "\n", with: " / ").prefix(300))
        await shoot(a?.popupWebView, "ext-popup")
        a?.closePopup()
    }
}
