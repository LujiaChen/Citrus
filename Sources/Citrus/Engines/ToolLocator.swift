import Foundation
import AppKit

enum ToolLocator {
    private static let searchPaths = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/usr/bin",
        "/bin"
    ]

    private static let lock = NSLock()
    private static var cache: [String: String] = [:]
    private static var missingCache: [String: Date] = [:]
    private static let negativeCacheTTL: TimeInterval = 30.0

    static func invalidateMissingCache() {
        lock.lock()
        missingCache.removeAll()
        lock.unlock()
    }

    static func find(_ name: String) -> String? {
        let now = Date()
        lock.lock()
        if let hit = cache[name] {
            if FileManager.default.isExecutableFile(atPath: hit) {
                lock.unlock()
                return hit
            }
            cache.removeValue(forKey: name)
        }
        if let missedAt = missingCache[name], now.timeIntervalSince(missedAt) < negativeCacheTTL {
            lock.unlock()
            return nil
        }
        missingCache.removeValue(forKey: name)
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
            missingCache.removeValue(forKey: name)
        } else {
            missingCache[name] = now
        }
        lock.unlock()
        return found
    }

    static var ffmpeg: String? { find("ffmpeg") }
    static var ffprobe: String? { find("ffprobe") }
    static var exiftool: String? { find("exiftool") }
    static var unar: String? { find("unar") }
    static var pandoc: String? { find("pandoc") }
    private static func cachedLookup(key: String, resolver: () -> String?, validator: (String) -> Bool) -> String? {
        let now = Date()
        lock.lock()
        if let hit = cache[key] {
            if validator(hit) {
                lock.unlock()
                return hit
            }
            cache.removeValue(forKey: key)
        }
        if let missedAt = missingCache[key], now.timeIntervalSince(missedAt) < negativeCacheTTL {
            lock.unlock()
            return nil
        }
        missingCache.removeValue(forKey: key)
        lock.unlock()

        let found = resolver()
        lock.lock()
        if let found {
            cache[key] = found
            missingCache.removeValue(forKey: key)
        } else {
            missingCache[key] = now
        }
        lock.unlock()
        return found
    }

    static var libreOffice: String? {
        cachedLookup(
            key: "__app_libreoffice",
            resolver: {
                let path = "/Applications/LibreOffice.app/Contents/MacOS/soffice"
                return FileManager.default.isExecutableFile(atPath: path) ? path : nil
            },
            validator: { FileManager.default.isExecutableFile(atPath: $0) }
        )
    }

    static var pagesApp: String? {
        cachedLookup(
            key: "__app_pages",
            resolver: {
                for bid in ["com.apple.iWork.Pages", "com.apple.Pages"] {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                        return url.path
                    }
                }
                let candidates = [
                    "/Applications/Pages.app",
                    "/Applications/Pages Creator Studio.app"
                ]
                return candidates.first { FileManager.default.fileExists(atPath: $0) }
            },
            validator: { FileManager.default.fileExists(atPath: $0) }
        )
    }
}
