import Foundation

/// One tokenizer used everywhere (word table, query terms, plain-text highlighting), so
/// tokens line up across the system. It approximates FTS5's `unicode61 remove_diacritics 2`:
/// runs of letters, digits and combining marks; case- and diacritic-folded.
public enum Tokenizer {
    public struct Token: Hashable, Sendable {
        public let normalized: String
        public let range: NSRange   // UTF-16 range in the source string
    }

    private static let regex = try! NSRegularExpression(pattern: "[\\p{L}\\p{N}\\p{M}]+")

    public static func tokens(in text: String) -> [Token] {
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            Token(normalized: normalize(ns.substring(with: $0.range)), range: $0.range)
        }
    }

    /// Lowercase and strip diacritics, like FTS5's unicode61 tokenizer. Not `.caseInsensitive`
    /// folding: that also expands "ß" to "ss", which the index doesn't, so "Straße" never matched.
    public static func normalize(_ s: String) -> String {
        s.lowercased().folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
