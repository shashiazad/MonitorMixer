import AppKit

let arguments = Array(CommandLine.arguments.dropFirst())
if !arguments.isEmpty {
    exit(CLI.run(arguments))
} else {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
