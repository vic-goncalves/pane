import AppKit

@MainActor
enum MainMenu {
    static func build(recentMenu: NSMenu, delegate: NSMenuDelegate) -> NSMenu {
        let main = NSMenu()

        let app = submenu(main, "Pane")
        app.addItem(withTitle: "About Pane", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        add(app, "Settings…", #selector(AppController.showSettings(_:)), ",", target: AppController.shared)
        app.addItem(.separator())
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu()
        NSApp.servicesMenu = services.submenu
        app.addItem(services)
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Pane", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        add(app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Pane", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = submenu(main, "File")
        for (mode, key, mods) in [(CaptureMode.area, "n", NSEvent.ModifierFlags.command), (.window, "n", [.command, .shift]), (.display, "n", [.command, .option])] {
            let item = add(file, mode.title, #selector(AppController.captureFromMenu(_:)), key, mods, target: AppController.shared)
            item.representedObject = mode.rawValue
        }
        add(file, "Quick Copy Area", #selector(AppController.quickCopyArea(_:)), "", target: AppController.shared)
        file.addItem(.separator())
        add(file, "Open…", #selector(AppController.importFromMenu(_:)), "o", target: AppController.shared)
        let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recentMenu.delegate = delegate
        recent.submenu = recentMenu
        file.addItem(recent)
        add(file, "Screenshot Library", #selector(AppController.showLibraryAction(_:)), "l", [.command, .shift], target: AppController.shared)
        file.addItem(.separator())
        add(file, "Close", #selector(NSWindow.performClose(_:)), "w")
        add(file, "Save…", #selector(NSDocument.save(_:)), "s")
        add(file, "Save As…", #selector(NSDocument.saveAs(_:)), "s", [.command, .shift])
        add(file, "Revert to Saved", #selector(NSDocument.revertToSaved(_:)), "")
        file.addItem(.separator())
        add(file, "Export…", #selector(ProjectDocument.exportImage(_:)), "e", [.command, .shift])

        let edit = submenu(main, "Edit")
        add(edit, "Undo", Selector(("undo:")), "z")
        add(edit, "Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        add(edit, "Cut", #selector(NSText.cut(_:)), "x")
        add(edit, "Copy", #selector(NSText.copy(_:)), "c")
        add(edit, "Copy Image", #selector(ProjectDocument.copyImage(_:)), "c", [.command, .shift])
        add(edit, "Paste", #selector(NSText.paste(_:)), "v")
        add(edit, "Duplicate", #selector(ProjectDocument.duplicateSelection(_:)), "d")
        add(edit, "Delete", #selector(NSText.delete(_:)), "")
        add(edit, "Select All", #selector(NSText.selectAll(_:)), "a")

        let tools = submenu(main, "Tools")
        for tool in Tool.allCases {
            let item = add(tools, "\(tool.title)\t\(tool.key.uppercased())", #selector(ProjectDocument.selectTool(_:)), "")
            item.representedObject = tool.rawValue
            item.image = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: nil)
        }
        tools.addItem(.separator())
        add(tools, "Crop…\tC", #selector(ProjectDocument.toggleCrop(_:)), "")
        add(tools, "Reset Crop", #selector(ProjectDocument.resetCrop(_:)), "")

        let arrange = submenu(main, "Arrange")
        add(arrange, "Bring Forward", #selector(ProjectDocument.bringForward(_:)), "]")
        add(arrange, "Send Backward", #selector(ProjectDocument.sendBackward(_:)), "[")

        let view = submenu(main, "View")
        add(view, "Zoom In", #selector(ProjectDocument.zoomIn(_:)), "=")
        add(view, "Zoom Out", #selector(ProjectDocument.zoomOut(_:)), "-")
        add(view, "Actual Size", #selector(ProjectDocument.zoomToActual(_:)), "1")
        add(view, "Zoom to Fit", #selector(ProjectDocument.zoomToFit(_:)), "0")
        view.addItem(.separator())
        add(view, "Compare Original", #selector(ProjectDocument.toggleCompare(_:)), "\\")
        add(view, "Show Inspector", #selector(ProjectDocument.toggleInspector(_:)), "i", [.command, .option])
        view.addItem(.separator())
        add(view, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])

        let window = submenu(main, "Window")
        add(window, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        add(window, "Zoom", #selector(NSWindow.performZoom(_:)), "")
        window.addItem(.separator())
        add(window, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), "")
        NSApp.windowsMenu = window

        let help = submenu(main, "Help")
        NSApp.helpMenu = help
        return main
    }

    static func fillRecent(_ menu: NSMenu, target: AppController) {
        menu.removeAllItems()
        let urls = NSDocumentController.shared.recentDocumentURLs
        for url in urls.prefix(10) {
            let item = NSMenuItem(title: url.lastPathComponent, action: #selector(AppController.openRecentURL(_:)), keyEquivalent: "")
            item.representedObject = url
            item.target = target
            item.image = NSWorkspace.shared.icon(forFile: url.path)
            item.image?.size = NSSize(width: 16, height: 16)
            menu.addItem(item)
        }
        let items = LibraryStore.shared.items
        if !items.isEmpty {
            if !urls.isEmpty { menu.addItem(.separator()) }
            let header = NSMenuItem(title: "Library", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            let formatter = RelativeDateTimeFormatter()
            for item in items.prefix(10) {
                let entry = NSMenuItem(title: "\(item.title) — \(formatter.localizedString(for: item.modified, relativeTo: Date()))",
                                       action: #selector(AppController.openCaptureItem(_:)), keyEquivalent: "")
                entry.representedObject = item.id
                entry.target = target
                if let thumb = LibraryStore.shared.thumbnail(for: item)?.copy() as? NSImage {
                    let h: CGFloat = 16
                    thumb.size = NSSize(width: h * thumb.size.width / max(thumb.size.height, 1), height: h)
                    entry.image = thumb
                }
                menu.addItem(entry)
            }
        }
        if menu.items.isEmpty {
            let empty = NSMenuItem(title: "No Recent Items", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else if !urls.isEmpty {
            menu.addItem(.separator())
            let clear = NSMenuItem(title: "Clear Menu", action: #selector(AppController.clearRecents(_:)), keyEquivalent: "")
            clear.target = target
            menu.addItem(clear)
        }
    }

    private static func submenu(_ main: NSMenu, _ title: String) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        item.submenu = menu
        main.addItem(item)
        return menu
    }

    @discardableResult
    private static func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String,
                            _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        item.target = target
        menu.addItem(item)
        return item
    }
}
