import CoreGraphics
import Foundation

/// Compact storage for a page's word boxes: one blob per page instead of one row per word.
///
/// The words themselves are not stored. They are re-derived by tokenizing the stored page
/// text with `Tokenizer`, whose output order matches the box order (see `align`). Each box is
/// quantized to 16-bit fixed point (1/65535 of the page, about 0.01 pt on a Letter page),
/// stored column by column, delta-encoded, split into high- and low-byte planes, and
/// compressed with LZFSE. That is about 3–5 bytes per word, against about 56 for a SQLite row.
enum BoxCodec {
    private static let rawFormat: UInt8 = 0
    private static let lzfseFormat: UInt8 = 1

    /// Pairs each token of the page text with its extracted box. Extractors normally produce
    /// exactly one box per token in the same order; when one was skipped or added, a short
    /// lookahead re-synchronizes, and tokens with no box get an empty rect (never highlighted).
    static func align(_ words: [WordBox], to tokens: [Tokenizer.Token]) -> [CGRect] {
        var out: [CGRect] = []
        out.reserveCapacity(tokens.count)
        var i = 0
        for token in tokens {
            var j = i
            while j < min(words.count, i + 4), words[j].token != token.normalized { j += 1 }
            if j < words.count, j < i + 4, words[j].token == token.normalized {
                out.append(words[j].rect)
                i = j + 1
            } else {
                out.append(.zero)
            }
        }
        return out
    }

    static func encode(_ rects: [CGRect]) -> Data {
        let n = rects.count
        guard n > 0 else { return Data([rawFormat]) }
        func q(_ v: CGFloat) -> UInt16 { UInt16((min(max(v, 0), 1) * 65535).rounded()) }

        // Columns x, y, w, h; each delta-encoded (wrapping), so runs of similar values become small.
        var values = [UInt16](repeating: 0, count: n * 4)
        for c in 0..<4 {
            var previous: UInt16 = 0
            for (i, r) in rects.enumerated() {
                let v = q([r.minX, r.minY, r.width, r.height][c])
                values[c * n + i] = v &- previous
                previous = v
            }
        }
        // Byte planes: all high bytes, then all low bytes (the high bytes are mostly 0x00/0xFF).
        var bytes = [UInt8](repeating: 0, count: n * 8)
        for (k, v) in values.enumerated() {
            bytes[k] = UInt8(v >> 8)
            bytes[n * 4 + k] = UInt8(v & 0xFF)
        }
        let planes = Data(bytes)
        if let packed = try? (planes as NSData).compressed(using: .lzfse) as Data, packed.count < planes.count {
            return Data([lzfseFormat]) + packed
        }
        return Data([rawFormat]) + planes
    }

    static func decode(_ data: Data, count n: Int) -> [CGRect] {
        guard n > 0, let format = data.first else { return [] }
        let payload = data.dropFirst()
        let planes: Data
        switch format {
        case lzfseFormat:
            guard let d = try? (Data(payload) as NSData).decompressed(using: .lzfse) as Data else { return [] }
            planes = d
        default:
            planes = Data(payload)
        }
        guard planes.count == n * 8 else { return [] }

        var values = [UInt16](repeating: 0, count: n * 4)
        planes.withUnsafeBytes { buf in
            for k in 0..<(n * 4) { values[k] = UInt16(buf[k]) << 8 | UInt16(buf[n * 4 + k]) }
        }
        for c in 0..<4 {
            var previous: UInt16 = 0
            for i in 0..<n {
                previous = previous &+ values[c * n + i]
                values[c * n + i] = previous
            }
        }
        return (0..<n).map { i in
            CGRect(x: CGFloat(values[i]) / 65535, y: CGFloat(values[n + i]) / 65535,
                   width: CGFloat(values[2 * n + i]) / 65535, height: CGFloat(values[3 * n + i]) / 65535)
        }
    }
}
