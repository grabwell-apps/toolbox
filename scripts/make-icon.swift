// Draws the app icon (our own design: a red toolbox with a handle and latches on a deep blue tile) into an
// .iconset folder. Usage: swift scripts/make-icon.swift <out.iconset>
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    // Tile.
    let tile = NSBezierPath(roundedRect: NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8), xRadius: s * 0.18, yRadius: s * 0.18)
    NSGradient(colors: [NSColor(red: 0.17, green: 0.40, blue: 0.85, alpha: 1), NSColor(red: 0.11, green: 0.18, blue: 0.48, alpha: 1)])!
        .draw(in: tile, angle: -90)

    // Handle (an arch above the lid).
    let handle = NSBezierPath()
    handle.move(to: NSPoint(x: s * 0.40, y: s * 0.58))
    handle.line(to: NSPoint(x: s * 0.40, y: s * 0.67))
    handle.appendArc(withCenter: NSPoint(x: s * 0.44, y: s * 0.67), radius: s * 0.04, startAngle: 180, endAngle: 90, clockwise: true)
    handle.line(to: NSPoint(x: s * 0.56, y: s * 0.71))
    handle.appendArc(withCenter: NSPoint(x: s * 0.56, y: s * 0.67), radius: s * 0.04, startAngle: 90, endAngle: 0, clockwise: true)
    handle.line(to: NSPoint(x: s * 0.60, y: s * 0.58))
    handle.lineWidth = s * 0.035
    handle.lineCapStyle = .round
    NSColor(white: 0.85, alpha: 1).setStroke()
    handle.stroke()

    // Body and lid.
    let red1 = NSColor(red: 0.95, green: 0.33, blue: 0.24, alpha: 1), red2 = NSColor(red: 0.78, green: 0.16, blue: 0.14, alpha: 1)
    let body = NSBezierPath(roundedRect: NSRect(x: s * 0.22, y: s * 0.24, width: s * 0.56, height: s * 0.26), xRadius: s * 0.04, yRadius: s * 0.04)
    NSGradient(colors: [red1, red2])!.draw(in: body, angle: -90)
    let lid = NSBezierPath(roundedRect: NSRect(x: s * 0.20, y: s * 0.48, width: s * 0.60, height: s * 0.12), xRadius: s * 0.035, yRadius: s * 0.035)
    NSGradient(colors: [red1.blended(withFraction: 0.15, of: .white)!, red1])!.draw(in: lid, angle: -90)
    // Seam shadow under the lid.
    NSColor(white: 0, alpha: 0.18).setFill()
    NSRect(x: s * 0.22, y: s * 0.465, width: s * 0.56, height: s * 0.015).fill()

    // Latches.
    NSColor(white: 0.92, alpha: 1).setFill()
    for x in [0.30, 0.64] {
        NSBezierPath(roundedRect: NSRect(x: s * x, y: s * 0.43, width: s * 0.06, height: s * 0.08), xRadius: s * 0.012, yRadius: s * 0.012).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(px).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
