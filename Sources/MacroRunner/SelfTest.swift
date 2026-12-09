import CoreGraphics
import Foundation

/// Checks for the logic that needs neither a window nor privacy permissions:
/// recording clean-up, saving and loading, and how playback events are built.
enum SelfTest {
    static func run() -> Bool {
        var failures = 0
        func check(_ condition: Bool, _ name: String) {
            print("\(condition ? "PASS" : "FAIL")  \(name)")
            if !condition { failures += 1 }
        }

        let shift = CGEventFlags.maskShift.rawValue
        let controlOption = CGEventFlags.maskControl.rawValue | CGEventFlags.maskAlternate.rawValue

        // Recording clean-up
        let raw: [MacroEvent] = [
            MacroEvent(time: 0.50, kind: .flagsChanged, flags: 0, keyCode: 59),           // start-shortcut release
            MacroEvent(time: 0.60, kind: .keyUp, keyCode: 15),                            // orphan release
            MacroEvent(time: 1.00, kind: .keyDown, flags: shift, keyCode: 0),
            MacroEvent(time: 1.10, kind: .keyUp, flags: shift, keyCode: 0),
            MacroEvent(time: 1.20, kind: .mouseUp, button: 0, x: 5, y: 5),                // orphan release
            MacroEvent(time: 1.30, kind: .mouseDrag, button: 0, x: 6, y: 6),              // drag with no press
            MacroEvent(time: 1.50, kind: .mouseDown, button: 0, clickCount: 1, x: 10, y: 10),
            MacroEvent(time: 1.60, kind: .mouseUp, button: 0, clickCount: 1, x: 10, y: 10),
            MacroEvent(time: 1.70, kind: .mouseMove, x: 11, y: 11),
            MacroEvent(time: 1.80, kind: .flagsChanged, flags: CGEventFlags.maskControl.rawValue, keyCode: 59),
            MacroEvent(time: 1.85, kind: .mouseMove, x: 12, y: 12),
            MacroEvent(time: 1.90, kind: .flagsChanged, flags: controlOption, keyCode: 58), // stop shortcut
        ]
        let clean = Recorder.sanitize(raw)
        check(clean.map(\.kind) == [.keyDown, .keyUp, .mouseDown, .mouseUp, .mouseMove],
              "clean-up drops shortcut modifiers and unmatched releases")
        check(clean.first?.time == 0, "clean-up starts the timeline at zero")
        check(abs((clean.last?.time ?? 0) - 0.7) < 0.0001, "clean-up keeps relative timing")
        check(Recorder.sanitize([]).isEmpty, "clean-up handles an empty recording")
        check(Recorder.sanitize(clean).map(\.time) == clean.map(\.time), "clean-up leaves a tidy macro unchanged")

        // Ending on a shortcut, then pressing the stop shortcut: the shortcut's own release must survive.
        let command = CGEventFlags.maskCommand.rawValue
        let endsOnShortcut = Recorder.sanitize([
            MacroEvent(time: 0.0, kind: .keyDown, keyCode: 0),
            MacroEvent(time: 0.1, kind: .keyUp, keyCode: 0),
            MacroEvent(time: 1.0, kind: .flagsChanged, flags: command, keyCode: 55),
            MacroEvent(time: 1.1, kind: .keyDown, flags: command, keyCode: 17),
            MacroEvent(time: 1.2, kind: .keyUp, flags: command, keyCode: 17),
            MacroEvent(time: 1.3, kind: .flagsChanged, flags: 0, keyCode: 55),
            MacroEvent(time: 1.8, kind: .flagsChanged, flags: CGEventFlags.maskControl.rawValue, keyCode: 59),
            MacroEvent(time: 1.9, kind: .flagsChanged, flags: controlOption, keyCode: 58),
        ])
        check(endsOnShortcut.map(\.kind) == [.keyDown, .keyUp, .flagsChanged, .keyDown, .keyUp, .flagsChanged]
                && endsOnShortcut.last?.flags == 0,
              "clean-up keeps a final shortcut's release and drops the stop shortcut")

        // Switching back with ⌘Tab to stop the recording.
        let leftWithCommandTab = Recorder.sanitize([
            MacroEvent(time: 0.0, kind: .mouseDown, button: 0, clickCount: 1, x: 5, y: 5),
            MacroEvent(time: 0.1, kind: .mouseUp, button: 0, clickCount: 1, x: 5, y: 5),
            MacroEvent(time: 0.5, kind: .flagsChanged, flags: command, keyCode: 55),
            MacroEvent(time: 0.6, kind: .keyDown, flags: command, keyCode: 48),
            MacroEvent(time: 0.7, kind: .keyUp, flags: command, keyCode: 48),
        ])
        check(leftWithCommandTab.map(\.kind) == [.mouseDown, .mouseUp], "clean-up removes a trailing ⌘Tab")

        // Shortcut matching
        check(AppHotKey.matches(keyCode: 15, flags: CGEventFlags(rawValue: controlOption)), "⌃⌥R is recognised as a shortcut")
        check(!AppHotKey.matches(keyCode: 15, flags: .maskCommand), "⌘R is not treated as a shortcut")

        // Saving and loading
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacroRunnerSelfTest-\(UUID().uuidString)", isDirectory: true)
        let store = MacroStore(directory: directory)
        var relative = MacroEvent(time: 0.25, kind: .mouseDown, button: 1, clickCount: 2, x: 400, y: 300)
        relative.relX = 40
        relative.relY = 30
        let macro = Macro(name: "Round trip", targetBundleID: "com.example.app", targetAppName: "Example",
                          events: clean + [relative])
        check(store.save(macro), "macro saves to disk")
        let loaded = store.loadAll()
        check(loaded.count == 1 && loaded.first?.id == macro.id && loaded.first?.name == "Round trip",
              "macro loads back with the same identity")
        check(loaded.first?.events.count == macro.events.count
                && loaded.first?.events.last?.relX == 40
                && loaded.first?.events.last?.clickCount == 2
                && loaded.first?.events.first?.flags == shift,
              "events survive a save and load")
        try? FileManager.default.removeItem(at: directory)

        // Positioning
        let window = WindowInfo(id: 7, bounds: CGRect(x: 100, y: 50, width: 800, height: 600), layer: 0)
        check(Player.position(for: relative, window: window, relative: true) == CGPoint(x: 140, y: 80),
              "mouse positions follow the target window")
        check(Player.position(for: relative, window: window, relative: false) == CGPoint(x: 400, y: 300),
              "mouse positions can stay at their screen location")
        check(Player.position(for: relative, window: nil, relative: true) == CGPoint(x: 400, y: 300),
              "mouse positions fall back to the screen when no window is found")

        // Event construction
        let source = CGEventSource(stateID: .privateState)
        let origin = CGPoint.zero

        let key = Player.makeEvent(MacroEvent(time: 0, kind: .keyDown, flags: shift, keyCode: 0),
                                   source: source, position: origin, previous: origin)
        check(key?.type == .keyDown
                && key?.getIntegerValueField(.keyboardEventKeycode) == 0
                && key?.flags.contains(.maskShift) == true,
              "key press carries its key code and modifiers")

        let modifier = Player.makeEvent(MacroEvent(time: 0, kind: .flagsChanged, flags: shift, keyCode: 56),
                                        source: source, position: origin, previous: origin)
        check(modifier?.type == .flagsChanged && modifier?.flags.contains(.maskShift) == true,
              "modifier change is built as a flags-changed event")

        let point = CGPoint(x: 140, y: 80)
        let click = Player.makeEvent(relative, source: source, position: point, previous: origin)
        check(click?.getDoubleValueField(.mouseEventPressure) == 1, "a press reports full pressure")
        check(click?.type == .rightMouseDown
                && click?.location == point
                && click?.getIntegerValueField(.mouseEventClickState) == 2
                && click?.getIntegerValueField(.mouseEventButtonNumber) == 1,
              "right double-click keeps its button, count and position")

        let drag = Player.makeEvent(MacroEvent(time: 0, kind: .mouseDrag, button: 0),
                                    source: source, position: CGPoint(x: 30, y: 20), previous: CGPoint(x: 10, y: 5))
        check(drag?.type == .leftMouseDragged
                && drag?.getIntegerValueField(.mouseEventDeltaX) == 20
                && drag?.getIntegerValueField(.mouseEventDeltaY) == 15,
              "drag carries its movement deltas")

        var scrollEvent = MacroEvent(time: 0, kind: .scroll)
        scrollEvent.scrollY = -3
        scrollEvent.scrollX = 1
        let scroll = Player.makeEvent(scrollEvent, source: source, position: point, previous: origin)
        check(scroll?.type == .scrollWheel
                && scroll?.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -3
                && scroll?.getIntegerValueField(.scrollWheelEventDeltaAxis2) == 1,
              "scroll keeps its direction and amount")

        // Background addressing
        if let addressed = Player.makeEvent(relative, source: source, position: point, previous: origin) {
            BackgroundInput.address(addressed, to: window, pid: 4242, at: point)
            check(addressed.getIntegerValueField(.mouseEventWindowUnderMousePointer) == 7
                    && addressed.getIntegerValueField(CGEventField(rawValue: 51)!) == 7
                    && addressed.getIntegerValueField(.eventTargetUnixProcessID) == 4242,
                  "background clicks are stamped with their window and process")
        }

        print(failures == 0 ? "\nAll checks passed." : "\n\(failures) check(s) failed.")
        return failures == 0
    }
}
