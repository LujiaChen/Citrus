import AppKit
import QuartzCore
import SwiftUI

/// Optics for one piece of clear glass. Lengths are points on a 370 pt wheel.
///
/// The values were fitted by rendering this view over a known test pattern and minimising the pixel
/// difference to screenshots of the reference wheel, in each appearance, over the same pattern, so
/// tune them the same way (`scripts/fit_glass.sh`) rather than one at a time by eye.
struct LensOptics: Equatable {
    var innerRefraction: (amount: Double, height: Double)
    var outerRefraction: (amount: Double, height: Double) = (0, 0)
    var refractionDistance: (Double, Double) = (0, 0)
    var refractionOpacity = 0.0
    var blur: Double
    var blurOpacity: Double
    var blurDistance: (Double, Double) = (0, 0)
    /// Where black and white behind the glass end up, which tints it.
    var tint: (black: Double, white: Double)
    var saturation: Double
    /// Lit lip that follows the outline. `angle` is in radians, `level` is its grey from black to white.
    var lip: (strength: Double, width: Double, angle: Double, fill: Double)
    var lipLevel = 1.0
    var bevel = 0.0

    static func == (a: LensOptics, b: LensOptics) -> Bool { String(describing: a) == String(describing: b) }

    static func wedge(dark: Bool) -> LensOptics {
        dark ? LensOptics(
            innerRefraction: (-49.1, 26.3), blur: 0.85, blurOpacity: 0.98,
            tint: (0.139, 0.892), saturation: 1.12, lip: (0.45, 1.3, 0, 1.485))
        : LensOptics(
            innerRefraction: (-49.1, 26.3), outerRefraction: (38.5, 31.6), blur: 0.7, blurOpacity: 1,
            tint: (0.456, 0.983), saturation: 1.08, lip: (0.458, 1.3, 0, 0.884), lipLevel: 0.8, bevel: 0.072)
    }

    static func ring(dark: Bool) -> LensOptics {
        dark ? LensOptics(
            innerRefraction: (-84.7, 29.3), blur: 0.6, blurOpacity: 0.6,
            tint: (0.066, 0.522), saturation: 0.55, lip: (0.44, 1.48, 0.04, 1.42))
        : LensOptics(
            innerRefraction: (-87, 29.7), blur: 0.35, blurOpacity: 0.41, blurDistance: (0, 9.4),
            tint: (0.257, 0.82), saturation: 0.66, lip: (0.55, 1.3, 0.04, 0.89))
    }

    static func pill(dark: Bool) -> LensOptics {
        dark ? LensOptics(
            innerRefraction: (-30.1, 10.7), outerRefraction: (22.8, 6), refractionDistance: (-9, -3), refractionOpacity: 0.24,
            blur: 0.95, blurOpacity: 0.86, tint: (0.123, 0.766), saturation: 0.99, lip: (0.245, 1.3, 0.47, 0))
        : LensOptics(
            innerRefraction: (-28, 13), outerRefraction: (40, 20), refractionDistance: (-9, -7.65), refractionOpacity: 0.27,
            blur: 0.4, blurOpacity: 0.85, tint: (0.34, 0.95), saturation: 0.9, lip: (0.7, 1.88, 0.2, 0.4))
    }

    /// Whether this system lets glass take an arbitrary outline.
    @MainActor static var isSupported: Bool {
        if #available(macOS 26.0, *) { return NativeGlassView.isCustomCrystalSupported }
        return false
    }
}

/// Clear glass in an arbitrary outline that bends what is behind the window. Uses the same private
/// `NSGlassEffectView` path API as `NativeGlassView`, so check `isCustomCrystalSupported` first.
@available(macOS 26.0, *)
struct LensGlassView: NSViewRepresentable {
    /// Outline centred on the origin, y pointing down as in SwiftUI.
    let outline: CGPath
    let optics: LensOptics
    let scale: CGFloat

    func makeNSView(context: Context) -> LensView { LensView() }

    func updateNSView(_ view: LensView, context: Context) {
        view.update(outline: outline, optics: optics, scale: Double(scale))
    }

    @MainActor final class LensView: NSGlassEffectView {
        private var outline: CGPath?
        private var optics: LensOptics?
        private var scale = 1.0

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            // Variant 11 is the plain optical material; assigning `style` afterwards would reset it.
            for (selector, key, value) in [("set_variant:", "_variant", 11), ("set_subduedState:", "_subduedState", 0), ("set_scrimState:", "_scrimState", 0)]
            where responds(to: NSSelectorFromString(selector)) {
                setValue(value, forKey: key)
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        func update(outline: CGPath, optics: LensOptics, scale: Double) {
            guard self.outline != outline || self.optics != optics || self.scale != scale else { return }
            self.outline = outline
            self.optics = optics
            self.scale = scale
            applySoon()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applySoon()
        }

        override func layout() {
            super.layout()
            applySoon()
        }

        /// The effect layers mount a little after layout, so apply a few times.
        private func applySoon() {
            apply()
            for delay in [0.0, 0.02, 0.1, 0.3] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.apply() }
            }
        }

        private func apply() {
            guard let outline, bounds.width > 0 else { return }
            let selector = NSSelectorFromString("_setPath:")
            guard responds(to: selector) else { return }
            var toView = CGAffineTransform(a: 1, b: 0, c: 0, d: isFlipped ? 1 : -1, tx: bounds.midX, ty: bounds.midY)
            typealias SetPath = @convention(c) (AnyObject, Selector, CGPath?) -> Void
            unsafeBitCast(method(for: selector), to: SetPath.self)(self, selector, outline.copy(using: &toView))
            guard let layer else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            tune(layer)
            CATransaction.commit()
        }

        private func tune(_ layer: CALayer) {
            guard let optics else { return }
            let kind = String(describing: type(of: layer))
            if kind == "CABackdropLayer" {
                tuneBackdrop(layer, optics)
            } else if kind == "CASDFLayer", layer.responds(to: NSSelectorFromString("effect")),
                      let effect = layer.value(forKey: "effect") as? NSObject {
                switch String(describing: type(of: effect)) {
                case "CASDFGradientEffect":
                    layer.opacity = Float(optics.bevel)
                case "CASDFKeyFillHighlightEffect":
                    // Core Animation only commits a changed effect when a new object is assigned.
                    guard effect.conforms(to: NSCopying.self), let lit = effect.copy() as? NSObject else { break }
                    let strength = optics.lip.strength, width = optics.lip.width * scale, angle = optics.lip.angle
                    let level = optics.lipLevel
                    let values: [(String, Any)] = [
                        ("keyColor", CGColor(red: level, green: level, blue: level, alpha: strength)),
                        ("fillColor", CGColor(red: level, green: level, blue: level, alpha: min(1, strength * optics.lip.fill))),
                        ("keyHeight", width), ("fillHeight", width),
                        ("keyAmount", strength), ("fillAmount", strength * 0.6),
                        ("keyAngle", angle), ("fillAngle", angle + Double.pi), ("curvature", 1.0),
                    ]
                    for (key, value) in values where lit.responds(to: NSSelectorFromString("set" + key.prefix(1).uppercased() + key.dropFirst() + ":")) {
                        lit.setValue(value, forKey: key)
                    }
                    layer.setValue(lit, forKey: "effect")
                    layer.opacity = 1
                default:
                    break
                }
            }
            layer.sublayers?.forEach(tune)
        }

        private func tuneBackdrop(_ layer: CALayer, _ optics: LensOptics) {
            if layer.responds(to: NSSelectorFromString("setScale:")) {
                layer.setValue(1.0, forKey: "scale")
            }
            for case let filter as NSObject in layer.filters ?? [] {
                guard filter.value(forKey: "name") as? String == "glassBackground" else { continue }
                let supported = Set((filter.value(forKey: "inputKeys") as? [String]) ?? [])
                // Everything the material would otherwise add by default is set to zero.
                let values: [String: Double] = [
                    "inputInnerRefractionAmount": optics.innerRefraction.amount * scale,
                    "inputInnerRefractionHeight": optics.innerRefraction.height * scale,
                    "inputOuterRefractionAmount": optics.outerRefraction.amount * scale,
                    "inputOuterRefractionHeight": optics.outerRefraction.height * scale,
                    "inputRefractionDistance0": optics.refractionDistance.0 * scale,
                    "inputRefractionDistance1": optics.refractionDistance.1 * scale,
                    "inputRefractionOpacity": optics.refractionOpacity,
                    "inputBlurRadius": optics.blur * scale,
                    "inputBlurOpacity0": optics.blurOpacity,
                    "inputBlurOpacity1": 0, "inputBlurOpacity2": 0, "inputBlurOpacity3": 0,
                    "inputBlurDistance0": optics.blurDistance.0 * scale,
                    "inputBlurDistance1": optics.blurDistance.1 * scale,
                    "inputFaceOpacity": 1,
                    "inputFaceColorMatrixBlack": optics.tint.black,
                    "inputFaceColorMatrixWhite": optics.tint.white,
                    "inputFaceColorMatrixSaturation": optics.saturation,
                    "inputKeyFillHighlightAmount": 0, "inputKeyFillHighlightHeight": 0,
                    "inputShadowOpacity": 0, "inputBleedOpacity": 0,
                ]
                for (key, value) in values where supported.contains(key) {
                    layer.setValue(value, forKeyPath: "filters.glassBackground.\(key)")
                }
            }
        }
    }
}
