import AppKit

signal(SIGPIPE, SIG_IGN)
MainActor.assumeIsolated {
    if let i = CommandLine.arguments.firstIndex(of: "--write-icon"), CommandLine.arguments.count > i + 1 {
        do { try Bird.writeIconset(URL(filePath: CommandLine.arguments[i + 1])); exit(0) } catch { print(error); exit(1) }
    }
    if let i = CommandLine.arguments.firstIndex(of: Blocker.helperOption), CommandLine.arguments.count > i + 1 { Blocker.helper(URL(filePath: CommandLine.arguments[i + 1])) }
    // A test option this build does not know must not open an ordinary window and wait.
    if Home.isTest, Harness.requested == nil, let odd = CommandLine.arguments.dropFirst().first(where: { $0.hasPrefix("--") }) { print("unknown option \(odd)"); exit(2) }
    let app = NSApplication.shared, delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
}
