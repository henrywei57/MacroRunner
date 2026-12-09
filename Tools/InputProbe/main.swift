// Input Probe: a test target for Macro Runner.
//
// Shows one window with a plain view, a button and a text field, and writes
// every input event it receives to a log file, together with whether the app
// was active and its window key at that moment. Play a macro into it to see
// exactly what arrives.
//
//   InputProbe <log-file>
import AppKit

let logPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : NSTemporaryDirectory() + "inputprobe.log"
FileManager.default.createFile(atPath: logPath, contents: nil)
let logHandle = FileHandle(forWritingAtPath: logPath)
let launchTime = Date()

func log(_ message: String) {
    let time = String(format: "%7.3f", Date().timeIntervalSince(launchTime))
    let active = NSApp.isActive ? "A" : "-"
    let key = (NSApp.windows.first?.isKeyWindow ?? false) ? "K" : "-"
    logHandle?.write("\(time) [\(active)\(key)] \(message)\n".data(using: .utf8)!)
}

func describe(_ event: NSEvent) -> String {
    let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command]).rawValue
    switch event.type {
    case .keyDown, .keyUp:
        return "code=\(event.keyCode) chars=\(event.characters ?? "") mods=\(modifiers) repeat=\(event.isARepeat)"
    case .flagsChanged:
        return "code=\(event.keyCode) mods=\(modifiers)"
    case .scrollWheel:
        return "dy=\(event.scrollingDeltaY) dx=\(event.scrollingDeltaX) at=\(Int(event.locationInWindow.x)),\(Int(event.locationInWindow.y))"
    default:
        return "at=\(Int(event.locationInWindow.x)),\(Int(event.locationInWindow.y)) clicks=\(event.clickCount) win=\(event.windowNumber) mods=\(modifiers)"
    }
}

final class ProbeView: NSView {
    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.underPageBackgroundColor.setFill()
        bounds.fill()
    }

    override func keyDown(with event: NSEvent) { log("view keyDown \(describe(event))") }
    override func keyUp(with event: NSEvent) { log("view keyUp \(describe(event))") }
    override func flagsChanged(with event: NSEvent) { log("view flagsChanged \(describe(event))") }
    override func mouseDown(with event: NSEvent) { log("view mouseDown \(describe(event))") }
    override func mouseUp(with event: NSEvent) { log("view mouseUp \(describe(event))") }
    override func mouseDragged(with event: NSEvent) { log("view mouseDragged \(describe(event))") }
    override func rightMouseDown(with event: NSEvent) { log("view rightMouseDown \(describe(event))") }
    override func rightMouseUp(with event: NSEvent) { log("view rightMouseUp \(describe(event))") }
    override func scrollWheel(with event: NSEvent) { log("view scrollWheel \(describe(event))") }
}

final class ProbeDelegate: NSObject, NSApplicationDelegate, NSTextFieldDelegate {
    var window: NSWindow!
    var field: NSTextField!

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 600 x 400 content, parked in the bottom-right corner of the main screen.
        let screen = NSScreen.screens[0].visibleFrame
        let content = NSRect(x: screen.maxX - 640, y: screen.minY + 40, width: 600, height: 400)
        window = NSWindow(contentRect: content, styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Input Probe"
        window.isReleasedWhenClosed = false

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))

        // Layout in content coordinates measured from the top-left:
        // button 20...140 x 20...52, field 160...460 x 20...44, probe view below y = 70.
        let button = NSButton(title: "Probe Button", target: self, action: #selector(buttonPressed))
        button.frame = NSRect(x: 20, y: 400 - 52, width: 120, height: 32)
        root.addSubview(button)

        field = NSTextField(frame: NSRect(x: 160, y: 400 - 44, width: 300, height: 24))
        field.delegate = self
        root.addSubview(field)

        let probe = ProbeView(frame: NSRect(x: 0, y: 0, width: 600, height: 330))
        root.addSubview(probe)

        window.contentView = root
        window.initialFirstResponder = probe
        window.makeFirstResponder(probe)
        window.orderFrontRegardless()

        NSEvent.addLocalMonitorForEvents(matching: .any) { event in
            if event.type != .mouseMoved && event.type != .appKitDefined && event.type != .systemDefined {
                log("queue type=\(event.type.rawValue) \(describe(event))")
            } else if event.type == .appKitDefined {
                let hidden = (NSApp.value(forKey: "_hiddenList") as? NSPointerArray)?.count ?? -1
                log("queue appKitDefined subtype=\(event.subtype.rawValue) win=\(event.windowNumber) data1=\(event.data1) data2=\(event.data2) appHidden=\(NSApp.isHidden) hiddenList=\(hidden)")
                if event.subtype.rawValue == 1 || event.subtype.rawValue == 2 {
                    DispatchQueue.main.async { log("  after handling: active=\(NSApp.isActive) main=\(self.window.isMainWindow) key=\(self.window.isKeyWindow)") }
                }
            }
            return event
        }

        let center = NotificationCenter.default
        for (name, label) in [
            (NSApplication.willBecomeActiveNotification, "app WILL become active"),
            (NSApplication.didBecomeActiveNotification, "app became ACTIVE"),
            (NSWindow.didBecomeMainNotification, "window became MAIN"),
            (NSApplication.didResignActiveNotification, "app resigned active"),
            (NSWindow.didBecomeKeyNotification, "window became KEY"),
            (NSWindow.didResignKeyNotification, "window resigned key"),
        ] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in log(label) }
        }

        let frame = window.frame
        let top = NSScreen.screens[0].frame.height - frame.maxY
        log("ready pid=\(ProcessInfo.processInfo.processIdentifier) windowNumber=\(window.windowNumber) frameTopLeft=\(Int(frame.minX)),\(Int(top)) size=\(Int(frame.width))x\(Int(frame.height))")
    }

    @objc func buttonPressed() { log("BUTTON action fired") }

    @objc func shortcutFired() { log("MENU shortcut cmd-J fired") }

    func controlTextDidChange(_ notification: Notification) {
        log("FIELD text=\"\(field.stringValue)\"")
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

let app = NSApplication.shared
let delegate = ProbeDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)

let mainMenu = NSMenu()
let appMenuItem = NSMenuItem()
mainMenu.addItem(appMenuItem)
let appMenu = NSMenu()
let shortcut = NSMenuItem(title: "Probe Shortcut", action: #selector(ProbeDelegate.shortcutFired), keyEquivalent: "j")
shortcut.target = delegate
appMenu.addItem(shortcut)
appMenu.addItem(NSMenuItem(title: "Quit Input Probe", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
appMenuItem.submenu = appMenu
app.mainMenu = mainMenu

app.run()
