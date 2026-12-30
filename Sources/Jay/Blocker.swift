import WebKit
import JayCore
import Observation

/// Ad and tracker blocking with WebKit content rule lists. WebKit applies them inside its own process,
/// so Jay never sees which requests were stopped and does not show a count.
@MainActor @Observable final class Blocker {
    private(set) var ruleCount = 0
    private(set) var updatedAt: Date?
    private(set) var updating = false
    private(set) var problem: String?
    @ObservationIgnored private(set) var lists: [WKContentRuleList] = []
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private let store: WKContentRuleListStore?
    @ObservationIgnored private var loading: Task<Void, Never>?

    /// Lists made by an older converter are thrown away and made again. Raise this when FilterConverter changes.
    private static let converter = 2
    struct Manifest: Codable { var ids: [String]; var rules: Int; var at: Date; var converter: Int }
    static let sources = [("easylist", URL(string: "https://easylist.to/easylist/easylist.txt")!), ("easyprivacy", URL(string: "https://easylist.to/easylist/easyprivacy.txt")!)]
    private static let builtInID = "builtin-1"

    init() {
        let dir = Home.folder.appending(path: "Filters", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        store = WKContentRuleListStore(url: dir)
        loading = Task { await self.load() }
    }

    func ready() async { await loading?.value }

    private var manifest: Manifest? {
        (try? Data(contentsOf: Home.folder.appending(path: "filters.json"))).flatMap { try? JSONDecoder().decode(Manifest.self, from: $0) }.flatMap { $0.converter == Self.converter ? $0 : nil }
    }

    private func load() async {
        guard let store else { return }
        var found: [WKContentRuleList] = []
        if let l = try? await store.contentRuleList(forIdentifier: Self.builtInID) { found.append(l) }
        else if let l = try? await store.compileContentRuleList(forIdentifier: Self.builtInID, encodedContentRuleList: FilterConverter.convert(Self.builtIn).lists[0]) { found.append(l) }
        if let m = manifest {
            for id in m.ids { if let l = try? await store.contentRuleList(forIdentifier: id) { found.append(l) } }
            ruleCount = m.rules; updatedAt = m.at
        }
        lists = found
        onChange()
    }

    var isDue: Bool { updatedAt.map { Date().timeIntervalSince($0) > 5 * 86400 } ?? true }

    func update() async {
        guard !updating, let store else { return }
        updating = true; problem = nil
        defer { updating = false }
        do {
            let c = URLSessionConfiguration.ephemeral
            c.httpShouldSetCookies = false
            c.httpAdditionalHeaders = ["User-Agent": "Jay"]
            let session = URLSession(configuration: c)
            let stamp = Int(Date().timeIntervalSince1970)
            var ids: [String] = [], made: [WKContentRuleList] = [], rules = 0
            for (name, url) in Self.sources {
                let (data, response) = try await session.data(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 30_000_000 else { throw URLError(.badServerResponse) }
                let (out, ready) = await Task.detached(priority: .utility) {
                    let o = FilterConverter.convert(String(decoding: data, as: UTF8.self))
                    // Turned into Foundation strings here, because WebKit would do it on the main thread.
                    return (o, o.lists.map { NSString(string: $0) })
                }.value
                guard out.converted > 1000 else { throw URLError(.cannotParseResponse) }
                rules += out.converted
                for (i, json) in ready.enumerated() {
                    let id = "\(name)-\(stamp)-\(i)"
                    if let l = try await store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json as String) { made.append(l); ids.append(id) }
                }
            }
            let m = Manifest(ids: ids, rules: rules, at: Date(), converter: Self.converter)
            Home.writePrivately(try JSONEncoder().encode(m), to: "filters.json")
            lists = lists.filter { $0.identifier == Self.builtInID } + made
            ruleCount = rules; updatedAt = m.at
            onChange()
            let keep = Set(ids + [Self.builtInID])
            for id in await store.availableIdentifiers() ?? [] where !keep.contains(id) { try? await store.removeContentRuleList(forIdentifier: id) }
        } catch {
            problem = "The lists could not be updated. The ones Jay already has still work. (\(error.localizedDescription))"
        }
    }

    /// Works before any download. Written for Jay: the biggest ad and tracking hosts only.
    static let builtIn = """
    ||doubleclick.net^$third-party
    ||googlesyndication.com^$third-party
    ||googleadservices.com^$third-party
    ||google-analytics.com^$third-party
    ||googletagservices.com^$third-party
    ||adservice.google.com^$third-party
    ||amazon-adsystem.com^$third-party
    ||adnxs.com^$third-party
    ||rubiconproject.com^$third-party
    ||pubmatic.com^$third-party
    ||openx.net^$third-party
    ||criteo.com^$third-party
    ||criteo.net^$third-party
    ||taboola.com^$third-party
    ||outbrain.com^$third-party
    ||scorecardresearch.com^$third-party
    ||quantserve.com^$third-party
    ||moatads.com^$third-party
    ||adsafeprotected.com^$third-party
    ||casalemedia.com^$third-party
    ||smartadserver.com^$third-party
    ||hotjar.com^$third-party
    ||fullstory.com^$third-party
    ||mouseflow.com^$third-party
    ||clarity.ms^$third-party
    ||connect.facebook.net^$third-party
    ||facebook.com/tr^$third-party
    ||analytics.tiktok.com^$third-party
    ||bat.bing.com^$third-party
    ||ads-twitter.com^$third-party
    ||px.ads.linkedin.com^$third-party
    ||snap.licdn.com^$third-party
    ||bluekai.com^$third-party
    ||demdex.net^$third-party
    ||krxd.net^$third-party
    ||mathtag.com^$third-party
    ||adform.net^$third-party
    ||yieldmo.com^$third-party
    ||sharethrough.com^$third-party
    ||zedo.com^$third-party
    """
}
