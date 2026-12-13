import Foundation

public enum ProjectError: Error, LocalizedError {
    case missingManifest
    case missingAsset(String)
    case unsupportedVersion(Int)
    case corrupt(String)

    public var errorDescription: String? {
        switch self {
        case .missingManifest: "This project is missing its manifest and can't be opened."
        case let .missingAsset(name): "This project is missing “\(name)”."
        case let .unsupportedVersion(v):
            "This project was made with a newer version of Pane (format \(v)). It was left unchanged."
        case let .corrupt(detail): "This project couldn't be read: \(detail)"
        }
    }
}

/// The .shotproject document package:
///
///     manifest.json            versioned JSON manifest
///     original.<ext>           immutable source image bytes, exactly as captured or imported
///     backgrounds/<name>       custom background assets
///     preview.png              small thumbnail
public struct ProjectPackage: Sendable {
    public static let currentSchemaVersion = 1
    public static let fileExtension = "shotproject"

    public var manifest: ProjectManifest
    public var originalData: Data
    public var backgroundAssets: [String: Data]
    public var preview: Data?

    public init(manifest: ProjectManifest, originalData: Data, backgroundAssets: [String: Data], preview: Data?) {
        self.manifest = manifest
        self.originalData = originalData
        self.backgroundAssets = backgroundAssets
        self.preview = preview
    }

    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public func fileWrapper() throws -> FileWrapper {
        var children: [String: FileWrapper] = [
            "manifest.json": FileWrapper(regularFileWithContents: try Self.encoder.encode(manifest)),
            manifest.source.assetName: FileWrapper(regularFileWithContents: originalData),
        ]
        // Only assets the current state references are kept, so unused backgrounds don't linger.
        let referenced = Set([manifest.state.style.background.imageAsset].compactMap { $0 })
        let assets = backgroundAssets.filter { referenced.contains($0.key) }
        if !assets.isEmpty {
            let dir = FileWrapper(directoryWithFileWrappers: assets.mapValues { FileWrapper(regularFileWithContents: $0) })
            dir.preferredFilename = "backgrounds"
            children["backgrounds"] = dir
        }
        if let preview { children["preview.png"] = FileWrapper(regularFileWithContents: preview) }
        return FileWrapper(directoryWithFileWrappers: children)
    }

    public init(fileWrapper: FileWrapper) throws {
        guard let children = fileWrapper.fileWrappers,
              let manifestData = children["manifest.json"]?.regularFileContents else {
            throw ProjectError.missingManifest
        }
        if let probe = try? Self.decoder.decode(VersionProbe.self, from: manifestData),
           probe.schemaVersion > Self.currentSchemaVersion {
            throw ProjectError.unsupportedVersion(probe.schemaVersion)
        }
        let manifest: ProjectManifest
        do {
            manifest = try Self.decoder.decode(ProjectManifest.self, from: manifestData)
        } catch {
            throw ProjectError.corrupt(error.localizedDescription)
        }
        guard let original = children[manifest.source.assetName]?.regularFileContents else {
            throw ProjectError.missingAsset(manifest.source.assetName)
        }
        var assets: [String: Data] = [:]
        for (name, wrapper) in children["backgrounds"]?.fileWrappers ?? [:] {
            if let data = wrapper.regularFileContents { assets[name] = data }
        }
        self.init(manifest: manifest, originalData: original, backgroundAssets: assets, preview: children["preview.png"]?.regularFileContents)
    }

    public init(contentsOf url: URL) throws {
        try self.init(fileWrapper: FileWrapper(url: url, options: .immediate))
    }

    /// Writes atomically: the package is assembled beside the destination and swapped in.
    public func write(to url: URL) throws {
        let fm = FileManager.default
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        try fileWrapper().write(to: temp, options: [], originalContentsURL: nil)
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: temp)
        } else {
            try fm.moveItem(at: temp, to: url)
        }
    }

    private struct VersionProbe: Decodable {
        var schemaVersion: Int
    }
}
