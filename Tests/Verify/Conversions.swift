import AppKit
import PDFKit

func verifyConversions() {
    print("Data safety and conversions")
    shell("""
    ffmpeg -v error -y -f lavfi -i testsrc=d=1:s=160x120 -f lavfi -i sine=d=1 -c:v libx264 -pix_fmt yuv420p -c:a aac clip.mp4
    ffmpeg -v error -y -f lavfi -i testsrc2=d=1:s=160x120 -c:v libx264 -pix_fmt yuv420p clip.mov
    ffmpeg -v error -y -i clip.mp4 -f lavfi -i sine=900:d=1 -map 0:v -map 0:a -map 1:a -c:v copy -c:a aac two.mp4
    printf '1\\n00:00:00,100 --> 00:00:00,900\\nhi\\n' > cue.srt
    ffmpeg -v error -y -i clip.mp4 -i cue.srt -map 0 -map 1 -c copy -c:s mov_text timed.mov
    ffmpeg -v error -y -f lavfi -i sine=d=1 -c:a libmp3lame tone.mp3
    """)

    // Same base name, converted to GIF at the same moment.
    let group = DispatchGroup()
    let lock = NSLock()
    var gifs: [URL] = []
    for name in ["clip.mp4", "clip.mov"] {
        DispatchQueue.global().async(group: group) {
            let reserved = try? ConversionEngine.reserveUniqueOutputURL(for: file(name), newExtension: "gif")
            if let out = try? ConversionEngine.convert(source: file(name), to: .gif, reservedDestination: reserved).outputURLs.first {
                lock.lock(); gifs.append(out); lock.unlock()
            }
        }
    }
    group.wait()
    check("same-named videos get separate GIFs") { Set(gifs.map(\.path)).count == 2 && gifs.allSatisfy { byteCount($0) > 0 } }
    check("TO GIF tool never reuses a name") { try ToolsEngine.videoToGIF(source: file("clip.mp4")) != ToolsEngine.videoToGIF(source: file("clip.mov")) }

    // Replace-original allowlist
    writeImage("pages.tiff", "public.tiff", (0..<3).map { testImage(80, 60, CGFloat($0) / 3) })
    writeImage("opaque.png", "public.png", [testImage(80, 60)])
    writeImage("clear.png", "public.png", [testImage(80, 60, alpha: 0.4)])
    func replaces(_ name: String, _ target: FileFormat) throws -> Bool {
        ReplacePolicy.canReplace(source: file(name), target: target, outputs: [try convert(name, to: target)])
    }
    check("keeps multi-page TIFF after PDF") { try !replaces("pages.tiff", .pdf) || PDFDocument(url: file("pages.pdf"))?.pageCount == 3 }
    check("keeps transparent PNG after JPG") { try !replaces("clear.png", .jpg) }
    check("replaces opaque PNG after JPG") { try replaces("opaque.png", .jpg) }
    check("keeps video after MP3") { try !replaces("clip.mp4", .mp3) }
    check("keeps two-track video when a track is lost") {
        let out = try convert("two.mp4", to: .mkv)
        let kept = MediaProbe.probe(out)?.audios.count == 2
        return ReplacePolicy.canReplace(source: file("two.mp4"), target: .mkv, outputs: [out]) == kept
    }
    check("replaces plain MP4 after MOV") { try replaces("clip.mp4", .mov) }

    // Previously always-failing conversions
    try! "Heading # not markdown\n\n  indented <tag> & more".write(to: file("note.txt"), atomically: true, encoding: .utf8)
    if ToolLocator.pandoc != nil {
        for target in [FileFormat.html, .docx, .epub] {
            check("TXT → \(target.label)") { byteCount(try convert("note.txt", to: target)) > 0 }
        }
        check("TXT stays literal") {
            let html = try String(contentsOf: try convert("note.txt", to: .html), encoding: .utf8)
            return html.contains("Heading # not markdown") && html.contains("&lt;tag&gt;")
        }
    } else { skip("TXT via pandoc", "pandoc not installed") }

    try! "<svg xmlns='http://www.w3.org/2000/svg' width='120' height='60'><rect width='120' height='60' fill='red'/></svg>"
        .write(to: file("box.svg"), atomically: true, encoding: .utf8)
    for target in [FileFormat.png, .jpg, .heic, .tiff, .avif, .gif] {
        check("SVG → \(target.label)") { pixelSize(try convert("box.svg", to: target)) == (120, 60) }
    }
    check("audio → OGG") { byteCount(try convert("tone.mp3", to: .ogg)) > 0 }
    check("MOV with subtitles → MKV") { MediaProbe.probe(try convert("timed.mov", to: .mkv))?.subtitles.count == 1 }
    check("WebP offered only when encodable") {
        ConversionMatrix.commonTargets(for: [file("opaque.png")]).contains(.webp) == ConversionEngine.canProduce(.webp)
    }
    if ConversionEngine.canProduce(.webp) {
        check("PNG → WebP") { byteCount(try convert("opaque.png", to: .webp)) > 0 }
    }

    shell("mkdir -p tree/hollow && echo x > tree/f && (cd tree && zip -r -q -y -nw ../tree.zip .)")
    check("ZIP keeps empty folders") { shell("unzip -Z1 tree.zip").contains("hollow/") }
}
