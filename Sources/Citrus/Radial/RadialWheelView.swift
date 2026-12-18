import SwiftUI
import AppKit

struct AnnularWedgeShape: Shape {
    let startAngle: Angle
    let endAngle: Angle
    let innerRadius: CGFloat
    let outerRadius: CGFloat
    var cornerRadius: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let span = abs(endAngle.degrees - startAngle.degrees)
        if span >= 359.5 || cornerRadius <= 0 {
            var path = Path()
            path.addArc(center: center, radius: outerRadius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
            path.addArc(center: center, radius: innerRadius, startAngle: endAngle, endAngle: startAngle, clockwise: true)
            path.closeSubpath()
            return path
        }

        let cr = min(cornerRadius, (outerRadius - innerRadius) * 0.30)
        let sRad = startAngle.radians
        let eRad = endAngle.radians
        let outerInset = cr / max(outerRadius, 1)
        let innerInset = cr / max(innerRadius, 1)

        func pt(_ r: CGFloat, _ a: Double) -> CGPoint {
            CGPoint(x: center.x + r * CGFloat(cos(a)), y: center.y + r * CGFloat(sin(a)))
        }

        var path = Path()
        path.move(to: pt(outerRadius, sRad + outerInset))
        path.addArc(center: center, radius: outerRadius, startAngle: .radians(sRad + outerInset), endAngle: .radians(eRad - outerInset), clockwise: false)
        path.addQuadCurve(to: pt(outerRadius - cr, eRad), control: pt(outerRadius, eRad))
        path.addLine(to: pt(innerRadius + cr, eRad))
        path.addQuadCurve(to: pt(innerRadius, eRad - innerInset), control: pt(innerRadius, eRad))
        path.addArc(center: center, radius: innerRadius, startAngle: .radians(eRad - innerInset), endAngle: .radians(sRad + innerInset), clockwise: true)
        path.addQuadCurve(to: pt(innerRadius + cr, sRad), control: pt(innerRadius, sRad))
        path.addLine(to: pt(outerRadius - cr, sRad))
        path.addQuadCurve(to: pt(outerRadius, sRad + outerInset), control: pt(outerRadius, sRad))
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
    @Published var refractedRingImage: NSImage? = nil
}

private struct RadialSliceCell: View {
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
        let gapDeg: Double = totalCount <= 4 ? 5.2 : 4.2
        let startDeg = -90.0 + Double(index) * sliceAngle - sliceAngle * 0.5 + gapDeg * 0.5
        let endDeg = startDeg + sliceAngle - gapDeg
        let midRad = (startDeg + endDeg) * 0.5 * Double.pi / 180.0
        let labelR = (outerRadius + innerRadius) * 0.50
        let shape = AnnularWedgeShape(
            startAngle: .degrees(startDeg),
            endAngle: .degrees(endDeg),
            innerRadius: innerRadius + 6.5,
            outerRadius: outerRadius - 6.5,
            cornerRadius: 11.5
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
                    .overlay(shape.stroke(Color.white.opacity(0.68), lineWidth: 0.9))
                    .shadow(color: accentBottom.opacity(0.32), radius: 6, y: 2)
            } else {
                // Crisp pearl-white wedges for sharp contrast against the thick refracted outer/inner glass rims.
                shape
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(wheelStyle == .glass ? 0.82 : 0.94),
                                Color.white.opacity(wheelStyle == .glass ? 0.72 : 0.88)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        shape.stroke(
                            LinearGradient(
                                colors: [
                                    .white.opacity(wheelStyle == .glass ? 0.88 : 0.25),
                                    .black.opacity(wheelStyle == .glass ? 0.14 : 0.12)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.6
                        )
                    )
                    .shadow(color: Color.black.opacity(wheelStyle == .glass ? 0.08 : 0.04), radius: 1.2, y: 0.6)
            }

            labelView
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
        if isConversionWheel {
            Text(item.label)
                .font(.system(size: max(10, diameter * 0.047), weight: isHovered ? .bold : .semibold, design: .rounded))
                .foregroundStyle(isHovered ? Color.white : Color.primary.opacity(0.92))
                .lineLimit(1)
        } else {
            VStack(spacing: 3) {
                Image(systemName: item.iconName)
                    .font(.system(size: max(12, diameter * 0.058), weight: isHovered ? .semibold : .regular))
                    .foregroundStyle(isHovered ? Color.white : Color.primary.opacity(0.90))
                Text(item.label)
                    .font(.system(size: max(7.5, diameter * 0.030), weight: .semibold, design: .rounded))
                    .foregroundStyle(isHovered ? Color.white : Color.primary.opacity(0.86))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
    }
}

struct RadialWheelView: View {
    @ObservedObject var state: RadialWheelState

    var body: some View {
        let d = state.diameter
        let outerR = d * 0.455
        let innerR = d * 0.18
        let ringDiameter = outerR * 2

        let ringOutline = AnnularWedgeShape(
            startAngle: .degrees(0),
            endAngle: .degrees(360),
            innerRadius: innerR,
            outerRadius: outerR
        )

        ZStack {
            if state.wheelStyle == .solid {
                ringOutline
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.95))
                    .overlay(ringOutline.stroke(Color.primary.opacity(0.12), lineWidth: 0.75))
                    .frame(width: d, height: d)
            } else if let ringImg = state.refractedRingImage {
                // True thick-crystal hollow-ring optical refraction rendered from live backdrop.
                Image(nsImage: ringImg)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: ringImg.size.width, height: ringImg.size.height)
                    .position(x: d * 0.5, y: d * 0.5)
                    .shadow(color: Color.black.opacity(0.14), radius: 10, y: 4)

                // Hairline crisp crystal rim accents reinforcing outer & inner bevels.
                Circle()
                    .strokeBorder(Color.white.opacity(0.75), lineWidth: 0.9)
                    .frame(width: ringDiameter - 1.2, height: ringDiameter - 1.2)
                    .position(x: d * 0.5, y: d * 0.5)
                Circle()
                    .strokeBorder(Color.black.opacity(0.24), lineWidth: 0.55)
                    .frame(width: ringDiameter, height: ringDiameter)
                    .position(x: d * 0.5, y: d * 0.5)
                Circle()
                    .strokeBorder(Color.white.opacity(0.68), lineWidth: 0.8)
                    .frame(width: innerR * 2 + 1.2, height: innerR * 2 + 1.2)
                    .position(x: d * 0.5, y: d * 0.5)
                Circle()
                    .strokeBorder(Color.black.opacity(0.24), lineWidth: 0.55)
                    .frame(width: innerR * 2, height: innerR * 2)
                    .position(x: d * 0.5, y: d * 0.5)
            } else if #available(macOS 26.0, *) {
                // Graceful fallback when Screen Recording permission is unavailable.
                NativeGlassView(
                    style: .clear,
                    cornerRadius: outerR,
                    tintColor: nil,
                    innerHoleRadius: innerR,
                    interactive: false
                )
                .frame(width: ringDiameter, height: ringDiameter)
                .position(x: d * 0.5, y: d * 0.5)

                Circle()
                    .strokeBorder(Color.white.opacity(0.82), lineWidth: 1.0)
                    .frame(width: ringDiameter - 1, height: ringDiameter - 1)
                    .position(x: d * 0.5, y: d * 0.5)
                Circle()
                    .strokeBorder(Color.black.opacity(0.20), lineWidth: 0.65)
                    .frame(width: ringDiameter, height: ringDiameter)
                    .position(x: d * 0.5, y: d * 0.5)
                Circle()
                    .strokeBorder(Color.black.opacity(0.20), lineWidth: 0.65)
                    .frame(width: innerR * 2, height: innerR * 2)
                    .position(x: d * 0.5, y: d * 0.5)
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
