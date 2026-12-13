import AppKit
import Observation
import StudioCore

enum Tool: String, CaseIterable, Identifiable {
    case select, pen, arrow, line, rectangle, ellipse, text, highlight, marker, redaction

    var id: String { rawValue }

    var kind: AnnotationKind? {
        switch self {
        case .select: nil
        case .pen: .pen
        case .arrow: .arrow
        case .line: .line
        case .rectangle: .rectangle
        case .ellipse: .ellipse
        case .text: .text
        case .highlight: .highlight
        case .marker: .marker
        case .redaction: .redaction
        }
    }

    var key: String {
        switch self {
        case .select: "v"
        case .pen: "p"
        case .arrow: "a"
        case .line: "l"
        case .rectangle: "r"
        case .ellipse: "o"
        case .text: "t"
        case .highlight: "h"
        case .marker: "n"
        case .redaction: "x"
        }
    }

    var title: String {
        switch self {
        case .select: "Select"
        case .pen: "Pen"
        case .arrow: "Arrow"
        case .line: "Line"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .text: "Text"
        case .highlight: "Highlight"
        case .marker: "Numbered Marker"
        case .redaction: "Redact (hide information)"
        }
    }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .pen: "scribble"
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .text: "textformat"
        case .highlight: "highlighter"
        case .marker: "1.circle"
        case .redaction: "eye.slash"
        }
    }

    static func forKey(_ key: String) -> Tool? { allCases.first { $0.key == key.lowercased() } }
}

@MainActor
@Observable
final class EditorModel {
    let id: UUID
    let created: Date
    let source: SourceInfo
    let originalData: Data
    @ObservationIgnored let fullSource: RenderSource
    @ObservationIgnored let previewSource: RenderSource
    @ObservationIgnored private var cachedThumbnailSource: RenderSource?
    /// Small copy for preset thumbnails, made on first use so opening a screenshot stays fast.
    var thumbnailSource: RenderSource {
        if let cachedThumbnailSource { return cachedThumbnailSource }
        let thumb = ImageCodec.downsample(previewSource.image, maxPixelDimension: 640)
        let source = RenderSource(image: thumb, pixelFactor: CGFloat(thumb.width) / CGFloat(fullSource.image.width))
        cachedThumbnailSource = source
        return source
    }

    private(set) var backgroundAssets: [String: Data]
    var state: DocumentState {
        didSet {
            revision += 1
            onStateChange?()
        }
    }
    var exportSettings = ExportSettings()

    var selection: Set<UUID> = [] { didSet { revision += 1 } }
    var tool: Tool = .select { didSet { revision += 1 } }
    var cropMode = false { didSet { revision += 1 } }
    /// Source pixels, edited while in crop mode.
    var cropDraft: CGRect = .zero { didSet { revision += 1 } }
    var compareOriginal = false { didSet { revision += 1 } }
    var showInspector = true
    /// nil means fit to window; otherwise 1.0 is 100% (one source point per screen point).
    var zoom: CGFloat? { didSet { revision += 1 } }
    var pan: CGPoint = .zero { didSet { revision += 1 } }
    var displayZoom: CGFloat = 1
    var systemIsDark = false { didSet { revision += 1 } }
    var toast: String?
    var editingTextID: UUID?
    private(set) var revision = 0
    private(set) var undoTick = 0
    var lastSavedStatus: String?

    @ObservationIgnored var onStateChange: (() -> Void)?
    @ObservationIgnored weak var undoManager: UndoManager? {
        didSet { observeUndoManager() }
    }
    @ObservationIgnored private var gestureBase: DocumentState?
    @ObservationIgnored private var lastCoalesceKey: String?
    @ObservationIgnored private var lastEditTime = Date.distantPast
    @ObservationIgnored private var backgroundCache: [String: CGImage] = [:]
    @ObservationIgnored private var undoObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var toastTask: Task<Void, Never>?


    /// The decoded original plus a display-ready preview, prepared off the main thread when possible.
    struct PreparedImage: @unchecked Sendable {
        var decoded: DecodedImage
        var preview: CGImage
    }

    nonisolated static func prepareImage(_ data: Data) throws -> PreparedImage {
        let decoded = try ImageCodec.decode(data)
        return PreparedImage(decoded: decoded, preview: ImageCodec.bitmapCopy(decoded.image, maxPixelDimension: 3200))
    }

    init(id: UUID, created: Date, source: SourceInfo, originalData: Data, image: PreparedImage,
         state: DocumentState, backgroundAssets: [String: Data], exportSettings: ExportSettings = ExportSettings()) {
        self.id = id
        self.created = created
        self.source = source
        self.originalData = originalData
        self.state = state
        self.backgroundAssets = backgroundAssets
        self.exportSettings = exportSettings
        fullSource = RenderSource(image: image.decoded.image)
        previewSource = RenderSource(image: image.preview, pixelFactor: CGFloat(image.preview.width) / CGFloat(image.decoded.image.width))
    }

    convenience init(package: ProjectPackage) throws {
        try self.init(package: package, image: Self.prepareImage(package.originalData))
    }

    convenience init(package: ProjectPackage, image: PreparedImage) {
        let m = package.manifest
        self.init(id: m.id, created: m.created, source: m.source, originalData: package.originalData, image: image,
                  state: m.state, backgroundAssets: package.backgroundAssets, exportSettings: m.export)
    }

    /// A new document from captured or imported image bytes, styled with the default preset.
    convenience init(imageData: Data, kind: CaptureKind, pointScale: Double? = nil, appName: String? = nil) throws {
        let image = try Self.prepareImage(imageData)
        let decoded = image.decoded
        let preset = PresetStore.shared.defaultPreset
        var style = Style().applying(preset.style)
        // A captured window already has its own title bar; don't add a second one by default.
        if kind == .window { style.frame.style = .none }
        var assets: [String: Data] = [:]
        if let asset = PresetStore.shared.assetData(for: preset) { assets[asset.name] = asset.data }
        let source = SourceInfo(
            assetName: "original.\(decoded.fileExtension)",
            pixelWidth: decoded.image.width, pixelHeight: decoded.image.height,
            pointScale: pointScale ?? decoded.pointScale,
            colorProfile: decoded.colorProfile, captureKind: kind, appName: appName
        )
        self.init(id: UUID(), created: Date(), source: source, originalData: imageData, image: image,
                  state: DocumentState(style: style), backgroundAssets: assets)
    }

    // MARK: Geometry & rendering

    var geometry: CompositionGeometry {
        CompositionLayout.compute(sourceSize: source.pixelSize, crop: state.crop, pointScale: source.pointScale, style: state.style)
    }

    /// Source pixels per style point, used to size new annotations consistently.
    var pointScale: CGFloat { CGFloat(source.pointScale) }

    func scene(_ renderSource: RenderSource? = nil, state: DocumentState? = nil) -> RenderScene {
        let st = state ?? self.state
        let g = CompositionLayout.compute(sourceSize: source.pixelSize, crop: st.crop, pointScale: source.pointScale, style: st.style)
        return RenderScene(source: renderSource ?? fullSource, geometry: g, state: st,
                           backgroundImage: backgroundImage(for: st.style.background), systemIsDark: systemIsDark)
    }

    func backgroundImage(for bg: Background) -> CGImage? {
        guard bg.kind == .image, let name = bg.imageAsset else { return nil }
        let key = "\(name)#\(bg.imageBlur)"
        if let cached = backgroundCache[key] { return cached }
        guard let data = backgroundAssets[name], let decoded = try? ImageCodec.decode(data) else { return nil }
        let base = ImageCodec.downsample(decoded.image, maxPixelDimension: 4096)
        let image = ImageCodec.blurred(base, radius: bg.imageBlur / 1000 * Double(max(base.width, base.height)))
        backgroundCache[key] = image
        return image
    }

    func renderExport(scale: CGFloat) throws -> CGImage {
        let matte: RGBA? = exportSettings.format == .jpeg ? exportSettings.matte : nil
        return try CompositionRenderer.render(scene(), scale: scale, matte: matte)
    }

    /// Name shown in the library: the captured window's title, or the capture kind.
    var libraryTitle: String {
        let title = state.style.frame.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { return title }
        if let app = source.appName, !app.isEmpty { return app }
        return switch source.captureKind {
        case .area: "Area"
        case .window: "Window"
        case .display: "Display"
        case .imported: "Imported image"
        case .pasted: "Pasted image"
        }
    }

    func makePackage(includePreview: Bool = true) -> ProjectPackage {
        let manifest = ProjectManifest(id: id, created: created, modified: Date(), source: source, state: state, export: exportSettings)
        return ProjectPackage(manifest: manifest, originalData: originalData, backgroundAssets: backgroundAssets,
                              preview: includePreview ? CompositionRenderer.thumbnailPNG(scene(previewSource)) : nil)
    }

    // MARK: Undo

    /// Applies a change as one undo step. Changes with the same coalescing key in quick succession
    /// (slider drags, typing in a field) merge into a single step.
    func update(_ actionName: String, coalesce key: String? = nil, _ body: (inout DocumentState) -> Void) {
        var next = state
        body(&next)
        guard next != state else { return }
        let now = Date()
        let merges = key != nil && key == lastCoalesceKey && now.timeIntervalSince(lastEditTime) < 1.0
        if gestureBase == nil, !merges { registerUndo(restoring: state, name: actionName) }
        lastCoalesceKey = key
        lastEditTime = now
        state = next
    }

    /// Starts a pointer or text-editing gesture; everything until `endGesture` is one undo step.
    func beginGesture() {
        if gestureBase == nil { gestureBase = state }
        lastCoalesceKey = nil
    }

    func endGesture(_ actionName: String) {
        guard let base = gestureBase else { return }
        gestureBase = nil
        if base != state { registerUndo(restoring: base, name: actionName) }
    }

    func cancelGesture() {
        guard let base = gestureBase else { return }
        gestureBase = nil
        state = base
    }

    var isInGesture: Bool { gestureBase != nil }

    private func registerUndo(restoring old: DocumentState, name: String) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.restore(old, name: name) }
        }
        undoManager.setActionName(name)
    }

    private func restore(_ old: DocumentState, name: String) {
        registerUndo(restoring: state, name: name)
        lastCoalesceKey = nil
        state = old
        let ids = Set(old.annotations.map(\.id))
        selection = selection.intersection(ids)
    }

    private func observeUndoManager() {
        undoObservers.forEach(NotificationCenter.default.removeObserver)
        guard let undoManager else { return }
        let names: [Notification.Name] = [.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange]
        undoObservers = names.map {
            NotificationCenter.default.addObserver(forName: $0, object: undoManager, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.undoTick += 1 }
            }
        }
    }

    // MARK: Tool styles

    @ObservationIgnored private var toolStyleCache: [AnnotationKind: AnnotationStyle] = {
        guard let data = UserDefaults.standard.data(forKey: "toolStyles"),
              let styles = try? JSONDecoder().decode([AnnotationKind: AnnotationStyle].self, from: data) else { return [:] }
        return styles
    }()

    /// Last-used style for a tool, in points.
    func toolStyle(_ kind: AnnotationKind) -> AnnotationStyle {
        toolStyleCache[kind] ?? AnnotationStyle.defaultStyle(for: kind)
    }

    func rememberToolStyle(_ style: AnnotationStyle, for kind: AnnotationKind) {
        toolStyleCache[kind] = style
        UserDefaults.standard.set(try? JSONEncoder().encode(toolStyleCache), forKey: "toolStyles")
        revision += 1
    }

    func newAnnotation(_ kind: AnnotationKind) -> Annotation {
        Annotation(kind: kind, style: toolStyle(kind).scaled(by: Double(pointScale)))
    }

    // MARK: Annotation actions

    var selectedAnnotations: [Annotation] { state.annotations.filter { selection.contains($0.id) } }

    func index(of id: UUID) -> Int? { state.annotations.firstIndex { $0.id == id } }

    func deleteSelection() {
        guard !selection.isEmpty else { return }
        let ids = selection
        update(selection.count == 1 ? "Delete Object" : "Delete Objects") { $0.annotations.removeAll { ids.contains($0.id) } }
        selection = []
    }

    func duplicateSelection() {
        let copies = duplicates(of: selectedAnnotations, offset: 12 * pointScale)
        guard !copies.isEmpty else { return }
        update("Duplicate") { $0.annotations += copies }
        selection = Set(copies.map(\.id))
    }

    func duplicates(of list: [Annotation], offset: CGFloat) -> [Annotation] {
        var next = state.annotations.nextMarkerNumber()
        return list.map {
            var a = $0
            a.id = UUID()
            a.translate(by: CGSize(width: offset, height: offset))
            if a.kind == .marker {
                a.number = next
                next += 1
            }
            return a
        }
    }

    func selectAll() {
        selection = Set(state.annotations.map(\.id))
        if tool != .select { tool = .select }
    }

    func nudge(dx: CGFloat, dy: CGFloat) {
        guard !selection.isEmpty else { return }
        let ids = selection
        update("Move", coalesce: "nudge") {
            for i in $0.annotations.indices where ids.contains($0.annotations[i].id) {
                $0.annotations[i].translate(by: CGSize(width: dx, height: dy))
            }
        }
    }

    func bringForward() { reorder(forward: true) }
    func sendBackward() { reorder(forward: false) }

    private func reorder(forward: Bool) {
        guard !selection.isEmpty else { return }
        let ids = selection
        update(forward ? "Bring Forward" : "Send Backward") { s in
            var list = s.annotations
            let indices = forward ? Array(list.indices.reversed()) : Array(list.indices)
            for i in indices where ids.contains(list[i].id) {
                let j = forward ? i + 1 : i - 1
                guard list.indices.contains(j), !ids.contains(list[j].id) else { continue }
                list.swapAt(i, j)
            }
            s.annotations = list
        }
    }

    func updateSelected(_ name: String, coalesce: String?, _ body: (inout Annotation) -> Void) {
        let ids = selection
        update(name, coalesce: coalesce) {
            for i in $0.annotations.indices where ids.contains($0.annotations[i].id) { body(&$0.annotations[i]) }
        }
    }

    static let annotationPasteboardType = NSPasteboard.PasteboardType("com.local.ScreenshotStudio.annotations")

    func copySelectionToPasteboard() {
        guard let data = try? JSONEncoder().encode(selectedAnnotations) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(data, forType: Self.annotationPasteboardType)
        flash("Copied \(selection.count == 1 ? "object" : "\(selection.count) objects")")
    }

    @discardableResult
    func pasteAnnotations(from pb: NSPasteboard = .general) -> Bool {
        guard let data = pb.data(forType: Self.annotationPasteboardType),
              let list = try? JSONDecoder().decode([Annotation].self, from: data), !list.isEmpty else { return false }
        let existing = Set(state.annotations.map(\.id))
        let offset = list.contains { existing.contains($0.id) } ? 12 * pointScale : 0
        let copies = duplicates(of: list, offset: offset)
        update("Paste") { $0.annotations += copies }
        selection = Set(copies.map(\.id))
        tool = .select
        return true
    }

    // MARK: Style actions

    func applyPreset(_ preset: Preset) {
        if let asset = PresetStore.shared.assetData(for: preset) { backgroundAssets[asset.name] = asset.data }
        update("Apply Preset") { $0.style = $0.style.applying(preset.style) }
    }

    func setBackgroundImage(data: Data, fileExtension: String) {
        let name = "bg-\(UUID().uuidString.prefix(8)).\(fileExtension)"
        backgroundAssets[name] = data
        update("Background Image") {
            $0.style.background.kind = .image
            $0.style.background.imageAsset = name
        }
    }

    func beginCrop() {
        cropDraft = CompositionLayout.normalizedCrop(state.crop, sourceSize: source.pixelSize)
        selection = []
        cropMode = true
    }

    func applyCrop() {
        let full = CGRect(origin: .zero, size: source.pixelSize)
        let r = CompositionLayout.normalizedCrop(cropDraft, sourceSize: source.pixelSize)
        update("Crop") { $0.crop = r == full ? nil : r }
        cropMode = false
    }

    func flash(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }
}
