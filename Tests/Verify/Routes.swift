import AppKit
import PDFKit

/// The document, archive and tool routes, which write through the same staging.
func verifyRoutes() {
    print("Other output routes")
    try! "# One\n\nHello".write(to: file("doc.md"), atomically: true, encoding: .utf8)
    try! "a,b\n1,2\n".write(to: file("table.csv"), atomically: true, encoding: .utf8)
    try! "plain words".write(to: file("words.txt"), atomically: true, encoding: .utf8)
    if ToolLocator.libreOffice != nil && ToolLocator.pandoc != nil {
        for (name, target) in [("doc.md", FileFormat.pdf), ("doc.md", .docx), ("table.csv", .xlsx), ("words.txt", .pdf)] {
            check("\(name) → \(target.label)") { byteCount(try convert(name, to: target)) > 0 }
        }
        check("DOCX → PNG") { byteCount(try convert("doc.docx", to: .png)) > 0 }
        shell("pandoc -o long.docx =(printf 'One\\n\\n```{=openxml}\\n<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>\\n```\\n\\nTwo\\n')")
        check("multi-page DOCX → PNG folder") {
            let pages = try ConversionEngine.convert(source: file("long.docx"), to: .png).outputURLs
            return pages.count == 2 && pages.allSatisfy { byteCount($0) > 0 && $0.deletingLastPathComponent().lastPathComponent == "long pages" }
        }
    } else { skip("documents", "LibreOffice or pandoc missing") }

    if ToolLocator.unar != nil {
        // unar sniffs content, so a zip stands in for a RAR.
        shell("echo hi > inner.txt && zip -q fake.zip inner.txt && mv fake.zip pack.rar")
        check("RAR → ZIP") { shell("unzip -Z1 '\(try convert("pack.rar", to: .zip).path)'") == "inner.txt" }
    }

    var media = CGRect(x: 0, y: 0, width: 200, height: 200)
    let ctx = CGContext(file("two-pages.pdf") as CFURL, mediaBox: &media, nil)!
    for _ in 0..<2 { ctx.beginPDFPage(nil); ctx.fill(CGRect(x: 10, y: 10, width: 50, height: 50)); ctx.endPDFPage() }
    ctx.closePDF()
    check("split PDF") {
        let pages = try ToolsEngine.splitPDF(source: file("two-pages.pdf"))
        return pages.count == 2 && pages.allSatisfy { PDFDocument(url: $0)?.pageCount == 1 }
    }
    check("merge PDF") { PDFDocument(url: try ToolsEngine.mergePDFs(sources: [file("two-pages.pdf"), file("two-pages.pdf")]))?.pageCount == 4 }

    let done = DispatchSemaphore(value: 0)
    var snapshots: [Int] = []
    Task.detached {
        for name in ["clip.mp4", "timed.mov"] {
            if let url = try? await ToolsEngine.videoSnapshot(source: file(name)) { snapshots.append(byteCount(url)) }
        }
        done.signal()
    }
    done.wait()
    check("video snapshot") { snapshots.count == 2 && snapshots.allSatisfy { $0 > 0 } }

    // The same ffmpeg arguments the Trim editor builds.
    shell("ffmpeg -v error -y -f lavfi -i sine=d=3 -f lavfi -i color=red:s=64x64:d=1 -map 0 -map 1 -frames:v 1 -c:a aac -c:v mjpeg -disposition:v attached_pic cover.m4a")
    for (label, codecs) in [("fast", "-c copy"), ("accurate", "-c:s copy")] {
        check("\(label) trim of M4A with cover art") {
            shell("ffmpeg -nostdin -v error -y -ss 0.5 -i cover.m4a -t 1 -map '0:V?' -map '0:a?' -map '0:s?' \(codecs) trim-\(label).m4a")
            return byteCount(file("trim-\(label).m4a")) > 0
        }
    }
}
