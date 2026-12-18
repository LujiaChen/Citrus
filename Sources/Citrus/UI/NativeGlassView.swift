import AppKit
import SwiftUI

/// Direct wrapper around Apple's native AppKit `NSGlassEffectView` (macOS 26+/27+).
/// Supports an optional `innerHoleRadius` using an `.evenOdd` CAShapeLayer mask so the
/// glass renders as a TRUE hollow ring with real GPU-composited optical refraction.
@available(macOS 26.0, *)
struct NativeGlassView: NSViewRepresentable {
    var style: NSGlassEffectView.Style = .clear
    var cornerRadius: CGFloat = 0
    var tintColor: NSColor? = nil
    var innerHoleRadius: CGFloat = 0
    var interactive: Bool = false

    func makeNSView(context: Context) -> MaskedGlassEffectView {
        let view = MaskedGlassEffectView()
        view.style = style
        view.cornerRadius = cornerRadius
        view.tintColor = tintColor
        view.innerHoleRadius = innerHoleRadius
        if #available(macOS 27.0, *) {
            view.effectIsInteractive = interactive
        }
        return view
    }

    func updateNSView(_ nsView: MaskedGlassEffectView, context: Context) {
        if nsView.style != style { nsView.style = style }
        if abs(nsView.cornerRadius - cornerRadius) > 0.1 { nsView.cornerRadius = cornerRadius }
        if nsView.tintColor != tintColor { nsView.tintColor = tintColor }
        if abs(nsView.innerHoleRadius - innerHoleRadius) > 0.1 {
            nsView.innerHoleRadius = innerHoleRadius
            nsView.needsLayout = true
        }
        if #available(macOS 27.0, *) {
            if nsView.effectIsInteractive != interactive {
                nsView.effectIsInteractive = interactive
            }
        }
    }
}

@available(macOS 26.0, *)
final class MaskedGlassEffectView: NSGlassEffectView {
    var innerHoleRadius: CGFloat = 0 {
        didSet { updateMask() }
    }

    override func layout() {
        super.layout()
        updateMask()
    }

    private func updateMask() {
        wantsLayer = true
        guard innerHoleRadius > 0, bounds.width > 0, bounds.height > 0 else {
            layer?.mask = nil
            return
        }
        let path = CGMutablePath()
        // Outer circle matching the full bounds
        path.addEllipse(in: bounds)
        // Inner cutout hole punched right through the center
        let cx = bounds.midX
        let cy = bounds.midY
        let holeRect = CGRect(
            x: cx - innerHoleRadius,
            y: cy - innerHoleRadius,
            width: innerHoleRadius * 2,
            height: innerHoleRadius * 2
        )
        path.addEllipse(in: holeRect)

        let maskLayer = CAShapeLayer()
        maskLayer.fillRule = .evenOdd
        maskLayer.path = path
        layer?.mask = maskLayer
    }
}
