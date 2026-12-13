import AppKit
import StudioCore
import SwiftUI

struct CanvasRepresentable: NSViewRepresentable {
    let model: EditorModel

    func makeNSView(context: Context) -> CanvasView { CanvasView(model: model) }
    func updateNSView(_ view: CanvasView, context: Context) {}
}

/// Zoomable composition preview and all pointer/keyboard editing.
///
/// Coordinate spaces: source pixels (annotations), composition pixels (layout), and view points.
/// `sourceToView` composes them explicitly; hit testing uses its inverse.
final class CanvasView: NSView, NSTextViewDelegate, NSMenuItemValidation {
    let model: EditorModel

    private enum Drag {
        case none
        case pan(start: CGPoint, startPan: CGPoint)
        case create(start: CGPoint)
        case move(start: CGPoint, originals: [UUID: Annotation])
        case handle(id: UUID, handle: Handle, original: Annotation)
        case marquee(start: CGPoint, current: CGPoint, base: Set<UUID>)
        case crop(handle: Int?, start: CGPoint, original: CGRect)
    }

    private struct BaseKey: Equatable {
        var style: Style
        var crop: CGRect?
        var pixelScale: CGFloat
        var dark: Bool
        var assets: Int
    }

    private var drag = Drag.none
    /// The shape being drawn. It joins the document only on mouse up, so drawing doesn't churn
    /// document state (inspector, autosave, undo) on every mouse move.
    private var liveAnnotation: Annotation?
    private var lastBaseRender: CFTimeInterval = 0
    private var lastZoomEvent: CFTimeInterval = 0
    private var spaceDown = false
    private var baseImage: CGImage?
    private var baseKey: BaseKey?
    private var textView: NSTextView?
    private var textEditIsNew = false
    private var lastTool: Tool = .select

    private let fitMargin: CGFloat = 40
    private let topInset: CGFloat = 64

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL, .png, .tiff])
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Composition canvas")
        setAccessibilityHelp("Use the object list in the inspector to select annotations. Tool shortcuts work while the canvas has focus.")
        observe()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private func observe() {
        withObservationTracking {
            _ = model.revision
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.needsDisplay = true
                if self.model.tool != self.lastTool {
                    self.lastTool = self.model.tool
                    self.window?.invalidateCursorRects(for: self)
                    if self.textView != nil, self.model.tool != .text { self.endTextEditing() }
                }
                self.syncTextEditorFrame()
                self.observe()
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        model.systemIsDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        viewDidChangeEffectiveAppearance()
        if window != nil { window?.makeFirstResponder(self) }
    }

    // MARK: Transforms

    private var showsPlainSource: Bool { model.cropMode || model.compareOriginal }

    private var plainGeometry: CompositionGeometry {
        var style = Style(background: Background(kind: .transparent))
        style.layout.paddingX = 0
        style.layout.cornerRadius = 0
        style.layout.shadow.kind = .none
        return CompositionLayout.compute(sourceSize: model.source.pixelSize, crop: nil, pointScale: model.pointScale, style: style)
    }

    private var geometry: CompositionGeometry { showsPlainSource ? plainGeometry : model.geometry }

    /// View points per composition pixel, and the composition origin in view coordinates.
    private func viewTransform(_ g: CompositionGeometry) -> (scale: CGFloat, origin: CGPoint) {
        let availW = max(bounds.width - 2 * fitMargin, 50)
        let availH = max(bounds.height - topInset - fitMargin, 50)
        let fit = min(availW / g.canvasSize.width, availH / g.canvasSize.height, 1 / model.pointScale)
        let scale = model.zoom.map { $0 / model.pointScale } ?? fit
        let pan = model.zoom == nil ? .zero : model.pan
        let center = CGPoint(x: bounds.midX, y: topInset + availH / 2)
        let backing = window?.backingScaleFactor ?? 2
        let origin = CGPoint(
            x: ((center.x - g.canvasSize.width * scale / 2 + pan.x) * backing).rounded() / backing,
            y: ((center.y - g.canvasSize.height * scale / 2 + pan.y) * backing).rounded() / backing
        )
        return (scale, origin)
    }

    private func sourceToView(_ g: CompositionGeometry) -> CGAffineTransform {
        let t = viewTransform(g)
        return g.sourceToComposition
            .concatenating(CGAffineTransform(scaleX: t.scale, y: t.scale))
            .concatenating(CGAffineTransform(translationX: t.origin.x, y: t.origin.y))
    }

    private func sourcePoint(_ event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil).applying(sourceToView(geometry).inverted())
    }

    /// Hit-test slop in source pixels, constant on screen.
    private var tolerance: CGFloat {
        let g = geometry
        return 6 / max(viewTransform(g).scale * g.imageScale, 0.0001)
    }

    private func clampToImage(_ p: CGPoint) -> CGPoint {
        let c = model.geometry.crop
        return CGPoint(x: min(max(p.x, c.minX), c.maxX), y: min(max(p.y, c.minY), c.maxY))
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        Theme.workspace.setFill()
        bounds.fill()

        let g = geometry
        let t = viewTransform(g)
        publishZoom(t.scale)
        let canvasRect = CGRect(origin: t.origin, size: CGSize(width: g.canvasSize.width * t.scale, height: g.canvasSize.height * t.scale))

        if showsPlainSource {
            drawCheckerboard(ctx, in: canvasRect)
            ctx.saveGState()
            ctx.translateBy(x: t.origin.x, y: t.origin.y)
            ctx.scaleBy(x: t.scale, y: t.scale)
            CompositionRenderer.drawImage(ctx, model.previewSource.image, in: CGRect(origin: .zero, size: model.source.pixelSize))
            if model.compareOriginal == false {
                ctx.restoreGState()
                drawCropOverlay(ctx, g)
                return
            }
            ctx.restoreGState()
            return
        }

        // Lift the export canvas off the workspace like a card, so light presets don't blend in.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 24, color: NSColor.black.withAlphaComponent(0.12).cgColor)
        if model.state.style.background.kind == .transparent {
            drawCheckerboard(ctx, in: canvasRect)
        } else {
            ctx.setFillColor(NSColor.windowBackgroundColor.cgColor)
            ctx.fill(canvasRect)
        }
        ctx.restoreGState()

        var scene = model.scene(model.previewSource)
        if let liveAnnotation { scene.state.annotations.append(liveAnnotation) }
        // The text view draws the text being edited, so its caret and glyphs always agree.
        if let id = model.editingTextID, let i = scene.state.annotations.firstIndex(where: { $0.id == id }) {
            scene.state.annotations[i].style.color = scene.state.annotations[i].style.color.withAlpha(0)
        }
        if let base = base(for: scene, scale: t.scale) {
            ctx.saveGState()
            ctx.interpolationQuality = .high
            CompositionRenderer.drawImage(ctx, base, in: canvasRect)
            ctx.restoreGState()
        }
        ctx.saveGState()
        ctx.translateBy(x: t.origin.x, y: t.origin.y)
        ctx.scaleBy(x: t.scale, y: t.scale)
        CompositionRenderer.drawAnnotations(ctx, scene)
        CompositionRenderer.drawChrome(ctx, scene)
        ctx.restoreGState()

        drawSelection(ctx, g)
        if case let .marquee(start, current, _) = drag {
            let r = CGRect(x: min(start.x, current.x), y: min(start.y, current.y), width: abs(current.x - start.x), height: abs(current.y - start.y))
            ctx.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor)
            ctx.fill(r)
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(r.insetBy(dx: 0.5, dy: 0.5))
        }
    }

    /// The background, frame, shadow, and screenshot change rarely, so they're cached as one bitmap and
    /// annotations draw live on top. Rendering it is the canvas's most expensive step (mostly shadow blur).
    private func base(for scene: RenderScene, scale: CGFloat) -> CGImage? {
        let g = scene.geometry
        let backing = window?.backingScaleFactor ?? 2
        // Quantized, so a few points of layout change (window or inspector resizing) reuse the cache.
        var pixelScale = min(1, (scale * backing * 8).rounded(.up) / 8)
        let longest = max(g.canvasSize.width, g.canvasSize.height) * pixelScale
        if longest > 6000 { pixelScale *= 6000 / longest }
        let key = BaseKey(style: scene.state.style, crop: scene.state.crop, pixelScale: pixelScale,
                          dark: scene.systemIsDark, assets: model.backgroundAssets.count)
        if key == baseKey, let baseImage { return baseImage }

        // Mid-zoom, only the resolution is stale: stretch the bitmap we have, as Preview does, and render
        // it sharp once the gesture pauses. Re-rendering per tick (shadow blur included) made zoom stutter.
        let now = CACurrentMediaTime()
        if let baseImage, var stale = baseKey, now - lastZoomEvent < 0.2 {
            stale.pixelScale = key.pixelScale
            if stale == key {
                NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(refineBase), object: nil)
                perform(#selector(refineBase), with: nil, afterDelay: 0.2)
                return baseImage
            }
        }

        // Re-rendering again within a moment means something is being dragged (a slider, the window edge):
        // render a half-resolution draft to keep up, and a sharp one once it settles.
        let continuous = now - lastBaseRender < 0.25
        lastBaseRender = now
        let renderScale = continuous ? pixelScale / 2 : pixelScale
        var s = scene
        if renderScale * g.imageScale > model.previewSource.pixelFactor + 0.01 { s.source = model.fullSource }
        baseImage = CompositionRenderer.renderBase(s, scale: renderScale)
        baseKey = key
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(refineBase), object: nil)
        if continuous { perform(#selector(refineBase), with: nil, afterDelay: 0.15) }
        return baseImage
    }

    @objc private func refineBase() {
        baseKey = nil
        lastBaseRender = 0
        needsDisplay = true
    }

    private func drawCheckerboard(_ ctx: CGContext, in rect: CGRect) {
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.setFillColor(NSColor(white: 0.98, alpha: 1).cgColor)
        ctx.fill(rect)
        ctx.setFillColor(NSColor(white: 0.86, alpha: 1).cgColor)
        let size: CGFloat = 8
        var y = rect.minY
        var row = 0
        while y < rect.maxY {
            var x = rect.minX + (row % 2 == 0 ? 0 : size)
            while x < rect.maxX {
                ctx.fill(CGRect(x: x, y: y, width: size, height: size))
                x += size * 2
            }
            y += size
            row += 1
        }
        ctx.restoreGState()
    }

    private func drawSelection(_ ctx: CGContext, _ g: CompositionGeometry) {
        let toView = sourceToView(g)
        let accent = NSColor.controlAccentColor
        if let id = model.editingTextID, let a = model.state.annotations.first(where: { $0.id == id }) {
            let r = a.textLayout.box.applying(toView).insetBy(dx: -4, dy: -3).integral.insetBy(dx: 0.5, dy: 0.5)
            ctx.setStrokeColor(accent.withAlphaComponent(0.7).cgColor)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            ctx.stroke(r)
            ctx.setLineDash(phase: 0, lengths: [])
        }
        let selected = model.selectedAnnotations.filter { $0.id != model.editingTextID }
        for a in selected {
            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineWidth(1)
            if a.kind.isSegment, a.points.count >= 2 {
                continue
            }
            let r = a.bounds.applying(toView).insetBy(dx: -3, dy: -3).integral.insetBy(dx: 0.5, dy: 0.5)
            ctx.stroke(r)
        }
        guard selected.count == 1, let a = selected.first else {
            for a in selected where a.kind.isSegment {
                for (_, p) in a.handles { drawHandle(ctx, at: p.applying(toView)) }
            }
            return
        }
        for (_, p) in a.handles { drawHandle(ctx, at: p.applying(toView)) }
    }

    private func drawHandle(_ ctx: CGContext, at p: CGPoint) {
        let r = CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 2, cornerHeight: 2, transform: nil))
        ctx.fillPath()
        ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
        ctx.setLineWidth(1.5)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 2, cornerHeight: 2, transform: nil))
        ctx.strokePath()
    }

    private func cropHandles(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.midY),
         CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)]
    }

    private func drawCropOverlay(_ ctx: CGContext, _ g: CompositionGeometry) {
        let toView = sourceToView(g)
        let full = CGRect(origin: .zero, size: model.source.pixelSize).applying(toView)
        let r = model.cropDraft.applying(toView)
        ctx.saveGState()
        ctx.addRect(full)
        ctx.addRect(r)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.5).cgColor)
        ctx.fillPath(using: .evenOdd)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.35).cgColor)
        ctx.setLineWidth(1)
        for i in 1...2 {
            let x = r.minX + r.width * CGFloat(i) / 3, y = r.minY + r.height * CGFloat(i) / 3
            ctx.strokeLineSegments(between: [CGPoint(x: x, y: r.minY), CGPoint(x: x, y: r.maxY), CGPoint(x: r.minX, y: y), CGPoint(x: r.maxX, y: y)])
        }
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(r)
        for p in cropHandles(r) { drawHandle(ctx, at: p) }
        ctx.restoreGState()

        let label = "\(Int(model.cropDraft.width)) × \(Int(model.cropDraft.height)) px" as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white]
        let size = label.size(withAttributes: attrs)
        let box = CGRect(x: r.midX - size.width / 2 - 6, y: min(r.maxY + 8, bounds.maxY - size.height - 12), width: size.width + 12, height: size.height + 4)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
        label.draw(at: CGPoint(x: box.minX + 6, y: box.minY + 2), withAttributes: attrs)
    }

    private func publishZoom(_ scale: CGFloat) {
        let z = scale * model.pointScale
        if abs(z - model.displayZoom) > 0.0001 {
            DispatchQueue.main.async { [model] in model.displayZoom = z }
        }
    }

    // MARK: Cursor

    override func resetCursorRects() {
        let cursor: NSCursor = spaceDown ? .openHand : (model.tool == .select || model.cropMode ? .arrow : model.tool == .text ? .iBeam : .crosshair)
        addCursorRect(bounds, cursor: cursor)
    }

    // MARK: Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if textView != nil { endTextEditing() }
        let viewPoint = convert(event.locationInWindow, from: nil)
        if spaceDown {
            beginPan(viewPoint)
            return
        }
        if model.cropMode {
            cropMouseDown(viewPoint)
            return
        }
        if model.compareOriginal { return }

        let p = sourcePoint(event)
        let shift = event.modifierFlags.contains(.shift)
        let option = event.modifierFlags.contains(.option)

        if let (id, handle) = handleHit(viewPoint), let original = model.state.annotations.first(where: { $0.id == id }) {
            model.beginGesture()
            drag = .handle(id: id, handle: handle, original: original)
            return
        }

        switch model.tool {
        case .select:
            if event.clickCount == 2, let hit = topmostHit(p), hit.kind == .text {
                model.selection = [hit.id]
                beginTextEditing(hit.id, isNew: false)
                return
            }
            if let hit = topmostHit(p) {
                if shift {
                    if model.selection.contains(hit.id) { model.selection.remove(hit.id) } else { model.selection.insert(hit.id) }
                } else if !model.selection.contains(hit.id) {
                    model.selection = [hit.id]
                }
                guard model.selection.contains(hit.id) else { return }
                model.beginGesture()
                if option {
                    let copies = model.duplicates(of: model.selectedAnnotations, offset: 0)
                    model.state.annotations += copies
                    model.selection = Set(copies.map(\.id))
                }
                let originals = Dictionary(uniqueKeysWithValues: model.selectedAnnotations.map { ($0.id, $0) })
                drag = .move(start: p, originals: originals)
            } else {
                let base = shift ? model.selection : []
                model.selection = base
                drag = .marquee(start: viewPoint, current: viewPoint, base: base)
            }
        case .text:
            if let hit = topmostHit(p), hit.kind == .text {
                model.selection = [hit.id]
                beginTextEditing(hit.id, isNew: false)
                return
            }
            var a = model.newAnnotation(.text)
            let start = clampToImage(p)
            a.rect = CGRect(x: start.x, y: start.y - a.style.fontSize * 0.6, width: 0, height: 0)
            model.beginGesture()
            model.state.annotations.append(a)
            model.selection = [a.id]
            beginTextEditing(a.id, isNew: true)
        case .marker:
            var a = model.newAnnotation(.marker)
            let d = a.style.fontSize * 1.6
            let c = clampToImage(p)
            a.rect = CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)
            a.number = model.state.annotations.nextMarkerNumber()
            model.update("Add Marker") { $0.annotations.append(a) }
            model.selection = [a.id]
        default:
            guard let kind = model.tool.kind else { return }
            var a = model.newAnnotation(kind)
            let start = clampToImage(p)
            a.points = kind == .pen ? [start] : [start, start]
            a.rect = CGRect(origin: start, size: .zero)
            model.selection = []
            liveAnnotation = a
            drag = .create(start: start)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let viewPoint = convert(event.locationInWindow, from: nil)
        let shift = event.modifierFlags.contains(.shift)
        switch drag {
        case .none:
            break
        case let .pan(start, startPan):
            model.pan = CGPoint(x: startPan.x + viewPoint.x - start.x, y: startPan.y + viewPoint.y - start.y)
        case let .create(start):
            guard var a = liveAnnotation else { return }
            let p = clampToImage(sourcePoint(event))
            switch a.kind {
            case .pen:
                if let last = a.points.last, hypot(p.x - last.x, p.y - last.y) >= tolerance * 0.25 { a.points.append(p) }
            case .arrow, .line:
                a.points = [start, shift ? snapAngle(from: start, to: p) : p]
            default:
                a.rect = dragRect(from: start, to: p, constrain: shift)
            }
            liveAnnotation = a
            needsDisplay = true
        case let .move(start, originals):
            let p = sourcePoint(event)
            var d = CGSize(width: p.x - start.x, height: p.y - start.y)
            if shift { abs(d.width) > abs(d.height) ? (d.height = 0) : (d.width = 0) }
            var list = model.state.annotations
            for i in list.indices {
                guard var a = originals[list[i].id] else { continue }
                a.translate(by: d)
                list[i] = a
            }
            model.state.annotations = list
        case let .handle(id, handle, original):
            guard let i = model.index(of: id) else { return }
            var a = model.state.annotations[i]
            a.moveHandle(handle, of: original, to: clampToImage(sourcePoint(event)), constrain: shift)
            model.state.annotations[i] = a
        case let .marquee(start, _, base):
            drag = .marquee(start: start, current: viewPoint, base: base)
            let toSource = sourceToView(geometry).inverted()
            let r = CGRect(x: min(start.x, viewPoint.x), y: min(start.y, viewPoint.y), width: abs(viewPoint.x - start.x), height: abs(viewPoint.y - start.y))
                .applying(toSource)
            let hits = model.state.annotations.filter { $0.bounds.intersects(r) }.map(\.id)
            model.selection = base.union(hits)
            needsDisplay = true
        case let .crop(handle, start, original):
            cropDragged(viewPoint, handle: handle, start: start, original: original, shift: shift)
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { drag = .none; needsDisplay = true }
        switch drag {
        case .create:
            guard var a = liveAnnotation else { return }
            liveAnnotation = nil
            let b = a.kind == .pen ? a.bounds : (a.kind.isSegment ? CGRect(origin: a.points[0], size: .zero).union(CGRect(origin: a.points[1], size: .zero)) : a.rect)
            if a.kind != .pen, max(b.width, b.height) < tolerance * 0.5 { return }
            if a.kind == .pen { a.points = simplify(a.points, tolerance: tolerance * 0.08) }
            model.update("Add \(a.kind.displayName)") { $0.annotations.append(a) }
            // Freehand strokes aren't selected: their bounding-box handles would catch the next stroke.
            if a.kind != .pen { model.selection = [a.id] }
        case .move:
            model.endGesture("Move")
        case .handle:
            model.endGesture("Resize")
        default:
            break
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        let p = sourcePoint(event)
        if let hit = topmostHit(p), !model.selection.contains(hit.id) { model.selection = [hit.id] }
        let menu = NSMenu()
        if !model.selection.isEmpty {
            menu.addItem(withTitle: "Duplicate", action: #selector(ProjectDocument.duplicateSelection(_:)), keyEquivalent: "")
            menu.addItem(withTitle: "Bring Forward", action: #selector(ProjectDocument.bringForward(_:)), keyEquivalent: "")
            menu.addItem(withTitle: "Send Backward", action: #selector(ProjectDocument.sendBackward(_:)), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "Delete", action: #selector(delete(_:)), keyEquivalent: "")
        } else {
            menu.addItem(withTitle: "Copy Image", action: #selector(ProjectDocument.copyImage(_:)), keyEquivalent: "")
            menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    private func beginPan(_ viewPoint: CGPoint) {
        if model.zoom == nil {
            model.zoom = model.displayZoom
            model.pan = .zero
        }
        drag = .pan(start: viewPoint, startPan: model.pan)
        NSCursor.closedHand.set()
    }

    private func topmostHit(_ p: CGPoint) -> Annotation? {
        model.state.annotations.last { $0.hitTest(p, tolerance: tolerance) }
    }

    private func handleHit(_ viewPoint: CGPoint) -> (UUID, Handle)? {
        guard model.selection.count == 1, let a = model.selectedAnnotations.first else { return nil }
        let toView = sourceToView(geometry)
        for (h, p) in a.handles {
            let v = p.applying(toView)
            if hypot(v.x - viewPoint.x, v.y - viewPoint.y) <= 7 { return (a.id, h) }
        }
        return nil
    }

    // MARK: Crop

    private func cropMouseDown(_ viewPoint: CGPoint) {
        let toView = sourceToView(geometry)
        let r = model.cropDraft.applying(toView)
        let handle = cropHandles(r).firstIndex { hypot($0.x - viewPoint.x, $0.y - viewPoint.y) <= 8 }
        let start = viewPoint.applying(toView.inverted())
        if handle == nil, !r.contains(viewPoint) {
            model.cropDraft = CGRect(origin: start, size: .zero)
            drag = .crop(handle: 4, start: start, original: CGRect(origin: start, size: .zero))
            return
        }
        drag = .crop(handle: handle, start: start, original: model.cropDraft)
    }

    private func cropDragged(_ viewPoint: CGPoint, handle: Int?, start: CGPoint, original: CGRect, shift: Bool) {
        let p = viewPoint.applying(sourceToView(geometry).inverted())
        let full = CGRect(origin: .zero, size: model.source.pixelSize)
        var r: CGRect
        if let handle {
            var a = Annotation(kind: .rectangle, rect: original, style: AnnotationStyle())
            a.moveHandle(.box(handle), of: a, to: p, constrain: shift)
            r = a.rect
        } else {
            r = original.offsetBy(dx: p.x - start.x, dy: p.y - start.y)
            r.origin.x = min(max(r.minX, 0), full.width - r.width)
            r.origin.y = min(max(r.minY, 0), full.height - r.height)
        }
        model.cropDraft = r.intersection(full).integral
    }

    // MARK: Scroll & zoom

    override func scrollWheel(with event: NSEvent) {
        let viewPoint = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) || !event.hasPreciseScrollingDeltas {
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.01 : event.scrollingDeltaY * 0.1
            zoom(by: exp(delta), around: viewPoint)
            return
        }
        if model.zoom == nil {
            model.zoom = model.displayZoom
            model.pan = .zero
        }
        model.pan = CGPoint(x: model.pan.x + event.scrollingDeltaX, y: model.pan.y + event.scrollingDeltaY)
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, around: convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) {
        model.zoom == nil ? zoom(by: 2, around: convert(event.locationInWindow, from: nil)) : (model.zoom = nil)
    }

    func zoom(by factor: CGFloat, around viewPoint: CGPoint) {
        let g = geometry
        let t = viewTransform(g)
        lastZoomEvent = CACurrentMediaTime()
        let newZoom = min(max(model.displayZoom * factor, 0.05), 16)
        let newScale = newZoom / model.pointScale
        let compPoint = CGPoint(x: (viewPoint.x - t.origin.x) / t.scale, y: (viewPoint.y - t.origin.y) / t.scale)
        let newOrigin = CGPoint(x: viewPoint.x - compPoint.x * newScale, y: viewPoint.y - compPoint.y * newScale)
        let availH = max(bounds.height - topInset - fitMargin, 50)
        let center = CGPoint(x: bounds.midX, y: topInset + availH / 2)
        model.zoom = newZoom
        model.pan = CGPoint(x: newOrigin.x - center.x + g.canvasSize.width * newScale / 2,
                            y: newOrigin.y - center.y + g.canvasSize.height * newScale / 2)
        model.displayZoom = newZoom
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let commandish = flags.contains(.command) || flags.contains(.control) || flags.contains(.option)
        switch Int(event.keyCode) {
        case 53: // Escape
            cancelCurrentAction()
            return
        case 51, 117: // Delete, Forward Delete
            if !model.cropMode { model.deleteSelection() }
            return
        case 36, 76: // Return, Enter
            if model.cropMode {
                model.applyCrop()
            } else if model.selection.count == 1, let a = model.selectedAnnotations.first, a.kind == .text {
                beginTextEditing(a.id, isNew: false)
            }
            return
        case 49: // Space
            if !spaceDown {
                spaceDown = true
                window?.invalidateCursorRects(for: self)
            }
            return
        case 123, 124, 125, 126:
            guard !commandish else { break }
            let step: CGFloat = flags.contains(.shift) ? 10 : 1
            let d: (CGFloat, CGFloat) = switch Int(event.keyCode) {
            case 123: (-step, 0)
            case 124: (step, 0)
            case 125: (0, step)
            default: (0, -step)
            }
            model.nudge(dx: d.0, dy: d.1)
            return
        default:
            break
        }
        if !commandish, !model.cropMode, !model.compareOriginal, event.charactersIgnoringModifiers?.lowercased() == "c" {
            model.beginCrop()
            return
        }
        if !commandish, !model.cropMode, let chars = event.charactersIgnoringModifiers, let tool = Tool.forKey(chars) {
            model.tool = tool
            if tool != .select { model.selection = [] }
            return
        }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            spaceDown = false
            window?.invalidateCursorRects(for: self)
            return
        }
        super.keyUp(with: event)
    }

    override func cancelOperation(_ sender: Any?) { cancelCurrentAction() }

    private func cancelCurrentAction() {
        switch drag {
        case .none:
            if model.cropMode {
                model.cropMode = false
            } else if model.compareOriginal {
                model.compareOriginal = false
            } else if !model.selection.isEmpty {
                model.selection = []
            } else {
                model.tool = .select
            }
        case .create:
            liveAnnotation = nil
            drag = .none
            needsDisplay = true
        default:
            model.cancelGesture()
            drag = .none
        }
    }

    // MARK: Edit actions (first responder)

    @objc func delete(_ sender: Any?) { model.deleteSelection() }

    @objc override func selectAll(_ sender: Any?) { model.selectAll() }

    @objc func copy(_ sender: Any?) {
        if model.selection.isEmpty {
            (window?.windowController?.document as? ProjectDocument)?.copyImage(sender)
        } else {
            model.copySelectionToPasteboard()
        }
    }

    @objc func cut(_ sender: Any?) {
        guard !model.selection.isEmpty else { return }
        model.copySelectionToPasteboard()
        model.deleteSelection()
    }

    @objc func paste(_ sender: Any?) {
        if model.pasteAnnotations() { return }
        AppController.shared.openImage(from: .general)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(delete(_:)), #selector(cut(_:)): !model.selection.isEmpty
        case #selector(paste(_:)): AppController.pasteboardHasContent(.general)
        default: true
        }
    }

    // MARK: Text editing

    func beginTextEditing(_ id: UUID, isNew: Bool) {
        endTextEditing()
        guard let a = model.state.annotations.first(where: { $0.id == id }) else { return }
        if !isNew { model.beginGesture() }
        textEditIsNew = isNew
        model.editingTextID = id
        let tv = NSTextView(frame: .zero)
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = false
        tv.drawsBackground = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = false
        tv.isHorizontallyResizable = false
        tv.isVerticallyResizable = false
        tv.string = a.text
        tv.delegate = self
        tv.setAccessibilityLabel("Text annotation")
        addSubview(tv)
        textView = tv
        syncTextEditorFrame()
        window?.makeFirstResponder(tv)
        tv.selectAll(nil)
    }

    private func syncTextEditorFrame() {
        guard let tv = textView, let id = model.editingTextID, let a = model.state.annotations.first(where: { $0.id == id }) else { return }
        let g = geometry
        let t = viewTransform(g)
        let layout = a.textLayout
        let viewScale = t.scale * g.imageScale
        // Lay out in source pixels with the renderer's exact attributes, and let the view's bounds scale it
        // to the zoom. A font resized to the zoom instead lays out differently (SF switches optical sizes),
        // which is what made the caret drift away from the text.
        let attributes = layout.attributed.attributes(at: 0, effectiveRange: nil)
        let font = attributes[.font] as? NSFont
        if tv.font != font { tv.font = font }
        tv.textColor = attributes[.foregroundColor] as? NSColor
        tv.insertionPointColor = tv.textColor ?? .labelColor
        tv.defaultParagraphStyle = attributes[.paragraphStyle] as? NSParagraphStyle
        tv.typingAttributes = attributes
        if let style = tv.defaultParagraphStyle, let storage = tv.textStorage {
            storage.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: storage.length))
        }
        // One spare pixel so a just-typed character never wraps before the next layout pass catches up.
        let size = CGSize(width: layout.textRect.width + 1, height: layout.textRect.height)
        tv.textContainer?.containerSize = CGSize(width: size.width, height: 100_000)
        let origin = layout.textRect.origin.applying(sourceToView(g))
        tv.frame = CGRect(origin: origin, size: CGSize(width: size.width * viewScale, height: size.height * viewScale))
        tv.bounds = CGRect(origin: .zero, size: size)
        needsDisplay = true
    }

    func textDidChange(_ notification: Notification) {
        guard let tv = textView, let id = model.editingTextID, let i = model.index(of: id) else { return }
        model.state.annotations[i].text = tv.string
        syncTextEditorFrame()
    }

    func textDidEndEditing(_ notification: Notification) {
        endTextEditing()
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(cancelOperation(_:)) {
            endTextEditing()
            window?.makeFirstResponder(self)
            return true
        }
        return false
    }

    func endTextEditing() {
        guard let tv = textView else { return }
        textView = nil
        tv.delegate = nil
        tv.removeFromSuperview()
        if let id = model.editingTextID, let i = model.index(of: id) {
            if model.state.annotations[i].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                model.state.annotations.remove(at: i)
                model.selection.remove(id)
            }
        }
        model.editingTextID = nil
        model.endGesture(textEditIsNew ? "Add Text" : "Edit Text")
        needsDisplay = true
    }

    // MARK: Drag & drop

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        AppController.pasteboardHasImage(sender.draggingPasteboard) ? .copy : []
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        AppController.shared.openImage(from: sender.draggingPasteboard)
    }
}
