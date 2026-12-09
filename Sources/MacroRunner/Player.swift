import AppKit
import ApplicationServices
import CoreGraphics

/// Replays a macro into one specific app.
///
/// Background mode posts every event straight to the target process, so the app
/// does not need to be frontmost and the real pointer and keyboard focus are
/// left alone (see `BackgroundInput` for what makes the app accept it).
///
/// Foreground mode brings the target to the front and posts real system input,
/// which every app accepts, then hands the screen back to the app that was in
/// front before.
final class Player {
    enum Outcome {
        case finished(loops: Int)
        case stopped(loops: Int, reason: String?)
        case failed(String)
    }

    private let stateLock = NSLock()
    private var cancelled = false
    private var playing = false
    private var stopReason: String?
    /// The app that must stay frontmost while a foreground run is posting input.
    private var guardedPID: pid_t?
    /// Background runs: the target, who was frontmost last, and whether the
    /// target has since been in front for real and lost it again. Losing the
    /// front makes the app inactive, which undoes our background activation.
    private var watchedPID: pid_t?
    private var lastFrontPID: pid_t?
    private var targetLostFront = false

    var isPlaying: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return playing
    }

    private var isCancelled: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return cancelled
    }

    func stop() {
        stateLock.lock()
        cancelled = true
        stateLock.unlock()
    }

    /// Tell the player, on the main thread, whenever an app becomes frontmost.
    ///
    /// In foreground mode input goes to whichever app is in front, so playback
    /// stops the moment that is no longer the target.
    ///
    /// In background mode the target is meant to stay behind. Some commands make
    /// an app pull itself forward (a new tab in a browser, a new window); when
    /// that happens and the user didn't switch to it themselves, the app they
    /// were in gets the front back.
    func applicationActivated(pid: pid_t) {
        var handBackTo: pid_t?
        stateLock.lock()
        if let guardedPID, guardedPID != pid, !cancelled {
            cancelled = true
            stopReason = "Stopped because the target app lost focus"
        }
        if let watchedPID {
            if pid == watchedPID {
                if let previous = lastFrontPID, previous != watchedPID, !cancelled, !Self.userJustSwitchedApps() {
                    handBackTo = previous
                }
            } else if lastFrontPID == watchedPID {
                targetLostFront = true
            }
        }
        lastFrontPID = pid
        stateLock.unlock()

        if let handBackTo, let previous = NSRunningApplication(processIdentifier: handBackTo), !previous.isTerminated {
            previous.activate(options: [])
        }
    }

    /// Whether the user's own hands plausibly caused an app switch just now: a
    /// real click (a window, the Dock, a link) or a real modifier key (⌘Tab).
    /// Ordinary typing is deliberately not counted, so someone typing in another
    /// app while a macro runs still gets their focus back.
    private static func userJustSwitchedApps() -> Bool {
        let types: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .flagsChanged]
        return types.contains { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) < 0.7 }
    }

    private func watch(_ pid: pid_t, frontmost: pid_t?) {
        stateLock.lock()
        watchedPID = pid
        lastFrontPID = frontmost
        targetLostFront = false
        stateLock.unlock()
    }

    private func takeTargetLostFront() -> Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        let lost = targetLostFront
        targetLostFront = false
        return lost
    }

    private func setGuard(_ pid: pid_t?) {
        stateLock.lock()
        guardedPID = pid
        stateLock.unlock()
    }

    /// Starts playback on a background thread. `progress` (run number, fraction
    /// of the current run) and `completion` are both called on that thread.
    func play(
        macro: Macro,
        app: NSRunningApplication,
        options: PlaybackOptions,
        progress: @escaping (Int, Double) -> Void,
        completion: @escaping (Outcome) -> Void
    ) {
        stateLock.lock()
        if playing {
            stateLock.unlock()
            return
        }
        playing = true
        cancelled = false
        stopReason = nil
        guardedPID = nil
        watchedPID = nil
        stateLock.unlock()

        let thread = Thread { [self] in
            let outcome = run(macro: macro, app: app, options: options, progress: progress)
            stateLock.lock()
            playing = false
            guardedPID = nil
            watchedPID = nil
            stateLock.unlock()
            completion(outcome)
        }
        thread.name = "MacroRunner.Player"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    // MARK: - Playback loop

    private func run(
        macro: Macro, app: NSRunningApplication, options: PlaybackOptions,
        progress: (Int, Double) -> Void
    ) -> Outcome {
        let pid = app.processIdentifier
        let appName = app.localizedName ?? "the target app"
        let background = options.mode == .background
        let events = Self.playable(macro.events, includeMouseMoves: options.includeMouseMoves)
        guard !events.isEmpty else { return .failed("This macro has no events to play.") }

        // A private source keeps synthetic modifier state apart from the keys the
        // user is really holding while they work in another app.
        guard let source = CGEventSource(stateID: background ? .privateState : .hidSystemState) else {
            return .failed("Couldn't create an input event source.")
        }
        if background { source.localEventsSuppressionInterval = 0 }

        let speed = max(options.speed, 0.01)
        let totalRuns = max(options.repeatCount, 1)
        var held = HeldInputs()
        var completedRuns = 0
        var outcome: Outcome?
        var lastProgress: UInt64 = 0

        // What the current run has borrowed and must give back.
        var activatedWindow: WindowInfo?            // background: window we told the app it is active with
        var unhidTarget = false                     // background: the app was hidden and we showed it
        var restoredWindows: [AXUIElement] = []     // background: minimized windows we brought out
        var holdsFront = false                      // foreground: target is in front because of us
        var previousApp: NSRunningApplication?      // foreground: who to hand the screen back to
        var previousCursor: CGPoint?

        func stopped() -> Outcome {
            stateLock.lock(); defer { stateLock.unlock() }
            return .stopped(loops: completedRuns, reason: stopReason)
        }

        /// Lets go of anything still pressed, so a key, button or modifier can
        /// never be left stuck in the target app.
        func releaseHeld() {
            var releases: [MacroEvent] = []
            for key in held.keys {
                releases.append(MacroEvent(time: 0, kind: .keyUp, keyCode: key))
            }
            for button in held.buttons {
                releases.append(MacroEvent(time: 0, kind: .mouseUp, button: button, clickCount: 1))
            }
            if held.modifiersActive {
                releases.append(MacroEvent(time: 0, kind: .flagsChanged, keyCode: held.modifierKey ?? 56))
            }
            for release in releases {
                guard let cgEvent = Self.makeEvent(release, source: source, position: held.position, previous: held.position)
                else { continue }
                if background, release.kind == .mouseUp, let window = held.pressWindow ?? activatedWindow {
                    BackgroundInput.address(cgEvent, to: window, pid: pid, at: held.position)
                }
                Self.post(cgEvent, to: pid, background: background)
            }
            held = HeldInputs(position: held.position)
        }

        /// Makes the target behave as the active app, with `window` as its key
        /// window, while the app the user is in stays frontmost.
        func activateInBackground(_ window: WindowInfo) {
            BackgroundInput.setActive(true, pid: pid, window: window)
            usleep(80_000)
            BackgroundInput.focusWindow(window, pid: pid, source: source)
            usleep(80_000)
            activatedWindow = window
        }

        /// Returns the target app, and the screen, to how they were before the run.
        func giveBack() {
            if let window = activatedWindow {
                if !Self.isFrontmost(pid) { BackgroundInput.setActive(false, pid: pid, window: window) }
                activatedWindow = nil
            }
            if holdsFront {
                setGuard(nil)
                holdsFront = false
                if let previousApp, !previousApp.isTerminated {
                    DispatchQueue.main.sync { _ = previousApp.activate(options: []) }
                    if let previousCursor { CGWarpMouseCursorPosition(previousCursor) }
                }
                previousApp = nil
                previousCursor = nil
            }
        }

        playback: while options.loopForever || completedRuns < totalRuns {
            if app.isTerminated {
                outcome = .failed("\(appName) quit, so playback stopped.")
                break
            }
            var mainWindow = WindowFinder.mainWindow(of: pid)
            var windowCheckedAt = Self.now()

            if background {
                if app.isHidden {
                    // A hidden app ignores activation and its windows can't be clicked.
                    // Show it (behind everything else) for the run and hide it again after.
                    DispatchQueue.main.sync { _ = app.unhide() }
                    unhidTarget = true
                    for _ in 0..<30 where app.isHidden && !isCancelled { usleep(50_000) }
                    usleep(150_000)
                    mainWindow = WindowFinder.mainWindow(of: pid)
                }
                if WindowFinder.visibleWindow(of: pid) == nil {
                    // Same for a window sitting in the Dock: it comes out for the run
                    // (without taking focus) and goes back afterwards.
                    let minimized = BackgroundInput.minimizedWindows(of: pid)
                    if !minimized.isEmpty {
                        BackgroundInput.setMinimized(false, windows: minimized)
                        restoredWindows += minimized
                        for _ in 0..<30 where WindowFinder.visibleWindow(of: pid) == nil && !isCancelled { usleep(50_000) }
                        usleep(400_000) // let the Dock animation finish
                        mainWindow = WindowFinder.mainWindow(of: pid)
                    }
                }
                if activatedWindow == nil {
                    watch(pid, frontmost: Self.frontmostPID())
                    if let window = mainWindow, !Self.isFrontmost(pid) { activateInBackground(window) }
                }
            } else if !holdsFront {
                if !Self.isFrontmost(pid) {
                    previousApp = DispatchQueue.main.sync { NSWorkspace.shared.frontmostApplication }
                    previousCursor = CGEvent(source: nil)?.location
                    guard Self.bringToFront(app, isCancelled: { self.isCancelled }) else {
                        outcome = isCancelled ? stopped() : .failed("Couldn't bring \(appName) to the front.")
                        break
                    }
                    mainWindow = WindowFinder.mainWindow(of: pid)
                }
                holdsFront = true
                setGuard(pid)
            }

            let runStart = Self.now()
            progress(completedRuns + 1, 0)

            for (index, event) in events.enumerated() {
                let due = runStart + UInt64(event.time / speed * 1_000_000_000)
                guard wait(until: due) else {
                    outcome = stopped()
                    break playback
                }

                let isMouse = event.kind != .keyDown && event.kind != .keyUp && event.kind != .flagsChanged
                var position = held.position

                // If the user clicked into the target and left again, it went inactive for
                // real. Put it back before the next press, never in the middle of one.
                if background, held.buttons.isEmpty, held.keys.isEmpty, takeTargetLostFront(),
                   !Self.isFrontmost(pid), let window = WindowFinder.mainWindow(of: pid) {
                    activateInBackground(window)
                    mainWindow = window
                    windowCheckedAt = Self.now()
                }

                if isMouse {
                    // Follow the window if it moved, but never re-anchor mid-drag.
                    let t = Self.now()
                    if held.buttons.isEmpty, t - windowCheckedAt > 500_000_000 {
                        mainWindow = WindowFinder.mainWindow(of: pid)
                        windowCheckedAt = t
                    }
                    position = Self.position(for: event, window: mainWindow, relative: options.windowRelative)
                        ?? held.position
                }

                guard let cgEvent = Self.makeEvent(event, source: source, position: position, previous: held.position)
                else { continue }

                if background, isMouse {
                    // A press, its drag and its release all go to the window the press landed in
                    // (which may be a menu or popover rather than the main window).
                    if event.kind == .mouseDown, held.buttons.isEmpty {
                        held.pressWindow = WindowFinder.window(of: pid, containing: position) ?? mainWindow
                    }
                    let partOfPress = event.kind == .mouseDown || event.kind == .mouseUp || event.kind == .mouseDrag
                    if let window = (partOfPress ? held.pressWindow : nil) ?? mainWindow {
                        BackgroundInput.address(cgEvent, to: window, pid: pid, at: position)
                    }
                }

                held.track(event, at: position)
                Self.post(cgEvent, to: pid, background: background)

                let t = Self.now()
                if t - lastProgress > 60_000_000 {
                    lastProgress = t
                    progress(completedRuns + 1, Double(index + 1) / Double(events.count))
                }
            }

            completedRuns += 1
            releaseHeld()

            let moreRuns = options.loopForever || completedRuns < totalRuns
            if moreRuns, options.loopDelay > 0 {
                // During a real pause, hand everything back; a short gap isn't worth the flicker.
                if options.loopDelay >= 1 { giveBack() }
                let resume = Self.now() + UInt64(options.loopDelay * 1_000_000_000)
                guard wait(until: resume) else {
                    outcome = stopped()
                    break
                }
            }
        }

        releaseHeld()
        giveBack()
        if !app.isTerminated, !Self.isFrontmost(pid) {
            if !restoredWindows.isEmpty { BackgroundInput.setMinimized(true, windows: restoredWindows) }
            if unhidTarget { DispatchQueue.main.sync { _ = app.hide() } }
        }
        return outcome ?? .finished(loops: completedRuns)
    }

    /// Sleeps until `deadline`, waking often enough to notice a stop request.
    /// Returns false if playback was cancelled.
    private func wait(until deadline: UInt64) -> Bool {
        while true {
            if isCancelled { return false }
            let now = Self.now()
            if now >= deadline { return true }
            usleep(UInt32(min(deadline - now, 15_000_000) / 1_000))
        }
    }

    // MARK: - Building blocks

    private struct HeldInputs {
        var keys = Set<UInt16>()
        var buttons = Set<Int>()
        var modifierKey: UInt16?
        var modifiersActive = false
        var position = CGPoint.zero
        /// The window the current press began in (background mode).
        var pressWindow: WindowInfo?

        mutating func track(_ event: MacroEvent, at point: CGPoint) {
            switch event.kind {
            case .keyDown:
                keys.insert(event.keyCode ?? 0)
            case .keyUp:
                keys.remove(event.keyCode ?? 0)
            case .flagsChanged:
                modifierKey = event.keyCode
                let modifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand]
                modifiersActive = !CGEventFlags(rawValue: event.flags).intersection(modifiers).isEmpty
            case .mouseDown:
                buttons.insert(event.button ?? 0)
                position = point
            case .mouseUp:
                buttons.remove(event.button ?? 0)
                if buttons.isEmpty { pressWindow = nil }
                position = point
            case .mouseMove, .mouseDrag, .scroll:
                position = point
            }
        }
    }

    private static func now() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }

    private static func post(_ event: CGEvent, to pid: pid_t, background: Bool) {
        if background {
            event.postToPid(pid)
        } else {
            event.post(tap: .cghidEventTap)
        }
    }

    private static func frontmostPID() -> pid_t? {
        DispatchQueue.main.sync { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    }

    private static func isFrontmost(_ pid: pid_t) -> Bool {
        frontmostPID() == pid
    }

    /// The events that will actually be sent: tidied the same way a fresh
    /// recording is (so older macros benefit too), minus pointer motion if the
    /// user turned that off.
    static func playable(_ events: [MacroEvent], includeMouseMoves: Bool) -> [MacroEvent] {
        var result = Recorder.sanitize(events)
        if !includeMouseMoves {
            result.removeAll { $0.kind == .mouseMove }
        }
        return result
    }

    /// Where a recorded mouse event should land now: re-anchored to the target
    /// window when possible, otherwise at the original screen position.
    static func position(for event: MacroEvent, window: WindowInfo?, relative: Bool) -> CGPoint? {
        if relative, let window, let relX = event.relX, let relY = event.relY {
            return CGPoint(x: window.bounds.minX + relX, y: window.bounds.minY + relY)
        }
        if let x = event.x, let y = event.y {
            return CGPoint(x: x, y: y)
        }
        return nil
    }

    /// Builds the `CGEvent` for a recorded event.
    static func makeEvent(
        _ event: MacroEvent, source: CGEventSource?, position: CGPoint, previous: CGPoint
    ) -> CGEvent? {
        let flags = CGEventFlags(rawValue: event.flags)

        switch event.kind {
        case .keyDown, .keyUp:
            guard let cgEvent = CGEvent(
                keyboardEventSource: source, virtualKey: event.keyCode ?? 0, keyDown: event.kind == .keyDown
            ) else { return nil }
            cgEvent.flags = flags
            if event.isRepeat == true {
                cgEvent.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
            }
            return cgEvent

        case .flagsChanged:
            guard let cgEvent = CGEvent(
                keyboardEventSource: source, virtualKey: event.keyCode ?? 0, keyDown: true
            ) else { return nil }
            cgEvent.type = .flagsChanged
            cgEvent.flags = flags
            return cgEvent

        case .mouseMove, .mouseDown, .mouseUp, .mouseDrag:
            let button = event.button ?? 0
            let type: CGEventType
            switch (event.kind, button) {
            case (.mouseMove, _): type = .mouseMoved
            case (.mouseDown, 0): type = .leftMouseDown
            case (.mouseDown, 1): type = .rightMouseDown
            case (.mouseDown, _): type = .otherMouseDown
            case (.mouseUp, 0): type = .leftMouseUp
            case (.mouseUp, 1): type = .rightMouseUp
            case (.mouseUp, _): type = .otherMouseUp
            case (_, 0): type = .leftMouseDragged
            case (_, 1): type = .rightMouseDragged
            default: type = .otherMouseDragged
            }
            let cgButton: CGMouseButton = button == 0 ? .left : (button == 1 ? .right : .center)
            guard let cgEvent = CGEvent(
                mouseEventSource: source, mouseType: type, mouseCursorPosition: position, mouseButton: cgButton
            ) else { return nil }
            cgEvent.flags = flags
            if event.kind == .mouseMove || event.kind == .mouseDrag {
                cgEvent.setIntegerValueField(.mouseEventDeltaX, value: Int64((position.x - previous.x).rounded()))
                cgEvent.setIntegerValueField(.mouseEventDeltaY, value: Int64((position.y - previous.y).rounded()))
            }
            if event.kind != .mouseMove {
                cgEvent.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
                cgEvent.setIntegerValueField(.mouseEventClickState, value: Int64(event.clickCount ?? 1))
            }
            if event.kind == .mouseDown || event.kind == .mouseDrag {
                cgEvent.setDoubleValueField(.mouseEventPressure, value: 1)
            }
            return cgEvent

        case .scroll:
            guard let cgEvent = CGEvent(
                scrollWheelEvent2Source: source,
                units: event.scrollIsPixel == true ? .pixel : .line,
                wheelCount: 2,
                wheel1: Int32(clamping: event.scrollY ?? 0),
                wheel2: Int32(clamping: event.scrollX ?? 0),
                wheel3: 0
            ) else { return nil }
            cgEvent.location = position
            cgEvent.flags = flags
            return cgEvent
        }
    }

    /// Activates `app` and waits until it really is frontmost.
    private static func bringToFront(_ app: NSRunningApplication, isCancelled: () -> Bool) -> Bool {
        let pid = app.processIdentifier

        func waitForFront(tries: Int) -> Bool {
            for _ in 0..<tries {
                if isCancelled() { return false }
                if isFrontmost(pid) { return true }
                usleep(50_000)
            }
            return isFrontmost(pid)
        }

        if !isFrontmost(pid) {
            DispatchQueue.main.sync { _ = app.activate(options: [.activateAllWindows]) }
            if !waitForFront(tries: 20) {
                // macOS can ignore activation requests from a background app; the
                // Accessibility API is allowed to insist.
                let element = AXUIElementCreateApplication(pid)
                AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                if !waitForFront(tries: 20) { return false }
            }
        }
        usleep(250_000) // let the app settle before input arrives
        return !isCancelled()
    }
}
