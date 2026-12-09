import AppKit
import SwiftUI

@main
enum Main {
    static func main() {
        // `MacroRunner --self-test` checks the non-UI logic and exits.
        if CommandLine.arguments.contains("--self-test") {
            exit(SelfTest.run() ? 0 : 1)
        }
        #if LAB
        if CommandLine.arguments.contains("--play") || CommandLine.arguments.contains("--describe") { LabCLI.run() }
        #endif
        // `MacroRunner --snapshot out.png` renders the window to an image and exits.
        if let flag = CommandLine.arguments.firstIndex(of: "--snapshot"),
           CommandLine.arguments.indices.contains(flag + 1) {
            exit(Snapshot.run(to: CommandLine.arguments[flag + 1]) ? 0 : 1)
        }
        MacroRunnerApp.main()
    }
}

struct MacroRunnerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var state = AppState.shared

    var body: some Scene {
        Window("Macro Runner", id: "main") {
            ContentView()
                .environmentObject(state)
                .frame(minWidth: 940, minHeight: 580)
        }
        .defaultSize(width: 1100, height: 700)
        .commands {
            CommandMenu("Macro") {
                Button(state.isRecording ? "Stop Recording  (⌃⌥R)" : "Record  (⌃⌥R)") {
                    state.toggleRecording()
                }
                .disabled(state.isPlaying)
                Button(state.isPlaying ? "Stop  (⌃⌥P)" : "Play  (⌃⌥P)") {
                    state.togglePlayback()
                }
                .disabled(state.isRecording)
                Divider()
                Button("Import…") { state.importMacro() }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppState.shared.registerHotKeys()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppState.shared.shutdown()
    }
}
