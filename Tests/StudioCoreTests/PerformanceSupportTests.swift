import CoreGraphics
import Foundation
@testable import StudioCore
import XCTest

final class PerformanceSupportTests: XCTestCase {
    func testBitmapCopyKeepsPixelsWhenWithinLimit() {
        let image = noiseImage(width: 64, height: 32)
        let copy = ImageCodec.bitmapCopy(image, maxPixelDimension: 3200)
        XCTAssertEqual(copy.width, 64)
        XCTAssertEqual(copy.height, 32)
        XCTAssertEqual(Pixels(copy).data, Pixels(image).data)
    }

    func testBitmapCopyScalesLongestSideToLimit() {
        let copy = ImageCodec.bitmapCopy(noiseImage(width: 400, height: 100), maxPixelDimension: 40)
        XCTAssertEqual(copy.width, 40)
        XCTAssertEqual(copy.height, 10)
    }

    func testThumbnailPNGFitsRequestedWidth() throws {
        let data = try XCTUnwrap(CompositionRenderer.thumbnailPNG(scene(noiseImage(width: 800, height: 400), DocumentState()), maxWidth: 120))
        let decoded = try ImageCodec.decode(data)
        XCTAssertLessThanOrEqual(decoded.image.width, 120)
        XCTAssertGreaterThan(decoded.image.width, 100)
    }
}

final class SourceInfoTests: XCTestCase {
    func testAppNameRoundTrips() throws {
        let info = SourceInfo(assetName: "original.png", pixelWidth: 10, pixelHeight: 10, pointScale: 2,
                              colorProfile: nil, captureKind: .area, appName: "Slack")
        let decoded = try JSONDecoder().decode(SourceInfo.self, from: JSONEncoder().encode(info))
        XCTAssertEqual(decoded.appName, "Slack")
    }

    /// Screenshots saved before app names existed must still open.
    func testManifestWithoutAppNameDecodes() throws {
        let info = SourceInfo(assetName: "original.png", pixelWidth: 10, pixelHeight: 10, pointScale: 2,
                              colorProfile: nil, captureKind: .window, appName: "Finder")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(info)) as? [String: Any])
        json.removeValue(forKey: "appName")
        let decoded = try JSONDecoder().decode(SourceInfo.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.appName)
        XCTAssertEqual(decoded.captureKind, .window)
    }
}
