import Foundation

enum DebugLog {
    private static let maxLogBytes: UInt64 = 1_048_576 // 1 MB
    private static let queue = DispatchQueue(label: "com.lukechen.citrus.log", qos: .utility)
    private static let formatter = ISO8601DateFormatter()
    private static var fileHandle: FileHandle?

    private static let logURL: URL = {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Logs/Citrus/debug.log")
    }()

    static func write(_ message: String) {
        queue.async {
            let timestamp = formatter.string(from: Date())
            let line = "[\(timestamp)] \(message)\n"
            guard let data = line.data(using: .utf8) else { return }

            let fm = FileManager.default
            if let attrs = try? fm.attributesOfItem(atPath: logURL.path),
               let size = attrs[.size] as? UInt64,
               size > maxLogBytes {
                try? fileHandle?.close()
                fileHandle = nil
                let rotatedURL = logURL.appendingPathExtension("old")
                try? fm.removeItem(at: rotatedURL)
                try? fm.moveItem(at: logURL, to: rotatedURL)
            }

            if fileHandle == nil {
                if !fm.fileExists(atPath: logURL.path) {
                    let dir = logURL.deletingLastPathComponent()
                    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    fm.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
                } else {
                    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: logURL.path)
                }
                fileHandle = try? FileHandle(forWritingTo: logURL)
                _ = try? fileHandle?.seekToEnd()
            }

            if let handle = fileHandle {
                do {
                    try handle.write(contentsOf: data)
                } catch {
                    try? handle.close()
                    fileHandle = nil
                }
            }
        }
    }
}
