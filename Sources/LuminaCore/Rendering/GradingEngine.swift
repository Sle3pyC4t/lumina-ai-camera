import CoreGraphics
@preconcurrency import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

/// Supported still photo export formats carrying Display P3 ICC profile and preserved EXIF metadata.
public enum GradingExportFormat: String, CaseIterable, Sendable {
    case jpeg
    case heic
    case png

    public var utTypeIdentifier: CFString {
        switch self {
        case .jpeg: return UTType.jpeg.identifier as CFString
        case .heic: return UTType.heic.identifier as CFString
        case .png:  return UTType.png.identifier as CFString
        }
    }
}

/// Errors emitted by full-resolution photo decoding and export operations.
public enum GradingError: Error, Equatable, Sendable, LocalizedError {
    case emptyImage
    case failedToDecodeImage
    case failedToCreateCGImage
    case failedToEncodeImage(format: GradingExportFormat)

    public var errorDescription: String? {
        switch self {
        case .emptyImage:
            return "Input image has an empty or infinite extent."
        case .failedToDecodeImage:
            return "Failed to decode source photo data."
        case .failedToCreateCGImage:
            return "Failed to render Core Image graph into a Display P3 CGImage."
        case .failedToEncodeImage(let format):
            return "Failed to encode rendered image as \(format.rawValue.uppercased())."
        }
    }
}

/// Unified GPU Core Image rendering pipeline shared identically between 60fps live viewfinder preview
/// and full-resolution (up to 48MP ProRAW / HEIF) photo export.
///
/// Operates in `extendedLinearDisplayP3` working color space (`RGBAh`) on a shared Metal-backed
/// `CIContext`, exporting cleanly into `displayP3` with zero preview-to-export color drift.
public final class GradingEngine: @unchecked Sendable {
    public static let shared = GradingEngine()

    public let context: CIContext
    public let workingColorSpace: CGColorSpace
    public let outputColorSpace: CGColorSpace
    public let mtlDevice: MTLDevice?

    public init(mtlDevice: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        let working = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) ?? CGColorSpaceCreateDeviceRGB()
        let output = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        self.workingColorSpace = working
        self.outputColorSpace = output
        self.mtlDevice = mtlDevice

        let options: [CIContextOption: Any] = [
            .workingColorSpace: working,
            .outputColorSpace: output,
            .cacheIntermediates: false,
            .highQualityDownsample: true,
        ]
        if let device = mtlDevice {
            self.context = CIContext(mtlDevice: device, options: options)
        } else {
            self.context = CIContext(options: options)
        }
    }

    public init(
        context: CIContext,
        workingColorSpace: CGColorSpace? = nil,
        outputColorSpace: CGColorSpace? = nil,
        mtlDevice: MTLDevice? = nil
    ) {
        self.context = context
        self.workingColorSpace = workingColorSpace
            ?? CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            ?? CGColorSpaceCreateDeviceRGB()
        self.outputColorSpace = outputColorSpace
            ?? CGColorSpace(name: CGColorSpace.displayP3)
            ?? CGColorSpaceCreateDeviceRGB()
        self.mtlDevice = mtlDevice
    }

    // MARK: - Live Preview Entry Points (60fps Zero-Copy)

    /// Renders a live viewfinder frame through the unified non-destructive grading DAG.
    ///
    /// - Parameters:
    ///   - ciImage: Input camera or working preview image.
    ///   - recipe: Parametric grading recipe.
    ///   - masks: Optional aligned semantic matte masks.
    ///   - depthMap: Optional depth blur matte.
    ///   - virtualApertureBlurRadius: Extra virtual bokeh blur radius for fixed-aperture lenses.
    ///   - applyGeometry: Pass `false` in live portrait viewfinder so `16:9`/cropped presets never distort preview framing.
    ///   - frameSeed: Per-frame seed forwarded to `FilmEffects.applyFilmGrain` so live film grain animates organically.
    public func renderPreview(
        ciImage: CIImage,
        recipe: ColorRecipe,
        masks: SemanticMasks? = nil,
        depthMap: CIImage? = nil,
        virtualApertureBlurRadius: Double = 0.0,
        applyGeometry: Bool = true,
        frameSeed: Int = 0
    ) -> CIImage {
        guard Self.isValidFiniteExtent(ciImage.extent) else {
            return ciImage
        }
        let clamped = recipe.clamped()
        let effectiveRecipe = applyGeometry ? clamped : clamped.ignoringGeometry()
        let safeBlurRadius = virtualApertureBlurRadius.isFinite ? max(0.0, virtualApertureBlurRadius) : 0.0
        return applyUnifiedDAG(
            sourceImage: ciImage,
            recipe: effectiveRecipe,
            masks: masks,
            depthMap: depthMap,
            virtualApertureBlurRadius: safeBlurRadius,
            frameSeed: frameSeed,
            rawHandledExposure: false,
            rawHandledWhiteBalance: false
        )
    }

    /// Convenience zero-copy overload accepting a live `CVPixelBuffer` directly from `AVCaptureVideoDataOutput`.
    public func renderPreview(
        pixelBuffer: CVPixelBuffer,
        recipe: ColorRecipe,
        masks: SemanticMasks? = nil,
        depthMap: CIImage? = nil,
        virtualApertureBlurRadius: Double = 0.0,
        applyGeometry: Bool = true,
        frameSeed: Int = 0
    ) -> CIImage {
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        return renderPreview(
            ciImage: ciImage,
            recipe: recipe,
            masks: masks,
            depthMap: depthMap,
            virtualApertureBlurRadius: virtualApertureBlurRadius,
            applyGeometry: applyGeometry,
            frameSeed: frameSeed
        )
    }

    // MARK: - Full-Resolution Photo Export Entry Points

    /// Decodes HEIF/JPEG or 12-bit ProRAW/DNG (`CIRAWFilter`) and applies the exact same grading DAG.
    public func renderPhoto(
        imageData: Data,
        isRAW: Bool,
        recipe: ColorRecipe,
        masks: SemanticMasks? = nil,
        depthData: CIImage? = nil,
        virtualApertureBlurRadius: Double = 0.0
    ) throws -> CIImage {
        let sanitized = recipe.clamped()
        var rawHandledExposure = false
        var rawHandledWhiteBalance = false
        var decodedImage: CIImage?

        if isRAW,
           let rawFilter = CIRAWFilter(imageData: imageData),
           rawFilter.nativeSize.width > 0,
           rawFilter.nativeSize.height > 0 {
            // Apply exposure and white-balance delta directly inside 12-bit linear RAW demosaic
            // to maximize highlight recovery and shadow latitude before downstream grading.
            var appliedExposure = false
            var appliedWhiteBalance = false
            if abs(sanitized.global.exposure) > 1e-4 {
                rawFilter.exposure = Float(sanitized.global.exposure)
                appliedExposure = true
            }
            if abs(sanitized.global.temperatureDelta) > 0.5 || abs(sanitized.global.tintDelta) > 0.05 {
                let baseTemp = rawFilter.neutralTemperature
                let validBaseTemp: Float = (baseTemp.isFinite && baseTemp >= 1500 && baseTemp <= 15_000) ? baseTemp : 6500
                let baseTint = rawFilter.neutralTint.isFinite ? rawFilter.neutralTint : 0
                rawFilter.neutralTemperature = min(max(validBaseTemp + Float(sanitized.global.temperatureDelta), 2000), 12_000)
                rawFilter.neutralTint = min(max(baseTint + Float(sanitized.global.tintDelta), -150), 150)
                appliedWhiteBalance = true
            }
            if let rawOutput = rawFilter.outputImage, !rawOutput.extent.isEmpty, !rawOutput.extent.isInfinite {
                decodedImage = rawOutput
                rawHandledExposure = appliedExposure
                rawHandledWhiteBalance = appliedWhiteBalance
            }
        }

        if decodedImage == nil {
            decodedImage = CIImage(data: imageData, options: [.applyOrientationProperty: true])
        }

        guard let sourceImage = decodedImage, Self.isValidFiniteExtent(sourceImage.extent) else {
            throw GradingError.failedToDecodeImage
        }

        let safeBlurRadius = virtualApertureBlurRadius.isFinite ? max(0.0, virtualApertureBlurRadius) : 0.0
        return applyUnifiedDAG(
            sourceImage: sourceImage,
            recipe: sanitized,
            masks: masks,
            depthMap: depthData,
            virtualApertureBlurRadius: safeBlurRadius,
            frameSeed: 0,
            rawHandledExposure: rawHandledExposure,
            rawHandledWhiteBalance: rawHandledWhiteBalance
        )
    }

    /// Renders full-resolution photo data and encodes to JPEG, HEIC, or PNG with Display P3 ICC profile
    /// and preserved EXIF/TIFF/GPS metadata inside an `autoreleasepool` to cap peak memory usage.
    public func renderAndExport(
        imageData: Data,
        isRAW: Bool,
        recipe: ColorRecipe,
        masks: SemanticMasks? = nil,
        depthData: CIImage? = nil,
        virtualApertureBlurRadius: Double = 0.0,
        format: GradingExportFormat = .jpeg,
        compressionQuality: Double = 0.92,
        preserveMetadata: Bool = true
    ) throws -> Data {
        try autoreleasepool {
            let rendered = try renderPhoto(
                imageData: imageData,
                isRAW: isRAW,
                recipe: recipe,
                masks: masks,
                depthData: depthData,
                virtualApertureBlurRadius: virtualApertureBlurRadius
            )
            let metadata = preserveMetadata ? extractMetadata(from: imageData) : nil
            return try exportData(
                from: rendered,
                format: format,
                compressionQuality: compressionQuality,
                metadata: metadata
            )
        }
    }

    // MARK: - Export & Metadata Utilities

    /// Materializes a `CIImage` into a `CGImage` tagged with `outputColorSpace` (`Display P3`).
    public func createCGImage(from ciImage: CIImage) throws -> CGImage {
        let extent = ciImage.extent
        guard Self.isValidFiniteExtent(extent) else {
            throw GradingError.emptyImage
        }
        guard let cgImage = context.createCGImage(
            ciImage,
            from: extent,
            format: .RGBA8,
            colorSpace: outputColorSpace
        ) else {
            throw GradingError.failedToCreateCGImage
        }
        return cgImage
    }

    /// Encodes a graded `CIImage` into JPEG, HEIC, or PNG `Data` with embedded Display P3 ICC profile
    /// and optional preserved image metadata.
    public func exportData(
        from ciImage: CIImage,
        format: GradingExportFormat = .jpeg,
        compressionQuality: Double = 0.92,
        metadata: [String: Any]? = nil
    ) throws -> Data {
        let cgImage = try createCGImage(from: ciImage)
        let mutableData = NSMutableData()

        guard let destination = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            format.utTypeIdentifier,
            1,
            nil
        ) else {
            throw GradingError.failedToEncodeImage(format: format)
        }

        var properties: [CFString: Any] = [:]
        if let metadata = metadata {
            for (key, value) in metadata {
                properties[key as CFString] = value
            }
        }
        // Rendered pixels are already oriented upright and cropped.
        properties[kCGImagePropertyOrientation] = 1
        properties[kCGImagePropertyPixelWidth] = cgImage.width
        properties[kCGImagePropertyPixelHeight] = cgImage.height

        if format != .png {
            let quality = min(max(compressionQuality, 0.1), 1.0)
            properties[kCGImageDestinationLossyCompressionQuality] = quality
        }

        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw GradingError.failedToEncodeImage(format: format)
        }

        return mutableData as Data
    }

    /// Extracts source EXIF/TIFF/GPS/IPTC metadata while stripping stale orientation/dimension properties.
    public func extractMetadata(from imageData: Data) -> [String: Any]? {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let raw = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
            return nil
        }
        var sanitized = raw
        sanitized.removeValue(forKey: kCGImagePropertyOrientation as String)
        sanitized.removeValue(forKey: kCGImagePropertyPixelWidth as String)
        sanitized.removeValue(forKey: kCGImagePropertyPixelHeight as String)
        if var tiff = sanitized[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff.removeValue(forKey: kCGImagePropertyTIFFOrientation as String)
            sanitized[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        return sanitized
    }

    /// Maps a virtual aperture request (when driving fixed-aperture lenses) into a sensible blur radius.
    public static func virtualBlurRadius(
        forTargetAperture targetAperture: Float,
        physicalAperture: Float = 1.6
    ) -> Double {
        guard targetAperture.isFinite, physicalAperture.isFinite, targetAperture > 0 else {
            return 0.0
        }
        guard targetAperture < physicalAperture else {
            return 0.0
        }
        let stopsDelta = log2(Double(physicalAperture / targetAperture))
        return min(max(stopsDelta * 8.0, 0.0), 30.0)
    }

    /// Pre-warms all 5 built-in 33×33×33 3D film LUTs and the seamless `256×256` soft grain tile
    /// asynchronously off the UI thread so the first filter tap has zero CPU hitch.
    public func prewarmBuiltInLUTs() {
        for lut in BuiltInFilmLUT.allCases {
            _ = FilmLUTEngine.cubeData(for: lut.rawValue)
        }
        FilmEffects.prewarmGrainTile()
    }

    /// Rotates a Portrait (`90°`-locked) camera frame upright according to the physical gravity
    /// orientation so DeepSeek Vision always inspects a true upright landscape/portrait image
    /// even when iOS Portrait Orientation Lock is enabled.
    ///
    /// - `.portrait`: unchanged (origin normalized if needed).
    /// - `.landscapeRight` (Dynamic Island on left, right edge pointing up): rotates 90° CCW (`oriented(.left)`),
    ///   moving the portrait right edge to visual top and portrait top edge to visual left.
    /// - `.landscapeLeft` (Dynamic Island on right, left edge pointing up): rotates 90° CW (`oriented(.right)`),
    ///   moving the portrait left edge to visual top and portrait top edge to visual right.
    public static func orientPortraitFrameForAI(
        _ image: CIImage,
        physicalOrientation: CameraInterfaceOrientation
    ) -> CIImage {
        guard isValidFiniteExtent(image.extent) else {
            return image
        }
        let rotated: CIImage
        switch physicalOrientation {
        case .portrait:
            rotated = image
        case .landscapeRight:
            rotated = image.oriented(.left)
        case .landscapeLeft:
            rotated = image.oriented(.right)
        }
        let ext = rotated.extent
        if abs(ext.origin.x) > 1e-4 || abs(ext.origin.y) > 1e-4 {
            return rotated.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))
        }
        return rotated
    }

    /// Renders a crisp high-contrast amber-gold target box (`~3px` stroke + `1px` dark outer contrast
    /// outline + corner bracket ticks + small center crosshair dot) directly onto an upright `<=512px`
    /// AI upload copy so DeepSeek Vision sees the exact user-selected subject unambiguously.
    ///
    /// - Parameters:
    ///   - uprightImage: Upright `CIImage` (after `orientPortraitFrameForAI`) to annotate.
    ///   - selection: User subject selection in upright top-left `[0..1]` normalized coordinates.
    /// - Returns: Composite `CIImage` with the golden target overlay (never mutates live preview or saved photos).
    public static func annotateSubjectSelection(
        on uprightImage: CIImage,
        selection: UserSubjectSelection
    ) -> CIImage {
        let extent = uprightImage.extent
        guard isValidFiniteExtent(extent) else {
            return uprightImage
        }

        let width = max(1, Int(extent.width.rounded()))
        let height = max(1, Int(extent.height.rounded()))
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        guard let cgContext = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return uprightImage
        }

        cgContext.setAllowsAntialiasing(true)
        cgContext.setShouldAntialias(true)
        cgContext.clear(CGRect(x: 0, y: 0, width: width, height: height))

        let clamped = selection.clamped()
        let imgW = CGFloat(width)
        let imgH = CGFloat(height)

        // Convert top-left [0..1] normalized coordinates into CGContext bottom-left pixel coordinates.
        let centerX = min(max(CGFloat(clamped.normalizedPoint.x) * imgW, 4.0), max(4.0, imgW - 4.0))
        let centerY = min(max((1.0 - CGFloat(clamped.normalizedPoint.y)) * imgH, 4.0), max(4.0, imgH - 4.0))

        let boxRect: CGRect
        if clamped.normalizedBox.w < 0.01 || clamped.normalizedBox.h < 0.01 {
            let side = max(18.0, min(imgW, imgH) * 0.16)
            let x = min(max(centerX - side * 0.5, 3.0), max(3.0, imgW - side - 3.0))
            let y = min(max(centerY - side * 0.5, 3.0), max(3.0, imgH - side - 3.0))
            boxRect = CGRect(x: x, y: y, width: min(side, max(4.0, imgW - 6.0)), height: min(side, max(4.0, imgH - 6.0)))
        } else {
            let rawX = CGFloat(clamped.normalizedBox.x) * imgW
            let rawW = max(12.0, CGFloat(clamped.normalizedBox.w) * imgW)
            let rawH = max(12.0, CGFloat(clamped.normalizedBox.h) * imgH)
            let rawY = (1.0 - CGFloat(clamped.normalizedBox.y) - CGFloat(clamped.normalizedBox.h)) * imgH

            let insetMargin: CGFloat = 2.5
            let safeMinX = min(max(rawX, insetMargin), max(insetMargin, imgW - insetMargin - 4.0))
            let safeMinY = min(max(rawY, insetMargin), max(insetMargin, imgH - insetMargin - 4.0))
            let safeMaxX = min(max(rawX + rawW, safeMinX + 4.0), max(safeMinX + 4.0, imgW - insetMargin))
            let safeMaxY = min(max(rawY + rawH, safeMinY + 4.0), max(safeMinY + 4.0, imgH - insetMargin))
            boxRect = CGRect(x: safeMinX, y: safeMinY, width: safeMaxX - safeMinX, height: safeMaxY - safeMinY)
        }

        let minDim = min(imgW, imgH)
        let strokeWidth = min(max(minDim * 0.008, 2.5), 4.0) // ~3px on 384–512px upload frame
        let outlineWidth = strokeWidth + 2.0                 // ~1px dark halo on each side
        let darkOutlineColor = CGColor(colorSpace: colorSpace, components: [0.0, 0.0, 0.0, 0.82])!
        let amberGoldColor = CGColor(colorSpace: colorSpace, components: [1.0, 0.78, 0.12, 1.0])!

        // 1. Dark outer contrast border so amber-gold stands out sharply on bright skies.
        cgContext.setStrokeColor(darkOutlineColor)
        cgContext.setLineWidth(outlineWidth)
        cgContext.setLineJoin(.round)
        cgContext.stroke(boxRect)

        // 2. Primary bright amber-gold target rectangle.
        cgContext.setStrokeColor(amberGoldColor)
        cgContext.setLineWidth(strokeWidth)
        cgContext.stroke(boxRect)

        // 3. Subtle reinforced corner bracket ticks for unmistakable visual lock-on.
        let tickLen = min(max(min(boxRect.width, boxRect.height) * 0.22, 6.0), 16.0)
        let bracketPath = CGMutablePath()
        // Bottom-left
        bracketPath.move(to: CGPoint(x: boxRect.minX, y: boxRect.minY + tickLen))
        bracketPath.addLine(to: CGPoint(x: boxRect.minX, y: boxRect.minY))
        bracketPath.addLine(to: CGPoint(x: boxRect.minX + tickLen, y: boxRect.minY))
        // Bottom-right
        bracketPath.move(to: CGPoint(x: boxRect.maxX - tickLen, y: boxRect.minY))
        bracketPath.addLine(to: CGPoint(x: boxRect.maxX, y: boxRect.minY))
        bracketPath.addLine(to: CGPoint(x: boxRect.maxX, y: boxRect.minY + tickLen))
        // Top-left
        bracketPath.move(to: CGPoint(x: boxRect.minX, y: boxRect.maxY - tickLen))
        bracketPath.addLine(to: CGPoint(x: boxRect.minX, y: boxRect.maxY))
        bracketPath.addLine(to: CGPoint(x: boxRect.minX + tickLen, y: boxRect.maxY))
        // Top-right
        bracketPath.move(to: CGPoint(x: boxRect.maxX - tickLen, y: boxRect.maxY))
        bracketPath.addLine(to: CGPoint(x: boxRect.maxX, y: boxRect.maxY))
        bracketPath.addLine(to: CGPoint(x: boxRect.maxX, y: boxRect.maxY - tickLen))

        cgContext.setLineCap(.round)
        cgContext.setStrokeColor(amberGoldColor)
        cgContext.setLineWidth(strokeWidth + 1.0)
        cgContext.addPath(bracketPath)
        cgContext.strokePath()

        // 4. Small center crosshair dot inside the selected region.
        let dotCenter = CGPoint(x: centerX, y: centerY)
        let crossArm: CGFloat = 5.0
        cgContext.setStrokeColor(darkOutlineColor)
        cgContext.setLineWidth(3.0)
        cgContext.move(to: CGPoint(x: dotCenter.x - crossArm, y: dotCenter.y))
        cgContext.addLine(to: CGPoint(x: dotCenter.x + crossArm, y: dotCenter.y))
        cgContext.move(to: CGPoint(x: dotCenter.x, y: dotCenter.y - crossArm))
        cgContext.addLine(to: CGPoint(x: dotCenter.x, y: dotCenter.y + crossArm))
        cgContext.strokePath()

        cgContext.setStrokeColor(amberGoldColor)
        cgContext.setLineWidth(1.5)
        cgContext.move(to: CGPoint(x: dotCenter.x - crossArm, y: dotCenter.y))
        cgContext.addLine(to: CGPoint(x: dotCenter.x + crossArm, y: dotCenter.y))
        cgContext.move(to: CGPoint(x: dotCenter.x, y: dotCenter.y - crossArm))
        cgContext.addLine(to: CGPoint(x: dotCenter.x, y: dotCenter.y + crossArm))
        cgContext.strokePath()

        let outerDotRect = CGRect(x: dotCenter.x - 3.5, y: dotCenter.y - 3.5, width: 7.0, height: 7.0)
        cgContext.setFillColor(darkOutlineColor)
        cgContext.fillEllipse(in: outerDotRect)
        let innerDotRect = CGRect(x: dotCenter.x - 2.2, y: dotCenter.y - 2.2, width: 4.4, height: 4.4)
        cgContext.setFillColor(amberGoldColor)
        cgContext.fillEllipse(in: innerDotRect)

        guard let overlayCG = cgContext.makeImage() else {
            return uprightImage
        }

        var overlayCI = CIImage(cgImage: overlayCG)
        if abs(extent.origin.x) > 1e-4 || abs(extent.origin.y) > 1e-4 {
            overlayCI = overlayCI.transformed(by: CGAffineTransform(translationX: extent.origin.x, y: extent.origin.y))
        }
        return overlayCI.composited(over: uprightImage).cropped(to: extent)
    }

    // MARK: - Unified Non-Destructive Rendering DAG

    private func applyUnifiedDAG(
        sourceImage: CIImage,
        recipe: ColorRecipe,
        masks: SemanticMasks?,
        depthMap: CIImage?,
        virtualApertureBlurRadius: Double,
        frameSeed: Int,
        rawHandledExposure: Bool,
        rawHandledWhiteBalance: Bool
    ) -> CIImage {
        // True zero-cost passthrough for identity recipes without virtual bokeh.
        if recipe.isIdentity && virtualApertureBlurRadius <= 0.05 && !rawHandledExposure && !rawHandledWhiteBalance {
            return sourceImage
        }

        // Stage 1: Geometry (straighten + maximal inscribed rect + aspect ratio + cropScale + offset)
        let geometryResult = applyGeometry(
            to: sourceImage,
            geometry: recipe.geometry,
            masks: masks,
            depthMap: depthMap
        )
        let safeExtent = Self.isValidFiniteExtent(geometryResult.image.extent)
            ? geometryResult.image.extent
            : sourceImage.extent
        var current = Self.isValidFiniteExtent(geometryResult.image.extent)
            ? geometryResult.image
            : sourceImage
        let alignedMasks = geometryResult.masks
        let alignedDepth = geometryResult.depthMap

        // Stage 2: Global Exposure, Tone, White Balance & Color
        current = applyGlobal(
            to: current,
            global: recipe.global,
            skipExposure: rawHandledExposure,
            skipWhiteBalance: rawHandledWhiteBalance
        )

        // Stage 2.5: 33×33×33 3D Film Color LUT (CIColorCubeWithColorSpace)
        if let lutID = recipe.film.lutID, recipe.film.lutIntensity > 0.0005 {
            current = FilmLUTEngine.applyLUT(
                id: lutID,
                intensity: recipe.film.lutIntensity,
                to: current,
                extent: safeExtent
            )
        }

        // Stage 3: Split Tone
        current = FilmEffects.applySplitTone(
            current,
            shadowHue: recipe.splitTone.shadowHue,
            shadowSaturation: recipe.splitTone.shadowSaturation,
            highlightHue: recipe.splitTone.highlightHue,
            highlightSaturation: recipe.splitTone.highlightSaturation,
            balance: recipe.splitTone.balance
        )

        // Stage 4: Local Semantic Masking (Subject / Background / Sky) & Depth/Mask Virtual Bokeh
        current = applyLocal(
            to: current,
            local: recipe.local,
            masks: alignedMasks,
            depthMap: alignedDepth,
            virtualApertureBlurRadius: virtualApertureBlurRadius
        )

        // Stage 5: Optical Halation, Organic Film Grain & Vignette
        current = FilmEffects.applyHalation(
            current,
            amount: recipe.film.halationAmount
        )
        current = FilmEffects.applyFilmGrain(
            current,
            amount: recipe.film.grainAmount,
            size: recipe.film.grainSize,
            seed: frameSeed
        )
        current = FilmEffects.applyVignette(
            current,
            intensity: recipe.film.vignetteIntensity
        )

        // Guarantee finite, non-empty, non-NaN output extent for every recipe.
        if !Self.isValidFiniteExtent(current.extent) {
            current = current.cropped(to: safeExtent)
        }
        return Self.isValidFiniteExtent(current.extent) ? current : sourceImage
    }

    private static func isValidFiniteExtent(_ rect: CGRect) -> Bool {
        !rect.isEmpty
            && !rect.isInfinite
            && !rect.isNull
            && rect.origin.x.isFinite
            && rect.origin.y.isFinite
            && rect.size.width.isFinite
            && rect.size.height.isFinite
            && rect.size.width > 0
            && rect.size.height > 0
    }

    // MARK: - Stage 1: Geometry (Straighten & Inscribed Crop)

    private struct GeometryTransformResult {
        let image: CIImage
        let masks: SemanticMasks?
        let depthMap: CIImage?
    }

    private func applyGeometry(
        to image: CIImage,
        geometry: GeometryAdjustments,
        masks: SemanticMasks?,
        depthMap: CIImage?
    ) -> GeometryTransformResult {
        let srcExtent = image.extent
        let isIdentityGeometry = abs(geometry.straightenDegrees) < 0.001
            && geometry.aspectRatio == .original
            && abs(geometry.cropScale - 1.0) < 0.0005
            && abs(geometry.cropCenterOffset.x) < 0.0005
            && abs(geometry.cropCenterOffset.y) < 0.0005

        if isIdentityGeometry {
            let alignedMasks = alignMasks(masks, toExtent: srcExtent)
            let alignedDepth = depthMap.map { alignAuxiliaryImage($0, toExtent: srcExtent) }
            return GeometryTransformResult(image: image, masks: alignedMasks, depthMap: alignedDepth)
        }

        let width = Double(srcExtent.width)
        let height = Double(srcExtent.height)
        guard width > 1.0, height > 1.0 else {
            return GeometryTransformResult(image: image, masks: masks, depthMap: depthMap)
        }

        // Normalize origin to (0, 0) for clean center-based rotation & crop math.
        let toOrigin = CGAffineTransform(translationX: -srcExtent.origin.x, y: -srcExtent.origin.y)
        let radians = geometry.straightenDegrees * .pi / 180.0
        let cx = width * 0.5
        let cy = height * 0.5

        let rotateAroundCenter: CGAffineTransform
        if abs(radians) >= 1e-5 {
            rotateAroundCenter = CGAffineTransform(translationX: -cx, y: -cy)
                .concatenating(CGAffineTransform(rotationAngle: CGFloat(radians)))
                .concatenating(CGAffineTransform(translationX: cx, y: cy))
        } else {
            rotateAroundCenter = .identity
        }

        // Exact maximal inscribed axis-aligned rectangle of target aspect ratio `r` inside rotated (W, H):
        // w*cos + h*sin <= W and w*sin + h*cos <= H, with w = r*h.
        let targetRatio = geometry.aspectRatio.numericRatio ?? (width / height)
        let c = abs(cos(radians))
        let s = abs(sin(radians))
        let hMax = min(width / (targetRatio * c + s), height / (targetRatio * s + c))
        let wMax = targetRatio * hMax

        let scale = min(max(geometry.cropScale, 0.25), 1.0)
        let safeWMax = max(1.0, floor(wMax + 1e-6))
        let safeHMax = max(1.0, floor(hMax + 1e-6))

        let cropW = max(1.0, min(safeWMax, (wMax * scale).rounded()))
        let cropH = max(1.0, min(safeHMax, (hMax * scale).rounded()))

        // Clamp crop center offset strictly within the inscribed safe region (zero black borders).
        let maxShiftX = max(0.0, (wMax - cropW) * 0.5)
        let maxShiftY = max(0.0, (hMax - cropH) * 0.5)
        let shiftX = min(max(geometry.cropCenterOffset.x * wMax, -maxShiftX), maxShiftX)
        // Core Image Y points up while normalized UI/JSON Y points down.
        let shiftY = min(max(-geometry.cropCenterOffset.y * hMax, -maxShiftY), maxShiftY)

        let cropRect = CGRect(
            x: cx + shiftX - cropW * 0.5,
            y: cy + shiftY - cropH * 0.5,
            width: cropW,
            height: cropH
        )
        let normalizeOutput = CGAffineTransform(translationX: -cropRect.origin.x, y: -cropRect.origin.y)
        let finalExtent = CGRect(x: 0, y: 0, width: cropW, height: cropH)

        func transformLayer(_ layer: CIImage) -> CIImage {
            let normalized = layer.transformed(by: toOrigin)
            let rotated: CIImage
            if abs(radians) >= 1e-5 {
                rotated = normalized.clampedToExtent().transformed(by: rotateAroundCenter)
            } else {
                rotated = normalized
            }
            return rotated
                .cropped(to: cropRect)
                .transformed(by: normalizeOutput)
                .cropped(to: finalExtent)
        }

        let transformedImage = transformLayer(image)

        let transformedMasks: SemanticMasks? = masks.map { m in
            SemanticMasks(
                subjectMask: m.subjectMask.map { transformLayer(alignAuxiliaryImage($0, toExtent: srcExtent)) },
                backgroundMask: m.backgroundMask.map { transformLayer(alignAuxiliaryImage($0, toExtent: srcExtent)) },
                skyMask: m.skyMask.map { transformLayer(alignAuxiliaryImage($0, toExtent: srcExtent)) },
                skinMask: m.skinMask.map { transformLayer(alignAuxiliaryImage($0, toExtent: srcExtent)) },
                hairMask: m.hairMask.map { transformLayer(alignAuxiliaryImage($0, toExtent: srcExtent)) }
            )
        }

        let transformedDepth = depthMap.map { transformLayer(alignAuxiliaryImage($0, toExtent: srcExtent)) }

        return GeometryTransformResult(
            image: transformedImage,
            masks: transformedMasks,
            depthMap: transformedDepth
        )
    }

    // MARK: - Stage 2: Global Tone & Color

    private func applyGlobal(
        to image: CIImage,
        global: GlobalAdjustments,
        skipExposure: Bool,
        skipWhiteBalance: Bool
    ) -> CIImage {
        var current = image
        let extent = image.extent

        // 1. Exposure (EV)
        if !skipExposure && abs(global.exposure) > 1e-4 {
            let exposureFilter = CIFilter.exposureAdjust()
            exposureFilter.inputImage = current
            exposureFilter.ev = Float(global.exposure)
            if let out = exposureFilter.outputImage {
                current = out.cropped(to: extent)
            }
        }

        // 2. Highlights recovery & Shadows lift/deepen
        if global.highlights < -1e-4 || abs(global.shadows) > 1e-4 {
            let hs = CIFilter.highlightShadowAdjust()
            hs.inputImage = current
            hs.highlightAmount = global.highlights < 0 ? Float(max(0.0, 1.0 + global.highlights)) : 1.0
            hs.shadowAmount = Float(global.shadows)
            if let out = hs.outputImage {
                current = out.cropped(to: extent)
            }
        }

        // 3. Blacks, Whites & positive Highlights boost via smooth film curve
        let effectiveWhites = min(max(global.whites + max(0.0, global.highlights) * 0.45, -1.0), 1.0)
        if abs(global.blacks) > 1e-4 || abs(effectiveWhites) > 1e-4 {
            current = FilmEffects.applyFilmCurve(
                current,
                blacks: global.blacks,
                whites: effectiveWhites,
                filmStrength: 0.0
            )
        }

        // 4. Contrast & Saturation
        // Contrast uses a perceptual CIToneCurve anchored strictly at (0,0), (0.5,0.5), (1,1)
        // instead of linear-space CIColorControls (which pivots around linear 0.5 = 0.735 perceptual,
        // crushing shadows when contrast > 1 and washing out pure blacks when contrast < 1).
        if abs(global.contrast - 1.0) > 1e-4 {
            let delta = (global.contrast - 1.0) * 0.22
            let p1Y = min(max(0.25 - delta, 0.04), 0.44)
            let p3Y = min(max(0.75 + delta, 0.56), 0.96)
            let contrastCurve = CIFilter.toneCurve()
            contrastCurve.inputImage = current
            contrastCurve.point0 = CGPoint(x: 0.0, y: 0.0)
            contrastCurve.point1 = CGPoint(x: 0.25, y: p1Y)
            contrastCurve.point2 = CGPoint(x: 0.50, y: 0.50)
            contrastCurve.point3 = CGPoint(x: 0.75, y: p3Y)
            contrastCurve.point4 = CGPoint(x: 1.0, y: 1.0)
            if let out = contrastCurve.outputImage {
                current = out.cropped(to: extent)
            }
        }

        if abs(global.saturation) > 1e-4 {
            let controls = CIFilter.colorControls()
            controls.inputImage = current
            controls.contrast = 1.0
            controls.saturation = Float(max(0.0, 1.0 + global.saturation))
            controls.brightness = 0.0
            if let out = controls.outputImage {
                current = out.cropped(to: extent)
            }
        }

        // 5. Color Temperature & Tint
        if !skipWhiteBalance && (abs(global.temperatureDelta) > 0.5 || abs(global.tintDelta) > 0.05) {
            current = applyTemperatureAndTint(
                to: current,
                temperatureDelta: global.temperatureDelta,
                tintDelta: global.tintDelta
            )
        }

        // 6. Vibrance
        if abs(global.vibrance) > 1e-4 {
            let vibrance = CIFilter.vibrance()
            vibrance.inputImage = current
            vibrance.amount = Float(global.vibrance)
            if let out = vibrance.outputImage {
                current = out.cropped(to: extent)
            }
        }

        return current.cropped(to: extent)
    }

    // MARK: - Stage 4: Local Masking & Virtual Bokeh

    private func applyLocal(
        to image: CIImage,
        local: LocalAdjustments,
        masks: SemanticMasks?,
        depthMap: CIImage?,
        virtualApertureBlurRadius: Double
    ) -> CIImage {
        let extent = image.extent
        var current = image

        let subjectMask = masks?.subjectMask
        let backgroundMask: CIImage? = masks?.backgroundMask ?? subjectMask.map {
            VisionMaskEngine.invertMask($0, extent: extent)
        }
        let skyMask = masks?.skyMask

        // 1. Virtual Bokeh / Depth-Driven Background Blur
        let effectiveBlurRadius = max(local.backgroundBlurRadius, virtualApertureBlurRadius)
        if effectiveBlurRadius > 0.1, let blurMask = depthMap ?? backgroundMask {
            let variableBlur = CIFilter.maskedVariableBlur()
            variableBlur.inputImage = current.clampedToExtent()
            variableBlur.mask = blurMask.cropped(to: extent)
            variableBlur.radius = Float(min(effectiveBlurRadius, 30.0))
            if let blurred = variableBlur.outputImage {
                current = blurred.cropped(to: extent)
            }
        }

        // 2. Background Exposure
        if abs(local.backgroundExposure) > 1e-4, let bgMask = backgroundMask {
            let exposure = CIFilter.exposureAdjust()
            exposure.inputImage = current
            exposure.ev = Float(local.backgroundExposure)
            if let adjusted = exposure.outputImage {
                let blend = CIFilter.blendWithMask()
                blend.inputImage = adjusted.cropped(to: extent)
                blend.backgroundImage = current
                blend.maskImage = bgMask.cropped(to: extent)
                if let out = blend.outputImage {
                    current = out.cropped(to: extent)
                }
            }
        }

        // 3. Subject Exposure & Warmth
        if (abs(local.subjectExposure) > 1e-4 || abs(local.subjectWarmth) > 0.5), let subjMask = subjectMask {
            var adjusted = current
            if abs(local.subjectExposure) > 1e-4 {
                let exposure = CIFilter.exposureAdjust()
                exposure.inputImage = adjusted
                exposure.ev = Float(local.subjectExposure)
                adjusted = (exposure.outputImage ?? adjusted).cropped(to: extent)
            }
            if abs(local.subjectWarmth) > 0.5 {
                adjusted = applyTemperatureAndTint(
                    to: adjusted,
                    temperatureDelta: local.subjectWarmth,
                    tintDelta: 0.0
                )
            }
            let blend = CIFilter.blendWithMask()
            blend.inputImage = adjusted.cropped(to: extent)
            blend.backgroundImage = current
            blend.maskImage = subjMask.cropped(to: extent)
            if let out = blend.outputImage {
                current = out.cropped(to: extent)
            }
        }

        // 4. Sky Exposure & Saturation
        if (abs(local.skyExposure) > 1e-4 || abs(local.skySaturation) > 1e-4), let sky = skyMask {
            var adjusted = current
            if abs(local.skyExposure) > 1e-4 {
                let exposure = CIFilter.exposureAdjust()
                exposure.inputImage = adjusted
                exposure.ev = Float(local.skyExposure)
                adjusted = (exposure.outputImage ?? adjusted).cropped(to: extent)
            }
            if abs(local.skySaturation) > 1e-4 {
                let controls = CIFilter.colorControls()
                controls.inputImage = adjusted
                controls.saturation = Float(max(0.0, 1.0 + local.skySaturation))
                controls.contrast = 1.0
                controls.brightness = 0.0
                adjusted = (controls.outputImage ?? adjusted).cropped(to: extent)
            }
            let blend = CIFilter.blendWithMask()
            blend.inputImage = adjusted.cropped(to: extent)
            blend.backgroundImage = current
            blend.maskImage = sky.cropped(to: extent)
            if let out = blend.outputImage {
                current = out.cropped(to: extent)
            }
        }

        return current.cropped(to: extent)
    }

    // MARK: - Helpers

    private func applyTemperatureAndTint(
        to image: CIImage,
        temperatureDelta: Double,
        tintDelta: Double
    ) -> CIImage {
        let baseKelvin = 6500.0
        let sourceKelvin = min(max(baseKelvin + temperatureDelta, 2000.0), 12_000.0)
        let sourceTint = min(max(tintDelta, -150.0), 150.0)

        let filter = CIFilter.temperatureAndTint()
        filter.inputImage = image
        filter.neutral = CIVector(x: CGFloat(sourceKelvin), y: CGFloat(sourceTint))
        filter.targetNeutral = CIVector(x: CGFloat(baseKelvin), y: 0.0)
        return (filter.outputImage ?? image).cropped(to: image.extent)
    }

    private func alignMasks(_ masks: SemanticMasks?, toExtent extent: CGRect) -> SemanticMasks? {
        guard let masks = masks else { return nil }
        return SemanticMasks(
            subjectMask: masks.subjectMask.map { alignAuxiliaryImage($0, toExtent: extent) },
            backgroundMask: masks.backgroundMask.map { alignAuxiliaryImage($0, toExtent: extent) },
            skyMask: masks.skyMask.map { alignAuxiliaryImage($0, toExtent: extent) },
            skinMask: masks.skinMask.map { alignAuxiliaryImage($0, toExtent: extent) },
            hairMask: masks.hairMask.map { alignAuxiliaryImage($0, toExtent: extent) }
        )
    }

    private func alignAuxiliaryImage(_ aux: CIImage, toExtent targetExtent: CGRect) -> CIImage {
        guard !aux.extent.isEmpty, !aux.extent.isInfinite else {
            return aux.cropped(to: targetExtent)
        }
        if aux.extent.equalTo(targetExtent) {
            return aux
        }
        let scaleX = targetExtent.width / max(aux.extent.width, 1e-6)
        let scaleY = targetExtent.height / max(aux.extent.height, 1e-6)
        return aux
            .transformed(by: CGAffineTransform(translationX: -aux.extent.origin.x, y: -aux.extent.origin.y))
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            .transformed(by: CGAffineTransform(translationX: targetExtent.origin.x, y: targetExtent.origin.y))
            .cropped(to: targetExtent)
    }
}
