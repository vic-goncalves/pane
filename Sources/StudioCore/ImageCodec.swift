import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct DecodedImage: @unchecked Sendable {
    public var image: CGImage
    public var pointScale: Double
    public var colorProfile: String?
    public var fileExtension: String
}

public enum ImageCodecError: Error, LocalizedError {
    case unreadable
    case tooLarge(megapixels: Int)
    case encodeFailed

    public var errorDescription: String? {
        switch self {
        case .unreadable: "The file isn't a readable PNG, JPEG, or HEIC image."
        case let .tooLarge(mp): "The image is too large to edit (\(mp) megapixels). The limit is \(ImageCodec.maxDecodedPixels / 1_000_000) megapixels."
        case .encodeFailed: "The image could not be encoded."
        }
    }
}

public enum ImageCodec {
    public static let maxDecodedPixels = 120_000_000

    /// Decodes the first frame with EXIF orientation applied.
    public static func decode(_ data: Data) throws -> DecodedImage {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0 else {
            throw ImageCodecError.unreadable
        }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        var w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        var h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        if w * h > maxDecodedPixels { throw ImageCodecError.tooLarge(megapixels: w * h / 1_000_000) }
        let orientation = props[kCGImagePropertyOrientation] as? UInt32 ?? 1
        if orientation >= 5 { swap(&w, &h) }

        let image: CGImage?
        if orientation == 1 {
            image = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        } else {
            image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(w, h),
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
        }
        guard let image else { throw ImageCodecError.unreadable }

        let dpi = props[kCGImagePropertyDPIWidth] as? Double ?? 72
        let scale = (dpi / 72).rounded()
        let type = CGImageSourceGetType(src).flatMap { UTType($0 as String) }
        return DecodedImage(
            image: image,
            pointScale: min(max(scale, 1), 4),
            colorProfile: image.colorSpace?.name as String?,
            fileExtension: type?.preferredFilenameExtension ?? "png"
        )
    }

    /// Reduced-resolution copy for interactive preview.
    public static func downsample(_ image: CGImage, maxPixelDimension: Int) -> CGImage {
        guard max(image.width, image.height) > maxPixelDimension else { return image }
        return bitmapCopy(image, maxPixelDimension: maxPixelDimension)
    }

    /// A fully decoded sRGB bitmap, at most `maxPixelDimension` on its longest side. ImageIO images decode
    /// lazily on first draw; making this copy up front (off the main thread) keeps that out of drawing.
    public static func bitmapCopy(_ image: CGImage, maxPixelDimension: Int) -> CGImage {
        let longest = max(image.width, image.height)
        let f = min(1, CGFloat(maxPixelDimension) / CGFloat(longest))
        let w = max(1, Int(CGFloat(image.width) * f)), h = max(1, Int(CGFloat(image.height) * f))
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CompositionRenderer.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }

    public static func pngData(_ image: CGImage) throws -> Data {
        try encode(image, type: .png, options: [:])
    }

    public static func jpegData(_ image: CGImage, quality: Double) throws -> Data {
        try encode(image, type: .jpeg, options: [kCGImageDestinationLossyCompressionQuality: quality])
    }

    static func encode(_ image: CGImage, type: UTType, options: [CFString: Any]) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw ImageCodecError.encodeFailed
        }
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ImageCodecError.encodeFailed }
        return data as Data
    }

    public static func blurred(_ image: CGImage, radius: Double) -> CGImage {
        guard radius > 0.1 else { return image }
        let input = CIImage(cgImage: image)
        let output = input.clampedToExtent()
            .applyingGaussianBlur(sigma: radius)
            .cropped(to: input.extent)
        let context = CIContext(options: [.workingColorSpace: CompositionRenderer.sRGB])
        return context.createCGImage(output, from: input.extent, format: .RGBA8, colorSpace: CompositionRenderer.sRGB) ?? image
    }
}
