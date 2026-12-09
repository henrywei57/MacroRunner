import CoreGraphics
import Foundation

struct WindowInfo {
    let id: CGWindowID
    /// Screen coordinates, top-left origin (the same space `CGEvent.location` uses).
    let bounds: CGRect
    let layer: Int
}

/// Looks up another app's windows. Only bounds and IDs are read, which needs no
/// Screen Recording permission.
enum WindowFinder {
    /// Windows owned by `pid`. The on-screen list comes back front to back.
    static func windows(of pid: pid_t, onScreenOnly: Bool) -> [WindowInfo] {
        let options: CGWindowListOption = onScreenOnly
            ? [.optionOnScreenOnly, .excludeDesktopElements]
            : [.optionAll, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var result: [WindowInfo] = []
        for entry in list {
            guard let owner = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, owner == pid,
                  let number = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
            else { continue }
            let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            if alpha <= 0 { continue }
            let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            result.append(WindowInfo(id: number, bounds: bounds, layer: layer))
        }
        return result
    }

    private static func isNormal(_ window: WindowInfo) -> Bool {
        window.layer == 0 && window.bounds.width >= 80 && window.bounds.height >= 60
    }

    /// The app's frontmost normal window that is on screen right now, if any.
    static func visibleWindow(of pid: pid_t) -> WindowInfo? {
        windows(of: pid, onScreenOnly: true).first(where: isNormal)
    }

    /// The app's main document window: its frontmost normal window if one is on
    /// screen, otherwise (minimized, other Space) its largest one.
    static func mainWindow(of pid: pid_t) -> WindowInfo? {
        if let front = visibleWindow(of: pid) {
            return front
        }
        return windows(of: pid, onScreenOnly: false)
            .filter(isNormal)
            .max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }

    /// The app's frontmost on-screen window (menus and popovers included) under `point`.
    static func window(of pid: pid_t, containing point: CGPoint) -> WindowInfo? {
        windows(of: pid, onScreenOnly: true).first { $0.bounds.contains(point) }
    }
}
