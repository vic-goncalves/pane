// Renders the app icon into an .iconset directory: swift make-icon.swift <output.iconset>
// A paper-white squircle holding a framed screenshot on a soft gradient, marked by ink crop corners.
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}
func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}
func fillGradient(_ ctx: CGContext, _ path: CGPath, _ colors: [CGColor], from: CGPoint, to: CGPoint) {
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let g = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

func render(_ px: Int) -> Data {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    let ink = rgb(0x1F1E1C)

    // Body: the standard macOS icon grid (824pt squircle, centered).
    let body = rounded(CGRect(x: 100, y: 100, width: 824, height: 824), 186)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: CGColor(gray: 0, alpha: 0.28))
    ctx.addPath(body)
    ctx.setFillColor(rgb(0xFFFFFF))
    ctx.fillPath()
    ctx.restoreGState()
    fillGradient(ctx, body, [rgb(0xFFFFFF), rgb(0xF1EFEB)], from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))
    ctx.addPath(rounded(CGRect(x: 102, y: 102, width: 820, height: 820), 184))
    ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.07))
    ctx.setLineWidth(4)
    ctx.strokePath()

    // The framed screenshot: a gradient backdrop with a window floating on it.
    let backdrop = CGRect(x: 262, y: 292, width: 500, height: 440)
    let backdropPath = rounded(backdrop, 40)
    fillGradient(ctx, backdropPath, [rgb(0x8EA7FF), rgb(0xB79CF5), rgb(0xF5A9C4)],
                 from: CGPoint(x: backdrop.minX, y: backdrop.maxY), to: CGPoint(x: backdrop.maxX, y: backdrop.minY))

    let win = backdrop.insetBy(dx: 62, dy: 70).offsetBy(dx: 0, dy: -4)
    let winPath = rounded(win, 20)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: rgb(0x2A1F5C, 0.35))
    ctx.addPath(winPath)
    ctx.setFillColor(rgb(0xFFFFFF))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(winPath)
    ctx.clip()
    ctx.setFillColor(rgb(0xF4F3F1))
    ctx.fill(CGRect(x: win.minX, y: win.maxY - 46, width: win.width, height: 46))
    for (i, c) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() {
        ctx.setFillColor(rgb(UInt32(c)))
        ctx.fillEllipse(in: CGRect(x: win.minX + 22 + CGFloat(i) * 30, y: win.maxY - 31, width: 17, height: 17))
    }
    ctx.setFillColor(rgb(0xE6E4E0))
    for (row, w) in [0.72, 0.5, 0.62, 0.38].enumerated() {
        let r = CGRect(x: win.minX + 28, y: win.maxY - 92 - CGFloat(row) * 46, width: (win.width - 56) * w, height: 20)
        ctx.addPath(rounded(r, 10))
        ctx.fillPath()
    }
    ctx.restoreGState()

    // Crop corners in ink, like a selection being drawn around the shot.
    let sel = backdrop.insetBy(dx: -44, dy: -44)
    let arm: CGFloat = 92
    ctx.setStrokeColor(ink)
    ctx.setLineWidth(34)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    for (x, y, dx, dy) in [(sel.minX, sel.maxY, 1.0, -1.0), (sel.maxX, sel.maxY, -1.0, -1.0),
                           (sel.minX, sel.minY, 1.0, 1.0), (sel.maxX, sel.minY, -1.0, 1.0)] {
        ctx.move(to: CGPoint(x: x, y: y + dy * arm))
        ctx.addLine(to: CGPoint(x: x, y: y))
        ctx.addLine(to: CGPoint(x: x + dx * arm, y: y))
        ctx.strokePath()
    }

    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try render(base).write(to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(base * 2).write(to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
