import AppKit
import CoreGraphics

public enum Handle: Equatable, Sendable {
    case start, end
    /// 0...7 clockwise from top-left.
    case box(Int)
}

public struct TextLayout {
    public var box: CGRect
    public var textRect: CGRect
    public var attributed: NSAttributedString
}

extension FontWeightChoice {
    public var nsWeight: NSFont.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        }
    }
}

extension Annotation {
    public var textLayout: TextLayout {
        let fontSize = max(style.fontSize, 1)
        let font = NSFont.systemFont(ofSize: fontSize, weight: style.fontWeight.nsWeight)
        let para = NSMutableParagraphStyle()
        para.alignment = switch style.alignment {
        case .left: .left
        case .center: .center
        case .right: .right
        }
        let attributed = NSAttributedString(string: text.isEmpty ? " " : text, attributes: [
            .font: font,
            .foregroundColor: NSColor(cgColor: style.color.cgColor) ?? .red,
            .paragraphStyle: para,
        ])
        let measured = attributed.boundingRect(
            with: CGSize(width: 100_000, height: 100_000),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let size = CGSize(width: ceil(max(measured.width, fontSize * 0.3)), height: ceil(measured.height))
        let pad = style.labelBackground ? CGSize(width: fontSize * 0.5, height: fontSize * 0.28) : .zero
        let textRect = CGRect(origin: CGPoint(x: rect.minX + pad.width, y: rect.minY + pad.height), size: size)
        return TextLayout(box: textRect.insetBy(dx: -pad.width, dy: -pad.height), textRect: textRect, attributed: attributed)
    }

    /// Visual bounds in source pixels, including stroke width.
    public var bounds: CGRect {
        switch kind {
        case .pen, .arrow, .line:
            guard let first = points.first else { return .zero }
            var r = CGRect(origin: first, size: .zero)
            for p in points { r = r.union(CGRect(origin: p, size: .zero)) }
            let extra = kind == .arrow ? style.lineWidth * style.arrowheadSize * 0.6 : style.lineWidth / 2
            return r.insetBy(dx: -extra, dy: -extra)
        case .text:
            return textLayout.box
        case .rectangle, .ellipse:
            let r = rect.standardized
            return style.outlined ? r.insetBy(dx: -style.lineWidth / 2, dy: -style.lineWidth / 2) : r
        case .highlight, .redaction, .marker:
            return rect.standardized
        }
    }

    public func hitTest(_ p: CGPoint, tolerance: CGFloat) -> Bool {
        switch kind {
        case .pen, .line, .arrow:
            let reach = style.lineWidth / 2 + tolerance
            if points.count == 1 { return hypot(p.x - points[0].x, p.y - points[0].y) <= reach }
            for i in 1..<max(points.count, 1) where distance(from: p, toSegment: points[i - 1], points[i]) <= reach {
                return true
            }
            if kind == .arrow, let end = points.last {
                return hypot(p.x - end.x, p.y - end.y) <= style.lineWidth * style.arrowheadSize * 0.6 + tolerance
            }
            return false
        case .text, .highlight, .redaction:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(p)
        case .marker:
            let r = rect.standardized
            return hypot(p.x - r.midX, p.y - r.midY) <= r.width / 2 + tolerance
        case .rectangle:
            let r = rect.standardized
            let outer = r.insetBy(dx: -(style.lineWidth / 2 + tolerance), dy: -(style.lineWidth / 2 + tolerance))
            guard outer.contains(p) else { return false }
            if style.filled { return true }
            let inner = r.insetBy(dx: style.lineWidth / 2 + tolerance, dy: style.lineWidth / 2 + tolerance)
            return inner.isNull || inner.isEmpty || !inner.contains(p)
        case .ellipse:
            let r = rect.standardized
            guard r.width > 0, r.height > 0 else { return false }
            let rx = r.width / 2, ry = r.height / 2
            let nx = (p.x - r.midX), ny = (p.y - r.midY)
            let d = sqrt((nx * nx) / (rx * rx) + (ny * ny) / (ry * ry))
            let band = (style.lineWidth / 2 + tolerance) / max(min(rx, ry), 1)
            return style.filled ? d <= 1 + band : abs(d - 1) <= band
        }
    }

    public mutating func translate(by d: CGSize) {
        points = points.map { CGPoint(x: $0.x + d.width, y: $0.y + d.height) }
        rect = rect.offsetBy(dx: d.width, dy: d.height)
    }

    public var handles: [(Handle, CGPoint)] {
        if kind.isSegment, points.count >= 2 {
            return [(.start, points[0]), (.end, points[1])]
        }
        guard kind.isBoxShaped else { return [] }
        let r = rect.standardized
        let xs = [r.minX, r.midX, r.maxX], ys = [r.minY, r.midY, r.maxY]
        let order = [(0, 0), (1, 0), (2, 0), (2, 1), (2, 2), (1, 2), (0, 2), (0, 1)]
        return order.enumerated().map { (.box($0), CGPoint(x: xs[$1.0], y: ys[$1.1])) }
    }

    /// Moves a handle of `original` to `p`, producing the new geometry.
    public mutating func moveHandle(_ handle: Handle, of original: Annotation, to p: CGPoint, constrain: Bool) {
        switch handle {
        case .start, .end:
            guard original.points.count >= 2 else { return }
            let anchor = handle == .start ? original.points[1] : original.points[0]
            let moved = constrain ? snapAngle(from: anchor, to: p) : p
            points = handle == .start ? [moved, anchor] : [anchor, moved]
        case .box(let i):
            let r = original.rect.standardized
            var minX = r.minX, minY = r.minY, maxX = r.maxX, maxY = r.maxY
            switch i {
            case 0: minX = p.x; minY = p.y
            case 1: minY = p.y
            case 2: maxX = p.x; minY = p.y
            case 3: maxX = p.x
            case 4: maxX = p.x; maxY = p.y
            case 5: maxY = p.y
            case 6: minX = p.x; maxY = p.y
            default: minX = p.x
            }
            var nr = CGRect(x: min(minX, maxX), y: min(minY, maxY), width: abs(maxX - minX), height: abs(maxY - minY))
            if constrain, [0, 2, 4, 6].contains(i) {
                let side = max(nr.width, nr.height)
                let anchorX = i == 0 || i == 6 ? r.maxX : r.minX
                let anchorY = i == 0 || i == 2 ? r.maxY : r.minY
                nr = boxFrom(CGPoint(x: anchorX, y: anchorY), toward: p, side: side)
            }
            rect = nr
        }
    }
}

public func boxFrom(_ anchor: CGPoint, toward p: CGPoint, side: CGFloat) -> CGRect {
    let sx: CGFloat = p.x >= anchor.x ? 1 : -1
    let sy: CGFloat = p.y >= anchor.y ? 1 : -1
    return CGRect(x: anchor.x, y: anchor.y, width: side * sx, height: side * sy).standardized
}

/// Rectangle spanned by a drag; Shift makes it a square.
public func dragRect(from a: CGPoint, to b: CGPoint, constrain: Bool) -> CGRect {
    if constrain {
        return boxFrom(a, toward: b, side: max(abs(b.x - a.x), abs(b.y - a.y)))
    }
    return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
}

/// Snaps the direction from `a` to `b` to 45-degree increments, preserving length.
public func snapAngle(from a: CGPoint, to b: CGPoint) -> CGPoint {
    let dx = b.x - a.x, dy = b.y - a.y
    let length = hypot(dx, dy)
    guard length > 0 else { return b }
    let step = CGFloat.pi / 4
    let angle = (atan2(dy, dx) / step).rounded() * step
    return CGPoint(x: a.x + cos(angle) * length, y: a.y + sin(angle) * length)
}

public func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
    let dx = b.x - a.x, dy = b.y - a.y
    let len2 = dx * dx + dy * dy
    guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
    let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
    return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
}

/// Ramer–Douglas–Peucker simplification for freehand strokes.
public func simplify(_ points: [CGPoint], tolerance: CGFloat) -> [CGPoint] {
    guard points.count > 2 else { return points }
    var maxDistance: CGFloat = 0
    var index = 0
    for i in 1..<(points.count - 1) {
        let d = distance(from: points[i], toSegment: points[0], points[points.count - 1])
        if d > maxDistance {
            maxDistance = d
            index = i
        }
    }
    guard maxDistance > tolerance else { return [points[0], points[points.count - 1]] }
    let left = simplify(Array(points[...index]), tolerance: tolerance)
    let right = simplify(Array(points[index...]), tolerance: tolerance)
    return Array(left.dropLast()) + right
}

extension Array where Element == Annotation {
    public func nextMarkerNumber() -> Int {
        (filter { $0.kind == .marker }.map(\.number).max() ?? 0) + 1
    }

    /// Accessible, human-readable names such as "Arrow 2" or "Text: Check this field".
    public func displayNames() -> [UUID: String] {
        var counts: [AnnotationKind: Int] = [:]
        var names: [UUID: String] = [:]
        for a in self {
            counts[a.kind, default: 0] += 1
            switch a.kind {
            case .text:
                let t = a.text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
                names[a.id] = t.isEmpty ? "Text" : "Text: \(t.prefix(28))"
            case .marker:
                names[a.id] = "Marker \(a.number)"
            default:
                names[a.id] = "\(a.kind.displayName) \(counts[a.kind]!)"
            }
        }
        return names
    }
}
