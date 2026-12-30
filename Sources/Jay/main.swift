import AppKit

signal(SIGPIPE, SIG_IGN)
MainActor.assumeIsolated {
    if let i = CommandLine.arguments.firstIndex(of: "--write-icon"), CommandLine.arguments.count > i + 1 {
        do { try Bird.writeIconset(URL(filePath: CommandLine.arguments[i + 1])); exit(0) } catch { print(error); exit(1) }
    }
    let app = NSApplication.shared, delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
}
