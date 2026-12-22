import Foundation

enum TextDecoding {
    /// UTF-8 and UTF-16 first, then Foundation's detector over the common legacy encodings.
    static func string(from data: Data) -> String {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
           let text = String(data: data, encoding: .utf16) {
            return text
        }
        if let text = String(data: data, encoding: .utf8) {
            return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        }
        func encoding(_ value: CFStringEncodings) -> UInt {
            CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(value.rawValue))
        }
        let candidates: [UInt] = [
            encoding(.GB_18030_2000), encoding(.big5), String.Encoding.shiftJIS.rawValue,
            encoding(.EUC_KR), String.Encoding.windowsCP1252.rawValue, String.Encoding.windowsCP1251.rawValue
        ]
        var converted: NSString?
        var lossy: ObjCBool = false
        _ = NSString.stringEncoding(
            for: data,
            encodingOptions: [.suggestedEncodingsKey: candidates, .allowLossyKey: false],
            convertedString: &converted,
            usedLossyConversion: &lossy
        )
        return (converted as String?) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }
}
