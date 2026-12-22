import Foundation

struct MediaStream: Sendable {
    let index: Int
    let type: String
    let codec: String
    let pixelFormat: String
    let colorTransfer: String
    let colorPrimaries: String
    let colorSpace: String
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

    /// Subtitle streams that are text, so they can be rewritten for another container.
    var textSubtitles: [MediaStream] {
        subtitles.filter { ["subrip", "ass", "ssa", "mov_text", "webvtt", "text"].contains($0.codec) }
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
        let arguments = [
            "-v", "error",
            "-show_entries", "stream=index,codec_type,codec_name,pix_fmt,color_transfer,color_primaries,color_space:stream_disposition=attached_pic",
            "-of", "json", url.path
        ]
        guard let data = ProcessRegistry.shared.capture(executable: ffprobe, arguments: arguments),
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
                colorPrimaries: (s["color_primaries"] as? String) ?? "",
                colorSpace: (s["color_space"] as? String) ?? "",
                isAttachedPicture: (disposition?["attached_pic"] as? Int) == 1
            )
        })
    }
}
