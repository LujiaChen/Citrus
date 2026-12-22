import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Every output is written to a hidden sibling first and renamed into place, so a failure,
/// cancel or quit never leaves a truncated file under the final name.
enum OutputFile {
    private static func partialURL(beside destination: URL) -> URL {
        let ext = destination.pathExtension
        let name = ".citrus-partial-\(UUID().uuidString.prefix(8))" + (ext.isEmpty ? "" : ".\(ext)")
        return destination.deletingLastPathComponent().appendingPathComponent(name)
    }

    /// `destination` is a name the caller already reserved.
    static func write(to destination: URL, allowEmpty: Bool = false, _ body: (URL) throws -> Void) throws {
        let partial = partialURL(beside: destination)
        ProcessRegistry.shared.addPartial(partial)
        var succeeded = false
        defer {
            try? FileManager.default.removeItem(at: partial)
            ProcessRegistry.shared.removePartial(partial)
            if !succeeded && size(of: destination) == 0 {
                try? FileManager.default.removeItem(at: destination)
            }
        }
        try body(partial)
        guard size(of: partial) > 0 || (allowEmpty && FileManager.default.fileExists(atPath: partial.path)) else {
            throw ConversionError.ioFailed("Nothing was produced for \(destination.lastPathComponent)")
        }
        guard rename(partial.path, destination.path) == 0 else {
            throw ConversionError.ioFailed("Could not save \(destination.lastPathComponent): \(String(cString: strerror(errno)))")
        }
        succeeded = true
    }

    /// Reserves a unique name next to `source`, then writes it.
    static func create(for source: URL, suffix: String, newExtension: String, _ body: (URL) throws -> Void) throws -> URL {
        let destination = try ConversionEngine.reserveUniqueOutputURL(for: source, newExtension: newExtension, suffix: suffix)
        try write(to: destination, body)
        return destination
    }

    /// Fills a hidden folder, then renames it to a unique name. Returns the final file URLs.
    static func createFolder(for source: URL, suffix: String, _ body: (URL) throws -> [String]) throws -> [URL] {
        let fm = FileManager.default
        let parent = source.deletingLastPathComponent()
        let partial = parent.appendingPathComponent(".citrus-partial-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: partial, withIntermediateDirectories: false)
        ProcessRegistry.shared.addPartial(partial)
        defer {
            try? fm.removeItem(at: partial)
            ProcessRegistry.shared.removePartial(partial)
        }
        let names = try body(partial)

        let base = source.deletingPathExtension().lastPathComponent + suffix
        for counter in 1..<10_000 {
            let folder = parent.appendingPathComponent(counter == 1 ? base : "\(base) (\(counter))", isDirectory: true)
            if fm.fileExists(atPath: folder.path) { continue }
            try fm.moveItem(at: partial, to: folder)
            return names.map { folder.appendingPathComponent($0) }
        }
        throw ConversionError.ioFailed("Could not allocate a unique output folder for \(source.lastPathComponent)")
    }

    static func writeImage(_ image: CGImage, type: UTType, to url: URL, properties: [CFString: Any] = [:]) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw ConversionError.ioFailed("Unsupported output format: .\(url.pathExtension)")
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ConversionError.ioFailed("Could not write \(url.pathExtension.uppercased()) image")
        }
    }

    private static func size(of url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0
    }
}
