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
        preserveMetadata: Bool = true
    ) throws -> ConversionResult {
        guard let sourceFormat = FileFormat.detect(from: source) else {
            throw ConversionError.unsupported(source.pathExtension)
        }

        // PDF -> Images / TXT
        if sourceFormat == .pdf {
            return try convertPDF(source: source, to: target, jpegQuality: jpegQuality)
        }

        // Images -> PDF
        if sourceFormat.category == .image && target == .pdf {
            let out = try convertImageToPDF(source: source)
            return ConversionResult(sourceURL: source, outputURLs: [out])
        }

        // Images -> Images
        if sourceFormat.category == .image && target.category == .image {
            let out = try convertImage(
                source: source,
                sourceFormat: sourceFormat,
                to: target,
                jpegQuality: jpegQuality,
                preserveMetadata: preserveMetadata
            )
            return ConversionResult(sourceURL: source, outputURLs: [out])
        }

        // Video / Audio -> ffmpeg
        if sourceFormat.category == .video || sourceFormat.category == .audio {
            let out = try convertMediaWithFFmpeg(source: source, to: target)
            return ConversionResult(sourceURL: source, outputURLs: [out])
        }

        // Subtitles SRT <-> VTT <-> TXT
        if sourceFormat.category == .subtitle {
            let out = try convertSubtitle(source: source, sourceFormat: sourceFormat, to: target)
            return ConversionResult(sourceURL: source, outputURLs: [out])
        }

        // Plain TXT <-> MD
        if (sourceFormat == .txt && target == .md) || (sourceFormat == .md && target == .txt) {
            let dest = uniqueOutputURL(for: source, newExtension: target.fileExtension)
            try FileManager.default.copyItem(at: source, to: dest)
            return ConversionResult(sourceURL: source, outputURLs: [dest])
        }

        // Archive RAR -> ZIP
        if sourceFormat == .rar && target == .zip {
            let out = try convertRARToZIP(source: source)
            return ConversionResult(sourceURL: source, outputURLs: [out])
        }

        throw ConversionError.unsupported("\(sourceFormat.label) → \(target.label)")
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

    static func uniqueOutputFolder(for source: URL, suffix: String) -> URL {
        let dir = source.deletingLastPathComponent()
        let base = source.deletingPathExtension().lastPathComponent + suffix
        let fm = FileManager.default
        var candidate = dir.appendingPathComponent(base, isDirectory: true)
        var counter = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(base) (\(counter))", isDirectory: true)
            counter += 1
        }
        return candidate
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

    private static func convertRARToZIP(source: URL) throws -> URL {
        guard let unar = ToolLocator.unar else {
            throw ConversionError.missingTool("unar (brew install unar)")
        }
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("citrus_rar_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        try runProcess(executable: unar, arguments: ["-q", "-o", tempDir.path, source.path])

        let dest = uniqueOutputURL(for: source, newExtension: "zip")
        let items = try fm.contentsOfDirectory(atPath: tempDir.path)
        guard !items.isEmpty else {
            throw ConversionError.ioFailed("Archive is empty: \(source.lastPathComponent)")
        }

        try runProcess(executable: "/usr/bin/zip", arguments: ["-r", "-q", dest.path] + items, currentDirectory: tempDir)
        return dest
    }

    // MARK: - Images

    private static func convertImage(
        source: URL,
        sourceFormat: FileFormat,
        to target: FileFormat,
        jpegQuality: Double,
        preserveMetadata: Bool
    ) throws -> URL {
        let dest = uniqueOutputURL(for: source, newExtension: target.fileExtension)

        // Use ffmpeg for WebP, AVIF, or SVG inputs/outputs for maximum reliability.
        if sourceFormat == .webp || sourceFormat == .avif || sourceFormat == .svg
            || target == .webp || target == .avif || target == .gif {
            if let ffmpeg = ToolLocator.ffmpeg {
                var args = ["-nostdin", "-loglevel", "error", "-y", "-i", source.path]
                if target == .webp {
                    args += ["-q:v", "\(Int(jpegQuality * 100))"]
                } else if target == .avif {
                    args += ["-crf", "\(Int((1.0 - jpegQuality) * 40 + 18))"]
                } else if target == .jpg {
                    args += ["-q:v", "2"]
                }
                if !preserveMetadata {
                    args += ["-map_metadata", "-1"]
                }
                args.append(dest.path)
                try runProcess(executable: ffmpeg, arguments: args)
                return dest
            }
        }

        // Native ImageIO path for JPG, PNG, HEIC, TIFF, GIF (and WebP/AVIF when supported)
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
            throw ConversionError.ioFailed("Failed to decode image \(source.lastPathComponent)")
        }

        let utType: UTType
        switch target {
        case .jpg: utType = .jpeg
        case .png: utType = .png
        case .heic: utType = .heic
        case .tiff: utType = .tiff
        case .gif: utType = .gif
        case .webp: utType = .webP
        case .avif:
            guard let avifType = UTType("public.avif") else {
                throw ConversionError.missingTool("ffmpeg (required for AVIF encoding)")
            }
            utType = avifType
        default:
            throw ConversionError.unsupported("ImageIO target \(target.label)")
        }

        let supported = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
        guard supported.contains(utType.identifier) else {
            throw ConversionError.missingTool("ffmpeg (required for \(target.label) encoding)")
        }

        guard let destination = CGImageDestinationCreateWithURL(dest as CFURL, utType.identifier as CFString, 1, nil) else {
            throw ConversionError.ioFailed("Failed to create image destination for \(target.label)")
        }

        var props: [CFString: Any] = [:]
        if preserveMetadata, let meta = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any] {
            props = meta
        }
        if target == .jpg || target == .heic || target == .webp || target == .avif {
            props[kCGImageDestinationLossyCompressionQuality] = jpegQuality
        }
        CGImageDestinationAddImage(destination, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ConversionError.ioFailed("Failed to write \(dest.lastPathComponent)")
        }
        return dest
    }

    private static func convertImageToPDF(source: URL) throws -> URL {
        guard let image = NSImage(contentsOf: source),
              let page = PDFPage(image: image) else {
            throw ConversionError.ioFailed("Cannot build PDF from \(source.lastPathComponent)")
        }
        let doc = PDFDocument()
        doc.insert(page, at: 0)
        let dest = uniqueOutputURL(for: source, newExtension: "pdf")
        guard doc.write(to: dest) else {
            throw ConversionError.ioFailed("Failed to write PDF \(dest.lastPathComponent)")
        }
        return dest
    }

    // MARK: - PDF

    private static func convertPDF(source: URL, to target: FileFormat, jpegQuality: Double) throws -> ConversionResult {
        guard let doc = PDFDocument(url: source) else {
            throw ConversionError.ioFailed("Cannot open PDF \(source.lastPathComponent)")
        }

        if target == .txt {
            let dest = uniqueOutputURL(for: source, newExtension: "txt")
            let text = doc.string ?? ""
            try text.write(to: dest, atomically: true, encoding: .utf8)
            return ConversionResult(sourceURL: source, outputURLs: [dest])
        }

        guard target == .jpg || target == .png else {
            throw ConversionError.unsupported("PDF → \(target.label)")
        }

        let pageCount = doc.pageCount
        var outputs: [URL] = []

        let outputDir: URL
        if pageCount > 1 {
            outputDir = uniqueOutputFolder(for: source, suffix: " pages")
            try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        } else {
            outputDir = source.deletingLastPathComponent()
        }

        let utType: UTType = target == .jpg ? .jpeg : .png
        let props: CFDictionary? = target == .jpg
            ? ([kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
            : nil
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let scale: CGFloat = 2.0

        for i in 0..<pageCount {
            autoreleasepool {
                guard let page = doc.page(at: i) else { return }
                let bounds = page.bounds(for: .mediaBox)
                let pixelW = max(1, Int((bounds.width * scale).rounded()))
                let pixelH = max(1, Int((bounds.height * scale).rounded()))
                guard let ctx = CGContext(
                    data: nil,
                    width: pixelW,
                    height: pixelH,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return }

                ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
                ctx.scaleBy(x: scale, y: scale)
                ctx.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)
                page.draw(with: .mediaBox, to: ctx)

                guard let cgImage = ctx.makeImage() else { return }

                let dest: URL
                if pageCount > 1 {
                    let name = String(format: "page_%03d.%@", i + 1, target.fileExtension)
                    dest = outputDir.appendingPathComponent(name)
                } else {
                    dest = uniqueOutputURL(for: source, newExtension: target.fileExtension)
                }

                guard let destination = CGImageDestinationCreateWithURL(dest as CFURL, utType.identifier as CFString, 1, nil) else {
                    return
                }
                CGImageDestinationAddImage(destination, cgImage, props)
                if CGImageDestinationFinalize(destination) {
                    outputs.append(dest)
                }
            }
        }

        return ConversionResult(sourceURL: source, outputURLs: outputs)
    }

    // MARK: - Video & Audio (FFmpeg)

    private static func convertMediaWithFFmpeg(source: URL, to target: FileFormat) throws -> URL {
        guard let ffmpeg = ToolLocator.ffmpeg else {
            throw ConversionError.missingTool("ffmpeg (expected at /opt/homebrew/bin/ffmpeg)")
        }
        let dest = uniqueOutputURL(for: source, newExtension: target.fileExtension)
        var args = ["-nostdin", "-loglevel", "error", "-y", "-i", source.path]

        switch target {
        case .gif:
            args += ["-vf", "fps=12,scale=640:-1:flags=lanczos", "-loop", "0"]
        case .mp3:
            args += ["-vn", "-codec:a", "libmp3lame", "-qscale:a", "2"]
        case .m4a:
            args += ["-vn", "-codec:a", "aac", "-b:a", "192k"]
        case .wav:
            args += ["-vn", "-codec:a", "pcm_s16le"]
        case .flac:
            args += ["-vn", "-codec:a", "flac"]
        case .ogg:
            args += ["-vn", "-codec:a", "libvorbis", "-q:a", "5"]
        case .opus:
            args += ["-vn", "-codec:a", "libopus", "-b:a", "128k"]
        case .mp4:
            args += ["-c:v", "libx264", "-crf", "22", "-preset", "medium", "-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart"]
        case .mov:
            args += ["-c:v", "libx264", "-crf", "20", "-c:a", "aac"]
        case .webm:
            args += ["-c:v", "libvpx-vp9", "-crf", "30", "-b:v", "0", "-c:a", "libopus"]
        case .mkv:
            args += ["-c", "copy"]
        default:
            break
        }

        args.append(dest.path)
        let duration = ToolsEngine.probeDurationSeconds(source: source)
        let fileProgress = FinderFileProgress(fileURL: dest)
        fileProgress.publish()
        defer { fileProgress.finish() }

        try runFFmpegWithProgress(
            executable: ffmpeg,
            arguments: args,
            durationSeconds: duration,
            onProgress: { fileProgress.update(fraction: $0) }
        )
        return dest
    }

    // MARK: - Subtitles

    private static func convertSubtitle(source: URL, sourceFormat: FileFormat, to target: FileFormat) throws -> URL {
        let content = try String(contentsOf: source, encoding: .utf8)
        let dest = uniqueOutputURL(for: source, newExtension: target.fileExtension)

        let converted: String
        switch (sourceFormat, target) {
        case (.srt, .vtt):
            let body = content.replacingOccurrences(
                of: #"(\d{2}:\d{2}:\d{2}),(\d{3})"#,
                with: "$1.$2",
                options: .regularExpression
            )
            converted = "WEBVTT\n\n" + body
        case (.vtt, .srt):
            var body = content.replacingOccurrences(of: #"^WEBVTT[^\n]*\n+"#, with: "", options: .regularExpression)
            body = body.replacingOccurrences(
                of: #"(\d{2}:\d{2}:\d{2})\.(\d{3})"#,
                with: "$1,$2",
                options: .regularExpression
            )
            converted = body
        case (_, .txt):
            var text = content.replacingOccurrences(of: #"^WEBVTT[^\n]*\n+"#, with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: #"(?m)^\d+\s*$"#, with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: #"(?m)^.*-->.*$"#, with: "", options: .regularExpression)
            converted = text.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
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
        currentDirectory: URL? = nil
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

        try proc.run()
        proc.waitUntilExit()
        group.wait()

        if proc.terminationStatus != 0 {
            let errText = String(data: tail.data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Process exited with code \(proc.terminationStatus)"
            throw ConversionError.processFailed(String(errText.suffix(240)))
        }
    }
}
