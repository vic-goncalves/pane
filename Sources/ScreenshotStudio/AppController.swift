import AppKit
import Combine
import StudioCore
import SwiftUI
import UniformTypeIdentifiers

final class StudioDocumentController: NSDocumentController {
    /// Images open as new, untitled projects so saving never overwrites the original file.
    override func makeDocument(withContentsOf url: URL, ofType typeName: String) throws -> NSDocument {
        guard typeName != ProjectDocument.projectType else {
            return try super.makeDocument(withContentsOf: url, ofType: typeName)
        }
        let data = try Data(contentsOf: url)
        return try MainActor.assumeIsolated {
            ProjectDocument(model: try EditorModel(imageData: data, kind: .imported))
        }
    }

    override func openDocument(withContentsOf url: URL, display: Bool, completionHandler: @escaping (NSDocument?, Bool, Error?) -> Void) {
        super.openDocument(withContentsOf: url, display: display) { doc, alreadyOpen, error in
            if let error, (error as NSError).code != NSUserCancelledError { self.presentError(error) }
            completionHandler(doc, alreadyOpen, error)
        }
    }

    override func newDocument(_ sender: Any?) {
        MainActor.assumeIsolated { AppController.shared.capture(.area) }
    }
}

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static let shared = AppController()

    private var statusItem: NSStatusItem?
    private lazy var mainWindow = MainWindowController()
    private var launchedAsLoginItem = false
    private var settingsWindow: NSWindow?
    private var overlay: CaptureOverlayController?
    private var hud: HUDPanel?
    private var cancellables: Set<AnyCancellable> = []
    private let recentMenu = NSMenu(title: "Open Recent")
    private let statusMenu = NSMenu()

    // MARK: Lifecycle

    func applicationWillFinishLaunching(_ notification: Notification) {
        _ = StudioDocumentController()
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAsLoginItem = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        NSApp.mainMenu = MainMenu.build(recentMenu: recentMenu, delegate: self)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setUpStatusItem()
        HotKeyCenter.shared.onTrigger = { [weak self] mode in self?.capture(mode) }
        AppSettings.shared.$shortcuts
            .sink { HotKeyCenter.shared.apply($0) }
            .store(in: &cancellables)

        // Without visible windows the app is a menu bar agent: no Dock icon, hotkeys always ready.
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self.updateActivationPolicy() } }
            }
        }

        // One screenshot is open at a time, so restore the one the interrupted session was editing.
        if let id = LibraryStore.shared.takeInterruptedIDs().first { openCapture(id) }
        DispatchQueue.main.async {
            if NSDocumentController.shared.documents.isEmpty, !self.launchedAsLoginItem { self.showLibrary() }
            self.updateActivationPolicy()
        }
    }

    private func updateActivationPolicy() {
        let hasWindows = NSApp.windows.contains { w in
            (w.isVisible || w.isMiniaturized)
                && (w.windowController is MainWindowController || w === settingsWindow)
        }
        let policy: NSApplication.ActivationPolicy = hasWindows ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }

    /// Promotes to a regular app before showing a window so it gets a Dock icon and menu bar.
    private func becomeRegular() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows {
            becomeRegular()
            mainWindow.showWindow(nil)
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        for case let doc as ProjectDocument in NSDocumentController.shared.documents { doc.flushDraft() }
    }

    func documentsChanged() {
        LibraryStore.shared.refresh()
    }

    // MARK: Capture

    func capture(_ mode: CaptureMode, quickCopy: Bool = false) {
        guard overlay == nil else { return }
        guard ensureCapturePermission() else { return }
        Task { await runCapture(mode, quickCopy: quickCopy) }
    }

    private func runCapture(_ mode: CaptureMode, quickCopy: Bool) async {
        let settings = AppSettings.shared
        if settings.captureDelay > 0 {
            for remaining in stride(from: settings.captureDelay, to: 0, by: -1) {
                showHUD("\(remaining)", symbol: "timer", duration: 1.2)
                try? await Task.sleep(for: .seconds(1))
            }
            hud?.close()
        }
        do {
            let content = try await CaptureService.shareableContent()
            let frozen = try await CaptureService.freezeDisplays(content: content, includeCursor: settings.includeCursor)
            if mode == .display, frozen.count == 1 {
                deliver(CaptureResult(image: frozen[0].image, pointScale: frozen[0].scale, kind: .display), quickCopy: quickCopy)
                return
            }
            // Window candidates also name area captures after the app under the selection.
            let candidates = CaptureService.windowCandidates(content: content)
            let controller = CaptureOverlayController(mode: mode, displays: frozen, candidates: candidates) { [weak self] selection in
                guard let self else { return }
                self.overlay = nil
                guard let selection else { return }
                Task { await self.complete(selection, candidates: candidates, quickCopy: quickCopy) }
            }
            overlay = controller
            controller.show()
        } catch {
            captureFailed(error, mode: mode, quickCopy: quickCopy)
        }
    }

    private func complete(_ selection: OverlaySelection, candidates: [WindowCandidate], quickCopy: Bool) async {
        switch selection {
        case let .area(display, rect):
            guard let image = display.crop(rect) else { return }
            let frame = display.screen.frame
            let center = CGPoint(x: frame.minX + rect.midX, y: CaptureService.primaryHeight - frame.maxY + rect.midY)
            let app = candidates.first { $0.frame.contains(center) }?.appName
            deliver(CaptureResult(image: image, pointScale: display.scale, kind: .area, appName: app), quickCopy: quickCopy)
        case let .display(display):
            deliver(CaptureResult(image: display.image, pointScale: display.scale, kind: .display), quickCopy: quickCopy)
        case let .window(candidate):
            do {
                let result = try await CaptureService.captureWindow(candidate, includeShadow: AppSettings.shared.includeWindowShadow)
                deliver(result, quickCopy: quickCopy)
            } catch {
                captureFailed(error, mode: .window, quickCopy: quickCopy)
            }
        }
    }

    /// Every capture goes into the library, then is copied and previewed (or opened) per Settings.
    private func deliver(_ result: CaptureResult, quickCopy: Bool) {
        let settings = AppSettings.shared
        let model: EditorModel
        do {
            let png = try ImageCodec.pngData(result.image)
            model = try EditorModel(imageData: png, kind: result.kind, pointScale: Double(result.pointScale), appName: result.appName)
            if let title = result.title { model.state.style.frame.title = title }
            LibraryStore.shared.save(model)
        } catch {
            presentAlert("Couldn't save the screenshot", error.localizedDescription)
            return
        }

        let copy: CopyAfterCapture = quickCopy ? .original : settings.copyAfterCapture
        do {
            switch copy {
            case .original: try ExportService.writeToPasteboard(result.image)
            case .styled: try ExportService.writeToPasteboard(CompositionRenderer.render(model.scene(), scale: 1))
            case .none: break
            }
        } catch {
            presentAlert("Couldn't copy the screenshot", error.localizedDescription)
        }

        if quickCopy {
            showHUD("Copied", symbol: "checkmark.circle", duration: 1.2)
        } else if settings.afterCapture == .editor {
            open(model)
        } else {
            CapturePreviewController.shared.show(image: result.image, model: model, copied: copy)
        }
    }

    private func captureFailed(_ error: Error, mode: CaptureMode, quickCopy: Bool) {
        let alert = NSAlert()
        alert.messageText = "The capture didn't complete"
        alert.informativeText = "\(error.localizedDescription)\n\nAny open documents are unchanged."
        alert.addButton(withTitle: "Try Again")
        alert.addButton(withTitle: "Cancel")
        if runVisibleAlert(alert) == .alertFirstButtonReturn { capture(mode, quickCopy: quickCopy) }
    }

    /// Alerts raised from the background (hotkeys, captures) must appear on the current Space, even over a
    /// full-screen app. A modal alert the user can't see blocks quitting.
    @discardableResult
    private func runVisibleAlert(_ alert: NSAlert) -> NSApplication.ModalResponse {
        becomeRegular()
        alert.window.level = .modalPanel
        alert.window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let response = alert.runModal()
        updateActivationPolicy()
        return response
    }

    /// Explains screen-capture permission before the first request, and offers a settings path when denied.
    /// Never blocks: a modal alert from a menu bar agent can end up invisible and leave the app unable to quit.
    private func ensureCapturePermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        // Requesting lists the app in System Settings and shows the system prompt the first time.
        if CGRequestScreenCaptureAccess() { return true }
        showLibrary()
        return false
    }

    static func openScreenRecordingSettings() {
        _ = CGRequestScreenCaptureAccess()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    // MARK: Opening

    func open(_ model: EditorModel) {
        if let doc = openDocument(model.id) {
            show(doc)
            return
        }
        let doc = ProjectDocument(model: model)
        NSDocumentController.shared.addDocument(doc)
        show(doc)
    }

    func show(_ doc: ProjectDocument) {
        becomeRegular()
        mainWindow.show(doc)
    }

    private func openDocument(_ id: UUID) -> ProjectDocument? {
        NSDocumentController.shared.documents.lazy.compactMap { $0 as? ProjectDocument }.first { $0.model.id == id }
    }

    func importImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .shotProject]
        panel.allowsMultipleSelection = true
        panel.message = "Choose an image or a Pane project."
        becomeRegular()
        guard panel.runModal() == .OK else {
            updateActivationPolicy()
            return
        }
        for url in panel.urls {
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
        }
    }

    static func pasteboardHasImage(_ pb: NSPasteboard) -> Bool {
        let imageTypes = [UTType.png, .jpeg, .heic].map(\.identifier)
        if pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: imageTypes + [ProjectDocument.projectType]]) {
            return true
        }
        return pb.availableType(from: [.png, .tiff]) != nil
    }

    static func pasteboardHasContent(_ pb: NSPasteboard) -> Bool {
        pb.availableType(from: [EditorModel.annotationPasteboardType]) != nil || pasteboardHasImage(pb)
    }

    /// Opens image files, or raw image data, from a pasteboard as new documents.
    @discardableResult
    func openImage(from pb: NSPasteboard) -> Bool {
        let imageTypes = [UTType.png, .jpeg, .heic].map(\.identifier) + [ProjectDocument.projectType]
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: imageTypes]) as? [URL],
           !urls.isEmpty {
            for url in urls { NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in } }
            return true
        }
        let data = pb.data(forType: .png) ?? pb.data(forType: .tiff).flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
        guard let data else { return false }
        do {
            open(try EditorModel(imageData: data, kind: .pasted))
            return true
        } catch {
            presentAlert("Couldn't paste the image", error.localizedDescription)
            return false
        }
    }

    func openCapture(_ id: UUID) {
        if let doc = openDocument(id) {
            show(doc)
            return
        }
        LibraryStore.shared.loadForEditing(id) { result in
            switch result {
            case let .success((package, image)):
                self.open(EditorModel(package: package, image: image))
            case let .failure(error):
                self.presentAlert("Couldn't open the screenshot", error.localizedDescription)
            }
        }
    }

    private func libraryModel(_ id: UUID) throws -> EditorModel {
        if let doc = openDocument(id) { return doc.model }
        return try EditorModel(package: LibraryStore.shared.load(id))
    }

    func copyRendered(_ id: UUID) {
        ExportService.retrying("Couldn't copy the image") {
            try ExportService.writeToPasteboard(CompositionRenderer.render(libraryModel(id).scene(), scale: 1))
        }
    }

    func copyOriginal(_ id: UUID) {
        ExportService.retrying("Couldn't copy the screenshot") {
            let decoded = try ImageCodec.decode(LibraryStore.shared.originalData(id))
            try ExportService.writeToPasteboard(decoded.image)
        }
    }

    func dragProvider(for id: UUID) -> NSItemProvider {
        guard let model = try? libraryModel(id) else { return NSItemProvider() }
        return ExportService.dragProvider(model)
    }

    func presentAlert(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        runVisibleAlert(alert)
    }

    // MARK: Windows

    func showLibrary() {
        LibraryStore.shared.refresh()
        becomeRegular()
        mainWindow.showLibrary()
    }

    @objc func showSettings(_ sender: Any?) {
        if settingsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            window.styleMask = [.titled, .closable]
            window.title = "Settings"
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        becomeRegular()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func showLibraryAction(_ sender: Any?) { showLibrary() }

    private func showHUD(_ text: String, symbol: String, duration: TimeInterval) {
        hud?.close()
        let panel = HUDPanel(text: text, symbol: symbol)
        panel.show(duration: duration)
        hud = panel
    }

    // MARK: Menu bar item

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Pane")
        statusMenu.delegate = self
        item.menu = statusMenu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === statusMenu { rebuildStatusMenu() }
        if menu === recentMenu { MainMenu.fillRecent(recentMenu, target: self) }
    }

    private func rebuildStatusMenu() {
        statusMenu.removeAllItems()
        let shortcuts = AppSettings.shared.shortcuts
        for mode in CaptureMode.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(captureFromMenu(_:)), keyEquivalent: "")
            item.representedObject = mode.rawValue
            item.target = self
            item.image = NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil)
            if let combo = shortcuts[mode] {
                let (key, flags) = combo.menuKeyEquivalent
                item.keyEquivalent = key
                item.keyEquivalentModifierMask = flags
            }
            statusMenu.addItem(item)
        }
        let quick = NSMenuItem(title: "Quick Copy Area", action: #selector(quickCopyArea(_:)), keyEquivalent: "")
        quick.target = self
        quick.toolTip = "Capture an area and copy it unstyled, without opening the editor"
        statusMenu.addItem(quick)

        let delayItem = NSMenuItem(title: "Capture Delay", action: nil, keyEquivalent: "")
        let delayMenu = NSMenu()
        for seconds in [0, 3, 5] {
            let i = NSMenuItem(title: seconds == 0 ? "None" : "\(seconds) Seconds", action: #selector(setDelay(_:)), keyEquivalent: "")
            i.tag = seconds
            i.target = self
            i.state = AppSettings.shared.captureDelay == seconds ? .on : .off
            delayMenu.addItem(i)
        }
        delayItem.submenu = delayMenu
        statusMenu.addItem(delayItem)
        statusMenu.addItem(.separator())

        let importItem = NSMenuItem(title: "Import Image…", action: #selector(importFromMenu(_:)), keyEquivalent: "")
        importItem.target = self
        statusMenu.addItem(importItem)
        let libraryItem = NSMenuItem(title: "Screenshot Library", action: #selector(showLibraryAction(_:)), keyEquivalent: "")
        libraryItem.target = self
        statusMenu.addItem(libraryItem)
        let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        MainMenu.fillRecent(sub, target: self)
        recent.submenu = sub
        statusMenu.addItem(recent)
        statusMenu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showSettings(_:)), keyEquivalent: ",")
        settingsItem.target = self
        statusMenu.addItem(settingsItem)
        statusMenu.addItem(NSMenuItem(title: "Quit Pane", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc func captureFromMenu(_ sender: NSMenuItem) {
        guard let mode = CaptureMode(rawValue: sender.representedObject as? String ?? "") else { return }
        // Let the menu finish closing so it isn't in the frozen image.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.capture(mode) }
    }

    @objc func quickCopyArea(_ sender: Any?) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.capture(.area, quickCopy: true) }
    }

    @objc func setDelay(_ sender: NSMenuItem) { AppSettings.shared.captureDelay = sender.tag }
    @objc func importFromMenu(_ sender: Any?) { importImage() }

    @objc func openRecentURL(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
    }

    @objc func openCaptureItem(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        openCapture(id)
    }

    @objc func clearRecents(_ sender: Any?) {
        NSDocumentController.shared.clearRecentDocuments(sender)
    }
}

/// Small floating confirmation used when no editor window is open (quick copy, capture countdown).
final class HUDPanel: NSPanel {
    init(text: String, symbol: String) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 150, height: 120), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        level = .statusBar
        hasShadow = true
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let view = VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 34, weight: .regular))
            Text(text).font(.title3.weight(.semibold)).monospacedDigit()
        }
        .frame(width: 150, height: 120)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        contentView = NSHostingView(rootView: view)
    }

    func show(duration: TimeInterval) {
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main {
            setFrameOrigin(NSPoint(x: screen.frame.midX - frame.width / 2, y: screen.frame.minY + screen.frame.height * 0.22))
        }
        orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in self?.orderOut(nil) }
    }
}
