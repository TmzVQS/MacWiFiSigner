// Draws Resources/AppIcon.icns: a seal with a check mark over Wi-Fi waves, on a blue tile.
// Run with: swift tools/make-icon.swift
import AppKit

func render(_ size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = size / 1024
    let inset = 100 * s
    let tile = NSRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
    let shape = NSBezierPath(roundedRect: tile, xRadius: 185 * s, yRadius: 185 * s)
    NSGradient(colors: [NSColor(red: 0.18, green: 0.55, blue: 0.98, alpha: 1),
                        NSColor(red: 0.10, green: 0.25, blue: 0.70, alpha: 1)])!.draw(in: shape, angle: -90)

    // Wi-Fi waves in the upper half.
    let center = NSPoint(x: size / 2, y: 470 * s)
    NSColor(white: 1, alpha: 0.9).setStroke()
    for (i, radius) in [120.0, 210.0, 300.0].enumerated() {
        let arc = NSBezierPath()
        arc.appendArc(withCenter: center, radius: radius * s, startAngle: 45, endAngle: 135)
        arc.lineWidth = 52 * s
        arc.lineCapStyle = .round
        NSColor(white: 1, alpha: 0.95 - Double(i) * 0.18).setStroke()
        arc.stroke()
    }
    // Green check badge at the bottom right.
    let b = NSPoint(x: 690 * s, y: 320 * s), br = 150 * s
    NSColor(red: 0.20, green: 0.78, blue: 0.40, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: b.x - br, y: b.y - br, width: 2 * br, height: 2 * br)).fill()
    let check = NSBezierPath()
    check.move(to: NSPoint(x: b.x - 70 * s, y: b.y))
    check.line(to: NSPoint(x: b.x - 15 * s, y: b.y - 55 * s))
    check.line(to: NSPoint(x: b.x + 75 * s, y: b.y + 60 * s))
    check.lineWidth = 40 * s
    check.lineCapStyle = .round
    check.lineJoinStyle = .round
    NSColor.white.setStroke()
    check.stroke()
    // The dot of the Wi-Fi sign.
    NSColor.white.setFill()
    NSBezierPath(ovalIn: NSRect(x: center.x - 45 * s, y: center.y - 45 * s, width: 90 * s, height: 90 * s)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? fm.removeItem(at: iconset)
try! fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        let png = render(CGFloat(base * scale)).representation(using: .png, properties: [:])!
        try! png.write(to: iconset.appendingPathComponent(name))
    }
}
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try! task.run(); task.waitUntilExit()
print(task.terminationStatus == 0 ? "✓ Resources/AppIcon.icns" : "iconutil a échoué")
