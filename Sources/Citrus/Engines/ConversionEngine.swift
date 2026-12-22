import Foundation
import AppKit
import ImageIO
import UniformTypeIdentifiers
import PDFKit

enum ConversionError: LocalizedError {
    case unsupported(String)
    case missingTool(String)
    case processFailed(String)
    case ioFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupported(let msg): return "Unsupported conversion: \(msg)"
        case .missingTool(let name): return "Missing tool: \(name)"
        case .processFailed(let msg): return msg
        case .ioFailed(let msg): return msg
        }
    }
}

struct ConversionResult {
    let sourceURL: URL
    let outputURLs: [URL]
}

enum ConversionEngine {
    static func convert(
        source: URL,
        to target: FileFormat,
        jpegQuality: Double = 0.85,
        preserveMetadata: Bool = true,
        reservedDestination: URL? = nil
    ) throws -> ConversionResult {
        guard FileManager.default.fileExists(atPath: source.path) else {
            if let reservedDestination { try? FileManager.default.removeItem(at: reservedDestination) }
            throw ConversionError.ioFailed("File not found (it may have been moved, renamed, or deleted): \(source.lastPathComponent)")
        }
        guard let sourceFormat = FileFormat.detect(from: source) else {
            if let reservedDestination { try? FileManager.default.removeItem(at: reservedDestination) }
            throw ConversionError.unsupported(source.pathExtension)
        }

        do {
            // PDF -> Images / TXT
            if sourceFormat == .pdf {
                return try convertPDF(source: source, to: target, jpegQuality: jpegQuality, reservedDestination: reservedDestination)
            }

            // Images -> PDF
            if sourceFormat.category == .image && target == .pdf {
                let out = try convertImageToPDF(source: source, reservedDestination: reservedDestination)
                return ConversionResult(sourceURL: source, outputURLs: [out])
            }

            // Images -> Images
            if sourceFormat.category == .image && target.category == .image {
                let out = try convertImage(
                    source: source,
                    sourceFormat: sourceFormat,
                    to: target,
                    jpegQuality: jpegQuality,
                    preserveMetadata: preserveMetadata,
                    reservedDestination: reservedDestination
                )
                return ConversionResult(sourceURL: source, outputURLs: [out])
            }

            // Video / Audio -> ffmpeg
            if sourceFormat.category == .video || sourceFormat.category == .audio {
                let out = try convertMediaWithFFmpeg(source: source, to: target, reservedDestination: reservedDestination)
                return ConversionResult(sourceURL: source, outputURLs: [out])
            }

            // Subtitles SRT <-> VTT <-> TXT
            if sourceFormat.category == .subtitle {
                let out = try convertSubtitle(source: source, sourceFormat: sourceFormat, to: target, reservedDestination: reservedDestination)
                return ConversionResult(sourceURL: source, outputURLs: [out])
            }

            // Documents & Spreadsheets (Phase 3: LibreOffice / pandoc)
            if sourceFormat.category == .document || sourceFormat.category == .spreadsheet {
                return try convertDocumentOrSpreadsheet(
                    source: source,
                    sourceFormat: sourceFormat,
                    to: target,
                    jpegQuality: jpegQuality,
                    reservedDestination: reservedDestination
                )
            }

            // Archive RAR -> ZIP
            if sourceFormat == .rar && target == .zip {
                let out = try convertRARToZIP(source: source, reservedDestination: reservedDestination)
                return ConversionResult(sourceURL: source, outputURLs: [out])
            }

            throw ConversionError.unsupported("\(sourceFormat.label) → \(target.label)")
        } catch {
            if let reservedDestination {
                try? FileManager.default.removeItem(at: reservedDestination)
            }
            throw error
        }
    }

    // MARK: - Helpers

    static func uniqueOutputURL(for source: URL, newExtension: String, suffix: String = "") -> URL {
        let dir = source.deletingLastPathComponent()
        let base = source.deletingPathExtension().lastPathComponent + suffix
        let fm = FileManager.default
        var candidate = dir.appendingPathComponent(base).appendingPathExtension(newExtension)
        var counter = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(base) (\(counter))").appendingPathExtension(newExtension)
            counter += 1
        }
        return candidate
    }

    static func pdfMediaBoxDictionary(_ rect: CGRect) -> CFDictionary {
        var box = rect
        let data = Data(bytes: &box, count: MemoryLayout<CGRect>.size) as CFData
        return [kCGPDFContextMediaBox: data] as CFDictionary
    }

    static func orientedPDFPageSize(_ page: PDFPage, box: PDFDisplayBox = .mediaBox) -> CGSize {
        let b = page.bounds(for: box)
        let rot = ((page.rotation % 360) + 360) % 360
        return (rot == 90 || rot == 270) ? CGSize(width: b.height, height: b.width) : b.size
    }

    static func loadOrientedCGImage(from url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return loadOrientedCGImage(from: src)
    }

    static func loadOrientedCGImage(from src: CGImageSource) -> CGImage? {
        let props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any]) ?? [:]
        let orientation = (props[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1
        if orientation == 1 {
            return CGImageSourceCreateImageAtIndex(src, 0, nil)
        }
        let rawW = (props[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue ?? 0
        let rawH = (props[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue ?? 0
        let maxDim = max(rawW, rawH)
        if maxDim > 0 {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDim
            ]
            if let upright = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                return upright
            }
        }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    static func reserveUniqueOutputURL(for source: URL, newExtension: String, suffix: String = "") throws -> URL {
        let dir = source.deletingLastPathComponent()
        let base = source.deletingPathExtension().lastPathComponent + suffix
        var counter = 1
        while counter < 10_000 {
            let name = counter == 1 ? base : "\(base) (\(counter))"
            let candidate = dir.appendingPathComponent(name).appendingPathExtension(newExtension)
            let fd = open(candidate.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
            if fd >= 0 {
                close(fd)
                return candidate
            }
            if errno != EEXIST {
                throw ConversionError.ioFailed("Cannot create output file \(candidate.lastPathComponent): \(String(cString: strerror(errno)))")
            }
            counter += 1
        }
        throw ConversionError.ioFailed("Could not allocate a unique output name for \(source.lastPathComponent)")
    }

    private static func createUniqueOutputFolder(for source: URL, suffix: String) throws -> URL {
        let dir = source.deletingLastPathComponent()
        let base = source.deletingPathExtension().lastPathComponent + suffix
        let fm = FileManager.default
        var counter = 1
        while counter < 10_000 {
            let name = counter == 1 ? base : "\(base) (\(counter))"
            let candidate = dir.appendingPathComponent(name, isDirectory: true)
            do {
                try fm.createDirectory(at: candidate, withIntermediateDirectories: false)
                return candidate
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
                counter += 1
            }
        }
        throw ConversionError.ioFailed("Could not allocate a unique output folder for \(source.lastPathComponent)")
    }

    static func uniqueDestination(dir: URL, fileName: String) -> URL {
        let fm = FileManager.default
        var candidate = dir.appendingPathComponent(fileName)
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var count = 2
        while fm.fileExists(atPath: candidate.path) {
            let next = ext.isEmpty ? "\(base) (\(count))" : "\(base) (\(count)).\(ext)"
            candidate = dir.appendingPathComponent(next)
            count += 1
        }
        return candidate
    }

    private static func convertRARToZIP(source: URL, reservedDestination: URL? = nil) throws -> URL {
        guard let unar = ToolLocator.unar else {
            throw ConversionError.missingTool("unar (brew install unar)")
        }
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("citrus_rar_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        try runProcess(executable: unar, arguments: ["-q", "-D", "-nr", "-o", tempDir.path, "--", source.path])

        let items = try fm.contentsOfDirectory(atPath: tempDir.path)
        guard !items.isEmpty else {
            throw ConversionError.ioFailed("Archive is empty: \(source.lastPathComponent)")
        }

        let dest = try reservedDestination ?? reserveUniqueOutputURL(for: source, newExtension: "zip")
        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
        do {
            try runProcess(
                executable: "/usr/bin/zip",
                arguments: ["-r", "-q", "-y", "-nw", dest.path, "."],
                currentDirectory: tempDir
            )
        } catch {
            try? fm.removeItem(at: dest)
            throw error
        }
        return dest
    }

    // MARK: - Documents & Spreadsheets (Phase 3: LibreOffice / pandoc)

    private static func convertDocumentOrSpreadsheet(
        source: URL,
        sourceFormat: FileFormat,
        to target: FileFormat,
        jpegQuality: Double,
        reservedDestination: URL? = nil
    ) throws -> ConversionResult {
        // Apple Pages (.pages) -> Pages.app AppleScript export (native fidelity), fallback to LibreOffice.
        if sourceFormat == .pages {
            return try convertPages(
                source: source,
                to: target,
                jpegQuality: jpegQuality,
                reservedDestination: reservedDestination
            )
        }

        // Fast direct TXT <-> MD without subprocess overhead.
        if (sourceFormat == .txt && target == .md) || (sourceFormat == .md && target == .txt) {
            let dest = try reservedDestination ?? reserveUniqueOutputURL(for: source, newExtension: target.fileExtension)
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: source, to: dest)
            return ConversionResult(sourceURL: source, outputURLs: [dest])
        }

        // Office (DOCX / PPTX) -> Images (JPG / PNG) via LibreOffice temp PDF -> native PDF renderer.
        if (sourceFormat == .docx || sourceFormat == .pptx) && (target == .png || target == .jpg) {
            let fm = FileManager.default
            let tempDir = fm.temporaryDirectory.appendingPathComponent("citrus_office_img_\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tempDir) }

            let tempPDF = try runLibreOfficeConvert(source: source, toExtension: "pdf", outputDir: tempDir)
            let namedTempPDF = tempDir.appendingPathComponent(source.deletingPathExtension().lastPathComponent).appendingPathExtension("pdf")
            if tempPDF.path != namedTempPDF.path {
                try? fm.removeItem(at: namedTempPDF)
                try fm.moveItem(at: tempPDF, to: namedTempPDF)
            }
            let pdfResult = try convertPDF(source: namedTempPDF, to: target, jpegQuality: jpegQuality, reservedDestination: nil)
            let destDir = source.deletingLastPathComponent()
            var finalURLs: [URL] = []
            for out in pdfResult.outputURLs {
                let parent = out.deletingLastPathComponent()
                if parent.path == tempDir.path {
                    let finalDest = try reservedDestination ?? reserveUniqueOutputURL(for: source, newExtension: target.fileExtension)
                    try? fm.removeItem(at: finalDest)
                    try fm.moveItem(at: out, to: finalDest)
                    finalURLs.append(finalDest)
                } else {
                    if let reservedDestination {
                        try? fm.removeItem(at: reservedDestination)
                    }
                    let targetFolder = uniqueDestination(dir: destDir, fileName: parent.lastPathComponent)
                    try fm.moveItem(at: parent, to: targetFolder)
                    let items = try fm.contentsOfDirectory(at: targetFolder, includingPropertiesForKeys: nil).sorted { $0.lastPathComponent < $1.lastPathComponent }
                    return ConversionResult(sourceURL: source, outputURLs: items)
                }
            }
            return ConversionResult(sourceURL: source, outputURLs: finalURLs)
        }

        // MD / EPUB -> PDF via pandoc temp DOCX -> LibreOffice PDF (clean formatting without requiring LaTeX).
        if (sourceFormat == .md || sourceFormat == .epub) && target == .pdf {
            let fm = FileManager.default
            let tempDir = fm.temporaryDirectory.appendingPathComponent("citrus_doc_pdf_\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tempDir) }

            let tempDOCX = tempDir.appendingPathComponent("intermediate.docx")
            try runPandocConvert(source: source, sourceFormat: sourceFormat, to: .docx, destination: tempDOCX)
            let tempPDF = try runLibreOfficeConvert(source: tempDOCX, toExtension: "pdf", outputDir: tempDir)
            let dest = try reservedDestination ?? reserveUniqueOutputURL(for: source, newExtension: "pdf")
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: tempPDF, to: dest)
            return ConversionResult(sourceURL: source, outputURLs: [dest])
        }

        // LibreOffice routes: layout-faithful Office/PDF/CSV conversions.
        let useLibreOffice: Bool = {
            switch (sourceFormat, target) {
            case (.docx, .pdf), (.pptx, .pdf), (.xlsx, .pdf), (.xlsx, .csv), (.csv, .xlsx), (.csv, .pdf), (.html, .pdf), (.txt, .pdf):
                return true
            default:
                return false
            }
        }()

        if useLibreOffice {
            let fm = FileManager.default
            let tempDir = fm.temporaryDirectory.appendingPathComponent("citrus_lo_\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tempDir) }

            let produced = try runLibreOfficeConvert(source: source, toExtension: target.fileExtension, outputDir: tempDir)
            let dest = try reservedDestination ?? reserveUniqueOutputURL(for: source, newExtension: target.fileExtension)
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: produced, to: dest)
            return ConversionResult(sourceURL: source, outputURLs: [dest])
        }

        // Pandoc routes: fast structured text conversions.
        let dest = try reservedDestination ?? reserveUniqueOutputURL(for: source, newExtension: target.fileExtension)
        try? FileManager.default.removeItem(at: dest)
        try runPandocConvert(source: source, sourceFormat: sourceFormat, to: target, destination: dest)
        return ConversionResult(sourceURL: source, outputURLs: [dest])
    }

    private static func runLibreOfficeConvert(source: URL, toExtension ext: String, outputDir: URL) throws -> URL {
        guard let soffice = ToolLocator.libreOffice else {
            throw ConversionError.missingTool("LibreOffice (expected at /Applications/LibreOffice.app)")
        }
        let fm = FileManager.default
        let profileDir = fm.temporaryDirectory.appendingPathComponent("citrus_lo_profile_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: profileDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: profileDir) }

        let profileArg = "-env:UserInstallation=\(profileDir.absoluteString)"
        try runProcess(
            executable: soffice,
            arguments: [profileArg, "--headless", "--convert-to", ext, "--outdir", outputDir.path, source.path]
        )

        let baseName = source.deletingPathExtension().lastPathComponent
        let expected = outputDir.appendingPathComponent(baseName).appendingPathExtension(ext)
        if fm.fileExists(atPath: expected.path) {
            let attrs = try? fm.attributesOfItem(atPath: expected.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            guard size > 0 else {
                throw ConversionError.ioFailed("LibreOffice produced an empty file for \(source.lastPathComponent)")
            }
            return expected
        }

        let items = try fm.contentsOfDirectory(at: outputDir, includingPropertiesForKeys: [.fileSizeKey])
        if let found = items.first(where: { $0.pathExtension.lowercased() == ext.lowercased() }) {
            let size = (try? found.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size > 0 else {
                throw ConversionError.ioFailed("LibreOffice produced an empty file for \(source.lastPathComponent)")
            }
            return found
        }
        throw ConversionError.processFailed("LibreOffice failed to convert \(source.lastPathComponent) to .\(ext)")
    }

    private static func runPandocConvert(source: URL, sourceFormat: FileFormat, to target: FileFormat, destination: URL) throws {
        guard let pandoc = ToolLocator.pandoc else {
            throw ConversionError.missingTool("pandoc (brew install pandoc)")
        }

        // pandoc has no plain-text reader, so hand it escaped HTML that keeps the text literal.
        var input = source
        var tempHTML: URL?
        if sourceFormat == .txt {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("citrus_txt_\(UUID().uuidString).html")
            try plainTextHTML(from: source).write(to: url, atomically: true, encoding: .utf8)
            tempHTML = url
            input = url
        }
        defer { if let tempHTML { try? FileManager.default.removeItem(at: tempHTML) } }

        let fromFormat: String = {
            switch sourceFormat {
            case .md: return "markdown"
            case .txt: return "html"
            case .html: return "html"
            case .epub: return "epub"
            case .docx: return "docx"
            default: return sourceFormat.rawValue
            }
        }()

        let toFormat: String = {
            switch target {
            case .md: return "markdown"
            case .txt: return "plain"
            case .html: return "html"
            case .epub: return "epub"
            case .docx: return "docx"
            default: return target.rawValue
            }
        }()

        var args = ["--sandbox", "-f", fromFormat, "-t", toFormat, "-o", destination.path]
        if target == .html || target == .epub {
            args.append("--standalone")
        }
        if sourceFormat == .txt {
            let title = source.deletingPathExtension().lastPathComponent
            args += ["--metadata", "\(target == .epub ? "title" : "pagetitle")=\(title)"]
        }
        args.append(input.path)

        try runProcess(executable: pandoc, arguments: args)

        let attrs = try? FileManager.default.attributesOfItem(atPath: destination.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else {
            try? FileManager.default.removeItem(at: destination)
            throw ConversionError.ioFailed("pandoc produced an empty file for \(source.lastPathComponent)")
        }
    }

    private static func plainTextHTML(from source: URL) throws -> String {
        let data = try Data(contentsOf: source)
        let text = (String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let paragraphs = text.components(separatedBy: "\n\n").map { block -> String in
            let lines = block.components(separatedBy: "\n").map { line -> String in
                let indent = line.prefix { $0 == " " || $0 == "\t" }
                let rest = line.dropFirst(indent.count)
                    .replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;")
                return String(repeating: "&nbsp;", count: indent.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }) + rest
            }
            return "<p>" + lines.joined(separator: "<br />\n") + "</p>"
        }
        return "<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head><body>\n"
            + paragraphs.joined(separator: "\n") + "\n</body></html>\n"
    }

    private static let pagesScriptLock = NSLock()

    private static func convertPages(
        source: URL,
        to target: FileFormat,
        jpegQuality: Double,
        reservedDestination: URL? = nil
    ) throws -> ConversionResult {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("citrus_pages_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        // Direct Pages.app AppleScript export targets.
        let directPagesFormat: String? = {
            switch target {
            case .pdf: return "PDF"
            case .docx: return "Microsoft Word"
            case .txt: return "unformatted text"
            case .epub: return "EPUB"
            default: return nil
            }
        }()

        // Helper: produce an intermediate file (e.g. PDF or DOCX) via Pages.app natively.
        // Only fall back to LibreOffice when Pages.app is not installed — LibreOffice's .pages importer
        // drops CJK/emoji glyphs on modern iWork files, so silent fallback produces garbled PDFs.
        func exportPagesFile(to format: FileFormat, pagesFormatName: String, outputDir: URL) throws -> URL {
            let expected = outputDir.appendingPathComponent(source.deletingPathExtension().lastPathComponent)
                .appendingPathExtension(format.fileExtension)
            if ToolLocator.pagesApp != nil {
                do {
                    try runPagesAppExport(source: source, destination: expected, pagesFormatName: pagesFormatName)
                    return expected
                } catch {
                    DebugLog.write("Pages.app export failed for \(source.lastPathComponent) -> \(format.label): \(error.localizedDescription)")
                    try? fm.removeItem(at: expected)
                    throw ConversionError.processFailed("Pages export failed: \(error.localizedDescription)")
                }
            }
            return try runLibreOfficeConvert(source: source, toExtension: format.fileExtension, outputDir: outputDir)
        }

        // PAGES -> PNG / JPG via temp PDF -> native PDF renderer.
        if target == .png || target == .jpg {
            let tempPDF = try exportPagesFile(to: .pdf, pagesFormatName: "PDF", outputDir: tempDir)
            let namedTempPDF = tempDir.appendingPathComponent(source.deletingPathExtension().lastPathComponent).appendingPathExtension("pdf")
            if tempPDF.path != namedTempPDF.path {
                try? fm.removeItem(at: namedTempPDF)
                try fm.moveItem(at: tempPDF, to: namedTempPDF)
            }
            let pdfResult = try convertPDF(source: namedTempPDF, to: target, jpegQuality: jpegQuality, reservedDestination: nil)
            let destDir = source.deletingLastPathComponent()
            var finalURLs: [URL] = []
            for out in pdfResult.outputURLs {
                let parent = out.deletingLastPathComponent()
                if parent.path == tempDir.path {
                    let finalDest = try reservedDestination ?? reserveUniqueOutputURL(for: source, newExtension: target.fileExtension)
                    try? fm.removeItem(at: finalDest)
                    try fm.moveItem(at: out, to: finalDest)
                    finalURLs.append(finalDest)
                } else {
                    if let reservedDestination {
                        try? fm.removeItem(at: reservedDestination)
                    }
                    let targetFolder = uniqueDestination(dir: destDir, fileName: parent.lastPathComponent)
                    try fm.moveItem(at: parent, to: targetFolder)
                    let items = try fm.contentsOfDirectory(at: targetFolder, includingPropertiesForKeys: nil).sorted { $0.lastPathComponent < $1.lastPathComponent }
                    return ConversionResult(sourceURL: source, outputURLs: items)
                }
            }
            return ConversionResult(sourceURL: source, outputURLs: finalURLs)
        }

        // PAGES -> MD / HTML via temp DOCX -> pandoc.
        if target == .md || target == .html {
            let tempDOCX = try exportPagesFile(to: .docx, pagesFormatName: "Microsoft Word", outputDir: tempDir)
            let dest = try reservedDestination ?? reserveUniqueOutputURL(for: source, newExtension: target.fileExtension)
            try? fm.removeItem(at: dest)
            try runPandocConvert(source: tempDOCX, sourceFormat: .docx, to: target, destination: dest)
            return ConversionResult(sourceURL: source, outputURLs: [dest])
        }

        // Direct PAGES -> PDF / DOCX / TXT / EPUB.
        guard let pagesFormatName = directPagesFormat else {
            throw ConversionError.unsupported("PAGES → \(target.label)")
        }
        let produced = try exportPagesFile(to: target, pagesFormatName: pagesFormatName, outputDir: tempDir)
        let dest = try reservedDestination ?? reserveUniqueOutputURL(for: source, newExtension: target.fileExtension)
        try? fm.removeItem(at: dest)
        try fm.moveItem(at: produced, to: dest)
        return ConversionResult(sourceURL: source, outputURLs: [dest])
    }

    private static func runPagesAppExport(source: URL, destination: URL, pagesFormatName: String) throws {
        // Serialize AppleScript calls against Pages.app to avoid colliding document windows.
        pagesScriptLock.lock()
        defer { pagesScriptLock.unlock() }

        guard let appPath = ToolLocator.pagesApp else {
            throw ConversionError.missingTool("Pages.app")
        }
        // Resolve the real bundle identifier so osascript compiles against the exact installed Pages
        // dictionary (classic Pages uses com.apple.iWork.Pages; Creator Studio / newer builds may differ).
        func escapeAppleScriptString(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\")
             .replacingOccurrences(of: "\"", with: "\\\"")
             .replacingOccurrences(of: "\n", with: "")
             .replacingOccurrences(of: "\r", with: "")
        }
        let targetSpec: String
        if let bid = Bundle(path: appPath)?.bundleIdentifier, !bid.isEmpty {
            targetSpec = "id \"\(escapeAppleScriptString(bid))\""
        } else {
            targetSpec = "\"\(escapeAppleScriptString(appPath))\""
        }

        let script = """
        on run argv
            set srcPath to item 1 of argv
            set dstPath to item 2 of argv
            set wasOpen to false
            tell application \(targetSpec)
                set targetAlias to POSIX file srcPath as alias
                try
                    repeat with d in documents
                        try
                            if (file of d) as alias is targetAlias then
                                set wasOpen to true
                                set doc to d
                                exit repeat
                            end if
                        end try
                    end repeat
                end try
                if not wasOpen then
                    set doc to open targetAlias
                end if
                try
                    export doc to (POSIX file dstPath) as \(pagesFormatName)
                    if not wasOpen then
                        close doc saving no
                    end if
                on error errMsg number errNum
                    if not wasOpen then
                        try
                            close doc saving no
                        end try
                    end if
                    error errMsg number errNum
                end try
            end tell
        end run
        """

        try runProcess(
            executable: "/usr/bin/osascript",
            arguments: ["-e", script, source.path, destination.path],
            timeout: 45.0
        )

        let attrs = try? FileManager.default.attributesOfItem(atPath: destination.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else {
            try? FileManager.default.removeItem(at: destination)
            throw ConversionError.ioFailed("Pages.app produced an empty file for \(source.lastPathComponent)")
        }
    }

    // MARK: - Images

    private static let supportedDestinationUTIs: Set<String> = {
        Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
    }()

    static func supportsImageIODestination(_ uti: String) -> Bool {
        supportedDestinationUTIs.contains(uti)
    }

    private static func convertImage(
        source: URL,
        sourceFormat: FileFormat,
        to target: FileFormat,
        jpegQuality: Double,
        preserveMetadata: Bool,
        reservedDestination: URL? = nil
    ) throws -> URL {
        let dest = try reservedDestination ?? reserveUniqueOutputURL(for: source, newExtension: target.fileExtension)

        let targetUTType: UTType?
        switch target {
        case .jpg: targetUTType = .jpeg
        case .png: targetUTType = .png
        case .heic: targetUTType = .heic
        case .tiff: targetUTType = .tiff
        case .gif: targetUTType = .gif
        case .webp: targetUTType = .webP
        case .avif: targetUTType = UTType("public.avif")
        default: targetUTType = nil
        }

        if sourceFormat == .svg {
            try renderSVG(source: source, to: target, utType: targetUTType, destination: dest, jpegQuality: jpegQuality)
            return dest
        }

        // Prefer native ImageIO when source isn't SVG and destination UTI is supported.
        if let utType = targetUTType,
           supportedDestinationUTIs.contains(utType.identifier),
           let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
           let cgImage = preserveMetadata
               ? CGImageSourceCreateImageAtIndex(imageSource, 0, nil)
               : loadOrientedCGImage(from: imageSource),
           let destination = CGImageDestinationCreateWithURL(dest as CFURL, utType.identifier as CFString, 1, nil) {
            var props: [CFString: Any] = [:]
            if preserveMetadata, let meta = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any] {
                props = meta
            }
            if target == .jpg || target == .heic || target == .webp || target == .avif {
                props[kCGImageDestinationLossyCompressionQuality] = jpegQuality
            }
            let outputCGImage: CGImage
            if target == .jpg,
               (cgImage.alphaInfo == .premultipliedFirst || cgImage.alphaInfo == .premultipliedLast ||
                cgImage.alphaInfo == .first || cgImage.alphaInfo == .last),
               let cs = CGColorSpace(name: CGColorSpace.sRGB),
               let ctx = CGContext(data: nil, width: cgImage.width, height: cgImage.height, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                let rect = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
                ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                ctx.fill(rect)
                ctx.draw(cgImage, in: rect)
                outputCGImage = ctx.makeImage() ?? cgImage
            } else {
                outputCGImage = cgImage
            }
            CGImageDestinationAddImage(destination, outputCGImage, props as CFDictionary)
            if CGImageDestinationFinalize(destination) {
                return dest
            }
            try? FileManager.default.removeItem(at: dest)
        }

        // Fallback to ffmpeg (WebP encoding, or ImageIO decode/encode failure).
        guard let ffmpeg = ToolLocator.ffmpeg else {
            if let utType = targetUTType, !supportedDestinationUTIs.contains(utType.identifier) {
                throw ConversionError.missingTool("ffmpeg (required for \(target.label) encoding)")
            }
            throw ConversionError.ioFailed("Failed to convert image \(source.lastPathComponent)")
        }

        var args = ["-nostdin", "-loglevel", "error", "-y", "-i", source.path]
        if target == .webp {
            args += ["-q:v", "\(Int((jpegQuality * 100).rounded()))"]
        } else if target == .avif {
            args += ["-crf", "\(Int((1.0 - jpegQuality) * 40 + 18))", "-still-picture", "1", "-cpu-used", "4"]
        } else if target == .jpg {
            let qv = max(2, min(31, Int(((1.0 - jpegQuality) * 29.0 + 2.0).rounded())))
            args += ["-q:v", "\(qv)"]
        }
        if !preserveMetadata {
            args += ["-map_metadata", "-1"]
        }
        args.append(dest.path)
        try runProcess(executable: ffmpeg, arguments: args)
        return dest
    }

    /// ffmpeg is usually built without an SVG decoder, so AppKit rasterises at the document's own size.
    private static func renderSVG(source: URL, to target: FileFormat, utType: UTType?, destination: URL, jpegQuality: Double) throws {
        let failure = ConversionError.ioFailed("Could not render \(source.lastPathComponent)")
        guard let image = NSImage(contentsOf: source), image.size.width > 0, image.size.height > 0 else { throw failure }
        let scale = min(1.0, 8192.0 / max(image.size.width, image.size.height))
        let width = max(1, Int((image.size.width * scale).rounded()))
        let height = max(1, Int((image.size.height * scale).rounded()))
        let alpha: CGImageAlphaInfo = target == .jpg ? .noneSkipLast : .premultipliedLast
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space, bitmapInfo: alpha.rawValue) else { throw failure }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        if target == .jpg {
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(rect)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        image.draw(in: rect)
        NSGraphicsContext.restoreGraphicsState()
        guard let rendered = ctx.makeImage() else { throw failure }

        func write(_ type: UTType, to url: URL) throws {
            guard let out = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { throw failure }
            let props = [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary
            CGImageDestinationAddImage(out, rendered, props)
            guard CGImageDestinationFinalize(out) else { throw failure }
        }

        if let utType, supportedDestinationUTIs.contains(utType.identifier) {
            try write(utType, to: destination)
            return
        }
        guard let ffmpeg = ToolLocator.ffmpeg else {
            throw ConversionError.missingTool("ffmpeg (required for \(target.label) encoding)")
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("citrus_svg_\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: temp) }
        try write(.png, to: temp)
        try runProcess(executable: ffmpeg, arguments: ["-nostdin", "-loglevel", "error", "-y", "-i", temp.path,
                                                       "-q:v", "\(Int((jpegQuality * 100).rounded()))", destination.path])
    }

    private static func convertImageToPDF(source: URL, reservedDestination: URL? = nil) throws -> URL {
        guard let image = NSImage(contentsOf: source),
              let page = PDFPage(image: image) else {
            throw ConversionError.ioFailed("Cannot build PDF from \(source.lastPathComponent)")
        }
        let doc = PDFDocument()
        doc.insert(page, at: 0)
        let dest = try reservedDestination ?? reserveUniqueOutputURL(for: source, newExtension: "pdf")
        guard doc.write(to: dest) else {
            try? FileManager.default.removeItem(at: dest)
            throw ConversionError.ioFailed("Failed to write PDF \(dest.lastPathComponent)")
        }
        return dest
    }

    // MARK: - PDF

    private static func convertPDF(source: URL, to target: FileFormat, jpegQuality: Double, reservedDestination: URL? = nil) throws -> ConversionResult {
        guard let doc = PDFDocument(url: source) else {
            throw ConversionError.ioFailed("Cannot open PDF \(source.lastPathComponent)")
        }
        guard !doc.isLocked else {
            throw ConversionError.ioFailed("PDF is password-protected: \(source.lastPathComponent)")
        }

        if target == .txt {
            let dest = try reservedDestination ?? reserveUniqueOutputURL(for: source, newExtension: "txt")
            let text = doc.string ?? ""
            try text.write(to: dest, atomically: true, encoding: .utf8)
            return ConversionResult(sourceURL: source, outputURLs: [dest])
        }

        guard target == .jpg || target == .png else {
            throw ConversionError.unsupported("PDF → \(target.label)")
        }

        let pageCount = doc.pageCount
        guard pageCount > 0 else {
            throw ConversionError.ioFailed("PDF has no pages: \(source.lastPathComponent)")
        }
        var outputs: [URL] = []
        var failedPages: [Int] = []

        let outputDir: URL?
        if pageCount > 1 {
            outputDir = try createUniqueOutputFolder(for: source, suffix: " pages")
        } else {
            outputDir = nil
        }
        let singleDest: URL?
        if pageCount == 1 {
            singleDest = try reservedDestination ?? reserveUniqueOutputURL(for: source, newExtension: target.fileExtension)
        } else {
            singleDest = nil
        }

        let utType: UTType = target == .jpg ? .jpeg : .png
        let props: CFDictionary? = target == .jpg
            ? ([kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
            : nil
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let desiredScale: CGFloat = 2.0
        let maxEdge: CGFloat = 4096.0

        for i in 0..<pageCount {
            autoreleasepool {
                guard let page = doc.page(at: i) else {
                    failedPages.append(i + 1)
                    return
                }
                let displaySize = orientedPDFPageSize(page)
                let scale = min(desiredScale, maxEdge / max(displaySize.width, displaySize.height, 1))
                let pixelW = max(1, Int((displaySize.width * scale).rounded()))
                let pixelH = max(1, Int((displaySize.height * scale).rounded()))
                guard let ctx = CGContext(
                    data: nil,
                    width: pixelW,
                    height: pixelH,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else {
                    failedPages.append(i + 1)
                    return
                }

                ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
                ctx.scaleBy(x: scale, y: scale)
                page.draw(with: .mediaBox, to: ctx)

                guard let cgImage = ctx.makeImage() else {
                    failedPages.append(i + 1)
                    return
                }

                let dest: URL
                if let outputDir {
                    let name = String(format: "page_%03d.%@", i + 1, target.fileExtension)
                    dest = outputDir.appendingPathComponent(name)
                } else {
                    dest = singleDest!
                }

                guard let destination = CGImageDestinationCreateWithURL(dest as CFURL, utType.identifier as CFString, 1, nil) else {
                    failedPages.append(i + 1)
                    return
                }
                CGImageDestinationAddImage(destination, cgImage, props)
                if CGImageDestinationFinalize(destination) {
                    outputs.append(dest)
                } else {
                    try? FileManager.default.removeItem(at: dest)
                    failedPages.append(i + 1)
                }
            }
        }

        if outputs.count != pageCount {
            if let outputDir {
                try? FileManager.default.removeItem(at: outputDir)
            } else if let singleDest {
                try? FileManager.default.removeItem(at: singleDest)
            }
            let pagesList = failedPages.map(String.init).joined(separator: ", ")
            throw ConversionError.ioFailed("Failed to render page(s) \(pagesList) of \(source.lastPathComponent)")
        }

        return ConversionResult(sourceURL: source, outputURLs: outputs)
    }

    // MARK: - Video & Audio (FFmpeg)

    struct FFmpegCapabilities: Sendable {
        var hasH264VT = false
        var hasHEVCVT = false
        var hasAACAT = false
        var hasX264 = false
        var hasX265 = false
        var hasVP9 = false
        var hasOpus = false
        var hasVorbis = false
        var hasMP3 = false
        var hasWebP = false
    }

    /// Whether this Mac can actually encode `target`. With no ffmpeg at all, media slices stay
    /// visible so the failure can say what to install.
    static func canProduce(_ target: FileFormat) -> Bool {
        if target == .webp && supportsImageIODestination(UTType.webP.identifier) { return true }
        guard ToolLocator.ffmpeg != nil else { return target != .webp }
        let caps = currentFFmpegCapabilities()
        switch target {
        case .webp: return caps.hasWebP
        case .mp3: return caps.hasMP3
        case .ogg: return caps.hasVorbis || caps.hasOpus
        case .opus: return caps.hasOpus
        case .webm: return caps.hasVP9 && caps.hasOpus
        case .mp4, .mov: return caps.hasH264VT || caps.hasX264
        default: return true
        }
    }

    private static let ffmpegCapsLock = NSLock()
    private static var cachedFFmpegCaps: (key: String, caps: FFmpegCapabilities)?

    static func currentFFmpegCapabilities() -> FFmpegCapabilities {
        guard let ffmpeg = ToolLocator.ffmpeg else {
            return FFmpegCapabilities()
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: ffmpeg)
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let cacheKey = "\(ffmpeg)@\(mtime)"

        ffmpegCapsLock.lock()
        if let cached = cachedFFmpegCaps, cached.key == cacheKey {
            ffmpegCapsLock.unlock()
            return cached.caps
        }
        ffmpegCapsLock.unlock()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpeg)
        proc.arguments = ["-hide_banner", "-encoders"]
        proc.standardInput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        let out = Pipe()
        proc.standardOutput = out
        guard (try? proc.run()) != nil else {
            return FFmpegCapabilities()
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let text = String(data: data, encoding: .utf8) ?? ""
        let caps = FFmpegCapabilities(
            hasH264VT: text.contains("h264_videotoolbox"),
            hasHEVCVT: text.contains("hevc_videotoolbox"),
            hasAACAT: text.contains("aac_at"),
            hasX264: text.contains("libx264"),
            hasX265: text.contains("libx265"),
            hasVP9: text.contains("libvpx-vp9"),
            hasOpus: text.contains("libopus"),
            hasVorbis: text.contains("libvorbis"),
            hasMP3: text.contains("libmp3lame"),
            hasWebP: text.contains("libwebp")
        )
        ffmpegCapsLock.lock()
        cachedFFmpegCaps = (cacheKey, caps)
        ffmpegCapsLock.unlock()
        return caps
    }

    private static func canRemuxContainer(source: URL, target: FileFormat) -> (ok: Bool, needsHVC1Tag: Bool) {
        let srcExt = source.pathExtension.lowercased()
        guard (srcExt == "mp4" || srcExt == "mov" || srcExt == "m4v"),
              (target == .mp4 || target == .mov),
              let ffprobe = ToolLocator.ffprobe else {
            return (false, false)
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffprobe)
        proc.arguments = [
            "-v", "error", "-show_entries", "stream=codec_type,codec_name,codec_tag_string",
            "-of", "json", source.path
        ]
        proc.standardInput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        let out = Pipe()
        proc.standardOutput = out
        guard (try? proc.run()) != nil else { return (false, false) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let streams = root["streams"] as? [[String: Any]], !streams.isEmpty else {
            return (false, false)
        }

        var needsHVC1 = false
        for s in streams {
            let type = (s["codec_type"] as? String) ?? ""
            let name = ((s["codec_name"] as? String) ?? "").lowercased()
            let tag = ((s["codec_tag_string"] as? String) ?? "").lowercased()
            if type == "video" {
                if name == "h264" {
                    continue
                } else if name == "hevc" {
                    if tag != "hvc1" { needsHVC1 = true }
                    continue
                } else {
                    return (false, false)
                }
            } else if type == "audio" {
                if name == "aac" { continue }
                return (false, false)
            }
        }
        return (true, needsHVC1)
    }

    private static func convertMediaWithFFmpeg(source: URL, to target: FileFormat, reservedDestination: URL? = nil) throws -> URL {
        // Unify GIF export through ToolsEngine's adaptive palette pipeline.
        if target == .gif {
            return try ToolsEngine.videoToGIF(source: source, destination: reservedDestination)
        }

        guard let ffmpeg = ToolLocator.ffmpeg else {
            throw ConversionError.missingTool("ffmpeg (expected at /opt/homebrew/bin/ffmpeg)")
        }
        let dest = try reservedDestination ?? reserveUniqueOutputURL(for: source, newExtension: target.fileExtension)
        let caps = currentFFmpegCapabilities()
        let aacCodec = caps.hasAACAT ? "aac_at" : "aac"

        // Fast lossless remux when MP4 <-> MOV already uses H.264/HEVC + AAC.
        if target == .mp4 || target == .mov {
            let remux = canRemuxContainer(source: source, target: target)
            if remux.ok {
                var copyArgs = ["-nostdin", "-loglevel", "error", "-y", "-i", source.path, "-c", "copy"]
                if remux.needsHVC1Tag {
                    copyArgs += ["-tag:v", "hvc1"]
                }
                copyArgs += ["-movflags", "+faststart", dest.path]
                try runProcess(executable: ffmpeg, arguments: copyArgs)
                return dest
            }
        }

        let duration = ToolsEngine.probeDurationSeconds(source: source)
        let fileProgress = FinderFileProgress(fileURL: dest)
        fileProgress.publish()
        defer { fileProgress.finish() }

        let primaryArgs: [String]
        var fallbackArgs: [String]? = nil

        switch target {
        case .mp3:
            primaryArgs = ["-nostdin", "-loglevel", "error", "-y", "-i", source.path, "-vn", "-codec:a", "libmp3lame", "-qscale:a", "2", dest.path]
        case .m4a:
            primaryArgs = ["-nostdin", "-loglevel", "error", "-y", "-i", source.path, "-vn", "-codec:a", aacCodec, "-b:a", "192k", dest.path]
        case .wav:
            primaryArgs = ["-nostdin", "-loglevel", "error", "-y", "-i", source.path, "-vn", "-codec:a", "pcm_s16le", dest.path]
        case .flac:
            primaryArgs = ["-nostdin", "-loglevel", "error", "-y", "-i", source.path, "-vn", "-codec:a", "flac", dest.path]
        case .ogg:
            // Ogg carries Opus too, for builds without libvorbis.
            let oggCodec = caps.hasVorbis ? ["libvorbis", "-q:a", "5"] : ["libopus", "-b:a", "128k"]
            primaryArgs = ["-nostdin", "-loglevel", "error", "-y", "-i", source.path, "-vn", "-codec:a"] + oggCodec + [dest.path]
        case .opus:
            primaryArgs = ["-nostdin", "-loglevel", "error", "-y", "-i", source.path, "-vn", "-codec:a", "libopus", "-b:a", "128k", dest.path]
        case .mp4:
            let swArgs = ["-nostdin", "-loglevel", "error", "-y", "-i", source.path,
                          "-c:v", "libx264", "-crf", "22", "-preset", "medium", "-pix_fmt", "yuv420p",
                          "-c:a", aacCodec, "-b:a", "160k", "-movflags", "+faststart", dest.path]
            if caps.hasH264VT {
                primaryArgs = ["-nostdin", "-loglevel", "error", "-y", "-hwaccel", "videotoolbox", "-i", source.path,
                               "-c:v", "h264_videotoolbox", "-q:v", "62", "-allow_sw", "1", "-profile:v", "high", "-pix_fmt", "yuv420p",
                               "-c:a", aacCodec, "-b:a", "160k", "-movflags", "+faststart", dest.path]
                fallbackArgs = swArgs
            } else {
                primaryArgs = swArgs
            }
        case .mov:
            let swArgs = ["-nostdin", "-loglevel", "error", "-y", "-i", source.path,
                          "-c:v", "libx264", "-crf", "20", "-preset", "medium", "-pix_fmt", "yuv420p",
                          "-c:a", aacCodec, "-b:a", "192k", "-movflags", "+faststart", dest.path]
            if caps.hasH264VT {
                primaryArgs = ["-nostdin", "-loglevel", "error", "-y", "-hwaccel", "videotoolbox", "-i", source.path,
                               "-c:v", "h264_videotoolbox", "-q:v", "68", "-allow_sw", "1", "-profile:v", "high", "-pix_fmt", "yuv420p",
                               "-c:a", aacCodec, "-b:a", "192k", "-movflags", "+faststart", dest.path]
                fallbackArgs = swArgs
            } else {
                primaryArgs = swArgs
            }
        case .webm:
            primaryArgs = ["-nostdin", "-loglevel", "error", "-y", "-hwaccel", "videotoolbox", "-i", source.path,
                           "-c:v", "libvpx-vp9", "-crf", "30", "-b:v", "0", "-row-mt", "1", "-deadline", "good", "-cpu-used", "4",
                           "-c:a", "libopus", dest.path]
        case .mkv:
            // Matroska cannot hold MP4 timed text, so rewrite it as SubRip.
            let hasTimedText = MediaProbe.probe(source)?.subtitles.contains { $0.codec == "mov_text" } == true
            primaryArgs = ["-nostdin", "-loglevel", "error", "-y", "-i", source.path, "-c", "copy"]
                + (hasTimedText ? ["-c:s", "srt"] : []) + [dest.path]
        default:
            primaryArgs = ["-nostdin", "-loglevel", "error", "-y", "-i", source.path, dest.path]
        }

        do {
            try runFFmpegWithProgress(
                executable: ffmpeg,
                arguments: primaryArgs,
                durationSeconds: duration,
                onProgress: { fileProgress.update(fraction: $0) }
            )
        } catch {
            if let fallbackArgs {
                DebugLog.write("VideoToolbox failed for \(target.label), falling back to libx264: \(error.localizedDescription)")
                try? FileManager.default.removeItem(at: dest)
                try runFFmpegWithProgress(
                    executable: ffmpeg,
                    arguments: fallbackArgs,
                    durationSeconds: duration,
                    onProgress: { fileProgress.update(fraction: $0) }
                )
            } else {
                throw error
            }
        }
        return dest
    }

    // MARK: - Subtitles

    private static func convertSubtitle(source: URL, sourceFormat: FileFormat, to target: FileFormat, reservedDestination: URL? = nil) throws -> URL {
        let rawData = try Data(contentsOf: source)
        var content = String(data: rawData, encoding: .utf8)
            ?? String(data: rawData, encoding: .isoLatin1)
            ?? ""
        if content.hasPrefix("\u{FEFF}") {
            content.removeFirst()
        }
        content = content.replacingOccurrences(of: "\r\n", with: "\n")
                         .replacingOccurrences(of: "\r", with: "\n")
        let dest = try reservedDestination ?? reserveUniqueOutputURL(for: source, newExtension: target.fileExtension)

        let lines = content.components(separatedBy: "\n")
        let converted: String
        switch (sourceFormat, target) {
        case (.srt, .vtt):
            let outLines = lines.map { line -> String in
                guard line.contains("-->") else { return line }
                return line.replacingOccurrences(
                    of: #"(\d{2}:\d{2}:\d{2}),(\d{3})"#,
                    with: "$1.$2",
                    options: .regularExpression
                )
            }
            converted = "WEBVTT\n\n" + outLines.joined(separator: "\n")
        case (.vtt, .srt):
            let stripped = content.replacingOccurrences(of: #"^WEBVTT[^\n]*\n+"#, with: "", options: .regularExpression)
            let outLines = stripped.components(separatedBy: "\n").map { line -> String in
                guard line.contains("-->") else { return line }
                return line.replacingOccurrences(
                    of: #"(\d{2}:\d{2}:\d{2})\.(\d{3})"#,
                    with: "$1,$2",
                    options: .regularExpression
                )
            }
            converted = outLines.joined(separator: "\n")
        case (_, .txt):
            var result: [String] = []
            for (idx, rawLine) in lines.enumerated() {
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("WEBVTT") || trimmed.contains("-->") {
                    continue
                }
                let isCueIndex = trimmed.allSatisfy(\.isNumber)
                    && idx + 1 < lines.count
                    && lines[idx + 1].contains("-->")
                if isCueIndex { continue }
                result.append(trimmed)
            }
            converted = result.joined(separator: "\n")
        default:
            throw ConversionError.unsupported("\(sourceFormat.label) → \(target.label)")
        }

        try converted.write(to: dest, atomically: true, encoding: .utf8)
        return dest
    }

    // MARK: - Subprocess (Deadlock-safe stderr tail draining)

    static func runFFmpegWithProgress(
        executable: String,
        arguments: [String],
        durationSeconds: Double?,
        onProgress: @escaping (Double) -> Void
    ) throws {
        guard let durationSeconds, durationSeconds > 0 else {
            try runProcess(executable: executable, arguments: arguments)
            onProgress(1.0)
            return
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        var fullArgs = ["-progress", "pipe:1", "-nostats"]
        fullArgs.append(contentsOf: arguments)
        proc.arguments = fullArgs
        proc.standardInput = FileHandle.nullDevice

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        final class TailBox: @unchecked Sendable {
            private let limit = 8192
            var data = Data()
            func append(_ chunk: Data) {
                data.append(chunk)
                if data.count > limit {
                    data.removeFirst(data.count - limit)
                }
            }
        }

        let tail = TailBox()
        let group = DispatchGroup()

        group.enter()
        let errHandle = stderrPipe.fileHandleForReading
        DispatchQueue.global(qos: .utility).async {
            defer { group.leave() }
            while true {
                let chunk = errHandle.availableData
                if chunk.isEmpty { break }
                tail.append(chunk)
            }
        }

        group.enter()
        let outHandle = stdoutPipe.fileHandleForReading
        DispatchQueue.global(qos: .utility).async {
            defer { group.leave() }
            var buffer = Data()
            let totalUs = durationSeconds * 1_000_000.0
            while true {
                let chunk = outHandle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let newlineRange = buffer.firstRange(of: Data([0x0A])) {
                    let lineData = buffer.subdata(in: buffer.startIndex..<newlineRange.lowerBound)
                    buffer.removeSubrange(buffer.startIndex...newlineRange.lowerBound)
                    guard let line = String(data: lineData, encoding: .utf8) else { continue }
                    if line.hasPrefix("out_time_us=") {
                        if let us = Double(line.dropFirst("out_time_us=".count)), us >= 0 {
                            onProgress(min(us / totalUs, 0.99))
                        }
                    } else if line == "progress=end" {
                        onProgress(1.0)
                    }
                }
            }
        }

        try proc.run()
        proc.waitUntilExit()
        group.wait()

        if proc.terminationStatus != 0 {
            let errText = String(data: tail.data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Process exited with code \(proc.terminationStatus)"
            throw ConversionError.processFailed(String(errText.suffix(240)))
        }
    }

    static func runProcess(
        executable: String,
        arguments: [String],
        currentDirectory: URL? = nil,
        timeout: TimeInterval? = nil,
        onProcessStart: ((Process) -> Void)? = nil
    ) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        if let currentDirectory {
            proc.currentDirectoryURL = currentDirectory
        }
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice

        let stderrPipe = Pipe()
        proc.standardError = stderrPipe

        final class TailBox: @unchecked Sendable {
            private let limit = 8192
            var data = Data()
            func append(_ chunk: Data) {
                data.append(chunk)
                if data.count > limit {
                    data.removeFirst(data.count - limit)
                }
            }
        }

        final class TimeoutFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func set() { lock.lock(); value = true; lock.unlock() }
            func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
        }

        let tail = TailBox()
        let timedOut = TimeoutFlag()
        let group = DispatchGroup()
        group.enter()
        let readHandle = stderrPipe.fileHandleForReading
        DispatchQueue.global(qos: .utility).async {
            defer { group.leave() }
            while true {
                let chunk = readHandle.availableData
                if chunk.isEmpty { break }
                tail.append(chunk)
            }
        }

        try proc.run()
        onProcessStart?(proc)

        var timer: DispatchSourceTimer?
        if let timeout, timeout > 0 {
            let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            t.schedule(deadline: .now() + timeout)
            t.setEventHandler {
                if proc.isRunning {
                    timedOut.set()
                    proc.terminate()
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0) {
                        if proc.isRunning {
                            kill(proc.processIdentifier, SIGKILL)
                        }
                    }
                }
            }
            t.resume()
            timer = t
        }

        proc.waitUntilExit()
        timer?.cancel()
        group.wait()

        if timedOut.get() {
            throw ConversionError.processFailed("Operation timed out after \(Int(timeout ?? 0))s")
        }

        if proc.terminationStatus != 0 {
            let errText = String(data: tail.data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Process exited with code \(proc.terminationStatus)"
            throw ConversionError.processFailed(String(errText.suffix(240)))
        }
    }
}
