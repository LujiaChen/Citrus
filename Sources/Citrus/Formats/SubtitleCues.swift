import Foundation

struct SubtitleCue {
    /// `HH:MM:SS,mmm`
    let start: String
    let end: String
    let lines: [String]
}

/// Reads SRT and WebVTT. Headers, NOTE/STYLE blocks, cue identifiers and cue settings are dropped.
enum SubtitleCues {
    private static let timing = try! NSRegularExpression(
        pattern: #"^\s*((?:\d+:)?\d{1,2}:\d{2}[.,]\d{3})\s*-->\s*((?:\d+:)?\d{1,2}:\d{2}[.,]\d{3})"#
    )

    static func parse(_ content: String) -> [SubtitleCue] {
        let lines = content.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        func times(_ line: String) -> (String, String)? {
            let range = NSRange(line.startIndex..., in: line)
            guard let match = timing.firstMatch(in: line, range: range),
                  let a = Range(match.range(at: 1), in: line),
                  let b = Range(match.range(at: 2), in: line) else { return nil }
            return (normalize(String(line[a])), normalize(String(line[b])))
        }

        var cues: [SubtitleCue] = []
        var index = 0
        while index < lines.count {
            guard let (start, end) = times(lines[index]) else { index += 1; continue }
            index += 1
            var text: [String] = []
            while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                if times(lines[index]) != nil {
                    // No blank line between cues: the line before was the next cue's number.
                    if let last = text.last, !last.isEmpty, last.allSatisfy(\.isNumber) { text.removeLast() }
                    break
                }
                text.append(lines[index])
                index += 1
            }
            let cleaned = text.map(clean).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            if !cleaned.isEmpty { cues.append(SubtitleCue(start: start, end: end, lines: cleaned)) }
        }
        return cues
    }

    static func srt(_ cues: [SubtitleCue]) -> String {
        cues.enumerated().map { number, cue in
            "\(number + 1)\n\(cue.start) --> \(cue.end)\n\(cue.lines.joined(separator: "\n"))\n"
        }.joined(separator: "\n")
    }

    static func plainText(_ cues: [SubtitleCue]) -> String {
        cues.flatMap(\.lines)
            .map { $0.replacingOccurrences(of: #"</?[ibu]>"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
    }

    private static func normalize(_ time: String) -> String {
        var parts = time.replacingOccurrences(of: ".", with: ",").components(separatedBy: ":")
        if parts.count == 2 { parts.insert("00", at: 0) }
        if parts[0].count < 2 { parts[0] = "0" + parts[0] }
        return parts.joined(separator: ":")
    }

    /// Removes WebVTT-only tags (voice, class, karaoke timestamps) and decodes entities.
    private static func clean(_ line: String) -> String {
        var text = line.replacingOccurrences(of: #"<(?!/?[ibu]>)[^>]*>"#, with: "", options: .regularExpression)
        for (entity, value) in [("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&lrm;", ""), ("&rlm;", ""), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        return text
    }
}
