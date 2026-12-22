import AppKit

/// The parts of the wheel that are fitted, in the order they are stacked.
enum Piece: String, CaseIterable {
    case ring, wedge, pill
}

/// Where the reference screenshot's wheel sits, in screenshot pixels.
struct Placement {
    var centre: CGPoint
    /// Screenshot pixels per screen pixel.
    let shrink: Double

    /// Refines a rough centre: the wheel's edge is where the screenshot stops matching the wallpaper.
    static func find(shot: Bitmap, wallpaper: CGImage, near guess: CGPoint, radius expected: Double) -> Placement {
        let shrink = Double(shot.width) / Double(wallpaper.width)
        let clean = Bitmap(width: shot.width, height: shot.height) {
            $0.draw(wallpaper, in: CGRect(x: 0, y: 0, width: shot.width, height: shot.height))
        }
        func change(_ x: Double, _ y: Double) -> Double {
            let ix = min(max(Int(x), 0), shot.width - 1), iy = min(max(Int(y), 0), shot.height - 1)
            let i = (iy * shot.width + ix) * 4
            return min(60, Double((0..<3).reduce(0) { $0 + abs(Int(shot.data[i + $1]) - Int(clean.data[i + $1])) }) / 3)
        }
        let circle = stride(from: 0.0, to: 2 * .pi, by: .pi / 180).map { (cos($0), sin($0)) }
        var best = (score: -Double.infinity, centre: guess)
        for x in stride(from: guess.x - 16, through: guess.x + 16, by: 0.5) {
            for y in stride(from: guess.y - 16, through: guess.y + 16, by: 0.5) {
                for radius in stride(from: expected - 5, through: expected + 5, by: 0.5) {
                    var score = 0.0
                    for (c, s) in circle {
                        score += change(x + c * (radius - 2), y + s * (radius - 2)) - change(x + c * (radius + 2.5), y + s * (radius + 2.5))
                    }
                    if score > best.score { best = (score, CGPoint(x: x, y: y)) }
                }
            }
        }
        return Placement(centre: best.centre, shrink: shrink)
    }
}

/// Shows the app's own glass views over the wallpaper, off screen, and compares captures of them with
/// the reference screenshot. Capturing its own windows needs no Screen Recording permission.
@available(macOS 26.0, *)
@MainActor
final class Rig {
    static let diameter: CGFloat = 370
    private static let side: CGFloat = 572

    let dark: Bool
    let items: Int
    private let back: NSPanel
    private let front: NSPanel
    private var lenses: [Piece: LensGlassView.LensView] = [:]
    var optics: [Piece: LensOptics]

    /// Capture size and backing scale.
    private let pixels: Int
    private let scale: CGFloat
    /// Top left of the capture on the screen, in screen pixels.
    private let origin: CGPoint
    /// The region of the screenshot that is compared.
    private let crop: CGRect
    private let shrink: Double

    let target: Bitmap
    private let softTarget: Bitmap
    /// Per compared pixel: which piece it belongs to. `nil` marks labels, ignored areas and the outside.
    private var zones: [Piece?] = []
    private var bare: [Bool] = []

    init(shot: CGImage, wallpaper: CGImage, placement: Placement, dark: Bool, items: Int, ignoring: [CGRect]) throws {
        self.dark = dark
        self.items = items
        shrink = placement.shrink
        scale = NSScreen.main?.backingScaleFactor ?? 2
        pixels = Int(Self.side * scale)
        origin = CGPoint(x: (placement.centre.x / shrink - Double(pixels) / 2).rounded(),
                         y: (placement.centre.y / shrink - Double(pixels) / 2).rounded())
        let inner = Int(Double(pixels) * shrink) - 2
        crop = CGRect(x: (origin.x * shrink).rounded(.up), y: (origin.y * shrink).rounded(.up), width: Double(inner), height: Double(inner))
        guard let behind = wallpaper.cropping(to: CGRect(x: origin.x, y: origin.y, width: Double(pixels), height: Double(pixels))),
              let wanted = shot.cropping(to: crop), behind.width == pixels, wanted.width == inner, wanted.height == inner else {
            throw Failure("The wheel is too close to the edge of the screen. Take the screenshot nearer the middle.")
        }
        target = Bitmap(wanted)
        softTarget = target.softened()
        optics = [.ring: .ring(dark: dark), .wedge: .wedge(dark: dark), .pill: .pill(dark: dark)]

        let frame = NSRect(x: -5000, y: 60, width: Self.side, height: Self.side)
        func panel(level: NSWindow.Level) -> NSPanel {
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = level
            return panel
        }
        back = panel(level: .floating)
        let picture = NSView(frame: NSRect(origin: .zero, size: frame.size))
        picture.wantsLayer = true
        picture.layer!.contents = behind
        picture.layer!.magnificationFilter = .nearest
        back.contentView = picture

        front = panel(level: .popUpMenu)
        let root = NSView(frame: NSRect(origin: .zero, size: frame.size))
        root.wantsLayer = true
        for piece in Piece.allCases {
            let lens = LensGlassView.LensView(frame: root.bounds)
            root.addSubview(lens)
            lenses[piece] = lens
        }
        front.contentView = root
        back.orderFrontRegardless()
        front.orderFrontRegardless()
        makeZones(ignoring: ignoring)
    }

    func wait(_ seconds: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

    private func outline(_ piece: Piece) -> CGPath {
        switch piece {
        case .ring: return GlassLayout.ringOutline(diameter: Self.diameter)
        case .wedge: return GlassLayout.wedgeOutline(count: items, diameter: Self.diameter)
        case .pill: return GlassLayout.pillOutline(diameter: Self.diameter, dark: dark)
        }
    }

    private func makeZones(ignoring: [CGRect]) {
        let wedges = outline(.wedge), pill = outline(.pill)
        let size = Int(crop.width), middle = Double(Self.side) / 2
        let labelRadius = Double(Self.diameter * (GlassLayout.wedgeInner + GlassLayout.wedgeOuter)) / 2
        let labels = (0..<items).map { index -> CGPoint in
            let angle = Double(index) * 2 * .pi / Double(items)
            return CGPoint(x: labelRadius * sin(angle), y: -labelRadius * cos(angle))
        }
        zones = [Piece?](repeating: nil, count: size * size)
        bare = [Bool](repeating: false, count: size * size)
        for y in 0..<size {
            for x in 0..<size {
                let shotPoint = CGPoint(x: crop.minX + Double(x) + 0.5, y: crop.minY + Double(y) + 0.5)
                // Points from the centre of the wheel, y down.
                let point = CGPoint(x: (shotPoint.x / shrink - origin.x) / Double(scale) - middle,
                                    y: (shotPoint.y / shrink - origin.y) / Double(scale) - middle)
                let radius = hypot(point.x, point.y)
                if ignoring.contains(where: { $0.contains(shotPoint) }) { continue }
                if labels.contains(where: { abs(point.x - $0.x) < 40 && abs(point.y - $0.y) < 28 }) { continue }
                let i = y * size + x
                if pill.contains(point) {
                    zones[i] = .pill
                } else if wedges.contains(point) {
                    zones[i] = .wedge
                } else if radius > Double(Self.diameter * GlassLayout.hole) - 1, radius < Double(Self.diameter * GlassLayout.rim) + 1.5 {
                    zones[i] = .ring
                } else if radius > 210 {
                    bare[i] = true
                }
            }
        }
    }

    /// Applies the current optics and captures the two windows, scaled into the screenshot's pixels.
    func render() -> Bitmap {
        for (piece, lens) in lenses { lens.update(outline: outline(piece), optics: optics[piece]!, scale: 1) }
        CATransaction.flush()
        wait(0.03)
        CATransaction.flush()
        wait(0.035)
        // Looked up by name because the SDK no longer declares it.
        typealias Capture = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        let capture = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray")!, to: Capture.self)
        var ids: [UnsafeRawPointer?] = [front, back].map { UnsafeRawPointer(bitPattern: UInt($0.windowNumber)) }
        let image = capture(.null, CFArrayCreate(nil, &ids, ids.count, nil)!, 1)!.takeRetainedValue()
        let size = Int(crop.width), side = Double(pixels) * shrink
        return Bitmap(width: size, height: size) {
            $0.draw(image, in: CGRect(x: origin.x * shrink - crop.minX, y: Double(size) - (origin.y * shrink - crop.minY) - side,
                                      width: side, height: side))
        }
    }

    private func difference(_ a: Bitmap, _ b: Bitmap, where include: (Int) -> Bool) -> Double {
        var sum = 0, count = 0
        for i in 0..<(a.width * a.height) where include(i) {
            for k in 0..<3 { sum += abs(Int(a.data[i * 4 + k]) - Int(b.data[i * 4 + k])) }
            count += 3
        }
        return Double(sum) / Double(max(count, 1))
    }

    /// Mean colour difference of one piece from the reference, out of 255.
    func score(_ piece: Piece) -> Double {
        let zones = zones
        return difference(render().softened(), softTarget) { zones[$0] == piece }
    }

    /// Difference where there is no glass at all: what alignment and resampling alone contribute.
    func noise() -> Double {
        let bare = bare
        return difference(render().softened(), softTarget) { bare[$0] }
    }

    /// The reference on the left and ours on the right, enlarged around the wheel.
    func comparison() -> CGImage {
        let ours = render().image, theirs = target.image
        let wheel = Double(Self.diameter * scale) * shrink * 1.08, inset = (Double(theirs.width) - wheel) / 2
        let box = CGRect(x: inset, y: inset, width: wheel, height: wheel)
        let tile = Int(wheel * 2)
        return Bitmap(width: tile * 2 + 12, height: tile) { context in
            context.draw(theirs.cropping(to: box)!, in: CGRect(x: 0, y: 0, width: tile, height: tile))
            context.draw(ours.cropping(to: box)!, in: CGRect(x: tile + 12, y: 0, width: tile, height: tile))
        }.image
    }
}
