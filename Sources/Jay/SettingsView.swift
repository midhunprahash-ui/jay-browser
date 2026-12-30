import SwiftUI
import JayCore

struct SettingsView: View {
    @Bindable var browser: Browser
    @State private var tab = 0
    var body: some View {
        TabView(selection: $tab) {
            general.tabItem { Label("General", systemImage: "gearshape") }.tag(0)
            memory.tabItem { Label("Memory", systemImage: "text.magnifyingglass") }.tag(1)
            blocking.tabItem { Label("Blocking", systemImage: "hand.raised") }.tag(2)
            sites.tabItem { Label("Sites", systemImage: "globe") }.tag(3)
        }.frame(width: 560, height: 470)
    }

    private func small(_ s: String) -> some View { Text(s).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }

    private var general: some View {
        Form {
            Section {
                Picker("Search with", selection: $browser.settings.searchEngine) { ForEach(SearchEngine.allCases, id: \.self) { Text($0.name).tag($0) } }
                Toggle(isOn: $browser.settings.suggestions) { Text("Show search suggestions"); small("Sends what you type to \(browser.settings.searchEngine.name) as you type it.") }
            }
            Section {
                Picker("Appearance", selection: $browser.settings.appearance) { Text("Same as the system").tag(Appearance.system); Text("Light").tag(Appearance.light); Text("Dark").tag(Appearance.dark) }
                Picker("Move idle tabs to Earlier after", selection: $browser.settings.drift) { ForEach(DriftAfter.allCases, id: \.self) { Text($0.label).tag($0) } }
                Toggle("Reopen tabs when Jay starts", isOn: $browser.settings.restoreSession)
            }
            Section { LabeledContent("Default browser") { Button("Make Jay the Default…") { makeDefaultBrowser() } } }
        }.formStyle(.grouped)
    }

    private var memory: some View {
        Form {
            Section { Toggle(isOn: $browser.settings.memoryEnabled) { Text("Remember the pages I read"); small("The text stays on this Mac. Private windows, forms and pages with password or card fields are never saved.") } }
            Section("Never remember these sites") { SiteList(sites: $browser.settings.excludedSites, empty: "Sites you add here are never saved.") }
            Section("Bank, health, mail and password sites") { SiteList(sites: $browser.settings.sensitiveSites, empty: "The list is empty. Jay still skips pages with password or card fields.") ; Button("Restore the Original List") { browser.settings.sensitiveSites = MemoryPolicy.defaultSensitiveSites } }
        }.formStyle(.grouped)
    }

    private var blocking: some View {
        Form {
            Section {
                Toggle("Block ads and trackers", isOn: $browser.settings.blocking)
                Toggle(isOn: $browser.settings.filterUpdates) { Text("Keep the filter lists up to date"); small("Downloads EasyList and EasyPrivacy from easylist.to every five days. Nothing about you is sent.") }
                LabeledContent("Filter lists") {
                    HStack { Text(browser.blocker.updatedAt.map { "\(browser.blocker.ruleCount.formatted()) rules, \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Built-in list only").foregroundStyle(.secondary)
                        if browser.blocker.updating { ProgressView().controlSize(.small) } else { Button("Update Now") { Task { await browser.blocker.update() } } } }
                }
                if let p = browser.blocker.problem { small(p) }
            }
            Section { Toggle(isOn: $browser.settings.httpsUpgrade) { Text("Prefer secure connections"); small("Tries https first and falls back only when a site does not offer it.") } }
            Section("Blocking is off on these sites") { SiteList(sites: $browser.settings.unblockedSites, empty: "None. Turn blocking off for a site from the dot in the address bar.") }
        }.formStyle(.grouped)
    }

    private var sites: some View {
        Form {
            Section("Camera and microphone") {
                if browser.settings.permissions.isEmpty { small("Sites ask before they can use your camera or microphone. What you decide shows up here.") }
                ForEach(browser.settings.permissions.keys.sorted(), id: \.self) { k in
                    HStack { Text(k.replacingOccurrences(of: " both", with: " camera and microphone")); Spacer(); Text(browser.settings.permissions[k] == .allow ? "Allowed" : "Denied").foregroundStyle(.secondary); Button("Ask Again") { browser.settings.permissions[k] = nil } }
                }
            }
            Section("Page zoom") {
                if browser.settings.zoom.isEmpty { small("Sites you zoom keep their size and are listed here.") }
                ForEach(browser.settings.zoom.keys.sorted(), id: \.self) { k in HStack { Text(k); Spacer(); Text((browser.settings.zoom[k] ?? 1).formatted(.percent.precision(.fractionLength(0)))).foregroundStyle(.secondary); Button("Reset") { browser.settings.zoom[k] = nil } } }
            }
        }.formStyle(.grouped)
    }
}

private struct SiteList: View {
    @Binding var sites: [String]
    let empty: String
    @State private var new = ""
    var body: some View {
        HStack { TextField("Add a site", text: $new, prompt: Text("example.com")).onSubmit(add); Button("Add", action: add).disabled(host.isEmpty) }
        if sites.isEmpty { Text(empty).font(.system(size: 11.5)).foregroundStyle(.secondary) }
        ForEach(sites.sorted(), id: \.self) { s in HStack { Text(s); Spacer(); Button { sites.removeAll { $0 == s } } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Remove \(s)") } }
    }
    private var host: String { WebAddress.displayHost(WebAddress.parse(new)) }
    private func add() { let h = host; if !h.isEmpty, !sites.contains(h) { sites.append(h) }; new = "" }
}
