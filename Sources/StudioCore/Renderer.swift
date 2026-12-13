import AppKit
import CoreGraphics

/// A decoded source image, possibly downsampled for preview.
public struct RenderSource: @unchecked Sendable {
    public var image: CGImage
    /// Pixels of `image` per source pixel (1 for the full-resolution original).
    public var pixelFactor: CGFloat

    public init(image: CGImage, pixelFactor: CGFloat = 1) {
        self.image = image
        self.pixelFactor = pixelFactor
    }
}

public struct RenderScene: @unchecked Sendable {
    public var source: RenderSource
    public var geometry: CompositionGeometry
    public var state: DocumentState
    /// Already blurred if the background requests blur.
    public var backgroundImage: CGImage?
    /// Resolved appearance for frames set to follow the app.
    public var systemIsDark: Bool

    public init(source: RenderSource, geometry: CompositionGeometry, state: DocumentState, backgroundImage: CGImage?, systemIsDark: Bool) {
        self.source = source
        self.geometry = geometry
        self.state = state
        self.backgroundImage = backgroundImage
        self.systemIsDark = systemIsDark
    }
}

public enum RenderError: Error, LocalizedError {
    case tooLarge(width: Int, height: Int)
    case contextFailed

    public var errorDescription: String? {
        switch self {
        case let .tooLarge(w, h): "The output (\(w) × \(h)) exceeds the 40-megapixel limit. Choose a smaller size."
        case .contextFailed: "The image could not be rendered."
        }
    }
}

/// Shared drawing for preview and export. All drawing assumes a y-down context in composition pixels.
///
/// Composite order: background, shadow, frame base and image surface, cropped source, title bar,
/// then annotations and solid redactions clipped to the screenshot, then the outer border. The title bar
/// is drawn with the base because annotations are clipped to the screenshot area and can never overlap it,
/// which lets the editor cache the base as a bitmap and draw annotations live.
public enum CompositionRenderer {
    public static let maxExportPixels = 40_000_000
    public static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    public static func drawAll(_ ctx: CGContext, _ scene: RenderScene) {
        drawBase(ctx, scene)
        drawAnnotations(ctx, scene)
        drawChrome(ctx, scene)
    }

    /// Small PNG of the finished composition, for library and project previews. Safe off the main thread.
    public static func thumbnailPNG(_ scene: RenderScene, maxWidth: CGFloat = 480) -> Data? {
        let scale = min(1, maxWidth / max(scene.geometry.canvasSize.width, 1))
        guard let image = try? render(scene, scale: scale) else { return nil }
        return try? ImageCodec.pngData(image)
    }

    public static func render(_ scene: RenderScene, scale: CGFloat, matte: RGBA? = nil) throws -> CGImage {
        let (w, h) = CompositionLayout.outputSize(for: scene.geometry, scale: scale)
        guard w * h <= maxExportPixels else { throw RenderError.tooLarge(width: w, height: h) }
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw RenderError.contextFailed }
        if let matte {
            ctx.setFillColor(matte.withAlpha(1).cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.scaleBy(x: scale, y: scale)
        ctx.interpolationQuality = .high
        drawAll(ctx, scene)
        guard let image = ctx.makeImage() else { throw RenderError.contextFailed }
        return image
    }

    /// The cacheable base layer (everything except annotations and border) for interactive preview.
    public static func renderBase(_ scene: RenderScene, scale: CGFloat) -> CGImage? {
        let (w, h) = CompositionLayout.outputSize(for: scene.geometry, scale: scale)
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.scaleBy(x: CGFloat(w) / scene.geometry.canvasSize.width, y: CGFloat(h) / scene.geometry.canvasSize.height)
        ctx.interpolationQuality = .high
        drawBase(ctx, scene)
        return ctx.makeImage()
    }

    // MARK: Base

    public static func drawBase(_ ctx: CGContext, _ scene: RenderScene) {
        let g = scene.geometry
        let style = scene.state.style
        drawBackground(ctx, style.background, canvas: CGRect(origin: .zero, size: g.canvasSize), image: scene.backgroundImage)

        let shadow = style.layout.shadow.resolved
        ctx.saveGState()
        if shadow.opacity > 0 {
            setShadow(ctx, offsetY: CGFloat(shadow.offsetY) * g.unit, blur: CGFloat(shadow.blur) * g.unit,
                      color: RGBA(0, 0, 0, shadow.opacity).cgColor)
        }
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.addPath(roundedPath(g.contentRect, radius: g.cornerRadius))
        ctx.clip()
        let dark = style.frame.resolvedDark(systemIsDark: scene.systemIsDark)
        if style.frame.style != .none {
            ctx.setFillColor(FramePalette(style: style.frame.style, dark: dark).bar)
            ctx.fill(g.contentRect)
        }
        drawSource(ctx, scene)
        if style.frame.style != .none, g.barRect.height > 0 {
            drawBar(ctx, rect: g.barRect, frame: style.frame, dark: dark, unit: g.unit)
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    static func drawSource(_ ctx: CGContext, _ scene: RenderScene) {
        let g = scene.geometry
        let f = scene.source.pixelFactor
        let img = scene.source.image
        let pixelCrop = CGRect(x: g.crop.minX * f, y: g.crop.minY * f, width: g.crop.width * f, height: g.crop.height * f)
            .integral
            .intersection(CGRect(x: 0, y: 0, width: img.width, height: img.height))
        guard let cropped = img.cropping(to: pixelCrop) else { return }
        drawImage(ctx, cropped, in: g.imageRect)
    }

    public static func drawImage(_ ctx: CGContext, _ image: CGImage, in rect: CGRect) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    static func drawBackground(_ ctx: CGContext, _ bg: Background, canvas: CGRect, image: CGImage?) {
        ctx.saveGState()
        ctx.clip(to: canvas)
        switch bg.kind {
        case .transparent:
            break
        case .solid:
            ctx.setFillColor(bg.color.cgColor)
            ctx.fill(canvas)
        case .gradient:
            let stops = bg.stops.sorted { $0.location < $1.location }
            if stops.count >= 2, let gradient = CGGradient(
                colorsSpace: sRGB, colors: stops.map(\.color.cgColor) as CFArray, locations: stops.map { CGFloat($0.location) }
            ) {
                let (start, end) = gradientEndpoints(angle: bg.angle, in: canvas)
                ctx.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            } else {
                ctx.setFillColor((stops.first?.color ?? bg.color).cgColor)
                ctx.fill(canvas)
            }
        case .image:
            ctx.setFillColor(bg.color.cgColor)
            ctx.fill(canvas)
            if let image {
                let iw = CGFloat(image.width), ih = CGFloat(image.height)
                let f = bg.imageFill ? max(canvas.width / iw, canvas.height / ih) : min(canvas.width / iw, canvas.height / ih)
                let size = CGSize(width: iw * f, height: ih * f)
                let rect = CGRect(x: canvas.midX - size.width / 2, y: canvas.midY - size.height / 2, width: size.width, height: size.height)
                drawImage(ctx, image, in: rect)
            }
        }
        ctx.restoreGState()
    }

    public static func gradientEndpoints(angle: Double, in r: CGRect) -> (CGPoint, CGPoint) {
        let t = angle * .pi / 180
        let d = CGPoint(x: cos(t), y: sin(t))
        let half = (abs(r.width * d.x) + abs(r.height * d.y)) / 2
        let c = CGPoint(x: r.midX, y: r.midY)
        return (CGPoint(x: c.x - d.x * half, y: c.y - d.y * half), CGPoint(x: c.x + d.x * half, y: c.y + d.y * half))
    }

    // MARK: Frame

    struct FramePalette {
        var bar: CGColor
        var separator: CGColor
        var title: CGColor
        var border: CGColor

        init(style: FrameStyle, dark: Bool) {
            switch (style, dark) {
            case (.minimal, false):
                bar = RGBA(0.965, 0.965, 0.97).cgColor
                separator = RGBA(0, 0, 0, 0.08).cgColor
                title = RGBA(0.45, 0.45, 0.47).cgColor
            case (.minimal, true):
                bar = RGBA(0.13, 0.13, 0.14).cgColor
                separator = RGBA(1, 1, 1, 0.07).cgColor
                title = RGBA(0.62, 0.62, 0.65).cgColor
            case (_, false):
                bar = RGBA(0.925, 0.925, 0.93).cgColor
                separator = RGBA(0, 0, 0, 0.12).cgColor
                title = RGBA(0.30, 0.30, 0.31).cgColor
            case (_, true):
                bar = RGBA(0.17, 0.17, 0.18).cgColor
                separator = RGBA(0, 0, 0, 0.5).cgColor
                title = RGBA(0.86, 0.86, 0.87).cgColor
            }
            border = dark ? RGBA(1, 1, 1, 0.16).cgColor : RGBA(0, 0, 0, 0.14).cgColor
        }
    }

    static func drawBar(_ ctx: CGContext, rect: CGRect, frame: WindowFrame, dark: Bool, unit: CGFloat) {
        let palette = FramePalette(style: frame.style, dark: dark)
        ctx.setFillColor(palette.bar)
        ctx.fill(rect)
        let hair = max(1, unit * 0.5)
        ctx.setFillColor(palette.separator)
        ctx.fill(CGRect(x: rect.minX, y: rect.maxY - hair, width: rect.width, height: hair))

        // Traffic-light metrics follow the bar height, matching a standard 28pt title bar.
        let b = rect.height / 28
        var inset = 12 * unit
        if frame.style == .macOS, frame.showTrafficLights {
            let diameter = 12 * b
            let gap = 8 * b
            var cx = rect.minX + 8 * b + diameter / 2
            let colors: [(RGBA, RGBA)] = [
                (RGBA(hex: "#FF5F57")!, RGBA(hex: "#E14640")!),
                (RGBA(hex: "#FEBC2E")!, RGBA(hex: "#DFA023")!),
                (RGBA(hex: "#28C840")!, RGBA(hex: "#1DAD2B")!),
            ]
            for (fill, stroke) in colors {
                let circle = CGRect(x: cx - diameter / 2, y: rect.midY - diameter / 2, width: diameter, height: diameter)
                ctx.setFillColor(fill.cgColor)
                ctx.fillEllipse(in: circle)
                ctx.setStrokeColor(stroke.withAlpha(0.6).cgColor)
                ctx.setLineWidth(max(0.5, diameter * 0.05))
                ctx.strokeEllipse(in: circle.insetBy(dx: diameter * 0.025, dy: diameter * 0.025))
                cx += diameter + gap
            }
            inset = cx - rect.minX + 4 * b
        }

        let title = frame.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard frame.showTitle, !title.isEmpty else { return }
        let fontSize = min((frame.style == .macOS ? 13 : 11.5) * unit, rect.height * 0.5)
        let font = NSFont.systemFont(ofSize: fontSize, weight: frame.style == .macOS ? .semibold : .medium)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingTail
        let attributed = NSAttributedString(string: title, attributes: [
            .font: font, .foregroundColor: NSColor(cgColor: palette.title) ?? .gray, .paragraphStyle: para,
        ])
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let titleRect = CGRect(x: rect.minX + inset, y: rect.midY - lineHeight / 2, width: rect.width - inset * 2, height: lineHeight)
        guard titleRect.width > fontSize else { return }
        withAppKitContext(ctx) {
            attributed.draw(with: titleRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    // MARK: Annotations

    public static func drawAnnotations(_ ctx: CGContext, _ scene: RenderScene) {
        let g = scene.geometry
        let annotations = scene.state.annotations
        guard !annotations.isEmpty else { return }
        ctx.saveGState()
        ctx.addPath(imageClipPath(g))
        ctx.clip()
        ctx.concatenate(g.sourceToComposition)
        withAppKitContext(ctx) {
            // Solid redactions go last so no translucent object can reveal what they cover.
            for a in annotations where a.kind != .redaction { drawAnnotation(ctx, a) }
            for a in annotations where a.kind == .redaction { drawAnnotation(ctx, a) }
        }
        ctx.restoreGState()
    }

    public static func imageClipPath(_ g: CompositionGeometry) -> CGPath {
        let r = g.cornerRadius
        let hasBar = g.barRect.height > 0
        return roundedPath(g.imageRect, radii: (hasBar ? 0 : r, hasBar ? 0 : r, r, r))
    }

    public static func drawAnnotation(_ ctx: CGContext, _ a: Annotation) {
        let s = a.style
        let usesLayer = s.opacity < 0.999 && a.kind != .redaction
        ctx.saveGState()
        if usesLayer {
            ctx.setAlpha(max(0, s.opacity))
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        switch a.kind {
        case .pen:
            guard !a.points.isEmpty else { break }
            ctx.addPath(smoothPath(a.points))
            ctx.setStrokeColor(s.color.cgColor)
            ctx.setLineWidth(s.lineWidth)
            ctx.strokePath()
        case .line:
            guard a.points.count >= 2 else { break }
            ctx.move(to: a.points[0])
            ctx.addLine(to: a.points[1])
            ctx.setStrokeColor(s.color.cgColor)
            ctx.setLineWidth(s.lineWidth)
            ctx.strokePath()
        case .arrow:
            guard a.points.count >= 2 else { break }
            drawArrow(ctx, from: a.points[0], to: a.points[1], style: s)
        case .rectangle, .ellipse:
            let r = a.rect.standardized
            let path = a.kind == .rectangle
                ? roundedPath(r, radius: min(s.cornerRadius, min(r.width, r.height) / 2))
                : CGPath(ellipseIn: r, transform: nil)
            if s.filled {
                ctx.addPath(path)
                ctx.setFillColor(s.fillColor.cgColor)
                ctx.fillPath()
            }
            if s.outlined {
                ctx.addPath(path)
                ctx.setStrokeColor(s.color.cgColor)
                ctx.setLineWidth(s.lineWidth)
                ctx.strokePath()
            }
        case .highlight:
            ctx.setFillColor(s.color.cgColor)
            ctx.fill(a.rect.standardized)
        case .redaction:
            ctx.setFillColor(s.color.withAlpha(1).cgColor)
            ctx.fill(a.rect.standardized)
        case .marker:
            drawMarker(ctx, a)
        case .text:
            let layout = a.textLayout
            if s.labelBackground {
                ctx.addPath(roundedPath(layout.box, radius: s.fontSize * 0.3))
                ctx.setFillColor(s.fillColor.cgColor)
                ctx.fillPath()
            }
            layout.attributed.draw(with: layout.textRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
        if usesLayer { ctx.endTransparencyLayer() }
        ctx.restoreGState()
    }

    static func drawArrow(_ ctx: CGContext, from a: CGPoint, to b: CGPoint, style s: AnnotationStyle) {
        let dx = b.x - a.x, dy = b.y - a.y
        let length = hypot(dx, dy)
        guard length > 0.5 else { return }
        let ux = dx / length, uy = dy / length
        let headLength = min(s.lineWidth * max(s.arrowheadSize, 1.5) + 4, length)
        let headHalfWidth = headLength * 0.5
        let base = CGPoint(x: b.x - ux * headLength, y: b.y - uy * headLength)
        // Shaft stops inside the head so its round cap never pokes through the tip.
        let shaftEnd = CGPoint(x: b.x - ux * headLength * 0.7, y: b.y - uy * headLength * 0.7)
        ctx.move(to: a)
        ctx.addLine(to: shaftEnd)
        ctx.setStrokeColor(s.color.cgColor)
        ctx.setLineWidth(s.lineWidth)
        ctx.strokePath()

        ctx.move(to: b)
        ctx.addLine(to: CGPoint(x: base.x - uy * headHalfWidth, y: base.y + ux * headHalfWidth))
        ctx.addLine(to: CGPoint(x: base.x + uy * headHalfWidth, y: base.y - ux * headHalfWidth))
        ctx.closePath()
        ctx.setFillColor(s.color.cgColor)
        ctx.setStrokeColor(s.color.cgColor)
        ctx.setLineWidth(max(1, s.lineWidth * 0.35))
        ctx.drawPath(using: .fillStroke)
    }

    static func drawMarker(_ ctx: CGContext, _ a: Annotation) {
        let r = a.rect.standardized
        let d = min(r.width, r.height)
        let circle = CGRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d)
        ctx.setFillColor(a.style.color.cgColor)
        ctx.fillEllipse(in: circle)
        ctx.setStrokeColor(RGBA.white.cgColor)
        ctx.setLineWidth(d * 0.08)
        ctx.strokeEllipse(in: circle.insetBy(dx: d * 0.04, dy: d * 0.04))

        let font = NSFont.systemFont(ofSize: d * (a.number >= 10 ? 0.44 : 0.52), weight: .bold)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let text = NSAttributedString(string: "\(a.number)", attributes: [
            .font: font, .foregroundColor: markerTextColor(on: a.style.color), .paragraphStyle: para,
        ])
        let h = font.ascender - font.descender
        text.draw(with: CGRect(x: circle.minX, y: circle.midY - h / 2, width: d, height: h), options: [.usesLineFragmentOrigin])
    }

    static func markerTextColor(on c: RGBA) -> NSColor {
        let luminance = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
        return luminance > 0.65 ? .black : .white
    }

    // MARK: Chrome

    public static func drawChrome(_ ctx: CGContext, _ scene: RenderScene) {
        let g = scene.geometry
        guard scene.state.style.layout.border else { return }
        let dark = scene.state.style.frame.resolvedDark(systemIsDark: scene.systemIsDark)
        let width = max(1, g.unit * 0.75)
        ctx.saveGState()
        ctx.addPath(roundedPath(g.contentRect.insetBy(dx: width / 2, dy: width / 2), radius: max(0, g.cornerRadius - width / 2)))
        ctx.setStrokeColor(FramePalette(style: scene.state.style.frame.style, dark: dark).border)
        ctx.setLineWidth(width)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // MARK: Helpers

    /// CG shadow parameters live in device space, so convert from the current CTM.
    static func setShadow(_ ctx: CGContext, offsetY: CGFloat, blur: CGFloat, color: CGColor) {
        let ctm = ctx.ctm
        let scale = hypot(ctm.a, ctm.b)
        ctx.setShadow(offset: CGSize(width: 0, height: offsetY * ctm.d), blur: blur * scale, color: color)
    }

    public static func roundedPath(_ r: CGRect, radius: CGFloat) -> CGPath {
        roundedPath(r, radii: (radius, radius, radius, radius))
    }

    /// radii: topLeft, topRight, bottomRight, bottomLeft (y-down).
    public static func roundedPath(_ r: CGRect, radii: (CGFloat, CGFloat, CGFloat, CGFloat)) -> CGPath {
        let maxR = min(r.width, r.height) / 2
        let (tl, tr, br, bl) = (min(radii.0, maxR), min(radii.1, maxR), min(radii.2, maxR), min(radii.3, maxR))
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r.minX + tl, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - tr, y: r.minY))
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY + tr), radius: tr)
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - br))
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX - br, y: r.maxY), radius: br)
        p.addLine(to: CGPoint(x: r.minX + bl, y: r.maxY))
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY - bl), radius: bl)
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + tl))
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.minX + tl, y: r.minY), radius: tl)
        p.closeSubpath()
        return p
    }

    /// Quadratic curves through stroke midpoints for smooth freehand lines.
    public static func smoothPath(_ pts: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = pts.first else { return path }
        path.move(to: first)
        if pts.count == 1 {
            path.addLine(to: first)
            return path
        }
        if pts.count == 2 {
            path.addLine(to: pts[1])
            return path
        }
        for i in 1..<(pts.count - 1) {
            let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) / 2, y: (pts[i].y + pts[i + 1].y) / 2)
            path.addQuadCurve(to: mid, control: pts[i])
        }
        path.addLine(to: pts[pts.count - 1])
        return path
    }

    /// Runs AppKit text drawing against a y-down CGContext.
    public static func withAppKitContext(_ ctx: CGContext, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        body()
        NSGraphicsContext.restoreGraphicsState()
    }
}
