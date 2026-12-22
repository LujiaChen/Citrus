import AppKit
import ImageIO

/// An sRGB bitmap with the first row at the top.
struct Bitmap {
    let width: Int, height: Int
    var data: [UInt8]

    init(width: Int, height: Int, draw: (CGContext) -> Void) {
        self.width = width
        self.height = height
        data = [UInt8](repeating: 0, count: width * height * 4)
        data.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.interpolationQuality = .high
            draw(context)
        }
    }

    init(_ image: CGImage) {
        self.init(width: image.width, height: image.height) { $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)) }
    }

    var image: CGImage {
        var copy = data
        return copy.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        }
    }

    /// A 3×3 blur, so that resampling differences of a fraction of a pixel count for little.
    func softened() -> Bitmap {
        var across = self, result = self
        let row = width * 4
        for y in 0..<height {
            for x in 1..<(width - 1) {
                let i = y * row + x * 4
                for k in 0..<3 { across.data[i + k] = UInt8((Int(data[i - 4 + k]) + 2 * Int(data[i + k]) + Int(data[i + 4 + k]) + 2) >> 2) }
            }
        }
        for y in 1..<(height - 1) {
            for i in (y * row)..<((y + 1) * row) where i % 4 != 3 {
                result.data[i] = UInt8((Int(across.data[i - row]) + 2 * Int(across.data[i]) + Int(across.data[i + row]) + 2) >> 2)
            }
        }
        return result
    }
}

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func loadImage(_ path: String) throws -> CGImage {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure("Cannot read the image \(path)") }
    return image
}

func savePNG(_ image: CGImage, _ path: String) throws {
    guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw Failure("Cannot encode \(path)") }
    try FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: URL(fileURLWithPath: path))
}

/// The test pattern: coloured tiles, a fine grid and a label per tile, so that every pixel behind
/// the glass is known and both its bending and its tint can be measured.
func testPattern(width: Int, height: Int) -> CGImage {
    let tile = 240
    func rgb(_ r: Int, _ g: Int, _ b: Int) -> NSColor { NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1) }
    let fills = [rgb(35, 35, 35), rgb(255, 255, 255), rgb(128, 128, 128), rgb(0, 100, 220), rgb(35, 35, 35), rgb(220, 40, 40), rgb(0, 0, 0)]
    return Bitmap(width: width, height: height) { context in
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        for row in 0...(height / tile) {
            for column in 0...(width / tile) {
                let x = column * tile, y = row * tile, kind = (column + row * 3) % fills.count
                fills[kind].setFill()
                NSRect(x: x, y: y, width: tile, height: tile).fill()
                let ink = kind == 1 ? NSColor.black : NSColor.white
                ink.setFill()
                for offset in stride(from: 0, to: tile, by: 40) {
                    NSRect(x: x + offset, y: y, width: 2, height: tile).fill()
                    NSRect(x: x, y: y + offset, width: tile, height: 2).fill()
                }
                ("\(column),\(row)" as NSString).draw(at: NSPoint(x: x + 48, y: y + 90), withAttributes: [
                    .foregroundColor: ink, .font: NSFont.monospacedDigitSystemFont(ofSize: 44, weight: .bold)])
            }
        }
        NSGraphicsContext.restoreGraphicsState()
    }.image
}
