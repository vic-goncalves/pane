import AppKit
import StudioCore
import SwiftUI

/// Calm, document-like palette: warm neutrals, soft hairlines, quiet hover states.
enum Theme {
    static func dynamic(_ light: String, _ dark: String) -> NSColor {
        NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            let c = RGBA(hex: hex) ?? .black
            return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
        }
    }

    static let page = Color(nsColor: dynamic("#FFFFFF", "#191919"))
    static let sidebar = Color(nsColor: dynamic("#F7F7F5", "#202020"))
    static let card = Color(nsColor: dynamic("#FFFFFF", "#252525"))
    static let well = Color(nsColor: dynamic("#F7F6F3", "#2C2C2C"))
    static let text = Color(nsColor: dynamic("#37352F", "#E3E2E0"))
    static let secondaryText = Color(nsColor: dynamic("#787774", "#9B9B9B"))
    static let tertiaryText = Color(nsColor: dynamic("#9B9A97", "#6F6F6F"))
    static let hairline = Color(nsColor: dynamic("#37352F17", "#FFFFFF17"))
    static let hover = Color(nsColor: dynamic("#37352F0F", "#FFFFFF0E"))
    static let workspace = dynamic("#FBFBFA", "#161616")
}

enum LibraryFilter: Hashable {
    case all, today, week
    case kind(CaptureKind)

    var title: String {
        switch self {
        case .all: "All Screenshots"
        case .today: "Today"
        case .week: "Last 7 Days"
        case .kind(.area): "Areas"
        case .kind(.window): "Windows"
        case .kind(.display): "Displays"
        case .kind: "Imported"
        }
    }

    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .today: "sun.max"
        case .week: "calendar"
        case .kind(.area): "rectangle.dashed"
        case .kind(.window): "macwindow"
        case .kind(.display): "display"
        case .kind: "photo"
        }
    }

    func matches(_ item: CaptureRecord) -> Bool {
        switch self {
        case .all: true
        case .today: Calendar.current.isDateInToday(item.created)
        case .week: item.created > Date().addingTimeInterval(-7 * 86400)
        case let .kind(k):
            k == .imported ? (item.kind == .imported || item.kind == .pasted) : item.kind == k
        }
    }
}

struct LibraryView: View {
    @Bindable var navigation: MainNavigation
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var settings = AppSettings.shared
    @State private var search = ""
    @State private var searchMatches: Set<UUID>?
    @State private var selection: Set<UUID> = []
    @State private var isSelecting = false
    @State private var isDropTarget = false

    private var filter: LibraryFilter { navigation.filter }

    private var visible: [CaptureRecord] {
        library.items.filter { filter.matches($0) && (searchMatches?.contains($0.id) ?? true) }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $navigation.sidebar) {
            List(selection: sidebarSelection) {
                Section {
                    row(.all)
                    row(.today)
                    row(.week)
                }
                Section("Source") {
                    row(.kind(.area))
                    row(.kind(.window))
                    row(.kind(.display))
                    row(.kind(.imported))
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
        } detail: {
            if let doc = navigation.document {
                EditorView(model: doc.model, document: doc)
            } else {
                libraryDetail
            }
        }
        .frame(minWidth: 760, minHeight: 480)
    }

    private var libraryDetail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if !CGPreflightScreenCaptureAccess() { permissionCallout }
                if visible.isEmpty {
                    emptyState
                } else {
                    grid
                }
            }
            .padding(.horizontal, 44)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.page)
        .contentShape(Rectangle())
        .onTapGesture { selection = [] }
        .overlay(alignment: .bottom) {
            if isSelecting { selectionBar.padding(.bottom, 20) }
        }
        .animation(.easeOut(duration: 0.15), value: isSelecting)
        .onExitCommand { endSelecting() }
        .onCommand(#selector(NSText.selectAll(_:))) { beginSelecting(all: true) }
        .onChange(of: navigation.filter) { _, _ in endSelecting() }
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL, .png, .tiff], isTargeted: $isDropTarget) { _ in
            AppController.shared.openImage(from: NSPasteboard(name: .drag))
        }
        .searchable(text: $search, placement: .toolbar, prompt: "Search titles and annotation text")
        .onChange(of: search) { _, text in runSearch(text) }
        .onChange(of: library.items) { _, _ in runSearch(search) }
        .onDeleteCommand { deleteSelection() }
        .onPasteCommand(of: [.png, .tiff, .fileURL]) { _ in AppController.shared.openImage(from: .general) }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button(isSelecting ? "Done" : "Select") { isSelecting ? endSelecting() : beginSelecting() }
                    .disabled(!isSelecting && visible.isEmpty)
                    .help(isSelecting ? "Stop selecting" : "Select screenshots to delete several at once")
                Button { AppController.shared.importImage() } label: { Label("Import", systemImage: "photo.badge.plus") }
                    .help("Import an image (⌘O)")
                Menu {
                    ForEach(CaptureMode.allCases, id: \.self) { mode in
                        Button { AppController.shared.capture(mode) } label: { Label(mode.title, systemImage: mode.symbol) }
                    }
                } label: {
                    Label("Capture", systemImage: "camera.viewfinder")
                } primaryAction: {
                    AppController.shared.capture(.area)
                }
                .help("Capture an area")
            }
        }
    }

    /// Choosing a filter while editing returns to the library.
    private var sidebarSelection: Binding<LibraryFilter?> {
        Binding(
            get: { filter },
            set: { f in
                guard let f else { return }
                navigation.filter = f
                if navigation.document != nil { AppController.shared.showLibrary() }
            }
        )
    }

    private func row(_ f: LibraryFilter) -> some View {
        let count = library.items.filter { f.matches($0) }.count
        return Label {
            HStack {
                Text(f.title)
                Spacer()
                if count > 0 { Text("\(count)").foregroundStyle(.tertiary).monospacedDigit() }
            }
        } icon: {
            Image(systemName: f.symbol)
        }
        .tag(f)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(filter.title)
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(Theme.text)
            HStack(spacing: 6) {
                Text("\(visible.count) screenshot\(visible.count == 1 ? "" : "s")")
                if let combo = settings.shortcuts[.area] {
                    Text("·")
                    Text("Capture an area anywhere with \(combo.displayString)")
                }
            }
            .font(.system(size: 13))
            .foregroundStyle(Theme.secondaryText)
        }
        .padding(.bottom, 24)
    }

    private var permissionCallout: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield").font(.system(size: 18)).foregroundStyle(Theme.secondaryText)
            VStack(alignment: .leading, spacing: 2) {
                Text("Screen Recording permission is needed to capture").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
                Text("Turn on Pane in Privacy & Security > Screen & System Audio Recording, then reopen the app. Importing and editing images works without it.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Open System Settings…") { AppController.openScreenRecordingSettings() }
        }
        .padding(14)
        .background(Theme.well, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.bottom, 24)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: search.isEmpty ? "camera.viewfinder" : "magnifyingglass")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(Theme.tertiaryText)
            Text(search.isEmpty ? "No screenshots yet" : "No matches")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text(search.isEmpty
                 ? "Capture from the menu bar or with \(settings.shortcuts[.area]?.displayString ?? "a shortcut"), even over full-screen apps.\nYou can also drop or paste an image here."
                 : "Try a different word from a title or a text annotation.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
            if search.isEmpty {
                HStack {
                    Button("Capture Area") { AppController.shared.capture(.area) }.buttonStyle(.borderedProminent)
                    Button("Import Image…") { AppController.shared.importImage() }
                }
                .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 210, maximum: 320), spacing: 18)], spacing: 18) {
            ForEach(visible) { item in
                LibraryCard(item: item, thumbnail: library.thumbnail(for: item),
                            isSelected: selection.contains(item.id), showsCheckbox: isSelecting)
                    // One click opens, like a gallery. In selection mode, or with ⌘ or ⇧, it toggles selection.
                    // A single tap gesture also avoids SwiftUI holding every click to wait for a double-click.
                    .onTapGesture {
                        if isSelecting || NSEvent.modifierFlags.contains(.command) || NSEvent.modifierFlags.contains(.shift) {
                            isSelecting = true
                            if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
                        } else {
                            AppController.shared.openCapture(item.id)
                        }
                    }
                    .onDrag { AppController.shared.dragProvider(for: item.id) }
                    .contextMenu { menu(for: item) }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction(named: "Open") { AppController.shared.openCapture(item.id) }
            }
        }
    }

    @ViewBuilder
    private func menu(for item: CaptureRecord) -> some View {
        let targets = selection.contains(item.id) ? selection : [item.id]
        Button("Open") { AppController.shared.openCapture(item.id) }
        Button("Copy Image") { AppController.shared.copyRendered(item.id) }
        Button("Copy Original Screenshot") { AppController.shared.copyOriginal(item.id) }
        Divider()
        Button(targets.count > 1 ? "Delete \(targets.count) Screenshots…" : "Delete…", role: .destructive) { confirmDelete(targets) }
    }

    private var selectionBar: some View {
        let count = visibleSelection.count
        let allSelected = count == visible.count && count > 0
        return HStack(spacing: 14) {
            Text(count == 0 ? "Select screenshots" : "\(count) selected")
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
                .frame(minWidth: 110, alignment: .leading)
            Button(allSelected ? "Deselect All" : "Select All") {
                selection = allSelected ? [] : Set(visible.map(\.id))
            }
            Button(role: .destructive) { deleteSelection() } label: {
                Label("Delete", systemImage: "trash")
            }
            .disabled(count == 0)
            Button("Done") { endSelecting() }
                .keyboardShortcut(.cancelAction)
        }
        .controlSize(.regular)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.hairline))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// Only what's on screen can be deleted, so a search or filter never hides part of what goes.
    private var visibleSelection: Set<UUID> {
        selection.intersection(visible.map(\.id))
    }

    private func beginSelecting(all: Bool = false) {
        isSelecting = true
        if all { selection = Set(visible.map(\.id)) }
    }

    private func endSelecting() {
        isSelecting = false
        selection = []
    }

    private func deleteSelection() {
        if confirmDelete(visibleSelection) { endSelecting() }
    }

    private func runSearch(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            searchMatches = nil
            return
        }
        searchMatches = library.search(trimmed)
    }

    @discardableResult
    private func confirmDelete(_ ids: Set<UUID>) -> Bool {
        guard !ids.isEmpty else { return false }
        let alert = NSAlert()
        alert.messageText = ids.count == 1 ? "Delete this screenshot?" : "Delete \(ids.count) screenshots?"
        alert.informativeText = "The original image and its edits are removed from the library. Screenshots open in an editor are kept."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        library.delete(Array(ids))
        selection.subtract(ids)
        return true
    }
}

struct LibraryCard: View {
    let item: CaptureRecord
    let thumbnail: NSImage?
    let isSelected: Bool
    var showsCheckbox = false
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                Theme.well
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(12)
                } else {
                    Image(systemName: "photo").font(.system(size: 22)).foregroundStyle(Theme.tertiaryText)
                }
            }
            .frame(height: 148)
            .clipped()
            .overlay(alignment: .topLeading) {
                if showsCheckbox {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(isSelected ? Color.white : Theme.secondaryText,
                                         isSelected ? Color.accentColor : Color.clear)
                        .background(Circle().fill(isSelected ? Color.clear : Theme.card.opacity(0.85)))
                        .padding(8)
                        .transition(.opacity)
                }
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Image(systemName: LibraryFilter.kind(item.kind).symbol)
                    Text(item.created, format: .dateTime.month(.abbreviated).day().hour().minute())
                    Text("·")
                    Text("\(item.pixelWidth) × \(item.pixelHeight)").monospacedDigit()
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor : Theme.hairline, lineWidth: isSelected ? 2 : 1)
        )
        .shadow(color: .black.opacity(hovering ? 0.09 : 0.025), radius: hovering ? 10 : 2, y: hovering ? 4 : 1)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.title), \(item.created.formatted())")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
