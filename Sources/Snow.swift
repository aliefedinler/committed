// The celebration: snow falls over the whole screen you're on, click-through,
// for a few seconds, then drifts out. Used for every full hour of focus and
// (briefly) when you tick a task off.
import AppKit
import QuartzCore

final class Snow {
    private var panel: NSPanel?
    private var stopWork: DispatchWorkItem?

    /// `seconds` of new snow; flakes already falling finish their way down.
    func fall(seconds: Double = 8, heavy: Bool = true) {
        stopWork?.cancel()
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        let size = screen.frame.size

        let p = panel ?? Snow.makePanel()
        p.setFrame(screen.frame, display: false)
        let view = NSView(frame: NSRect(origin: .zero, size: size))
        view.wantsLayer = true
        let emitter = CAEmitterLayer()
        emitter.frame = view.bounds
        emitter.emitterShape = .line
        emitter.emitterPosition = CGPoint(x: size.width / 2, y: size.height + 30)   // just above the top edge
        emitter.emitterSize = CGSize(width: size.width * 1.2, height: 1)
        emitter.beginTime = CACurrentMediaTime()
        emitter.emitterCells = Snow.cells(heavy: heavy, height: size.height)
        view.layer?.addSublayer(emitter)
        p.contentView = view
        p.alphaValue = 1
        p.orderFrontRegardless()
        panel = p

        let w = DispatchWorkItem { [weak self] in
            emitter.birthRate = 0
            // Let the last flakes fall, then fade the layer away.
            DispatchQueue.main.asyncAfter(deadline: .now() + 9) {
                guard self?.panel === p, emitter.birthRate == 0 else { return }
                NSAnimationContext.runAnimationGroup({ $0.duration = 1.2; p.animator().alphaValue = 0 },
                                                     completionHandler: { p.orderOut(nil) })
            }
        }
        stopWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    private static func cells(heavy: Bool, height: CGFloat) -> [CAEmitterCell] {
        // Time to cross the screen at the slowest speed, so flakes never vanish mid-air.
        let life = Float(height / 45) + 4
        func cell(_ image: CGImage?, rate: Float, scale: CGFloat, range: CGFloat, speed: CGFloat, alpha: Float) -> CAEmitterCell {
            let c = CAEmitterCell()
            c.contents = image
            c.birthRate = heavy ? rate : rate * 0.5
            c.lifetime = life
            c.velocity = speed
            c.velocityRange = speed * 0.45
            c.emissionLongitude = -.pi / 2          // straight down (layer y points up)
            c.emissionRange = .pi / 7               // a little sideways drift
            c.yAcceleration = -6
            c.xAcceleration = 4                     // a light breeze
            c.scale = scale
            c.scaleRange = range
            c.spin = 0
            c.spinRange = 1.2
            c.alphaRange = 0.3
            c.color = NSColor(white: 1, alpha: CGFloat(alpha)).cgColor
            return c
        }
        return [
            cell(dot(), rate: 70, scale: 0.22, range: 0.16, speed: 70, alpha: 0.9),      // small soft flakes
            cell(dot(), rate: 14, scale: 0.55, range: 0.2, speed: 110, alpha: 0.5),      // big blurry near ones
            cell(flake(), rate: 6, scale: 0.5, range: 0.25, speed: 60, alpha: 0.95),     // a few real snowflakes
        ]
    }

    /// A soft round flake.
    private static func dot() -> CGImage? {
        let s = 32
        guard let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let colors = [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0.55), CGColor(gray: 1, alpha: 0)] as CFArray
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.45, 1])!
        let c = CGPoint(x: s / 2, y: s / 2)
        ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: CGFloat(s) / 2, options: [])
        return ctx.makeImage()
    }

    /// The snowflake symbol, white.
    private static func flake() -> CGImage? {
        guard let sym = NSImage(systemSymbolName: "snowflake", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 40, weight: .medium)) else { return dot() }
        let size = NSSize(width: 48, height: 48)
        let img = NSImage(size: size, flipped: false) { r in
            let tinted = sym.copy() as! NSImage
            tinted.lockFocus()
            NSColor.white.set()
            NSRect(origin: .zero, size: tinted.size).fill(using: .sourceAtop)
            tinted.unlockFocus()
            let s = tinted.size
            tinted.draw(in: NSRect(x: (r.width - s.width) / 2, y: (r.height - s.height) / 2, width: s.width, height: s.height))
            return true
        }
        return img.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    private static func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)   // under the cards
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        return p
    }
}
