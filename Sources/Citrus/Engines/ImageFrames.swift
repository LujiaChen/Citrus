import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Rewrites every frame of an animated GIF, APNG or multipage TIFF, keeping timing and loop count.
enum ImageFrames {
    static func canRewrite(_ format: FileFormat) -> Bool {
        format == .gif || format == .png || format == .tiff
    }

    static func rewrite(
        _ source: CGImageSource,
        as type: UTType,
        to url: URL,
        transform: (CGImage) -> CGImage = { $0 }
    ) throws {
        let count = CGImageSourceGetCount(source)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, count, nil) else {
            throw ConversionError.ioFailed("Could not create animated image")
        }
        let container = (CGImageSourceCopyProperties(source, nil) as? [CFString: Any]) ?? [:]
        var fileProperties: [CFString: Any] = [:]
        for key in [kCGImagePropertyGIFDictionary, kCGImagePropertyPNGDictionary] {
            if let loop = (container[key] as? [CFString: Any])?.filter({
                $0.key == kCGImagePropertyGIFLoopCount || $0.key == kCGImagePropertyAPNGLoopCount
            }), !loop.isEmpty {
                fileProperties[key] = loop
            }
        }
        CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)

        for index in 0..<count {
            try autoreleasepool {
                guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else {
                    throw ConversionError.ioFailed("Could not decode frame \(index + 1)")
                }
                let original = (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]) ?? [:]
                var frame: [CFString: Any] = [:]
                if let gif = original[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
                    frame[kCGImagePropertyGIFDictionary] = gif.filter {
                        $0.key == kCGImagePropertyGIFDelayTime || $0.key == kCGImagePropertyGIFUnclampedDelayTime
                    }
                }
                if let png = original[kCGImagePropertyPNGDictionary] as? [CFString: Any] {
                    frame[kCGImagePropertyPNGDictionary] = png.filter {
                        $0.key == kCGImagePropertyAPNGDelayTime || $0.key == kCGImagePropertyAPNGUnclampedDelayTime
                    }
                }
                if type == .tiff {
                    frame[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFCompression: 5] // LZW
                    frame[kCGImagePropertyOrientation] = original[kCGImagePropertyOrientation]
                }
                CGImageDestinationAddImage(destination, transform(image), frame as CFDictionary)
            }
        }
        guard CGImageDestinationFinalize(destination) else {
            throw ConversionError.ioFailed("Failed to write animated image")
        }
    }
}
