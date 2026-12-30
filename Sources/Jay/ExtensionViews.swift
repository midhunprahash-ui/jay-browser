import SwiftUI
import UniformTypeIdentifiers
import JayCore

/// Gives AppKit a view to hang an extension's popup from.
private struct Anchor: NSViewRepresentable {
    let id: UUID, model: WindowModel
    func makeNSView(context: Context) -> NSView { let v = NSView(); model.anchors[id] = WeakView(v); return v }
    func updateNSView(_ v: NSView, context: Context) { model.anchors[id] = WeakView(v) }
}
final class WeakView { weak var view: NSView?; init(_ v: NSView) { view = v } }

@available(macOS 15.4, *)
struct ExtensionButtons: View {
    let model: WindowModel, extensions: Extensions
    private let room = 4

    var body: some View {
        let _ = extensions.changes
        let all = extensions.running.filter(extensions.hasButton)
        ForEach(all.prefix(room)) { ExtensionButton(entry: $0, model: model, extensions: extensions) }
        if all.count > room {
            Menu { ForEach(all.dropFirst(room)) { e in Button(e.name) { extensions.press(e, model.selected) } } } label: { Image(systemName: "chevron.down").font(.system(size: 11, weight: .medium)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24, height: 28).foregroundStyle(Color.quiet).help("More extensions").accessibilityLabel("More extensions")
        }
    }
}

@available(macOS 15.4, *)
private struct ExtensionButton: View {
    let entry: Extensions.Entry, model: WindowModel, extensions: Extensions
    @State private var over = false

    var body: some View {
        let _ = extensions.changes
        let a = extensions.action(entry, model.selected), name = a.flatMap { $0.label.isEmpty ? nil : $0.label } ?? entry.name
        Button { extensions.press(entry, model.selected) } label: {
            Group {
                if let i = a?.icon(for: CGSize(width: 18, height: 18)) { Image(nsImage: i).resizable().aspectRatio(contentMode: .fit).frame(width: 18, height: 18) }
                else { Image(systemName: "puzzlepiece.extension").font(.system(size: 13, weight: .medium)).foregroundStyle(Color.quiet) }
            }
            .opacity(a?.isEnabled == false ? 0.4 : 1).frame(width: 28, height: 28)
            .background(over ? Color.hover : .clear, in: .rect(cornerRadius: 7)).contentShape(.rect)
            .overlay(alignment: .bottomTrailing) {
                if let b = a?.badgeText, !b.isEmpty { Text(b.prefix(4)).font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.paper).padding(.horizontal, 3).frame(minWidth: 13, minHeight: 12).background(Color.ink, in: .rect(cornerRadius: 4)).allowsHitTesting(false) }
            }
        }
        .buttonStyle(.plain).onHover { over = $0 }.help(name).disabled(a?.isEnabled == false)
        .accessibilityLabel(name + (a.map { $0.badgeText.isEmpty ? "" : ", \($0.badgeText)" } ?? ""))
        .background(Anchor(id: entry.id, model: model))
        .contextMenu {
            if extensions.hasOptions(entry) { Button("Options") { extensions.openOptions(entry) } }
            Button("Turn Off") { Task { await extensions.set(entry.id, on: false) } }
        }
    }
}

@available(macOS 15.4, *)
struct ExtensionSettings: View {
    let extensions: Extensions
    @State private var problem: String?
    @State private var busy = false
    @State private var removing: Extensions.Entry?

    var body: some View {
        Form {
            Section {
                HStack {
                    Text("Choose a folder, a .zip or a .crx file you have downloaded.").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Button("Add Extension…", action: pick).disabled(busy)
                }
                if let problem { Text(problem).font(.system(size: 11.5)).foregroundStyle(Color(nsColor: Theme.dynamic(0xA8341F, 0xFF9C88))) }
            }
            Section {
                if extensions.entries.isEmpty { Text("No extensions yet. Many made for Chrome or Safari work, some only in part.").font(.system(size: 11.5)).foregroundStyle(.secondary) }
                ForEach(extensions.entries) { e in row(e) }
            } footer: { Text("Extensions never run in private windows and cannot see what Jay remembers.").font(.system(size: 11.5)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
        }.formStyle(.grouped)
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, presenting: removing) { e in
            Button("Remove", role: .destructive) { Task { await extensions.remove(e.id) } }
        } message: { _ in Text("Its settings and anything it stored are deleted too.") }
    }

    private func row(_ e: Extensions.Entry) -> some View {
        let _ = extensions.changes
        return HStack(alignment: .top, spacing: 10) {
            Group {
                if let i = extensions.contexts[e.id]?.webExtension.icon(for: CGSize(width: 32, height: 32)) { Image(nsImage: i).resizable().aspectRatio(contentMode: .fit) }
                else { Image(systemName: "puzzlepiece.extension").font(.system(size: 20)).foregroundStyle(.secondary) }
            }.frame(width: 32, height: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(e.name) \(Text(e.version).foregroundStyle(.secondary))")
                ForEach(ExtensionPackage.words(permissions: e.permissions, sites: e.sites), id: \.self) { Text($0).font(.system(size: 11.5)).foregroundStyle(.secondary) }
                if let p = extensions.problems[e.id] { Text(p).font(.system(size: 11.5)).foregroundStyle(Color(nsColor: Theme.dynamic(0xA8341F, 0xFF9C88))).lineLimit(4) }
                HStack(spacing: 12) {
                    if extensions.hasOptions(e) { Button("Options") { extensions.openOptions(e) } }
                    Button("Remove…") { removing = e }
                }.buttonStyle(.link).font(.system(size: 11.5)).padding(.top, 2)
            }.fixedSize(horizontal: false, vertical: true)
            Spacer()
            Toggle("On", isOn: Binding { e.on } set: { on in Task { await extensions.set(e.id, on: on) } }).labelsHidden().toggleStyle(.switch).controlSize(.small).accessibilityLabel("\(e.name) on")
        }.padding(.vertical, 2)
    }

    private func pick() {
        let o = NSOpenPanel()
        o.canChooseDirectories = true
        o.allowedContentTypes = [.zip, .folder] + [UTType(filenameExtension: "crx")].compactMap { $0 }
        o.message = "Choose an extension: its folder, or a .zip or .crx file."
        guard o.runModal() == .OK, let u = o.url else { return }
        busy = true; problem = nil
        Task {
            do { try await extensions.add(u, over: NSApp.keyWindow) } catch { problem = "That extension could not be added. \(error.localizedDescription)" }
            busy = false
        }
    }
}
