import AppKit
import SwiftUI

@MainActor
@Observable
final class MainNavigation {
    /// The screenshot being edited, or nil while browsing the library.
    var document: ProjectDocument?
    var filter: LibraryFilter = .all
    var sidebar: NavigationSplitViewVisibility = .all
}

/// The app's single window: the library, and the editor for one screenshot at a time.
///
/// The open document is attached as this controller's document, so AppKit's document machinery keeps
/// working unchanged: menu actions reach it through the responder chain, undo uses its undo manager, and
/// file-backed projects get the usual save prompt before navigating away.
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    let navigation: MainNavigation
    private var pendingLeave: ((Bool) -> Void)?
    private static let libraryTitle = "Screenshot Library"

    init() {
        let navigation = MainNavigation()
        self.navigation = navigation
        let host = NSHostingController(rootView: LibraryView(navigation: navigation))
        host.sceneBridgingOptions = [.toolbars]
        // By default the host re-measures the whole SwiftUI tree after every state change to derive the
        // window's minimum size, which made every slider tick and stroke slow. The window sets its own.
        host.sizingOptions = []
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.title = Self.libraryTitle
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.setContentSize(NSSize(width: 1180, height: 780))
        window.contentMinSize = NSSize(width: 900, height: 600)
        super.init(window: window)
        window.delegate = self
        window.setFrameAutosaveName("MainWindow")
        if !window.setFrameUsingName("MainWindow") { window.center() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ doc: ProjectDocument) {
        if navigation.document === doc {
            showWindow(nil)
            return
        }
        leaveDocument { [weak self] left in
            guard let self else { return }
            guard left else {
                if doc.windowControllers.isEmpty { doc.close() }
                return
            }
            doc.addWindowController(self)
            shouldCloseDocument = true
            navigation.document = doc
            showWindow(nil)
        }
    }

    func showLibrary() {
        leaveDocument { [weak self] left in
            guard let self, left else { return }
            showWindow(nil)
        }
    }

    private func leaveDocument(then completion: @escaping (Bool) -> Void) {
        guard let doc = navigation.document else {
            completion(true)
            return
        }
        pendingLeave = completion
        doc.canClose(withDelegate: self, shouldClose: #selector(document(_:shouldClose:contextInfo:)), contextInfo: nil)
    }

    @objc private func document(_ doc: NSDocument, shouldClose: Bool, contextInfo: UnsafeMutableRawPointer?) {
        if shouldClose {
            doc.removeWindowController(self)
            detach()
            doc.close()
        }
        let completion = pendingLeave
        pendingLeave = nil
        completion?(shouldClose)
    }

    private func detach() {
        shouldCloseDocument = false
        navigation.document = nil
        window?.title = Self.libraryTitle
        window?.representedURL = nil
        window?.isDocumentEdited = false
        LibraryStore.shared.refresh()
    }

    override func windowTitle(forDocumentDisplayName displayName: String) -> String {
        guard let doc = document as? ProjectDocument, doc.fileURL == nil else { return displayName }
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, h:mm a"
        return "Screenshot \(formatter.string(from: doc.model.created))"
    }

    func windowWillClose(_ notification: Notification) {
        // Closing the window closes the open document too (shouldCloseDocument); start fresh next time.
        if navigation.document != nil { detach() }
    }

    func windowDidResignKey(_ notification: Notification) {
        navigation.document?.flushPendingDraft()
    }
}
