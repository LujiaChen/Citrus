import SwiftUI
import AppKit

/// Seamless two-subpath hollow ring using opposite winding rules so SwiftUI's
/// native Liquid Glass SDF pipeline (`CASDFElementLayer`) carves a real center
/// hole and computes refraction normals on BOTH the outer rim and inner wall.
struct AnnularRingShape: Shape {
    let innerRadius: CGFloat
    let outerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        path.move(to: CGPoint(x: center.x + outerRadius, y: center.y))
        path.addArc(center: center, radius: outerRadius, startAngle: .degrees(0), endAngle: .degrees(360), clockwise: false)
        path.closeSubpath()
        path.move(to: CGPoint(x: center.x + innerRadius, y: center.y))
        path.addArc(center: center, radius: innerRadius, startAngle: .degrees(360), endAngle: .degrees(0), clockwise: true)
        path.closeSubpath()
        return path
    }
}

struct AnnularWedgeShape: Shape {
    let startAngle: Angle
    let endAngle: Angle
    let innerRadius: CGFloat
    let outerRadius: CGFloat
    var outerCornerRadius: CGFloat = 0
    var innerCornerRadius: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let sRad = startAngle.radians
        let eRad = endAngle.radians
        let span = eRad - sRad

        if span >= (.pi * 2 - 0.01) || (outerCornerRadius <= 0 && innerCornerRadius <= 0) {
            var path = Path()
            path.addArc(center: center, radius: outerRadius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
            path.addArc(center: center, radius: innerRadius, startAngle: endAngle, endAngle: startAngle, clockwise: true)
            path.closeSubpath()
            return path
        }

        // Exact G1-continuous circular-arc fillets on all four corners so wedges match
        // Tangerine's plush liquid-rounded geometry with flared crystal valleys between slices.
        let band = max(outerRadius - innerRadius, 1)
        let sinHalf = sin(min(span * 0.46, .pi * 0.46))
        let maxOuterByAngle = outerRadius * sinHalf / (1.0 + sinHalf)
        let maxInnerByAngle = innerRadius * sinHalf / max(1.0 - sinHalf, 0.001)
        let outerCR = max(0, min(outerCornerRadius, maxOuterByAngle, band * 0.34))
        let innerCR = max(0, min(innerCornerRadius, maxInnerByAngle, band * 0.24))

        let oDelta = asin(min(0.999, Double(outerCR / max(outerRadius - outerCR, 0.001))))
        let iDelta = asin(min(0.999, Double(innerCR / max(innerRadius + innerCR, 0.001))))

        func pt(_ r: CGFloat, _ a: Double) -> CGPoint {
            CGPoint(x: center.x + r * CGFloat(cos(a)), y: center.y + r * CGFloat(sin(a)))
        }

        let oStartCenter = pt(outerRadius - outerCR, sRad + oDelta)
        let oEndCenter = pt(outerRadius - outerCR, eRad - oDelta)
        let iEndCenter = pt(innerRadius + innerCR, eRad - iDelta)
        let iStartCenter = pt(innerRadius + innerCR, sRad + iDelta)

        var path = Path()
        path.addArc(center: center, radius: outerRadius, startAngle: .radians(sRad + oDelta), endAngle: .radians(eRad - oDelta), clockwise: false)
        path.addArc(center: oEndCenter, radius: outerCR, startAngle: .radians(eRad - oDelta), endAngle: .radians(eRad + .pi * 0.5), clockwise: false)
        path.addArc(center: iEndCenter, radius: innerCR, startAngle: .radians(eRad + .pi * 0.5), endAngle: .radians(eRad - iDelta + .pi), clockwise: false)
        path.addArc(center: center, radius: innerRadius, startAngle: .radians(eRad - iDelta), endAngle: .radians(sRad + iDelta), clockwise: true)
        path.addArc(center: iStartCenter, radius: innerCR, startAngle: .radians(sRad + iDelta + .pi), endAngle: .radians(sRad - .pi * 0.5), clockwise: false)
        path.addArc(center: oStartCenter, radius: outerCR, startAngle: .radians(sRad - .pi * 0.5), endAngle: .radians(sRad + oDelta), clockwise: false)
        path.closeSubpath()
        return path
    }
}

/// Shape of the clear-glass wheel, as fractions of its diameter. `Tools/GlassFit` renders the same outlines.
enum GlassLayout {
    static let hole: CGFloat = 0.166
    static let wedgeInner: CGFloat = 0.192
    static let wedgeOuter: CGFloat = 0.4675
    static let rim: CGFloat = 0.494
    static let gapDegrees = 3.0
    static let pillWidth: CGFloat = 0.275
    static func pillHeight(dark: Bool) -> CGFloat { dark ? 0.128 : 0.143 }

    // Outlines are centred on the origin with y pointing down, as `LensGlassView` takes them.

    static func ringOutline(diameter: CGFloat) -> CGPath {
        let outline = CGMutablePath()
        // Opposite windings, so the centre is a real hole with its own inner wall.
        outline.addArc(center: .zero, radius: diameter * rim, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        outline.closeSubpath()
        outline.move(to: CGPoint(x: diameter * hole, y: 0))
        outline.addArc(center: .zero, radius: diameter * hole, startAngle: .pi * 2, endAngle: 0, clockwise: true)
        outline.closeSubpath()
        return outline
    }

    static func wedgeOutline(count: Int, diameter: CGFloat) -> CGPath {
        let square = CGRect(x: -diameter / 2, y: -diameter / 2, width: diameter, height: diameter)
        let outline = CGMutablePath()
        for index in 0..<count {
            let wedge = AnnularWedgeShape.slice(index: index, count: count, diameter: diameter,
                                                innerRadius: 0, outerRadius: 0, dark: true, pebble: true)
            outline.addPath(wedge.path(in: square).cgPath)
        }
        return outline
    }

    static func pillOutline(diameter: CGFloat, dark: Bool) -> CGPath {
        let width = diameter * pillWidth, height = diameter * pillHeight(dark: dark)
        return CGPath(roundedRect: CGRect(x: -width / 2, y: -height / 2, width: width, height: height),
                      cornerWidth: height / 2, cornerHeight: height / 2, transform: nil)
    }
}

extension AnnularWedgeShape {
    /// Slice `index` of `count`, shared by the painted wedge and the glass underneath it.
    static func slice(index: Int, count: Int, diameter: CGFloat, innerRadius: CGFloat, outerRadius: CGFloat, dark: Bool, pebble: Bool = false) -> AnnularWedgeShape {
        let sliceAngle = 360.0 / Double(max(count, 1))
        let baseGapDeg: Double = count <= 4 ? 4.8 : (count <= 6 ? 4.0 : 3.2)
        let darkGapDeg: Double = count <= 4 ? 2.8 : (count <= 6 ? 2.7 : 2.6)
        let gapDeg = pebble ? GlassLayout.gapDegrees : (dark ? darkGapDeg : baseGapDeg)
        let startDeg = -90.0 + Double(index) * sliceAngle - sliceAngle * 0.5 + gapDeg * 0.5
        let endDeg = startDeg + sliceAngle - gapDeg
        let sliceInset: CGFloat = dark ? max(5.8, diameter * 0.025) : 5.2
        let sliceInnerR = pebble ? diameter * GlassLayout.wedgeInner : innerRadius + sliceInset
        let sliceOuterR = pebble ? diameter * GlassLayout.wedgeOuter : outerRadius - sliceInset
        let band = max(sliceOuterR - sliceInnerR, 1)
        return AnnularWedgeShape(
            startAngle: .degrees(startDeg),
            endAngle: .degrees(endDeg),
            innerRadius: sliceInnerR,
            outerRadius: sliceOuterR,
            outerCornerRadius: pebble ? min(band * 0.30, diameter * 0.052) : (dark ? min(band * 0.21, diameter * 0.043) : band * 0.23),
            innerCornerRadius: pebble ? min(band * 0.18, diameter * 0.030) : (dark ? min(band * 0.10, diameter * 0.020) : band * 0.12)
        )
    }
}

/// The clear donut under the wedges, slightly wider than the painted rings of the other styles.
@available(macOS 26.0, *)
private struct FrostedRing: View {
    @Environment(\.colorScheme) private var colorScheme
    let diameter: CGFloat

    var body: some View {
        LensGlassView(outline: GlassLayout.ringOutline(diameter: diameter),
                      optics: .ring(dark: colorScheme == .dark), scale: diameter / 370)
            .frame(width: diameter + 36, height: diameter + 36)
    }
}

/// All wedges as one piece of clear glass, or system frosted glass where it cannot be shaped.
@available(macOS 26.0, *)
private struct FrostedWedges: View {
    @Environment(\.colorScheme) private var colorScheme
    let count: Int
    let diameter: CGFloat
    let innerRadius: CGFloat
    let outerRadius: CGFloat

    private func shape(_ index: Int) -> AnnularWedgeShape {
        AnnularWedgeShape.slice(index: index, count: count, diameter: diameter,
                                innerRadius: innerRadius, outerRadius: outerRadius, dark: true, pebble: true)
    }

    var body: some View {
        if LensOptics.isSupported {
            return AnyView(LensGlassView(outline: GlassLayout.wedgeOutline(count: count, diameter: diameter), optics: .wedge(dark: colorScheme == .dark), scale: diameter / 370)
                .frame(width: diameter + 36, height: diameter + 36))
        }
        return AnyView(GlassEffectContainer(spacing: 0) {
            ZStack {
                ForEach(0..<count, id: \.self) { index in
                    Color.clear
                        .frame(width: diameter, height: diameter)
                        .glassEffect(.regular, in: shape(index))
                }
            }
        }
        .frame(width: diameter, height: diameter))
    }
}

/// Total size of the dragged files, in the middle of the wheel.
@available(macOS 26.0, *)
private struct CenterPill: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    let diameter: CGFloat

    var body: some View {
        let dark = colorScheme == .dark
        let size = CGSize(width: diameter * GlassLayout.pillWidth, height: diameter * GlassLayout.pillHeight(dark: dark))
        let text = Text(title)
            .font(.system(size: max(9, diameter * 0.041), weight: .semibold))
            .foregroundStyle(dark ? Color.white.opacity(0.94) : Color(white: 0.09))
            .shadow(color: dark ? .black.opacity(0.45) : .white.opacity(0.6), radius: 2, y: 0.5)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .padding(.horizontal, 6)
            .frame(width: size.width, height: size.height)
        if LensOptics.isSupported {
            text.background {
                LensGlassView(outline: GlassLayout.pillOutline(diameter: diameter, dark: dark), optics: .pill(dark: dark), scale: diameter / 370)
                    .frame(width: size.width + 36, height: size.height + 36)
            }
        } else {
            text.glassEffect(.clear, in: Capsule())
        }
    }
}

@MainActor
final class RadialWheelState: ObservableObject {
    @Published var items: [WheelItem] = []
    @Published var hoveredIndex: Int? = nil
    @Published var centerTitle: String = ""
    @Published var centerSubtitle: String = ""
    @Published var wheelStyle: WheelStyle = .glass
    @Published var diameter: CGFloat = 236
    @Published var isConversionWheel: Bool = true
    @Published var isPresented: Bool = false
}

private struct RadialSliceCell: View {
    @Environment(\.colorScheme) private var colorScheme
    let item: WheelItem
    let index: Int
    let totalCount: Int
    let diameter: CGFloat
    let innerRadius: CGFloat
    let outerRadius: CGFloat
    let isHovered: Bool
    let wheelStyle: WheelStyle
    let isConversionWheel: Bool
    /// Clear glass: the wedge itself is drawn by the glass underneath, so this only adds the label.
    let isFrosted: Bool

    private let accentTop = Color(red: 1.0, green: 0.46, blue: 0.16)
    private let accentBottom = Color(red: 0.94, green: 0.28, blue: 0.08)

    /// The clear-glass wheel draws two tools with different symbols.
    private var symbolName: String {
        guard isFrosted else { return item.iconName }
        switch item.iconName {
        case "pencil.tip.crop.circle": return "pencil.and.outline"
        case "rectangle.on.rectangle": return "photo.artframe"
        default: return item.iconName
        }
    }

    var body: some View {
        let shape = AnnularWedgeShape.slice(
            index: index, count: totalCount, diameter: diameter,
            innerRadius: innerRadius, outerRadius: outerRadius, dark: colorScheme == .dark, pebble: isFrosted
        )
        let midRad = (shape.startAngle.degrees + shape.endAngle.degrees) * 0.5 * Double.pi / 180.0
        let labelR = isFrosted
            ? (shape.innerRadius + shape.outerRadius) / 2
            : innerRadius + (outerRadius - innerRadius) * 0.55

        ZStack {
            if isHovered {
                shape
                    .fill(
                        LinearGradient(
                            colors: [accentTop, accentBottom],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        shape
                            .stroke(Color.white.opacity(0.68), lineWidth: 1.6)
                            .clipShape(shape)
                    )
                    .overlay(shape.stroke(accentBottom.opacity(0.35), lineWidth: 0.5))
                    .shadow(color: accentBottom.opacity(0.32), radius: 6, y: 2)
            } else if isFrosted && LensOptics.isSupported {
                Color.clear
            } else if isFrosted {
                shape
                    .fill(Color.white.opacity(0.09))
                    .overlay {
                        shape
                            .stroke(
                                LinearGradient(
                                    colors: [.white.opacity(0.20), .white.opacity(0.02), .white.opacity(0.07)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1.6
                            )
                            .clipShape(shape)
                    }
            } else if colorScheme == .dark {
                // Pixel-matched Tangerine Dark Mode glass tile: RGB(60-62) over dark neutral tray,
                // symmetric Y-axis (top & bottom) specular bevel lip, quiet vertical flanks, and
                // crisp dark contact seam.
                shape
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(white: 0.235).opacity(wheelStyle == .glass ? 0.88 : 0.94),
                                Color(white: 0.243).opacity(wheelStyle == .glass ? 0.90 : 0.95)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay {
                        shape
                            .stroke(
                                LinearGradient(
                                    stops: [
                                        .init(color: .white.opacity(wheelStyle == .glass ? 0.14 : 0.08), location: 0.0),
                                        .init(color: .white.opacity(0.02), location: 0.22),
                                        .init(color: .white.opacity(0.02), location: 0.78),
                                        .init(color: .white.opacity(wheelStyle == .glass ? 0.14 : 0.08), location: 1.0)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 5.0
                            )
                            .blur(radius: 1.5)
                            .clipShape(shape)
                    }
                    .overlay {
                        shape
                            .stroke(
                                LinearGradient(
                                    stops: [
                                        .init(color: .white.opacity(wheelStyle == .glass ? 0.28 : 0.16), location: 0.0),
                                        .init(color: .white.opacity(0.03), location: 0.35),
                                        .init(color: .white.opacity(0.03), location: 0.65),
                                        .init(color: .white.opacity(wheelStyle == .glass ? 0.28 : 0.16), location: 1.0)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 2.0
                            )
                            .clipShape(shape)
                    }
                    .overlay {
                        shape.stroke(Color.black.opacity(0.65), lineWidth: 1.0)
                    }
                    .shadow(color: Color.black.opacity(0.45), radius: 2.0, x: 0, y: 1.0)
            } else {
                // Ceramic pearl-white wedges lifted off the cool silver-gray glass tray with a
                // crisp inner bevel, subtle outline, and soft elevation shadow.
                shape
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(white: 0.99).opacity(wheelStyle == .glass ? 0.78 : 0.95),
                                Color(white: 0.94).opacity(wheelStyle == .glass ? 0.70 : 0.89)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        // Inner crisp white specular bevel strictly inside the wedge boundary.
                        shape
                            .stroke(Color.white.opacity(wheelStyle == .glass ? 0.95 : 0.40), lineWidth: 1.6)
                            .clipShape(shape)
                    )
                    .overlay(
                        // Crisp dark-silver outer hairline framing every wedge against the crystal ring.
                        shape.stroke(Color.black.opacity(wheelStyle == .glass ? 0.24 : 0.14), lineWidth: 0.65)
                    )
                    .shadow(color: Color.black.opacity(wheelStyle == .glass ? 0.14 : 0.05), radius: 2.2, y: 1.0)
            }

            labelView
                .shadow(
                    color: colorScheme == .dark && !isHovered ? Color.black.opacity(0.20) : .clear,
                    radius: 1.0, x: 0, y: 0.5
                )
                .position(
                    x: diameter * 0.5 + CGFloat(cos(midRad)) * labelR,
                    y: diameter * 0.5 + CGFloat(sin(midRad)) * labelR - (isFrosted ? diameter * 0.004 : 0)
                )
        }
        .frame(width: diameter, height: diameter)
        .animation(.spring(response: 0.13, dampingFraction: 0.82), value: isHovered)
    }

    @ViewBuilder
    private var labelView: some View {
        let ink = isHovered ? Color.white : (colorScheme == .dark ? Color.white.opacity(isFrosted ? 0.92 : 0.96) : Color(white: 0.09))
        let maxLabelWidth = max(36, diameter * (totalCount >= 8 && !isFrosted ? 0.18 : 0.21))
        if isConversionWheel {
            Text(item.label)
                .font(.system(size: max(10, diameter * 0.047), weight: isHovered ? .bold : .semibold, design: .rounded))
                .tracking(colorScheme == .dark ? 0.4 : 0)
                .foregroundStyle(ink)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: maxLabelWidth)
        } else {
            VStack(spacing: isFrosted ? diameter * 0.011 : 3) {
                Image(systemName: symbolName)
                    .font(.system(size: max(12.5, diameter * (isFrosted ? 0.051 : 0.056)),
                                  weight: isHovered ? (isFrosted ? .bold : .semibold) : (isFrosted ? .semibold : .medium)))
                    .foregroundStyle(ink)
                Text(item.label)
                    .font(.system(size: max(6.8, diameter * (isFrosted ? 0.029 : (totalCount >= 8 ? 0.0255 : 0.0275))),
                                  weight: isFrosted ? .semibold : .bold, design: isFrosted ? .default : .rounded))
                    .tracking(isFrosted ? diameter * 0.0018 : 0.1)
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.70)
                    .frame(maxWidth: maxLabelWidth)
            }
        }
    }
}

struct RadialWheelView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var state: RadialWheelState

    /// Whether the clear-glass ring replaces the painted one and its bevels.
    private var usesLensRing: Bool {
        guard isFrosted, #available(macOS 26.0, *) else { return false }
        return LensOptics.isSupported
    }

    /// The Glass style on macOS 26 or later. Light Mode needs the shaped glass; without it the
    /// painted wedges read better than system frost.
    private var isFrosted: Bool {
        guard state.wheelStyle == .glass, #available(macOS 26.0, *) else { return false }
        return colorScheme == .dark || LensOptics.isSupported
    }

    var body: some View {
        let d = state.diameter
        let outerR = d * 0.472
        let innerR = d * (isFrosted ? GlassLayout.hole : 0.172)
        let ringDiameter = outerR * 2
        let glassCanvas = d + 36

        let ringOutline = AnnularRingShape(innerRadius: innerR, outerRadius: outerR)

        ZStack {
            if state.wheelStyle == .solid {
                ringOutline
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.95))
                    .overlay(ringOutline.stroke(Color.primary.opacity(0.12), lineWidth: 0.75))
                    .frame(width: d, height: d)
            } else if usesLensRing {
                // Drawn with the wedges below; none of the painted bevels belong on clear glass.
            } else if #available(macOS 26.0, *) {
                // Zero-permission GPU thick-crystal hollow ring: tuned Loupe NSGlassEffectView
                // (`scale=1`, `blur=0`, strong meniscus refraction, chromatic aberration, active
                // SDF specular highlights), safely falling back to public SwiftUI `.glassEffect`.
                if NativeGlassView.isCustomCrystalSupported {
                    NativeGlassView(innerRadius: innerR, outerRadius: outerR, isDark: colorScheme == .dark)
                        .frame(width: glassCanvas, height: glassCanvas)
                        .position(x: d * 0.5, y: d * 0.5)
                } else {
                    Color.clear
                        .frame(width: d, height: d)
                        .glassEffect(.clear, in: ringOutline)
                }

                // Crisp 2-layer cut-crystal bevel hugging both the outer rim and inner hole wall,
                // keeping the exposed ~6pt crystal moat pure for unobstructed live refraction.
                if colorScheme == .dark {
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.14), Color.white.opacity(0.04), Color.white.opacity(0.09)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.5
                        )
                        .frame(width: ringDiameter - 1.0, height: ringDiameter - 1.0)
                        .position(x: d * 0.5, y: d * 0.5)
                    Circle()
                        .strokeBorder(Color.black.opacity(0.50), lineWidth: 0.55)
                        .frame(width: ringDiameter, height: ringDiameter)
                        .position(x: d * 0.5, y: d * 0.5)

                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.12), Color.white.opacity(0.03), Color.white.opacity(0.08)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.5
                        )
                        .frame(width: innerR * 2 + 1.0, height: innerR * 2 + 1.0)
                        .position(x: d * 0.5, y: d * 0.5)
                    Circle()
                        .strokeBorder(Color.black.opacity(0.50), lineWidth: 0.55)
                        .frame(width: innerR * 2, height: innerR * 2)
                        .position(x: d * 0.5, y: d * 0.5)
                } else {
                    Circle()
                        .strokeBorder(Color.white.opacity(0.92), lineWidth: 1.0)
                        .frame(width: ringDiameter - 1.5, height: ringDiameter - 1.5)
                        .position(x: d * 0.5, y: d * 0.5)
                    Circle()
                        .strokeBorder(Color.black.opacity(0.28), lineWidth: 0.68)
                        .frame(width: ringDiameter, height: ringDiameter)
                        .position(x: d * 0.5, y: d * 0.5)

                    Circle()
                        .strokeBorder(Color.white.opacity(0.88), lineWidth: 0.95)
                        .frame(width: innerR * 2 + 1.5, height: innerR * 2 + 1.5)
                        .position(x: d * 0.5, y: d * 0.5)
                    Circle()
                        .strokeBorder(Color.black.opacity(0.28), lineWidth: 0.68)
                        .frame(width: innerR * 2, height: innerR * 2)
                        .position(x: d * 0.5, y: d * 0.5)
                }
            } else {
                ringOutline
                    .fill(.ultraThinMaterial)
                    .overlay(ringOutline.stroke(Color.white.opacity(0.45), lineWidth: 0.8))
                    .frame(width: d, height: d)
            }

            if isFrosted, #available(macOS 26.0, *) {
                if LensOptics.isSupported {
                    FrostedRing(diameter: d)
                }
                FrostedWedges(count: state.items.count, diameter: d, innerRadius: innerR, outerRadius: outerR)
                if !state.centerTitle.isEmpty {
                    CenterPill(title: state.centerTitle, diameter: d)
                }
            }

            ForEach(Array(state.items.enumerated()), id: \.element.id) { index, item in
                RadialSliceCell(
                    item: item,
                    index: index,
                    totalCount: state.items.count,
                    diameter: d,
                    innerRadius: innerR,
                    outerRadius: outerR,
                    isHovered: state.hoveredIndex == index,
                    wheelStyle: state.wheelStyle,
                    isConversionWheel: state.isConversionWheel,
                    isFrosted: isFrosted
                )
            }
        }
        .frame(width: d, height: d)
        .scaleEffect(state.isPresented ? 1.0 : 0.88)
        .opacity(state.isPresented ? 1.0 : 0.0)
        .animation(.spring(response: 0.16, dampingFraction: 0.84), value: state.isPresented)
    }
}
