import AppKit
import ImageIO

/// A wide, blue frame with a red top-left quadrant, stored with the given EXIF orientation.
private func writeTagged(_ name: String, _ type: String, orientation: Int) {
    let ctx = CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
    ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 100, width: 200, height: 100))
    writeImage(name, type, [ctx.makeImage()!], [kCGImagePropertyOrientation: orientation])
}

/// The stored pixels, ignoring any tag: size and which quadrant is red.
private func stored(_ url: URL) -> String {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return "unreadable" }
    let rep = NSBitmapImageRep(cgImage: image)
    var red: [String] = []
    for (label, x, y) in [("TL", 1, 1), ("TR", 3, 1), ("BL", 1, 3), ("BR", 3, 3)] {
        if let c = rep.colorAt(x: image.width * x / 4, y: image.height * y / 4)?.usingColorSpace(.sRGB),
           c.redComponent > 0.6, c.blueComponent < 0.4 { red.append(label) }
    }
    let properties = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any]
    let tag = (properties?["Orientation"] as? Int) ?? 1
    return "\(image.width)x\(image.height) red=\(red.joined()) tag=\(tag)"
}

func verifyOrientation() {
    print("Rotated photos")
    // EXIF 3 is upside down, 6 and 8 are the two quarter turns.
    let expected = [3: "400x200 red=BR tag=1", 6: "200x400 red=TR tag=1", 8: "200x400 red=BL tag=1"]
    for (ext, type) in [("jpg", "public.jpeg"), ("heic", "public.heic")] {
        for (orientation, upright) in expected.sorted(by: { $0.key < $1.key }) {
            for target in [FileFormat.avif, .gif] {
                let name = "turn\(orientation)-\(target.rawValue).\(ext)"
                writeTagged(name, type, orientation: orientation)
                for preserve in [true, false] {
                    check("\(ext) orientation \(orientation) → \(target.label), metadata \(preserve ? "kept" : "dropped")") {
                        let out = try ConversionEngine.convert(source: file(name), to: target, preserveMetadata: preserve).outputURLs[0]
                        let actual = stored(out)
                        if actual != upright { print("        got \(actual), want \(upright)") }
                        return actual == upright
                    }
                }
            }
        }
    }
}
