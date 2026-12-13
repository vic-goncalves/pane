import AppKit
import StudioCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let shotProject = UTType(exportedAs: "com.local.ScreenshotStudio.project", conformingTo: .package)
}

@objc(ProjectDocument)
final class ProjectDocument: NSDocument {
    static let projectType = UTType.shotProject.identifier
    static let imageTypes = [UTType.png.identifier, UTType.jpeg.identifier, UTType.heic.identifier]

    private(set) var model: EditorModel!
    private var draftTask: Task<Void, Never>?
    /// Whether the library already has this screenshot's latest state. Viewing a screenshot without
    /// changing it never rewrites it or moves it to the top of the library.
    private var libraryIsCurrent = false

    override init() {
        super.init()
        hasUndoManager = true
    }

    convenience init(model: EditorModel) {
        self.init()
        fileType = Self.projectType
        attach(model)
    }

    private func attach(_ model: EditorModel) {
        self.model = model
        model.undoManager = undoManager
        model.onStateChange = { [weak self] in self?.scheduleDraftSave() }
        libraryIsCurrent = LibraryStore.shared.items.contains { $0.id == model.id }
        LibraryStore.shared.markOpen(model.id)
    }

    override class var autosavesInPlace: Bool { false }
    override class var readableTypes: [String] { [projectType] + imageTypes }
    override class var writableTypes: [String] { [projectType] }
    override class func isNativeType(_ type: String) -> Bool { type == projectType }

    // MARK: Reading & writing

    override func read(from fileWrapper: FileWrapper, ofType typeName: String) throws {
        try MainActor.assumeIsolated {
            if typeName == Self.projectType {
                attach(try EditorModel(package: ProjectPackage(fileWrapper: fileWrapper)))
            } else {
                guard let data = fileWrapper.regularFileContents else { throw ImageCodecError.unreadable }
                attach(try EditorModel(imageData: data, kind: .imported))
            }
        }
    }

    override func fileWrapper(ofType typeName: String) throws -> FileWrapper {
        try model.makePackage().fileWrapper()
    }

    override func prepareSavePanel(_ savePanel: NSSavePanel) -> Bool {
        savePanel.message = "Projects keep the original screenshot, including anything covered by redactions."
        return true
    }

    override func save(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
                       completionHandler: @escaping (Error?) -> Void) {
        super.save(to: url, ofType: typeName, for: saveOperation) { [weak self] error in
            if error == nil { self?.model.flash("Saved") }
            completionHandler(error)
        }
    }

    // MARK: Windows

    override func makeWindowControllers() {
        AppController.shared.show(self)
    }

    override func canClose(withDelegate delegate: Any, shouldClose shouldCloseSelector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        // Untitled documents live on in the library, so closing them never risks losing work.
        if fileURL == nil {
            flushDraft()
            updateChangeCount(.changeCleared)
        }
        super.canClose(withDelegate: delegate, shouldClose: shouldCloseSelector, contextInfo: contextInfo)
    }

    override func close() {
        if let model {
            flushDraft()
            LibraryStore.shared.markClosed(model.id)
        }
        super.close()
        AppController.shared.documentsChanged()
    }

    // MARK: Drafts

    private func scheduleDraftSave() {
        libraryIsCurrent = false
        draftTask?.cancel()
        draftTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.saveDraft()
        }
    }

    private func saveDraft() {
        LibraryStore.shared.save(model)
        libraryIsCurrent = true
    }

    func flushPendingDraft() {
        if !libraryIsCurrent { flushDraft() }
    }

    func flushDraft() {
        draftTask?.cancel()
        draftTask = nil
        guard !libraryIsCurrent else { return }
        saveDraft()
        LibraryStore.shared.flush()
    }

    // MARK: Actions (reached through the responder chain)

    @objc func copyImage(_ sender: Any?) {
        ExportService.copyImage(model)
    }

    @objc func exportImage(_ sender: Any?) {
        guard let window = windowControllers.first?.window else { return }
        ExportService.presentExportPanel(model, window: window)
    }

    @objc func duplicateSelection(_ sender: Any?) { model.duplicateSelection() }
    @objc func bringForward(_ sender: Any?) { model.bringForward() }
    @objc func sendBackward(_ sender: Any?) { model.sendBackward() }
    @objc func toggleCrop(_ sender: Any?) { model.cropMode ? model.applyCrop() : model.beginCrop() }
    @objc func resetCrop(_ sender: Any?) { model.update("Reset Crop") { $0.crop = nil } }
    @objc func toggleCompare(_ sender: Any?) { model.compareOriginal.toggle() }
    @objc func toggleInspector(_ sender: Any?) { model.showInspector.toggle() }
    @objc func zoomToFit(_ sender: Any?) { model.zoom = nil; model.pan = .zero }
    @objc func zoomToActual(_ sender: Any?) { setZoom(1) }
    @objc func zoomIn(_ sender: Any?) { setZoom(model.displayZoom * 1.25) }
    @objc func zoomOut(_ sender: Any?) { setZoom(model.displayZoom / 1.25) }

    @objc func selectTool(_ sender: NSMenuItem) {
        guard let tool = Tool(rawValue: sender.representedObject as? String ?? "") else { return }
        model.tool = tool
    }

    @objc func copy(_ sender: Any?) {
        model.selection.isEmpty ? copyImage(sender) : model.copySelectionToPasteboard()
    }

    @objc func paste(_ sender: Any?) {
        if !model.pasteAnnotations() { AppController.shared.openImage(from: .general) }
    }

    private func setZoom(_ z: CGFloat) {
        if model.zoom == nil { model.pan = .zero }
        model.zoom = min(max(z, 0.05), 16)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard model != nil else { return super.validateUserInterfaceItem(item) }
        let hasSelection = !model.selection.isEmpty
        switch item.action {
        case #selector(duplicateSelection(_:)), #selector(bringForward(_:)), #selector(sendBackward(_:)):
            return hasSelection
        case #selector(resetCrop(_:)):
            return model.state.crop != nil
        case #selector(toggleCompare(_:)):
            (item as? NSMenuItem)?.state = model.compareOriginal ? .on : .off
            return true
        case #selector(toggleCrop(_:)):
            (item as? NSMenuItem)?.title = model.cropMode ? "Apply Crop" : "Crop…"
            return !model.compareOriginal
        case #selector(selectTool(_:)):
            (item as? NSMenuItem)?.state = (item as? NSMenuItem)?.representedObject as? String == model.tool.rawValue ? .on : .off
            return true
        case #selector(paste(_:)):
            return AppController.pasteboardHasContent(.general)
        default:
            return super.validateUserInterfaceItem(item)
        }
    }
}
