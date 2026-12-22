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
            // Page images may become a folder, so those routes name their own outputs.
            let producesPages = (target == .jpg || target == .png) && [.pdf, .docx, .pptx, .pages].contains(sourceFormat)
            if producesPages {
                return try route(source: source, sourceFormat: sourceFormat, to: target, jpegQuality: jpegQuality,
                                 preserveMetadata: preserveMetadata, destination: reservedDestination,
                                 progressURL: reservedDestination ?? source)
            }

            let final = try reservedDestination ?? reserveUniqueOutputURL(for: source, newExtension: target.fileExtension)
            let isTextCopy = (sourceFormat == .txt && target == .md) || (sourceFormat == .md && target == .txt)
            try OutputFile.write(to: final, allowEmpty: isTextCopy) { partial in
                _ = try route(source: source, sourceFormat: sourceFormat, to: target, jpegQuality: jpegQuality,
                              preserveMetadata: preserveMetadata, destination: partial, progressURL: final)
            }
            return ConversionResult(sourceURL: source, outputURLs: [final])
        } catch {
            if let reservedDestination {
                try? FileManager.default.removeItem(at: reservedDestination)
            }
            throw error
        }
    }

    private static func route(
        source: URL,
        sourceFormat: FileFormat,
        to target: FileFormat,
        jpegQuality: Double,
        preserveMetadata: Bool,
        destination reservedDestination: URL?,
        progressURL: URL
    ) throws -> ConversionResult {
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
            let out = try convertMediaWithFFmpeg(source: source, to: target, reservedDestination: reservedDestination, progressURL: progressURL)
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
    }

    // MARK: - Helpers

    static func pdfMediaBoxDictionary(_ rect: CGRect) -> CFDictionary {
        var box = rect
        let data = Data(bytes: &box, count: MemoryLayout<CGRect>.size) as CFData
        return [kCGPDFContextMediaBox: data] as CFDictionary
    }

    static func orientedPDFPageSize(_ page: PDFPage, box: PDFDisplayBox = .cropBox) -> CGSize {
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
                ProcessRegistry.shared.addPlaceholder(candidate)
                return candidate
            }
            if errno != EEXIST {
                throw ConversionError.ioFailed("Cannot create output file \(candidate.lastPathComponent): \(String(cString: strerror(errno)))")
            }
            counter += 1
        }
        throw ConversionError.ioFailed("Could not allocate a unique output name for \(source.lastPathComponent)")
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
            arguments: [profileArg, "--headless", "--convert-to", ext, "--outdir", outputDir.path, source.path],
            timeout: 300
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

        try runProcess(executable: pandoc, arguments: args, timeout: 120)

        let attrs = try? FileManager.default.attributesOfItem(atPath: destination.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else {
            try? FileManager.default.removeItem(at: destination)
            throw ConversionError.ioFailed("pandoc produced an empty file for \(source.lastPathComponent)")
        }
    }

    private static func plainTextHTML(from source: URL) throws -> String {
        let text = TextDecoding.string(from: try Data(contentsOf: source))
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

        // AVIF drops the orientation tag and many GIF viewers ignore it, so those (and any
        // export without metadata) get upright pixels instead.
        let keepsRawPixels = preserveMetadata && target != .avif && target != .gif

        // Prefer native ImageIO when source isn't SVG and destination UTI is supported.
        if let utType = targetUTType,
           supportedDestinationUTIs.contains(utType.identifier),
           let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
           let cgImage = keepsRawPixels
               ? CGImageSourceCreateImageAtIndex(imageSource, 0, nil)
               : loadOrientedCGImage(from: imageSource),
           let destination = CGImageDestinationCreateWithURL(dest as CFURL, utType.identifier as CFString, 1, nil) {
            var props: [CFString: Any] = [:]
            if preserveMetadata, let meta = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any] {
                props = meta
                if !keepsRawPixels {
                    // The pixels are already upright; a leftover tag would turn them again.
                    props[kCGImagePropertyOrientation] = 1
                    if var tiff = meta[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                        tiff[kCGImagePropertyTIFFOrientation] = 1
                        props[kCGImagePropertyTIFFDictionary] = tiff
                    }
                }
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
        let failure = ConversionError.ioFailed("Cannot build PDF from \(source.lastPathComponent)")
        let doc = PDFDocument()
        if FileFormat.detect(from: source) == .tiff,
           let src = CGImageSourceCreateWithURL(source as CFURL, nil), CGImageSourceGetCount(src) > 1 {
            for index in 0..<CGImageSourceGetCount(src) {
                guard let cg = CGImageSourceCreateImageAtIndex(src, index, nil),
                      let page = PDFPage(image: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))) else { throw failure }
                doc.insert(page, at: index)
            }
        } else {
            guard let image = NSImage(contentsOf: source), let page = PDFPage(image: image) else { throw failure }
            doc.insert(page, at: 0)
        }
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
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                try? FileManager.default.removeItem(at: dest)
                throw ConversionError.ioFailed("\(source.lastPathComponent) has no selectable text (it may be a scan)")
            }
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
        let utType: UTType = target == .jpg ? .jpeg : .png
        let properties: [CFString: Any] = target == .jpg ? [kCGImageDestinationLossyCompressionQuality: jpegQuality] : [:]
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        /// Renders the visible (crop box) area of one page.
        func render(_ index: Int, to url: URL) throws {
            let failure = ConversionError.ioFailed("Failed to render page \(index + 1) of \(source.lastPathComponent)")
            guard let page = doc.page(at: index) else { throw failure }
            let displaySize = orientedPDFPageSize(page)
            let scale = min(2.0, 4096.0 / max(displaySize.width, displaySize.height, 1))
            let pixelW = max(1, Int((displaySize.width * scale).rounded()))
            let pixelH = max(1, Int((displaySize.height * scale).rounded()))
            guard let ctx = CGContext(data: nil, width: pixelW, height: pixelH, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failure }
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
            ctx.scaleBy(x: scale, y: scale)
            page.draw(with: .cropBox, to: ctx)
            guard let image = ctx.makeImage() else { throw failure }
            try OutputFile.writeImage(image, type: utType, to: url, properties: properties)
        }

        if pageCount == 1 {
            let dest = try reservedDestination ?? reserveUniqueOutputURL(for: source, newExtension: target.fileExtension)
            try OutputFile.write(to: dest) { try render(0, to: $0) }
            return ConversionResult(sourceURL: source, outputURLs: [dest])
        }

        if let reservedDestination { try? FileManager.default.removeItem(at: reservedDestination) }
        let outputs = try OutputFile.createFolder(for: source, suffix: " pages") { folder in
            try (0..<pageCount).map { index in
                let name = String(format: "page_%03d.%@", index + 1, target.fileExtension)
                try autoreleasepool { try render(index, to: folder.appendingPathComponent(name)) }
                return name
            }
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

        guard let data = ProcessRegistry.shared.capture(executable: ffmpeg, arguments: ["-hide_banner", "-encoders"]) else {
            return FFmpegCapabilities()
        }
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
        let arguments = [
            "-v", "error", "-show_entries", "stream=codec_type,codec_name,codec_tag_string:stream_disposition=attached_pic",
            "-of", "json", source.path
        ]
        guard let data = ProcessRegistry.shared.capture(executable: ffprobe, arguments: arguments),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let streams = root["streams"] as? [[String: Any]], !streams.isEmpty else {
            return (false, false)
        }

        var needsHVC1 = false
        for s in streams {
            if (s["disposition"] as? [String: Any])?["attached_pic"] as? Int == 1 { continue }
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

    /// Keeps every video, audio and text subtitle track instead of ffmpeg's one-of-each default.
    static func trackArguments(_ info: MediaInfo?, subtitleCodec: String) -> [String] {
        guard let info else { return [] }
        var args = ["-map", "0:V?", "-map", "0:a?"]
        let subtitles = info.textSubtitles
        for stream in subtitles { args += ["-map", "0:\(stream.index)"] }
        if !subtitles.isEmpty { args += ["-c:s", subtitleCodec] }
        return args
    }

    /// HEVC Main10 encoder arguments that keep HDR transfer and primaries, best first.
    static func hdrVideoArguments(_ info: MediaInfo, caps: FFmpegCapabilities, quality: (vt: Int, crf: Int)) throws -> [[String]] {
        var color: [String] = []
        if let video = info.videos.first {
            for (flag, value) in [("-color_primaries", video.colorPrimaries), ("-color_trc", video.colorTransfer), ("-colorspace", video.colorSpace)]
            where !value.isEmpty && value != "unknown" {
                color += [flag, value]
            }
        }
        var options: [[String]] = []
        if caps.hasHEVCVT {
            options.append(["-c:v", "hevc_videotoolbox", "-profile:v", "main10", "-pix_fmt", "p010le",
                            "-q:v", "\(quality.vt)", "-allow_sw", "1", "-tag:v", "hvc1"] + color)
        }
        if caps.hasX265 {
            options.append(["-c:v", "libx265", "-crf", "\(quality.crf)", "-preset", "medium",
                            "-pix_fmt", "yuv420p10le", "-tag:v", "hvc1"] + color)
        }
        guard !options.isEmpty else {
            throw ConversionError.unsupported("this ffmpeg has no 10-bit HEVC encoder, so HDR would be lost")
        }
        return options
    }

    private static func convertMediaWithFFmpeg(source: URL, to target: FileFormat, reservedDestination: URL? = nil, progressURL: URL) throws -> URL {
        // Unify GIF export through ToolsEngine's adaptive palette pipeline.
        if target == .gif {
            return try ToolsEngine.videoToGIF(source: source, destination: reservedDestination, progressURL: progressURL)
        }

        guard let ffmpeg = ToolLocator.ffmpeg else {
            throw ConversionError.missingTool("ffmpeg (expected at /opt/homebrew/bin/ffmpeg)")
        }
        let dest = try reservedDestination ?? reserveUniqueOutputURL(for: source, newExtension: target.fileExtension)
        let caps = currentFFmpegCapabilities()
        let aacCodec = caps.hasAACAT ? "aac_at" : "aac"
        let info = target.category == .video ? MediaProbe.probe(source) : nil
        let base = ["-nostdin", "-loglevel", "error", "-y"]
        let input = base + ["-i", source.path]

        // Fast lossless remux when MP4 <-> MOV already uses H.264/HEVC + AAC.
        if target == .mp4 || target == .mov {
            let remux = canRemuxContainer(source: source, target: target)
            if remux.ok {
                var copyArgs = input + trackArguments(info, subtitleCodec: "mov_text") + ["-c:v", "copy", "-c:a", "copy"]
                if remux.needsHVC1Tag {
                    copyArgs += ["-tag:v", "hvc1"]
                }
                copyArgs += ["-movflags", "+faststart", dest.path]
                try runProcess(executable: ffmpeg, arguments: copyArgs)
                return dest
            }
        }

        let duration = ToolsEngine.probeDurationSeconds(source: source)
        let fileProgress = FinderFileProgress(fileURL: progressURL)
        fileProgress.publish()
        defer { fileProgress.finish() }

        let audioOnly: [String: [String]] = [
            "mp3": ["libmp3lame", "-qscale:a", "2"],
            "m4a": [aacCodec, "-b:a", "192k"],
            "wav": ["pcm_s16le"],
            "flac": ["flac"],
            // Ogg carries Opus too, for builds without libvorbis.
            "ogg": caps.hasVorbis ? ["libvorbis", "-q:a", "5"] : ["libopus", "-b:a", "128k"],
            "opus": ["libopus", "-b:a", "128k"]
        ]

        var attempts: [[String]]
        switch target {
        case .mp3, .m4a, .wav, .flac, .ogg, .opus:
            attempts = [input + ["-vn", "-codec:a"] + (audioOnly[target.rawValue] ?? []) + [dest.path]]
        case .mp4, .mov:
            let tracks = trackArguments(info, subtitleCodec: "mov_text")
            let audio = ["-c:a", aacCodec, "-b:a", target == .mp4 ? "160k" : "192k", "-movflags", "+faststart", dest.path]
            let hardware = base + ["-hwaccel", "videotoolbox", "-i", source.path]
            if let info, info.isHDR {
                attempts = try hdrVideoArguments(info, caps: caps, quality: (vt: 65, crf: 20))
                    .map { input + tracks + $0 + audio }
            } else {
                attempts = [input + tracks + ["-c:v", "libx264", "-crf", target == .mp4 ? "22" : "20", "-preset", "medium", "-pix_fmt", "yuv420p"] + audio]
                if caps.hasH264VT {
                    let vt = ["-c:v", "h264_videotoolbox", "-q:v", target == .mp4 ? "62" : "68", "-allow_sw", "1",
                              "-profile:v", "high", "-pix_fmt", "yuv420p"]
                    attempts.insert(hardware + tracks + vt + audio, at: 0)
                }
            }
        case .webm:
            attempts = [base + ["-hwaccel", "videotoolbox", "-i", source.path] + trackArguments(info, subtitleCodec: "webvtt")
                        + ["-c:v", "libvpx-vp9", "-crf", "30", "-b:v", "0", "-row-mt", "1", "-deadline", "good", "-cpu-used", "4",
                           "-c:a", "libopus", dest.path]]
        case .mkv:
            var tracks: [String] = []
            if let info {
                tracks = ["-map", "0:V?", "-map", "0:a?", "-map", "0:t?"]
                let subtitles = info.subtitles.filter { $0.codec != "eia_608" }
                for stream in subtitles { tracks += ["-map", "0:\(stream.index)"] }
                tracks += ["-c", "copy"]
                // Matroska cannot hold MP4 timed text, so rewrite those as SubRip.
                for (position, stream) in subtitles.enumerated() where stream.codec == "mov_text" {
                    tracks += ["-c:s:\(position)", "srt"]
                }
            } else {
                tracks = ["-c", "copy"]
            }
            attempts = [input + tracks + [dest.path]]
        default:
            attempts = [input + [dest.path]]
        }

        for (index, arguments) in attempts.enumerated() {
            do {
                try runFFmpegWithProgress(
                    executable: ffmpeg,
                    arguments: arguments,
                    durationSeconds: duration,
                    onProgress: { fileProgress.update(fraction: $0) }
                )
                break
            } catch {
                guard index < attempts.count - 1 else { throw error }
                DebugLog.write("Encoder failed for \(target.label), trying the next one: \(error.localizedDescription)")
                try? FileManager.default.removeItem(at: dest)
            }
        }
        return dest
    }

    // MARK: - Subtitles

    private static func convertSubtitle(source: URL, sourceFormat: FileFormat, to target: FileFormat, reservedDestination: URL? = nil) throws -> URL {
        let content = TextDecoding.string(from: try Data(contentsOf: source))
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let dest = try reservedDestination ?? reserveUniqueOutputURL(for: source, newExtension: target.fileExtension)

        let converted: String
        switch (sourceFormat, target) {
        case (.srt, .vtt):
            let outLines = content.components(separatedBy: "\n").map { line -> String in
                guard line.contains("-->") else { return line }
                return line.replacingOccurrences(
                    of: #"(\d{2}:\d{2}:\d{2}),(\d{3})"#,
                    with: "$1.$2",
                    options: .regularExpression
                )
            }
            converted = "WEBVTT\n\n" + outLines.joined(separator: "\n")
        case (.vtt, .srt), (_, .txt):
            let cues = SubtitleCues.parse(content)
            guard !cues.isEmpty else {
                throw ConversionError.ioFailed("No subtitle cues found in \(source.lastPathComponent)")
            }
            converted = target == .txt ? SubtitleCues.plainText(cues) : SubtitleCues.srt(cues)
        default:
            throw ConversionError.unsupported("\(sourceFormat.label) → \(target.label)")
        }

        try converted.write(to: dest, atomically: true, encoding: .utf8)
        return dest
    }

    // MARK: - Subprocess (Deadlock-safe stderr tail draining)

    /// `stallTimeout` limits time without progress, not total run time.
    static func runFFmpegWithProgress(
        executable: String,
        arguments: [String],
        durationSeconds: Double?,
        stallTimeout: TimeInterval = 300,
        onProcessStart: ((Process) -> Void)? = nil,
        onProgress: @escaping (Double) -> Void
    ) throws {
        guard let durationSeconds, durationSeconds > 0 else {
            try runProcess(executable: executable, arguments: arguments, timeout: 4 * 3600, onProcessStart: onProcessStart)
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

        try ProcessRegistry.shared.launch(proc)
        defer { ProcessRegistry.shared.finished(proc) }
        onProcessStart?(proc)
        let watchdog = Watchdog(process: proc, limit: stallTimeout)
        defer { watchdog.cancel() }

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
            var lastPosition = ""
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
                        if line != lastPosition {
                            lastPosition = line
                            watchdog.poke()
                        }
                        if let us = Double(line.dropFirst("out_time_us=".count)), us >= 0 {
                            onProgress(min(us / totalUs, 0.99))
                        }
                    } else if line == "progress=end" {
                        watchdog.poke()
                        onProgress(1.0)
                    }
                }
            }
        }

        proc.waitUntilExit()
        group.wait()

        if watchdog.didFire {
            throw ConversionError.processFailed("Stopped after \(Int(stallTimeout))s without progress")
        }
        if proc.terminationStatus != 0 {
            throw ConversionError.processFailed(tail.message(status: proc.terminationStatus))
        }
    }

    private final class TailBox: @unchecked Sendable {
        private let limit = 8192
        private var data = Data()

        func append(_ chunk: Data) {
            data.append(chunk)
            if data.count > limit {
                data.removeFirst(data.count - limit)
            }
        }

        func message(status: Int32) -> String {
            let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty ? "Process exited with code \(status)" : String(text.suffix(240))
        }
    }

    static func runProcess(
        executable: String,
        arguments: [String],
        currentDirectory: URL? = nil,
        timeout: TimeInterval = 1800,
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

        try ProcessRegistry.shared.launch(proc)
        defer { ProcessRegistry.shared.finished(proc) }
        onProcessStart?(proc)
        let watchdog = Watchdog(process: proc, limit: timeout)
        defer { watchdog.cancel() }

        let tail = TailBox()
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

        proc.waitUntilExit()
        group.wait()

        if watchdog.didFire {
            throw ConversionError.processFailed("Operation timed out after \(Int(timeout))s")
        }
        if proc.terminationStatus != 0 {
            throw ConversionError.processFailed(tail.message(status: proc.terminationStatus))
        }
    }
}
