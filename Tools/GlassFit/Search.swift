import Foundation

/// One adjustable number of a piece of glass.
struct Knob {
    let name: String
    let path: WritableKeyPath<LensOptics, Double>
    let step: Double
    let range: ClosedRange<Double>

    static let all: [Knob] = [
        Knob(name: "inner.amount", path: \.innerRefraction.amount, step: 8, range: -350...120),
        Knob(name: "inner.height", path: \.innerRefraction.height, step: 4, range: 0...90),
        Knob(name: "outer.amount", path: \.outerRefraction.amount, step: 15, range: -150...250),
        Knob(name: "outer.height", path: \.outerRefraction.height, step: 8, range: 0...90),
        Knob(name: "distance.near", path: \.refractionDistance.0, step: 3, range: -30...40),
        Knob(name: "distance.far", path: \.refractionDistance.1, step: 3, range: -30...40),
        Knob(name: "refraction.opacity", path: \.refractionOpacity, step: 0.15, range: 0...1),
        Knob(name: "blur", path: \.blur, step: 0.4, range: 0...8),
        Knob(name: "blur.opacity", path: \.blurOpacity, step: 0.15, range: 0...1),
        Knob(name: "blur.near", path: \.blurDistance.0, step: 4, range: -60...20),
        Knob(name: "blur.far", path: \.blurDistance.1, step: 4, range: -60...30),
        Knob(name: "black", path: \.tint.black, step: 0.04, range: -0.3...0.8),
        Knob(name: "white", path: \.tint.white, step: 0.08, range: -0.2...1.4),
        Knob(name: "saturation", path: \.saturation, step: 0.15, range: 0...3),
        Knob(name: "lip", path: \.lip.strength, step: 0.1, range: 0...1),
        Knob(name: "lip.width", path: \.lip.width, step: 0.3, range: 0...6),
        Knob(name: "lip.angle", path: \.lip.angle, step: 0.4, range: -3.2...3.2),
        Knob(name: "lip.fill", path: \.lip.fill, step: 0.25, range: 0...2),
        Knob(name: "lip.level", path: \.lipLevel, step: 0.2, range: 0...1),
        Knob(name: "bevel", path: \.bevel, step: 0.04, range: 0...1),
    ]

    static func named(_ name: String) -> Knob? { all.first { $0.name == name } }
}

@available(macOS 26.0, *)
extension Rig {
    /// Tries every pair of two knobs, for where one step at a time gets stuck.
    private func grid(_ piece: Piece, _ first: String, _ a: [Double], _ second: String, _ b: [Double]) {
        let x = Knob.named(first)!, y = Knob.named(second)!
        var best = (score: score(piece), optics: optics[piece]!)
        for u in a {
            for v in b {
                var trial = best.optics
                trial[keyPath: x.path] = u
                trial[keyPath: y.path] = v
                optics[piece] = trial
                let result = score(piece)
                if result < best.score { best = (result, trial) }
            }
        }
        optics[piece] = best.optics
    }

    /// Coordinate descent: move one knob while it helps, and shorten the steps when little does.
    func search(_ piece: Piece, rounds: Int) {
        grid(piece, "black", [0, 0.1, 0.2, 0.35, 0.5, 0.65], "white", [0.5, 0.65, 0.8, 0.9, 1.0, 1.15])
        grid(piece, "inner.amount", [-130, -90, -70, -50, -32, -20], "inner.height", [10, 18, 26, 30, 40, 55])
        var shrink = 1.0
        var best = score(piece)
        for round in 1...max(rounds, 1) {
            var improved = 0
            for knob in Knob.all {
                for direction in [1.0, -1.0] {
                    var moved = false
                    while true {
                        let value = optics[piece]![keyPath: knob.path]
                        let next = min(knob.range.upperBound, max(knob.range.lowerBound, value + direction * knob.step * shrink))
                        if next == value { break }
                        optics[piece]![keyPath: knob.path] = next
                        let result = score(piece)
                        if result < best - 0.01 {
                            best = result
                            moved = true
                            improved += 1
                        } else {
                            optics[piece]![keyPath: knob.path] = value
                            break
                        }
                    }
                    if moved { break }
                }
            }
            print(String(format: "  %@ round %d: %.2f", piece.rawValue, round, best))
            if improved < 3 { shrink *= 0.55 }
        }
    }
}

/// Swift source for `LensOptics`, ready to paste into `LensGlassView.swift`.
func source(_ o: LensOptics) -> String {
    func n(_ value: Double) -> String {
        var text = String(format: "%.3f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : text
    }
    func pair(_ a: Double, _ b: Double) -> String { "(\(n(a)), \(n(b)))" }
    return """
    LensOptics(
        innerRefraction: \(pair(o.innerRefraction.amount, o.innerRefraction.height)), outerRefraction: \(pair(o.outerRefraction.amount, o.outerRefraction.height)),
        refractionDistance: \(pair(o.refractionDistance.0, o.refractionDistance.1)), refractionOpacity: \(n(o.refractionOpacity)),
        blur: \(n(o.blur)), blurOpacity: \(n(o.blurOpacity)), blurDistance: \(pair(o.blurDistance.0, o.blurDistance.1)),
        tint: \(pair(o.tint.black, o.tint.white)), saturation: \(n(o.saturation)),
        lip: (\(n(o.lip.strength)), \(n(o.lip.width)), \(n(o.lip.angle)), \(n(o.lip.fill))), lipLevel: \(n(o.lipLevel)), bevel: \(n(o.bevel)))
    """
}
