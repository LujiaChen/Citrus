import AppKit
import QuartzCore
import SwiftUI

/// Zero-permission GPU-composited thick-crystal hollow ring powered by macOS 26/27's
/// native `NSGlassEffectView` pure optical variant (`_variant = 11`) + real SDF hollow
/// ring geometry (`_setPath:`) + tuned `CABackdropLayer` (`glassBackground`) optics
/// committed via `setValue(_:forKeyPath:)` so Core Animation pushes updates to WindowServer.
///
/// Every private selector and filter key is checked dynamically before invocation so
/// future macOS updates gracefully fall back to public SwiftUI `.glassEffect`.
@available(macOS 26.0, *)
struct NativeGlassView: NSViewRepresentable {
    var innerRadius: CGFloat
    var outerRadius: CGFloat

    static let isCustomCrystalSupported: Bool = {
        let probe = NSGlassEffectView(frame: .zero)
        return probe.responds(to: NSSelectorFromString("_setPath:"))
            && probe.responds(to: NSSelectorFromString("set_variant:"))
    }()

    func makeNSView(context: Context) -> CrystalRingGlassView {
        let view = CrystalRingGlassView()
        view.innerRadius = innerRadius
        view.outerRadius = outerRadius
        return view
    }

    func updateNSView(_ nsView: CrystalRingGlassView, context: Context) {
        if abs(nsView.innerRadius - innerRadius) > 0.1 || abs(nsView.outerRadius - outerRadius) > 0.1 {
            nsView.innerRadius = innerRadius
            nsView.outerRadius = outerRadius
        }
        nsView.scheduleCrystalTune()
    }
}

@available(macOS 26.0, *)
final class CrystalRingGlassView: NSGlassEffectView {
    private static let setPathSelector = NSSelectorFromString("_setPath:")
    private static let setVariantSelector = NSSelectorFromString("set_variant:")
    private static let setSubduedSelector = NSSelectorFromString("set_subduedState:")
    private static let setScrimSelector = NSSelectorFromString("set_scrimState:")

    private typealias SetPathFn = @convention(c) (AnyObject, Selector, CGPath?) -> Void

    var innerRadius: CGFloat = 0 {
        didSet { updateRingPath() }
    }
    var outerRadius: CGFloat = 0 {
        didSet { updateRingPath() }
    }

    private var lastPathBounds: CGRect = .zero
    private var lastInnerR: CGFloat = -1
    private var lastOuterR: CGFloat = -1
    private var didConfigureVariant = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        configureVariantIfNeeded()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        configureVariantIfNeeded()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        configureVariantIfNeeded()
        updateRingPath(force: true)
        scheduleCrystalTune()
    }

    override func layout() {
        super.layout()
        configureVariantIfNeeded()
        updateRingPath()
        scheduleCrystalTune()
    }

    private func configureVariantIfNeeded() {
        guard !didConfigureVariant else { return }
        didConfigureVariant = true
        contentView = nil
        // Variant 11 = pure optical glass:
        // - NO Loupe `SDFPortalLayer` displacementMap (-44.6pt sharp ghost copy!)
        // - NO `glassForeground` chromatic aberration rainbow fringe!
        // - Built-in `CASDFGradientEffect` (carved edge bevel) + `CASDFKeyFillHighlightEffect`
        //   (dual-wall specular highlight) + `glassBackground` inner & outer refraction.
        // Never assign `self.style` afterward or it resets `_variant` back to regular/clear.
        if responds(to: Self.setVariantSelector) {
            setValue(11, forKey: "_variant")
        }
        if responds(to: Self.setSubduedSelector) {
            setValue(0, forKey: "_subduedState")
        }
        if responds(to: Self.setScrimSelector) {
            setValue(0, forKey: "_scrimState")
        }
    }

    private func updateRingPath(force: Bool = false) {
        guard outerRadius > innerRadius, innerRadius > 0, bounds.width > 0, bounds.height > 0 else { return }
        guard force
            || bounds != lastPathBounds
            || abs(innerRadius - lastInnerR) > 0.1
            || abs(outerRadius - lastOuterR) > 0.1 else {
            return
        }
        lastPathBounds = bounds
        lastInnerR = innerRadius
        lastOuterR = outerRadius

        guard responds(to: Self.setPathSelector) else { return }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let path = CGMutablePath()
        // Two independent closed subpaths with opposite winding carve a true hollow torus
        // in WindowServer's `CASDFElementLayer` with opposing normals on outer & inner walls.
        path.move(to: CGPoint(x: center.x + outerRadius, y: center.y))
        path.addArc(center: center, radius: outerRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        path.closeSubpath()
        path.move(to: CGPoint(x: center.x + innerRadius, y: center.y))
        path.addArc(center: center, radius: innerRadius, startAngle: .pi * 2, endAngle: 0, clockwise: true)
        path.closeSubpath()

        let fn = unsafeBitCast(method(for: Self.setPathSelector), to: SetPathFn.self)
        fn(self, Self.setPathSelector, path)
    }

    private var tuneGeneration: Int = 0

    func scheduleCrystalTune() {
        tuneGeneration += 1
        let gen = tuneGeneration
        tuneGlassPipeline()
        // NSGlassEffectView mounts its internal _effectsViewIfExists / CABackdropLayer
        // sublayers slightly after its own layout() completes, so re-apply on the next
        // runloop turn and one frame later to guarantee tuned optics on first show.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.tuneGeneration == gen else { return }
            self.tuneGlassPipeline()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            guard let self, self.tuneGeneration == gen else { return }
            self.tuneGlassPipeline()
        }
    }

    private func tuneGlassPipeline() {
        guard let root = layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        Self.tuneLayerTree(root, ringWidth: max(outerRadius - innerRadius, 40))
        CATransaction.commit()
    }

    private static func setIfSupported(_ obj: AnyObject, key: String, value: Any) {
        let setter = "set" + key.prefix(1).uppercased() + key.dropFirst() + ":"
        if obj.responds(to: NSSelectorFromString(setter)) {
            obj.setValue(value, forKey: key)
        }
    }

    private static func setFilterKeyPath(
        layer: CALayer,
        filterName: String,
        inputKeys: Set<String>,
        key: String,
        value: Any
    ) {
        if inputKeys.contains(key) {
            // Use `layer.setValue(_:forKeyPath:)` instead of mutating CAFilter in-place so
            // Core Animation marks the layer dirty and commits the change to WindowServer.
            layer.setValue(value, forKeyPath: "filters.\(filterName).\(key)")
        }
    }

    private static func tuneLayerTree(_ layer: CALayer, ringWidth: CGFloat) {
        let className = String(describing: type(of: layer))
        let halfWidth = Double(ringWidth * 0.5)

        if className == "CABackdropLayer" {
            // Full Retina 1:1 backdrop sampling so curved edge reflections stay razor sharp.
            setIfSupported(layer, key: "scale", value: 1.0)

            for rawFilter in layer.filters ?? [] {
                let filter = rawFilter as AnyObject
                let name = (filter.value(forKey: "name") as? String) ?? ""
                let keys = Set((filter.value(forKey: "inputKeys") as? [String]) ?? [])

                if name == "glassBackground" {
                    // Dual-zone optics matching Tangerine:
                    // - Outer & inner curved walls (0–5pt inward): 0 blur, glossy liquid lens.
                    // - Interior under the buttons (>=16pt inward): smooth 7pt blur so text
                    //   behind the wheel diffuses instead of printing through sharply.
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputBlurRadius", value: 7.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputBlurDistance0", value: -16.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputBlurDistance1", value: -5.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputBlurOpacity0", value: 1.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputBlurOpacity1", value: 0.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputBlurOpacity2", value: 0.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputBlurOpacity3", value: 0.0)

                    // Natural inner + outer meniscus refraction without mirror-ghosting across the flat ring.
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputInnerRefractionAmount", value: -52.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputInnerRefractionHeight", value: min(16.0, halfWidth * 0.48))
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputOuterRefractionAmount", value: 10.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputOuterRefractionHeight", value: 14.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputRefractionOpacity", value: 0.0)

                    // Subtle cool silver-gray glass body tint (variant 11 defaults inputFaceOpacity=0).
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputFaceOpacity", value: 1.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputFaceColorMatrixWhite", value: 0.94)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputFaceColorMatrixBlack", value: 0.06)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputFaceColorMatrixSaturation", value: 1.12)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputFaceColorMatrixFillColor", value: CGColor(red: 0.88, green: 0.90, blue: 0.93, alpha: 0.14))

                    // Soft ring-shaped elevation shadow & carved inner-rim occlusion.
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputShadowOffset", value: NSValue(size: NSSize(width: 0, height: 6)))
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputShadowAmount", value: 55.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputShadowHeight", value: 0.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputShadowOpacity", value: 0.10)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputShadowRadius", value: 10.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputRingShadowOffset", value: 9.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputRingShadowStrokeWidth", value: 3.2)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputRingShadowBlurRadius", value: 4.5)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputRingShadowOpacity", value: 0.20)

                    // Internal specular edge response.
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputKeyFillHighlightAmount", value: 0.65)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputKeyFillHighlightHeight", value: 1.2)
                }
            }
        }

        if className == "CASDFLayer", layer.responds(to: NSSelectorFromString("effect")),
           let effect = layer.value(forKey: "effect") {
            let effectObj = effect as AnyObject
            let effectName = String(describing: type(of: effect))
            if effectName == "CASDFGradientEffect" {
                // Soften the built-in black bevel gradient into a refined cool-silver glass lip.
                layer.opacity = 0.42
            } else if effectName == "CASDFKeyFillHighlightEffect" {
                setIfSupported(effectObj, key: "keyColor", value: CGColor(red: 1, green: 1, blue: 1, alpha: 0.92))
                setIfSupported(effectObj, key: "fillColor", value: CGColor(red: 1, green: 1, blue: 1, alpha: 0.80))
                setIfSupported(effectObj, key: "keyHeight", value: 3.6)
                setIfSupported(effectObj, key: "fillHeight", value: 3.6)
                setIfSupported(effectObj, key: "keyAmount", value: 0.72)
                setIfSupported(effectObj, key: "fillAmount", value: 0.62)
                setIfSupported(effectObj, key: "keyAngle", value: -0.9)
                setIfSupported(effectObj, key: "fillAngle", value: 2.24)
                setIfSupported(effectObj, key: "curvature", value: 1.0)
                layer.opacity = 1.0
            }
        }

        for sub in layer.sublayers ?? [] {
            tuneLayerTree(sub, ringWidth: ringWidth)
        }
    }
}
