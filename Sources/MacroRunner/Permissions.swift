import AppKit
import ApplicationServices

/// The two privacy permissions the app depends on. Only the user can grant
/// them, in System Settings → Privacy & Security.
enum Permissions {
    enum Pane: String {
        case accessibility = "Privacy_Accessibility"
        case inputMonitoring = "Privacy_ListenEvent"
    }

    /// Accessibility: needed to send synthetic input to other apps.
    static var canPost: Bool {
        AXIsProcessTrusted() || CGPreflightPostEventAccess()
    }

    /// Input Monitoring: needed to record the keyboard and mouse.
    static var canListen: Bool {
        CGPreflightListenEventAccess()
    }

    /// Shows the system prompt (first time only) and opens the matching settings pane.
    static func request(_ pane: Pane) {
        switch pane {
        case .accessibility: _ = CGRequestPostEventAccess()
        case .inputMonitoring: _ = CGRequestListenEventAccess()
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane.rawValue)") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Quits and reopens the app; macOS applies Input Monitoring only at launch.
    static func relaunch() {
        let path = Bundle.main.bundlePath
        guard path.hasSuffix(".app") else {
            NSApp.terminate(nil)
            return
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.6; /usr/bin/open \"$0\"", path]
        try? task.run()
        NSApp.terminate(nil)
    }
}
