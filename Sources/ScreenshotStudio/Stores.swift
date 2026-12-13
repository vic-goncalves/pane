import AppKit
import Combine
import StudioCore

enum AppPaths {
    static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // Named for the app's original title; kept so existing libraries are found after the rename.
        return base.appendingPathComponent("Screenshot Studio", isDirectory: true)
    }

    static func directory(_ name: String) -> URL {
        let url = support.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

@MainActor
final class PresetStore: ObservableObject {
    static let shared = PresetStore()

    @Published private(set) var userPresets: [Preset] = []
    @Published private(set) var defaultPresetID: UUID

    private let dir = AppPaths.directory("Presets")
    private var fileURL: URL { dir.appendingPathComponent("presets.json") }
    private var assetsDir: URL { AppPaths.directory("Presets/assets") }

    private init() {
        defaultPresetID = UserDefaults.standard.string(forKey: "defaultPresetID").flatMap(UUID.init) ?? BuiltInPresets.defaultPreset.id
        if let data = try? Data(contentsOf: fileURL), let list = try? JSONDecoder().decode([Preset].self, from: data) {
            userPresets = list
        }
    }

    var all: [Preset] { BuiltInPresets.all + userPresets }

    var defaultPreset: Preset { all.first { $0.id == defaultPresetID } ?? BuiltInPresets.defaultPreset }

    func assetData(for preset: Preset) -> (name: String, data: Data)? {
        guard let name = preset.style.background.imageAsset,
              let data = try? Data(contentsOf: assetsDir.appendingPathComponent(name)) else { return nil }
        return (name, data)
    }

    @discardableResult
    func add(name: String, style: Style, asset: (name: String, data: Data)?) -> Preset {
        let preset = Preset(name: name, style: style)
        if let asset { try? asset.data.write(to: assetsDir.appendingPathComponent(asset.name), options: .atomic) }
        userPresets.append(preset)
        persist()
        return preset
    }

    func duplicate(_ preset: Preset) {
        add(name: "\(preset.name) Copy", style: preset.style, asset: assetData(for: preset))
    }

    func rename(_ preset: Preset, to name: String) {
        guard let i = userPresets.firstIndex(where: { $0.id == preset.id }) else { return }
        userPresets[i].name = name
        persist()
    }

    func delete(_ preset: Preset) {
        userPresets.removeAll { $0.id == preset.id }
        if defaultPresetID == preset.id { setDefault(BuiltInPresets.defaultPreset) }
        persist()
        removeOrphanedAssets()
    }

    func setDefault(_ preset: Preset) {
        defaultPresetID = preset.id
        UserDefaults.standard.set(preset.id.uuidString, forKey: "defaultPresetID")
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(userPresets) { try? data.write(to: fileURL, options: .atomic) }
    }

    private func removeOrphanedAssets() {
        let used = Set(userPresets.compactMap(\.style.background.imageAsset))
        let files = (try? FileManager.default.contentsOfDirectory(atPath: assetsDir.path)) ?? []
        for f in files where !used.contains(f) {
            try? FileManager.default.removeItem(at: assetsDir.appendingPathComponent(f))
        }
    }
}

/// The screenshot library: every capture and its editable state, persisted in SQLite.
/// Open documents autosave here after a short idle delay, which also provides crash recovery.
@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    @Published private(set) var items: [CaptureRecord] = []
    @Published private(set) var loadError: String?
    private var database: LibraryDatabase?
    private let queue = DispatchQueue(label: "library.sqlite", qos: .utility)
    private let openKey = "openCaptureIDs"
    private var thumbnailCache: [UUID: (Date, NSImage)] = [:]

    private init() {
        do {
            database = try LibraryDatabase(url: AppPaths.support.appendingPathComponent("Library.sqlite"))
        } catch {
            loadError = error.localizedDescription
        }
        refresh()
    }

    func refresh() {
        guard let database else { return }
        queue.async {
            let list = (try? database.list()) ?? []
            DispatchQueue.main.async { self.items = list }
        }
    }

    func thumbnail(for item: CaptureRecord) -> NSImage? {
        if let (date, image) = thumbnailCache[item.id], date == item.modified { return image }
        guard let data = item.thumbnail, let image = NSImage(data: data) else { return nil }
        thumbnailCache[item.id] = (item.modified, image)
        return image
    }

    /// Saves the screenshot's current state. The thumbnail renders on the library queue, not the main thread.
    func save(_ model: EditorModel) {
        guard let database else { return }
        var package = model.makePackage(includePreview: false)
        let scene = model.scene(model.previewSource)
        let title = model.libraryTitle
        let limit = AppSettings.shared.libraryLimit
        let open = openIDs
        queue.async {
            package.preview = CompositionRenderer.thumbnailPNG(scene)
            try? database.save(package, title: title)
            if limit > 0 { try? database.trim(keep: limit, protecting: open) }
            let list = (try? database.list()) ?? []
            DispatchQueue.main.async { self.items = list }
        }
    }

    /// Blocks until pending writes finish, used on close and quit.
    func flush() { queue.sync {} }

    func load(_ id: UUID) throws -> ProjectPackage {
        guard let database else { throw LibraryError.sqlite(loadError ?? "unavailable") }
        return try queue.sync { try database.load(id) }
    }

    /// Loads a screenshot and decodes its image on the library queue, then calls back on the main thread.
    func loadForEditing(_ id: UUID, completion: @escaping @MainActor (Result<(ProjectPackage, EditorModel.PreparedImage), Error>) -> Void) {
        guard let database else {
            completion(.failure(LibraryError.sqlite(loadError ?? "unavailable")))
            return
        }
        queue.async {
            let result = Result { () throws -> (ProjectPackage, EditorModel.PreparedImage) in
                let package = try database.load(id)
                return (package, try EditorModel.prepareImage(package.originalData))
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func originalData(_ id: UUID) throws -> Data {
        guard let database else { throw LibraryError.sqlite(loadError ?? "unavailable") }
        return try queue.sync { try database.originalData(id) }
    }

    func search(_ text: String) -> Set<UUID> {
        guard let database else { return [] }
        return queue.sync { Set(((try? database.list(search: text)) ?? []).map(\.id)) }
    }

    func delete(_ ids: [UUID]) {
        guard let database else { return }
        let open = openIDs
        let removable = ids.filter { !open.contains($0) }
        queue.async {
            try? database.delete(removable)
            let list = (try? database.list()) ?? []
            DispatchQueue.main.async { self.items = list }
        }
    }

    func deleteAll() { delete(items.map(\.id)) }

    func applyLimit() {
        guard let database else { return }
        let limit = AppSettings.shared.libraryLimit
        let open = openIDs
        guard limit > 0 else { return }
        queue.async {
            try? database.trim(keep: limit, protecting: open)
            let list = (try? database.list()) ?? []
            DispatchQueue.main.async { self.items = list }
        }
    }

    // Documents open when the app was interrupted are reopened on the next launch.
    var openIDs: Set<UUID> {
        Set((UserDefaults.standard.stringArray(forKey: openKey) ?? []).compactMap(UUID.init))
    }

    func markOpen(_ id: UUID) {
        UserDefaults.standard.set(openIDs.union([id]).map(\.uuidString), forKey: openKey)
    }

    func markClosed(_ id: UUID) {
        UserDefaults.standard.set(openIDs.subtracting([id]).map(\.uuidString), forKey: openKey)
    }

    func takeInterruptedIDs() -> [UUID] {
        let ids = openIDs.filter { id in items.contains { $0.id == id } || (try? load(id)) != nil }
        UserDefaults.standard.removeObject(forKey: openKey)
        return Array(ids)
    }
}
