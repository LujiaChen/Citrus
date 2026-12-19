import Foundation

enum ToolLocator {
    private static let searchPaths = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/usr/bin",
        "/bin"
    ]

    private static let lock = NSLock()
    private static var cache: [String: String] = [:]
    private static var missingCache: Set<String> = []

    static func find(_ name: String) -> String? {
        lock.lock()
        if let hit = cache[name] {
            lock.unlock()
            return hit
        }
        if missingCache.contains(name) {
            lock.unlock()
            return nil
        }
        lock.unlock()

        let fm = FileManager.default
        var found: String?
        for dir in searchPaths {
            let candidate = "\(dir)/\(name)"
            if fm.isExecutableFile(atPath: candidate) {
                found = candidate
                break
            }
        }

        lock.lock()
        if let found {
            cache[name] = found
        } else {
            missingCache.insert(name)
        }
        lock.unlock()
        return found
    }

    static var ffmpeg: String? { find("ffmpeg") }
    static var ffprobe: String? { find("ffprobe") }
    static var exiftool: String? { find("exiftool") }
    static var unar: String? { find("unar") }
    static var pandoc: String? { find("pandoc") }
    static let libreOffice: String? = {
        let path = "/Applications/LibreOffice.app/Contents/MacOS/soffice"
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }()
}
