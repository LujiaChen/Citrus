import Foundation

enum FileCategory: String, CaseIterable, Identifiable {
    case image = "Images"
    case video = "Video"
    case audio = "Audio"
    case document = "Documents"
    case spreadsheet = "Spreadsheets"
    case archive = "Archives"
    case subtitle = "Subtitles"
    case unknown = "Other"

    var id: String { rawValue }
}

enum FileFormat: String, CaseIterable, Identifiable, Hashable {
    // Images (8)
    case jpg, png, webp, heic, tiff, svg, avif, gif
    // Video (4)
    case mp4, mov, mkv, webm
    // Audio (6)
    case mp3, m4a, wav, flac, ogg, opus
    // Documents & Spreadsheets (9)
    case pdf, docx, pptx, xlsx, csv, txt, md, html, epub
    // Archives & Subtitles (4)
    case zip, rar, srt, vtt

    var id: String { rawValue }

    var label: String {
        rawValue.uppercased()
    }

    var fileExtension: String {
        rawValue
    }

    var category: FileCategory {
        switch self {
        case .jpg, .png, .webp, .heic, .tiff, .svg, .avif, .gif:
            return .image
        case .mp4, .mov, .mkv, .webm:
            return .video
        case .mp3, .m4a, .wav, .flac, .ogg, .opus:
            return .audio
        case .pdf, .docx, .pptx, .txt, .md, .html, .epub:
            return .document
        case .xlsx, .csv:
            return .spreadsheet
        case .zip, .rar:
            return .archive
        case .srt, .vtt:
            return .subtitle
        }
    }

    var iconName: String {
        switch category {
        case .image: return "photo"
        case .video: return "film"
        case .audio: return "waveform"
        case .document: return "doc.text"
        case .spreadsheet: return "tablecells"
        case .archive: return "archivebox"
        case .subtitle: return "captions.bubble"
        case .unknown: return "doc"
        }
    }

    var isInputOnly: Bool {
        switch self {
        case .rar, .svg:
            return true
        default:
            return false
        }
    }

    static func detect(from url: URL) -> FileFormat? {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "jpeg": return .jpg
        case "tif": return .tiff
        case "markdown": return .md
        case "htm": return .html
        case "heif": return .heic
        case "wave": return .wav
        case "m4r": return .m4a
        default:
            return FileFormat(rawValue: ext)
        }
    }
}

enum ConversionMatrix {
    static let imageTargets: [FileFormat] = [.png, .jpg, .webp, .heic, .tiff, .avif, .gif, .pdf]
    static let videoTargets: [FileFormat] = [.mp4, .mov, .mkv, .webm, .gif, .mp3, .m4a, .wav]
    static let audioTargets: [FileFormat] = [.mp3, .m4a, .wav, .flac, .ogg, .opus]
    static let subtitleTargets: [FileFormat] = [.srt, .vtt, .txt]
    static let archiveTargets: [FileFormat] = [.zip]

    /// Formats currently runnable end-to-end in Phase 1 (native + ffmpeg + zip).
    static func isImplemented(from source: FileFormat, to target: FileFormat) -> Bool {
        guard source != target else { return false }
        switch source.category {
        case .image:
            return [.jpg, .png, .webp, .heic, .tiff, .avif, .gif, .pdf].contains(target)
        case .video:
            return [.mp4, .mov, .mkv, .webm, .gif, .mp3, .m4a, .wav].contains(target)
        case .audio:
            return [.mp3, .m4a, .wav, .flac, .ogg, .opus].contains(target)
        case .subtitle:
            return [.srt, .vtt, .txt].contains(target)
        case .archive:
            return source == .zip && target == .zip
        case .document:
            if source == .pdf {
                return [.png, .jpg, .txt].contains(target)
            }
            if source == .txt && target == .md { return true }
            if source == .md && target == .txt { return true }
            return false
        case .spreadsheet:
            return false
        case .unknown:
            return false
        }
    }

    static func targets(for source: FileFormat) -> [FileFormat] {
        let candidates: [FileFormat]
        switch source.category {
        case .image:
            candidates = imageTargets
        case .video:
            candidates = videoTargets
        case .audio:
            candidates = audioTargets
        case .subtitle:
            candidates = subtitleTargets
        case .archive:
            candidates = source == .rar ? [.zip] : []
        case .document:
            if source == .pdf {
                candidates = [.jpg, .png, .txt]
            } else if source == .txt {
                candidates = [.md]
            } else if source == .md {
                candidates = [.txt]
            } else {
                candidates = []
            }
        case .spreadsheet, .unknown:
            candidates = []
        }
        return candidates.filter { $0 != source && isImplemented(from: source, to: $0) }
    }

    static func commonTargets(for urls: [URL]) -> [FileFormat] {
        let formats = urls.compactMap { FileFormat.detect(from: $0) }
        guard !formats.isEmpty, formats.count == urls.count else { return [] }
        let uniqueSources = Array(Set(formats))
        guard let first = uniqueSources.first else { return [] }
        var intersection = Set(targets(for: first))
        for src in uniqueSources.dropFirst() {
            let t = Set(targets(for: src))
            // Allow converting mixed images to a common format, keeping exact intersection.
            intersection.formIntersection(t)
        }
        // Keep a stable display order.
        let ordered = targets(for: first)
        return ordered.filter { intersection.contains($0) }
    }
}

enum ToolID: String, CaseIterable, Identifiable {
    case compress
    case crop
    case annotate
    case redact
    case addBG
    case qr
    case metadata
    case trim
    case toGIF
    case snapshot
    case mergePDF
    case splitPDF
    case watermark
    case signature

    var id: String { rawValue }

    var label: String {
        switch self {
        case .compress: return "COMPRESS"
        case .crop: return "CROP"
        case .annotate: return "ANNOTATE"
        case .redact: return "REDACT"
        case .addBG: return "ADD BG"
        case .qr: return "QR"
        case .metadata: return "METADATA"
        case .trim: return "TRIM"
        case .toGIF: return "TO GIF"
        case .snapshot: return "SNAPSHOT"
        case .mergePDF: return "MERGE"
        case .splitPDF: return "SPLIT"
        case .watermark: return "WATERMARK"
        case .signature: return "SIGN"
        }
    }

    var iconName: String {
        switch self {
        case .compress: return "arrow.down.right.and.arrow.up.left"
        case .crop: return "crop"
        case .annotate: return "pencil.tip.crop.circle"
        case .redact: return "eye.slash"
        case .addBG: return "rectangle.on.rectangle"
        case .qr: return "qrcode.viewfinder"
        case .metadata: return "tag"
        case .trim: return "scissors"
        case .toGIF: return "photo.stack"
        case .snapshot: return "camera"
        case .mergePDF: return "doc.on.doc"
        case .splitPDF: return "rectangle.split.2x1"
        case .watermark: return "drop"
        case .signature: return "signature"
        }
    }

    static func tools(for urls: [URL]) -> [ToolID] {
        guard let first = urls.first, let fmt = FileFormat.detect(from: first) else {
            return [.metadata]
        }
        switch fmt.category {
        case .image:
            return [.compress, .metadata, .crop, .addBG, .qr, .annotate, .redact]
        case .video:
            return [.compress, .trim, .toGIF, .snapshot, .metadata]
        case .audio:
            return [.compress, .trim, .metadata]
        case .document where fmt == .pdf:
            return [.compress, .mergePDF, .splitPDF, .watermark, .redact, .signature]
        default:
            return [.compress, .metadata]
        }
    }
}

enum ActionID: String, CaseIterable, Identifiable {
    case float
    case airDrop
    case copy
    case move
    case copyPath
    case terminal

    var id: String { rawValue }

    var label: String {
        switch self {
        case .float: return "FLOAT"
        case .airDrop: return "AIRDROP"
        case .copy: return "COPY"
        case .move: return "MOVE"
        case .copyPath: return "COPY PATH"
        case .terminal: return "TERMINAL"
        }
    }

    var iconName: String {
        switch self {
        case .float: return "square.stack.3d.up"
        case .airDrop: return "antenna.radiowaves.left.and.right"
        case .copy: return "doc.on.clipboard"
        case .move: return "folder"
        case .copyPath: return "link"
        case .terminal: return "terminal"
        }
    }
}

struct WheelItem: Identifiable, Equatable {
    let id: String
    let label: String
    let iconName: String
    let payload: Payload

    enum Payload: Equatable {
        case convert(FileFormat)
        case tool(ToolID)
        case action(ActionID)
    }
}
