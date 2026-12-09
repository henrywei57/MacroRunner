import AppKit
import CoreGraphics

/// Records keyboard and mouse input with a listen-only event tap.
///
/// Input aimed at Macro Runner itself (clicking its Stop button, typing a macro
/// name) is left out, as are the app's own global shortcuts.
final class Recorder {
    /// Called on the main thread, at most a few times a second, with the running event count.
    var onCountChanged: ((Int) -> Void)?
    private(set) var isRecording = false

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var events: [MacroEvent] = []
    private var startNanos: UInt64 = 0
    private var lastMotionNanos: UInt64 = 0
    private var lastCountNanos: UInt64 = 0
    private var targetPID: pid_t?
    private var cachedWindow: WindowInfo?
    private var windowCheckedNanos: UInt64 = 0
    private var keysDown = Set<UInt16>()
    private var buttonsDown = Set<Int>()
    private var pressAnchored = false

    /// Starts recording. Returns false when macOS refuses the event tap, which
    /// means the Input Monitoring permission is missing.
    func start(targetPID: pid_t?) -> Bool {
        guard !isRecording else { return true }

        let types: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged,
            .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
            .otherMouseDown, .otherMouseUp,
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .scrollWheel,
        ]
        var mask: CGEventMask = 0
        for type in types {
            mask |= CGEventMask(1) << CGEventMask(type.rawValue)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: recorderTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.tap = tap
        self.runLoopSource = source
        self.targetPID = targetPID
        events = []
        keysDown = []
        buttonsDown = []
        pressAnchored = false
        cachedWindow = nil
        windowCheckedNanos = 0
        lastMotionNanos = 0
        lastCountNanos = 0
        startNanos = DispatchTime.now().uptimeNanoseconds
        isRecording = true
        return true
    }

    /// Stops recording and returns the cleaned-up events.
    func stop() -> [MacroEvent] {
        guard isRecording else { return [] }
        isRecording = false
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        tap = nil
        runLoopSource = nil
        let result = Recorder.sanitize(events)
        events = []
        return result
    }

    // MARK: - Event handling (main run loop)

    fileprivate func handle(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        guard isRecording else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        let time = (Double(now - startNanos) / 1_000_000_000 * 10_000).rounded() / 10_000

        switch type {
        case .keyDown, .keyUp, .flagsChanged:
            let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            if type != .flagsChanged {
                if AppHotKey.matches(keyCode: keyCode, flags: event.flags) { return }
                if keyCode == 48, event.flags.contains(.maskCommand) { return } // ⌘Tab
            }

            var recorded: MacroEvent
            switch type {
            case .keyDown:
                // Typing into Macro Runner itself is not part of the macro.
                if NSApp.isActive { return }
                keysDown.insert(keyCode)
                recorded = MacroEvent(time: time, kind: .keyDown)
                if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { recorded.isRepeat = true }
            case .keyUp:
                guard keysDown.remove(keyCode) != nil else { return }
                recorded = MacroEvent(time: time, kind: .keyUp)
            default:
                if NSApp.isActive { return }
                recorded = MacroEvent(time: time, kind: .flagsChanged)
            }
            recorded.flags = event.flags.rawValue
            recorded.keyCode = keyCode
            append(recorded, now: now)

        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
             .leftMouseDown, .rightMouseDown, .otherMouseDown,
             .leftMouseUp, .rightMouseUp, .otherMouseUp,
             .scrollWheel:
            let location = event.location
            let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            var recorded: MacroEvent

            switch type {
            case .mouseMoved:
                // Cap motion at ~120 samples a second.
                if now - lastMotionNanos < 8_000_000 { return }
                if isOverOwnWindow(location) { return }
                lastMotionNanos = now
                recorded = MacroEvent(time: time, kind: .mouseMove)
            case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
                guard buttonsDown.contains(button) else { return }
                if now - lastMotionNanos < 8_000_000 { return }
                lastMotionNanos = now
                recorded = MacroEvent(time: time, kind: .mouseDrag)
                recorded.button = button
            case .leftMouseDown, .rightMouseDown, .otherMouseDown:
                if isOverOwnWindow(location) { return }
                recorded = MacroEvent(time: time, kind: .mouseDown)
                recorded.button = button
                recorded.clickCount = Int(event.getIntegerValueField(.mouseEventClickState))
            case .leftMouseUp, .rightMouseUp, .otherMouseUp:
                guard buttonsDown.contains(button) else { return }
                recorded = MacroEvent(time: time, kind: .mouseUp)
                recorded.button = button
                recorded.clickCount = Int(event.getIntegerValueField(.mouseEventClickState))
            default: // scroll
                if isOverOwnWindow(location) { return }
                let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
                let dy = event.getIntegerValueField(
                    continuous ? .scrollWheelEventPointDeltaAxis1 : .scrollWheelEventDeltaAxis1)
                let dx = event.getIntegerValueField(
                    continuous ? .scrollWheelEventPointDeltaAxis2 : .scrollWheelEventDeltaAxis2)
                if dx == 0 && dy == 0 { return }
                recorded = MacroEvent(time: time, kind: .scroll)
                recorded.scrollX = Int(dx)
                recorded.scrollY = Int(dy)
                recorded.scrollIsPixel = continuous
            }

            recorded.flags = event.flags.rawValue
            recorded.x = Self.tenths(location.x)
            recorded.y = Self.tenths(location.y)
            // Points inside the target window are also stored relative to it, so the
            // macro still lands if the window has moved. Points outside it (menu
            // bar, Dock, other windows) stay as fixed screen positions. A whole
            // press-drag-release follows wherever the press began, measured against
            // the window as it was then, so dragging a title bar replays sensibly.
            if let window = targetWindow(now: now) {
                let anchored: Bool
                switch recorded.kind {
                case .mouseDown:
                    if buttonsDown.isEmpty { pressAnchored = window.bounds.contains(location) }
                    anchored = pressAnchored
                case .mouseDrag, .mouseUp:
                    anchored = pressAnchored
                default:
                    anchored = window.bounds.contains(location)
                }
                if anchored {
                    recorded.relX = Self.tenths(location.x - window.bounds.minX)
                    recorded.relY = Self.tenths(location.y - window.bounds.minY)
                }
            }
            if recorded.kind == .mouseDown { buttonsDown.insert(button) }
            if recorded.kind == .mouseUp { buttonsDown.remove(button) }
            append(recorded, now: now)

        default:
            return
        }
    }

    /// Rounds a coordinate to a tenth of a point to keep saved macros compact.
    private static func tenths(_ value: CGFloat) -> Double {
        (Double(value) * 10).rounded() / 10
    }

    private func append(_ event: MacroEvent, now: UInt64) {
        events.append(event)
        if now - lastCountNanos > 150_000_000 {
            lastCountNanos = now
            onCountChanged?(events.count)
        }
    }

    /// The target's main window, re-read a few times a second but never mid-drag.
    private func targetWindow(now: UInt64) -> WindowInfo? {
        guard let targetPID else { return nil }
        if buttonsDown.isEmpty, now - windowCheckedNanos > 300_000_000 {
            cachedWindow = WindowFinder.mainWindow(of: targetPID)
            windowCheckedNanos = now
        }
        return cachedWindow
    }

    /// True when the topmost window under `point` belongs to Macro Runner.
    private func isOverOwnWindow(_ point: CGPoint) -> Bool {
        guard let primary = NSScreen.screens.first else { return false }
        let cocoaPoint = NSPoint(x: point.x, y: primary.frame.height - point.y)
        let number = NSWindow.windowNumber(at: cocoaPoint, belowWindowWithWindowNumber: 0)
        return NSApp.window(withWindowNumber: number) != nil
    }

    // MARK: - Clean-up

    /// ⌘Tab switches apps. It is how people get back to Macro Runner to stop a
    /// recording, and it can never mean anything when replayed into one app.
    static func isAppSwitch(_ event: MacroEvent) -> Bool {
        (event.kind == .keyDown || event.kind == .keyUp)
            && event.keyCode == 48
            && CGEventFlags(rawValue: event.flags).contains(.maskCommand)
    }

    /// Tidies a recording: drops ⌘Tab and the modifier presses left over from
    /// leaving the app or pressing the stop shortcut, removes releases that have
    /// no matching press, and shifts the timeline so the first event plays
    /// immediately. Running it again on a tidy macro changes nothing.
    static func sanitize(_ input: [MacroEvent]) -> [MacroEvent] {
        var events = input.filter { !isAppSwitch($0) }

        while let first = events.first, first.kind == .flagsChanged {
            events.removeFirst()
        }

        // A modifier pressed at the very end, with nothing but pointer motion after
        // it, belongs to the stop shortcut or to ⌘Tab. Releases before it are real
        // and stay, so a ⌘-shortcut as the last action keeps its key-up.
        let modifiers = CGEventFlags([.maskShift, .maskControl, .maskAlternate, .maskCommand]).rawValue
        var runStart = events.count
        while runStart > 0, events[runStart - 1].kind == .flagsChanged || events[runStart - 1].kind == .mouseMove {
            runStart -= 1
        }
        var heldBefore = runStart > 0 ? events[runStart - 1].flags & modifiers : 0
        for index in runStart..<events.count where events[index].kind == .flagsChanged {
            let heldNow = events[index].flags & modifiers
            if heldNow & ~heldBefore != 0 {
                events.removeSubrange(index...)
                break
            }
            heldBefore = heldNow
        }

        var keysDown = Set<UInt16>()
        var buttonsDown = Set<Int>()
        var result: [MacroEvent] = []
        result.reserveCapacity(events.count)
        for event in events {
            switch event.kind {
            case .keyDown:
                keysDown.insert(event.keyCode ?? 0)
            case .keyUp:
                guard keysDown.remove(event.keyCode ?? 0) != nil else { continue }
            case .mouseDown:
                buttonsDown.insert(event.button ?? 0)
            case .mouseUp:
                guard buttonsDown.remove(event.button ?? 0) != nil else { continue }
            case .mouseDrag:
                guard buttonsDown.contains(event.button ?? 0) else { continue }
            default:
                break
            }
            result.append(event)
        }

        if let offset = result.first?.time, offset != 0 {
            for i in result.indices {
                result[i].time = ((result[i].time - offset) * 10_000).rounded() / 10_000
            }
        }
        return result
    }
}

private func recorderTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if let refcon {
        Unmanaged<Recorder>.fromOpaque(refcon).takeUnretainedValue().handle(type: type, event: event)
    }
    return Unmanaged.passUnretained(event)
}
