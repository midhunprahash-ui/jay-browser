import AppKit
import JayCore
import Observation

enum Appearance: String, Codable, CaseIterable { case system, light, dark }
enum DriftAfter: String, Codable, CaseIterable {
    case hour, halfDay, day, never
    var seconds: TimeInterval? { switch self { case .hour: 3600; case .halfDay: 43_200; case .day: 86_400; case .never: nil } }
    var label: String { switch self { case .hour: "1 hour"; case .halfDay: "12 hours"; case .day: "1 day"; case .never: "Never" } }
}
enum PermissionChoice: String, Codable { case allow, deny }

struct Settings: Codable, Equatable {
    var searchEngine = SearchEngine.duckduckgo
    var suggestions = false
    var appearance = Appearance.system
    var drift = DriftAfter.halfDay
    var restoreSession = true
    var memoryEnabled = true
    var excludedSites: [String] = []
    var sensitiveSites: [String] = MemoryPolicy.defaultSensitiveSites
    var blocking = true
    var filterUpdates = true
    var unblockedSites: [String] = []
    var httpsUpgrade = true
    var zoom: [String: Double] = [:]
    var permissions: [String: PermissionChoice] = [:]
    var updateNotice = true
    var welcomed = false
    var columnWidth: Double = 240

    init() {}

    // A settings file from an older version lacks newer keys. Take each one or its default.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self), z = Settings()
        func v<T: Decodable>(_ k: CodingKeys, _ f: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? f }
        searchEngine = v(.searchEngine, z.searchEngine); suggestions = v(.suggestions, z.suggestions); appearance = v(.appearance, z.appearance)
        drift = v(.drift, z.drift); restoreSession = v(.restoreSession, z.restoreSession); memoryEnabled = v(.memoryEnabled, z.memoryEnabled)
        excludedSites = v(.excludedSites, z.excludedSites); sensitiveSites = v(.sensitiveSites, z.sensitiveSites); blocking = v(.blocking, z.blocking)
        filterUpdates = v(.filterUpdates, z.filterUpdates); unblockedSites = v(.unblockedSites, z.unblockedSites); httpsUpgrade = v(.httpsUpgrade, z.httpsUpgrade)
        zoom = v(.zoom, z.zoom); permissions = v(.permissions, z.permissions); welcomed = v(.welcomed, z.welcomed); columnWidth = v(.columnWidth, z.columnWidth); updateNotice = v(.updateNotice, z.updateNotice)
    }
}

/// Where Jay keeps its files. JAY_HOME moves all of them, for testing.
enum Home {
    static let override = ProcessInfo.processInfo.environment["JAY_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    static var isTest: Bool { override != nil }
    static let folder: URL = {
        let u = override ?? URL.applicationSupportDirectory.appending(path: "Jay", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return u
    }()
    static var downloads: URL {
        guard isTest else { return URL.downloadsDirectory }
        let u = folder.appending(path: "Downloads", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func writePrivately(_ d: Data, to name: String) {
        let u = folder.appending(path: name)
        try? d.write(to: u, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
    }
}
