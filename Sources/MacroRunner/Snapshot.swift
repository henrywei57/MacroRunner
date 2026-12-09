import AppKit
import SwiftUI

/// Developer aid: `MacroRunner --snapshot <file.png>` draws the main window,
/// filled with a sample macro, into a PNG. The app renders itself off screen,
/// so this needs no screen-capture permission and saves nothing to the library.
enum Snapshot {
    static func run(to path: String) -> Bool {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let state = AppState.shared
        let shift = CGEventFlags.maskShift.rawValue
        var click = MacroEvent(time: 0.42, kind: .mouseDown, button: 0, clickCount: 1, x: 640, y: 420)
        click.relX = 240
        click.relY = 180
        var release = click
        release.id = UUID()
        release.kind = .mouseUp
        release.time = 0.51
        var move = MacroEvent(time: 0.2, kind: .mouseMove, x: 600, y: 400)
        move.relX = 200
        move.relY = 160
        var scroll = MacroEvent(time: 1.9, kind: .scroll, x: 640, y: 420)
        scroll.scrollY = -4
        scroll.scrollX = 0
        let sample = Macro(
            name: "Sample macro", targetBundleID: "com.apple.TextEdit", targetAppName: "TextEdit",
            events: [
                move, click, release,
                MacroEvent(time: 0.9, kind: .flagsChanged, flags: shift, keyCode: 56),
                MacroEvent(time: 1.0, kind: .keyDown, flags: shift, keyCode: 4),
                MacroEvent(time: 1.08, kind: .keyUp, flags: shift, keyCode: 4),
                MacroEvent(time: 1.15, kind: .flagsChanged, keyCode: 56),
                MacroEvent(time: 1.3, kind: .keyDown, keyCode: 34),
                MacroEvent(time: 1.37, kind: .keyUp, keyCode: 34),
                scroll,
            ]
        )
        state.macros = [sample]
        state.selection = sample.id
        if CommandLine.arguments.contains("--without-permissions") {
            state.showPermissionsMissingForSnapshot()
        }

        let size = NSSize(width: 1100, height: 700)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -30_000, y: -30_000), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        let host = NSHostingView(
            rootView: ContentView()
                .environmentObject(state)
                .frame(width: size.width, height: size.height)
                // A real window supplies this backdrop; an off-screen view has to draw it.
                .background(Color(nsColor: .windowBackgroundColor))
        )
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.orderFrontRegardless()

        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        host.layoutSubtreeIfNeeded()

        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        do {
            try png.write(to: URL(fileURLWithPath: path))
            return true
        } catch {
            return false
        }
    }
}
