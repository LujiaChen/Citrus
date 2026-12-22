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
        let utType = utType(for: format) ?? .jpeg
        let compressionStrong = UserDefaults.standard.bool(forKey: "compressionStrong")
        let configuredMaxDim = UserDefaults.standard.integer(forKey: "imageSizeMaxDim")
        let maxDim: CGFloat = configuredMaxDim > 0 ? CGFloat(configuredMaxDim) : .greatestFiniteMagnitude
        let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil)
        let frames = imageSource.map(CGImageSourceGetCount) ?? 0

        return try OutputFile.create(for: source, suffix: "_compressed", newExtension: format.fileExtension) { dest in
            if frames > 1 {
                guard let src = imageSource, ImageFrames.canRewrite(format) else {
                    throw ConversionError.unsupported("compressing a multi-frame \(format.label) would drop frames")
                }
                try ImageFrames.rewrite(src, as: utType, to: dest) { frame in
                    let longest = CGFloat(max(frame.width, frame.height))
                    guard longest > maxDim else { return frame }
                    let scale = maxDim / longest
                    let size = CGSize(width: (CGFloat(frame.width) * scale).rounded(), height: (CGFloat(frame.height) * scale).rounded())
                    return scaleCGImage(frame, to: size) ?? frame
                }
                if fileSizeBytes(of: dest) >= originalSize {
                    throw ConversionError.ioFailed("\(source.lastPathComponent) is already well compressed")
                }
                return
            }

            if !ConversionEngine.supportsImageIODestination(utType.identifier) {
                guard let ffmpeg = ToolLocator.ffmpeg else {
                    throw ConversionError.missingTool("ffmpeg (required for \(format.label) compression)")
                }
                let args = ["-nostdin", "-loglevel", "error", "-y", "-i", source.path, "-q:v", "62", dest.path]
                try ConversionEngine.runProcess(executable: ffmpeg, arguments: args)
                return
            }

            guard let src = imageSource else {
                throw ConversionError.ioFailed("Could not read image: \(source.lastPathComponent)")
            }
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

            let lossy = format == .jpg || format == .heic || format == .avif || format == .webp
            let props: [CFString: Any] = lossy ? [kCGImageDestinationLossyCompressionQuality: compressionStrong ? 0.45 : 0.68] : [:]
            try OutputFile.writeImage(finalImage, type: utType, to: dest, properties: props)

            // If lossless PNG compression didn't reduce size (common for photos), re-encode smaller.
            if format == .png && fileSizeBytes(of: dest) >= originalSize {
                let w = CGFloat(finalImage.width)
                let h = CGFloat(finalImage.height)
                let scale: CGFloat = max(w, h) > 1600 ? (1600 / max(w, h)) : 0.80
                if let smaller = scaleCGImage(finalImage, to: CGSize(width: max(1, (w * scale).rounded()), height: max(1, (h * scale).rounded()))) {
                    try OutputFile.writeImage(smaller, type: .png, to: dest)
                }
            }
        }
    }

    private static func compressPDF(source: URL) throws -> URL {
        guard let doc = PDFDocument(url: source) else {
            throw ConversionError.ioFailed("Could not open PDF: \(source.lastPathComponent)")
        }
        guard !doc.isLocked else {
            throw ConversionError.ioFailed("PDF is password-protected: \(source.lastPathComponent)")
        }
        let origBytes = fileSizeBytes(of: source)
        return try OutputFile.create(for: source, suffix: "_compressed", newExtension: "pdf") { dest in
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
                    page.draw(with: .cropBox, to: pageCtx)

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
                            page.draw(with: .cropBox, to: pdfCtx)
                        }
                    } else {
                        page.draw(with: .cropBox, to: pdfCtx)
                    }
                } else {
                    page.draw(with: .cropBox, to: pdfCtx)
                }
                pdfCtx.endPDFPage()
                mediaBox = pageBox
            }
        }
        pdfCtx.closePDF()
        let outBytes = fileSizeBytes(of: dest)
        if origBytes > 0 && outBytes >= origBytes {
            throw ConversionError.ioFailed("PDF is already well compressed (output \(ByteCountFormatter.string(fromByteCount: outBytes, countStyle: .file)) ≥ original \(ByteCountFormatter.string(fromByteCount: origBytes, countStyle: .file)))")
        }
        }
    }

    private struct NotSmaller: Error {}

    private static func compressVideo(source: URL) throws -> URL {
        guard let ffmpeg = ToolLocator.ffmpeg else {
            throw ConversionError.missingTool("ffmpeg (brew install ffmpeg)")
        }
        let caps = ConversionEngine.currentFFmpegCapabilities()
        let aacCodec = caps.hasAACAT ? "aac_at" : "aac"
        let info = MediaProbe.probe(source)
        let duration = probeDurationSeconds(source: source)
        let tracks = ConversionEngine.trackArguments(info, subtitleCodec: "mov_text")

        let base = ["-nostdin", "-loglevel", "error", "-y"]
        let input = base + ["-i", source.path]
        let hardware = base + ["-hwaccel", "videotoolbox", "-i", source.path]
        let audio = ["-c:a", aacCodec, "-b:a", "128k", "-movflags", "+faststart"]

        var attempts: [[String]]
        if let info, info.isHDR {
            attempts = try ConversionEngine.hdrVideoArguments(info, caps: caps, quality: (vt: 52, crf: 26))
                .map { input + tracks + $0 + audio }
        } else {
            attempts = [input + tracks + ["-c:v", "libx264", "-crf", "28", "-preset", "medium", "-pix_fmt", "yuv420p"] + audio]
            if caps.hasHEVCVT {
                attempts.insert(hardware + tracks + ["-c:v", "hevc_videotoolbox", "-q:v", "52", "-tag:v", "hvc1", "-allow_sw", "1"] + audio, at: 0)
            }
        }

        do {
            return try OutputFile.create(for: source, suffix: "_compressed", newExtension: "mp4") { dest in
                let fileProgress = FinderFileProgress(fileURL: dest)
                fileProgress.publish()
                defer { fileProgress.finish() }

                for (index, arguments) in attempts.enumerated() {
                    do {
                        try ConversionEngine.runFFmpegWithProgress(
                            executable: ffmpeg,
                            arguments: arguments + [dest.path],
                            durationSeconds: duration,
                            onProgress: { fileProgress.update(fraction: $0) }
                        )
                        break
                    } catch {
                        guard index < attempts.count - 1 else { throw error }
                        DebugLog.write("Compress encoder failed, trying the next one: \(error.localizedDescription)")
                        try? FileManager.default.removeItem(at: dest)
                    }
                }
                let origBytes = fileSizeBytes(of: source)
                if origBytes > 0 && fileSizeBytes(of: dest) >= origBytes { throw NotSmaller() }
            }
        } catch is NotSmaller {
            DebugLog.write("compressVideo output was not smaller; keeping a copy of \(source.lastPathComponent)")
            let ext = source.pathExtension.isEmpty ? "mp4" : source.pathExtension
            return try OutputFile.create(for: source, suffix: "_compressed", newExtension: ext) { dest in
                try FileManager.default.copyItem(at: source, to: dest)
            }
        }
    }

    private static func compressAudio(source: URL) throws -> URL {
        guard let ffmpeg = ToolLocator.ffmpeg else {
            throw ConversionError.missingTool("ffmpeg (brew install ffmpeg)")
        }
        let aacCodec = ConversionEngine.currentFFmpegCapabilities().hasAACAT ? "aac_at" : "aac"
        let duration = probeDurationSeconds(source: source)

        return try OutputFile.create(for: source, suffix: "_compressed", newExtension: "m4a") { dest in
            let fileProgress = FinderFileProgress(fileURL: dest)
            fileProgress.publish()
            defer { fileProgress.finish() }
            try ConversionEngine.runFFmpegWithProgress(
                executable: ffmpeg,
                arguments: ["-nostdin", "-loglevel", "error", "-y", "-i", source.path, "-vn", "-c:a", aacCodec, "-b:a", "96k", dest.path],
                durationSeconds: duration,
                onProgress: { fileProgress.update(fraction: $0) }
            )
        }
    }

    // MARK: - Video -> High-Quality GIF & Snapshot

    /// With no `destination`, reserves a name atomically so same-named clips cannot overwrite each other.
    static func videoToGIF(source: URL, destination: URL? = nil, progressURL: URL? = nil) throws -> URL {
        if let destination {
            try renderGIF(source: source, to: destination, progressURL: progressURL ?? destination)
            return destination
        }
        return try OutputFile.create(for: source, suffix: "", newExtension: "gif") { dest in
            try renderGIF(source: source, to: dest, progressURL: dest)
        }
    }

    private static func renderGIF(source: URL, to dest: URL, progressURL: URL) throws {
        guard let ffmpeg = ToolLocator.ffmpeg else {
            throw ConversionError.missingTool("ffmpeg (brew install ffmpeg)")
        }
        let duration = probeDurationSeconds(source: source)

        let fileProgress = FinderFileProgress(fileURL: progressURL)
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
            return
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
    }

    static func videoSnapshot(source: URL) async throws -> URL {
        let ext = source.pathExtension.lowercased()
        let isAppleNative = (ext == "mp4" || ext == "mov" || ext == "m4v")

        func save(_ image: CGImage) throws -> URL {
            try OutputFile.create(for: source, suffix: "_snapshot", newExtension: "png") { dest in
                try OutputFile.writeImage(image, type: .png, to: dest)
            }
        }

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
            if let cgImage = try? await generator.image(at: time).image {
                return try save(cgImage)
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
            // A failure here falls back to AVAssetImageGenerator below.
            if let out = try? OutputFile.create(for: source, suffix: "_snapshot", newExtension: "png", { dest in
                try ConversionEngine.runProcess(
                    executable: ffmpeg,
                    arguments: ["-nostdin", "-loglevel", "error", "-y", "-ss", tsStr, "-i", source.path, "-frames:v", "1", dest.path]
                )
            }) {
                return out
            }
        }

        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
        generator.appliesPreferredTrackTransform = true
        let time = CMTime(seconds: 0.5, preferredTimescale: 600)
        return try save(try await generator.image(at: time).image)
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
        return try OutputFile.create(for: first, suffix: "_merged", newExtension: "pdf") { dest in
            guard merged.write(to: dest) else {
                throw ConversionError.ioFailed("Could not write merged PDF")
            }
        }
    }

    static func splitPDF(source: URL) throws -> [URL] {
        guard let doc = PDFDocument(url: source) else {
            throw ConversionError.ioFailed("Could not open PDF: \(source.lastPathComponent)")
        }
        guard !doc.isLocked else {
            throw ConversionError.ioFailed("PDF is password-protected: \(source.lastPathComponent)")
        }
        return try OutputFile.createFolder(for: source, suffix: " pages") { folder in
            try (0..<doc.pageCount).map { i in
                let name = String(format: "page_%03d.pdf", i + 1)
                try autoreleasepool {
                    let single = PDFDocument()
                    if let page = doc.page(at: i) { single.insert(page, at: 0) }
                    guard single.pageCount == 1, single.write(to: folder.appendingPathComponent(name)) else {
                        throw ConversionError.ioFailed("Could not write page \(i + 1) of \(source.lastPathComponent)")
                    }
                }
                return name
            }
        }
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
            let sensitive = sensitiveImageFields(source: src, properties: props)
            if !sensitive.isEmpty { hasSensitive = true }
            fields += sensitive
            if let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] {
                if let fNum = exif[kCGImagePropertyExifFNumber as String] {
                    fields.append(MetadataField(label: "Aperture", value: "ƒ/\(fNum)", isSensitive: false))
                }
                if let isoArr = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Any], let iso = isoArr.first {
                    fields.append(MetadataField(label: "ISO", value: "\(iso)", isSensitive: false))
                }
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
            for (key, label) in [(PDFDocumentAttribute.subjectAttribute, "Subject"), (PDFDocumentAttribute.keywordsAttribute, "Keywords")] {
                let value = (pdfAttrs[key] as? String) ?? (pdfAttrs[key] as? [String])?.joined(separator: ", ") ?? ""
                if !value.isEmpty {
                    hasSensitive = true
                    fields.append(MetadataField(label: label, value: value, isSensitive: true))
                }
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

    /// Everything in an image that identifies a person, place, device or moment.
    private static func sensitiveImageFields(source: CGImageSource, properties: [String: Any]) -> [MetadataField] {
        var fields: [MetadataField] = []
        var seen = Set<String>()
        func add(_ label: String, _ value: Any?) {
            guard let value else { return }
            let text = ((value as? [Any])?.map { "\($0)" }.joined(separator: ", ") ?? "\(value)")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, seen.insert("\(label)=\(text)").inserted else { return }
            fields.append(MetadataField(label: label, value: text, isSensitive: true))
        }
        func dictionary(_ key: CFString) -> [String: Any] {
            (properties[key as String] as? [String: Any]) ?? [:]
        }

        let tiff = dictionary(kCGImagePropertyTIFFDictionary)
        let device = [tiff[kCGImagePropertyTIFFMake as String], tiff[kCGImagePropertyTIFFModel as String]]
            .compactMap { $0 as? String }.filter { !$0.isEmpty }.joined(separator: " ")
        add("Camera / Device", device)
        add("Software", tiff[kCGImagePropertyTIFFSoftware as String])
        add("Artist", tiff[kCGImagePropertyTIFFArtist as String])
        add("Copyright", tiff[kCGImagePropertyTIFFCopyright as String])
        add("Host Computer", tiff[kCGImagePropertyTIFFHostComputer as String])

        let exif = dictionary(kCGImagePropertyExifDictionary)
        add("Captured", exif[kCGImagePropertyExifDateTimeOriginal as String])
        add("Lens", exif[kCGImagePropertyExifLensModel as String])
        add("User Comment", exif[kCGImagePropertyExifUserComment as String])
        add("Camera Owner", exif[kCGImagePropertyExifCameraOwnerName as String])
        add("Body Serial", exif[kCGImagePropertyExifBodySerialNumber as String])
        add("Lens Serial", exif[kCGImagePropertyExifLensSerialNumber as String])
        add("Maker Note", exif[kCGImagePropertyExifMakerNote as String] == nil ? nil : "Present")
        let aux = dictionary(kCGImagePropertyExifAuxDictionary)
        add("Camera Serial", aux[kCGImagePropertyExifAuxSerialNumber as String])
        add("Camera Owner", aux[kCGImagePropertyExifAuxOwnerName as String])
        if properties.contains(where: { $0.key.hasPrefix("{Maker") && ($0.value as? [String: Any])?.isEmpty == false }) {
            add("Maker Note", "Present")
        }

        let iptc = dictionary(kCGImagePropertyIPTCDictionary)
        let iptcKeys: [(CFString, String)] = [
            (kCGImagePropertyIPTCByline, "Byline"), (kCGImagePropertyIPTCBylineTitle, "Byline Title"),
            (kCGImagePropertyIPTCWriterEditor, "Writer"), (kCGImagePropertyIPTCContact, "Contact"),
            (kCGImagePropertyIPTCCopyrightNotice, "Copyright"), (kCGImagePropertyIPTCCredit, "Credit"),
            (kCGImagePropertyIPTCSource, "Source"), (kCGImagePropertyIPTCSubLocation, "Location"),
            (kCGImagePropertyIPTCCity, "City"), (kCGImagePropertyIPTCProvinceState, "State"),
            (kCGImagePropertyIPTCCountryPrimaryLocationName, "Country"), (kCGImagePropertyIPTCKeywords, "Keywords"),
            (kCGImagePropertyIPTCCaptionAbstract, "Caption"), (kCGImagePropertyIPTCHeadline, "Headline"),
            (kCGImagePropertyIPTCObjectName, "Title")
        ]
        for (key, label) in iptcKeys { add(label, iptc[key as String]) }

        let png = dictionary(kCGImagePropertyPNGDictionary)
        let pngKeys: [(CFString, String)] = [
            (kCGImagePropertyPNGAuthor, "Artist"), (kCGImagePropertyPNGCopyright, "Copyright"),
            (kCGImagePropertyPNGComment, "Comment"), (kCGImagePropertyPNGDescription, "Caption"),
            (kCGImagePropertyPNGSoftware, "Software"), (kCGImagePropertyPNGCreationTime, "Captured"),
            (kCGImagePropertyPNGTitle, "Title")
        ]
        for (key, label) in pngKeys { add(label, png[key as String]) }

        let gps = dictionary(kCGImagePropertyGPSDictionary)
        if let lat = gps[kCGImagePropertyGPSLatitude as String] as? Double,
           let lon = gps[kCGImagePropertyGPSLongitude as String] as? Double {
            let latRef = (gps[kCGImagePropertyGPSLatitudeRef as String] as? String) ?? "N"
            let lonRef = (gps[kCGImagePropertyGPSLongitudeRef as String] as? String) ?? "E"
            add("GPS Location", String(format: "%.5f° %@, %.5f° %@", lat, latRef, lon, lonRef))
        } else if !gps.isEmpty {
            add("GPS Data", "Present")
        }

        // XMP can carry the same things with no EXIF or IPTC counterpart.
        var xmpNames: [String] = []
        if let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil) {
            CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, nil) { _, tag in
                let prefix = (CGImageMetadataTagCopyPrefix(tag) as String?) ?? ""
                let name = (CGImageMetadataTagCopyName(tag) as String?) ?? ""
                let privateNames: Set<String> = [
                    "dc:creator", "dc:rights", "dc:description", "dc:subject", "dc:title",
                    "photoshop:City", "photoshop:State", "photoshop:Country", "photoshop:Credit", "photoshop:AuthorsPosition",
                    "xmp:CreatorTool", "xmpMM:History", "Iptc4xmpExt:PersonInImage", "mwg-rs:Regions"
                ]
                if privateNames.contains("\(prefix):\(name)") || prefix == "Iptc4xmpCore" || (prefix == "exif" && name.hasPrefix("GPS")) {
                    xmpNames.append("\(prefix):\(name)")
                }
                return true
            }
        }
        if !xmpNames.isEmpty { add("XMP Metadata", xmpNames.sorted()) }
        return fields
    }

    static func stripMetadata(source: URL, jpegQuality: Double = 0.92) throws -> URL {
        let fmt = FileFormat.detect(from: source)
        let ext = source.pathExtension.isEmpty ? "bin" : source.pathExtension
        return try OutputFile.create(for: source, suffix: "_clean", newExtension: ext) { dest in
            try writeStripped(source: source, format: fmt, to: dest, jpegQuality: jpegQuality)
        }
    }

    private static func writeStripped(source: URL, format fmt: FileFormat?, to dest: URL, jpegQuality: Double) throws {
        // ImageIO removes EXIF/GPS/TIFF/IPTC/XMP without external tools.
        if let fmt, fmt.category == .image,
           let src = CGImageSourceCreateWithURL(source as CFURL, nil),
           let ut = utType(for: fmt),
           ConversionEngine.supportsImageIODestination(ut.identifier) {
            if CGImageSourceGetCount(src) > 1 {
                if ImageFrames.canRewrite(fmt) {
                    try ImageFrames.rewrite(src, as: ut, to: dest)
                    return
                }
                // Other animated formats fall through to exiftool, which keeps every frame.
            } else if let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                let srcProps = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any]) ?? [:]
                var cleanProps: [CFString: Any] = [:]
                if let orientation = srcProps[kCGImagePropertyOrientation as String] {
                    cleanProps[kCGImagePropertyOrientation] = orientation
                }
                if fmt == .jpg || fmt == .heic || fmt == .avif || fmt == .webp {
                    cleanProps[kCGImageDestinationLossyCompressionQuality] = jpegQuality
                }
                try OutputFile.writeImage(cgImage, type: ut, to: dest, properties: cleanProps)
                return
            }
        }

        // PDF metadata strip via PDFKit.
        if fmt == .pdf, let doc = PDFDocument(url: source) {
            doc.documentAttributes = [:]
            guard doc.write(to: dest) else {
                throw ConversionError.ioFailed("Failed to write clean PDF")
            }
            return
        }

        // Lossless video/audio metadata strip via ffmpeg, keeping every track.
        if let fmt, (fmt.category == .video || fmt.category == .audio),
           let ffmpeg = ToolLocator.ffmpeg {
            var args = ["-nostdin", "-loglevel", "error", "-y", "-i", source.path,
                        "-map", "0:v?", "-map", "0:a?", "-map", "0:s?", "-map", "0:t?",
                        "-map_metadata", "-1", "-c", "copy"]
            // Matroska attachments need their filename and type tags to be written at all.
            if MediaProbe.probe(source)?.attachments.isEmpty == false {
                args += ["-map_metadata:s:t", "0:s:t"]
            }
            try ConversionEngine.runProcess(executable: ffmpeg, arguments: args + [dest.path])
            return
        }

        // Fallback to exiftool if installed.
        if let exiftool = ToolLocator.exiftool {
            try ConversionEngine.runProcess(executable: exiftool, arguments: ["-all=", "-o", dest.path, source.path], timeout: 120)
            return
        }

        throw ConversionError.missingTool("exiftool (brew install exiftool)")
    }

    // MARK: - Helpers

    private static func probeMediaMetadata(source: URL) -> (duration: Double?, tags: [String: String]) {
        guard let ffprobe = ToolLocator.ffprobe else { return (nil, [:]) }
        let arguments = ["-v", "error", "-show_entries", "format=duration:format_tags", "-of", "json", source.path]
        guard let data = ProcessRegistry.shared.capture(executable: ffprobe, arguments: arguments),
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
        let arguments = ["-v", "error", "-show_entries", "format=duration", "-of", "default=noprint_wrappers=1:nokey=1", source.path]
        guard let data = ProcessRegistry.shared.capture(executable: ffprobe, arguments: arguments) else { return nil }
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

}
