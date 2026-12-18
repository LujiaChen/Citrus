import SwiftUI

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
}

private struct GlassRingBackdrop: View {
    let diameter: CGFloat
    let innerRadius: CGFloat
    let outerRadius: CGFloat
    let wheelStyle: WheelStyle

    var body: some View {
        let ring = AnnularWedgeShape(
            startAngle: .degrees(0),
            endAngle: .degrees(360),
            innerRadius: innerRadius,
            outerRadius: outerRadius
        )

        ZStack {
            if wheelStyle == .solid {
                ring
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.95))
                    .overlay(ring.stroke(Color.primary.opacity(0.10), lineWidth: 0.75))
            } else if #available(macOS 26.0, *) {
                Color.clear
                    .frame(width: diameter, height: diameter)
                    .glassEffect(.clear, in: ring)
                    .overlay(
                        ring.stroke(
                            LinearGradient(
                                colors: [.white.opacity(0.65), .white.opacity(0.12), .black.opacity(0.06)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.65
                        )
                    )
            } else {
                ring
                    .fill(Color.white.opacity(0.14))
                    .overlay(ring.stroke(Color.white.opacity(0.40), lineWidth: 0.65))
            }
        }
        .frame(width: diameter, height: diameter)
        .shadow(color: .black.opacity(0.13), radius: 16, x: 0, y: 6)
    }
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

    private let citrusTint = Color(red: 1.0, green: 0.44, blue: 0.14)

    var body: some View {
        let count = Double(max(totalCount, 1))
        let sliceAngle = 360.0 / count
        let gapDeg: Double = totalCount <= 4 ? 4.2 : 3.0
        let startDeg = -90.0 + Double(index) * sliceAngle - sliceAngle * 0.5 + gapDeg * 0.5
        let endDeg = startDeg + sliceAngle - gapDeg
        let midRad = (startDeg + endDeg) * 0.5 * Double.pi / 180.0
        let labelR = (outerRadius + innerRadius) * 0.50
        let shape = AnnularWedgeShape(
            startAngle: .degrees(startDeg),
            endAngle: .degrees(endDeg),
            innerRadius: innerRadius + 5,
            outerRadius: outerRadius - 5,
            cornerRadius: 11
        )

        ZStack {
            sliceSurface(shape: shape)
            labelView
                .position(
                    x: diameter * 0.5 + CGFloat(cos(midRad)) * labelR,
                    y: diameter * 0.5 + CGFloat(sin(midRad)) * labelR
                )
        }
        .frame(width: diameter, height: diameter)
        .animation(.spring(response: 0.14, dampingFraction: 0.82), value: isHovered)
    }

    @ViewBuilder
    private func sliceSurface(shape: AnnularWedgeShape) -> some View {
        if isHovered {
            if #available(macOS 26.0, *), wheelStyle == .glass {
                // True translucent Liquid Glass citrus highlight — refracts files underneath!
                Color.clear
                    .frame(width: diameter, height: diameter)
                    .glassEffect(.regular.tint(citrusTint.opacity(0.72)), in: shape)
                    .overlay(
                        shape.fill(
                            LinearGradient(
                                colors: [citrusTint.opacity(0.42), citrusTint.opacity(0.22)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    )
                    .overlay(
                        shape.stroke(
                            LinearGradient(
                                colors: [.white.opacity(0.78), .white.opacity(0.18)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.8
                        )
                    )
                    .shadow(color: citrusTint.opacity(0.28), radius: 8, y: 2)
            } else {
                shape
                    .fill(citrusTint.opacity(0.84))
                    .overlay(shape.stroke(Color.white.opacity(0.55), lineWidth: 0.8))
                    .shadow(color: citrusTint.opacity(0.28), radius: 6, y: 2)
            }
        } else {
            // Whisper-subtle frosted pearl wedge — NO chalky thick border!
            shape
                .fill(Color.white.opacity(wheelStyle == .glass ? 0.16 : 0.06))
                .overlay(
                    shape.stroke(Color.white.opacity(wheelStyle == .glass ? 0.34 : 0.10), lineWidth: 0.55)
                )
        }
    }

    @ViewBuilder
    private var labelView: some View {
        if isConversionWheel {
            Text(item.label)
                .font(.system(size: max(10, diameter * 0.047), weight: isHovered ? .bold : .semibold, design: .rounded))
                .foregroundStyle(isHovered ? Color.white : Color.primary.opacity(0.86))
                .shadow(color: isHovered ? .black.opacity(0.16) : .clear, radius: 1, y: 0.5)
                .lineLimit(1)
        } else {
            VStack(spacing: 3) {
                Image(systemName: item.iconName)
                    .font(.system(size: max(12, diameter * 0.058), weight: isHovered ? .semibold : .regular))
                    .foregroundStyle(isHovered ? Color.white : Color.primary.opacity(0.82))
                Text(item.label)
                    .font(.system(size: max(7.5, diameter * 0.030), weight: .semibold, design: .rounded))
                    .foregroundStyle(isHovered ? Color.white : Color.primary.opacity(0.76))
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

        ZStack {
            GlassRingBackdrop(
                diameter: d,
                innerRadius: innerR,
                outerRadius: outerR,
                wheelStyle: state.wheelStyle
            )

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

            if !state.centerTitle.isEmpty {
                centerHub(d: d, innerR: innerR)
                    .position(x: d * 0.5, y: d * 0.5)
            }
        }
        .frame(width: d, height: d)
        .scaleEffect(state.isPresented ? 1.0 : 0.88)
        .opacity(state.isPresented ? 1.0 : 0.0)
        .animation(.spring(response: 0.16, dampingFraction: 0.84), value: state.isPresented)
    }

    @ViewBuilder
    private func centerHub(d: CGFloat, innerR: CGFloat) -> some View {
        let hubSize = innerR * 1.72
        let text = VStack(spacing: 1) {
            Text(state.centerTitle)
                .font(.system(size: max(9, d * 0.036), weight: .semibold, design: .rounded))
                .foregroundStyle(.primary.opacity(0.84))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if !state.centerSubtitle.isEmpty {
                Text(state.centerSubtitle)
                    .font(.system(size: max(7, d * 0.025), weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 6)
        .frame(width: hubSize, height: hubSize)

        if #available(macOS 26.0, *), state.wheelStyle == .glass {
            text
                .glassEffect(.clear, in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.42), lineWidth: 0.55))
        } else {
            text
                .background(Color.white.opacity(0.22), in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.38), lineWidth: 0.55))
        }
    }
}
