import AppKit
import SwiftUI

/// An SF Symbol that spins or pulses in Core Animation. A `TimelineView` in the Dock lays the
/// whole Dock out again on every frame, for as long as Claude is working.
struct AnimatedSymbol: View {
    enum Motion { case spin, pulse }

    let name: String
    let pointSize: CGFloat
    let color: Color
    let motion: Motion

    var body: some View {
        SymbolLayer(name: name, pointSize: pointSize, color: NSColor(color), motion: motion)
            .frame(width: pointSize + 6, height: pointSize + 6)
            .accessibilityHidden(true)
    }
}

private struct SymbolLayer: NSViewRepresentable {
    let name: String
    let pointSize: CGFloat
    let color: NSColor
    let motion: AnimatedSymbol.Motion

    func makeNSView(context: Context) -> SymbolLayerView { SymbolLayerView() }

    func updateNSView(_ view: SymbolLayerView, context: Context) {
        view.show(name: name, pointSize: pointSize, color: color, motion: motion)
    }
}

private final class SymbolLayerView: NSView {
    private let symbol = CALayer()
    private var image: NSImage?
    private var shown: String?
    private var motion = AnimatedSymbol.Motion.spin

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(symbol)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Clicks belong to the SwiftUI view around it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(name: String, pointSize: CGFloat, color: NSColor, motion: AnimatedSymbol.Motion) {
        let key = "\(name) \(pointSize) \(color) \(motion)"
        guard key != shown else { return }
        shown = key
        self.motion = motion
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        draw()
        animate()
    }

    override func layout() {
        super.layout()
        draw()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        draw()
    }

    /// Core Animation drops animations of layers that leave the window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { animate() }
    }

    private func draw() {
        let scale = window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        symbol.contentsScale = scale
        symbol.contents = image?.layerContents(forContentsScale: scale)
        symbol.bounds = CGRect(origin: .zero, size: image?.size ?? .zero)
        symbol.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    private func animate() {
        let animation: CABasicAnimation
        switch motion {
        case .spin:
            animation = CABasicAnimation(keyPath: "transform.rotation.z")
            animation.fromValue = 0
            animation.toValue = -2 * Double.pi
            animation.duration = 4
        case .pulse:
            animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = 0.55
            animation.toValue = 1
            animation.duration = 0.5
            animation.autoreverses = true
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        }
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        symbol.removeAllAnimations()
        symbol.add(animation, forKey: "motion")
    }
}
