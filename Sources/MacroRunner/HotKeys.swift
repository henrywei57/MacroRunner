import Carbon.HIToolbox
import CoreGraphics

/// The two global shortcuts: ⌃⌥R toggles recording, ⌃⌥P toggles playback.
enum AppHotKey {
    static let recordKeyCode = UInt16(kVK_ANSI_R)
    static let playKeyCode = UInt16(kVK_ANSI_P)
    static let carbonModifiers = UInt32(controlKey | optionKey)

    /// True for the key events that make up our own shortcuts, so the recorder can skip them.
    static func matches(keyCode: UInt16, flags: CGEventFlags) -> Bool {
        (keyCode == recordKeyCode || keyCode == playKeyCode)
            && flags.contains(.maskControl) && flags.contains(.maskAlternate)
            && !flags.contains(.maskCommand) && !flags.contains(.maskShift)
    }
}

/// System-wide hotkeys via Carbon. These need no privacy permission and the
/// keystroke is not passed on to the frontmost app.
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef] = []
    private var handlerRef: EventHandlerRef?
    private let signature: OSType = 0x4D43_5252 // "MCRR"

    @discardableResult
    func register(id: UInt32, keyCode: UInt16, modifiers: UInt32, handler: @escaping () -> Void) -> Bool {
        installHandlerIfNeeded()
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(keyCode), modifiers,
            EventHotKeyID(signature: signature, id: id),
            GetApplicationEventTarget(), 0, &ref
        )
        guard status == noErr, let ref else { return false }
        refs.append(ref)
        handlers[id] = handler
        return true
    }

    fileprivate func fire(_ id: UInt32) {
        handlers[id]?()
    }

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(), hotKeyEventHandler, 1, &spec,
            Unmanaged.passUnretained(self).toOpaque(), &handlerRef
        )
    }
}

private func hotKeyEventHandler(
    _ call: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
        nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID
    )
    guard status == noErr else { return status }
    Unmanaged<HotKeyCenter>.fromOpaque(userData).takeUnretainedValue().fire(hotKeyID.id)
    return noErr
}
