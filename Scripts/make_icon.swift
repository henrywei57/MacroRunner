// Draws the app icon into an .iconset folder: swift make_icon.swift <iconset-dir>
import AppKit

guard CommandLine.arguments.count > 1 else {
    print("usage: make_icon.swift <iconset-dir>")
    exit(1)
}
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

func draw(size s: CGFloat) {
    // Standard macOS icon shape: a rounded square inset from the canvas.
    let inset = s * 0.1
    let rect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let shape = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)

    NSGradient(
        starting: NSColor(calibratedRed: 0.27, green: 0.30, blue: 0.42, alpha: 1),
        ending: NSColor(calibratedRed: 0.10, green: 0.11, blue: 0.17, alpha: 1)
    )?.draw(in: shape, angle: -90)

    // A pointer mid-click.
    let config = NSImage.SymbolConfiguration(pointSize: s * 0.40, weight: .semibold)
        .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
    if let symbol = NSImage(systemSymbolName: "cursorarrow.click.2", accessibilityDescription: nil)?
        .withSymbolConfiguration(config) {
        let scale = min(rect.width * 0.56 / symbol.size.width, rect.height * 0.56 / symbol.size.height)
        let w = symbol.size.width * scale
        let h = symbol.size.height * scale
        symbol.draw(in: NSRect(x: rect.midX - w / 2 - s * 0.02, y: rect.midY - h / 2 - s * 0.03, width: w, height: h))
    }

    // Record dot.
    let dot = s * 0.15
    NSColor(calibratedRed: 1.0, green: 0.27, blue: 0.23, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: rect.maxX - dot - s * 0.11, y: rect.maxY - dot - s * 0.11, width: dot, height: dot)).fill()
}

let variants: [(pixels: Int, name: String)] = [
    (16, "16x16"), (32, "16x16@2x"), (32, "32x32"), (64, "32x32@2x"),
    (128, "128x128"), (256, "128x128@2x"), (256, "256x256"), (512, "256x256@2x"),
    (512, "512x512"), (1024, "512x512@2x"),
]

for variant in variants {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: variant.pixels, pixelsHigh: variant.pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { exit(1) }
    rep.size = NSSize(width: variant.pixels, height: variant.pixels)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(size: CGFloat(variant.pixels))
    NSGraphicsContext.restoreGraphicsState()

    guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
    try png.write(to: output.appendingPathComponent("icon_\(variant.name).png"))
}
