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

    private let accentTop = Color(red: 1.0, green: 0.46, blue: 0.16)
    private let accentBottom = Color(red: 0.94, green: 0.28, blue: 0.08)

    var body: some View {
        let count = Double(max(totalCount, 1))
        let sliceAngle = 360.0 / count
        let baseGapDeg: Double = totalCount <= 4 ? 4.8 : (totalCount <= 6 ? 4.0 : 3.2)
        let gapDeg: Double = colorScheme == .dark ? (baseGapDeg + 1.8) : baseGapDeg
        let startDeg = -90.0 + Double(index) * sliceAngle - sliceAngle * 0.5 + gapDeg * 0.5
        let endDeg = startDeg + sliceAngle - gapDeg
        let midRad = (startDeg + endDeg) * 0.5 * Double.pi / 180.0
        let labelR = innerRadius + (outerRadius - innerRadius) * 0.55
        let sliceInnerR = innerRadius + 5.2
        let sliceOuterR = outerRadius - 5.2
        let band = max(sliceOuterR - sliceInnerR, 1)
        let shape = AnnularWedgeShape(
            startAngle: .degrees(startDeg),
            endAngle: .degrees(endDeg),
            innerRadius: sliceInnerR,
            outerRadius: sliceOuterR,
            outerCornerRadius: band * 0.23,
            innerCornerRadius: band * 0.12
        )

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
            } else if colorScheme == .dark {
                // Pixel-calibrated Dark Mode raised smoky-glass wedges (~61/255 over ~31/255 tray,
                // delta +30 with ~90/255 top specular bevel matching Tangerine).
                shape
                    .fill(Color(white: 0.24).opacity(wheelStyle == .glass ? 0.88 : 0.95))
                    .overlay(
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.12),
                                    Color.white.opacity(0.02),
                                    Color.black.opacity(0.08)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    )
                    .overlay(
                        shape
                            .stroke(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(wheelStyle == .glass ? 0.30 : 0.20),
                                        Color.white.opacity(wheelStyle == .glass ? 0.10 : 0.06),
                                        Color.white.opacity(wheelStyle == .glass ? 0.06 : 0.04)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1.0
                            )
                            .clipShape(shape)
                    )
                    .overlay(
                        shape.stroke(Color.black.opacity(0.55), lineWidth: 0.75)
                    )
                    .shadow(color: Color.black.opacity(0.45), radius: 3.5, x: 0, y: 2.0)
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
                    color: colorScheme == .dark && !isHovered ? Color.black.opacity(0.40) : .clear,
                    radius: 1.5, x: 0, y: 1.0
                )
                .position(
                    x: diameter * 0.5 + CGFloat(cos(midRad)) * labelR,
                    y: diameter * 0.5 + CGFloat(sin(midRad)) * labelR
                )
        }
        .frame(width: diameter, height: diameter)
        .animation(.spring(response: 0.13, dampingFraction: 0.82), value: isHovered)
    }

    @ViewBuilder
    private var labelView: some View {
        let ink = isHovered ? Color.white : (colorScheme == .dark ? Color.white.opacity(0.94) : Color(white: 0.09))
        let maxLabelWidth = max(36, diameter * (totalCount >= 8 ? 0.18 : 0.21))
        if isConversionWheel {
            Text(item.label)
                .font(.system(size: max(10, diameter * 0.047), weight: isHovered ? .bold : .semibold, design: .rounded))
                .foregroundStyle(ink)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: maxLabelWidth)
        } else {
            VStack(spacing: 3) {
                Image(systemName: item.iconName)
                    .font(.system(size: max(12.5, diameter * 0.056), weight: isHovered ? .semibold : .medium))
                    .foregroundStyle(ink)
                Text(item.label)
                    .font(.system(size: max(6.8, diameter * (totalCount >= 8 ? 0.0255 : 0.0275)), weight: .bold, design: .rounded))
                    .tracking(0.1)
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

    var body: some View {
        let d = state.diameter
        let outerR = d * 0.472
        let innerR = d * 0.172
        let ringDiameter = outerR * 2
        let glassCanvas = d + 36

        let ringOutline = AnnularRingShape(innerRadius: innerR, outerRadius: outerR)

        ZStack {
            if state.wheelStyle == .solid {
                ringOutline
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.95))
                    .overlay(ringOutline.stroke(Color.primary.opacity(0.12), lineWidth: 0.75))
                    .frame(width: d, height: d)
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
                                colors: [Color.white.opacity(0.28), Color.white.opacity(0.06), Color.white.opacity(0.20)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.65
                        )
                        .frame(width: ringDiameter - 1.0, height: ringDiameter - 1.0)
                        .position(x: d * 0.5, y: d * 0.5)
                    Circle()
                        .strokeBorder(Color.black.opacity(0.45), lineWidth: 0.6)
                        .frame(width: ringDiameter, height: ringDiameter)
                        .position(x: d * 0.5, y: d * 0.5)

                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.22), Color.white.opacity(0.05), Color.white.opacity(0.16)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.55
                        )
                        .frame(width: innerR * 2 + 1.0, height: innerR * 2 + 1.0)
                        .position(x: d * 0.5, y: d * 0.5)
                    Circle()
                        .strokeBorder(Color.black.opacity(0.45), lineWidth: 0.6)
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
                    isConversionWheel: state.isConversionWheel
                )
            }
        }
        .frame(width: d, height: d)
        .scaleEffect(state.isPresented ? 1.0 : 0.88)
        .opacity(state.isPresented ? 1.0 : 0.0)
        .animation(.spring(response: 0.16, dampingFraction: 0.84), value: state.isPresented)
    }
}
