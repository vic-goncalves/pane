import CoreGraphics
import Foundation

/// Composition geometry in composition pixels (export pixels at scale 1), y-down.
public struct CompositionGeometry: Equatable, Sendable {
    public var canvasSize: CGSize
    /// Title bar plus screenshot, treated as one unit.
    public var contentRect: CGRect
    public var imageRect: CGRect
    /// .zero when there is no frame.
    public var barRect: CGRect
    /// Cropped region of the source, in source pixels.
    public var crop: CGRect
    /// Composition pixels per source pixel.
    public var imageScale: CGFloat
    /// Composition pixels per style point (frame metrics, radii, shadows).
    public var unit: CGFloat
    public var cornerRadius: CGFloat
    /// Explains an impossible or degraded size combination.
    public var issue: String?

    public var sourceToComposition: CGAffineTransform {
        CGAffineTransform(translationX: imageRect.minX, y: imageRect.minY)
            .scaledBy(x: imageScale, y: imageScale)
            .translatedBy(x: -crop.minX, y: -crop.minY)
    }

    public var compositionToSource: CGAffineTransform { sourceToComposition.inverted() }

    public var isUpscaled: Bool { imageScale > 1.0001 }
}

public enum CompositionLayout {
    public static let maxCanvasDimension: CGFloat = 16384

    public static func normalizedCrop(_ crop: CGRect?, sourceSize: CGSize) -> CGRect {
        let full = CGRect(origin: .zero, size: sourceSize)
        guard let crop else { return full }
        let r = crop.standardized.integral.intersection(full)
        return (r.isNull || r.width < 1 || r.height < 1) ? full : r
    }

    public static func compute(sourceSize: CGSize, crop: CGRect?, pointScale: CGFloat, style: Style) -> CompositionGeometry {
        let crop = normalizedCrop(crop, sourceSize: sourceSize)
        let s = max(pointScale, 0.25)
        let layout = style.layout
        let frame = style.frame

        let barPoints: CGFloat = frame.style == .none
            ? 0
            : CGFloat(min(max(frame.barHeight, WindowFrame.barHeightRange.lowerBound), WindowFrame.barHeightRange.upperBound))
        let padX = (max(0, layout.paddingX) * s).rounded()
        let padY = (max(0, layout.effectivePaddingY) * s).rounded()

        let baseW = crop.width
        let baseH = crop.height + (barPoints * s).rounded()
        var k: CGFloat = 1
        var issue: String?
        var canvas: CGSize

        let minimum = CGSize(width: baseW + 2 * padX, height: baseH + 2 * padY)
        switch layout.canvasMode {
        case .autoFit:
            canvas = minimum
        case .original:
            canvas = expand(minimum, toAspect: crop.width / crop.height)
        case .custom:
            canvas = CGSize(width: max(CGFloat(layout.customWidth), 16), height: max(CGFloat(layout.customHeight), 16))
            let availW = canvas.width - 2 * padX
            let availH = canvas.height - 2 * padY
            if availW < 8 || availH < 8 {
                issue = "Padding leaves no room for the screenshot at \(Int(canvas.width)) × \(Int(canvas.height)). Reduce padding or enlarge the canvas."
                k = max(0.01, min(max(canvas.width - 8, 1) / baseW, max(canvas.height - 8, 1) / baseH))
            } else {
                k = min(availW / baseW, availH / baseH)
            }
        default:
            canvas = expand(minimum, toAspect: CGFloat(layout.canvasMode.fixedAspect ?? 1))
        }

        if canvas.width > maxCanvasDimension || canvas.height > maxCanvasDimension {
            let f = min(maxCanvasDimension / canvas.width, maxCanvasDimension / canvas.height)
            canvas = CGSize(width: canvas.width * f, height: canvas.height * f)
            k *= f
            issue = issue ?? "Canvas reduced to the maximum supported size."
        }
        canvas = CGSize(width: canvas.width.rounded(.up), height: canvas.height.rounded(.up))

        let barH = (barPoints * s * k).rounded()
        let imageSize = CGSize(width: crop.width * k, height: crop.height * k)
        let contentSize = CGSize(width: imageSize.width, height: imageSize.height + barH)

        let fx = CGFloat(layout.alignment % 3) / 2
        let fy = CGFloat(min(max(layout.alignment, 0), 8) / 3) / 2
        let padXUsed = min(padX, max(0, (canvas.width - contentSize.width) / 2))
        let padYUsed = min(padY, max(0, (canvas.height - contentSize.height) / 2))
        let slackX = max(0, canvas.width - 2 * padXUsed - contentSize.width)
        let slackY = max(0, canvas.height - 2 * padYUsed - contentSize.height)
        let origin = CGPoint(x: (padXUsed + slackX * fx).rounded(), y: (padYUsed + slackY * fy).rounded())

        let contentRect = CGRect(origin: origin, size: contentSize)
        let barRect = barH > 0 ? CGRect(x: origin.x, y: origin.y, width: contentSize.width, height: barH) : .zero
        let imageRect = CGRect(x: origin.x, y: origin.y + barH, width: imageSize.width, height: imageSize.height)
        let radius = min(CGFloat(max(layout.cornerRadius, 0)) * s * k, min(contentSize.width, contentSize.height) / 2)

        if issue == nil, layout.shadow.kind != .none {
            let blur = CGFloat(layout.shadow.resolved.blur) * s * k
            if min(padXUsed, padYUsed) < blur * 0.6 {
                issue = "The shadow is partly clipped. Increase padding to show all of it."
            }
        }

        return CompositionGeometry(
            canvasSize: canvas,
            contentRect: contentRect,
            imageRect: imageRect,
            barRect: barRect,
            crop: crop,
            imageScale: k,
            unit: s * k,
            cornerRadius: radius,
            issue: issue
        )
    }

    static func expand(_ size: CGSize, toAspect aspect: CGFloat) -> CGSize {
        guard aspect > 0, size.width > 0, size.height > 0 else { return size }
        if size.width / size.height < aspect {
            return CGSize(width: size.height * aspect, height: size.height)
        }
        return CGSize(width: size.width, height: size.width / aspect)
    }

    /// Output pixel size for an export scale.
    public static func outputSize(for geometry: CompositionGeometry, scale: CGFloat) -> (width: Int, height: Int) {
        (max(1, Int((geometry.canvasSize.width * scale).rounded())), max(1, Int((geometry.canvasSize.height * scale).rounded())))
    }
}
