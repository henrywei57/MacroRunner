import AppKit
import CoreGraphics

/// What it takes for an app that is *not* frontmost to act on posted input.
///
/// Posting an event to a process skips the window server, which is what
/// normally stamps a mouse event with the window it belongs to and tells an app
/// when it becomes active. Without those, AppKit drops the event (no window) or
/// treats a click as one that only focuses the window. So we supply both
/// ourselves:
///
/// 1. `setActive(true…)` tells the app it has been activated. It behaves as the
///    active app internally, while the app the user is working in stays frontmost.
/// 2. `focusWindow` makes the target window key with a click placed just outside
///    its content, so nothing inside the window is pressed and it is not raised.
/// 3. `address` stamps each mouse event with its window and window-local position.
/// 4. `setActive(false…)` puts the app back when the macro is done.
///
/// Fields 51 and 58 and `CGEventSetWindowLocation` are not in the public
/// headers. Everything degrades to plain process-targeted events if they are
/// ever unavailable.
enum BackgroundInput {
    private typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void

    private static let setWindowLocation: SetWindowLocation? = {
        // RTLD_DEFAULT
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation") else { return nil }
        return unsafeBitCast(symbol, to: SetWindowLocation.self)
    }()

    /// The window an event belongs to.
    private static let windowNumberField = CGEventField(rawValue: 51)
    /// Marks the event's location as already being window-relative.
    private static let windowLocalField = CGEventField(rawValue: 58)

    /// Stamps a mouse or scroll event with the window it is meant for.
    /// `screenPoint` and the window's bounds are both top-left-origin screen coordinates.
    static func address(_ event: CGEvent, to window: WindowInfo, pid: pid_t, at screenPoint: CGPoint) {
        let local = CGPoint(x: screenPoint.x - window.bounds.minX, y: screenPoint.y - window.bounds.minY)
        stamp(event, window: window, pid: pid, local: local)
    }

    private static func stamp(_ event: CGEvent, window: WindowInfo, pid: pid_t, local: CGPoint) {
        let id = Int64(window.id)
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: id)
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: id)
        if let windowNumberField { event.setIntegerValueField(windowNumberField, value: id) }
        if let windowLocalField { event.setIntegerValueField(windowLocalField, value: 1) }
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
        setWindowLocation?(event, local)
    }

    /// Tells the app it became active (or stopped being active) without
    /// changing which app is really frontmost.
    static func setActive(_ active: Bool, pid: pid_t, window: WindowInfo) {
        let build = { () -> CGEvent? in
            NSEvent.otherEvent(
                with: .appKitDefined, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: Int(window.id), context: nil,
                subtype: active ? 1 : 2, // applicationActivated / applicationDeactivated
                data1: 0, data2: 0
            )?.cgEvent
        }
        let event = Thread.isMainThread ? build() : DispatchQueue.main.sync(execute: build)
        guard let event else { return }
        if let windowNumberField { event.setIntegerValueField(windowNumberField, value: Int64(window.id)) }
        if let windowLocalField { event.setIntegerValueField(windowLocalField, value: 1) }
        event.postToPid(pid)
    }

    /// The app's windows that are minimized to the Dock. A minimized window
    /// takes no clicks or typing, so it has to come out for a run.
    static func minimizedWindows(of pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1) // never hang on an unresponsive app
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement]
        else { return [] }
        return windows.filter { window in
            var minimized: CFTypeRef?
            return AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized) == .success
                && (minimized as? Bool) == true
        }
    }

    /// Minimizes or restores windows. Restoring does not bring the app to the front.
    static func setMinimized(_ minimized: Bool, windows: [AXUIElement]) {
        for window in windows {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, minimized ? kCFBooleanTrue : kCFBooleanFalse)
        }
    }

    /// Makes `window` the app's key window. The click is addressed to the window
    /// but lands one point outside its top-left corner, so it hits no view.
    static func focusWindow(_ window: WindowInfo, pid: pid_t, source: CGEventSource?) {
        let outside = CGPoint(x: -1, y: -1)
        let screen = CGPoint(x: window.bounds.minX - 1, y: window.bounds.minY - 1)
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            guard let event = CGEvent(
                mouseEventSource: source, mouseType: type, mouseCursorPosition: screen, mouseButton: .left
            ) else { continue }
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            stamp(event, window: window, pid: pid, local: outside)
            event.postToPid(pid)
            usleep(30_000)
        }
    }
}
