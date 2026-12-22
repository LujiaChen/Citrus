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
    var isDark: Bool = false
    /// Dark Mode only: per-wedge outlines, centred on (0, 0) with y pointing down.
    /// When set, the glass takes the shape of the wedges instead of one ring.
    var wedgePath: CGPath? = nil

    static let isCustomCrystalSupported: Bool = {
        let probe = NSGlassEffectView(frame: .zero)
        return probe.responds(to: NSSelectorFromString("_setPath:"))
            && probe.responds(to: NSSelectorFromString("set_variant:"))
    }()

    func makeNSView(context: Context) -> CrystalRingGlassView {
        let view = CrystalRingGlassView()
        view.innerRadius = innerRadius
        view.outerRadius = outerRadius
        view.isDark = isDark
        view.wedgePath = wedgePath
        return view
    }

    func updateNSView(_ nsView: CrystalRingGlassView, context: Context) {
        if abs(nsView.innerRadius - innerRadius) > 0.1
            || abs(nsView.outerRadius - outerRadius) > 0.1
            || nsView.isDark != isDark {
            nsView.innerRadius = innerRadius
            nsView.outerRadius = outerRadius
            nsView.isDark = isDark
        }
        if nsView.wedgePath != wedgePath {
            nsView.wedgePath = wedgePath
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
    var isDark: Bool = false
    var wedgePath: CGPath? {
        didSet {
            lastTunedBackdropID = nil
            updateRingPath(force: true)
        }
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
        let fn = unsafeBitCast(method(for: Self.setPathSelector), to: SetPathFn.self)
        if let wedgePath {
            // SwiftUI paths are y-down; an unflipped view is y-up.
            var transform = isFlipped
                ? CGAffineTransform(translationX: bounds.midX, y: bounds.midY)
                : CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: bounds.midX, ty: bounds.midY)
            if let placed = wedgePath.copy(using: &transform) {
                fn(self, Self.setPathSelector, placed)
                return
            }
        }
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

        fn(self, Self.setPathSelector, path)
    }

    private var tuneGeneration: Int = 0
    private var tuneAttemptsWithoutBackdrop: Int = 0
    private var lastTunedBackdropID: ObjectIdentifier?
    private var lastTunedRingWidth: CGFloat = -1
    private var lastTunedSublayerCount: Int = -1
    private var lastTunedIsDark: Bool? = nil

    func scheduleCrystalTune() {
        let ringWidth = max(outerRadius - innerRadius, 40)
        if let root = layer,
           let backdrop = Self.findBackdropLayer(in: root) {
            tuneAttemptsWithoutBackdrop = 0
            let backdropID = ObjectIdentifier(backdrop)
            let subCount = root.sublayers?.count ?? 0
            if lastTunedBackdropID == backdropID
                && abs(lastTunedRingWidth - ringWidth) <= 0.1
                && lastTunedSublayerCount == subCount
                && lastTunedIsDark == isDark {
                return
            }
        } else {
            tuneAttemptsWithoutBackdrop += 1
            if tuneAttemptsWithoutBackdrop > 6 {
                return
            }
        }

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
        let ringWidth = max(outerRadius - innerRadius, 40)
        let backdropID = Self.findBackdropLayer(in: root).map { ObjectIdentifier($0) }
        let subCount = root.sublayers?.count ?? 0

        if let backdropID,
           lastTunedBackdropID == backdropID,
           abs(lastTunedRingWidth - ringWidth) <= 0.1,
           lastTunedSublayerCount == subCount,
           lastTunedIsDark == isDark {
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        Self.tuneLayerTree(root, ringWidth: ringWidth, isDark: isDark)
        CATransaction.commit()

        if let backdropID {
            lastTunedBackdropID = backdropID
            lastTunedRingWidth = ringWidth
            lastTunedSublayerCount = subCount
            lastTunedIsDark = isDark
        }
    }

    private static func findBackdropLayer(in layer: CALayer) -> CALayer? {
        if String(describing: type(of: layer)) == "CABackdropLayer" {
            return layer
        }
        for sub in layer.sublayers ?? [] {
            if let found = findBackdropLayer(in: sub) {
                return found
            }
        }
        return nil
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

    private static func tuneLayerTree(_ layer: CALayer, ringWidth: CGFloat, isDark: Bool) {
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
                    // Keep the curved outer & inner walls 100% razor sharp and crystal clear,
                    // with only a subtle 2pt softness deep inside so text glows gently instead
                    // of turning the glass opaque or milky.
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputBlurRadius", value: 2.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputBlurDistance0", value: -18.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputBlurDistance1", value: -6.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputBlurOpacity0", value: 0.55)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputBlurOpacity1", value: 0.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputBlurOpacity2", value: 0.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputBlurOpacity3", value: 0.0)

                    // Pronounced thick-crystal inner + outer meniscus refraction (no Loupe ghosting).
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputInnerRefractionAmount", value: -64.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputInnerRefractionHeight", value: min(isDark ? 12.0 : 20.0, halfWidth * 0.58))
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputOuterRefractionAmount", value: 14.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputOuterRefractionHeight", value: 16.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputRefractionOpacity", value: 0.0)

                    // Minimal crystal body tint (variant 11 defaults faceOp=0; 0.25 adds subtle depth
                    // without washing out underlying Finder blues & photos).
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputFaceOpacity", value: isDark ? 0.26 : 0.25)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputFaceColorMatrixWhite", value: 1.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputFaceColorMatrixBlack", value: 0.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputFaceColorMatrixSaturation", value: isDark ? 1.15 : 1.25)
                    setFilterKeyPath(
                        layer: layer,
                        filterName: name,
                        inputKeys: keys,
                        key: "inputFaceColorMatrixFillColor",
                        value: isDark
                            ? CGColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 0.30)
                            : CGColor(red: 0.90, green: 0.93, blue: 0.96, alpha: 0.06)
                    )

                    // Soft ring-shaped elevation shadow & crisp inner-rim occlusion.
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputShadowOffset", value: NSValue(size: NSSize(width: 0, height: 6)))
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputShadowAmount", value: 55.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputShadowHeight", value: 0.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputShadowOpacity", value: isDark ? 0.45 : 0.08)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputShadowRadius", value: 10.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputRingShadowOffset", value: 9.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputRingShadowStrokeWidth", value: 3.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputRingShadowBlurRadius", value: 4.0)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputRingShadowOpacity", value: isDark ? 0.58 : 0.16)

                    // Internal specular edge response.
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputKeyFillHighlightAmount", value: isDark ? 0.36 : 0.65)
                    setFilterKeyPath(layer: layer, filterName: name, inputKeys: keys, key: "inputKeyFillHighlightHeight", value: isDark ? 1.0 : 1.2)
                }
            }
        }

        if className == "CASDFLayer", layer.responds(to: NSSelectorFromString("effect")),
           let effect = layer.value(forKey: "effect") {
            let effectObj = effect as AnyObject
            let effectName = String(describing: type(of: effect))
            if effectName == "CASDFGradientEffect" {
                layer.opacity = isDark ? 0.14 : 0.34
            } else if effectName == "CASDFKeyFillHighlightEffect" {
                setIfSupported(effectObj, key: "keyColor", value: CGColor(red: 1, green: 1, blue: 1, alpha: isDark ? 0.22 : 0.92))
                setIfSupported(effectObj, key: "fillColor", value: CGColor(red: 1, green: 1, blue: 1, alpha: isDark ? 0.10 : 0.80))
                setIfSupported(effectObj, key: "keyHeight", value: isDark ? 2.0 : 3.6)
                setIfSupported(effectObj, key: "fillHeight", value: isDark ? 2.0 : 3.6)
                setIfSupported(effectObj, key: "keyAmount", value: isDark ? 0.60 : 0.72)
                setIfSupported(effectObj, key: "fillAmount", value: isDark ? 0.18 : 0.62)
                setIfSupported(effectObj, key: "keyAngle", value: -0.9)
                setIfSupported(effectObj, key: "fillAngle", value: 2.24)
                setIfSupported(effectObj, key: "curvature", value: 1.0)
                layer.opacity = 1.0
            }
        }

        for sub in layer.sublayers ?? [] {
            tuneLayerTree(sub, ringWidth: ringWidth, isDark: isDark)
        }
    }
}
