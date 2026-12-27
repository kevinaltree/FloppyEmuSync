// Floppy Emu Sync · Copyright (c) 2026 Kevin Altree · SPDX-License-Identifier: MIT
import AppKit

/// Animates the menu bar icon while a sync or import runs: the SD card glyph
/// with a small sync badge in its lower-right corner that turns. Frames are
/// template images, so they follow the menu bar's light/dark appearance.
/// With Reduce Motion on, the badge is shown without turning.
final class IconAnimator {
    private weak var button: NSStatusBarButton?
    private var timer: Timer?
    private var frame = 0
    private lazy var frames: [NSImage] = (0..<Self.count).map { Self.render(angle: -CGFloat($0) * 360 / CGFloat(Self.count)) }

    private static let count = 24          // frames per turn
    private static let interval = 1.2 / Double(count)   // one turn every 1.2 s

    init(button: NSStatusBarButton?) { self.button = button }

    var isRunning: Bool { timer != nil }

    func start() {
        guard timer == nil else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            button?.image = frames[0]
            timer = Timer(timeInterval: 3600, repeats: true) { _ in }   // marks "running"
            return
        }
        frame = 0
        button?.image = frames[0]
        let t = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)   // keep turning while the menu is open
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        frame = (frame + 1) % frames.count
        button?.image = frames[frame]
    }

    // Every state is drawn on the same canvas with the card in the same spot,
    // so the menu bar item never changes width and the card never moves when
    // the animation starts or stops.
    private static let canvas = NSSize(width: 18, height: 18)
    private static let glyphSize: CGFloat = 13   // the menu bar's usual symbol size

    /// The still icon: the card alone (idle), or a warning sign (failed).
    static func still(failed: Bool = false) -> NSImage {
        image(failed ? "Sync failed" : "Floppy Emu Sync") { _ in
            if failed {
                drawSymbol("exclamationmark.triangle", centeredIn: NSRect(origin: .zero, size: canvas))
            } else {
                drawCard()
            }
        }
    }

    /// One animation frame: the card, a knocked-out circle in its lower-right
    /// corner, and the sync arrows rotated by `angle` degrees inside it.
    static func render(angle: CGFloat) -> NSImage {
        image("Syncing") { ctx in
            drawCard()
            let r: CGFloat = 5
            let center = CGPoint(x: canvas.width - r - 0.5, y: r + 0.5)
            ctx.setBlendMode(.clear)
            ctx.fillEllipse(in: CGRect(x: center.x - r - 1, y: center.y - r - 1, width: 2 * r + 2, height: 2 * r + 2))
            ctx.setBlendMode(.normal)
            if let arrows = symbol("arrow.triangle.2.circlepath", 7.5, .bold) {
                let s = arrows.size
                ctx.saveGState()
                ctx.translateBy(x: center.x, y: center.y)
                ctx.rotate(by: angle * .pi / 180)
                arrows.draw(in: NSRect(x: -s.width / 2, y: -s.height / 2, width: s.width, height: s.height))
                ctx.restoreGState()
            }
        }
    }

    private static func drawCard() {
        guard let card = symbol("sdcard", glyphSize, .regular) else { return }
        let s = card.size   // 14 × 16 at 13 pt
        card.draw(in: NSRect(x: 1, y: (canvas.height - s.height) / 2, width: s.width, height: s.height))
    }

    private static func drawSymbol(_ name: String, centeredIn r: NSRect) {
        guard let img = symbol(name, glyphSize, .regular) else { return }
        let s = img.size
        img.draw(in: NSRect(x: r.midX - s.width / 2, y: r.midY - s.height / 2, width: s.width, height: s.height))
    }

    private static func symbol(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }

    private static func image(_ label: String, _ draw: @escaping (CGContext) -> Void) -> NSImage {
        let img = NSImage(size: canvas, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            draw(ctx)
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = label
        return img
    }
}
