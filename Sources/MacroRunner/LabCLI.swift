#if LAB
import AppKit

/// Test driver, compiled only with `-DLAB` and never part of the app bundle:
///
///   MacroRunner --play macro.json --pid 1234 [--mode foreground] [--repeat 2] [--delay 0.5]
///
/// Plays a macro file into a process using the real playback engine, so the
/// engine can be exercised from a terminal against a test window.
enum LabCLI {
    static func value(_ name: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: name), args.indices.contains(i + 1) else { return nil }
        return args[i + 1]
    }

    /// `--describe macro.json`: what would actually be sent when this macro plays.
    static func describe(_ path: String) -> Never {
        guard let data = FileManager.default.contents(atPath: path), let macro = try? MacroStore.decode(data) else {
            print("can't read \(path)"); exit(2)
        }
        let events = Player.playable(macro.events, includeMouseMoves: true)
        print("\(macro.name) -> \(macro.targetAppName ?? "?"): \(macro.events.count) recorded, \(events.count) played")
        for event in events where event.kind != .mouseMove {
            print(String(format: "  %6.2f  %@  %@", event.time, event.title, event.details))
        }
        exit(0)
    }

    static func run() -> Never {
        if let path = value("--describe") { describe(path) }
        guard let path = value("--play"), let pidText = value("--pid"), let pid = pid_t(pidText),
              let data = FileManager.default.contents(atPath: path),
              let macro = try? MacroStore.decode(data),
              let target = NSRunningApplication(processIdentifier: pid)
        else {
            print("usage: --play <macro.json> --pid <pid> [--mode background|foreground] [--repeat n] [--delay s]")
            exit(2)
        }
        var options = PlaybackOptions()
        options.mode = value("--mode") == "foreground" ? .foreground : .background
        options.repeatCount = value("--repeat").flatMap { Int($0) } ?? 1
        options.loopDelay = value("--delay").flatMap { Double($0) } ?? 0.5

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let player = Player()
        let observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { note in
            if let activated = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                print("frontmost -> \(activated.localizedName ?? "?") (\(activated.processIdentifier))")
                player.applicationActivated(pid: activated.processIdentifier)
            }
        }
        _ = observer
        print("accessibility trusted: \(AXIsProcessTrusted())")
        player.play(macro: macro, app: target, options: options, progress: { _, _ in }) { outcome in
            print("outcome: \(outcome)")
            exit(0)
        }
        app.run()
        exit(0)
    }
}
#endif
