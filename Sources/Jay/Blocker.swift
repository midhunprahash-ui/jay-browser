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

    private static let folder = Home.folder.appending(path: "Filters", directoryHint: .isDirectory)

    init() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        store = WKContentRuleListStore(url: Self.folder)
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
            let work = Self.folder.appending(path: "New", directoryHint: .isDirectory)
            try? FileManager.default.removeItem(at: work)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: work) }
            for (name, url) in Self.sources {
                let (data, response) = try await session.data(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 30_000_000 else { throw URLError(.badServerResponse) }
                try data.write(to: work.appending(path: name))
            }
            let m = try await Self.askHelper(work)
            var made: [WKContentRuleList] = []
            for id in m.ids { if let l = try await store.contentRuleList(forIdentifier: id) { made.append(l) } }
            guard !made.isEmpty, made.count == m.ids.count else { throw URLError(.cannotParseResponse) }
            Home.writePrivately(try JSONEncoder().encode(m), to: "filters.json")
            lists = lists.filter { $0.identifier == Self.builtInID } + made
            ruleCount = m.rules; updatedAt = m.at
            onChange()
            let keep = Set(m.ids + [Self.builtInID])
            for id in await store.availableIdentifiers() ?? [] where !keep.contains(id) { try? await store.removeContentRuleList(forIdentifier: id) }
        } catch {
            problem = "The lists could not be updated. The ones Jay already has still work. (\(error.localizedDescription))"
        }
    }

    // MARK: The helper

    /// WebKit reads a new list on the main thread, about 45 ms for the largest. So a second copy of Jay, with no window,
    /// turns the downloaded lists into compiled ones and quits. The browser then only opens the finished files.
    private static func askHelper(_ work: URL) async throws -> Manifest {
        guard let me = Bundle.main.executableURL else { throw CocoaError(.executableNotLoadable) }
        return try await Task.detached(priority: .utility) {
            let p = Process(), out = Pipe()
            p.executableURL = me
            p.arguments = [helperOption, work.path]
            p.standardOutput = out; p.standardError = FileHandle.nullDevice
            p.qualityOfService = .utility
            try p.run()
            let late = DispatchWorkItem { p.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 180, execute: late)
            let d = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            late.cancel()
            guard p.terminationStatus == 0 else { throw URLError(.cannotParseResponse) }
            return try JSONDecoder().decode(Manifest.self, from: d)
        }.value
    }

    nonisolated static let helperOption = "--compile-filters"
    /// The helper's whole life. Prints a manifest.
    static func helper(_ work: URL) {
        Task {
            do {
                guard let store = WKContentRuleListStore(url: folder) else { exit(1) }
                let stamp = Int(Date().timeIntervalSince1970)
                var ids: [String] = [], rules = 0
                for (name, _) in sources {
                    let o = FilterConverter.convert(String(decoding: try Data(contentsOf: work.appending(path: name)), as: UTF8.self))
                    guard o.converted > 1000 else { exit(1) }
                    rules += o.converted
                    for (i, json) in o.lists.enumerated() {
                        let id = "\(name)-\(stamp)-\(i)"
                        guard try await store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json) != nil else { exit(1) }
                        ids.append(id)
                    }
                }
                FileHandle.standardOutput.write(try JSONEncoder().encode(Manifest(ids: ids, rules: rules, at: Date(), converter: converter)))
                exit(0)
            } catch { exit(1) }
        }
        RunLoop.main.run()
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
