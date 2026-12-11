// On-screen alerts that float above everything (including full-screen apps), on
// whichever screen your mouse is on. Click-through, never steals focus.
//   .focus   phone: big card, top centre, red, with a red glow around the screen
//            edges. Stays up until you're back on track.
//   .away    looking away: same size and placement, but orange with an orange
//            glow (and its own sound), so the two never look alike.
//   .drift   running away on the Mac (distracting app, app-hopping): big purple
//            card with a purple glow.
//   .posture smaller amber card, bottom right, fades on its own. A deliberately
//            different style so you can tell it apart at a glance.
//   .info    neutral card (calibration, back-on-track), fades on its own.
import AppKit

final class Overlay {
    enum Style { case focus, away, drift, posture, info, good }

    private var card: NSPanel?
    private var glow: NSPanel?
    private var hideWork: DispatchWorkItem?
    private(set) var showingFocus = false
    /// The running-away (drift) card is up. Separate so camera "back on it" can't clear it.
    private(set) var showingDrift = false

    /// `on` pins the card to a screen (calibration); otherwise it follows your mouse.
    func show(_ style: Style, symbol: String, title: String, body: String, autoHide: Double? = nil, on pinned: NSScreen? = nil) {
        hideWork?.cancel()
        let screen = pinned ?? NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        let big = style == .focus || style == .away || style == .drift
        let size = big ? NSSize(width: 560, height: 120) : NSSize(width: 400, height: 84)
        let vf = screen.visibleFrame
        let origin = style == .posture
            ? NSPoint(x: vf.maxX - size.width - 24, y: vf.minY + 24)
            : NSPoint(x: vf.midX - size.width / 2, y: vf.maxY - size.height - 28)

        let panel = card ?? Overlay.panel()
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
        panel.contentView = Overlay.cardView(style: style, size: size, symbol: symbol, title: title, body: body)
        if card == nil || !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.25; panel.animator().alphaValue = 1 }
        }
        card = panel

        showingFocus = style == .focus || style == .away
        showingDrift = style == .drift
        if big { showGlow(on: screen, color: style == .away ? .systemOrange : style == .drift ? .systemPurple : .systemRed) } else { hideGlow() }

        if let secs = autoHide {
            let w = DispatchWorkItem { [weak self] in self?.hide() }
            hideWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + secs, execute: w)
        }
    }

    func hide() {
        hideWork?.cancel()
        showingFocus = false
        showingDrift = false
        hideGlow()
        guard let panel = card, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; panel.animator().alphaValue = 0 },
                                             completionHandler: { panel.orderOut(nil) })
    }

    private func showGlow(on screen: NSScreen, color: NSColor) {
        let g = glow ?? Overlay.panel()
        g.setFrame(screen.frame, display: false)
        g.contentView = GlowView(frame: NSRect(origin: .zero, size: screen.frame.size), color: color)
        if !g.isVisible { g.alphaValue = 0; g.orderFrontRegardless() }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.4; g.animator().alphaValue = 1 }
        glow = g
    }

    private func hideGlow() {
        guard let g = glow, g.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.4; g.animator().alphaValue = 0 },
                                             completionHandler: { g.orderOut(nil) })
    }

    private static func panel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .screenSaver
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        return p
    }

    private static func cardView(style: Style, size: NSSize, symbol: String, title: String, body: String) -> NSView {
        let accent: NSColor = switch style {
        case .focus: .systemRed
        case .away: .systemOrange
        case .drift: .systemPurple
        case .posture: .systemYellow
        case .info: .systemBlue
        case .good: .systemGreen
        }
        let big = style == .focus || style == .away || style == .drift
        let root = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        root.material = .hudWindow
        root.appearance = NSAppearance(named: .vibrantDark)
        root.state = .active
        root.blendingMode = .behindWindow
        root.wantsLayer = true
        root.layer?.cornerRadius = big ? 26 : 20
        root.layer?.masksToBounds = true
        root.layer?.borderWidth = big ? 2 : 1.5
        root.layer?.borderColor = accent.withAlphaComponent(0.85).cgColor

        let badge = big ? 72.0 : 50.0
        let pad = big ? 24.0 : 17.0
        let circle = NSView(frame: NSRect(x: pad, y: (size.height - badge) / 2, width: badge, height: badge))
        circle.wantsLayer = true
        circle.layer?.cornerRadius = badge / 2
        circle.layer?.backgroundColor = accent.cgColor
        root.addSubview(circle)

        let icon = NSImageView(frame: circle.bounds.insetBy(dx: badge * 0.2, dy: badge * 0.2))
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: badge * 0.42, weight: .bold))
        icon.contentTintColor = .white
        circle.addSubview(icon)

        let x = pad + badge + (big ? 20 : 14)
        let w = size.width - x - pad
        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: big ? 30 : 19, weight: .heavy)
        t.textColor = .white
        t.frame = NSRect(x: x, y: size.height / 2 + (big ? 2 : 1), width: w, height: big ? 38 : 25)
        root.addSubview(t)

        let b = NSTextField(wrappingLabelWithString: body)
        b.font = .systemFont(ofSize: big ? 15 : 13, weight: .medium)
        b.textColor = NSColor.white.withAlphaComponent(0.78)
        b.frame = NSRect(x: x, y: big ? 14 : 10, width: w, height: size.height / 2 - (big ? 14 : 10))
        root.addSubview(b)
        return root
    }
}

/// A soft coloured vignette around the screen edges that slowly pulses.
private final class GlowView: NSView {
    private let color: NSColor
    init(frame: NSRect, color: NSColor) {
        self.color = color
        super.init(frame: frame)
        wantsLayer = true
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1; pulse.toValue = 0.45; pulse.duration = 0.9
        pulse.autoreverses = true; pulse.repeatCount = .infinity
        layer?.add(pulse, forKey: "pulse")
    }
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirty: NSRect) {
        let depth = 70.0
        for i in 0..<Int(depth) {
            let a = pow(1 - Double(i) / depth, 2.2) * 0.55
            color.withAlphaComponent(a).setStroke()
            let path = NSBezierPath(rect: bounds.insetBy(dx: Double(i) + 0.5, dy: Double(i) + 0.5))
            path.lineWidth = 1
            path.stroke()
        }
    }
}
