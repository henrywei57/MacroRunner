import CoreGraphics
import Foundation

enum MacroEventKind: String, Codable {
    case keyDown, keyUp, flagsChanged
    case mouseMove, mouseDown, mouseUp, mouseDrag
    case scroll
}

/// One recorded input event. Field names are shortened in the JSON because
/// mouse-heavy macros hold thousands of these.
struct MacroEvent: Codable, Identifiable {
    var id = UUID()
    /// Seconds since the start of the macro.
    var time: Double
    var kind: MacroEventKind
    /// Raw `CGEventFlags` (held modifiers) at the time of the event.
    var flags: UInt64 = 0

    // Keyboard
    var keyCode: UInt16?
    var isRepeat: Bool?

    // Mouse
    var button: Int?
    var clickCount: Int?
    /// Screen position, top-left origin.
    var x: Double?
    var y: Double?
    /// Position measured from the top-left corner of the target app's window.
    var relX: Double?
    var relY: Double?

    // Scroll
    var scrollX: Int?
    var scrollY: Int?
    var scrollIsPixel: Bool?

    private enum CodingKeys: String, CodingKey {
        case time = "t", kind = "k", flags = "f"
        case keyCode = "key", isRepeat = "rep"
        case button = "btn", clickCount = "clicks"
        case x, y, relX = "rx", relY = "ry"
        case scrollX = "sx", scrollY = "sy", scrollIsPixel = "px"
    }
}

struct Macro: Codable, Identifiable {
    var id = UUID()
    var name: String
    var createdAt = Date()
    /// The app this macro was recorded in.
    var targetBundleID: String?
    var targetAppName: String?
    var events: [MacroEvent] = []

    var duration: Double { events.last?.time ?? 0 }
}

struct PlaybackOptions: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable, Identifiable {
        /// Deliver events straight to the target process; it can stay behind other windows.
        case background
        /// Activate the target and post events system-wide, like real input.
        case foreground

        var id: String { rawValue }
    }

    var mode: Mode = .background
    var loopForever = false
    var repeatCount = 1
    var speed = 1.0
    /// Seconds to wait between runs.
    var loopDelay = 0.5
    var includeMouseMoves = true
    /// Re-anchor mouse positions to wherever the target window is now.
    var windowRelative = true
}
