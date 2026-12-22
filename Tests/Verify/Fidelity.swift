import AppKit
import PDFKit

private func pixel(_ url: URL, _ x: Double, _ y: Double) -> (Int, Int, Int) {
    let rep = NSBitmapImageRep(data: try! Data(contentsOf: url))!
    let c = rep.colorAt(x: Int(Double(rep.pixelsWide - 1) * x), y: Int(Double(rep.pixelsHigh - 1) * y))!
    return (Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
}

private func partialFiles() -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: fixtures.path)) ?? []).filter { $0.hasPrefix(".citrus-partial") }
}

func verifyFidelity() {
    print("PDF crop box")
    // A green page with a red block; the crop box shows only the red block.
    var media = CGRect(x: 0, y: 0, width: 400, height: 400)
    let pdf = CGContext(file("plain.pdf") as CFURL, mediaBox: &media, nil)!
    pdf.beginPDFPage(nil)
    pdf.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1)); pdf.fill(media)
    pdf.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); pdf.fill(CGRect(x: 200, y: 100, width: 150, height: 60))
    pdf.endPDFPage(); pdf.closePDF()
    let doc = PDFDocument(url: file("plain.pdf"))!
    doc.page(at: 0)!.setBounds(CGRect(x: 200, y: 100, width: 150, height: 60), for: .cropBox)
    doc.write(to: file("cropped.pdf"))
    func isCropped(_ png: URL) -> Bool {
        let (w, h) = pixelSize(png)
        guard w == 300, h == 120 else { return false }
        return [(0.05, 0.05), (0.95, 0.95), (0.5, 0.5)].allSatisfy { let p = pixel(png, $0.0, $0.1); return p.0 > 200 && p.1 < 80 }
    }
    check("PDF → PNG renders only the crop") { isCropped(try convert("cropped.pdf", to: .png)) }
    check("image-only PDF → TXT reports no text") {
        do { _ = try convert("plain.pdf", to: .txt); return false } catch { return !FileManager.default.fileExists(atPath: file("plain.txt").path) }
    }

    print("Metadata")
    writeImage("byline.jpg", "public.jpeg", [testImage(200, 100)], [
        kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCByline: "Jane Secret", kCGImagePropertyIPTCCity: "Boston"],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "Jane Secret"]
    ])
    check("flags IPTC byline and Artist") {
        let report = ToolsEngine.inspectMetadata(url: file("byline.jpg"))
        return report.hasSensitiveMetadata && report.fields.contains { $0.value.contains("Jane Secret") }
    }
    check("stripped copy reads clean") {
        !ToolsEngine.inspectMetadata(url: try ToolsEngine.stripMetadata(source: file("byline.jpg"))).hasSensitiveMetadata
    }

    print("Multi-frame images")
    writeImage("anim.gif", "com.compuserve.gif", (0..<5).map { testImage(120, 80, CGFloat($0) / 5) },
               [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2]])
    writeImage("multi.tiff", "public.tiff", (0..<3).map { testImage(120, 80, CGFloat($0) / 3) })
    check("Remove Metadata keeps GIF frames") { frameCount(try ToolsEngine.stripMetadata(source: file("anim.gif"))) == 5 }
    check("Compress keeps GIF frames or refuses") {
        do { return frameCount(try ToolsEngine.compress(source: file("anim.gif"))) == 5 }
        catch { return error.localizedDescription.contains("already well compressed") }
    }
    check("Compress keeps TIFF pages") { frameCount(try ToolsEngine.compress(source: file("multi.tiff"))) == 3 }
    check("TIFF → PDF keeps pages, so it can replace") {
        let out = try convert("multi.tiff", to: .pdf)
        return PDFDocument(url: out)?.pageCount == 3 && ReplacePolicy.canReplace(source: file("multi.tiff"), target: .pdf, outputs: [out])
    }

    print("HDR video")
    shell("ffmpeg -v error -y -f lavfi -i testsrc=d=1:s=640x360 -vf 'format=p010le,setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc' -c:v hevc_videotoolbox -profile:v main10 -tag:v hvc1 pq.mkv")
    if MediaProbe.probe(file("pq.mkv"))?.isHDR == true {
        func staysHDR(_ url: URL) -> Bool {
            guard let info = MediaProbe.probe(url), let v = info.videos.first else { return false }
            return info.isHDR && info.isDeepColor && v.codec == "hevc"
        }
        check("HDR → MP4 is 10-bit HEVC PQ") { staysHDR(try convert("pq.mkv", to: .mp4)) }
        check("HDR compress stays HDR") {
            let out = try ToolsEngine.compress(source: file("pq.mkv"))
            return out.pathExtension == "mkv" || staysHDR(out)
        }
    } else { skip("HDR", "no 10-bit hardware encoder for the fixture") }

    print("Subtitles")
    func encoded(_ encoding: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
    }
    let samples: [(String, String, String.Encoding)] = [
        ("gbk", "你好世界", encoded(.GB_18030_2000)),
        ("gbk-long", "我们今天要讨论的是这个问题，请大家注意听。", encoded(.GB_18030_2000)),
        ("big5", "我們今天要討論的是這個問題，請大家注意聽。", encoded(.big5)),
        ("sjis", "今日はいい天気ですね。散歩に行きませんか。", .shiftJIS),
        ("latin", "Il était une fois, à côté d’une forêt.", .windowsCP1252)
    ]
    for (name, line, encoding) in samples {
        try! "1\n00:00:01,000 --> 00:00:02,000\n\(line)\n".data(using: encoding)!.write(to: file("\(name).srt"))
        check("\(name) subtitle decodes") {
            try String(contentsOf: try convert("\(name).srt", to: .vtt), encoding: .utf8).contains(line)
        }
    }
    try! """
    WEBVTT
    Kind: captions

    NOTE hidden

    STYLE
    ::cue { color: red }

    intro
    00:01.000 --> 00:02.500 align:start position:0%
    <v Sam><i>Hi</i> &amp; bye</v>

    01:00:03.000 --> 01:00:04.000
    <00:00:03.500><c.yellow>Again</c>
    """.write(to: file("web.vtt"), atomically: true, encoding: .utf8)
    check("VTT → SRT drops headers and settings") {
        let srt = try String(contentsOf: try convert("web.vtt", to: .srt), encoding: .utf8)
        return srt == "1\n00:00:01,000 --> 00:00:02,500\n<i>Hi</i> & bye\n\n2\n01:00:03,000 --> 01:00:04,000\nAgain\n"
    }
    check("VTT → TXT is just the words") {
        try String(contentsOf: try convert("web.vtt", to: .txt), encoding: .utf8) == "Hi & bye\nAgain"
    }

    print("Extra tracks")
    shell("""
    ffmpeg -v error -y -i two.mp4 -i cue.srt -map 0 -map 1 -c copy -c:s mov_text rich.mp4
    ffmpeg -v error -y -f lavfi -i testsrc=d=1:s=160x120 -f lavfi -i sine=d=1 -f lavfi -i sine=500:d=1 -map 0 -map 1 -map 2 -c:v libx264 -pix_fmt yuv420p -c:a aac rich.mkv
    ffmpeg -v error -y -f lavfi -i sine=d=3 -f lavfi -i color=red:s=64x64:d=1 -map 0 -map 1 -frames:v 1 -c:a aac -c:v mjpeg -disposition:v attached_pic art.m4a
    """)
    func tracks(_ url: URL) -> (Int, Int) {
        let info = MediaProbe.probe(url)
        return (info?.audios.count ?? 0, info?.subtitles.count ?? 0)
    }
    check("MP4 → MOV remux keeps both audio and subtitles") { tracks(try convert("rich.mp4", to: .mov)) == (2, 1) }
    check("MP4 → MKV keeps both audio and subtitles") { tracks(try convert("rich.mp4", to: .mkv)) == (2, 1) }
    check("MKV → MP4 re-encode keeps both audio") { tracks(try convert("rich.mkv", to: .mp4)).0 == 2 }
    check("Remove Metadata keeps every track") { tracks(try ToolsEngine.stripMetadata(source: file("rich.mp4"))) == (2, 1) }
    check("Remove Metadata keeps cover art") { MediaProbe.probe(try ToolsEngine.stripMetadata(source: file("art.m4a")))?.attachedPictures.count == 1 }

    print("Staging, timeouts and quit")
    try! "not a video".write(to: file("broken.mp4"), atomically: true, encoding: .utf8)
    check("a failed conversion leaves nothing behind") {
        do { _ = try convert("broken.mp4", to: .mp3); return false }
        catch { return !FileManager.default.fileExists(atPath: file("broken.mp3").path) && partialFiles().isEmpty }
    }
    check("a hung tool times out") {
        let started = Date()
        do { try ConversionEngine.runProcess(executable: "/bin/sleep", arguments: ["30"], timeout: 1); return false }
        catch { return error.localizedDescription.contains("timed out") && Date().timeIntervalSince(started) < 8 }
    }

    // Last: shutdown refuses any further launches.
    check("quit kills children and removes partial output") {
        let done = DispatchSemaphore(value: 0)
        var out: URL?
        DispatchQueue.global().async {
            out = try? OutputFile.create(for: file("clip.mp4"), suffix: "_quit", newExtension: "txt") { partial in
                try "half".write(to: partial, atomically: false, encoding: .utf8)
                try ConversionEngine.runProcess(executable: "/bin/sleep", arguments: ["30"])
            }
            done.signal()
        }
        Thread.sleep(forTimeInterval: 0.5)
        ProcessRegistry.shared.shutdown()
        return done.wait(timeout: .now() + 5) == .success && out == nil && partialFiles().isEmpty
            && !FileManager.default.fileExists(atPath: file("clip_quit.txt").path)
    }
}
