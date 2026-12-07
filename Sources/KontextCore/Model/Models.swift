import CoreGraphics
import Foundation

public enum DocumentKind: String, Sendable {
    case pdf, image, text, email

    public init?(url: URL) {
        switch url.pathExtension.lowercased() {
        case "pdf": self = .pdf
        case "png", "jpg", "jpeg", "heic", "tif", "tiff", "gif", "bmp", "webp": self = .image
        case "eml", "emlx": self = .email
        case "txt", "md", "markdown", "rtf", "rtfd", "html", "htm", "csv", "json", "swift", "py":
            self = .text
        default: return nil
        }
    }
}

public struct Document: Identifiable, Hashable, Sendable {
    public let id: Int64
    public let path: String
    public let kind: DocumentKind
    public let title: String
    public let pageCount: Int
    /// Emails: "Sender · date".
    public var subtitle: String? = nil
    /// Emails: when sent (used to sort newest first).
    public var date: Date? = nil
    public var url: URL { URL(fileURLWithPath: path) }
}

/// What an extractor produced for one file.
public struct ExtractedDocument: Sendable {
    public var pages: [ExtractedPage]
    public var title: String? = nil
    public var subtitle: String? = nil
    public var date: Date? = nil
}

/// A word on a page with its box in normalized page coordinates:
/// 0–1 on each axis, origin bottom-left, relative to the page's media box.
/// Same convention as Vision, so OCR boxes are stored unchanged.
public struct WordBox: Hashable, Sendable {
    public let token: String     // normalized (see Tokenizer.normalize)
    public let rect: CGRect

    public init(token: String, rect: CGRect) {
        self.token = token
        self.rect = rect
    }
}

public enum TextSource: String, Sendable { case textLayer, ocr, plain }

/// Output of an extractor for one page, before it is stored.
public struct ExtractedPage: Sendable {
    public let number: Int       // 0-based
    public let text: String
    public let words: [WordBox]  // empty for plain-text documents
    public let source: TextSource
}

public struct SearchHit: Identifiable, Hashable, Sendable {
    public var id: String { "\(document.id)-\(pageNumber)" }
    public let document: Document
    public let pageNumber: Int
    /// Snippet with matches wrapped in `SearchHit.matchStart` / `matchEnd` markers.
    public let snippet: String
    public let score: Double

    public static let matchStart = "\u{2}"
    public static let matchEnd = "\u{3}"
}
