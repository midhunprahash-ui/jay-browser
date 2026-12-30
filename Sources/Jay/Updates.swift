import SwiftUI
import JayCore

/// Asks GitHub at most once a day which version is the newest, and says so. It never downloads or replaces anything.
@MainActor @Observable final class Updates {
    private(set) var newer: String?
    @ObservationIgnored private var state: State
    @ObservationIgnored private var asking = false
    struct State: Codable { var asked = Date.distantPast; var latest: String?; var hidden: String? }

    static let command = "npx github:midhunprahash-ui/jay-browser"
    static let page = URL(string: "https://github.com/midhunprahash-ui/jay-browser/releases/latest")!
    @ObservationIgnored var source = URL(string: "https://api.github.com/repos/midhunprahash-ui/jay-browser/releases/latest")!
    @ObservationIgnored var current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String

    init() {
        state = (try? Data(contentsOf: Home.folder.appending(path: "updates.json"))).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
        show()
    }

    private func show() {
        newer = nil
        if let l = state.latest, let current, l != state.hidden, Version.isNewer(l, than: current) { newer = l }
    }
    private func keep() { if let d = try? JSONEncoder().encode(state) { Home.writePrivately(d, to: "updates.json") } }

    func askIfDue(now: Date = Date()) async {
        guard !asking, current != nil, abs(now.timeIntervalSince(state.asked)) > 86_400 else { return }
        asking = true
        defer { asking = false }
        // Counted before the answer, so that being offline does not mean asking every minute.
        state.asked = now; keep()
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false; c.timeoutIntervalForRequest = 15
        c.httpAdditionalHeaders = ["User-Agent": "Jay", "Accept": "application/vnd.github+json", "Accept-Language": "en"]
        let session = URLSession(configuration: c)
        defer { session.finishTasksAndInvalidate() }
        struct Release: Decodable { var tag_name: String }
        guard let (d, r) = try? await session.data(from: source), (r as? HTTPURLResponse)?.statusCode == 200, d.count < 2_000_000, let tag = try? JSONDecoder().decode(Release.self, from: d).tag_name else { return }
        let v = String(tag.drop { $0 == "v" })
        guard Version.isNewer(v, than: "0") else { return }
        state.latest = v; keep(); show()
    }

    func hide() { state.hidden = newer; keep(); show() }
}

struct UpdateNote: View {
    let model: WindowModel, version: String
    @State private var open = false
    var body: some View {
        Button("Update") { open.toggle() }.buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.jay).padding(.horizontal, 16).frame(maxHeight: .infinity).contentShape(.rect)
            .help("Jay \(version) is out").accessibilityLabel("Jay \(version) is out")
            .popover(isPresented: $open, arrowEdge: .top) {
                UpdateCard(version: version, news: { open = false; model.open(Updates.page, from: nil) }, skip: { open = false; model.browser.updates.hide() })
            }
    }
    static func card(version: String) -> some View { UpdateCard(version: version, news: {}, skip: {}) }
}

private struct UpdateCard: View {
    let version: String, news: () -> Void, skip: () -> Void
    @State private var copied = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Jay \(version) is out").font(.system(size: 13, weight: .semibold))
            Text("Run this in Terminal to update. Your tabs and memory stay as they are.").font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(Updates.command).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled).padding(8).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
            HStack {
                Button(copied ? "Copied" : "Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(Updates.command, forType: .string); copied = true }.keyboardShortcut(.defaultAction)
                Button("What’s New", action: news)
                Spacer()
                Button("Skip This Version", action: skip)
            }.controlSize(.small)
        }.padding(14).frame(width: 370)
    }
}
