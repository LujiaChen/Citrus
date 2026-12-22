import AppKit

// Fits the wheel's glass to a screenshot of a reference wheel. See scripts/fit_glass.sh.

enum DebugLog { static func write(_ message: String) {} }

let usage = """
Usage:
  fit_glass.sh wallpaper [file.png]
      Write the test pattern at the main screen's pixel size (default dist/glass-test-wallpaper.png).

  fit_glass.sh fit --screenshot shot.png --appearance dark|light --center x,y [options]
      --center x,y       rough centre of the reference wheel, in screenshot pixels
      --ignore x,y,w,h   leave an area out, such as the drag thumbnail or file name (repeatable)
      --wallpaper file   the pattern that was on screen (default dist/glass-test-wallpaper.png)
      --rounds n         search rounds per piece (default 8); 0 only compares what the app has now
      --only ring,wedge  pieces to search (default ring,wedge; the pill is usually hidden by the drag)
      --set piece.knob=v start from a different value (repeatable), e.g. wedge.blur=0.6
      --items n          number of buttons on the reference wheel (default 8)
      --out dir          where to write the comparison (default .build/glass-fit)

  Knobs: \(Knob.all.map(\.name).joined(separator: ", "))
"""

func numbers(_ text: String, count: Int) throws -> [Double] {
    let values = text.split(separator: ",").compactMap { Double($0) }
    guard values.count == count else { throw Failure("Expected \(count) comma-separated numbers, got \(text)") }
    return values
}

@available(macOS 26.0, *)
@MainActor
func fit(_ arguments: [String]) throws {
    var values: [String: [String]] = [:]
    var rest = arguments[...]
    while let flag = rest.popFirst() {
        guard flag.hasPrefix("--"), let value = rest.popFirst() else { throw Failure(usage) }
        values[String(flag.dropFirst(2)), default: []].append(value)
    }
    let known = ["screenshot", "appearance", "center", "ignore", "wallpaper", "rounds", "only", "set", "items", "out"]
    if let unknown = values.keys.first(where: { !known.contains($0) }) { throw Failure("Unknown option --\(unknown)\n\n\(usage)") }
    guard let shotPath = values["screenshot"]?.last, let appearance = values["appearance"]?.last, ["dark", "light"].contains(appearance),
          let centre = values["center"]?.last else { throw Failure(usage) }
    let dark = appearance == "dark"
    NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    guard LensOptics.isSupported else { throw Failure("This macOS no longer lets glass take an arbitrary outline.") }

    let shot = try loadImage(shotPath)
    let wallpaper = try loadImage(values["wallpaper"]?.last ?? "dist/glass-test-wallpaper.png")
    let guess = try numbers(centre, count: 2)
    let shrink = Double(shot.width) / Double(wallpaper.width)
    let backing = Double(NSScreen.main?.backingScaleFactor ?? 2)
    let placement = Placement.find(shot: Bitmap(shot), wallpaper: wallpaper, near: CGPoint(x: guess[0], y: guess[1]),
                                   radius: Double(Rig.diameter * GlassLayout.rim) * backing * shrink)
    print("Wheel centre: \(placement.centre.x), \(placement.centre.y)")

    let ignored = try (values["ignore"] ?? []).map { text -> CGRect in
        let r = try numbers(text, count: 4)
        return CGRect(x: r[0], y: r[1], width: r[2], height: r[3])
    }
    let rig = try Rig(shot: shot, wallpaper: wallpaper, placement: placement, dark: dark,
                      items: values["items"]?.last.flatMap(Int.init) ?? 8, ignoring: ignored)
    for setting in values["set"] ?? [] {
        let halves = setting.split(separator: "="), names = halves.first?.split(separator: ".", maxSplits: 1) ?? []
        guard halves.count == 2, names.count == 2, let piece = Piece(rawValue: String(names[0])),
              let knob = Knob.named(String(names[1])), let value = Double(halves[1]) else { throw Failure("Cannot apply --set \(setting)") }
        rig.optics[piece]![keyPath: knob.path] = value
    }

    rig.wait(0.8)
    _ = rig.render()
    rig.wait(0.5)
    let noise = rig.noise()
    print(String(format: "Difference without glass: %.1f", noise))
    if noise > 25 { print("Warning: that is high. Check the wallpaper, the screenshot and --center.") }
    func report(_ title: String) {
        print(title + ": " + Piece.allCases.map { String(format: "%@ %.2f", $0.rawValue, rig.score($0)) }.joined(separator: ", "))
    }
    report("Difference now")

    let rounds = values["rounds"]?.last.flatMap(Int.init) ?? 8
    if rounds > 0 {
        let only = try (values["only"]?.last ?? "ring,wedge").split(separator: ",").map { name -> Piece in
            guard let piece = Piece(rawValue: String(name)) else { throw Failure("Unknown piece \(name)") }
            return piece
        }
        for piece in only { rig.search(piece, rounds: rounds) }
        report("Difference after")
        for piece in only { print("\n// \(piece.rawValue), \(appearance)\n\(source(rig.optics[piece]!))") }
        print("\nThe score favours blur over slightly misplaced detail: judge blur by eye with --rounds 0 --set wedge.blur=…")
    }
    let out = (values["out"]?.last ?? ".build/glass-fit") + "/comparison-\(appearance).png"
    try savePNG(rig.comparison(), out)
    print("Comparison (reference left, ours right): \(out)")
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.accessory)
    let arguments = Array(CommandLine.arguments.dropFirst())
    do {
        switch arguments.first {
        case "wallpaper":
            guard let screen = NSScreen.main else { throw Failure("No screen") }
            let width = Int(screen.frame.width * screen.backingScaleFactor), height = Int(screen.frame.height * screen.backingScaleFactor)
            let path = arguments.count > 1 ? arguments[1] : "dist/glass-test-wallpaper.png"
            try savePNG(testPattern(width: width, height: height), path)
            print("Wrote \(path) (\(width)×\(height))")
        case "fit":
            guard #available(macOS 26.0, *) else { throw Failure("Fitting needs macOS 26 or later.") }
            try fit(Array(arguments.dropFirst()))
        default:
            print(usage)
        }
    } catch {
        FileHandle.standardError.write(Data("\(error)\n".utf8))
        exit(1)
    }
}
