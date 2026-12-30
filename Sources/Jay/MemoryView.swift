import SwiftUI
import JayCore
import UniformTypeIdentifiers

struct MemoryView: View {
    let browser: Browser
    @State private var stats = MemoryStats()
    @State private var stars: [RecallHit] = []
    @State private var tab = 0
    @State private var site = ""
    @State private var confirm: (title: String, text: String, scope: ForgetScope)?
    @State private var working = false
    @State private var note = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("", selection: $tab) { Text("Overview").tag(0); Text("Starred").tag(1) }.pickerStyle(.segmented).labelsHidden().frame(width: 220).padding(.bottom, 22)
            if tab == 0 { overview } else { starred }
        }
        .padding(28).frame(minWidth: 560, minHeight: 450, alignment: .topLeading).background(Color.paper).foregroundStyle(Color.ink)
        .task { await refresh() }
        .onChange(of: browser.pageCount) { Task { await refresh() } }
        .alert(confirm?.title ?? "", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Forget", role: .destructive) { if let s = confirm?.scope { run(s) } }
        } message: { Text(confirm?.text ?? "") }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 5) {
                Text(stats.pages == 1 ? "1 page" : "\(stats.pages.formatted()) pages").font(.system(size: 34, weight: .semibold, design: .serif))
                Text(summary).font(.system(size: 13)).foregroundStyle(Color.quiet)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Forget").font(.system(size: 14, weight: .semibold))
                Text("Forgetting deletes the text, the index and the visits from this Mac, then rewrites the file. It cannot be undone.").font(.system(size: 12.5)).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Last Hour…") { ask("Forget the last hour?", "Every page you saw in the last hour is deleted. Stars stay as plain bookmarks.", .since(Date().addingTimeInterval(-3600))) }
                    Button("Today…") { ask("Forget today?", "Every page you saw today is deleted. Stars stay as plain bookmarks.", .since(Calendar.current.startOfDay(for: Date()))) }
                    Button("Everything…") { ask("Forget everything?", "All \(stats.pages.formatted()) pages, every star and all of Earlier are deleted.", .everything) }
                }
                HStack(spacing: 8) {
                    TextField("example.com", text: $site).textFieldStyle(.roundedBorder).frame(width: 200).onSubmit(askSite)
                    Button("Forget Site…", action: askSite).disabled(cleanSite.isEmpty)
                }
            }.disabled(working)
            VStack(alignment: .leading, spacing: 10) {
                Text("Take it with you").font(.system(size: 14, weight: .semibold))
                HStack(spacing: 8) { Button("Export as Markdown…") { export(.markdown) }; Button("Export as JSON…") { export(.json) } }
            }
            HStack(spacing: 8) { if working { ProgressView().controlSize(.small) }; Text(note).font(.system(size: 12.5)).foregroundStyle(Color.quiet) }
            Spacer(minLength: 0)
        }
    }

    private var summary: String {
        let size = ByteCountFormatter.string(fromByteCount: stats.bytes, countStyle: .file)
        guard stats.pages > 0 else { return "Read a page for a few seconds and it appears here." }
        return "\(stats.withText.formatted()) with their full text. \(size) on this Mac." + (stats.oldest.map { " The oldest is from \($0.formatted(date: .long, time: .omitted))." } ?? "")
    }

    @ViewBuilder private var starred: some View {
        if stars.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Star the pages you want to keep").font(.system(size: 15, weight: .semibold))
                Text("Press Command-D on any page. Starred pages rank higher in Recall. You can bring bookmarks from another browser with File, Import Bookmarks.").font(.system(size: 13)).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: 420, alignment: .leading)
            Spacer()
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(stars) { h in
                        HStack(spacing: 10) {
                            SiteIcon(image: browser.icon(for: h.host), host: h.host)
                            Text(h.title.isEmpty ? h.url : h.title).font(.system(size: 13)).lineLimit(1)
                            Spacer()
                            Text(h.host).font(.system(size: 12)).foregroundStyle(Color.faint).lineLimit(1)
                            IconButton(symbol: "star.fill", label: "Remove star", active: true, size: 11) { if let u = URL(string: h.url) { Task { try? await browser.store.setStar(u, title: "", on: false); await refresh(); await browser.refreshCount(); browser.eachTab { $0.updateStar() } } } }
                        }.padding(.horizontal, 8).frame(height: 32).contentShape(.rect)
                        .onTapGesture { if let u = URL(string: h.url) { browser.open([u]) } }
                    }
                }
            }
        }
    }

    private var cleanSite: String { WebAddress.displayHost(WebAddress.parse(site)) }
    private func askSite() { let s = cleanSite; if !s.isEmpty { ask("Forget \(s)?", "Every page from \(s) and the sites under it is deleted, stars included.", .site(s)) } }
    private func ask(_ t: String, _ m: String, _ s: ForgetScope) { confirm = (t, m, s) }
    private func run(_ s: ForgetScope) { working = true; note = ""; Task { let n = await browser.forget(s); await refresh(); working = false; site = ""; note = n == 1 ? "1 page forgotten." : "\(n.formatted()) pages forgotten." } }
    private func refresh() async { stats = (try? await browser.store.stats()) ?? stats; stars = (try? await browser.store.recall.starred()) ?? [] }

    private func export(_ f: MemoryStore.ExportFormat) {
        let p = NSSavePanel()
        p.nameFieldStringValue = "Jay memory." + (f == .json ? "json" : "md")
        p.message = "The file is not encrypted. Anyone who can open it can read what you have read."
        guard p.runModal() == .OK, let u = p.url else { return }
        working = true
        Task { do { try await browser.store.export(f, to: u); note = "Exported to \(u.lastPathComponent)." } catch { note = "The export failed. \(error.localizedDescription)" }; working = false }
    }
}
