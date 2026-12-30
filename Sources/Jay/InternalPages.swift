import WebKit
import JayCore

/// Pages Jay draws itself: a saved copy, the reader and page source, all under jay://.
/// Websites cannot navigate to them (see Tab's navigation policy) and they run no scripts.
@MainActor final class InternalPages: NSObject, WKURLSchemeHandler {
    unowned let browser: Browser
    private var held: [String: String] = [:]
    private var order: [String] = []
    private var stopped: Set<ObjectIdentifier> = []
    init(browser: Browser) { self.browser = browser }

    static func savedURL(_ id: Int64, live: String, find: String = "") -> URL {
        var c = URLComponents(string: "jay://saved/\(id)")!
        c.queryItems = [URLQueryItem(name: "u", value: live)] + (find.isEmpty ? [] : [URLQueryItem(name: "find", value: find)])
        return c.url!
    }

    func hold(_ html: String, kind: String, live: URL?) -> URL {
        let key = UUID().uuidString
        held[key] = html
        order.append(key)
        if order.count > 30 { held[order.removeFirst()] = nil }
        var c = URLComponents(string: "jay://\(kind)/\(key)")!
        c.queryItems = [URLQueryItem(name: "u", value: live?.absoluteString ?? "")]
        return c.url!
    }

    static func liveURL(_ u: URL?) -> URL? {
        guard let u, u.scheme == "jay" else { return nil }
        return URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "u" }?.value.flatMap(URL.init(string:))
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let id = ObjectIdentifier(task)
        Task {
            let html = await body(for: url)
            guard stopped.remove(id) == nil else { return }
            let data = Data(html.utf8)
            let r = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Type": "text/html; charset=utf-8", "Content-Length": "\(data.count)",
                "Content-Security-Policy": "default-src 'none'; img-src https: http: data:; style-src 'unsafe-inline'; form-action 'none'; base-uri 'none'",
                "Referrer-Policy": "no-referrer", "X-Frame-Options": "DENY",
            ])!
            task.didReceive(r); task.didReceive(data); task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { stopped.insert(ObjectIdentifier(task)) }

    private func body(for url: URL) async -> String {
        let key = url.lastPathComponent
        if url.host() == "saved", let id = Int64(key), let p = try? await browser.store.recall.page(id) {
            let when = p.lastSeen.formatted(date: .long, time: .shortened)
            let text = p.body.isEmpty ? "<p>Jay remembers this address but did not save its text.</p>"
                : p.body.split(separator: "\n").map { "<p>\(Self.escape(String($0)))</p>" }.joined(separator: "\n")
            return Self.document(title: p.title, header: "<div class=note>The copy Jay saved on \(when). <a href=\"\(Self.escape(p.url))\">Open the live page</a></div>",
                                 body: "<h1>\(Self.escape(p.title))</h1><p class=by>\(Self.escape([p.byline, p.host].filter { !$0.isEmpty }.joined(separator: ", ")))</p>" + text)
        }
        if let h = held[key] { return h }
        let live = Self.liveURL(url)?.absoluteString ?? ""
        return Self.document(title: "Not here any more", header: "", body: "<h1>This view has been cleared</h1><p>Jay keeps it only while the app is open, or you asked Jay to forget it.</p>"
            + (live.isEmpty ? "" : "<p><a href=\"\(Self.escape(live))\">Open the live page</a></p>"))
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func document(title: String, header: String, body: String, wide: Bool = false) -> String {
        """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><title>\(escape(title))</title><meta name="color-scheme" content="light dark"><style>
        :root{--bg:#fbfaf6;--ink:#1b2233;--soft:#565e70;--line:#dfdbd0;--accent:#245fc8}
        @media (prefers-color-scheme:dark){:root{--bg:#151c2b;--ink:#e6e9f0;--soft:#a3acc0;--line:#2a344a;--accent:#8fb4f8}}
        body{margin:0;background:var(--bg);color:var(--ink);font:19px/1.62 ui-serif,"New York",Georgia,serif;-webkit-font-smoothing:antialiased}
        main{max-width:\(wide ? "none" : "680px");margin:0 auto;padding:56px 28px 120px}
        h1{font-size:34px;line-height:1.2;letter-spacing:-.01em;margin:0 0 12px;text-wrap:balance}h2{font-size:25px;line-height:1.3;margin:44px 0 8px}h3,h4{font-size:20px;margin:32px 0 6px}
        p,li{margin:0 0 18px;overflow-wrap:anywhere}img{max-width:100%;height:auto;border-radius:6px;margin:12px 0}a{color:var(--accent)}
        pre{font:14px/1.5 ui-monospace,Menlo,monospace;background:color-mix(in srgb,var(--ink) 6%,transparent);padding:14px 16px;border-radius:8px;overflow:auto;white-space:pre-wrap}
        blockquote{margin:24px 0;padding-left:20px;border-left:1px solid var(--soft);font-style:italic}figcaption,.by{color:var(--soft);font:14px/1.5 -apple-system,sans-serif;margin-bottom:28px}
        .note{font:13px/1.5 -apple-system,sans-serif;color:var(--soft);padding:12px 28px;border-bottom:1px solid var(--line);text-align:center}
        .sys{font-family:-apple-system,sans-serif;font-size:15px}.sys h1{font-size:24px}.sys code{font:13px ui-monospace,monospace;color:var(--soft)}
        </style></head><body>\(header)<main\(wide ? " class=sys" : "")>\(body)</main></body></html>
        """
    }

    static func reader(_ d: [String: Any]) -> String? {
        guard let blocks = d["blocks"] as? [[String: String]], blocks.reduce(0, { $0 + ($1["x"]?.count ?? 0) }) > 250 else { return nil }
        let title = d["title"] as? String ?? ""
        var html = blocks.contains { $0["t"] == "h1" } ? "" : "<h1>\(escape(title))</h1>", list = false
        for b in blocks {
            let t = b["t"] ?? "p", x = escape(b["x"] ?? "")
            if t == "li", !list { html += "<ul>"; list = true } else if t != "li", list { html += "</ul>"; list = false }
            html += t == "img" ? "<img src=\"\(escape(b["s"] ?? ""))\" alt=\"\(x)\">" : "<\(t)>\(x)</\(t)>\n"
        }
        if list { html += "</ul>" }
        let by = [(d["byline"] as? String) ?? "", (d["site"] as? String) ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
        return document(title: title, header: "", body: (by.isEmpty ? "" : "<p class=by>\(escape(by))</p>") + html)
    }

    static func problem(_ e: NSError, url: URL?) -> String {
        let host = escape(WebAddress.displayHost(url))
        let (title, text): (String, String) = switch e.code {
        case NSURLErrorNotConnectedToInternet: ("You are offline", "Jay cannot reach the internet. Pages you have read are still here: press Command-K and type any words you remember.")
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: ("Jay cannot find \(host)", "Check the address for a typing slip. If it is right, the site may be down.")
        case NSURLErrorTimedOut: ("\(host) is taking too long", "The site did not answer in time. Try again in a moment.")
        case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost: ("\(host) is not answering", "The connection was refused or dropped.")
        case NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid,
             NSURLErrorSecureConnectionFailed, NSURLErrorClientCertificateRejected:
            ("This connection is not private", "\(host) could not prove who it is, so Jay stopped before sending anything. Someone may be intercepting the connection, or the site's certificate may be out of date or set up wrongly. Jay does not offer a way around this.")
        case NSURLErrorAppTransportSecurityRequiresSecureConnection: ("Jay needs a secure connection", "\(host) only offers an unencrypted connection.")
        case -9999: ("This page keeps crashing", "It stopped twice in a row. Reload to try once more.")
        default: ("This page did not open", escape(e.localizedDescription))
        }
        return document(title: title.replacingOccurrences(of: "&amp;", with: "&"), header: "", body: "<h1>\(title)</h1><p>\(text)</p><p><code>\(escape(e.domain)) \(e.code)</code></p>", wide: true)
            .replacingOccurrences(of: "main{max-width:none", with: "main{max-width:520px").replacingOccurrences(of: "padding:56px", with: "padding:18vh")
    }
}
