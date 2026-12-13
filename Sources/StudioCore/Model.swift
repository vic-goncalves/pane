import CoreGraphics
import Foundation

public struct RGBA: Codable, Equatable, Hashable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double
    public var a: Double

    public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    public init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces).uppercased()
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        let c = { (shift: UInt64) in Double((v >> shift) & 0xFF) / 255 }
        if s.count == 6 {
            self.init(c(16), c(8), c(0))
        } else {
            self.init(c(24), c(16), c(8), c(0))
        }
    }

    public var hex: String {
        let i = { (x: Double) in Int((min(max(x, 0), 1) * 255).rounded()) }
        if a < 0.999 {
            return String(format: "#%02X%02X%02X%02X", i(r), i(g), i(b), i(a))
        }
        return String(format: "#%02X%02X%02X", i(r), i(g), i(b))
    }

    public var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }

    public func withAlpha(_ alpha: Double) -> RGBA { RGBA(r, g, b, alpha) }

    public static let white = RGBA(1, 1, 1)
    public static let black = RGBA(0, 0, 0)
    public static let clear = RGBA(0, 0, 0, 0)
}

// MARK: - Annotations

public enum AnnotationKind: String, Codable, CaseIterable, Sendable {
    case pen, arrow, line, rectangle, ellipse, text, highlight, marker, redaction

    public var displayName: String {
        switch self {
        case .pen: "Drawing"
        case .arrow: "Arrow"
        case .line: "Line"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .text: "Text"
        case .highlight: "Highlight"
        case .marker: "Marker"
        case .redaction: "Redaction"
        }
    }

    /// Kinds whose geometry is a rectangle with eight resize handles.
    public var isBoxShaped: Bool {
        switch self {
        case .rectangle, .ellipse, .highlight, .redaction: true
        default: false
        }
    }

    public var isSegment: Bool { self == .arrow || self == .line }
}

public enum TextAlign: String, Codable, CaseIterable, Sendable {
    case left, center, right
}

public enum FontWeightChoice: String, Codable, CaseIterable, Sendable {
    case regular, medium, semibold, bold, heavy
}

/// Lengths (lineWidth, cornerRadius, fontSize) are in source-image pixels when the style is attached
/// to an annotation, and in points when remembered as a tool default. See `scaled(by:)`.
public struct AnnotationStyle: Codable, Equatable, Sendable {
    public var color: RGBA
    public var fillColor: RGBA
    public var lineWidth: Double
    public var opacity: Double
    public var filled: Bool
    public var outlined: Bool
    public var cornerRadius: Double
    public var arrowheadSize: Double
    public var fontSize: Double
    public var fontWeight: FontWeightChoice
    public var alignment: TextAlign
    public var labelBackground: Bool

    public init(
        color: RGBA = RGBA(1, 0.231, 0.188),
        fillColor: RGBA = RGBA(1, 0.231, 0.188, 0.2),
        lineWidth: Double = 4,
        opacity: Double = 1,
        filled: Bool = false,
        outlined: Bool = true,
        cornerRadius: Double = 4,
        arrowheadSize: Double = 4,
        fontSize: Double = 18,
        fontWeight: FontWeightChoice = .semibold,
        alignment: TextAlign = .left,
        labelBackground: Bool = false
    ) {
        self.color = color
        self.fillColor = fillColor
        self.lineWidth = lineWidth
        self.opacity = opacity
        self.filled = filled
        self.outlined = outlined
        self.cornerRadius = cornerRadius
        self.arrowheadSize = arrowheadSize
        self.fontSize = fontSize
        self.fontWeight = fontWeight
        self.alignment = alignment
        self.labelBackground = labelBackground
    }

    public func scaled(by factor: Double) -> AnnotationStyle {
        var s = self
        s.lineWidth *= factor
        s.cornerRadius *= factor
        s.fontSize *= factor
        return s
    }

    /// Default style in points for a freshly installed app.
    public static func defaultStyle(for kind: AnnotationKind) -> AnnotationStyle {
        var s = AnnotationStyle()
        switch kind {
        case .pen:
            s.lineWidth = 4
        case .arrow:
            s.lineWidth = 5
        case .line:
            s.lineWidth = 4
        case .rectangle, .ellipse:
            s.lineWidth = 4
        case .text:
            s.fontSize = 20
            s.color = RGBA(1, 0.231, 0.188)
            s.fillColor = RGBA(1, 1, 1)
        case .highlight:
            s.color = RGBA(1, 0.84, 0, 0.4)
        case .marker:
            s.fontSize = 18
        case .redaction:
            s.color = RGBA(0.1, 0.1, 0.1)
        }
        return s
    }
}

public struct Annotation: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var kind: AnnotationKind
    /// pen: stroke points; arrow/line: [start, end]. Source-image pixels.
    public var points: [CGPoint]
    /// rectangle/ellipse/highlight/redaction: the box; text: origin is the top-left of the text box;
    /// marker: the circle's bounding square. Source-image pixels.
    public var rect: CGRect
    public var style: AnnotationStyle
    public var text: String
    public var number: Int

    public init(
        id: UUID = UUID(),
        kind: AnnotationKind,
        points: [CGPoint] = [],
        rect: CGRect = .zero,
        style: AnnotationStyle,
        text: String = "",
        number: Int = 0
    ) {
        self.id = id
        self.kind = kind
        self.points = points
        self.rect = rect
        self.style = style
        self.text = text
        self.number = number
    }
}

// MARK: - Background, frame, layout

public enum BackgroundKind: String, Codable, CaseIterable, Sendable {
    case transparent, solid, gradient, image
}

public struct GradientStop: Codable, Equatable, Sendable {
    public var color: RGBA
    public var location: Double

    public init(_ color: RGBA, _ location: Double) {
        self.color = color
        self.location = location
    }
}

public struct Background: Codable, Equatable, Sendable {
    public var kind: BackgroundKind
    public var color: RGBA
    public var stops: [GradientStop]
    /// Degrees. 0 runs left to right, 90 runs top to bottom.
    public var angle: Double
    /// Name of an asset stored alongside the project or preset.
    public var imageAsset: String?
    public var imageFill: Bool
    public var imageBlur: Double

    public init(
        kind: BackgroundKind = .solid,
        color: RGBA = RGBA(0.93, 0.93, 0.94),
        stops: [GradientStop] = [GradientStop(RGBA(0.93, 0.93, 0.94), 0), GradientStop(RGBA(0.85, 0.86, 0.88), 1)],
        angle: Double = 135,
        imageAsset: String? = nil,
        imageFill: Bool = true,
        imageBlur: Double = 0
    ) {
        self.kind = kind
        self.color = color
        self.stops = stops
        self.angle = angle
        self.imageAsset = imageAsset
        self.imageFill = imageFill
        self.imageBlur = imageBlur
    }

    public static func gradient(_ colors: [String], angle: Double = 135) -> Background {
        let n = max(colors.count - 1, 1)
        let stops = colors.enumerated().map { GradientStop(RGBA(hex: $1) ?? .white, Double($0) / Double(n)) }
        return Background(kind: .gradient, color: stops.first?.color ?? .white, stops: stops, angle: angle)
    }

    public static func solid(_ hex: String) -> Background {
        let c = RGBA(hex: hex) ?? .white
        return Background(kind: .solid, color: c, stops: [GradientStop(c, 0), GradientStop(c, 1)])
    }
}

public enum FrameStyle: String, Codable, CaseIterable, Sendable {
    case none, macOS, minimal

    public var displayName: String {
        switch self {
        case .none: "None"
        case .macOS: "macOS"
        case .minimal: "Minimal"
        }
    }

    public var defaultBarHeight: Double { self == .minimal ? 24 : 28 }
}

public enum FrameAppearance: String, Codable, CaseIterable, Sendable {
    case light, dark, system
}

public struct WindowFrame: Codable, Equatable, Sendable {
    public var style: FrameStyle
    public var appearance: FrameAppearance
    public var title: String
    public var showTitle: Bool
    public var showTrafficLights: Bool
    /// Points.
    public var barHeight: Double

    public init(
        style: FrameStyle = .none,
        appearance: FrameAppearance = .system,
        title: String = "",
        showTitle: Bool = true,
        showTrafficLights: Bool = true,
        barHeight: Double = 28
    ) {
        self.style = style
        self.appearance = appearance
        self.title = title
        self.showTitle = showTitle
        self.showTrafficLights = showTrafficLights
        self.barHeight = barHeight
    }

    public static let barHeightRange: ClosedRange<Double> = 18...56

    public func resolvedDark(systemIsDark: Bool) -> Bool {
        switch appearance {
        case .light: false
        case .dark: true
        case .system: systemIsDark
        }
    }
}

public enum ShadowKind: String, Codable, CaseIterable, Sendable {
    case none, soft, floating, custom

    public var displayName: String {
        switch self {
        case .none: "Off"
        case .soft: "Soft"
        case .floating: "Floating"
        case .custom: "Custom"
        }
    }
}

public struct ShadowSettings: Codable, Equatable, Sendable {
    public var kind: ShadowKind
    /// Used only when kind == .custom. Points.
    public var opacity: Double
    public var blur: Double
    public var offsetY: Double

    public init(kind: ShadowKind = .soft, opacity: Double = 0.3, blur: Double = 30, offsetY: Double = 12) {
        self.kind = kind
        self.opacity = opacity
        self.blur = blur
        self.offsetY = offsetY
    }

    public var resolved: (opacity: Double, blur: Double, offsetY: Double) {
        switch kind {
        case .none: (0, 0, 0)
        case .soft: (0.22, 24, 8)
        case .floating: (0.38, 56, 26)
        case .custom: (opacity, blur, offsetY)
        }
    }
}

public enum CanvasMode: String, Codable, CaseIterable, Sendable {
    case autoFit, original, square, fourThree, threeTwo, sixteenNine, nineSixteen, custom

    public var displayName: String {
        switch self {
        case .autoFit: "Auto Fit"
        case .original: "Original Aspect"
        case .square: "1:1"
        case .fourThree: "4:3"
        case .threeTwo: "3:2"
        case .sixteenNine: "16:9"
        case .nineSixteen: "9:16"
        case .custom: "Custom Size"
        }
    }

    var fixedAspect: Double? {
        switch self {
        case .square: 1
        case .fourThree: 4.0 / 3
        case .threeTwo: 3.0 / 2
        case .sixteenNine: 16.0 / 9
        case .nineSixteen: 9.0 / 16
        default: nil
        }
    }
}

public struct LayoutSettings: Codable, Equatable, Sendable {
    /// Points.
    public var paddingX: Double
    public var paddingY: Double
    public var paddingLinked: Bool
    /// Points; applies to the screenshot or the whole window when framed.
    public var cornerRadius: Double
    public var shadow: ShadowSettings
    public var border: Bool
    public var canvasMode: CanvasMode
    public var customWidth: Int
    public var customHeight: Int
    /// 0...8, row-major from top-left. 4 is centered.
    public var alignment: Int

    public init(
        paddingX: Double = 56,
        paddingY: Double = 56,
        paddingLinked: Bool = true,
        cornerRadius: Double = 10,
        shadow: ShadowSettings = ShadowSettings(),
        border: Bool = false,
        canvasMode: CanvasMode = .autoFit,
        customWidth: Int = 1600,
        customHeight: Int = 1000,
        alignment: Int = 4
    ) {
        self.paddingX = paddingX
        self.paddingY = paddingY
        self.paddingLinked = paddingLinked
        self.cornerRadius = cornerRadius
        self.shadow = shadow
        self.border = border
        self.canvasMode = canvasMode
        self.customWidth = customWidth
        self.customHeight = customHeight
        self.alignment = alignment
    }

    public var effectivePaddingY: Double { paddingLinked ? paddingX : paddingY }
}

/// Everything a preset captures.
public struct Style: Codable, Equatable, Sendable {
    public var background: Background
    public var frame: WindowFrame
    public var layout: LayoutSettings

    public init(background: Background = Background(), frame: WindowFrame = WindowFrame(), layout: LayoutSettings = LayoutSettings()) {
        self.background = background
        self.frame = frame
        self.layout = layout
    }

    /// The parts of a style that are safe and meaningful to reuse across documents.
    public var presetSafe: Style {
        var s = self
        s.frame.title = ""
        if s.layout.canvasMode == .custom { s.layout.canvasMode = .autoFit }
        return s
    }

    /// Applies a preset while keeping document-specific values (window title, custom canvas size).
    public func applying(_ preset: Style) -> Style {
        var s = preset
        s.frame.title = frame.title
        if s.layout.canvasMode != .custom {
            s.layout.customWidth = layout.customWidth
            s.layout.customHeight = layout.customHeight
        }
        return s
    }

    /// Compares only the fields a preset controls.
    public func matchesPreset(_ preset: Style) -> Bool {
        presetSafe == applying(preset).presetSafe
    }
}

// MARK: - Document

/// The undoable, editable part of a project.
public struct DocumentState: Codable, Equatable, Sendable {
    /// Source-image pixels. nil means uncropped.
    public var crop: CGRect?
    /// Array order is z-order (last is frontmost).
    public var annotations: [Annotation]
    public var style: Style

    public init(crop: CGRect? = nil, annotations: [Annotation] = [], style: Style = Style()) {
        self.crop = crop
        self.annotations = annotations
        self.style = style
    }
}

public enum CaptureKind: String, Codable, Sendable {
    case area, window, display, imported, pasted
}

public struct SourceInfo: Codable, Equatable, Sendable {
    public var assetName: String
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// Pixels per point at capture time (2 for Retina). Imported images derive it from DPI.
    public var pointScale: Double
    public var colorProfile: String?
    public var captureKind: CaptureKind
    /// The app that was captured, when known. Names the screenshot in the library.
    public var appName: String?

    public init(assetName: String, pixelWidth: Int, pixelHeight: Int, pointScale: Double, colorProfile: String?,
                captureKind: CaptureKind, appName: String? = nil) {
        self.assetName = assetName
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.pointScale = pointScale
        self.colorProfile = colorProfile
        self.captureKind = captureKind
        self.appName = appName
    }

    public var pixelSize: CGSize { CGSize(width: pixelWidth, height: pixelHeight) }
}

public enum ExportFormat: String, Codable, CaseIterable, Sendable {
    case png, jpeg

    public var fileExtension: String { self == .png ? "png" : "jpg" }
}

public struct ExportSettings: Codable, Equatable, Sendable {
    public var format: ExportFormat
    public var jpegQuality: Double
    public var matte: RGBA
    /// Output pixels per composition pixel.
    public var scale: Double

    public init(format: ExportFormat = .png, jpegQuality: Double = 0.9, matte: RGBA = .white, scale: Double = 1) {
        self.format = format
        self.jpegQuality = jpegQuality
        self.matte = matte
        self.scale = scale
    }
}

public struct ProjectManifest: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var id: UUID
    public var created: Date
    public var modified: Date
    public var source: SourceInfo
    public var state: DocumentState
    public var export: ExportSettings

    public init(schemaVersion: Int = ProjectPackage.currentSchemaVersion, id: UUID, created: Date, modified: Date, source: SourceInfo, state: DocumentState, export: ExportSettings) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.created = created
        self.modified = modified
        self.source = source
        self.state = state
        self.export = export
    }
}

// MARK: - Presets

public struct Preset: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var version: Int
    public var style: Style
    public var isBuiltIn: Bool

    public init(id: UUID = UUID(), name: String, version: Int = 1, style: Style, isBuiltIn: Bool = false) {
        self.id = id
        self.name = name
        self.version = version
        self.style = style.presetSafe
        self.isBuiltIn = isBuiltIn
    }
}
