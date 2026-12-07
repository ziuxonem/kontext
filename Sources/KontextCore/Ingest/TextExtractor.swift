import AppKit
import Foundation

/// Plain text, Markdown, CSV, RTF and HTML. Stored as one page with no word boxes;
/// the viewer highlights by tokenizing the stored text.
public enum TextExtractor {
    public static func extract(_ url: URL) throws -> [ExtractedPage] {
        let text: String
        switch url.pathExtension.lowercased() {
        case "rtf", "rtfd", "html", "htm":
            text = try NSAttributedString(url: url, options: [:], documentAttributes: nil).string
        default:
            text = decode(try Data(contentsOf: url))
        }
        return [ExtractedPage(number: 0, text: text, words: [], source: .plain)]
    }

    /// UTF-8 first, then encoding detection (UTF-16 with BOM, Windows-1252, …), then Latin-1,
    /// which accepts any byte sequence, so a text file never fails just because of its encoding.
    static func decode(_ data: Data) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        var converted: NSString?
        let detected = NSString.stringEncoding(for: data, encodingOptions: nil,
                                               convertedString: &converted, usedLossyConversion: nil)
        if detected != 0, let converted { return converted as String }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }
}
