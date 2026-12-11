// A clickable question card ("Is this work?"). Unlike the alert overlay it takes
// clicks, but it never activates Committed or steals your keyboard focus.
import AppKit
import SwiftUI

final class Asker {
    private final class Panel: NSPanel { override var canBecomeKey: Bool { true } }
    private var panel: Panel?
    private var expire: DispatchWorkItem?
    private var answer: ((Int?) -> Void)?
    private(set) var key: String?

    var isShowing: Bool { panel?.isVisible ?? false }

    /// Shows the question; `answer` gets the chosen button index, or nil if it timed out.
    func ask(key: String, symbol: String, title: String, detail: String, buttons: [String],
             timeout: Double = 90, answer: @escaping (Int?) -> Void) {
        finish(nil)
        self.key = key
        self.answer = answer
        let size = NSSize(width: 520, height: buttons.count > 2 ? 186 : 160)
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        let vf = screen.visibleFrame
        let p = panel ?? {
            let p = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .screenSaver
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
            p.hidesOnDeactivate = false; p.becomesKeyOnlyIfNeeded = true
            return p
        }()
        p.setFrame(NSRect(x: vf.midX - size.width / 2, y: vf.maxY - size.height - 28, width: size.width, height: size.height), display: false)
        p.contentView = NSHostingView(rootView: AskView(symbol: symbol, title: title, detail: detail, buttons: buttons) { [weak self] i in
            self?.finish(i)
        }.frame(width: size.width, height: size.height))
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; p.animator().alphaValue = 1 }
        panel = p
        let w = DispatchWorkItem { [weak self] in self?.finish(nil) }
        expire = w
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: w)
    }

    func dismiss() { finish(nil) }

    private func finish(_ choice: Int?) {
        expire?.cancel(); expire = nil
        let cb = answer
        answer = nil; key = nil
        if let p = panel, p.isVisible {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; p.animator().alphaValue = 0 }, completionHandler: { p.orderOut(nil) })
        }
        cb?(choice)
    }
}

private struct AskView: View {
    let symbol: String, title: String, detail: String, buttons: [String]
    let choose: (Int) -> Void
    private let purple = Color(red: 0.70, green: 0.45, blue: 1.0)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 46, height: 46).background(Circle().fill(purple))
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 19, weight: .heavy))
                    Text(detail).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.75))
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                Spacer()
                ForEach(Array(buttons.enumerated()), id: \.offset) { i, b in
                    Button { choose(i) } label: {
                        Text(b).font(.system(size: 12.5, weight: .bold))
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(Capsule().fill(i == 0 ? purple : Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(.white)
        .background(RoundedRectangle(cornerRadius: 22).fill(Color(red: 0.09, green: 0.08, blue: 0.12).opacity(0.97)))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(purple.opacity(0.8), lineWidth: 1.5))
        .environment(\.colorScheme, .dark)
    }
}
