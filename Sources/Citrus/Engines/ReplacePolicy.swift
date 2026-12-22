import Foundation
import ImageIO
import CoreGraphics
import PDFKit

/// Decides whether "Replace original files" may trash a source. This is an allowlist:
/// anything not proven to carry the whole source across keeps the original.
enum ReplacePolicy {
    static func canReplace(source: URL, target: FileFormat, outputs: [URL]) -> Bool {
        guard let format = FileFormat.detect(from: source),
              outputs.count == 1, let output = outputs.first else { return false }

        switch (format, target) {
        case (.txt, .md), (.md, .txt), (.csv, .xlsx), (.rar, .zip), (.srt, .vtt):
            return true
        default:
            break
        }

        if format == .tiff, target == .pdf,
           let src = CGImageSourceCreateWithURL(source as CFURL, nil), CGImageSourceGetCount(src) > 1 {
            return PDFDocument(url: output)?.pageCount == CGImageSourceGetCount(src)
        }

        switch format.category {
        case .image:
            // SVG is vector and GIF output is a 256-colour quantisation.
            guard format != .svg, target != .gif,
                  target.category == .image || target == .pdf,
                  let src = CGImageSourceCreateWithURL(source as CFURL, nil),
                  CGImageSourceGetCount(src) == 1 else { return false }
            return target != .jpg || !hasTransparency(src)

        case .video:
            guard target.category == .video,
                  let before = MediaProbe.probe(source),
                  let after = MediaProbe.probe(output) else { return false }
            return after.videos.count >= before.videos.count
                && after.audios.count >= before.audios.count
                && after.subtitles.count >= before.subtitles.count
                && after.attachments.count >= before.attachments.count
                && after.attachedPictures.count >= before.attachedPictures.count
                && (!before.isDeepColor || after.isDeepColor)
                && (!before.isHDR || after.isHDR)

        case .audio:
            guard target.category == .audio,
                  let before = MediaProbe.probe(source),
                  let after = MediaProbe.probe(output) else { return false }
            return after.audios.count >= before.audios.count
                && after.attachedPictures.count >= before.attachedPictures.count

        default:
            return false
        }
    }

    /// True when any pixel is actually see-through (an unused alpha channel does not count).
    private static func hasTransparency(_ src: CGImageSource) -> Bool {
        guard let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return true }
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            break
        }
        let width = image.width, height = image.height
        var alpha = [UInt8](repeating: 0, count: width * height)
        let drawn = alpha.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(
                data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
            ) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return !drawn || alpha.contains { $0 < 255 }
    }
}
