import AppKit
import ImageIO

/// The app's logger writes to ~/Library/Logs; tests stay out of it.
enum DebugLog { static func write(_ message: String) {} }

let fixtures = URL(fileURLWithPath: CommandLine.arguments[1])
var failureCount = 0

func file(_ name: String) -> URL { fixtures.appendingPathComponent(name) }

func check(_ name: String, _ body: () throws -> Bool) {
    do {
        if try body() {
            print("  ok    \(name)")
        } else {
            failureCount += 1
            print("  FAIL  \(name)")
        }
    } catch {
        failureCount += 1
        print("  FAIL  \(name): \(error.localizedDescription)")
    }
}

func skip(_ name: String, _ reason: String) { print("  skip  \(name): \(reason)") }

@discardableResult
func shell(_ command: String) -> String {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
    proc.arguments = ["-c", "export PATH=/opt/homebrew/bin:/usr/local/bin:$PATH; " + command]
    proc.currentDirectoryURL = fixtures
    proc.standardInput = FileHandle.nullDevice
    let pipe = Pipe()
    proc.standardOutput = pipe
    proc.standardError = pipe
    try! proc.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    return (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
}

func byteCount(_ url: URL) -> Int {
    ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? -1
}

func frameCount(_ url: URL) -> Int {
    CGImageSourceCreateWithURL(url as CFURL, nil).map(CGImageSourceGetCount) ?? 0
}

func pixelSize(_ url: URL) -> (Int, Int) {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] else { return (0, 0) }
    return ((p["PixelWidth"] as? Int) ?? 0, (p["PixelHeight"] as? Int) ?? 0)
}

func testImage(_ width: Int, _ height: Int, _ tone: CGFloat = 0.5, alpha: CGFloat = 1) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: tone, green: 0.3, blue: 0.7, alpha: alpha))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    for i in 0..<60 {
        ctx.setFillColor(CGColor(red: CGFloat(i % 7) / 7, green: CGFloat(i % 5) / 5, blue: tone, alpha: alpha))
        ctx.fill(CGRect(x: (i * 37) % width, y: (i * 53) % height, width: 9, height: 9))
    }
    return ctx.makeImage()!
}

func writeImage(_ name: String, _ type: String, _ images: [CGImage], _ properties: [CFString: Any] = [:]) {
    let dest = CGImageDestinationCreateWithURL(file(name) as CFURL, type as CFString, images.count, nil)!
    for image in images { CGImageDestinationAddImage(dest, image, properties as CFDictionary) }
    precondition(CGImageDestinationFinalize(dest))
}

func convert(_ name: String, to target: FileFormat) throws -> URL {
    try ConversionEngine.convert(source: file(name), to: target).outputURLs[0]
}
