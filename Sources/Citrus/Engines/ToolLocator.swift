import Foundation

enum ToolLocator {
    private static let searchPaths = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/usr/bin",
        "/bin"
    ]

    static func find(_ name: String) -> String? {
        let fm = FileManager.default
        for dir in searchPaths {
            let candidate = "\(dir)/\(name)"
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    static var ffmpeg: String? { find("ffmpeg") }
    static var ffprobe: String? { find("ffprobe") }
    static var exiftool: String? { find("exiftool") }
    static var unar: String? { find("unar") }
    static var pandoc: String? { find("pandoc") }
    static var libreOffice: String? {
        let path = "/Applications/LibreOffice.app/Contents/MacOS/soffice"
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }
}
