import Foundation
import AppKit
import ImageIO
import PDFKit
import AVFoundation
import UniformTypeIdentifiers

struct MetadataField: Identifiable {
    let id = UUID()
    let label: String
    let value: String
    let isSensitive: Bool
}

struct FileMetadataReport {
    let url: URL
    let fileName: String
    let fileSizeString: String
    let summaryLine: String
    let hasSensitiveMetadata: Bool
    let fields: [MetadataField]
    let thumbnail: NSImage?
}

enum ToolsEngine {
    private static let metadataDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        return df
    }()

    // MARK: - Compress

    static func compress(source: URL) throws -> URL {
        guard let fmt = FileFormat.detect(from: source) else {
            throw ConversionError.unsupported(source.pathExtension)
        }
        switch fmt.category {
        case .image:
            return try compressImage(source: source, format: fmt)
        case .document where fmt == .pdf:
            return try compressPDF(source: source)
        case .video:
            return try compressVideo(source: source)
        case .audio:
            return try compressAudio(source: source)
        default:
            throw ConversionError.unsupported("Compress for \(fmt.label)")
        }
    }

    private static func compressImage(source: URL, format: FileFormat) throws -> URL {
        let originalSize = fileSizeBytes(of: source)
        let targetFormat = format
        let utType = utType(for: targetFormat) ?? .jpeg
        let dest = uniqueOutputURL(for: source, suffix: "_compressed", newExtension: targetFormat.fileExtension)

        if !ConversionEngine.supportsImageIODestination(utType.identifier) {
            guard let ffmpeg = ToolLocator.ffmpeg else {
                throw ConversionError.missingTool("ffmpeg (required for \(targetFormat.label) compression)")
            }
            let args = ["-nostdin", "-loglevel", "error", "-y", "-i", source.path, "-q:v", "62", dest.path]
            try ConversionEngine.runProcess(executable: ffmpeg, arguments: args)
            return dest
        }

        guard let src = CGImageSourceCreateWithURL(source as CFURL, nil) else {
            throw ConversionError.ioFailed("Could not read image: \(source.lastPathComponent)")
        }

        let (compressionStrong, configuredMaxDim) = (
            UserDefaults.standard.bool(forKey: "compressionStrong"),
            UserDefaults.standard.integer(forKey: "imageSizeMaxDim")
        )
        let maxDim: CGFloat = configuredMaxDim > 0 ? CGFloat(configuredMaxDim) : .greatestFiniteMagnitude
        let propsDict = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any]) ?? [:]
        let rawW = (propsDict[kCGImagePropertyPixelWidth as String] as? NSNumber)?.doubleValue ?? 0
        let rawH = (propsDict[kCGImagePropertyPixelHeight as String] as? NSNumber)?.doubleValue ?? 0

        let finalImage: CGImage
        if max(rawW, rawH) > Double(maxDim) {
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(maxDim)
            ]
            if let downsampled = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) {
                finalImage = downsampled
            } else if let full = ConversionEngine.loadOrientedCGImage(from: src) {
                let w = CGFloat(full.width)
                let h = CGFloat(full.height)
                let scale = maxDim / max(w, h)
                finalImage = scaleCGImage(full, to: CGSize(width: (w * scale).rounded(), height: (h * scale).rounded())) ?? full
            } else {
                throw ConversionError.ioFailed("Could not decode image: \(source.lastPathComponent)")
            }
        } else {
            guard let decoded = ConversionEngine.loadOrientedCGImage(from: src) else {
                throw ConversionError.ioFailed("Could not read image: \(source.lastPathComponent)")
            }
            finalImage = decoded
        }

        let props: [CFString: Any]
        if targetFormat == .jpg || targetFormat == .heic || targetFormat == .avif || targetFormat == .webp {
            props = [kCGImageDestinationLossyCompressionQuality: compressionStrong ? 0.45 : 0.68]
        } else {
            props = [:]
        }

        guard let destination = CGImageDestinationCreateWithURL(dest as CFURL, utType.identifier as CFString, 1, nil) else {
            throw ConversionError.ioFailed("Could not create destination for \(source.lastPathComponent)")
        }
        CGImageDestinationAddImage(destination, finalImage, props as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ConversionError.ioFailed("Failed to write compressed image")
        }

        // If lossless PNG compression didn't reduce size (common for photos), re-encode as smaller resized PNG or keep if smaller.
        if targetFormat == .png && fileSizeBytes(of: dest) >= originalSize {
            let w = CGFloat(finalImage.width)
            let h = CGFloat(finalImage.height)
            let scale: CGFloat = max(w, h) > 1600 ? (1600 / max(w, h)) : 0.80
            if let smaller = scaleCGImage(finalImage, to: CGSize(width: max(1, (w * scale).rounded()), height: max(1, (h * scale).rounded()))),
               let retryDest = CGImageDestinationCreateWithURL(dest as CFURL, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(retryDest, smaller, nil)
                CGImageDestinationFinalize(retryDest)
            }
        }

        return dest
    }

    private static func compressPDF(source: URL) throws -> URL {
        guard let doc = PDFDocument(url: source) else {
            throw ConversionError.ioFailed("Could not open PDF: \(source.lastPathComponent)")
        }
        guard !doc.isLocked else {
            throw ConversionError.ioFailed("PDF is password-protected: \(source.lastPathComponent)")
        }
        let origBytes = fileSizeBytes(of: source)
        let dest = uniqueOutputURL(for: source, suffix: "_compressed", newExtension: "pdf")
        var mediaBox = doc.page(at: 0).map { CGRect(origin: .zero, size: ConversionEngine.orientedPDFPageSize($0)) }
            ?? CGRect(x: 0, y: 0, width: 612, height: 792)

        guard let pdfCtx = CGContext(dest as CFURL, mediaBox: &mediaBox, nil) else {
            throw ConversionError.ioFailed("Could not create output PDF context")
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let desiredScale: CGFloat = 1.5
        let maxEdge: CGFloat = 4096.0
        let jpegProps: CFDictionary = [kCGImageDestinationLossyCompressionQuality: 0.65] as CFDictionary

        for i in 0..<doc.pageCount {
            autoreleasepool {
                guard let page = doc.page(at: i) else { return }
                let displaySize = ConversionEngine.orientedPDFPageSize(page)
                let renderScale = min(desiredScale, maxEdge / max(displaySize.width, displaySize.height, 1))
                let pageBox = CGRect(origin: .zero, size: displaySize)
                let pixelW = max(1, Int((displaySize.width * renderScale).rounded()))
                let pixelH = max(1, Int((displaySize.height * renderScale).rounded()))

                pdfCtx.beginPDFPage(ConversionEngine.pdfMediaBoxDictionary(pageBox))
                if let pageCtx = CGContext(
                    data: nil,
                    width: pixelW,
                    height: pixelH,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) {
                    pageCtx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                    pageCtx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
                    pageCtx.scaleBy(x: renderScale, y: renderScale)
                    page.draw(with: .mediaBox, to: pageCtx)

                    if let rendered = pageCtx.makeImage(),
                       let jpegData = CFDataCreateMutable(nil, 0),
                       let destImg = CGImageDestinationCreateWithData(jpegData, UTType.jpeg.identifier as CFString, 1, nil) {
                        CGImageDestinationAddImage(destImg, rendered, jpegProps)
                        if CGImageDestinationFinalize(destImg),
                           let provider = CGDataProvider(data: jpegData),
                           let cgJpeg = CGImage(
                               jpegDataProviderSource: provider,
                               decode: nil,
                               shouldInterpolate: true,
                               intent: .defaultIntent
                           ) {
                            pdfCtx.draw(cgJpeg, in: pageBox)
                        } else {
                            page.draw(with: .mediaBox, to: pdfCtx)
                        }
                    } else {
                        page.draw(with: .mediaBox, to: pdfCtx)
                    }
                } else {
                    page.draw(with: .mediaBox, to: pdfCtx)
                }
                pdfCtx.endPDFPage()
                mediaBox = pageBox
            }
        }
        pdfCtx.closePDF()
        let outBytes = fileSizeBytes(of: dest)
        if origBytes > 0 && outBytes >= origBytes {
            try? FileManager.default.removeItem(at: dest)
            throw ConversionError.ioFailed("PDF is already well compressed (output \(ByteCountFormatter.string(fromByteCount: outBytes, countStyle: .file)) ≥ original \(ByteCountFormatter.string(fromByteCount: origBytes, countStyle: .file)))")
        }
        return dest
    }

    private static func compressVideo(source: URL) throws -> URL {
        guard let ffmpeg = ToolLocator.ffmpeg else {
            throw ConversionError.missingTool("ffmpeg (brew install ffmpeg)")
        }
        let dest = uniqueOutputURL(for: source, suffix: "_compressed", newExtension: "mp4")
        let caps = ConversionEngine.currentFFmpegCapabilities()
        let aacCodec = caps.hasAACAT ? "aac_at" : "aac"

        let duration = probeDurationSeconds(source: source)
        let fileProgress = FinderFileProgress(fileURL: dest)
        fileProgress.publish()
        defer { fileProgress.finish() }

        let swArgs = [
            "-nostdin", "-loglevel", "error", "-y", "-i", source.path,
            "-c:v", "libx264", "-crf", "28", "-preset", "medium", "-pix_fmt", "yuv420p",
            "-c:a", aacCodec, "-b:a", "128k",
            "-movflags", "+faststart",
            dest.path
        ]

        if caps.hasHEVCVT {
            let hwArgs = [
                "-nostdin", "-loglevel", "error", "-y", "-hwaccel", "videotoolbox", "-i", source.path,
                "-c:v", "hevc_videotoolbox", "-q:v", "52", "-tag:v", "hvc1", "-allow_sw", "1",
                "-c:a", aacCodec, "-b:a", "128k",
                "-movflags", "+faststart",
                dest.path
            ]
            do {
                try ConversionEngine.runFFmpegWithProgress(
                    executable: ffmpeg,
                    arguments: hwArgs,
                    durationSeconds: duration,
                    onProgress: { fileProgress.update(fraction: $0) }
                )
                let origBytes = fileSizeBytes(of: source)
                let outBytes = fileSizeBytes(of: dest)
                if origBytes > 0 && outBytes >= origBytes {
                    DebugLog.write("compressVideo output (\(outBytes)B) >= input (\(origBytes)B); keeping original copy")
                    let fm = FileManager.default
                    let copyDest = uniqueOutputURL(for: source, suffix: "_compressed", newExtension: source.pathExtension.isEmpty ? "mp4" : source.pathExtension)
                    try? fm.removeItem(at: dest)
                    try fm.copyItem(at: source, to: copyDest)
                    return copyDest
                }
                return dest
            } catch {
                DebugLog.write("hevc_videotoolbox compress failed, falling back to libx264: \(error.localizedDescription)")
                try? FileManager.default.removeItem(at: dest)
            }
        }

        try ConversionEngine.runFFmpegWithProgress(
            executable: ffmpeg,
            arguments: swArgs,
            durationSeconds: duration,
            onProgress: { fileProgress.update(fraction: $0) }
        )
        let origBytes = fileSizeBytes(of: source)
        let outBytes = fileSizeBytes(of: dest)
        if origBytes > 0 && outBytes >= origBytes {
            DebugLog.write("compressVideo SW output (\(outBytes)B) >= input (\(origBytes)B); keeping original copy")
            let fm = FileManager.default
            let copyDest = uniqueOutputURL(for: source, suffix: "_compressed", newExtension: source.pathExtension.isEmpty ? "mp4" : source.pathExtension)
            try? fm.removeItem(at: dest)
            try fm.copyItem(at: source, to: copyDest)
            return copyDest
        }
        return dest
    }

    private static func compressAudio(source: URL) throws -> URL {
        guard let ffmpeg = ToolLocator.ffmpeg else {
            throw ConversionError.missingTool("ffmpeg (brew install ffmpeg)")
        }
        let dest = uniqueOutputURL(for: source, suffix: "_compressed", newExtension: "m4a")
        let aacCodec = ConversionEngine.currentFFmpegCapabilities().hasAACAT ? "aac_at" : "aac"
        let args = [
            "-nostdin", "-loglevel", "error", "-y", "-i", source.path,
            "-vn", "-c:a", aacCodec, "-b:a", "96k",
            dest.path
        ]
        let duration = probeDurationSeconds(source: source)
        let fileProgress = FinderFileProgress(fileURL: dest)
        fileProgress.publish()
        defer { fileProgress.finish() }

        try ConversionEngine.runFFmpegWithProgress(
            executable: ffmpeg,
            arguments: args,
            durationSeconds: duration,
            onProgress: { fileProgress.update(fraction: $0) }
        )
        return dest
    }

    // MARK: - Video -> High-Quality GIF & Snapshot

    static func videoToGIF(source: URL, destination: URL? = nil) throws -> URL {
        guard let ffmpeg = ToolLocator.ffmpeg else {
            throw ConversionError.missingTool("ffmpeg (brew install ffmpeg)")
        }
        // Reserved atomically so same-named clips in one batch cannot overwrite each other.
        let dest = try destination ?? ConversionEngine.reserveUniqueOutputURL(for: source, newExtension: "gif")
        var succeeded = false
        defer { if !succeeded { try? FileManager.default.removeItem(at: dest) } }
        let duration = probeDurationSeconds(source: source)

        let fileProgress = FinderFileProgress(fileURL: dest)
        fileProgress.publish()
        defer { fileProgress.finish() }

        // Adaptive single-pass in-memory palette for short clips (<= 20s) to avoid double decode & temp PNG.
        if let duration, duration > 0, duration <= 20.0 {
            let filterComplex = "[0:v]fps=12,scale=540:-1:flags=lanczos,split[s0][s1];[s0]palettegen=stats_mode=diff[p];[s1][p]paletteuse=dither=bayer:bayer_scale=5"
            try ConversionEngine.runFFmpegWithProgress(
                executable: ffmpeg,
                arguments: ["-nostdin", "-loglevel", "error", "-y", "-hwaccel", "videotoolbox", "-i", source.path, "-filter_complex", filterComplex, "-loop", "0", dest.path],
                durationSeconds: duration,
                onProgress: { fileProgress.update(fraction: $0) }
            )
            succeeded = true
            return dest
        }

        // Long or unknown-duration clips: two-pass with hardware decode to cap memory usage.
        let paletteURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("citrus_palette_\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: paletteURL) }

        let filter = "fps=12,scale=540:-1:flags=lanczos"
        try ConversionEngine.runProcess(
            executable: ffmpeg,
            arguments: ["-nostdin", "-loglevel", "error", "-y", "-hwaccel", "videotoolbox", "-i", source.path, "-vf", "\(filter),palettegen=stats_mode=diff", paletteURL.path]
        )
        try ConversionEngine.runFFmpegWithProgress(
            executable: ffmpeg,
            arguments: ["-nostdin", "-loglevel", "error", "-y", "-hwaccel", "videotoolbox", "-i", source.path, "-i", paletteURL.path, "-lavfi", "\(filter) [x]; [x][1:v] paletteuse=dither=bayer:bayer_scale=5", "-loop", "0", dest.path],
            durationSeconds: duration,
            onProgress: { fileProgress.update(fraction: $0) }
        )
        succeeded = true
        return dest
    }

    static func videoSnapshot(source: URL) async throws -> URL {
        let dest = uniqueOutputURL(for: source, suffix: "_snapshot", newExtension: "png")
        let ext = source.pathExtension.lowercased()
        let isAppleNative = (ext == "mp4" || ext == "mov" || ext == "m4v")

        // Prefer zero-subprocess AVAssetImageGenerator for native Apple containers.
        if isAppleNative {
            let asset = AVURLAsset(url: source)
            var time = CMTime(seconds: 0.5, preferredTimescale: 600)
            if let cmDur = try? await asset.load(.duration) {
                let sec = CMTimeGetSeconds(cmDur)
                if sec.isFinite && sec > 0 {
                    let ts = min(max(sec * 0.25, 0.2), max(sec - 0.1, 0.2))
                    time = CMTime(seconds: ts, preferredTimescale: 600)
                }
            }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            if let cgImage = try? await generator.image(at: time).image,
               let destination = CGImageDestinationCreateWithURL(dest as CFURL, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(destination, cgImage, nil)
                if CGImageDestinationFinalize(destination) {
                    return dest
                }
            }
        }

        if let ffmpeg = ToolLocator.ffmpeg {
            var dur: Double? = nil
            if let cmDur = try? await AVURLAsset(url: source).load(.duration) {
                let sec = CMTimeGetSeconds(cmDur)
                if sec.isFinite && sec > 0 { dur = sec }
            }
            if dur == nil {
                dur = probeDurationSeconds(source: source)
            }
            let effectiveDur = dur ?? 2.0
            let ts = min(max(effectiveDur * 0.25, 0.2), max(effectiveDur - 0.1, 0.2))
            let tsStr = String(format: "%.2f", ts)
            do {
                try ConversionEngine.runProcess(
                    executable: ffmpeg,
                    arguments: ["-nostdin", "-loglevel", "error", "-y", "-ss", tsStr, "-i", source.path, "-frames:v", "1", dest.path]
                )
                if FileManager.default.fileExists(atPath: dest.path) {
                    return dest
                }
            } catch {
                // Fall back to AVAssetImageGenerator below.
            }
        }

        let asset = AVURLAsset(url: source)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let time = CMTime(seconds: 0.5, preferredTimescale: 600)
        let cgImage = try await generator.image(at: time).image
        guard let destination = CGImageDestinationCreateWithURL(dest as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ConversionError.ioFailed("Could not create snapshot PNG")
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw ConversionError.ioFailed("Failed to save snapshot PNG")
        }
        return dest
    }

    // MARK: - PDF Merge & Split

    static func mergePDFs(sources: [URL]) throws -> URL {
        let pdfs = sources.filter { $0.pathExtension.lowercased() == "pdf" }
        guard let first = pdfs.first else {
            throw ConversionError.unsupported("Select at least one PDF to merge")
        }
        let merged = PDFDocument()
        var insertIndex = 0
        for url in pdfs {
            guard let doc = PDFDocument(url: url) else {
                throw ConversionError.ioFailed("Could not open PDF: \(url.lastPathComponent)")
            }
            guard !doc.isLocked else {
                throw ConversionError.ioFailed("PDF is password-protected: \(url.lastPathComponent)")
            }
            for i in 0..<doc.pageCount {
                if let page = doc.page(at: i) {
                    merged.insert(page, at: insertIndex)
                    insertIndex += 1
                }
            }
        }
        guard insertIndex > 0 else {
            throw ConversionError.ioFailed("No readable PDF pages found")
        }
        let dest = uniqueOutputURL(for: first, suffix: "_merged", newExtension: "pdf")
        guard merged.write(to: dest) else {
            throw ConversionError.ioFailed("Could not write merged PDF")
        }
        return dest
    }

    static func splitPDF(source: URL) throws -> [URL] {
        guard let doc = PDFDocument(url: source) else {
            throw ConversionError.ioFailed("Could not open PDF: \(source.lastPathComponent)")
        }
        guard !doc.isLocked else {
            throw ConversionError.ioFailed("PDF is password-protected: \(source.lastPathComponent)")
        }
        let baseName = source.deletingPathExtension().lastPathComponent
        let parent = source.deletingLastPathComponent()
        var folder = parent.appendingPathComponent("\(baseName) pages", isDirectory: true)
        var counter = 2
        while FileManager.default.fileExists(atPath: folder.path) {
            folder = parent.appendingPathComponent("\(baseName) pages (\(counter))", isDirectory: true)
            counter += 1
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        var outputs: [URL] = []
        for i in 0..<doc.pageCount {
            autoreleasepool {
                guard let page = doc.page(at: i) else { return }
                let single = PDFDocument()
                single.insert(page, at: 0)
                let dest = folder.appendingPathComponent(String(format: "page_%03d.pdf", i + 1))
                if single.write(to: dest) {
                    outputs.append(dest)
                }
            }
        }
        return outputs
    }

    // MARK: - Metadata Inspection & Privacy Strip

    static func inspectMetadata(url: URL) -> FileMetadataReport {
        let fm = FileManager.default
        let attrs = (try? fm.attributesOfItem(atPath: url.path)) ?? [:]
        let sizeBytes = (attrs[.size] as? Int64) ?? 0
        let sizeStr = ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)

        var fields: [MetadataField] = []
        var summaryParts: [String] = [sizeStr]
        var hasSensitive = false
        let fmt = FileFormat.detect(from: url)

        if let fmt, fmt.category == .image,
           let src = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] {
            if let w = props[kCGImagePropertyPixelWidth as String],
               let h = props[kCGImagePropertyPixelHeight as String] {
                summaryParts.append("\(w)×\(h) px")
                fields.append(MetadataField(label: "Dimensions", value: "\(w)×\(h) px", isSensitive: false))
            }
            if let profile = props[kCGImagePropertyProfileName as String] as? String {
                fields.append(MetadataField(label: "Color Profile", value: profile, isSensitive: false))
            }
            if let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
                let make = (tiff[kCGImagePropertyTIFFMake as String] as? String) ?? ""
                let model = (tiff[kCGImagePropertyTIFFModel as String] as? String) ?? ""
                let device = [make, model].filter { !$0.isEmpty }.joined(separator: " ")
                if !device.isEmpty {
                    hasSensitive = true
                    fields.append(MetadataField(label: "Camera / Device", value: device, isSensitive: true))
                }
                if let software = tiff[kCGImagePropertyTIFFSoftware as String] as? String, !software.isEmpty {
                    hasSensitive = true
                    fields.append(MetadataField(label: "Software", value: software, isSensitive: true))
                }
            }
            if let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] {
                if let dt = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String {
                    hasSensitive = true
                    fields.append(MetadataField(label: "Captured", value: dt, isSensitive: true))
                }
                if let lens = exif[kCGImagePropertyExifLensModel as String] as? String {
                    hasSensitive = true
                    fields.append(MetadataField(label: "Lens", value: lens, isSensitive: true))
                }
                if let fNum = exif[kCGImagePropertyExifFNumber as String] {
                    fields.append(MetadataField(label: "Aperture", value: "ƒ/\(fNum)", isSensitive: false))
                }
                if let isoArr = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Any], let iso = isoArr.first {
                    fields.append(MetadataField(label: "ISO", value: "\(iso)", isSensitive: false))
                }
            }
            if let gps = props[kCGImagePropertyGPSDictionary as String] as? [String: Any],
               let lat = gps[kCGImagePropertyGPSLatitude as String] as? Double,
               let lon = gps[kCGImagePropertyGPSLongitude as String] as? Double {
                let latRef = (gps[kCGImagePropertyGPSLatitudeRef as String] as? String) ?? "N"
                let lonRef = (gps[kCGImagePropertyGPSLongitudeRef as String] as? String) ?? "E"
                hasSensitive = true
                fields.append(MetadataField(
                    label: "GPS Location",
                    value: String(format: "%.5f° %@, %.5f° %@", lat, latRef, lon, lonRef),
                    isSensitive: true
                ))
            }
        } else if fmt == .pdf, let doc = PDFDocument(url: url) {
            summaryParts.append("\(doc.pageCount) page\(doc.pageCount == 1 ? "" : "s")")
            fields.append(MetadataField(label: "Pages", value: "\(doc.pageCount)", isSensitive: false))
            let pdfAttrs = doc.documentAttributes ?? [:]
            if let title = pdfAttrs[PDFDocumentAttribute.titleAttribute] as? String, !title.isEmpty {
                fields.append(MetadataField(label: "Title", value: title, isSensitive: false))
            }
            if let author = pdfAttrs[PDFDocumentAttribute.authorAttribute] as? String, !author.isEmpty {
                hasSensitive = true
                fields.append(MetadataField(label: "Author", value: author, isSensitive: true))
            }
            if let creator = pdfAttrs[PDFDocumentAttribute.creatorAttribute] as? String, !creator.isEmpty {
                hasSensitive = true
                fields.append(MetadataField(label: "Creator", value: creator, isSensitive: true))
            }
            if containsPDFXMPMetadata(url: url) {
                hasSensitive = true
                fields.append(MetadataField(label: "XMP Metadata", value: "Present (PDFKit cannot strip embedded XMP streams)", isSensitive: true))
            }
        } else if let fmt, (fmt.category == .video || fmt.category == .audio) {
            let meta = probeMediaMetadata(source: url)
            if let dur = meta.duration {
                let mins = Int(dur) / 60
                let secs = Int(dur) % 60
                let durStr = String(format: "%d:%02d", mins, secs)
                summaryParts.append(durStr)
                fields.append(MetadataField(label: "Duration", value: durStr, isSensitive: false))
            }

            let tagMap: [(key: String, label: String, sensitive: Bool)] = [
                ("creation_time", "Created", true),
                ("com.apple.quicktime.creationdate", "Creation Date", true),
                ("com.apple.quicktime.make", "Device Make", true),
                ("com.apple.quicktime.model", "Device Model", true),
                ("com.apple.quicktime.location.ISO6709", "GPS Location", true),
                ("location", "Location", true),
                ("location-eng", "Location", true),
                ("com.apple.quicktime.software", "Software", true),
                ("encoder", "Encoder", false),
                ("artist", "Artist", true),
                ("author", "Author", true),
                ("copyright", "Copyright", true),
                ("title", "Title", false),
                ("comment", "Comment", true)
            ]

            let lowercasedTags = Dictionary(uniqueKeysWithValues: meta.tags.map { ($0.key.lowercased(), $0.value) })
            var seenLabels = Set<String>()
            for entry in tagMap {
                if let val = lowercasedTags[entry.key.lowercased()]?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !val.isEmpty,
                   !seenLabels.contains(entry.label) {
                    seenLabels.insert(entry.label)
                    if entry.sensitive { hasSensitive = true }
                    fields.append(MetadataField(label: entry.label, value: val, isSensitive: entry.sensitive))
                }
            }
        }

        if let mod = attrs[.modificationDate] as? Date {
            fields.append(MetadataField(label: "Modified", value: metadataDateFormatter.string(from: mod), isSensitive: false))
        }

        if let fmt {
            fields.append(MetadataField(label: "Format", value: fmt.label, isSensitive: false))
        }

        let thumb = NSWorkspace.shared.icon(forFile: url.path)
        thumb.size = NSSize(width: 64, height: 64)

        return FileMetadataReport(
            url: url,
            fileName: url.lastPathComponent,
            fileSizeString: sizeStr,
            summaryLine: summaryParts.joined(separator: " • "),
            hasSensitiveMetadata: hasSensitive,
            fields: fields,
            thumbnail: thumb
        )
    }

    static func stripMetadata(source: URL, jpegQuality: Double = 0.92) throws -> URL {
        let fmt = FileFormat.detect(from: source)
        let ext = source.pathExtension.isEmpty ? "bin" : source.pathExtension
        let dest = uniqueOutputURL(for: source, suffix: "_clean", newExtension: ext)

        // Prefer lossless ImageIO strip for images (zero external deps, removes EXIF/GPS/TIFF/IPTC/XMP).
        if let fmt, fmt.category == .image,
           let src = CGImageSourceCreateWithURL(source as CFURL, nil),
           let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil),
           let ut = utType(for: fmt) {
            let srcProps = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any]) ?? [:]
            var cleanProps: [CFString: Any] = [:]
            if let orientation = srcProps[kCGImagePropertyOrientation as String] {
                cleanProps[kCGImagePropertyOrientation] = orientation
            }
            if fmt == .jpg || fmt == .heic || fmt == .avif || fmt == .webp {
                cleanProps[kCGImageDestinationLossyCompressionQuality] = jpegQuality
            }
            guard let destination = CGImageDestinationCreateWithURL(dest as CFURL, ut.identifier as CFString, 1, nil) else {
                throw ConversionError.ioFailed("Could not create clean image")
            }
            CGImageDestinationAddImage(destination, cgImage, cleanProps as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                throw ConversionError.ioFailed("Failed to write clean image")
            }
            return dest
        }

        // PDF metadata strip via PDFKit.
        if fmt == .pdf, let doc = PDFDocument(url: source) {
            doc.documentAttributes = [:]
            guard doc.write(to: dest) else {
                throw ConversionError.ioFailed("Failed to write clean PDF")
            }
            return dest
        }

        // Lossless video/audio metadata strip via ffmpeg (-c copy -map_metadata -1).
        if let fmt, (fmt.category == .video || fmt.category == .audio),
           let ffmpeg = ToolLocator.ffmpeg {
            try ConversionEngine.runProcess(
                executable: ffmpeg,
                arguments: ["-nostdin", "-loglevel", "error", "-y", "-i", source.path, "-map_metadata", "-1", "-c", "copy", dest.path]
            )
            return dest
        }

        // Fallback to exiftool if installed.
        if let exiftool = ToolLocator.exiftool {
            try ConversionEngine.runProcess(executable: exiftool, arguments: ["-all=", "-o", dest.path, source.path])
            return dest
        }

        throw ConversionError.missingTool("exiftool (brew install exiftool)")
    }

    // MARK: - Helpers

    private static func probeMediaMetadata(source: URL) -> (duration: Double?, tags: [String: String]) {
        guard let ffprobe = ToolLocator.ffprobe else { return (nil, [:]) }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffprobe)
        proc.arguments = [
            "-v", "error", "-show_entries", "format=duration:format_tags",
            "-of", "json", source.path
        ]
        proc.standardInput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        let out = Pipe()
        proc.standardOutput = out
        guard (try? proc.run()) != nil else { return (nil, [:]) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let format = root["format"] as? [String: Any] else {
            return (nil, [:])
        }
        let duration = (format["duration"] as? String).flatMap { Double($0) }
        var tags: [String: String] = [:]
        if let rawTags = format["tags"] as? [String: Any] {
            for (k, v) in rawTags {
                if let s = v as? String {
                    tags[k] = s
                }
            }
        }
        return (duration, tags)
    }

    static func probeDurationSeconds(source: URL) -> Double? {
        guard let ffprobe = ToolLocator.ffprobe else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffprobe)
        proc.arguments = [
            "-v", "error", "-show_entries", "format=duration",
            "-of", "default=noprint_wrappers=1:nokey=1", source.path
        ]
        proc.standardInput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        let out = Pipe()
        proc.standardOutput = out
        guard (try? proc.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return nil }
        return Double(String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
    }

    private static func scaleCGImage(_ image: CGImage, to size: CGSize) -> CGImage? {
        let w = Int(size.width)
        let h = Int(size.height)
        guard w > 0, h > 0 else { return nil }
        let cs: CGColorSpace
        if let srcCS = image.colorSpace, srcCS.model == .rgb {
            cs = srcCS
        } else if let srgb = CGColorSpace(name: CGColorSpace.sRGB) {
            cs = srgb
        } else {
            return nil
        }
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(origin: .zero, size: size))
        return ctx.makeImage()
    }

    private static func utType(for format: FileFormat) -> UTType? {
        switch format {
        case .jpg: return .jpeg
        case .png: return .png
        case .tiff: return .tiff
        case .gif: return .gif
        case .heic: return .heic
        case .webp: return .webP
        case .avif: return UTType("public.avif")
        default: return nil
        }
    }

    private static func containsPDFXMPMetadata(url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let markers = [Data("<?xpacket".utf8), Data("/Type /Metadata".utf8), Data("/Type/Metadata".utf8)]
        let overlap = 32
        var tail = Data()
        while let chunk = try? handle.read(upToCount: 65_536), !chunk.isEmpty {
            let window = tail + chunk
            for marker in markers {
                if window.range(of: marker) != nil {
                    return true
                }
            }
            tail = window.count > overlap ? window.suffix(overlap) : window
        }
        return false
    }

    private static func fileSizeBytes(of url: URL) -> Int64 {
        let attrs = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
        return (attrs[.size] as? Int64) ?? 0
    }

    static func uniqueOutputURL(for source: URL, suffix: String, newExtension: String) -> URL {
        ConversionEngine.uniqueOutputURL(for: source, newExtension: newExtension, suffix: suffix)
    }
}
