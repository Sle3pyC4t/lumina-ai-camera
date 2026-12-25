import CoreGraphics
@preconcurrency import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo
import Foundation
import Vision

/// Container of aligned, feathered semantic matte masks (white = selected region, black = excluded).
public struct SemanticMasks: @unchecked Sendable {
    public var subjectMask: CIImage?
    public var backgroundMask: CIImage?
    public var skyMask: CIImage?
    public var skinMask: CIImage?
    public var hairMask: CIImage?

    public init(
        subjectMask: CIImage? = nil,
        backgroundMask: CIImage? = nil,
        skyMask: CIImage? = nil,
        skinMask: CIImage? = nil,
        hairMask: CIImage? = nil
    ) {
        self.subjectMask = subjectMask
        self.backgroundMask = backgroundMask
        self.skyMask = skyMask
        self.skinMask = skinMask
        self.hairMask = hairMask
    }

    public var isEmpty: Bool {
        subjectMask == nil &&
        backgroundMask == nil &&
        skyMask == nil &&
        skinMask == nil &&
        hairMask == nil
    }
}

/// Strategy used by `VisionMaskEngine` to segment the primary subject offline.
public enum MaskExtractionMode: Sendable {
    /// Try `VNGenerateForegroundInstanceMaskRequest` first, then fall back to `VNGeneratePersonSegmentationRequest`.
    case automatic
    /// Use `VNGenerateForegroundInstanceMaskRequest` only (subjects, objects, pets, people).
    case foregroundInstance
    /// Use `VNGeneratePersonSegmentationRequest` only (portraits).
    case personSegmentation
}

/// Offline Vision-based local semantic mask generator returning feathered `CIImage` masks
/// aligned to the source image coordinate space.
public final class VisionMaskEngine: Sendable {
    public init(ciContext: CIContext? = nil) {
        // Vision requests run directly via VNImageRequestHandler without requiring a Metal CIContext.
        _ = ciContext
    }

    // MARK: - Mask Extraction

    /// Extract a feathered subject mask aligned to `ciImage.extent`.
    public func extractSubjectMask(
        from ciImage: CIImage,
        mode: MaskExtractionMode = .automatic,
        featherRadius: Double = 3.0
    ) -> CIImage? {
        let extent = ciImage.extent
        guard !extent.isEmpty, !extent.isInfinite else {
            return nil
        }

        let handler = VNImageRequestHandler(ciImage: ciImage, options: [:])
        return runExtraction(handler: handler, targetExtent: extent, mode: mode, featherRadius: featherRadius)
    }

    /// Extract a feathered subject mask from a `CVPixelBuffer`.
    public func extractSubjectMask(
        from pixelBuffer: CVPixelBuffer,
        targetExtent: CGRect? = nil,
        mode: MaskExtractionMode = .automatic,
        featherRadius: Double = 3.0
    ) -> CIImage? {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0 else { return nil }

        let extent = targetExtent ?? CGRect(x: 0, y: 0, width: width, height: height)
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:])
        return runExtraction(handler: handler, targetExtent: extent, mode: mode, featherRadius: featherRadius)
    }

    /// Extract a feathered subject mask from a `CGImage`.
    public func extractSubjectMask(
        from cgImage: CGImage,
        targetExtent: CGRect? = nil,
        mode: MaskExtractionMode = .automatic,
        featherRadius: Double = 3.0
    ) -> CIImage? {
        guard cgImage.width > 0, cgImage.height > 0 else { return nil }
        let extent = targetExtent ?? CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        return runExtraction(handler: handler, targetExtent: extent, mode: mode, featherRadius: featherRadius)
    }

    /// Extract a `SemanticMasks` bundle (subject + inverted background mask) synchronously.
    public func extractMasks(
        from ciImage: CIImage,
        mode: MaskExtractionMode = .automatic,
        featherRadius: Double = 3.0
    ) -> SemanticMasks {
        guard let subject = extractSubjectMask(from: ciImage, mode: mode, featherRadius: featherRadius) else {
            return SemanticMasks()
        }
        let background = Self.invertMask(subject, extent: ciImage.extent)
        return SemanticMasks(subjectMask: subject, backgroundMask: background)
    }

    /// Extract a `SemanticMasks` bundle asynchronously off the caller's actor.
    public func extractMasksAsync(
        from ciImage: CIImage,
        mode: MaskExtractionMode = .automatic,
        featherRadius: Double = 3.0
    ) async -> SemanticMasks {
        await Task.detached(priority: .userInitiated) { [self] in
            self.extractMasks(from: ciImage, mode: mode, featherRadius: featherRadius)
        }.value
    }

    // MARK: - Mask Post-Processing Helpers

    /// Aligns a raw mask image to `targetExtent` and applies edge-safe Gaussian feathering.
    public static func featherMask(
        _ mask: CIImage,
        toExtent targetExtent: CGRect,
        radius: Double = 3.0
    ) -> CIImage {
        guard !mask.extent.isEmpty, !targetExtent.isEmpty else {
            return mask
        }

        let scaleX = targetExtent.width / max(mask.extent.width, 1e-6)
        let scaleY = targetExtent.height / max(mask.extent.height, 1e-6)

        var aligned = mask
            .transformed(by: CGAffineTransform(translationX: -mask.extent.origin.x, y: -mask.extent.origin.y))
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            .transformed(by: CGAffineTransform(translationX: targetExtent.origin.x, y: targetExtent.origin.y))

        if radius > 0.05 {
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = aligned.clampedToExtent()
            blur.radius = Float(radius)
            if let blurred = blur.outputImage {
                aligned = blurred.cropped(to: targetExtent)
            }
        } else {
            aligned = aligned.cropped(to: targetExtent)
        }

        return aligned
    }

    /// Produces the logical inverse of a normalized `[0, 1]` grayscale mask.
    public static func invertMask(_ mask: CIImage, extent: CGRect? = nil) -> CIImage {
        let target = extent ?? mask.extent
        let invert = CIFilter.colorInvert()
        invert.inputImage = mask
        return (invert.outputImage ?? mask).cropped(to: target)
    }

    // MARK: - Vision Internals

    private func runExtraction(
        handler: VNImageRequestHandler,
        targetExtent: CGRect,
        mode: MaskExtractionMode,
        featherRadius: Double
    ) -> CIImage? {
        switch mode {
        case .foregroundInstance:
            if let raw = extractForegroundInstanceMask(handler: handler) {
                return Self.featherMask(raw, toExtent: targetExtent, radius: featherRadius)
            }
            return nil

        case .personSegmentation:
            if let raw = extractPersonSegmentationMask(handler: handler) {
                return Self.featherMask(raw, toExtent: targetExtent, radius: featherRadius)
            }
            return nil

        case .automatic:
            if let raw = extractForegroundInstanceMask(handler: handler) {
                return Self.featherMask(raw, toExtent: targetExtent, radius: featherRadius)
            }
            if let raw = extractPersonSegmentationMask(handler: handler) {
                return Self.featherMask(raw, toExtent: targetExtent, radius: featherRadius)
            }
            return nil
        }
    }

    private func extractForegroundInstanceMask(handler: VNImageRequestHandler) -> CIImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        do {
            try handler.perform([request])
            guard let observation = request.results?.first, !observation.allInstances.isEmpty else {
                return nil
            }
            let maskBuffer = try observation.generateScaledMaskForImage(
                forInstances: observation.allInstances,
                from: handler
            )
            return CIImage(cvPixelBuffer: maskBuffer)
        } catch {
            return nil
        }
    }

    private func extractPersonSegmentationMask(handler: VNImageRequestHandler) -> CIImage? {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        do {
            try handler.perform([request])
            guard let observation = request.results?.first else {
                return nil
            }
            return CIImage(cvPixelBuffer: observation.pixelBuffer)
        } catch {
            return nil
        }
    }
}

// MARK: - Viewfinder HUD GuideBox Smoother

/// Temporal Exponential Moving Average (EMA) smoother with spatial hysteresis deadzone
/// and visibility/loss cooldown state machine to eliminate jittery viewfinder guide boxes.
public struct GuideBoxSmoother: Sendable {
    public struct Configuration: Equatable, Sendable {
        /// EMA blending factor in `(0, 1]`. Lower values produce smoother damping; `1.0` tracks immediately.
        public var alpha: Double
        /// Maximum normalized coordinate delta treated as sensor/model jitter and ignored while locked.
        public var jitterDeadzone: Double
        /// Normalized delta above which the box snaps directly (e.g., user panned to a new subject).
        public var snapThreshold: Double
        /// Consecutive valid detections needed to transition from `.hidden` to `.visible`.
        public var acquireFrameCount: Int
        /// Duration (seconds) to keep displaying the last box after detection drops before hiding.
        public var lossCooldownSeconds: TimeInterval
        /// Minimum duration (seconds) to stay hidden after disappearing before re-acquiring (prevents blinking).
        public var reappearCooldownSeconds: TimeInterval

        public init(
            alpha: Double = 0.28,
            jitterDeadzone: Double = 0.012,
            snapThreshold: Double = 0.35,
            acquireFrameCount: Int = 1,
            lossCooldownSeconds: TimeInterval = 0.75,
            reappearCooldownSeconds: TimeInterval = 0.25
        ) {
            self.alpha = min(max(alpha, 0.01), 1.0)
            self.jitterDeadzone = max(0.0, jitterDeadzone)
            self.snapThreshold = max(self.jitterDeadzone, snapThreshold)
            self.acquireFrameCount = max(1, acquireFrameCount)
            self.lossCooldownSeconds = max(0.0, lossCooldownSeconds)
            self.reappearCooldownSeconds = max(0.0, reappearCooldownSeconds)
        }
    }

    public enum State: Equatable, Sendable {
        case hidden
        case acquiring(frames: Int)
        case visible
        case holding(lostAt: TimeInterval)
    }

    public let configuration: Configuration
    public private(set) var state: State = .hidden
    public private(set) var currentBox: CGRect?
    private var lastHiddenTimestamp: TimeInterval?

    public var isVisible: Bool {
        switch state {
        case .visible, .holding:
            return currentBox != nil
        case .hidden, .acquiring:
            return false
        }
    }

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// Feed a new normalized target rect (`0...1` coordinates) or `nil` when no guide box is present.
    /// Returns the smoothed display rect if visible, or `nil` if hidden.
    @discardableResult
    public mutating func update(
        target: CGRect?,
        timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> CGRect? {
        if let rawTarget = target, rawTarget.width > 0.001, rawTarget.height > 0.001 {
            let clamped = Self.clampNormalized(rawTarget)
            return handleDetection(clamped, at: timestamp)
        } else {
            return handleLoss(at: timestamp)
        }
    }

    /// Convenience overload accepting `GuideBox` (`NormalizedRect`) directly from `DirectorDecision`.
    @discardableResult
    public mutating func update(
        guideBox: GuideBox?,
        timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> GuideBox? {
        let smoothed = update(target: guideBox?.cgRect, timestamp: timestamp)
        return smoothed.map { rect in
            GuideBox(
                x: Double(rect.origin.x),
                y: Double(rect.origin.y),
                w: Double(rect.size.width),
                h: Double(rect.size.height)
            )
        }
    }

    /// Reset smoother to initial hidden state.
    public mutating func reset() {
        state = .hidden
        currentBox = nil
        lastHiddenTimestamp = nil
    }

    // MARK: - State Transitions

    private mutating func handleDetection(_ target: CGRect, at timestamp: TimeInterval) -> CGRect? {
        switch state {
        case .hidden:
            if let hiddenAt = lastHiddenTimestamp,
               (timestamp - hiddenAt) < configuration.reappearCooldownSeconds {
                return nil
            }
            if configuration.acquireFrameCount <= 1 {
                currentBox = target
                state = .visible
                return currentBox
            } else {
                currentBox = target
                state = .acquiring(frames: 1)
                return nil
            }

        case .acquiring(let count):
            let nextCount = count + 1
            if let existing = currentBox {
                currentBox = Self.emaBlend(current: existing, target: target, alpha: configuration.alpha)
            } else {
                currentBox = target
            }
            if nextCount >= configuration.acquireFrameCount {
                state = .visible
                return currentBox
            } else {
                state = .acquiring(frames: nextCount)
                return nil
            }

        case .visible, .holding:
            state = .visible
            guard let existing = currentBox else {
                currentBox = target
                return currentBox
            }

            let delta = Self.maxDelta(existing, target)
            if delta < configuration.jitterDeadzone {
                // Spatial hysteresis: absorb micro-jitter without moving HUD box.
                return existing
            } else if delta >= configuration.snapThreshold {
                // Large scene change: snap immediately rather than lagging across the screen.
                currentBox = target
                return target
            } else {
                let smoothed = Self.emaBlend(current: existing, target: target, alpha: configuration.alpha)
                currentBox = smoothed
                return smoothed
            }
        }
    }

    private mutating func handleLoss(at timestamp: TimeInterval) -> CGRect? {
        switch state {
        case .hidden:
            currentBox = nil
            return nil

        case .acquiring:
            state = .hidden
            currentBox = nil
            return nil

        case .visible:
            if configuration.lossCooldownSeconds <= 0 {
                state = .hidden
                currentBox = nil
                lastHiddenTimestamp = timestamp
                return nil
            } else {
                state = .holding(lostAt: timestamp)
                return currentBox
            }

        case .holding(let lostAt):
            if (timestamp - lostAt) >= configuration.lossCooldownSeconds {
                state = .hidden
                currentBox = nil
                lastHiddenTimestamp = timestamp
                return nil
            } else {
                return currentBox
            }
        }
    }

    private static func emaBlend(current: CGRect, target: CGRect, alpha: Double) -> CGRect {
        let oneMinus = 1.0 - alpha
        let x = current.origin.x * oneMinus + target.origin.x * alpha
        let y = current.origin.y * oneMinus + target.origin.y * alpha
        let w = current.size.width * oneMinus + target.size.width * alpha
        let h = current.size.height * oneMinus + target.size.height * alpha
        return clampNormalized(CGRect(x: x, y: y, width: w, height: h))
    }

    private static func maxDelta(_ a: CGRect, _ b: CGRect) -> Double {
        let dx = abs(Double(a.origin.x - b.origin.x))
        let dy = abs(Double(a.origin.y - b.origin.y))
        let dw = abs(Double(a.size.width - b.size.width))
        let dh = abs(Double(a.size.height - b.size.height))
        return max(max(dx, dy), max(dw, dh))
    }

    private static func clampNormalized(_ rect: CGRect) -> CGRect {
        let w = min(max(rect.size.width, 0.0), 1.0)
        let h = min(max(rect.size.height, 0.0), 1.0)
        let x = min(max(rect.origin.x, 0.0), 1.0 - w)
        let y = min(max(rect.origin.y, 0.0), 1.0 - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }
}
