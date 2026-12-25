import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Errors & Presets

public enum ImageEncoderError: Error, Sendable, Equatable, LocalizedError {
    case invalidImageData
    case invalidParameters(String)
    case resizeFailed
    case jpegEncodingFailed

    public var errorDescription: String? {
        switch self {
        case .invalidImageData:
            return "Input data could not be decoded as a valid image."
        case .invalidParameters(let reason):
            return "Invalid image encoding parameters: \(reason)"
        case .resizeFailed:
            return "Failed to downscale image with CoreGraphics."
        case .jpegEncodingFailed:
            return "Failed to encode image as JPEG via ImageIO."
        }
    }
}

public struct ImageEncodingPreset: Sendable, Equatable {
    public let maxEdge: Int
    public let jpegQuality: Double
    public let detail: ImageDetailLevel

    public init(maxEdge: Int, jpegQuality: Double, detail: ImageDetailLevel) {
        self.maxEdge = maxEdge
        self.jpegQuality = jpegQuality
        self.detail = detail
    }

    /// Real-time viewfinder director: 512px max edge, JPEG 0.65, detail "low".
    public static let viewfinder = ImageEncodingPreset(
        maxEdge: 512,
        jpegQuality: 0.65,
        detail: .low
    )

    /// Post-capture darkroom grading: 1024px max edge, JPEG 0.80, detail "auto".
    public static let darkroom = ImageEncodingPreset(
        maxEdge: 1024,
        jpegQuality: 0.80,
        detail: .auto
    )

    /// Multi-photo burst selection (2-6 frames): 512px max edge, JPEG 0.65, detail "low".
    public static let burst = ImageEncodingPreset(
        maxEdge: 512,
        jpegQuality: 0.65,
        detail: .low
    )
}

public struct EncodedImageResult: Sendable, Equatable {
    public let jpegData: Data
    public let width: Int
    public let height: Int
    public let dataURI: String

    public init(jpegData: Data, width: Int, height: Int, dataURI: String) {
        self.jpegData = jpegData
        self.width = width
        self.height = height
        self.dataURI = dataURI
    }
}

// MARK: - Cross-Platform Image Encoder (CoreGraphics + ImageIO)

public enum ImageEncoder: Sendable {
    private static let jpegDataURIPrefix = "data:image/jpeg;base64,"

    /// Computes aspect-ratio-preserving target dimensions without upscaling.
    public static func resizedDimensions(
        width: Int,
        height: Int,
        maxEdge: Int
    ) throws -> (width: Int, height: Int) {
        guard width > 0, height > 0 else {
            throw ImageEncoderError.invalidParameters("Image dimensions must be positive (\(width)x\(height)).")
        }
        guard maxEdge > 0 else {
            throw ImageEncoderError.invalidParameters("maxEdge must be positive (\(maxEdge)).")
        }

        let longest = max(width, height)
        if longest <= maxEdge {
            return (width, height)
        }

        let scale = Double(maxEdge) / Double(longest)
        let scaledWidth = max(1, min(maxEdge, Int((Double(width) * scale).rounded())))
        let scaledHeight = max(1, min(maxEdge, Int((Double(height) * scale).rounded())))
        return (scaledWidth, scaledHeight)
    }

    public static func formatJPEGDataURI(_ jpegData: Data) -> String {
        jpegDataURIPrefix + jpegData.base64EncodedString()
    }

    public static func encode(
        imageData: Data,
        preset: ImageEncodingPreset
    ) throws -> EncodedImageResult {
        try encode(imageData: imageData, maxEdge: preset.maxEdge, jpegQuality: preset.jpegQuality)
    }

    /// Fast path for already-upright, pre-sized JPEG frames (e.g. from GPU `captureCurrentPreviewForAI`):
    /// skips redundant decode/re-encode when `imageData` is a valid upright JPEG with
    /// `max(width, height) <= preset.maxEdge` and reasonable byte size, falling back to full
    /// downscaling/orientation baking otherwise.
    public static func encodeOrPassthroughJPEG(
        imageData: Data,
        preset: ImageEncodingPreset,
        maxPassthroughBytes: Int = 250_000
    ) throws -> EncodedImageResult {
        guard !imageData.isEmpty else {
            throw ImageEncoderError.invalidImageData
        }

        if imageData.count <= maxPassthroughBytes,
           let source = CGImageSourceCreateWithData(imageData as CFData, nil),
           CGImageSourceGetCount(source) > 0,
           let uti = CGImageSourceGetType(source) as String?,
           uti == UTType.jpeg.identifier,
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = props[kCGImagePropertyPixelWidth] as? Int,
           let height = props[kCGImagePropertyPixelHeight] as? Int,
           width > 0, height > 0,
           max(width, height) <= preset.maxEdge {
            let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
            if orientation == 1 {
                return EncodedImageResult(
                    jpegData: imageData,
                    width: width,
                    height: height,
                    dataURI: formatJPEGDataURI(imageData)
                )
            }
        }

        return try encode(imageData: imageData, preset: preset)
    }

    public static func encode(
        cgImage: CGImage,
        preset: ImageEncodingPreset
    ) throws -> EncodedImageResult {
        try encode(cgImage: cgImage, maxEdge: preset.maxEdge, jpegQuality: preset.jpegQuality)
    }

    /// Decodes arbitrary image bytes (JPEG/HEIC/PNG/DNG), applies EXIF orientation,
    /// downscales so `max(width, height) <= maxEdge` preserving aspect ratio, and encodes
    /// an sRGB opaque JPEG plus `data:image/jpeg;base64,...` URI.
    public static func encode(
        imageData: Data,
        maxEdge: Int,
        jpegQuality: Double
    ) throws -> EncodedImageResult {
        guard !imageData.isEmpty else {
            throw ImageEncoderError.invalidImageData
        }
        guard maxEdge > 0 else {
            throw ImageEncoderError.invalidParameters("maxEdge must be positive.")
        }

        let clampedQuality = min(max(jpegQuality, 0.05), 1.0)
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              CGImageSourceGetCount(source) > 0 else {
            throw ImageEncoderError.invalidImageData
        }

        // Determine oriented source dimensions to avoid upscaling when source is smaller than maxEdge.
        let effectiveMaxEdge = computeEffectiveMaxEdge(source: source, requestedMaxEdge: maxEdge)

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: effectiveMaxEdge
        ]

        let decodedImage: CGImage
        if let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) {
            decodedImage = thumb
        } else if let full = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            decodedImage = full
        } else {
            throw ImageEncoderError.invalidImageData
        }

        return try encode(cgImage: decodedImage, maxEdge: maxEdge, jpegQuality: clampedQuality)
    }

    /// Downscales a `CGImage` preserving aspect ratio (no upscaling), normalizes into opaque sRGB,
    /// and encodes as JPEG + `data:image/jpeg;base64,...` URI.
    public static func encode(
        cgImage: CGImage,
        maxEdge: Int,
        jpegQuality: Double
    ) throws -> EncodedImageResult {
        guard maxEdge > 0 else {
            throw ImageEncoderError.invalidParameters("maxEdge must be positive.")
        }

        let clampedQuality = min(max(jpegQuality, 0.05), 1.0)
        let target = try resizedDimensions(
            width: cgImage.width,
            height: cgImage.height,
            maxEdge: maxEdge
        )

        let normalizedImage = try renderOpaqueSRGB(
            cgImage: cgImage,
            width: target.width,
            height: target.height
        )
        let jpegData = try encodeJPEG(cgImage: normalizedImage, quality: clampedQuality)
        return EncodedImageResult(
            jpegData: jpegData,
            width: normalizedImage.width,
            height: normalizedImage.height,
            dataURI: formatJPEGDataURI(jpegData)
        )
    }

    // MARK: - Internals

    private static func computeEffectiveMaxEdge(
        source: CGImageSource,
        requestedMaxEdge: Int
    ) -> Int {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let pixelWidth = props[kCGImagePropertyPixelWidth] as? Int,
              let pixelHeight = props[kCGImagePropertyPixelHeight] as? Int,
              pixelWidth > 0, pixelHeight > 0 else {
            return requestedMaxEdge
        }
        return min(requestedMaxEdge, max(pixelWidth, pixelHeight))
    }

    private static func renderOpaqueSRGB(
        cgImage: CGImage,
        width: Int,
        height: Int
    ) throws -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue

        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw ImageEncoderError.resizeFailed
        }

        context.interpolationQuality = .high
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        guard let output = context.makeImage() else {
            throw ImageEncoderError.resizeFailed
        }
        return output
    }

    private static func encodeJPEG(cgImage: CGImage, quality: Double) throws -> Data {
        let outputData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            outputData as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw ImageEncoderError.jpegEncodingFailed
        }

        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)

        guard CGImageDestinationFinalize(destination) else {
            throw ImageEncoderError.jpegEncodingFailed
        }
        return outputData as Data
    }
}
