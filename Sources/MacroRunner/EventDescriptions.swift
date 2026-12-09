import CoreGraphics
import Foundation

/// Human-readable names for macOS virtual key codes (US layout).
enum KeyNames {
    private static let names: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7",
        27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P",
        36: "Return", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",",
        44: "/", 45: "N", 46: "M", 47: ".", 48: "Tab", 49: "Space", 50: "`", 51: "Delete",
        53: "Escape", 54: "Right ⌘", 55: "⌘", 56: "⇧", 57: "Caps Lock", 58: "⌥", 59: "⌃",
        60: "Right ⇧", 61: "Right ⌥", 62: "Right ⌃", 63: "fn",
        64: "F17", 65: "Keypad .", 67: "Keypad *", 69: "Keypad +", 71: "Clear",
        75: "Keypad /", 76: "Enter", 78: "Keypad -", 79: "F18", 80: "F19", 81: "Keypad =",
        82: "Keypad 0", 83: "Keypad 1", 84: "Keypad 2", 85: "Keypad 3", 86: "Keypad 4",
        87: "Keypad 5", 88: "Keypad 6", 89: "Keypad 7", 90: "F20", 91: "Keypad 8", 92: "Keypad 9",
        96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11",
        105: "F13", 106: "F16", 107: "F14", 109: "F10", 111: "F12", 113: "F15",
        114: "Help", 115: "Home", 116: "Page Up", 117: "Forward Delete", 118: "F4",
        119: "End", 120: "F2", 121: "Page Down", 122: "F1",
        123: "←", 124: "→", 125: "↓", 126: "↑",
    ]

    static func name(for keyCode: UInt16) -> String {
        names[keyCode] ?? "Key \(keyCode)"
    }

    static func modifiers(_ flags: CGEventFlags) -> String {
        var symbols = ""
        if flags.contains(.maskControl) { symbols += "⌃" }
        if flags.contains(.maskAlternate) { symbols += "⌥" }
        if flags.contains(.maskShift) { symbols += "⇧" }
        if flags.contains(.maskCommand) { symbols += "⌘" }
        return symbols
    }
}

extension MacroEvent {
    private var buttonName: String {
        switch button ?? 0 {
        case 0: return "Left"
        case 1: return "Right"
        case 2: return "Middle"
        default: return "Button \((button ?? 0) + 1)"
        }
    }

    var title: String {
        switch kind {
        case .keyDown: return isRepeat == true ? "Key repeat" : "Key down"
        case .keyUp: return "Key up"
        case .flagsChanged: return "Modifiers"
        case .mouseMove: return "Mouse move"
        case .mouseDown: return "\(buttonName) down"
        case .mouseUp: return "\(buttonName) up"
        case .mouseDrag: return "\(buttonName) drag"
        case .scroll: return "Scroll"
        }
    }

    var symbolName: String {
        switch kind {
        case .keyDown, .keyUp: return "keyboard"
        case .flagsChanged: return "command"
        case .mouseMove: return "cursorarrow.motionlines"
        case .mouseDown: return "cursorarrow.click"
        case .mouseUp: return "cursorarrow"
        case .mouseDrag: return "hand.draw"
        case .scroll: return "arrow.up.arrow.down"
        }
    }

    var details: String {
        let modifiers = KeyNames.modifiers(CGEventFlags(rawValue: flags))
        switch kind {
        case .keyDown, .keyUp:
            let key = KeyNames.name(for: keyCode ?? 0)
            return modifiers.isEmpty ? key : "\(modifiers) \(key)"
        case .flagsChanged:
            return modifiers.isEmpty ? "All released" : "\(modifiers) held"
        case .mouseMove, .mouseDown, .mouseUp, .mouseDrag, .scroll:
            var parts: [String] = []
            if kind == .scroll {
                let unit = scrollIsPixel == true ? "px" : "lines"
                parts.append("↕ \(scrollY ?? 0)  ↔ \(scrollX ?? 0) \(unit)")
            }
            if kind == .mouseDown, let clicks = clickCount, clicks > 1 {
                parts.append(clicks == 2 ? "double-click" : "\(clicks)× click")
            }
            if let relX, let relY {
                parts.append("at \(Int(relX)), \(Int(relY)) in window")
            } else if let x, let y {
                parts.append("at \(Int(x)), \(Int(y)) on screen")
            }
            if !modifiers.isEmpty { parts.append("with \(modifiers)") }
            return parts.joined(separator: " · ")
        }
    }
}

extension Macro {
    var summary: String {
        var parts = ["\(events.count) event\(events.count == 1 ? "" : "s")", formatDuration(duration)]
        if let targetAppName { parts.append(targetAppName) }
        return parts.joined(separator: " · ")
    }
}

func formatDuration(_ seconds: Double) -> String {
    if seconds < 60 {
        return String(format: "%.1f s", seconds)
    }
    let whole = Int(seconds.rounded())
    return String(format: "%d:%02d", whole / 60, whole % 60)
}
