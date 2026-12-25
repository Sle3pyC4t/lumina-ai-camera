import Accelerate
import CoreGraphics
@preconcurrency import CoreImage
import CoreVideo
import Foundation
import Metal

/// Real-time downsampled luminance statistics matching the camera telemetry contract.
public struct HistogramStats: Codable, Equatable, Sendable {
    /// Percentage of pixels (0...100) with luminance strictly above the highlight threshold (> 0.98).
    public let highlightClipPct: Float
    /// Percentage of pixels (0...100) with luminance strictly below the shadow threshold (< 0.02).
    public let shadowClipPct: Float
    /// Average perceptual luminance across the frame (0...1).
    public let meanLuma: Float
    /// Normalized luminance histogram bins (values sum to ~1.0 when non-empty).
    public let lumaBins: [Float]
    /// Number of downsampled pixels evaluated.
    public let sampledPixelCount: Int

    public static let empty = HistogramStats(
        highlightClipPct: 0,
        shadowClipPct: 0,
        meanLuma: 0,
        lumaBins: [],
        sampledPixelCount: 0
    )

    public init(
        highlightClipPct: Float,
        shadowClipPct: Float,
        meanLuma: Float,
        lumaBins: [Float] = [],
        sampledPixelCount: Int = 0
    ) {
        self.highlightClipPct = highlightClipPct
        self.shadowClipPct = shadowClipPct
        self.meanLuma = meanLuma
        self.lumaBins = lumaBins
        self.sampledPixelCount = sampledPixelCount
    }
}

/// Fast GPU-downsampled luminance & clipping analyzer designed for 5fps viewfinder telemetry.
///
/// Downscales input frames to at most `maxDimension` (default 128px) on the GPU via Core Image,
/// then computes D65 Display P3 luminance, clipping ratios, mean luminance, and histogram bins
/// using Accelerate (`vDSP`).
public final class HistogramAnalyzer: @unchecked Sendable {
    public static let defaultMaxDimension: Int = 128
    public static let defaultHighlightThreshold: Float = 0.98
    public static let defaultShadowThreshold: Float = 0.02
    public static let defaultBinCount: Int = 64

    public let maxDimension: Int
    public let highlightThreshold: Float
    public let shadowThreshold: Float
    public let binCount: Int

    private let ciContext: CIContext
    private let outputColorSpace: CGColorSpace

    public init(
        ciContext: CIContext? = nil,
        maxDimension: Int = HistogramAnalyzer.defaultMaxDimension,
        highlightThreshold: Float = HistogramAnalyzer.defaultHighlightThreshold,
        shadowThreshold: Float = HistogramAnalyzer.defaultShadowThreshold,
        binCount: Int = HistogramAnalyzer.defaultBinCount
    ) {
        self.maxDimension = max(16, min(maxDimension, 512))
        self.highlightThreshold = highlightThreshold
        self.shadowThreshold = shadowThreshold
        self.binCount = max(8, min(binCount, 256))
        self.outputColorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

        if let provided = ciContext {
            self.ciContext = provided
        } else {
            let workingSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) ?? self.outputColorSpace
            let options: [CIContextOption: Any] = [
                .workingColorSpace: workingSpace,
                .outputColorSpace: self.outputColorSpace,
                .cacheIntermediates: false,
            ]
            if let device = MTLCreateSystemDefaultDevice() {
                self.ciContext = CIContext(mtlDevice: device, options: options)
            } else {
                self.ciContext = CIContext(options: options)
            }
        }
    }

    /// Analyze a `CVPixelBuffer` directly with zero-copy Core Image wrapping.
    public func analyze(pixelBuffer: CVPixelBuffer) -> HistogramStats {
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        return analyze(ciImage: image)
    }

    /// Analyze a `CGImage`.
    public func analyze(cgImage: CGImage) -> HistogramStats {
        let image = CIImage(cgImage: cgImage)
        return analyze(ciImage: image)
    }

    /// Analyze a `CIImage` by GPU-downsampling to `<= maxDimension` on its longest edge.
    public func analyze(ciImage: CIImage) -> HistogramStats {
        let extent: CGRect
        let workingImage: CIImage

        if ciImage.extent.isEmpty {
            return .empty
        } else if ciImage.extent.isInfinite {
            let fallback = CGRect(x: 0, y: 0, width: maxDimension, height: maxDimension)
            workingImage = ciImage.cropped(to: fallback)
            extent = fallback
        } else {
            workingImage = ciImage
            extent = ciImage.extent
        }

        let srcWidth = extent.width
        let srcHeight = extent.height
        guard srcWidth > 0, srcHeight > 0 else {
            return .empty
        }

        let longestEdge = max(srcWidth, srcHeight)
        let scale = min(1.0, CGFloat(maxDimension) / longestEdge)
        let targetWidth = max(1, Int((srcWidth * scale).rounded()))
        let targetHeight = max(1, Int((srcHeight * scale).rounded()))

        let scaleX = CGFloat(targetWidth) / srcWidth
        let scaleY = CGFloat(targetHeight) / srcHeight

        // Translate origin to (0, 0) and apply linear GPU downsample (avoids Lanczos overshoot ringing).
        let normalized = workingImage
            .transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

        let pixelCount = targetWidth * targetHeight
        var rgbaBuffer = [Float](repeating: 0, count: pixelCount * 4)
        let bytesPerRow = targetWidth * 4 * MemoryLayout<Float>.stride
        let renderBounds = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)

        rgbaBuffer.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            ciContext.render(
                normalized,
                toBitmap: baseAddress,
                rowBytes: bytesPerRow,
                bounds: renderBounds,
                format: .RGBAf,
                colorSpace: outputColorSpace
            )
        }

        return computeStats(fromRGBAFloat: rgbaBuffer, pixelCount: pixelCount)
    }

    /// Vectorized luminance and clipping calculation over an interleaved `RGBAf` pixel array.
    private func computeStats(fromRGBAFloat rgba: [Float], pixelCount: Int) -> HistogramStats {
        guard pixelCount > 0, rgba.count >= pixelCount * 4 else {
            return .empty
        }

        var lumas = [Float](repeating: 0, count: pixelCount)

        // Display P3 D65 luminance weights (sum = 1.0)
        var weightR: Float = 0.22897456
        var weightG: Float = 0.69173852
        var weightB: Float = 0.07928691

        rgba.withUnsafeBufferPointer { srcBuf in
            lumas.withUnsafeMutableBufferPointer { dstBuf in
                guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                let count = vDSP_Length(pixelCount)
                vDSP_vsmul(src, 4, &weightR, dst, 1, count)
                vDSP_vsma(src.advanced(by: 1), 4, &weightG, dst, 1, dst, 1, count)
                vDSP_vsma(src.advanced(by: 2), 4, &weightB, dst, 1, dst, 1, count)
            }
        }

        var highlightCount = 0
        var shadowCount = 0
        var binCounts = [Int](repeating: 0, count: binCount)
        let maxBinIndex = binCount - 1
        let binScale = Float(binCount)

        for i in 0..<pixelCount {
            let rawLuma = lumas[i]
            if rawLuma > highlightThreshold {
                highlightCount += 1
            }
            if rawLuma < shadowThreshold {
                shadowCount += 1
            }

            let clamped = min(max(rawLuma, 0.0), 1.0)
            lumas[i] = clamped

            let binIdx = min(maxBinIndex, max(0, Int(clamped * binScale)))
            binCounts[binIdx] += 1
        }

        var meanLuma: Float = 0
        vDSP_meanv(lumas, 1, &meanLuma, vDSP_Length(pixelCount))
        meanLuma = min(max(meanLuma, 0.0), 1.0)

        let totalFloat = Float(pixelCount)
        let highlightClipPct = (Float(highlightCount) / totalFloat) * 100.0
        let shadowClipPct = (Float(shadowCount) / totalFloat) * 100.0
        let normalizedBins = binCounts.map { Float($0) / totalFloat }

        return HistogramStats(
            highlightClipPct: highlightClipPct,
            shadowClipPct: shadowClipPct,
            meanLuma: meanLuma,
            lumaBins: normalizedBins,
            sampledPixelCount: pixelCount
        )
    }
}
