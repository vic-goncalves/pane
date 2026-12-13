import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit
import StudioCore
import SwiftUI

struct CaptureResult {
    var image: CGImage
    /// Pixels per point of the captured display or window.
    var pointScale: CGFloat
    var kind: CaptureKind
    var title: String?
    var appName: String?
}

/// A display image frozen before selection so content can't change between selecting and cropping.
struct FrozenDisplay {
    var screen: NSScreen
    var image: CGImage
    /// Image pixels per screen point, measured from the actual capture.
    var scale: CGFloat { CGFloat(image.width) / screen.frame.width }
}

struct WindowCandidate {
    var window: SCWindow
    /// Global coordinates, top-left origin of the primary display (CoreGraphics space).
    var frame: CGRect
    var appName: String
    var title: String
}

enum CaptureService {
    static func screenID(_ screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    /// Height of the primary display, for converting between Cocoa (bottom-left) and CG (top-left) global coordinates.
    @MainActor static var primaryHeight: CGFloat {
        (NSScreen.screens.first { $0.frame.origin == .zero } ?? NSScreen.screens.first)?.frame.height ?? 0
    }

    static func shareableContent() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    @MainActor
    static func freezeDisplays(content: SCShareableContent, includeCursor: Bool) async throws -> [FrozenDisplay] {
        let ownApp = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        var result: [FrozenDisplay] = []
        for screen in NSScreen.screens {
            guard let id = screenID(screen), let display = content.displays.first(where: { $0.displayID == id }) else { continue }
            let filter = SCContentFilter(display: display, excludingApplications: ownApp, exceptingWindows: [])
            let config = SCStreamConfiguration()
            let scale = CGFloat(filter.pointPixelScale)
            config.width = Int((filter.contentRect.width * scale).rounded())
            config.height = Int((filter.contentRect.height * scale).rounded())
            config.showsCursor = includeCursor
            config.captureResolution = .best
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            result.append(FrozenDisplay(screen: screen, image: image))
        }
        if result.isEmpty { throw CaptureError.noDisplays }
        return result
    }

    /// Normal app windows, front to back.
    static func windowCandidates(content: SCShareableContent) -> [WindowCandidate] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let order = Dictionary(info.enumerated().compactMap { i, w in (w[kCGWindowNumber as String] as? CGWindowID).map { ($0, i) } },
                               uniquingKeysWith: { a, _ in a })
        return content.windows
            .filter { w in
                w.windowLayer == 0 && w.isOnScreen && w.frame.width > 40 && w.frame.height > 40
                    && w.owningApplication?.processID != ownPID
            }
            .sorted { (order[$0.windowID] ?? .max) < (order[$1.windowID] ?? .max) }
            .map { WindowCandidate(window: $0, frame: $0.frame, appName: $0.owningApplication?.applicationName ?? "", title: $0.title ?? "") }
    }

    static func captureWindow(_ candidate: WindowCandidate, includeShadow: Bool) async throws -> CaptureResult {
        let filter = SCContentFilter(desktopIndependentWindow: candidate.window)
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.width = Int((filter.contentRect.width * scale).rounded())
        config.height = Int((filter.contentRect.height * scale).rounded())
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = !includeShadow
        config.captureResolution = .best
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let title = candidate.title.isEmpty ? candidate.appName : candidate.title
        return CaptureResult(image: image, pointScale: scale, kind: .window, title: title, appName: candidate.appName)
    }
}

enum CaptureError: LocalizedError {
    case noDisplays

    var errorDescription: String? { "No displays were available to capture." }
}

// MARK: - Overlay

enum OverlaySelection {
    case area(FrozenDisplay, CGRect)
    case window(WindowCandidate)
    case display(FrozenDisplay)
}

@MainActor
@Observable
final class CaptureOverlayController {
    /// Switchable while the overlay is up: Space toggles area and window, the bottom bar picks any mode.
    private(set) var mode: CaptureMode
    @ObservationIgnored private var windows: [OverlayWindow] = []
    @ObservationIgnored private var bar: NSPanel?
    @ObservationIgnored private var completion: ((OverlaySelection?) -> Void)?
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored let candidates: [WindowCandidate]
    @ObservationIgnored var hoveredWindow: WindowCandidate?
    @ObservationIgnored var hoveredScreen: NSScreen?

    init(mode: CaptureMode, displays: [FrozenDisplay], candidates: [WindowCandidate], completion: @escaping (OverlaySelection?) -> Void) {
        self.mode = mode
        self.candidates = candidates
        self.completion = completion
        windows = displays.map { OverlayWindow(display: $0, controller: self) }
    }

    /// The overlay is a non-activating panel, so the frontmost app (even a full-screen one) keeps its Space and focus.
    func show() {
        let mouse = NSEvent.mouseLocation
        for w in windows {
            w.orderFrontRegardless()
            if w.display.screen.frame.contains(mouse) { w.makeKey() }
        }
        if !windows.contains(where: \.isKeyWindow) { windows.first?.makeKey() }
        HotKeyCenter.shared.registerTransient(keyCode: kVK_Escape) { [weak self] in self?.finish(nil) }
        HotKeyCenter.shared.registerTransient(keyCode: kVK_Space) { [weak self] in self?.toggleAreaWindow() }
        // Also handle keys directly in case the overlay does get keyboard focus.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            switch Int(event.keyCode) {
            case kVK_Escape: self?.finish(nil)
            case kVK_Space: self?.toggleAreaWindow()
            default: return event
            }
            return nil
        }
        showBar(on: windows.first { $0.display.screen.frame.contains(mouse) }?.display.screen ?? windows.first?.display.screen)
        updateHover()
    }

    func setMode(_ newMode: CaptureMode) {
        guard newMode != mode else { return }
        mode = newMode
        for w in windows {
            (w.contentView as? OverlayView)?.resetSelection()
            w.invalidateCursorRects(for: w.contentView!)
        }
        updateHover()
    }

    /// Like ⇧⌘4 then Space in macOS.
    private func toggleAreaWindow() {
        setMode(mode == .area ? .window : .area)
    }

    private func showBar(on screen: NSScreen?) {
        guard let screen else { return }
        let host = FirstMouseHostingView(rootView: CaptureModeBar(controller: self))
        host.frame.size = host.fittingSize
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: host.frame.size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = host
        panel.setFrameOrigin(CGPoint(x: screen.frame.midX - host.frame.width / 2, y: screen.frame.minY + 56))
        panel.orderFrontRegardless()
        bar = panel
    }

    func updateHover() {
        let mouse = NSEvent.mouseLocation
        hoveredScreen = windows.first { $0.display.screen.frame.contains(mouse) }?.display.screen
        if mode == .window {
            let cg = CGPoint(x: mouse.x, y: CaptureService.primaryHeight - mouse.y)
            hoveredWindow = candidates.first { $0.frame.contains(cg) }
        }
        windows.forEach { $0.contentView?.needsDisplay = true }
    }

    func finish(_ selection: OverlaySelection?) {
        HotKeyCenter.shared.unregisterTransient()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        bar?.orderOut(nil)
        bar = nil
        windows.forEach { $0.orderOut(nil) }
        windows = []
        let completion = self.completion
        self.completion = nil
        completion?(selection)
    }
}

final class OverlayWindow: NSPanel {
    let display: FrozenDisplay

    @MainActor
    init(display: FrozenDisplay, controller: CaptureOverlayController) {
        self.display = display
        super.init(contentRect: display.screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = OverlayView(display: display, controller: controller)
        setFrame(display.screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }
}

final class OverlayView: NSView {
    let display: FrozenDisplay
    weak var controller: CaptureOverlayController?
    private var dragStart: CGPoint?
    private var dragCurrent: CGPoint?
    private var pointer: CGPoint?
    private var rawPointer: CGPoint?

    init(display: FrozenDisplay, controller: CaptureOverlayController) {
        self.display = display
        self.controller = controller
        super.init(frame: CGRect(origin: .zero, size: display.screen.frame.size))
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect, .mouseEnteredAndExited, .cursorUpdate], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var mode: CaptureMode { controller?.mode ?? .area }

    func resetSelection() {
        dragStart = nil
        dragCurrent = nil
        rawPointer = nil
        needsDisplay = true
    }

    override func cursorUpdate(with event: NSEvent) {
        (mode == .area ? NSCursor.crosshair : NSCursor.pointingHand).set()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: mode == .area ? .crosshair : .pointingHand)
    }

    override func mouseMoved(with event: NSEvent) {
        pointer = convert(event.locationInWindow, from: nil)
        controller?.updateHover()
        cursorUpdate(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        pointer = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard mode == .area else { return }
        dragStart = clamp(convert(event.locationInWindow, from: nil))
        dragCurrent = dragStart
    }

    override func mouseDragged(with event: NSEvent) {
        guard mode == .area, dragStart != nil else { return }
        // Dragged events keep arriving here even beyond this display, so the selection stays on one display.
        let raw = convert(event.locationInWindow, from: nil)
        rawPointer = raw
        dragCurrent = clamp(raw)
        pointer = dragCurrent
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        switch mode {
        case .area:
            guard let r = selectionRect else { return }
            dragStart = nil
            dragCurrent = nil
            rawPointer = nil
            if r.width < 4 || r.height < 4 {
                needsDisplay = true
                return
            }
            controller?.finish(.area(display, r))
        case .window:
            controller?.updateHover()
            if let w = controller?.hoveredWindow { controller?.finish(.window(w)) }
        case .display:
            controller?.finish(.display(display))
        }
    }

    override func rightMouseDown(with event: NSEvent) { controller?.finish(nil) }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { controller?.finish(nil) } else { super.keyDown(with: event) }
    }

    private func clamp(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
    }

    private var selectionRect: CGRect? {
        guard let a = dragStart, let b = dragCurrent else { return nil }
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    /// Converts a CG-global rect to this view's coordinates.
    private func local(_ r: CGRect) -> CGRect {
        let top = CaptureService.primaryHeight - display.screen.frame.maxY
        return r.offsetBy(dx: -display.screen.frame.minX, dy: -top)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(display.image, in: bounds)
        ctx.restoreGState()

        let dim = NSColor.black.withAlphaComponent(0.38).cgColor
        let accent = NSColor.controlAccentColor
        switch mode {
        case .area:
            if let r = selectionRect {
                ctx.addRect(bounds)
                ctx.addRect(r)
                ctx.setFillColor(dim)
                ctx.fillPath(using: .evenOdd)
                ctx.setStrokeColor(NSColor.white.cgColor)
                ctx.setLineWidth(1)
                ctx.stroke(r.insetBy(dx: -0.5, dy: -0.5))
                drawLabel("\(Int(r.width)) × \(Int(r.height))", near: CGPoint(x: r.maxX, y: r.maxY + 8))
                drawBoundaryWarning(ctx)
            } else {
                ctx.setFillColor(dim)
                ctx.fill(bounds)
                if let p = pointer {
                    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.5).cgColor)
                    ctx.setLineWidth(1)
                    ctx.strokeLineSegments(between: [CGPoint(x: p.x, y: 0), CGPoint(x: p.x, y: bounds.height), CGPoint(x: 0, y: p.y), CGPoint(x: bounds.width, y: p.y)])
                    drawLabel("\(Int(p.x)), \(Int(p.y))", near: CGPoint(x: p.x + 12, y: p.y + 12))
                }
                if controller?.hoveredScreen == display.screen || pointer != nil {
                    drawHint("Drag to capture an area  ·  Space for windows  ·  Esc to cancel")
                }
            }
        case .window:
            ctx.setFillColor(dim)
            if let w = controller?.hoveredWindow {
                let r = local(w.frame)
                ctx.addRect(bounds)
                ctx.addRect(r)
                ctx.fillPath(using: .evenOdd)
                ctx.setFillColor(accent.withAlphaComponent(0.18).cgColor)
                ctx.fill(r)
                ctx.setStrokeColor(accent.cgColor)
                ctx.setLineWidth(3)
                ctx.stroke(r.insetBy(dx: 1.5, dy: 1.5))
                if bounds.intersects(r) {
                    let name = [w.appName, w.title].filter { !$0.isEmpty }.joined(separator: " — ")
                    drawLabel(name.isEmpty ? "Window" : name, near: CGPoint(x: max(r.minX, 8) + 8, y: max(r.minY, 8) + 8))
                }
            } else {
                ctx.fill(bounds)
            }
            if controller?.hoveredScreen == display.screen { drawHint("Click a window to capture it  ·  Space for an area  ·  Esc to cancel") }
        case .display:
            if controller?.hoveredScreen == display.screen {
                ctx.setStrokeColor(accent.cgColor)
                ctx.setLineWidth(6)
                ctx.stroke(bounds.insetBy(dx: 3, dy: 3))
                drawHint("Click to capture this display  ·  Esc to cancel")
            } else {
                ctx.setFillColor(dim)
                ctx.fill(bounds)
            }
        }
    }

    /// Shows which edge stops the selection when dragging toward another display.
    private func drawBoundaryWarning(_ ctx: CGContext) {
        guard let raw = rawPointer else { return }
        ctx.setStrokeColor(NSColor.systemOrange.cgColor)
        ctx.setLineWidth(4)
        var segments: [CGPoint] = []
        if raw.x < 0 { segments += [CGPoint(x: 2, y: 0), CGPoint(x: 2, y: bounds.height)] }
        if raw.x > bounds.width { segments += [CGPoint(x: bounds.width - 2, y: 0), CGPoint(x: bounds.width - 2, y: bounds.height)] }
        if raw.y < 0 { segments += [CGPoint(x: 0, y: 2), CGPoint(x: bounds.width, y: 2)] }
        if raw.y > bounds.height { segments += [CGPoint(x: 0, y: bounds.height - 2), CGPoint(x: bounds.width, y: bounds.height - 2)] }
        guard !segments.isEmpty else { return }
        ctx.strokeLineSegments(between: segments)
        drawHint("Area captures stay on one display.")
    }

    private func drawLabel(_ text: String, near p: CGPoint) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        var box = CGRect(x: p.x, y: p.y, width: size.width + 12, height: size.height + 6)
        box.origin.x = min(box.minX, bounds.width - box.width - 4)
        box.origin.y = min(box.minY, bounds.height - box.height - 4)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
        (text as NSString).draw(at: CGPoint(x: box.minX + 6, y: box.minY + 3), withAttributes: attrs)
    }

    private func drawHint(_ text: String) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attrs)
        let box = CGRect(x: bounds.midX - size.width / 2 - 14, y: 48, width: size.width + 28, height: size.height + 14)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2).fill()
        (text as NSString).draw(at: CGPoint(x: box.minX + 14, y: box.minY + 7), withAttributes: attrs)
    }
}

extension FrozenDisplay {
    /// Crops a selection in screen points to native pixels using this display's actual capture scale.
    func crop(_ rectInPoints: CGRect) -> CGImage? {
        let s = scale
        let px = CGRect(x: rectInPoints.minX * s, y: rectInPoints.minY * s, width: rectInPoints.width * s, height: rectInPoints.height * s)
            .integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return image.cropping(to: px)
    }
}

/// The bar at the bottom of the capture overlay, like the one macOS shows for ⇧⌘5.
private struct CaptureModeBar: View {
    let controller: CaptureOverlayController

    var body: some View {
        HStack(spacing: 2) {
            ForEach(CaptureMode.allCases, id: \.self) { mode in
                let selected = controller.mode == mode
                Button { controller.setMode(mode) } label: {
                    VStack(spacing: 3) {
                        Image(systemName: mode.symbol).font(.system(size: 17))
                        Text(mode.shortTitle).font(.system(size: 10, weight: .medium))
                    }
                    .frame(width: 64, height: 46)
                    .foregroundStyle(.white.opacity(selected ? 1 : 0.75))
                    .background(selected ? Color.white.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mode.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Rectangle().fill(.white.opacity(0.2)).frame(width: 1, height: 30).padding(.horizontal, 6)
            Button { controller.finish(nil) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 30, height: 30)
                    .background(.white.opacity(0.12), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Cancel (Esc)")
            .accessibilityLabel("Cancel capture")
        }
        .padding(6)
        .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .environment(\.colorScheme, .dark)
    }
}

/// The capture bar never becomes key, so its buttons must respond to the very first click.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
