import AppKit
import QuartzCore
import SwiftUI

/// Zero-permission GPU-composited thick-crystal hollow ring powered by macOS 26/27's
/// native `NSGlassEffectView` Loupe variant (`_variant = 20`) + real SDF hollow ring
/// geometry (`_setPath:`) + tuned `CABackdropLayer` (`glassBackground` / `glassForeground`)
/// optical parameters. Zero Screen Recording permission, 100% WindowServer GPU rendering.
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
        // Variant 20 = Loupe (full Retina scale=1, zero blur, CASDFGlassDisplacementEffect,
        // glassForeground chromatic aberration). Never assign `self.style` afterward or it
        // resets `_variant` back to regular/clear.
        if responds(to: Self.setVariantSelector) {
            setValue(20, forKey: "_variant")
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

    private static func setFilterKey(_ filter: AnyObject, inputKeys: Set<String>, key: String, value: Any) {
        if inputKeys.contains(key) {
            filter.setValue(value, forKey: key)
        }
    }

    private static func tuneLayerTree(_ layer: CALayer, ringWidth: CGFloat) {
        let className = String(describing: type(of: layer))
        let halfWidth = Double(ringWidth * 0.5)

        if className == "CABackdropLayer" {
            // Full Retina 1:1 backdrop sampling so details behind the glass stay razor sharp.
            setIfSupported(layer, key: "scale", value: 1.0)

            for rawFilter in layer.filters ?? [] {
                let filter = rawFilter as AnyObject
                let name = (filter.value(forKey: "name") as? String) ?? ""
                let keys = Set((filter.value(forKey: "inputKeys") as? [String]) ?? [])

                if name == "glassBackground" {
                    // Dual-zone optics matching Tangerine:
                    // - Outer & inner curved walls (0–5pt from edge): 0 blur, razor-sharp liquid lens.
                    // - Flat interior under the buttons (>=14pt inward): soft 9pt blur that diffuses
                    //   underlying text into smooth clouds instead of printing sharp letters through.
                    setFilterKey(filter, inputKeys: keys, key: "inputBlurRadius", value: 9.0)
                    setFilterKey(filter, inputKeys: keys, key: "inputBlurDistance0", value: -14.0)
                    setFilterKey(filter, inputKeys: keys, key: "inputBlurDistance1", value: -5.0)
                    setFilterKey(filter, inputKeys: keys, key: "inputBlurOpacity0", value: 1.0)
                    setFilterKey(filter, inputKeys: keys, key: "inputBlurOpacity1", value: 0.0)
                    setFilterKey(filter, inputKeys: keys, key: "inputBlurOpacity2", value: 0.0)
                    setFilterKey(filter, inputKeys: keys, key: "inputBlurOpacity3", value: 0.0)

                    // Concentrate refraction into the narrow curved outer & inner bevels.
                    setFilterKey(filter, inputKeys: keys, key: "inputInnerRefractionAmount", value: -72.0)
                    setFilterKey(filter, inputKeys: keys, key: "inputInnerRefractionHeight", value: min(16.0, halfWidth * 0.50))
                    setFilterKey(filter, inputKeys: keys, key: "inputOuterRefractionAmount", value: 8.0)
                    setFilterKey(filter, inputKeys: keys, key: "inputOuterRefractionHeight", value: 12.0)
                    setFilterKey(filter, inputKeys: keys, key: "inputRefractionOpacity", value: 0.0)

                    // Cool silver-gray crystal body tint so the glass tray has clear sculpted volume
                    // against white Finder windows (matching Tangerine's ~RGB 225-230 glass base).
                    setFilterKey(filter, inputKeys: keys, key: "inputFaceColorMatrixWhite", value: 0.94)
                    setFilterKey(filter, inputKeys: keys, key: "inputFaceColorMatrixBlack", value: 0.08)
                    setFilterKey(filter, inputKeys: keys, key: "inputFaceColorMatrixSaturation", value: 1.15)
                    setFilterKey(filter, inputKeys: keys, key: "inputFaceColorMatrixFillColor", value: CGColor(red: 0.88, green: 0.90, blue: 0.93, alpha: 0.14))

                    // Carved ring elevation shadow & deeper inner-rim ambient occlusion.
                    setFilterKey(filter, inputKeys: keys, key: "inputShadowOffset", value: NSValue(size: NSSize(width: 0, height: 6)))
                    setFilterKey(filter, inputKeys: keys, key: "inputShadowAmount", value: 55.0)
                    setFilterKey(filter, inputKeys: keys, key: "inputShadowHeight", value: 0.0)
                    setFilterKey(filter, inputKeys: keys, key: "inputShadowOpacity", value: 0.11)
                    setFilterKey(filter, inputKeys: keys, key: "inputShadowRadius", value: 11.0)
                    setFilterKey(filter, inputKeys: keys, key: "inputRingShadowOffset", value: 9.0)
                    setFilterKey(filter, inputKeys: keys, key: "inputRingShadowStrokeWidth", value: 3.5)
                    setFilterKey(filter, inputKeys: keys, key: "inputRingShadowBlurRadius", value: 5.0)
                    setFilterKey(filter, inputKeys: keys, key: "inputRingShadowOpacity", value: 0.22)

                    // Internal specular edge response.
                    setFilterKey(filter, inputKeys: keys, key: "inputKeyFillHighlightAmount", value: 0.68)
                    setFilterKey(filter, inputKeys: keys, key: "inputKeyFillHighlightHeight", value: 1.3)
                } else if name == "glassForeground" {
                    // Barely perceptible optical edge polish (no rainbow fringing).
                    setFilterKey(filter, inputKeys: keys, key: "inputAberrationAmount", value: 0.15)
                    setFilterKey(filter, inputKeys: keys, key: "inputAberrationHeight", value: 0.0)
                    setFilterKey(filter, inputKeys: keys, key: "inputAberrationOffset", value: min(9.0, halfWidth * 0.28))
                    setFilterKey(filter, inputKeys: keys, key: "inputEdgeStart", value: 0.0)
                    setFilterKey(filter, inputKeys: keys, key: "inputEdgeEnd", value: -min(12.0, halfWidth * 0.36))
                    setFilterKey(filter, inputKeys: keys, key: "inputEdgeOpacityEnd", value: 1.0)
                }
            }
        }

        if className == "CASDFLayer", layer.responds(to: NSSelectorFromString("effect")),
           let effect = layer.value(forKey: "effect") {
            let effectObj = effect as AnyObject
            let effectName = String(describing: type(of: effect))
            if effectName == "CASDFGlassDisplacementEffect" {
                setIfSupported(effectObj, key: "height", value: min(14.0, halfWidth * 0.45))
                setIfSupported(effectObj, key: "curvature", value: 0.95)
            } else if effectName == "CASDFKeyFillHighlightEffect" {
                setIfSupported(effectObj, key: "keyColor", value: CGColor(red: 1, green: 1, blue: 1, alpha: 0.94))
                setIfSupported(effectObj, key: "fillColor", value: CGColor(red: 1, green: 1, blue: 1, alpha: 0.82))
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
