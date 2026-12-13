import XCTest
@testable import StudioCore

final class LibraryDatabaseTests: XCTestCase {
    var url: URL!

    override func setUp() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("lib-\(UUID()).sqlite")
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
    }

    func package(id: UUID = UUID(), modified: TimeInterval = 100, text: String = "Hello") throws -> ProjectPackage {
        let png = try ImageCodec.pngData(noiseImage(width: 20, height: 10))
        var state = DocumentState()
        state.annotations = [Annotation(kind: .text, style: AnnotationStyle(), text: text)]
        state.style.background = Background(kind: .image, imageAsset: "bg.png")
        let manifest = ProjectManifest(
            id: id, created: Date(timeIntervalSince1970: 50), modified: Date(timeIntervalSince1970: modified),
            source: SourceInfo(assetName: "original.png", pixelWidth: 20, pixelHeight: 10, pointScale: 2, colorProfile: nil, captureKind: .area),
            state: state, export: ExportSettings()
        )
        return ProjectPackage(manifest: manifest, originalData: png, backgroundAssets: ["bg.png": png], preview: Data([1, 2, 3]))
    }

    func testSaveLoadRoundTripSurvivesReopen() throws {
        let pkg = try package()
        try LibraryDatabase(url: url).save(pkg, title: "Area capture")
        let reopened = try LibraryDatabase(url: url)
        let loaded = try reopened.load(pkg.manifest.id)
        XCTAssertEqual(loaded.manifest, pkg.manifest)
        XCTAssertEqual(loaded.originalData, pkg.originalData)
        XCTAssertEqual(loaded.backgroundAssets, pkg.backgroundAssets)
        XCTAssertEqual(try reopened.list().map(\.title), ["Area capture"])
    }

    func testUpdatesStateButNeverRewritesOriginal() throws {
        let db = try LibraryDatabase(url: url)
        var pkg = try package()
        try db.save(pkg, title: "A")
        let original = pkg.originalData
        pkg.originalData = Data([9, 9, 9])
        pkg.manifest.state.annotations = []
        pkg.manifest.state.style.background = Background()
        try db.save(pkg, title: "B")
        let loaded = try db.load(pkg.manifest.id)
        XCTAssertEqual(loaded.originalData, original)
        XCTAssertTrue(loaded.manifest.state.annotations.isEmpty)
        XCTAssertTrue(loaded.backgroundAssets.isEmpty, "unreferenced assets are removed")
        XCTAssertEqual(try db.list().count, 1)
    }

    func testSearchMatchesTitleAndAnnotationText() throws {
        let db = try LibraryDatabase(url: url)
        try db.save(try package(text: "Check this field"), title: "Safari")
        try db.save(try package(text: "Other"), title: "Xcode")
        XCTAssertEqual(try db.list(search: "check").map(\.title), ["Safari"])
        XCTAssertEqual(try db.list(search: "xco").map(\.title), ["Xcode"])
        XCTAssertEqual(try db.list(search: "%").count, 0, "LIKE wildcards are escaped")
    }

    func testTrimKeepsNewestAndProtectedItems() throws {
        let db = try LibraryDatabase(url: url)
        let ids = (0..<5).map { _ in UUID() }
        for (i, id) in ids.enumerated() { try db.save(try package(id: id, modified: Double(100 + i)), title: "\(i)") }
        try db.trim(keep: 2, protecting: [ids[0]])
        XCTAssertEqual(Set(try db.list().map(\.id)), [ids[0], ids[4]])
    }

    func testDeleteCascadesAssets() throws {
        let db = try LibraryDatabase(url: url)
        let pkg = try package()
        try db.save(pkg, title: "x")
        try db.delete([pkg.manifest.id])
        XCTAssertThrowsError(try db.load(pkg.manifest.id))
        XCTAssertTrue(try db.list().isEmpty)
    }
}
