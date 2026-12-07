import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Renders a page (or image) to JPEG with search highlights painted in, for the web viewer.
/// Highlights use the same normalized, bottom-left, media-box coordinates as the index.
enum PageRenderer {
    static func jpeg(_ doc: Document, page: Int, highlights: [CGRect], width: Int) -> Data? {
        let source: (image: CGImage?, draw: ((CGContext, CGSize) -> Void)?, size: CGSize)
        switch doc.kind {
        case .pdf:
            guard let pdf = PDFDocument(url: doc.url), let p = pdf.page(at: page), let cg = p.pageRef else { return nil }
            let box = p.bounds(for: .mediaBox)
            source = (nil, { ctx, size in
                ctx.saveGState()
                ctx.scaleBy(x: size.width / box.width, y: size.height / box.height)
                ctx.translateBy(x: -box.minX, y: -box.minY)
                ctx.drawPDFPage(cg)
                ctx.restoreGState()
            }, box.size)
        case .image:
            guard let src = CGImageSourceCreateWithURL(doc.url as CFURL, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
            source = (img, nil, CGSize(width: img.width, height: img.height))
        case .text, .email:
            return nil
        }
        guard source.size.width > 0, source.size.height > 0 else { return nil }

        // Don't upscale images beyond their own resolution.
        let w = doc.kind == .image ? min(width, Int(source.size.width)) : width
        let h = max(1, Int((CGFloat(w) * source.size.height / source.size.width).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let size = CGSize(width: w, height: h)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.interpolationQuality = .high
        if let img = source.image { ctx.draw(img, in: CGRect(origin: .zero, size: size)) }
        source.draw?(ctx, size)

        // Highlights: multiply blend keeps the text readable through the yellow.
        ctx.setBlendMode(.multiply)
        ctx.setFillColor(CGColor(red: 1, green: 0.85, blue: 0.1, alpha: 0.85))
        for r in highlights {
            let px = CGRect(x: r.minX * size.width, y: r.minY * size.height,
                            width: r.width * size.width, height: r.height * size.height).insetBy(dx: -1.5, dy: -1)
            ctx.fill(px)
        }

        guard let image = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
