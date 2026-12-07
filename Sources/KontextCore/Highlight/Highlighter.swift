import CoreGraphics
import Foundation

/// Finds where query terms occur in a token sequence.
public enum PhraseMatcher {
    /// Returns index ranges into `tokens` for every occurrence of every term.
    public static func match(_ terms: [ParsedQuery.Term], in tokens: [String]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        for term in terms {
            switch term {
            case .word(let w, let prefix):
                for (i, t) in tokens.enumerated() where prefix ? t.hasPrefix(w) : t == w {
                    out.append(i..<i + 1)
                }
            case .phrase(let ws):
                guard !ws.isEmpty, tokens.count >= ws.count else { continue }
                for i in 0...(tokens.count - ws.count) where tokens[i..<i + ws.count].elementsEqual(ws) {
                    out.append(i..<i + ws.count)
                }
            }
        }
        return out
    }
}

extension Database {
    /// Rectangles to highlight on one page, in normalized page coordinates
    /// (0–1, bottom-left origin, media box). Only the page on screen is ever asked for.
    public func highlightRects(documentId: Int64, pageNumber: Int, query: ParsedQuery) throws -> [CGRect] {
        guard !query.highlightTerms.isEmpty else { return [] }
        let words = try words(documentId: documentId, pageNumber: pageNumber)
        return PhraseMatcher.match(query.highlightTerms, in: words.map(\.token))
            .flatMap { range in words[range].map(\.rect) }
    }
}

public enum TextHighlighter {
    /// UTF-16 ranges to highlight in plain text (documents without word boxes).
    public static func ranges(in text: String, query: ParsedQuery) -> [NSRange] {
        let tokens = Tokenizer.tokens(in: text)
        return PhraseMatcher.match(query.highlightTerms, in: tokens.map(\.normalized)).map { r in
            let first = tokens[r.lowerBound].range, last = tokens[r.upperBound - 1].range
            return NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        }
    }
}

extension CGRect {
    /// Converts a normalized rect to page space for a given page box.
    public func denormalized(in box: CGRect) -> CGRect {
        CGRect(x: box.minX + minX * box.width, y: box.minY + minY * box.height,
               width: width * box.width, height: height * box.height)
    }
}
