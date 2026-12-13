import Foundation
import SQLite3

public struct CaptureRecord: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var created: Date
    public var modified: Date
    public var kind: CaptureKind
    public var title: String
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// PNG of the rendered composition.
    public var thumbnail: Data?
}

public enum LibraryError: Error, LocalizedError {
    case sqlite(String)
    case notFound(UUID)

    public var errorDescription: String? {
        switch self {
        case let .sqlite(message): "The screenshot library couldn't be read or written: \(message)"
        case .notFound: "That screenshot is no longer in the library."
        }
    }
}

/// SQLite storage for every capture and its editable state.
///
/// The original image bytes are written once and never updated, so edits can't damage the source.
/// Not thread-safe: callers serialize access (the app uses one serial queue).
public final class LibraryDatabase: @unchecked Sendable {
    public static let schemaVersion: Int32 = 1
    private var db: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(db)
            throw LibraryError.sqlite(message)
        }
        try exec("PRAGMA journal_mode = WAL")
        try exec("PRAGMA foreign_keys = ON")
        try migrate()
    }

    deinit {
        sqlite3_close(db)
    }

    private func migrate() throws {
        let version = try scalarInt("PRAGMA user_version")
        if version > Int(Self.schemaVersion) {
            throw LibraryError.sqlite("the library was created by a newer version of Pane")
        }
        guard version < 1 else { return }
        try exec("""
            CREATE TABLE IF NOT EXISTS captures (
                id TEXT PRIMARY KEY,
                created REAL NOT NULL,
                modified REAL NOT NULL,
                kind TEXT NOT NULL,
                title TEXT NOT NULL DEFAULT '',
                search_text TEXT NOT NULL DEFAULT '',
                width INTEGER NOT NULL,
                height INTEGER NOT NULL,
                manifest BLOB NOT NULL,
                original BLOB NOT NULL,
                thumbnail BLOB
            );
            CREATE INDEX IF NOT EXISTS captures_modified ON captures(modified DESC);
            CREATE TABLE IF NOT EXISTS assets (
                capture_id TEXT NOT NULL REFERENCES captures(id) ON DELETE CASCADE,
                name TEXT NOT NULL,
                data BLOB NOT NULL,
                PRIMARY KEY (capture_id, name)
            );
            PRAGMA user_version = 1;
            """)
    }

    // MARK: Writing

    /// Inserts a new capture or updates the editable state of an existing one.
    public func save(_ package: ProjectPackage, title: String) throws {
        let m = package.manifest
        let manifest = try ProjectPackage.encoder.encode(m)
        let texts = m.state.annotations.filter { $0.kind == .text }.map(\.text)
        let search = ([title, m.state.style.frame.title] + texts).joined(separator: " ")
        try transaction {
            try run("""
                INSERT INTO captures (id, created, modified, kind, title, search_text, width, height, manifest, original, thumbnail)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    modified = excluded.modified, title = excluded.title, search_text = excluded.search_text,
                    manifest = excluded.manifest, thumbnail = excluded.thumbnail
                """, [
                    .text(m.id.uuidString), .real(m.created.timeIntervalSince1970), .real(m.modified.timeIntervalSince1970),
                    .text(m.source.captureKind.rawValue), .text(title), .text(search),
                    .int(m.source.pixelWidth), .int(m.source.pixelHeight),
                    .blob(manifest), .blob(package.originalData), package.preview.map { .blob($0) } ?? .null,
                ])
            let referenced = Set([m.state.style.background.imageAsset].compactMap { $0 })
            let existing = Set(try names(of: m.id))
            for name in existing.subtracting(referenced) {
                try run("DELETE FROM assets WHERE capture_id = ? AND name = ?", [.text(m.id.uuidString), .text(name)])
            }
            for name in referenced.subtracting(existing) {
                guard let data = package.backgroundAssets[name] else { continue }
                try run("INSERT INTO assets (capture_id, name, data) VALUES (?, ?, ?)", [.text(m.id.uuidString), .text(name), .blob(data)])
            }
        }
    }

    public func delete(_ ids: [UUID]) throws {
        try transaction {
            for id in ids { try run("DELETE FROM captures WHERE id = ?", [.text(id.uuidString)]) }
        }
    }

    /// Keeps the `keep` most recently modified captures, never removing `protected` ones.
    public func trim(keep: Int, protecting protected: Set<UUID>) throws {
        let all = try list()
        let removable = all.filter { !protected.contains($0.id) }
        let allowed = max(0, keep - (all.count - removable.count))
        guard removable.count > allowed else { return }
        try delete(removable.suffix(removable.count - allowed).map(\.id))
    }

    // MARK: Reading

    public func list(search: String = "") throws -> [CaptureRecord] {
        let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let sql = """
            SELECT id, created, modified, kind, title, width, height, thumbnail FROM captures
            \(trimmed.isEmpty ? "" : "WHERE search_text LIKE ? ESCAPE '\\'")
            ORDER BY modified DESC
            """
        let escaped = trimmed.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
        return try query(sql, trimmed.isEmpty ? [] : [.text("%\(escaped)%")]) { s in
            CaptureRecord(
                id: UUID(uuidString: s.text(0)) ?? UUID(),
                created: Date(timeIntervalSince1970: s.real(1)),
                modified: Date(timeIntervalSince1970: s.real(2)),
                kind: CaptureKind(rawValue: s.text(3)) ?? .imported,
                title: s.text(4),
                pixelWidth: s.int(5),
                pixelHeight: s.int(6),
                thumbnail: s.blob(7)
            )
        }
    }

    public func load(_ id: UUID) throws -> ProjectPackage {
        let rows = try query("SELECT manifest, original, thumbnail FROM captures WHERE id = ?", [.text(id.uuidString)]) { s in
            (s.blob(0) ?? Data(), s.blob(1) ?? Data(), s.blob(2))
        }
        guard let (manifestData, original, thumbnail) = rows.first else { throw LibraryError.notFound(id) }
        let manifest = try ProjectPackage.decoder.decode(ProjectManifest.self, from: manifestData)
        if manifest.schemaVersion > ProjectPackage.currentSchemaVersion {
            throw ProjectError.unsupportedVersion(manifest.schemaVersion)
        }
        var assets: [String: Data] = [:]
        for (name, data) in try query("SELECT name, data FROM assets WHERE capture_id = ?", [.text(id.uuidString)], { ($0.text(0), $0.blob(1) ?? Data()) }) {
            assets[name] = data
        }
        return ProjectPackage(manifest: manifest, originalData: original, backgroundAssets: assets, preview: thumbnail)
    }

    public func originalData(_ id: UUID) throws -> Data {
        guard let data = try query("SELECT original FROM captures WHERE id = ?", [.text(id.uuidString)], { $0.blob(0) }).first ?? nil else {
            throw LibraryError.notFound(id)
        }
        return data
    }

    private func names(of id: UUID) throws -> [String] {
        try query("SELECT name FROM assets WHERE capture_id = ?", [.text(id.uuidString)]) { $0.text(0) }
    }

    // MARK: SQLite plumbing

    enum Value {
        case text(String), int(Int), real(Double), blob(Data), null
    }

    struct Row {
        let stmt: OpaquePointer
        func text(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
        func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(stmt, i)) }
        func real(_ i: Int32) -> Double { sqlite3_column_double(stmt, i) }
        func blob(_ i: Int32) -> Data? {
            guard sqlite3_column_type(stmt, i) == SQLITE_BLOB, let p = sqlite3_column_blob(stmt, i) else { return nil }
            return Data(bytes: p, count: Int(sqlite3_column_bytes(stmt, i)))
        }
    }

    private var errorMessage: String { String(cString: sqlite3_errmsg(db)) }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw LibraryError.sqlite(errorMessage) }
    }

    private func transaction(_ body: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE")
        do {
            try body()
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    private func prepare(_ sql: String, _ values: [Value]) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw LibraryError.sqlite(errorMessage) }
        for (i, v) in values.enumerated() {
            let idx = Int32(i + 1)
            switch v {
            case let .text(s): sqlite3_bind_text(stmt, idx, s, -1, Self.transient)
            case let .int(n): sqlite3_bind_int64(stmt, idx, Int64(n))
            case let .real(d): sqlite3_bind_double(stmt, idx, d)
            case let .blob(data):
                _ = data.withUnsafeBytes { sqlite3_bind_blob(stmt, idx, $0.baseAddress, Int32($0.count), Self.transient) }
            case .null: sqlite3_bind_null(stmt, idx)
            }
        }
        return stmt
    }

    private func run(_ sql: String, _ values: [Value]) throws {
        let stmt = try prepare(sql, values)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw LibraryError.sqlite(errorMessage) }
    }

    private func query<T>(_ sql: String, _ values: [Value], _ map: (Row) -> T) throws -> [T] {
        let stmt = try prepare(sql, values)
        defer { sqlite3_finalize(stmt) }
        var out: [T] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw LibraryError.sqlite(errorMessage) }
            out.append(map(Row(stmt: stmt)))
        }
        return out
    }

    private func scalarInt(_ sql: String) throws -> Int {
        try query(sql, []) { $0.int(0) }.first ?? 0
    }
}
