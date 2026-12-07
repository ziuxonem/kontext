import CoreGraphics
import Foundation
import ImageIO
import Vision

/// On-device OCR with Vision. Word boxes come back normalized with a bottom-left
/// origin, which is the storage convention, so they are stored unchanged.
public enum OCRExtractor {
    public enum Failure: Error { case unreadable(URL) }

    public struct Result: Sendable {
        public let text: String
        public let words: [WordBox]
    }

    public static func extract(_ url: URL) throws -> [ExtractedPage] {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil)
        else { throw Failure.unreadable(url) }
        let r = try recognize(image)
        return [ExtractedPage(number: 0, text: r.text, words: r.words, source: .ocr)]
    }

    public static func recognize(_ image: CGImage, languages: [String]? = nil) throws -> Result {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        if let languages { request.recognitionLanguages = languages }
        else { request.automaticallyDetectsLanguage = true }

        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])

        var lines: [String] = []
        var words: [WordBox] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let line = candidate.string
            lines.append(line)
            for token in Tokenizer.tokens(in: line) {
                guard let range = Range(token.range, in: line) else { continue }
                // Per-word box; fall back to the whole line if Vision can't split it.
                let rect = (try? candidate.boundingBox(for: range))?.boundingBox ?? observation.boundingBox
                words.append(WordBox(token: token.normalized, rect: rect))
            }
        }
        return Result(text: lines.joined(separator: "\n"), words: words)
    }
}
