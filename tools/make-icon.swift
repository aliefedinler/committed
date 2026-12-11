// Draws the Committed app icon (a locked-on red target on a black squircle) and
// writes Resources/AppIcon.icns. Run: swift tools/make-icon.swift
import AppKit

func draw(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px), inset = s * 0.09
    let box = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let squircle = NSBezierPath(roundedRect: box, xRadius: box.width * 0.225, yRadius: box.width * 0.225)
    NSGradient(colors: [NSColor(calibratedWhite: 0.16, alpha: 1), NSColor(calibratedWhite: 0.04, alpha: 1)])!
        .draw(in: squircle, angle: -90)
    let c = NSPoint(x: s / 2, y: s / 2)
    func ring(_ r: CGFloat, _ w: CGFloat, _ color: NSColor) {
        let p = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        p.lineWidth = w; color.setStroke(); p.stroke()
    }
    let red = NSColor(calibratedRed: 0.95, green: 0.22, blue: 0.2, alpha: 1)
    ring(s * 0.27, s * 0.045, NSColor(calibratedWhite: 1, alpha: 0.92))
    ring(s * 0.17, s * 0.045, NSColor(calibratedWhite: 1, alpha: 0.92))
    let dot = s * 0.075
    red.setFill()
    NSBezierPath(ovalIn: NSRect(x: c.x - dot, y: c.y - dot, width: 2 * dot, height: 2 * dot)).fill()
    // crosshair ticks
    for (dx, dy) in [(0.0, 1.0), (0, -1), (1, 0), (-1, 0)] {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: c.x + dx * s * 0.325, y: c.y + dy * s * 0.325))
        p.line(to: NSPoint(x: c.x + dx * s * 0.375, y: c.y + dy * s * 0.375))
        p.lineWidth = s * 0.045; p.lineCapStyle = .round
        red.setStroke(); p.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let set = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset")
try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! draw(base * scale).representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent(name))
    }
}
