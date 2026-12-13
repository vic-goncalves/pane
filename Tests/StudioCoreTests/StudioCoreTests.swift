import CoreGraphics
import XCTest
@testable import StudioCore

/// A source image filled with deterministic noise so any leaked pixel is detectable.
func noiseImage(width: Int, height: Int, alpha: Bool = false) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                        space: CompositionRenderer.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let buf = ctx.data!.bindMemory(to: UInt8.self, capacity: width * height * 4)
    var seed: UInt32 = 12345
    for i in 0..<(width * height) {
        seed = seed &* 1_103_515_245 &+ 12345
        buf[i * 4] = UInt8(truncatingIfNeeded: seed >> 16)
        buf[i * 4 + 1] = UInt8(truncatingIfNeeded: seed >> 8)
        buf[i * 4 + 2] = UInt8(truncatingIfNeeded: seed >> 24)
        buf[i * 4 + 3] = 255
    }
    return ctx.makeImage()!
}

struct Pixels {
    let width: Int, height: Int
    let data: [UInt8]

    init(_ image: CGImage) {
        width = image.width
        height = image.height
        var d = [UInt8](repeating: 0, count: width * height * 4)
        let ctx = CGContext(data: &d, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CompositionRenderer.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        data = d
    }

    /// y-down pixel coordinates.
    subscript(x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let i = (y * width + x) * 4
        return (data[i], data[i + 1], data[i + 2], data[i + 3])
    }
}

func scene(_ image: CGImage, _ state: DocumentState, pointScale: CGFloat = 1) -> RenderScene {
    let g = CompositionLayout.compute(sourceSize: CGSize(width: image.width, height: image.height), crop: state.crop,
                                      pointScale: pointScale, style: state.style)
    return RenderScene(source: RenderSource(image: image), geometry: g, state: state, backgroundImage: nil, systemIsDark: false)
}

final class LayoutTests: XCTestCase {
    func testAutoFitAddsPaddingAroundImage() {
        var style = Style()
        style.layout.paddingX = 40
        let g = CompositionLayout.compute(sourceSize: CGSize(width: 800, height: 600), crop: nil, pointScale: 2, style: style)
        XCTAssertEqual(g.canvasSize, CGSize(width: 800 + 160, height: 600 + 160))
        XCTAssertEqual(g.imageRect, CGRect(x: 80, y: 80, width: 800, height: 600))
        XCTAssertEqual(g.imageScale, 1)
    }

    func testTitleBarSitsAboveImageWithoutCoveringOrStretching() {
        var style = Style()
        style.frame.style = .macOS
        style.frame.barHeight = 28
        let g = CompositionLayout.compute(sourceSize: CGSize(width: 1000, height: 500), crop: nil, pointScale: 2, style: style)
        XCTAssertEqual(g.barRect.height, 56)
        XCTAssertEqual(g.barRect.width, g.imageRect.width)
        XCTAssertEqual(g.imageRect.minY, g.barRect.maxY)
        XCTAssertEqual(g.imageRect.size, CGSize(width: 1000, height: 500))
        XCTAssertEqual(g.contentRect, g.barRect.union(g.imageRect))
    }

    func testAspectModesNeverStretchTheImage() {
        for mode in [CanvasMode.square, .fourThree, .sixteenNine, .nineSixteen, .original] {
            var style = Style()
            style.layout.canvasMode = mode
            let g = CompositionLayout.compute(sourceSize: CGSize(width: 1200, height: 700), crop: nil, pointScale: 1, style: style)
            XCTAssertEqual(g.imageRect.width / g.imageRect.height, 1200.0 / 700.0, accuracy: 0.0001, "\(mode)")
            XCTAssertTrue(CGRect(origin: .zero, size: g.canvasSize).contains(g.contentRect), "\(mode)")
            if let aspect = mode.fixedAspect {
                XCTAssertEqual(g.canvasSize.width / g.canvasSize.height, aspect, accuracy: 0.01, "\(mode)")
            }
        }
    }

    func testCustomCanvasFitsProportionallyAndExplainsImpossibleSizes() {
        var style = Style()
        style.layout.canvasMode = .custom
        style.layout.customWidth = 1000
        style.layout.customHeight = 1000
        style.layout.paddingX = 100
        let g = CompositionLayout.compute(sourceSize: CGSize(width: 1600, height: 900), crop: nil, pointScale: 1, style: style)
        XCTAssertEqual(g.canvasSize, CGSize(width: 1000, height: 1000))
        XCTAssertEqual(g.imageRect.width, 800, accuracy: 0.5)
        XCTAssertEqual(g.imageRect.height, 450, accuracy: 0.5)
        XCTAssertNil(g.issue)

        style.layout.paddingX = 600
        let bad = CompositionLayout.compute(sourceSize: CGSize(width: 1600, height: 900), crop: nil, pointScale: 1, style: style)
        XCTAssertNotNil(bad.issue)
    }

    func testAlignmentPositionsContentInSlack() {
        var style = Style()
        style.layout.canvasMode = .square
        style.layout.paddingX = 0
        style.layout.alignment = 0
        let topLeft = CompositionLayout.compute(sourceSize: CGSize(width: 400, height: 200), crop: nil, pointScale: 1, style: style)
        XCTAssertEqual(topLeft.imageRect.origin, .zero)
        style.layout.alignment = 8
        let bottomRight = CompositionLayout.compute(sourceSize: CGSize(width: 400, height: 200), crop: nil, pointScale: 1, style: style)
        XCTAssertEqual(bottomRight.imageRect.maxY, 400)
    }

    func testSourceCoordinatesRoundTripThroughCropAndScale() {
        var style = Style()
        style.frame.style = .minimal
        style.layout.canvasMode = .custom
        style.layout.customWidth = 700
        style.layout.customHeight = 500
        let crop = CGRect(x: 100, y: 50, width: 600, height: 400)
        let g = CompositionLayout.compute(sourceSize: CGSize(width: 1000, height: 800), crop: crop, pointScale: 2, style: style)
        for p in [CGPoint(x: 100, y: 50), CGPoint(x: 450, y: 333), CGPoint(x: 700, y: 450)] {
            let back = p.applying(g.sourceToComposition).applying(g.compositionToSource)
            XCTAssertEqual(back.x, p.x, accuracy: 1e-6)
            XCTAssertEqual(back.y, p.y, accuracy: 1e-6)
        }
        XCTAssertEqual(crop.origin.applying(g.sourceToComposition).x, g.imageRect.minX, accuracy: 1e-6)
        XCTAssertEqual(crop.origin.applying(g.sourceToComposition).y, g.imageRect.minY, accuracy: 1e-6)
    }

    func testCropIsClampedAndIntegral() {
        let r = CompositionLayout.normalizedCrop(CGRect(x: -10.4, y: 5.5, width: 2000, height: 20.2), sourceSize: CGSize(width: 100, height: 100))
        XCTAssertEqual(r, CGRect(x: 0, y: 5, width: 100, height: 21))
    }
}

final class RenderTests: XCTestCase {
    func testExportDimensionsScaleUniformly() throws {
        let img = noiseImage(width: 300, height: 200)
        var state = DocumentState()
        state.style.layout.paddingX = 20
        let s = scene(img, state)
        let one = try CompositionRenderer.render(s, scale: 1)
        let two = try CompositionRenderer.render(s, scale: 2)
        XCTAssertEqual(one.width, 340)
        XCTAssertEqual(one.height, 240)
        XCTAssertEqual(two.width, 680)
        XCTAssertEqual(two.height, 480)
    }

    func testUnscaledExportPreservesSourcePixelsExactly() throws {
        let img = noiseImage(width: 64, height: 48)
        var state = DocumentState()
        state.style.layout.paddingX = 8
        state.style.layout.cornerRadius = 0
        state.style.layout.shadow.kind = .none
        let out = Pixels(try CompositionRenderer.render(scene(img, state), scale: 1))
        let src = Pixels(img)
        for (x, y) in [(0, 0), (10, 20), (63, 47), (31, 7)] {
            XCTAssertTrue(out[x + 8, y + 8] == src[x, y], "pixel \(x),\(y)")
        }
    }

    func testTransparentBackgroundKeepsAlphaAndJpegMatteIsOpaque() throws {
        let img = noiseImage(width: 100, height: 100)
        var state = DocumentState()
        state.style.background.kind = .transparent
        state.style.layout.shadow.kind = .none
        state.style.layout.paddingX = 20
        let s = scene(img, state)
        let png = Pixels(try CompositionRenderer.render(s, scale: 1))
        XCTAssertEqual(png[2, 2].a, 0)
        XCTAssertEqual(png[70, 70].a, 255)

        let matte = Pixels(try CompositionRenderer.render(s, scale: 1, matte: RGBA(1, 0, 0)))
        XCTAssertTrue(matte[2, 2] == (255, 0, 0, 255))
    }

    func testRedactionHidesCoveredPixelsEvenUnderTranslucentObjects() throws {
        let img = noiseImage(width: 200, height: 120)
        var state = DocumentState()
        state.style.layout.paddingX = 0
        state.style.layout.cornerRadius = 0
        state.style.layout.shadow.kind = .none
        var redactStyle = AnnotationStyle.defaultStyle(for: .redaction)
        redactStyle.color = RGBA(0, 0, 0, 0.3) // alpha is ignored for redactions
        redactStyle.opacity = 0.2 // opacity too
        let redaction = Annotation(kind: .redaction, rect: CGRect(x: 40, y: 30, width: 80, height: 50), style: redactStyle)
        let highlight = Annotation(kind: .highlight, rect: CGRect(x: 20, y: 20, width: 150, height: 80),
                                   style: AnnotationStyle.defaultStyle(for: .highlight))
        // Highlight added later (frontmost) must still not reveal anything.
        state.annotations = [redaction, highlight]
        for scale in [1.0, 2.0, 0.5] {
            let out = Pixels(try CompositionRenderer.render(scene(img, state), scale: scale))
            let minX = Int((41 * scale).rounded(.up)), maxX = Int((119 * scale).rounded(.down))
            let minY = Int((31 * scale).rounded(.up)), maxY = Int((79 * scale).rounded(.down))
            for y in minY..<maxY {
                for x in minX..<maxX {
                    let p = out[x, y]
                    XCTAssertTrue(p.r == 0 && p.g == 0 && p.b == 0 && p.a == 255, "leak at \(x),\(y) scale \(scale)")
                    if !(p.r == 0 && p.g == 0 && p.b == 0) { return }
                }
            }
        }
    }

    func testAnnotationsStayAnchoredWhenLayoutChanges() throws {
        let img = noiseImage(width: 200, height: 200)
        var style = AnnotationStyle.defaultStyle(for: .redaction)
        style.color = RGBA(0, 1, 0)
        let marker = Annotation(kind: .redaction, rect: CGRect(x: 50, y: 60, width: 10, height: 10), style: style)
        var state = DocumentState(annotations: [marker])
        state.style.layout.shadow.kind = .none

        for (padding, frame) in [(0.0, FrameStyle.none), (64, .macOS), (12, .minimal)] {
            state.style.layout.paddingX = padding
            state.style.frame.style = frame
            let s = scene(img, state)
            let out = Pixels(try CompositionRenderer.render(s, scale: 1))
            let expected = CGPoint(x: 55, y: 65).applying(s.geometry.sourceToComposition)
            XCTAssertTrue(out[Int(expected.x), Int(expected.y)] == (0, 255, 0, 255), "padding \(padding) frame \(frame)")
        }
    }

    func testCropClipsAnnotationsNonDestructively() throws {
        let img = noiseImage(width: 200, height: 200)
        var style = AnnotationStyle.defaultStyle(for: .redaction)
        style.color = RGBA(0, 0, 1)
        let a = Annotation(kind: .redaction, rect: CGRect(x: 10, y: 10, width: 20, height: 20), style: style)
        var state = DocumentState(crop: CGRect(x: 50, y: 50, width: 100, height: 100), annotations: [a])
        state.style.layout.paddingX = 0
        state.style.layout.shadow.kind = .none
        state.style.layout.cornerRadius = 0
        let cropped = Pixels(try CompositionRenderer.render(scene(img, state), scale: 1))
        XCTAssertEqual(cropped.width, 100)
        XCTAssertFalse(cropped[0, 0] == (0, 0, 255, 255))

        state.crop = nil
        let restored = Pixels(try CompositionRenderer.render(scene(img, state), scale: 1))
        XCTAssertTrue(restored[20, 20] == (0, 0, 255, 255))
        XCTAssertEqual(state.annotations, [a])
    }

    func testExportPixelBudgetIsEnforced() {
        let img = noiseImage(width: 100, height: 100)
        XCTAssertThrowsError(try CompositionRenderer.render(scene(img, DocumentState()), scale: 40))
    }
}

final class AnnotationGeometryTests: XCTestCase {
    func testSnapAngleUses45DegreeIncrements() {
        let p = snapAngle(from: .zero, to: CGPoint(x: 100, y: 10))
        XCTAssertEqual(p.y, 0, accuracy: 1e-6)
        let d = snapAngle(from: .zero, to: CGPoint(x: 100, y: 90))
        XCTAssertEqual(d.x, d.y, accuracy: 1e-6)
    }

    func testShiftDragMakesSquare() {
        let r = dragRect(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 50, y: 20), constrain: true)
        XCTAssertEqual(r.width, r.height)
        XCTAssertEqual(r.width, 40)
    }

    func testHitTestingOutlineVersusFill() {
        var s = AnnotationStyle()
        s.lineWidth = 4
        var rect = Annotation(kind: .rectangle, rect: CGRect(x: 0, y: 0, width: 100, height: 100), style: s)
        XCTAssertTrue(rect.hitTest(CGPoint(x: 0, y: 50), tolerance: 2))
        XCTAssertFalse(rect.hitTest(CGPoint(x: 50, y: 50), tolerance: 2))
        rect.style.filled = true
        XCTAssertTrue(rect.hitTest(CGPoint(x: 50, y: 50), tolerance: 2))

        let arrow = Annotation(kind: .arrow, points: [.zero, CGPoint(x: 100, y: 0)], style: s)
        XCTAssertTrue(arrow.hitTest(CGPoint(x: 50, y: 3), tolerance: 2))
        XCTAssertFalse(arrow.hitTest(CGPoint(x: 50, y: 30), tolerance: 2))
    }

    func testHandleResizeKeepsOppositeCornerFixed() {
        let original = Annotation(kind: .rectangle, rect: CGRect(x: 10, y: 10, width: 50, height: 50), style: AnnotationStyle())
        var a = original
        a.moveHandle(.box(4), of: original, to: CGPoint(x: 100, y: 80), constrain: false)
        XCTAssertEqual(a.rect, CGRect(x: 10, y: 10, width: 90, height: 70))
        a.moveHandle(.box(0), of: original, to: CGPoint(x: 0, y: 0), constrain: false)
        XCTAssertEqual(a.rect, CGRect(x: 0, y: 0, width: 60, height: 60))
    }

    func testDisplayNamesAndMarkerNumbering() {
        let s = AnnotationStyle()
        let list = [
            Annotation(kind: .arrow, points: [.zero, .zero], style: s),
            Annotation(kind: .arrow, points: [.zero, .zero], style: s),
            Annotation(kind: .text, style: s, text: "Check this field"),
            Annotation(kind: .marker, style: s, number: 4),
        ]
        let names = list.displayNames()
        XCTAssertEqual(names[list[1].id], "Arrow 2")
        XCTAssertEqual(names[list[2].id], "Text: Check this field")
        XCTAssertEqual(list.nextMarkerNumber(), 5)
    }

    func testSimplifyKeepsEndpoints() {
        let pts = (0...50).map { CGPoint(x: CGFloat($0), y: 0) }
        let simple = simplify(pts, tolerance: 0.5)
        XCTAssertEqual(simple, [pts.first!, pts.last!])
    }
}

final class ProjectTests: XCTestCase {
    func makePackage() throws -> ProjectPackage {
        let png = try ImageCodec.pngData(noiseImage(width: 40, height: 30))
        var state = DocumentState(crop: CGRect(x: 1, y: 2, width: 30, height: 20))
        state.annotations = [
            Annotation(kind: .text, rect: CGRect(x: 3, y: 4, width: 0, height: 0), style: AnnotationStyle(), text: "Hello"),
            Annotation(kind: .pen, points: [.zero, CGPoint(x: 5, y: 5)], style: AnnotationStyle()),
        ]
        state.style.background = Background(kind: .image, imageAsset: "bg-1.png", imageBlur: 4)
        let manifest = ProjectManifest(
            id: UUID(), created: Date(timeIntervalSince1970: 1_700_000_000), modified: Date(timeIntervalSince1970: 1_700_000_100),
            source: SourceInfo(assetName: "original.png", pixelWidth: 40, pixelHeight: 30, pointScale: 2, colorProfile: nil, captureKind: .area),
            state: state, export: ExportSettings()
        )
        return ProjectPackage(manifest: manifest, originalData: png, backgroundAssets: ["bg-1.png": png, "unused.png": png], preview: nil)
    }

    func testPackageRoundTripOnDisk() throws {
        let pkg = try makePackage()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rt-\(UUID()).shotproject")
        defer { try? FileManager.default.removeItem(at: url) }
        try pkg.write(to: url)
        try pkg.write(to: url) // overwriting must also succeed atomically
        let loaded = try ProjectPackage(contentsOf: url)
        XCTAssertEqual(loaded.manifest, pkg.manifest)
        XCTAssertEqual(loaded.originalData, pkg.originalData)
        XCTAssertEqual(Set(loaded.backgroundAssets.keys), ["bg-1.png"])
    }

    func testNewerSchemaIsRejectedNotRewritten() throws {
        var pkg = try makePackage()
        pkg.manifest.schemaVersion = ProjectPackage.currentSchemaVersion + 1
        XCTAssertThrowsError(try ProjectPackage(fileWrapper: try pkg.fileWrapper())) { error in
            guard case ProjectError.unsupportedVersion = error else { return XCTFail("\(error)") }
        }
    }

    func testPresetsExcludePrivateAndDocumentSpecificValues() {
        var style = Style()
        style.frame.title = "Secret Bank — Account 1234"
        style.layout.canvasMode = .custom
        style.layout.customWidth = 777
        let preset = Preset(name: "Mine", style: style)
        XCTAssertEqual(preset.style.frame.title, "")
        XCTAssertEqual(preset.style.layout.canvasMode, .autoFit)

        var doc = Style()
        doc.frame.title = "Keep me"
        let applied = doc.applying(BuiltInPresets.all[1].style)
        XCTAssertEqual(applied.frame.title, "Keep me")
        XCTAssertTrue(applied.matchesPreset(BuiltInPresets.all[1].style))
    }

    func testDecodeAppliesOrientationAndDpi() throws {
        let png = try ImageCodec.pngData(noiseImage(width: 40, height: 30))
        let decoded = try ImageCodec.decode(png)
        XCTAssertEqual(decoded.image.width, 40)
        XCTAssertEqual(decoded.pointScale, 1)
        XCTAssertThrowsError(try ImageCodec.decode(Data("nope".utf8)))
    }
}
