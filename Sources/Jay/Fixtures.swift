import Foundation
import Network

/// A tiny web server on this Mac, for the self-test only.
final class FixtureServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "fixtures")
    private var hits: [String] = []
    private(set) var headers: [String] = []
    private(set) var port: UInt16 = 0

    init() throws {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: p)
    }

    func start() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            var done = false
            listener.stateUpdateHandler = { s in if case .ready = s, !done { done = true; self.port = self.listener.port?.rawValue ?? 0; c.resume() } }
            listener.newConnectionHandler = { conn in
                conn.start(queue: self.queue)
                conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, _, _ in
                    let path = String(decoding: d ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                    self.hits.append(path)
                    self.headers += String(decoding: d ?? Data(), as: UTF8.self).components(separatedBy: "\r\n").dropFirst().filter { !$0.isEmpty }
                    let (status, type, extra, body) = Self.answer(path)
                    let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\(extra)\r\n"
                    conn.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in conn.cancel() })
                }
            }
            listener.start(queue: queue)
        }
    }

    func wasAsked(_ path: String) -> Bool { queue.sync { hits.contains(path) } }
    func count(_ path: String) -> Int { queue.sync { hits.filter { $0 == path }.count } }
    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }

    static let filler = (1...60).map { "<p>Paragraph \($0) of plain filler about the harbour, the weather and the timetable of the ferries that cross it.</p>" }.joined()

    static func page(_ title: String, _ body: String) -> String { "<!doctype html><html><head><meta charset=utf-8><title>\(title)</title></head><body>\(body)</body></html>" }

    static func answer(_ path: String) -> (String, String, String, String) {
        let html = "text/html; charset=utf-8"
        switch path.split(separator: "?").first.map(String.init) ?? path {
        case "/octopus": return ("200 OK", html, "", page("How octopuses taste with their arms", "<nav>Home Menu Navigationword</nav><main><h1>Octopus arms</h1>\(filler)<p>The suckers carry <b>chemotactile</b> receptors that let the animal taste whatever it touches in the dark.</p>\(filler)<p><a id=next href=/bread>Bread</a></p><textarea>draftsecretword</textarea></main>"))
        case "/bread": return ("200 OK", html, "", page("Sourdough for patient people", "<main><h1>Sourdough</h1><p>A slow overnight fermentation in the refrigerator gives the loaf a darker crust and a gently sour flavour.</p>\(filler)</main>"))
        case "/login": return ("200 OK", html, "", page("Sign in zebrafinch", "<main><p>The zebrafinch account page shows private numbers that nobody else should ever read again.</p><form><input name=user><input type=password></form></main>"))
        case "/late": return ("200 OK", html, "", page("Late login", "<main id=m><p>The wolverine statement is long enough to be saved if nothing were to stop it from being saved.</p></main><script>setTimeout(()=>{m.insertAdjacentHTML('beforeend','<input type=password>')},1500)</script>"))
        case "/private": return ("200 OK", html, "", page("Quokka page", "<main><p>The quokka lives on an island and this sentence must never reach the disk from a private window.</p></main>"))
        case "/form": return ("200 OK", html, "", page("A form", "<main><p>This page has a plain comment box where a person might write something long and lose it.</p><textarea id=t autofocus rows=4></textarea></main>"))
        case "/app": return ("200 OK", html, "", page("App one", "<main id=m><p>The first view of this app talks about pelicans and the way they fish together in a line.</p></main><button id=b>go</button><script>function go(){history.pushState({},'','/app/two');document.title='App two';m.innerHTML='<p>The second view of this app talks about marmosets and the songs they sing at first light.</p>'}</script>"))
        case "/file": return ("200 OK", "application/octet-stream", "Content-Disposition: attachment; filename=\"../../evil name.txt\"\r\n", "downloaded")
        case "/ads": return ("200 OK", html, "", page("Ads", "<main><p>A page that asks another host for a script.</p></main><script src=\"http://localhost:PORT/tracker.js\"></script>"))
        case "/jump": return ("200 OK", html, "", page("Jump", "<main><p>A page that tries to open the browser's own pages.</p></main><iframe src=\"jay://saved/1\"></iframe><script>setTimeout(()=>{location.href='jay://saved/1'},200)</script>"))
        case "/popup": return ("200 OK", html, "", page("Popup", "<main><p>A page that opens windows.</p></main><a id=l href=/bread target=_blank>bread</a><script>window.blocked = window.open('/form') === null</script>"))
        case "/big": return ("200 OK", html, "", page("A very long page", "<main><h1>Long</h1>" + (0..<600).map { "<p>Paragraph \($0) of a very long page about harbour \($0), written to be close to the largest text that is kept. \(String(repeating: "Boats come and go with the tide. ", count: 7))</p>" }.joined() + "</main>"))
        case "/latest": return ("200 OK", "application/json", "", "{\"tag_name\":\"v9.9.9\"}")
        case "/tracker.js": return ("200 OK", "text/javascript", "", "window.tracked = true")
        default:
            if path.hasPrefix("/n/") { let n = path.dropFirst(3); return ("200 OK", html, "", page("Page number \(n)", "<main><h1>Page \(n)</h1><p>Numbered page \(n) about lighthouse \(n).</p>\(filler)</main>")) }
            return ("404 Not Found", html, "", page("Missing", "<p>Nothing here.</p>"))
        }
    }
}
