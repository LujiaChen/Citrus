import Foundation

struct MediaStream: Sendable {
    let index: Int
    let type: String
    let codec: String
    let pixelFormat: String
    let colorTransfer: String
    let isAttachedPicture: Bool
}

struct MediaInfo: Sendable {
    let streams: [MediaStream]

    var videos: [MediaStream] { streams.filter { $0.type == "video" && !$0.isAttachedPicture } }
    var audios: [MediaStream] { streams.filter { $0.type == "audio" } }
    var subtitles: [MediaStream] { streams.filter { $0.type == "subtitle" } }
    var attachments: [MediaStream] { streams.filter { $0.type == "attachment" } }
    var attachedPictures: [MediaStream] { streams.filter(\.isAttachedPicture) }

    var isHDR: Bool {
        videos.contains { $0.colorTransfer == "smpte2084" || $0.colorTransfer == "arib-std-b67" }
    }

    /// More than 8 bits per component.
    var isDeepColor: Bool {
        videos.contains { s in ["p10", "p010", "p12", "p012"].contains { s.pixelFormat.contains($0) } }
    }
}

enum MediaProbe {
    /// Returns nil when ffprobe is unavailable or cannot read the file.
    static func probe(_ url: URL) -> MediaInfo? {
        guard let ffprobe = ToolLocator.ffprobe else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffprobe)
        proc.arguments = [
            "-v", "error",
            "-show_entries", "stream=index,codec_type,codec_name,pix_fmt,color_transfer:stream_disposition=attached_pic",
            "-of", "json", url.path
        ]
        proc.standardInput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        let out = Pipe()
        proc.standardOutput = out
        guard (try? proc.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let raw = root["streams"] as? [[String: Any]], !raw.isEmpty else {
            return nil
        }
        return MediaInfo(streams: raw.map { s in
            let disposition = s["disposition"] as? [String: Any]
            return MediaStream(
                index: (s["index"] as? Int) ?? 0,
                type: (s["codec_type"] as? String) ?? "",
                codec: ((s["codec_name"] as? String) ?? "").lowercased(),
                pixelFormat: (s["pix_fmt"] as? String) ?? "",
                colorTransfer: (s["color_transfer"] as? String) ?? "",
                isAttachedPicture: (disposition?["attached_pic"] as? Int) == 1
            )
        })
    }
}
