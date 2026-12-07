import CoreGraphics
import Foundation
import PDFKit

/// Extracts text and word boxes from each PDF page. Pages without a text layer
/// (scans) are rendered and sent through OCR.
public enum PDFExtractor {
    public enum Failure: Error { case unreadable(URL) }

    public static func extract(_ url: URL, ocrIfNeeded: Bool = true) throws -> [ExtractedPage] {
        guard let doc = PDFDocument(url: url) else { throw Failure.unreadable(url) }
        var pages: [ExtractedPage] = []
        pages.reserveCapacity(doc.pageCount)
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            let text = page.string ?? ""
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, ocrIfNeeded,
               let image = render(page) {
                let ocr = try OCRExtractor.recognize(image)
                pages.append(ExtractedPage(number: i, text: ocr.text, words: ocr.words, source: .ocr))
            } else {
                pages.append(ExtractedPage(number: i, text: text, words: wordBoxes(page, text: text),
                                           source: .textLayer))
            }
        }
        return pages
    }

    /// Maps each token of the page text to its rectangle via PDFKit selections.
    static func wordBoxes(_ page: PDFPage, text: String) -> [WordBox] {
        let box = page.bounds(for: .mediaBox)
        guard box.width > 0, box.height > 0 else { return [] }
        return Tokenizer.tokens(in: text).compactMap { token in
            guard let sel = page.selection(for: token.range) else { return nil }
            let r = sel.bounds(for: page)
            guard !r.isEmpty else { return nil }
            return WordBox(token: token.normalized, rect: CGRect(
                x: (r.minX - box.minX) / box.width, y: (r.minY - box.minY) / box.height,
                width: r.width / box.width, height: r.height / box.height))
        }
    }

    /// Renders the unrotated media box, so OCR boxes share the text layer's coordinate space.
    static func render(_ page: PDFPage, scale: CGFloat = 2.5) -> CGImage? {
        guard let cgPage = page.pageRef else { return nil }
        let box = page.bounds(for: .mediaBox)
        let w = Int(box.width * scale), h = Int(box.height * scale)
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -box.minX, y: -box.minY)
        ctx.drawPDFPage(cgPage)
        return ctx.makeImage()
    }
}
