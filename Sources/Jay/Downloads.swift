import WebKit
import Observation

@MainActor @Observable final class DownloadItem: Identifiable {
    enum State: Equatable { case running, done, failed(String), cancelled }
    let id = UUID()
    let source: String
    var file: URL?
    var name: String
    var state = State.running
    var fraction = 0.0
    var received: Int64 = 0
    var total: Int64 = 0
    @ObservationIgnored weak var download: WKDownload?
    @ObservationIgnored weak var tab: Tab?
    @ObservationIgnored var watch: NSKeyValueObservation?
    init(source: String, name: String) { self.source = source; self.name = name }
}

/// The list lasts until you quit. Jay keeps no record of downloads on disk.
@MainActor @Observable final class Downloads: NSObject, WKDownloadDelegate {
    var items: [DownloadItem] = []
    var unseen = false
    @ObservationIgnored private var live: [ObjectIdentifier: DownloadItem] = [:]

    var running: [DownloadItem] { items.filter { $0.state == .running } }
    func isDownloading(_ tab: Tab) -> Bool { items.contains { $0.state == .running && $0.tab === tab } }

    func adopt(_ d: WKDownload, from tab: Tab?) {
        d.delegate = self
        let item = DownloadItem(source: d.originalRequest?.url?.host() ?? "", name: d.originalRequest?.url?.lastPathComponent ?? "Download")
        item.download = d; item.tab = tab
        item.watch = d.progress.observe(\.fractionCompleted) { [weak item] p, _ in
            let f = p.fractionCompleted, r = p.completedUnitCount, t = p.totalUnitCount
            DispatchQueue.main.async { item?.fraction = f; item?.received = r; item?.total = t }
        }
        live[ObjectIdentifier(d)] = item
        items.insert(item, at: 0)
        unseen = true
    }

    static func safeName(_ s: String) -> String {
        var n = (s as NSString).lastPathComponent.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines)).joined(separator: "-")
        while n.hasPrefix(".") { n.removeFirst() }
        n = String(n.prefix(180)).trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? "Download" : n
    }

    static func freePath(for name: String, in dir: URL) -> URL {
        let ns = name as NSString, ext = ns.pathExtension
        var u = dir.appending(path: name), i = 2
        while FileManager.default.fileExists(atPath: u.path) {
            u = dir.appending(path: "\(ns.deletingPathExtension) \(i)" + (ext.isEmpty ? "" : ".\(ext)"))
            i += 1
        }
        return u
    }

    func download(_ d: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let u = Self.freePath(for: Self.safeName(suggestedFilename), in: Home.downloads)
        if let i = live[ObjectIdentifier(d)] { i.file = u; i.name = u.lastPathComponent }
        return u
    }

    func downloadDidFinish(_ d: WKDownload) {
        guard let i = live.removeValue(forKey: ObjectIdentifier(d)) else { return }
        i.state = .done; i.fraction = 1; i.watch = nil
        if let f = i.file { DistributedNotificationCenter.default().post(name: .init("com.apple.DownloadFileFinished"), object: f.path) }
    }

    func download(_ d: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let i = live.removeValue(forKey: ObjectIdentifier(d)) else { return }
        i.watch = nil
        if i.state != .cancelled { i.state = .failed(error.localizedDescription) }
    }

    func cancel(_ i: DownloadItem) { i.state = .cancelled; i.download?.cancel { _ in } }
    func clear() { items.removeAll { $0.state != .running } }
}
