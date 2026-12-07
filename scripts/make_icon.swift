// Draws the Kontext app icon: writes Resources/AppIcon.icns and pics/icon.png (for the README).
// Usage: swift scripts/make_icon.swift   (run from the repo root)
import AppKit

func drawIcon(size: CGFloat) -> NSBitmapImageRep {
    let px = Int(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: size / 1024, y: size / 1024)   // draw on a 1024 grid

    // Background tile (macOS icon grid: 824pt body, ~185pt corner radius), soft shadow.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tile = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    ctx.addPath(tile)
    ctx.setFillColor(NSColor.black.cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tile)
    ctx.clip()
    let bg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
        NSColor(srgbRed: 0.33, green: 0.30, blue: 0.86, alpha: 1).cgColor,   // indigo (top)
        NSColor(srgbRed: 0.07, green: 0.62, blue: 0.72, alpha: 1).cgColor,   // teal (bottom)
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()

    // Document sheet.
    let sheet = CGRect(x: 250, y: 215, width: 430, height: 560)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    ctx.addPath(CGPath(roundedRect: sheet, cornerWidth: 36, cornerHeight: 36, transform: nil))
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Text lines; the third one is highlighted, as a search match would be.
    let lineColor = NSColor(white: 0.78, alpha: 1).cgColor
    let lines: [(y: CGFloat, w: CGFloat)] = [(680, 330), (620, 290), (560, 250), (500, 320), (440, 200), (380, 270), (320, 180)]
    for (i, l) in lines.enumerated() {
        let rect = CGRect(x: 300, y: l.y, width: l.w, height: 26)
        if i == 2 {
            ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: -14, dy: -12), cornerWidth: 10, cornerHeight: 10, transform: nil))
            ctx.setFillColor(NSColor(srgbRed: 1.0, green: 0.83, blue: 0.2, alpha: 1).cgColor)
            ctx.fillPath()
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 13, cornerHeight: 13, transform: nil))
            ctx.setFillColor(NSColor(white: 0.35, alpha: 1).cgColor)
        } else {
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 13, cornerHeight: 13, transform: nil))
            ctx.setFillColor(lineColor)
        }
        ctx.fillPath()
    }

    // Magnifying glass over the lower right.
    let center = CGPoint(x: 640, y: 380), radius: CGFloat = 130
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 20, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    // handle
    ctx.setLineCap(.round)
    ctx.setLineWidth(70)
    ctx.setStrokeColor(NSColor(white: 0.15, alpha: 1).cgColor)
    let angle = -CGFloat.pi / 4
    let start = CGPoint(x: center.x + cos(angle) * (radius + 20), y: center.y + sin(angle) * (radius + 20))
    let end = CGPoint(x: center.x + cos(angle) * (radius + 135), y: center.y + sin(angle) * (radius + 135))
    ctx.move(to: start); ctx.addLine(to: end); ctx.strokePath()
    // lens glass + rim
    ctx.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    ctx.setFillColor(NSColor(srgbRed: 0.85, green: 0.95, blue: 1.0, alpha: 0.35).cgColor)
    ctx.fillPath()
    ctx.restoreGState()
    ctx.setLineWidth(38)
    ctx.setStrokeColor(NSColor(white: 0.15, alpha: 1).cgColor)
    ctx.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    ctx.strokePath()
    // glint
    ctx.setLineWidth(16)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.8).cgColor)
    ctx.addArc(center: center, radius: radius - 45, startAngle: .pi * 0.6, endAngle: .pi * 0.9, clockwise: false)
    ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        let png = drawIcon(size: CGFloat(base * scale)).representation(using: .png, properties: [:])!
        try png.write(to: iconset.appendingPathComponent(name))
    }
}
try fm.createDirectory(atPath: "Resources", withIntermediateDirectories: true)
try fm.createDirectory(atPath: "pics", withIntermediateDirectories: true)
try drawIcon(size: 512).representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: "pics/icon.png"))

let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try p.run()
p.waitUntilExit()
print(p.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns" : "iconutil failed")
