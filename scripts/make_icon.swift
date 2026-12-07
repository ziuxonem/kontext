// Draws the Kontext app icon: writes Resources/AppIcon.icns and pics/icon.png (for the README).
// Usage: swift scripts/make_icon.swift   (run from the repo root)
import AppKit

// "Keyword in context": lines of text run edge to edge; a yellow lens makes one word glow.
func drawIcon(size: CGFloat) -> NSBitmapImageRep {
    let px = Int(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: size / 1024, y: size / 1024)   // draw on a 1024 grid
    let space = CGColorSpaceCreateDeviceRGB()

    func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: a)
    }
    func bar(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ c: CGColor) {
        ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h),
                           cornerWidth: h / 2, cornerHeight: h / 2, transform: nil))
        ctx.setFillColor(c)
        ctx.fillPath()
    }

    // Background tile (macOS icon grid: 824pt body, ~185pt corner radius), soft shadow.
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                      cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.35))
    ctx.addPath(tile); ctx.setFillColor(rgb(0)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tile); ctx.clip()
    let bg = CGGradient(colorsSpace: space, colors: [rgb(0x1C2233), rgb(0x0B0F1A)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // Dim lines of text running past the edges: the context.
    let rows: [[CGFloat]] = [[120, 90, 160, 70, 140], [80, 150, 110, 130, 90], [140, 60, 120, 150, 100],
                             [100, 130, 80, 140, 120], [130, 90, 150, 70, 130], [90, 140, 100, 120, 110]]
    for (r, words) in rows.enumerated() {
        var x: CGFloat = 60 - CGFloat(r % 2) * 60
        let y = 790 - CGFloat(r) * 92
        for w in words + words {
            bar(x, y, w, 30, rgb(0x5A6480, 0.55))
            x += w + 26
        }
    }

    // The lens: inside it the page is bright and one word is highlighted.
    let c = CGPoint(x: 512, y: 512), rad: CGFloat = 215
    let lens = CGRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2)
    ctx.saveGState()
    ctx.addEllipse(in: lens); ctx.clip()
    ctx.setFillColor(rgb(0xF7F4EC)); ctx.fill(lens)
    bar(300, 600, 170, 46, rgb(0x9AA0AE)); bar(500, 600, 230, 46, rgb(0x9AA0AE))
    bar(270, 488, 120, 50, rgb(0x9AA0AE))
    ctx.addPath(CGPath(roundedRect: CGRect(x: 412, y: 474, width: 230, height: 78), cornerWidth: 16, cornerHeight: 16, transform: nil))
    ctx.setFillColor(rgb(0xFFD23F)); ctx.fillPath()
    bar(434, 494, 186, 40, rgb(0x2B2F3A))
    bar(665, 488, 120, 50, rgb(0x9AA0AE))
    bar(290, 376, 210, 46, rgb(0x9AA0AE)); bar(530, 376, 160, 46, rgb(0x9AA0AE))
    ctx.restoreGState()
    ctx.setLineWidth(30)
    ctx.setStrokeColor(rgb(0xFFD23F))
    ctx.addEllipse(in: lens); ctx.strokePath()
    ctx.restoreGState()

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
