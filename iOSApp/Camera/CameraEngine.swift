@preconcurrency import AVFoundation
import Combine
import CoreGraphics
@preconcurrency import CoreImage
import CoreImage.CIFilterBuiltins
@preconcurrency import CoreMedia
@preconcurrency import CoreVideo
import Foundation
import ImageIO
import LuminaCore
#if canImport(UIKit)
@preconcurrency import UIKit
#endif

// MARK: - Supporting Types

/// Camera permission status mirrored cleanly for SwiftUI presentation.
public enum CameraAuthorizationStatus: String, Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
    case restricted

    init(avStatus: AVAuthorizationStatus) {
        switch avStatus {
        case .notDetermined: self = .notDetermined
        case .authorized: self = .authorized
        case .denied: self = .denied
        case .restricted: self = .restricted
        @unknown default: self = .denied
        }
    }
}

/// Capture encoding format selectable from Pro mode / Settings.
public enum CapturePhotoFormat: String, CaseIterable, Identifiable, Equatable, Sendable {
    case heif
    case raw
    case proRAW

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .heif: return "HEIF"
        case .raw: return "RAW"
        case .proRAW: return "ProRAW"
        }
    }
}

/// Flash control mode exposed on the viewfinder top bar (supports rear LED flash and front Retina screen flash).
public enum CameraFlashMode: String, CaseIterable, Identifiable, Equatable, Sendable {
    case auto
    case on
    case off

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自动"
        case .on: return "开启"
        case .off: return "关闭"
        }
    }

    public var avFlashMode: AVCaptureDevice.FlashMode {
        switch self {
        case .auto: return .auto
        case .on: return .on
        case .off: return .off
        }
    }
}

/// Live viewfinder and export framing aspect ratio (`4:3` native sensor, `16:9` widescreen, `1:1` square).
public enum CaptureAspectRatio: String, CaseIterable, Identifiable, Equatable, Sendable {
    case ratio4x3 = "4:3"
    case ratio16x9 = "16:9"
    case ratio1x1 = "1:1"

    public var id: String { rawValue }

    /// Canonical `LuminaCore.AspectRatioPreset` associated with this capture framing mode.
    public var aspectRatioPreset: AspectRatioPreset {
        switch self {
        case .ratio4x3: return .original
        case .ratio16x9: return .ratio16x9
        case .ratio1x1: return .ratio1x1
        }
    }

    /// Orientation-aware export `AspectRatioPreset` so portrait `16:9` shots crop vertically (`9:16`)
    /// and landscape `16:9` shots crop horizontally (`16:9`), matching WYSIWYG viewfinder framing.
    public func exportAspectRatioPreset(for orientation: CameraInterfaceOrientation) -> AspectRatioPreset {
        switch self {
        case .ratio4x3:
            return .original
        case .ratio1x1:
            return .ratio1x1
        case .ratio16x9:
            return (orientation == .portrait) ? .ratio9x16 : .ratio16x9
        }
    }

    /// Maps a `LuminaCore.AspectRatioPreset` (e.g. from `HiddenFrameSuggestion`) to the closest live
    /// viewfinder capture aspect ratio.
    public static func from(preset: AspectRatioPreset) -> CaptureAspectRatio {
        switch preset {
        case .ratio16x9, .ratio9x16, .ratio239x100:
            return .ratio16x9
        case .ratio1x1:
            return .ratio1x1
        case .original, .ratio4x3, .ratio3x4, .ratio3x2, .ratio4x5:
            return .ratio4x3
        }
    }
}

/// Individual Autopilot telemetry fields that pulse briefly in warm Leica amber when AI updates them.
public enum TelemetryHighlightField: String, Hashable, CaseIterable, Sendable {
    case zoom
    case aperture
    case shutter
    case iso
    case kelvin
    case evBias
}

/// Thermal degradation tier driven automatically by `ProcessInfo.thermalState`.
public enum ThermalDegradationLevel: Int, Comparable, Equatable, Sendable {
    /// `.nominal` / `.fair` — full 60fps grading, 5fps analysis, live bokeh, auto-patrol enabled.
    case none = 0
    /// `.serious` — pauses auto-patrol and live preview virtual bokeh (export retains full quality).
    case moderate = 1
    /// `.critical` — suspends preview grading & analysis (pure hardware passthrough) to protect capture stability.
    case severe = 2

    public static func < (lhs: ThermalDegradationLevel, rhs: ThermalDegradationLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    init(thermalState: ProcessInfo.ThermalState) {
        switch thermalState {
        case .nominal, .fair:
            self = .none
        case .serious:
            self = .moderate
        case .critical:
            self = .severe
        @unknown default:
            self = .moderate
        }
    }
}

/// Errors emitted by `CameraEngine` capture and session operations.
public enum CameraEngineError: Error, LocalizedError, Sendable {
    case unauthorized
    case noCameraAvailable
    case sessionNotRunning
    case captureInProgress
    case photoCaptureFailed(String)
    case previewFrameUnavailable
    case configurationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized:
            return "未获得相机使用权限，请在系统设置中开启。"
        case .noCameraAvailable:
            return "当前设备未检测到可用摄像头。"
        case .sessionNotRunning:
            return "相机预览尚未启动，请稍候重试。"
        case .captureInProgress:
            return "正在拍摄中，请稍候。"
        case .photoCaptureFailed(let reason):
            return "拍照失败：\(reason)"
        case .previewFrameUnavailable:
            return "尚未收到实时预览画面，请稍候重试。"
        case .configurationFailed(let reason):
            return "相机配置失败：\(reason)"
        }
    }
}

/// Complete captured still frame carrying original bytes (ProRAW / Bayer RAW / HEIF),
/// upright preview `CGImage`, EXIF orientation, depth map, semantic mattes, and exact optical telemetry.
public struct CapturedPhoto: Identifiable, @unchecked Sendable {
    public let id: UUID
    public let capturedAt: Date
    public let imageData: Data
    public let isRAW: Bool
    public let isProRAW: Bool
    /// Upright EXIF-oriented preview `CGImage` ready for immediate SwiftUI `UIImage(cgImage:)` display.
    public let previewCGImage: CGImage?
    /// Original EXIF orientation value (`1...8`) extracted from capture metadata.
    public let exifOrientation: Int32
    public let depthDataImage: CIImage?
    public let semanticMasks: SemanticMasks?
    public let telemetry: CameraTelemetry
    public let capabilities: CameraCapabilityProfile
    public let appliedRecipe: ColorRecipe
    public let virtualApertureBlurRadius: Double

    public init(
        id: UUID = UUID(),
        capturedAt: Date = Date(),
        imageData: Data,
        isRAW: Bool,
        isProRAW: Bool,
        previewCGImage: CGImage?,
        exifOrientation: Int32 = 1,
        depthDataImage: CIImage?,
        semanticMasks: SemanticMasks?,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        appliedRecipe: ColorRecipe,
        virtualApertureBlurRadius: Double
    ) {
        self.id = id
        self.capturedAt = capturedAt
        self.imageData = imageData
        self.isRAW = isRAW
        self.isProRAW = isProRAW
        self.previewCGImage = previewCGImage
        self.exifOrientation = exifOrientation
        self.depthDataImage = depthDataImage
        self.semanticMasks = semanticMasks
        self.telemetry = telemetry
        self.capabilities = capabilities
        self.appliedRecipe = appliedRecipe
        self.virtualApertureBlurRadius = virtualApertureBlurRadius
    }
}

// MARK: - Thread-Safe Latest Frame Buffer

private struct SendablePixelBufferBox: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
}

private final class LatestFrameStore: @unchecked Sendable {
    private let lock = NSLock()
    private var pixelBuffer: CVPixelBuffer?

    func store(_ buffer: CVPixelBuffer) {
        lock.lock()
        pixelBuffer = buffer
        lock.unlock()
    }

    func snapshot() -> CVPixelBuffer? {
        lock.lock()
        defer { lock.unlock() }
        return pixelBuffer
    }
}

// MARK: - Photo Capture Delegate Adapter

private final class PhotoCaptureDelegateAdapter: NSObject, AVCapturePhotoCaptureDelegate {
    let uniqueID: Int64
    private let requestedRAW: Bool
    private let requestedProRAW: Bool
    private let gradingEngine: GradingEngine
    private let telemetrySnapshot: CameraTelemetry
    private let capabilitySnapshot: CameraCapabilityProfile
    private let recipeSnapshot: ColorRecipe
    private let virtualBlurSnapshot: Double
    private let onComplete: (Int64, Result<CapturedPhoto, Error>) -> Void

    private var capturedData: Data?
    private var capturedIsRAW: Bool = false
    private var previewCGImage: CGImage?
    private var exifOrientation: Int32 = 1
    private var depthImage: CIImage?
    private var semanticMasks: SemanticMasks?
    private var captureError: Error?
    private var didFinish = false

    init(
        uniqueID: Int64,
        requestedRAW: Bool,
        requestedProRAW: Bool,
        gradingEngine: GradingEngine,
        telemetrySnapshot: CameraTelemetry,
        capabilitySnapshot: CameraCapabilityProfile,
        recipeSnapshot: ColorRecipe,
        virtualBlurSnapshot: Double,
        onComplete: @escaping (Int64, Result<CapturedPhoto, Error>) -> Void
    ) {
        self.uniqueID = uniqueID
        self.requestedRAW = requestedRAW
        self.requestedProRAW = requestedProRAW
        self.gradingEngine = gradingEngine
        self.telemetrySnapshot = telemetrySnapshot
        self.capabilitySnapshot = capabilitySnapshot
        self.recipeSnapshot = recipeSnapshot
        self.virtualBlurSnapshot = virtualBlurSnapshot
        self.onComplete = onComplete
        super.init()
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        if let error = error {
            captureError = error
            return
        }

        let orientation = Self.extractExifOrientation(from: photo)
        exifOrientation = orientation

        if let data = photo.fileDataRepresentation() {
            if photo.isRawPhoto || capturedData == nil {
                capturedData = data
                capturedIsRAW = photo.isRawPhoto || requestedRAW
            }
        }

        if previewCGImage == nil {
            let rawPreview: CGImage? = photo.previewCGImageRepresentation() ?? photo.cgImageRepresentation()
            if let rawCG = rawPreview {
                // Bake EXIF orientation into the lightweight preview CGImage (P1-4 fix)
                // so viewfinder gallery thumbnails & BurstPickerView always display upright!
                previewCGImage = Self.makeUprightPreviewCGImage(
                    from: rawCG,
                    exifOrientation: orientation,
                    gradingEngine: gradingEngine
                ) ?? rawCG
            } else if let data = capturedData {
                // Fallback for formats where AVCapturePhoto omits previewCGImageRepresentation (e.g. RAW).
                previewCGImage = Self.makeUprightThumbnailFromData(data, maxPixelSize: 1024)
            }
        }

        if let depthData = photo.depthData {
            depthImage = Self.extractNormalizedBlurDepthMap(
                from: depthData,
                exifOrientation: orientation
            )
        }

        let extractedMasks = Self.extractSemanticMasks(
            from: photo,
            exifOrientation: orientation
        )
        if !extractedMasks.isEmpty {
            semanticMasks = extractedMasks
        }
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: Error?
    ) {
        guard !didFinish else { return }
        didFinish = true

        if let error = error ?? captureError {
            onComplete(uniqueID, .failure(CameraEngineError.photoCaptureFailed(error.localizedDescription)))
            return
        }

        guard let imageData = capturedData, !imageData.isEmpty else {
            onComplete(uniqueID, .failure(CameraEngineError.photoCaptureFailed("Empty photo data representation.")))
            return
        }

        let result = CapturedPhoto(
            imageData: imageData,
            isRAW: capturedIsRAW,
            isProRAW: capturedIsRAW && requestedProRAW,
            previewCGImage: previewCGImage,
            exifOrientation: exifOrientation,
            depthDataImage: depthImage,
            semanticMasks: semanticMasks,
            telemetry: telemetrySnapshot,
            capabilities: capabilitySnapshot,
            appliedRecipe: recipeSnapshot,
            virtualApertureBlurRadius: virtualBlurSnapshot
        )
        onComplete(uniqueID, .success(result))
    }

    private static func extractExifOrientation(from photo: AVCapturePhoto) -> Int32 {
        if let number = photo.metadata[kCGImagePropertyOrientation as String] as? NSNumber {
            return number.int32Value
        }
        if let rawInt = photo.metadata[kCGImagePropertyOrientation as String] as? Int {
            return Int32(rawInt)
        }
        return 1
    }

    private static func makeUprightPreviewCGImage(
        from rawCG: CGImage,
        exifOrientation: Int32,
        gradingEngine: GradingEngine
    ) -> CGImage? {
        guard exifOrientation >= 2 && exifOrientation <= 8 else {
            return rawCG
        }
        return autoreleasepool {
            let oriented = orientAuxiliaryImage(CIImage(cgImage: rawCG), exifOrientation: exifOrientation)
            return try? gradingEngine.createCGImage(from: oriented)
        }
    }

    private static func makeUprightThumbnailFromData(_ data: Data, maxPixelSize: Int) -> CGImage? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func orientAuxiliaryImage(_ image: CIImage, exifOrientation: Int32) -> CIImage {
        let oriented = (exifOrientation >= 1 && exifOrientation <= 8)
            ? image.oriented(forExifOrientation: exifOrientation)
            : image
        guard !oriented.extent.isEmpty, oriented.extent.origin != .zero else {
            return oriented
        }
        return oriented.transformed(
            by: CGAffineTransform(translationX: -oriented.extent.origin.x, y: -oriented.extent.origin.y)
        )
    }

    /// Converts `AVDepthData` (disparity in diopters = 1/meters) into an upright, EXIF-oriented,
    /// normalized `[0, 1]` blur weight map where near foreground = `0.0` (sharp) and far background = `1.0` (blur).
    private static func extractNormalizedBlurDepthMap(
        from depthData: AVDepthData,
        exifOrientation: Int32
    ) -> CIImage? {
        let converted = depthData.converting(toDepthDataType: kCVPixelFormatType_DisparityFloat32)
        let srcBuffer = converted.depthDataMap
        let width = CVPixelBufferGetWidth(srcBuffer)
        let height = CVPixelBufferGetHeight(srcBuffer)
        guard width > 0, height > 0 else { return nil }

        CVPixelBufferLockBaseAddress(srcBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(srcBuffer, .readOnly) }
        guard let srcBase = CVPixelBufferGetBaseAddress(srcBuffer) else { return nil }
        let srcBytesPerRow = CVPixelBufferGetBytesPerRow(srcBuffer)

        var minDisparity = Float.greatestFiniteMagnitude
        var maxDisparity = -Float.greatestFiniteMagnitude
        var finiteCount = 0

        for y in 0..<height {
            let row = srcBase.advanced(by: y * srcBytesPerRow).assumingMemoryBound(to: Float32.self)
            for x in 0..<width {
                let value = row[x]
                if value.isFinite {
                    if value < minDisparity { minDisparity = value }
                    if value > maxDisparity { maxDisparity = value }
                    finiteCount += 1
                }
            }
        }

        let range = maxDisparity - minDisparity
        guard finiteCount > 0, range > 1e-4 else { return nil }

        var dstBufferRef: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_OneComponent32Float,
            nil,
            &dstBufferRef
        )
        guard status == kCVReturnSuccess, let dstBuffer = dstBufferRef else { return nil }

        CVPixelBufferLockBaseAddress(dstBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(dstBuffer, []) }
        guard let dstBase = CVPixelBufferGetBaseAddress(dstBuffer) else { return nil }
        let dstBytesPerRow = CVPixelBufferGetBytesPerRow(dstBuffer)

        for y in 0..<height {
            let srcRow = srcBase.advanced(by: y * srcBytesPerRow).assumingMemoryBound(to: Float32.self)
            let dstRow = dstBase.advanced(by: y * dstBytesPerRow).assumingMemoryBound(to: Float32.self)
            for x in 0..<width {
                let value = srcRow[x]
                if value.isFinite {
                    let normalizedDisparity = min(max((value - minDisparity) / range, 0.0), 1.0)
                    dstRow[x] = 1.0 - normalizedDisparity
                } else {
                    dstRow[x] = 0.0
                }
            }
        }

        let rawBlurImage = CIImage(cvPixelBuffer: dstBuffer)
        guard !rawBlurImage.extent.isEmpty else { return nil }
        return orientAuxiliaryImage(rawBlurImage, exifOrientation: exifOrientation)
    }

    /// Extracts upright EXIF-oriented portrait effects matte and semantic segmentation mattes.
    private static func extractSemanticMasks(
        from photo: AVCapturePhoto,
        exifOrientation: Int32
    ) -> SemanticMasks {
        let portraitImage = photo.portraitEffectsMatte.map {
            orientAuxiliaryImage(CIImage(cvPixelBuffer: $0.mattingImage), exifOrientation: exifOrientation)
        }
        let skinImage = photo.semanticSegmentationMatte(for: .skin).map {
            orientAuxiliaryImage(CIImage(cvPixelBuffer: $0.mattingImage), exifOrientation: exifOrientation)
        }
        let hairImage = photo.semanticSegmentationMatte(for: .hair).map {
            orientAuxiliaryImage(CIImage(cvPixelBuffer: $0.mattingImage), exifOrientation: exifOrientation)
        }

        let dynamicSkyType = AVSemanticSegmentationMatte.MatteType(rawValue: "AVSemanticSegmentationMatteTypeSky")
        let skyImage = photo.semanticSegmentationMatte(for: dynamicSkyType).map {
            orientAuxiliaryImage(CIImage(cvPixelBuffer: $0.mattingImage), exifOrientation: exifOrientation)
        }

        var subjectImage: CIImage? = portraitImage
        if subjectImage == nil {
            if let skin = skinImage, let hair = hairImage {
                let maxFilter = CIFilter.maximumCompositing()
                maxFilter.inputImage = skin
                maxFilter.backgroundImage = hair
                subjectImage = maxFilter.outputImage ?? skin
            } else {
                subjectImage = skinImage ?? hairImage
            }
        }

        let backgroundImage = subjectImage.map { VisionMaskEngine.invertMask($0, extent: $0.extent) }

        return SemanticMasks(
            subjectMask: subjectImage,
            backgroundMask: backgroundImage,
            skyMask: skyImage,
            skinMask: skinImage,
            hairMask: hairImage
        )
    }
}

// MARK: - CameraEngine

/// Production `@MainActor` `ObservableObject` camera facade backed by an exclusive serial
/// `camera.session.queue` (`.userInteractive`) for `AVCaptureSession`, a dedicated
/// `camera.video.queue` for 60fps zero-copy Metal preview, and 5fps telemetry/Vision analysis.
///
/// V2 Cinema Autopilot highlights:
/// - Crash-safe `CameraControlManager(sessionQueue:actionQueue:)` sharing `sessionQueue` (P0-1 fix).
/// - Hardware-bounded zoom clamping against `maxAvailableVideoZoomFactor` (P0-2 fix).
/// - Clean overlay/background pause (`pauseForOverlay` / `resumeFromOverlay`) (P0-3 fix).
/// - Silent auto-recovery when ambient light shifts `> 2.5 EV` or after shutter capture (#43).
/// - Live `filterIntensity` (`0...1`) interpolated grading + `recentlyAIAdjustedFields` amber dashboard pulses.
@MainActor
public final class CameraEngine: NSObject, ObservableObject {

    // MARK: - Published Viewfinder & Hardware State

    @Published public private(set) var authorizationStatus: CameraAuthorizationStatus
    @Published public private(set) var isSessionRunning: Bool = false
    @Published public private(set) var isSessionInterrupted: Bool = false
    @Published public private(set) var interruptionMessage: String?
    @Published public private(set) var isCapturingPhoto: Bool = false
    @Published public private(set) var isCapturingBurst: Bool = false
    @Published public private(set) var cameraPosition: AVCaptureDevice.Position = .back
    /// Current physical gravity orientation (`portrait` / `landscapeLeft` / `landscapeRight`) used for
    /// photo capture EXIF fallback, `16:9` export orientation, and upright AI frame rotation.
    /// Deliberately non-`@Published` (UI icons observe `DeviceOrientationModel` instead) and zero-reconfig.
    public private(set) var physicalOrientation: CameraInterfaceOrientation = .portrait
    /// Backwards-compatible alias for `physicalOrientation`.
    public var interfaceOrientation: CameraInterfaceOrientation { physicalOrientation }

    /// Live hardware capability profile probed dynamically from the active camera/lens.
    @Published public private(set) var capabilities: CameraCapabilityProfile = .iPhone16Main
    /// Live optical, exposure, WB, focus, and luminance clipping telemetry (4Hz throttled).
    @Published public private(set) var telemetry: CameraTelemetry = .neutral
    /// Latest 5fps downsampled histogram statistics from `HistogramAnalyzer` (non-`@Published`: zero idle SwiftUI churn).
    public private(set) var histogramStats: HistogramStats = .empty

    /// Active exposure mode driven by user or AI Director.
    @Published public private(set) var activeExposureMode: ExposurePriorityMode = .autoWithBias
    /// True when the user explicitly locked AE/AF via long-press on the viewfinder.
    @Published public private(set) var isAEAFUserLocked: Bool = false
    /// True when AI Autopilot or manual exposure/WB/aperture overrides are currently active.
    @Published public private(set) var isHardwareLockedByAI: Bool = false
    /// Most recently applied solved hardware plan (for diagnostics & HUD).
    @Published public private(set) var lastSolvedPlan: SolvedHardwarePlan?
    /// Telemetry fields adjusted by AI within the last 1.2s (drives warm Leica amber dashboard pulse).
    @Published public private(set) var recentlyAIAdjustedFields: Set<TelemetryHighlightField> = []
    /// Legacy ambient-shift flag (kept for Pro mode diagnostics; Consumer mode auto-recovers silently).
    @Published public private(set) var isAmbientLightChangedWarning: Bool = false
    /// When `true` (default Consumer Autopilot mode), ambient shifts > 2.5 EV and post-shutter state
    /// automatically glide back to continuous AE/AWB without nagging the user.
    @Published public var isSilentAutoRecoveryEnabled: Bool = true

    /// When `true` (default), front-camera saved photos match the mirrored selfie viewfinder preview.
    @Published public var mirrorFrontCameraPhotos: Bool = true {
        didSet {
            guard mirrorFrontCameraPhotos != oldValue else { return }
            syncMirrorFrontCameraPhotosToSessionQueue(mirrorFrontCameraPhotos)
        }
    }
    /// Flash mode for still photo captures (`auto`, `on`, `off`; supports rear LED and front screen flash).
    @Published public private(set) var flashMode: CameraFlashMode = .auto
    /// True when the active camera supports `.on` or `.auto` flash (LED or Retina screen flash).
    @Published public private(set) var isFlashSupported: Bool = true
    /// Live framing aspect ratio (`4:3` native sensor, `16:9` widescreen, `1:1` square).
    @Published public private(set) var captureAspectRatio: CaptureAspectRatio = .ratio4x3

    /// Requested capture photo format (HEIF / Bayer RAW / Apple ProRAW).
    @Published public private(set) var captureFormat: CapturePhotoFormat = .heif
    /// Truthful active capture format supported at the current lens & zoom (P1-8 fix).
    @Published public private(set) var effectiveCaptureFormat: CapturePhotoFormat = .heif
    /// Active base real-time color grading recipe (at 100% strength).
    @Published public private(set) var activeRecipe: ColorRecipe = .identity
    /// Active live filter strength (`0.0 ... 1.0`, default `1.0`).
    @Published public private(set) var filterIntensity: Double = 1.0
    /// Currently selected preset ID synchronized with viewfinder strip & Camera Control.
    @Published public private(set) var activePresetID: UUID?
    /// Virtual depth/mask bokeh radius routed by `ExposureSolver` on fixed-aperture lenses.
    @Published public private(set) var virtualApertureBlurRadius: Double = 0.0

    /// Current thermal state and automatic degradation flags.
    @Published public private(set) var thermalState: ProcessInfo.ThermalState
    @Published public private(set) var thermalDegradationLevel: ThermalDegradationLevel
    @Published public private(set) var shouldPauseAutoPatrol: Bool = false
    @Published public private(set) var isPreviewGradingSuspended: Bool = false

    /// True while Camera Control fullscreen overlay is displayed (viewfinder hides overlapping HUD chrome).
    @Published public private(set) var isCameraControlsFullscreen: Bool = false

    /// Most recently captured photo and multi-shot burst buffer.
    @Published public private(set) var lastCapturedPhoto: CapturedPhoto?
    @Published public private(set) var burstBuffer: [CapturedPhoto] = []
    @Published public private(set) var lastErrorMessage: String?

    // MARK: - Exposed Subsystems

    public let gradingEngine: GradingEngine
    public let previewRenderer: MetalPreviewRenderer
    public let histogramAnalyzer: HistogramAnalyzer
    public let visionMaskEngine: VisionMaskEngine
    public let cameraControlManager: CameraControlManager

    // MARK: - Private Serial Queues & AVFoundation State

    private let sessionQueue = DispatchQueue(
        label: "com.lumina.camera.session.queue",
        qos: .userInteractive
    )
    private let videoQueue = DispatchQueue(
        label: "com.lumina.camera.video.queue",
        qos: .userInteractive
    )
    private let analysisQueue = DispatchQueue(
        label: "com.lumina.camera.analysis.queue",
        qos: .utility
    )

    private nonisolated let session = AVCaptureSession()
    private nonisolated let videoOutput = AVCaptureVideoDataOutput()
    private nonisolated let photoOutput = AVCapturePhotoOutput()

    // Session-queue confined hardware references.
    private nonisolated(unsafe) var activeDevice: AVCaptureDevice?
    private nonisolated(unsafe) var activeVideoInput: AVCaptureDeviceInput?
    private nonisolated(unsafe) var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private nonisolated(unsafe) var isSessionConfigured = false
    private nonisolated(unsafe) var isPausedForOverlay = false
    private nonisolated(unsafe) var cachedPinnedPresets: [UserPresetDTO] = UserPresetDTO.builtInPresets
    private nonisolated(unsafe) var cachedSelectedPresetID: UUID? = UserPresetDTO.originalPresetID
    private nonisolated(unsafe) var cachedCaptureFormat: CapturePhotoFormat = .heif
    private nonisolated(unsafe) var cachedRecipe: ColorRecipe = .identity
    private nonisolated(unsafe) var cachedVirtualBlurRadius: Double = 0.0
    private nonisolated(unsafe) var cachedCameraPosition: AVCaptureDevice.Position = .back
    private nonisolated(unsafe) var cachedAEAFUserLocked: Bool = false
    private nonisolated(unsafe) var cachedMirrorFrontPhotos: Bool = true
    private nonisolated(unsafe) var cachedFlashMode: CameraFlashMode = .auto
    private nonisolated(unsafe) var cachedCaptureAspectRatio: CaptureAspectRatio = .ratio4x3
    private nonisolated(unsafe) var inFlightPhotoCaptures: [Int64: PhotoCaptureDelegateAdapter] = [:]
    private nonisolated(unsafe) var kvoObservations: [NSKeyValueObservation] = []

    // Lock-protected state shared across sessionQueue, KVO callbacks, and analysisQueue (P1-7 fix).
    private let telemetryLock = NSLock()
    private nonisolated(unsafe) var protectedPhysicalOrientation: CameraInterfaceOrientation = .portrait
    private nonisolated(unsafe) var protectedCapabilities: CameraCapabilityProfile = .iPhone16Main
    private nonisolated(unsafe) var protectedMainCameraRawZoomFactor: Double = 1.0
    private nonisolated(unsafe) var latestTelemetry: CameraTelemetry = .neutral
    private nonisolated(unsafe) var latestHistogram: HistogramStats = .empty
    private nonisolated(unsafe) var lastTelemetryPublishTime: TimeInterval = 0
    private nonisolated(unsafe) var lockedBaselineMeanLuma: Float?
    private nonisolated(unsafe) var lockedIsManualExposure: Bool = false

    // Single-slot gesture coalescing for 60–120Hz EV drag & pinch zoom so sessionQueue never backs up (#137).
    private let gestureCoalesceLock = NSLock()
    private nonisolated(unsafe) var pendingExposureBias: Float?
    private nonisolated(unsafe) var isExposureBiasFlushScheduled: Bool = false
    private nonisolated(unsafe) var pendingPinchScaleProduct: Double = 1.0
    private nonisolated(unsafe) var isPinchZoomFlushScheduled: Bool = false

    private let analysisLock = NSLock()
    private nonisolated(unsafe) var lastAnalysisTimestamp: TimeInterval = 0
    private nonisolated(unsafe) var isAnalysisInFlight: Bool = false
    private nonisolated(unsafe) var currentThermalTier: ThermalDegradationLevel = .none
    private nonisolated(unsafe) var shouldRunLiveMasks: Bool = false
    private nonisolated(unsafe) var isAppActiveForAnalysis: Bool = true
    private nonisolated(unsafe) var isAnalysisSuspendedFlag: Bool = false

    /// Smooth 4Hz UI publish throttle matching SwiftUI `.numericText()` cadence (prevents digit overlap smear).
    private nonisolated static let telemetryPublishIntervalSeconds: TimeInterval = 0.25

    private let latestFrameStore = LatestFrameStore()
    private nonisolated(unsafe) var notificationTokens: [NSObjectProtocol] = []
    private nonisolated(unsafe) var highlightClearTask: Task<Void, Never>?
    private var lastSilentRecoveryTimestamp: TimeInterval = 0
    private var latestCaptureSequence: UInt64 = 0
    private var latestCommittedCaptureSequence: UInt64 = 0
    private var hasPrewarmedLUTs: Bool = false

    // MARK: - Initialization & Teardown

    public init(gradingEngine: GradingEngine = .shared) {
        self.gradingEngine = gradingEngine
        self.previewRenderer = MetalPreviewRenderer(gradingEngine: gradingEngine)
        self.histogramAnalyzer = HistogramAnalyzer(ciContext: gradingEngine.context)
        self.visionMaskEngine = VisionMaskEngine(ciContext: gradingEngine.context)
        // P0-1 fix: share `sessionQueue` as `actionQueue` so AVCaptureIndexPicker.selectedIndex
        // mutations and session control configuration are strictly serialized on ONE queue!
        self.cameraControlManager = CameraControlManager(
            sessionQueue: sessionQueue,
            actionQueue: sessionQueue
        )

        let initialAuth = CameraAuthorizationStatus(
            avStatus: AVCaptureDevice.authorizationStatus(for: .video)
        )
        self.authorizationStatus = initialAuth

        let initialThermal = ProcessInfo.processInfo.thermalState
        let initialTier = ThermalDegradationLevel(thermalState: initialThermal)
        self.thermalState = initialThermal
        self.thermalDegradationLevel = initialTier
        self.shouldPauseAutoPatrol = initialTier >= .moderate
        self.isPreviewGradingSuspended = initialTier >= .severe
        self.currentThermalTier = initialTier

        super.init()

        self.activePresetID = UserPresetDTO.originalPresetID
        configureControlManagerCallbacks()
        registerSystemNotifications()
        previewRenderer.updateGradingSuspended(isPreviewGradingSuspended)
    }

    deinit {
        highlightClearTask?.cancel()
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        for observation in kvoObservations {
            observation.invalidate()
        }
    }

    // MARK: - Session Lifecycle (< 0.5s Cold Start)

    /// Authorizes camera access (if needed), configures `AVCaptureSession`, and starts streaming immediately
    /// on the exclusive `.userInteractive` `sessionQueue` without blocking `@MainActor`.
    public func startSession() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        authorizationStatus = CameraAuthorizationStatus(avStatus: status)

        switch status {
        case .authorized:
            previewRenderer.setExternallyPaused(false)
            configureAndStartOnSessionQueue()
            prewarmBuiltInLUTsOnce()
        case .notDetermined:
            Task { [weak self] in
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                guard let self = self else { return }
                self.authorizationStatus = granted ? .authorized : .denied
                if granted {
                    self.previewRenderer.setExternallyPaused(false)
                    self.configureAndStartOnSessionQueue()
                    self.prewarmBuiltInLUTsOnce()
                }
            }
        case .denied, .restricted:
            lastErrorMessage = CameraEngineError.unauthorized.localizedDescription
        @unknown default:
            authorizationStatus = .denied
        }
    }

    private func prewarmBuiltInLUTsOnce() {
        guard !hasPrewarmedLUTs else { return }
        hasPrewarmedLUTs = true
        let engine = gradingEngine
        Task.detached(priority: .utility) {
            engine.prewarmBuiltInLUTs()
        }
    }

    /// Stops `AVCaptureSession` cleanly on `sessionQueue`.
    public func stopSession() {
        previewRenderer.setExternallyPaused(true)
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            Task { @MainActor [weak self] in
                self?.isSessionRunning = false
            }
        }
    }

    /// Pauses live camera streaming and Metal rendering while a full-screen cover
    /// (`DarkroomScreen` / `BurstPickerView`) occupies the display (P0-3 fix).
    public func pauseForOverlay() {
        previewRenderer.setExternallyPaused(true)
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.isPausedForOverlay = true
            if self.session.isRunning {
                self.session.stopRunning()
            }
            Task { @MainActor [weak self] in
                self?.isSessionRunning = false
            }
        }
    }

    /// Resumes live camera streaming and Metal rendering once a full-screen cover dismisses (P0-3 fix).
    public func resumeFromOverlay() {
        previewRenderer.setExternallyPaused(false)
        guard authorizationStatus == .authorized else { return }
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.isPausedForOverlay = false
            if self.isSessionConfigured && !self.session.isRunning {
                self.session.startRunning()
            } else if !self.isSessionConfigured {
                if self.configureSessionOnSessionQueue(position: self.cachedCameraPosition) {
                    self.session.startRunning()
                }
            }
            let running = self.session.isRunning
            Task { @MainActor [weak self] in
                self?.isSessionRunning = running
            }
        }
    }

    /// Re-validates camera permission and ensures the capture session & preview renderer are running
    /// when returning to `.active` (e.g., from Settings, Control Center, or another app) (#109 P0-8).
    public func ensureSessionActive() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        authorizationStatus = CameraAuthorizationStatus(avStatus: status)

        analysisLock.lock()
        isAppActiveForAnalysis = true
        analysisLock.unlock()

        guard status == .authorized else {
            isSessionRunning = false
            return
        }

        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            guard !self.isPausedForOverlay else { return }

            Task { @MainActor [weak self] in
                self?.previewRenderer.setExternallyPaused(false)
            }

            if !self.isSessionConfigured {
                let configured = self.configureSessionOnSessionQueue(position: self.cachedCameraPosition)
                guard configured else { return }
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            let running = self.session.isRunning
            Task { @MainActor [weak self] in
                self?.isSessionRunning = running
                if running {
                    self?.isSessionInterrupted = false
                    self?.interruptionMessage = nil
                }
            }
        }
    }

    /// Suspends or resumes background 5fps GPU histogram & Vision mask analysis (e.g., while modal sheets are open) (#109 P1-17, #112 P0-B).
    public func setAnalysisSuspended(_ suspended: Bool) {
        analysisLock.lock()
        isAnalysisSuspendedFlag = suspended
        analysisLock.unlock()

        if suspended {
            previewRenderer.updateMasks(nil)
        }
    }

    /// Switches between rear multi-camera system and front-facing camera.
    public func toggleCameraPosition() {
        let target: AVCaptureDevice.Position = (cameraPosition == .back) ? .front : .back
        cameraPosition = target
        isAEAFUserLocked = false
        previewRenderer.updateMirrored(target == .front)

        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.cachedCameraPosition = target
            self.cachedAEAFUserLocked = false
            self.reconfigureDeviceOnSessionQueue(position: target)
        }
    }

    /// Updates physical gravity orientation (`portrait` / `landscapeLeft` / `landscapeRight`) with ZERO
    /// `AVCaptureSession` reconfiguration (`videoOutput` remains permanently locked at `90°` Portrait for
    /// zero black-flash and Portrait-Lock immunity). Used for photo EXIF fallback, `16:9` export crop,
    /// and upright AI Vision frame rotation.
    public func updatePhysicalOrientation(_ orientation: CameraInterfaceOrientation) {
        guard orientation != physicalOrientation else { return }
        physicalOrientation = orientation
        telemetryLock.lock()
        protectedPhysicalOrientation = orientation
        telemetryLock.unlock()
    }

    /// Backwards-compatible alias forwarding to lock-free `updatePhysicalOrientation(_:)`.
    public func updateInterfaceOrientation(_ orientation: CameraInterfaceOrientation) {
        updatePhysicalOrientation(orientation)
    }

    // MARK: - Flash, Front Mirroring & Live Aspect Ratio Controls

    /// Updates whether saved front-camera photos match the mirrored viewfinder preview (#109 P0-2).
    public func setMirrorFrontCameraPhotos(_ enabled: Bool) {
        if mirrorFrontCameraPhotos != enabled {
            mirrorFrontCameraPhotos = enabled
        } else {
            syncMirrorFrontCameraPhotosToSessionQueue(enabled)
        }
    }

    private func syncMirrorFrontCameraPhotosToSessionQueue(_ enabled: Bool) {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.cachedMirrorFrontPhotos = enabled
            guard self.isSessionConfigured,
                  let photoConnection = self.photoOutput.connection(with: .video),
                  photoConnection.isVideoMirroringSupported else { return }
            photoConnection.automaticallyAdjustsVideoMirroring = false
            photoConnection.isVideoMirrored = (self.cachedCameraPosition == .front && enabled)
        }
    }

    /// Sets photo capture flash mode (`auto`, `on`, or `off`) (#109 P0-3).
    public func setFlashMode(_ mode: CameraFlashMode) {
        flashMode = mode
        sessionQueue.async { [weak self] in
            self?.cachedFlashMode = mode
        }
    }

    /// Cycles photo capture flash mode: `.auto` -> `.on` -> `.off` -> `.auto` (#109 P0-3).
    public func cycleFlashMode() {
        switch flashMode {
        case .auto: setFlashMode(.on)
        case .on: setFlashMode(.off)
        case .off: setFlashMode(.auto)
        }
    }

    /// Sets live viewfinder and non-destructive export framing aspect ratio (`4:3`, `16:9`, `1:1`) (#109 P1-13).
    public func setCaptureAspectRatio(_ ratio: CaptureAspectRatio) {
        captureAspectRatio = ratio
        sessionQueue.async { [weak self] in
            self?.cachedCaptureAspectRatio = ratio
        }
    }

    /// Cycles live framing aspect ratio: `4:3` -> `16:9` -> `1:1` -> `4:3` (#109 P1-13).
    public func cycleCaptureAspectRatio() {
        switch captureAspectRatio {
        case .ratio4x3: setCaptureAspectRatio(.ratio16x9)
        case .ratio16x9: setCaptureAspectRatio(.ratio1x1)
        case .ratio1x1: setCaptureAspectRatio(.ratio4x3)
        }
    }

    // MARK: - Format, Recipe, Filter Intensity & Preset Controls

    /// Returns the effective recipe currently rendered in preview (`activeRecipe` scaled by `filterIntensity`).
    public func activeEffectiveRecipe() -> ColorRecipe {
        activeRecipe.interpolated(strength: filterIntensity)
    }

    /// Selects capture photo encoding format (`.heif`, `.raw`, `.proRAW`), validating hardware support.
    public func setCaptureFormat(_ format: CapturePhotoFormat) {
        let resolved: CapturePhotoFormat
        if format == .proRAW && !capabilities.supportsProRAW {
            resolved = .heif
        } else {
            resolved = format
        }
        captureFormat = resolved
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.cachedCaptureFormat = resolved
            self.refreshEffectiveCaptureFormatOnSessionQueue()
        }
    }

    /// Updates pinned presets exposed in both viewfinder strip and hardware Camera Control picker.
    public func setPinnedPresets(_ presets: [UserPresetDTO], selectedPresetID: UUID? = nil) {
        let effectivePresets = presets.isEmpty ? UserPresetDTO.builtInPresets : presets
        if let selectedPresetID = selectedPresetID {
            activePresetID = selectedPresetID
        }
        let targetSelectedID = selectedPresetID ?? activePresetID

        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.cachedPinnedPresets = effectivePresets
            self.cachedSelectedPresetID = targetSelectedID
            // P0-1 fix: only mutate AVCaptureSession.controls once session & controls delegate are configured.
            guard self.isSessionConfigured else { return }
            self.cameraControlManager.updatePinnedPresets(
                effectivePresets,
                selectedPresetID: targetSelectedID,
                on: self.session
            )
        }
    }

    /// Applies a live `ColorRecipe` at optional `intensity` (`0...1`, default `1.0`) to 60fps Metal preview
    /// and subsequent captures.
    public func setLiveRecipe(
        _ recipe: ColorRecipe,
        presetID: UUID? = nil,
        intensity: Double = 1.0
    ) {
        let sanitized = recipe.clamped()
        let clampedIntensity = intensity.isFinite ? min(max(intensity, 0.0), 1.0) : 1.0
        let effective = sanitized.interpolated(strength: clampedIntensity)

        activeRecipe = sanitized
        filterIntensity = clampedIntensity
        activePresetID = presetID
        previewRenderer.updateRecipe(effective)
        updateLiveMaskDemand()

        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.cachedRecipe = effective
            self.cachedSelectedPresetID = presetID
            guard self.isSessionConfigured else { return }
            if let presetID = presetID {
                self.cameraControlManager.syncSelectedPreset(id: presetID)
            }
        }
    }

    /// Smoothly morphs the 60fps Metal preview into `recipe` over `duration` seconds (`0.45s` optical develop)
    /// entirely off `@MainActor`, while updating `activeRecipe` and capture `cachedRecipe` for WYSIWYG output.
    public func animateLivePreviewRecipe(
        to recipe: ColorRecipe,
        presetID: UUID? = nil,
        intensity: Double = 1.0,
        duration: TimeInterval = 0.45
    ) {
        let sanitized = recipe.clamped()
        let clampedIntensity = intensity.isFinite ? min(max(intensity, 0.0), 1.0) : 1.0
        let effective = sanitized.interpolated(strength: clampedIntensity)

        activeRecipe = sanitized
        filterIntensity = clampedIntensity
        activePresetID = presetID
        previewRenderer.animateRecipe(to: effective, duration: duration)
        updateLiveMaskDemand()

        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.cachedRecipe = effective
            self.cachedSelectedPresetID = presetID
            guard self.isSessionConfigured else { return }
            if let presetID = presetID {
                self.cameraControlManager.syncSelectedPreset(id: presetID)
            }
        }
    }

    /// Smoothly scales the active filter look between `0.0` (Original) and `1.0` (Full Recipe) at 60fps.
    public func setFilterIntensity(_ intensity: Double) {
        let clamped = intensity.isFinite ? min(max(intensity, 0.0), 1.0) : 1.0
        filterIntensity = clamped
        let effective = activeRecipe.interpolated(strength: clamped)
        previewRenderer.updateRecipe(effective)
        updateLiveMaskDemand()

        sessionQueue.async { [weak self] in
            self?.cachedRecipe = effective
        }
    }

    /// Applies a `UserPresetDTO` to live preview and synchronizes Camera Control picker selection safely.
    public func applyPreset(_ preset: UserPresetDTO) {
        setLiveRecipe(preset.recipe, presetID: preset.id, intensity: 1.0)
    }

    // MARK: - Direct User Hardware Adjustments

    /// Sets zoom factor in user-facing display coordinates relative to 1.0x main lens
    /// (e.g., `0.5`, `1.0`, `2.0`, `4.0`, `8.0`).
    public func setDisplayZoomFactor(_ displayZoom: Double, animated: Bool = true) {
        guard displayZoom.isFinite, displayZoom > 0 else { return }
        if animated {
            LuminaHapticsEngine.shared.playZoomGearTick()
        }
        sessionQueue.async { [weak self] in
            guard let self = self, let device = self.activeDevice else { return }
            self.applyDisplayZoomLocked(displayZoom, on: device, animated: animated)
        }
    }

    /// Smoothly pushes into a Director's Hidden Frame (`寻景魔镜`): ramps optical zoom at a cinematic
    /// `4.5` rate, optionally switches live capture aspect ratio, focuses/exposes at `portraitFocusPoint`,
    /// and plays tactile Leica focus-ring cadence ticks (`LuminaHapticsEngine.playZoomRampCadence`).
    public func applyHiddenFrame(
        zoomFactor: Double,
        aspectRatio: CaptureAspectRatio? = nil,
        portraitFocusPoint: NormalizedPoint
    ) {
        if let aspectRatio = aspectRatio {
            setCaptureAspectRatio(aspectRatio)
        }

        let clampedX = min(max(portraitFocusPoint.x, 0.0), 1.0)
        let clampedY = min(max(portraitFocusPoint.y, 0.0), 1.0)
        let focusCGPoint = CGPoint(x: clampedX, y: clampedY)
        isAEAFUserLocked = false

        LuminaHapticsEngine.shared.playZoomRampCadence(steps: 4)

        sessionQueue.async { [weak self] in
            guard let self = self, let device = self.activeDevice else { return }
            self.cachedAEAFUserLocked = false

            let targetDisplayZoom = self.getCachedCapabilities().clampedZoomFactor(zoomFactor)
            let rawZoom = self.clampRawZoom(targetDisplayZoom * self.getMainCameraRawZoomFactor(), for: device)
            let devicePoint = self.convertViewPointToDevicePoint(focusCGPoint)

            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }

                if device.isRampingVideoZoom {
                    device.cancelVideoZoomRamp()
                }
                if abs(Double(device.videoZoomFactor) - Double(rawZoom)) > 0.05 {
                    device.ramp(toVideoZoomFactor: rawZoom, withRate: 4.5)
                } else {
                    device.videoZoomFactor = rawZoom
                }

                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                    if device.isFocusModeSupported(.autoFocus) {
                        device.focusMode = .autoFocus
                    } else if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = devicePoint
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                }
                device.isSubjectAreaChangeMonitoringEnabled = true
            } catch {
                self.publishErrorOnMain("切换隐藏构图失败：\(error.localizedDescription)")
            }

            self.refreshCapabilitiesIfNeededOnSessionQueue(for: device)
            self.refreshEffectiveCaptureFormatOnSessionQueue()
        }
    }

    /// Applies an incremental pinch gesture scale delta smoothly to the active camera zoom.
    /// Coalesced into a single pending product slot so 60–120Hz pinch gestures never flood `sessionQueue` (#137).
    public func applyPinchZoomDelta(_ scaleDelta: CGFloat) {
        guard scaleDelta.isFinite, scaleDelta > 0 else { return }
        let delta = Double(scaleDelta)

        gestureCoalesceLock.lock()
        pendingPinchScaleProduct *= delta
        let shouldSchedule = !isPinchZoomFlushScheduled
        if shouldSchedule {
            isPinchZoomFlushScheduled = true
        }
        gestureCoalesceLock.unlock()

        guard shouldSchedule else { return }
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.gestureCoalesceLock.lock()
            let combinedDelta = self.pendingPinchScaleProduct
            self.pendingPinchScaleProduct = 1.0
            self.isPinchZoomFlushScheduled = false
            self.gestureCoalesceLock.unlock()

            guard combinedDelta.isFinite, combinedDelta > 0, abs(combinedDelta - 1.0) > 0.0005,
                  let device = self.activeDevice else {
                return
            }
            let mainRaw = max(self.getMainCameraRawZoomFactor(), 0.01)
            let currentDisplay = Double(device.videoZoomFactor) / mainRaw
            let nextDisplay = currentDisplay * combinedDelta
            self.applyDisplayZoomLocked(nextDisplay, on: device, animated: false)
        }
    }

    /// Adjusts continuous auto-exposure target bias (EV compensation).
    /// Coalesced into a single latest-value slot so 60–120Hz vertical EV drag never floods `sessionQueue` (#137).
    public func setExposureBias(_ bias: Float) {
        guard bias.isFinite else { return }

        gestureCoalesceLock.lock()
        pendingExposureBias = bias
        let shouldSchedule = !isExposureBiasFlushScheduled
        if shouldSchedule {
            isExposureBiasFlushScheduled = true
        }
        gestureCoalesceLock.unlock()

        guard shouldSchedule else { return }
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.gestureCoalesceLock.lock()
            let targetBias = self.pendingExposureBias
            self.pendingExposureBias = nil
            self.isExposureBiasFlushScheduled = false
            self.gestureCoalesceLock.unlock()

            guard let targetBias = targetBias, let device = self.activeDevice else { return }
            let clamped = min(max(targetBias, device.minExposureTargetBias), device.maxExposureTargetBias)
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                device.setExposureTargetBias(clamped, completionHandler: nil)
            } catch {
                self.publishErrorOnMain("调节曝光补偿失败：\(error.localizedDescription)")
            }
        }
    }

    /// Drives iPhone 18 Pro physical variable aperture (or virtual bokeh fallback on fixed lenses)
    /// cleanly through `ExposureSolver` in `.aperturePriority` mode.
    public func setPhysicalAperture(_ stop: Float) {
        guard stop.isFinite, stop > 0 else { return }
        let command = HardwareControlCommand(
            mode: .aperturePriority,
            evBias: telemetry.evBias,
            targetAperture: stop
        )
        Task { [weak self] in
            _ = await self?.apply(hardwareCommand: command, allowZoomOverride: false)
        }
    }

    /// Tap-to-focus and tap-to-expose at a normalized `[0, 1]` point in upright image coordinates.
    /// Clears any prior long-press AE/AF lock and enables subject-area monitoring so AF smoothly returns
    /// to continuous auto-focus when the camera pans or the subject moves (#109 P0-1).
    public func focusAndExpose(at normalizedPoint: CGPoint) {
        let clampedX = min(max(Double(normalizedPoint.x), 0.0), 1.0)
        let clampedY = min(max(Double(normalizedPoint.y), 0.0), 1.0)
        let viewPoint = CGPoint(x: clampedX, y: clampedY)
        isAEAFUserLocked = false

        sessionQueue.async { [weak self] in
            guard let self = self, let device = self.activeDevice else { return }
            self.cachedAEAFUserLocked = false
            let devicePoint = self.convertViewPointToDevicePoint(viewPoint)
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }

                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                    if device.isFocusModeSupported(.autoFocus) {
                        device.focusMode = .autoFocus
                    } else if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = devicePoint
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                }
                device.isSubjectAreaChangeMonitoringEnabled = true
            } catch {
                self.publishErrorOnMain("对焦测光失败：\(error.localizedDescription)")
            }
        }
    }

    /// Long-press AE/AF lock in Metal preview view coordinates (converts through `.aspectFill` crop mapping) (#109 P0-1).
    public func lockAEAF(at viewPoint: CGPoint, in viewSize: CGSize) {
        let normalized = previewRenderer.viewPointToNormalizedImagePoint(viewPoint, in: viewSize)
        lockAEAF(atNormalizedPoint: normalized)
    }

    /// Long-press AE/AF lock at a normalized `[0, 1]` upright image coordinate (#109 P0-1).
    /// Focuses and meters once at the requested point and locks until the user taps elsewhere or calls `unlockAEAF()`.
    public func lockAEAF(atNormalizedPoint normalizedPoint: CGPoint) {
        let clampedX = min(max(Double(normalizedPoint.x), 0.0), 1.0)
        let clampedY = min(max(Double(normalizedPoint.y), 0.0), 1.0)
        let imagePoint = CGPoint(x: clampedX, y: clampedY)
        isAEAFUserLocked = true

        sessionQueue.async { [weak self] in
            guard let self = self, let device = self.activeDevice else { return }
            self.cachedAEAFUserLocked = true
            let devicePoint = self.convertViewPointToDevicePoint(imagePoint)
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }

                device.isSubjectAreaChangeMonitoringEnabled = false

                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                    if device.isFocusModeSupported(.autoFocus) {
                        device.focusMode = .autoFocus
                    } else if device.isFocusModeSupported(.locked) {
                        device.focusMode = .locked
                    }
                } else if device.isFocusModeSupported(.locked) {
                    device.focusMode = .locked
                }

                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = devicePoint
                    if device.isExposureModeSupported(.autoExpose) {
                        device.exposureMode = .autoExpose
                    } else if device.isExposureModeSupported(.locked) {
                        device.exposureMode = .locked
                    }
                } else if device.isExposureModeSupported(.locked) {
                    device.exposureMode = .locked
                }
            } catch {
                self.publishErrorOnMain("锁定对焦曝光失败：\(error.localizedDescription)")
            }
        }
    }

    /// Releases long-press AE/AF lock and smoothly restores centered continuous auto-focus & auto-exposure (#109 P0-1).
    public func unlockAEAF() {
        isAEAFUserLocked = false
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.cachedAEAFUserLocked = false
            self.resetFocusAndExposureToContinuousAutoOnSessionQueue(resetFocus: true, resetExposure: true)
        }
    }

    private nonisolated func resetFocusAndExposureToContinuousAutoOnSessionQueue(
        resetFocus: Bool,
        resetExposure: Bool
    ) {
        guard let device = activeDevice else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }

            let center = CGPoint(x: 0.5, y: 0.5)
            if resetFocus {
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = center
                }
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
            }
            if resetExposure {
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = center
                }
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
            }
            device.isSubjectAreaChangeMonitoringEnabled = false
        } catch {
            // Non-fatal; device retains existing AF/AE state.
        }
    }

    // MARK: - Closed-Loop AI Autopilot Hardware Execution

    /// Solves `command` via `ExposureSolver` against live telemetry & capabilities and applies every
    /// hardware parameter atomically inside `device.lockForConfiguration()` on `sessionQueue`.
    ///
    /// - Parameter allowZoomOverride: When `false` (default in Consumer Autopilot mode), suppresses
    ///   unsolicited AI zoom jumps so framing never surprises the user; pass `true` when the user
    ///   explicitly gave a voice/text command.
    @discardableResult
    public func apply(
        hardwareCommand command: HardwareControlCommand,
        allowZoomOverride: Bool = false
    ) async -> SolvedHardwarePlan {
        let previousTelemetry = telemetry
        let effectiveCommand: HardwareControlCommand
        if allowZoomOverride {
            effectiveCommand = command
        } else {
            var stripped = command
            stripped.zoomFactor = nil
            effectiveCommand = stripped
        }

        let plan: SolvedHardwarePlan = await withCheckedContinuation { continuation in
            sessionQueue.async { [weak self] in
                guard let self = self else {
                    let fallback = ExposureSolver.solve(
                        command: effectiveCommand,
                        telemetry: .neutral,
                        capabilities: .iPhone16Main
                    )
                    continuation.resume(returning: fallback)
                    return
                }
                let result = self.solveAndApplyOnSessionQueue(command: effectiveCommand)
                continuation.resume(returning: result)
            }
        }

        lastSolvedPlan = plan
        activeExposureMode = plan.mode
        isHardwareLockedByAI = (plan.mode != .autoWithBias)
            || (plan.whiteBalance != nil)
            || (abs(plan.resolvedEVBias ?? 0.0) > 0.05)
            || (plan.focusLensPosition != nil)
            || (plan.virtualBlurRadius > 0.05)
        isAmbientLightChangedWarning = false

        let effectivePreviewBlur = (thermalDegradationLevel >= .moderate) ? 0.0 : plan.virtualBlurRadius
        virtualApertureBlurRadius = plan.virtualBlurRadius
        previewRenderer.updateVirtualApertureBlurRadius(effectivePreviewBlur)
        updateLiveMaskDemand()

        if plan.usesPhysicalVariableAperture {
            cameraControlManager.syncSelectedAperture(plan.resolvedPhysicalAperture)
            if abs(plan.resolvedPhysicalAperture - previousTelemetry.aperture) > 0.05 {
                LuminaHapticsEngine.shared.playApertureBladeClick()
            }
        }
        if let targetZoom = plan.zoomFactor,
           abs(targetZoom - previousTelemetry.zoomFactor) > 0.25 {
            LuminaHapticsEngine.shared.playZoomRampCadence(steps: 4)
        }

        // Pulse changed pro parameters in warm Leica amber for 1.2s on the Cinema Autopilot Dashboard!
        let adjustedFields = computeAdjustedTelemetryFields(plan: plan, previous: previousTelemetry)
        if !adjustedFields.isEmpty {
            pulseRecentlyAdjustedFields(adjustedFields)
        }

        return plan
    }

    /// Applies both the hardware control command and optional live preview recipe from a `DirectorDecision`.
    ///
    /// Smart Zoom Guard (V2.2 Final, #111 Gate 2 #2):
    /// - During initial framing (`isVerificationPass == false`), auto-zooms ONLY when `.zoomIn` resolves strictly
    ///   above `currentDisplayZoom + 0.15` or `.zoomOut` resolves strictly below `currentDisplayZoom - 0.15`,
    ///   snapping cleanly onto `capabilities.availableZoomFactors`.
    /// - During verification passes (`isVerificationPass == true`), suppresses unsolicited zoom jumps unless
    ///   `allowZoomOverride == true`.
    @discardableResult
    public func apply(
        directorDecision decision: DirectorDecision,
        allowZoomOverride: Bool = false,
        isVerificationPass: Bool = false
    ) async -> SolvedHardwarePlan {
        let sanitized = decision.clamped()
        let guidanceDir = sanitized.guidance?.direction
        let isSmartZoomCue = !isVerificationPass && (guidanceDir == .zoomIn || guidanceDir == .zoomOut)

        var hardware = sanitized.hardware
        if isSmartZoomCue && hardware.zoomFactor == nil,
           let recommendedZoom = sanitized.guidance?.recommendedZoomFactor {
            hardware.zoomFactor = recommendedZoom
        }

        var effectiveAllowZoom = allowZoomOverride
        if isSmartZoomCue, let requestedZoom = hardware.zoomFactor {
            let resolvedZoom: Double
            if !capabilities.availableZoomFactors.isEmpty {
                let nearestOptical = capabilities.availableZoomFactors.min {
                    abs($0 - requestedZoom) < abs($1 - requestedZoom)
                }
                resolvedZoom = nearestOptical ?? capabilities.clampedZoomFactor(requestedZoom)
            } else {
                resolvedZoom = capabilities.clampedZoomFactor(requestedZoom)
            }

            let currentDisplayZoom = telemetry.zoomFactor
            let directionMatchesDelta: Bool
            switch guidanceDir {
            case .zoomIn:
                directionMatchesDelta = resolvedZoom > currentDisplayZoom + 0.15
            case .zoomOut:
                directionMatchesDelta = resolvedZoom < currentDisplayZoom - 0.15
            default:
                directionMatchesDelta = false
            }

            if directionMatchesDelta {
                hardware.zoomFactor = resolvedZoom
                effectiveAllowZoom = true
            } else if !allowZoomOverride {
                hardware.zoomFactor = nil
            }
        } else if allowZoomOverride, let requestedZoom = hardware.zoomFactor {
            hardware.zoomFactor = capabilities.clampedZoomFactor(requestedZoom)
        }

        let plan = await apply(
            hardwareCommand: hardware,
            allowZoomOverride: effectiveAllowZoom
        )
        // V3.0 Respect-Manual-Film-Roll guard (#220): only apply legacy `livePreviewRecipe` when no
        // V3.0 `cinemaLook` is present AND the user is still on Neutral (`原图` / AI cinema look).
        if sanitized.cinemaLook == nil,
           (activePresetID == nil || activePresetID == UserPresetDTO.originalPresetID),
           let liveRecipe = sanitized.livePreviewRecipe {
            setLiveRecipe(liveRecipe, presetID: nil, intensity: 1.0)
        }
        return plan
    }

    /// Restores `.continuousAutoExposure`, `.continuousAutoWhiteBalance`, `.continuousAutoFocus`,
    /// `0.0 EV` bias, and clears virtual bokeh / AI override / AE-AF lock state.
    public func resetToAutomatic() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sessionQueue.async { [weak self] in
                guard let self = self else {
                    continuation.resume()
                    return
                }
                self.cachedAEAFUserLocked = false
                if let device = self.activeDevice {
                    do {
                        try device.lockForConfiguration()
                        defer { device.unlockForConfiguration() }

                        let center = CGPoint(x: 0.5, y: 0.5)
                        if device.isExposurePointOfInterestSupported {
                            device.exposurePointOfInterest = center
                        }
                        if device.isExposureModeSupported(.continuousAutoExposure) {
                            device.exposureMode = .continuousAutoExposure
                        }
                        let zeroBias = min(max(0.0, device.minExposureTargetBias), device.maxExposureTargetBias)
                        device.setExposureTargetBias(zeroBias, completionHandler: nil)

                        if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                            device.whiteBalanceMode = .continuousAutoWhiteBalance
                        }
                        if device.isFocusPointOfInterestSupported {
                            device.focusPointOfInterest = center
                        }
                        if device.isFocusModeSupported(.continuousAutoFocus) {
                            device.focusMode = .continuousAutoFocus
                        }
                        device.isSubjectAreaChangeMonitoringEnabled = false
                    } catch {
                        self.publishErrorOnMain("恢复自动测光失败：\(error.localizedDescription)")
                    }
                }

                self.cachedVirtualBlurRadius = 0.0
                self.telemetryLock.lock()
                self.lockedBaselineMeanLuma = nil
                self.lockedIsManualExposure = false
                self.telemetryLock.unlock()

                continuation.resume()
            }
        }

        activeExposureMode = .autoWithBias
        isAEAFUserLocked = false
        isHardwareLockedByAI = false
        lastSolvedPlan = nil
        virtualApertureBlurRadius = 0.0
        isAmbientLightChangedWarning = false
        previewRenderer.updateVirtualApertureBlurRadius(0.0)
        updateLiveMaskDemand()
    }

    // MARK: - Still & Burst Photo Capture

    /// Captures a single full-resolution photo (Apple ProRAW / Bayer RAW / HEIF) along with
    /// upright preview, depth data, semantic mattes (when supported), and live optical telemetry.
    public func capturePhoto() async throws -> CapturedPhoto {
        guard authorizationStatus == .authorized else {
            throw CameraEngineError.unauthorized
        }
        guard isSessionRunning else {
            throw CameraEngineError.sessionNotRunning
        }

        latestCaptureSequence &+= 1
        let captureSeq = latestCaptureSequence

        isCapturingPhoto = true
        defer { isCapturingPhoto = false }

        LuminaHapticsEngine.shared.playShutterMechanicalRelease()

        let captured = try await performSinglePhotoCapture()
        if captureSeq >= latestCommittedCaptureSequence {
            latestCommittedCaptureSequence = captureSeq
            lastCapturedPhoto = captured
        }

        // Consumer Autopilot silent post-capture recovery: gently glide exposure/WB back to Auto
        // so the next scene starts clean without any manual unlock button.
        if isSilentAutoRecoveryEnabled && isHardwareLockedByAI {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard let self = self, self.isSilentAutoRecoveryEnabled, self.isHardwareLockedByAI else { return }
                await self.resetToAutomatic()
            }
        }

        return captured
    }

    /// Captures a bounded burst sequence (`2...6` frames) stored into `burstBuffer`
    /// for AI multi-shot selection via `DeepSeekClient.selectBestBurstShot`.
    public func captureBurst(
        count: Int = 5,
        intervalSeconds: TimeInterval = 0.18
    ) async throws -> [CapturedPhoto] {
        guard authorizationStatus == .authorized else {
            throw CameraEngineError.unauthorized
        }
        guard isSessionRunning else {
            throw CameraEngineError.sessionNotRunning
        }
        guard !isCapturingBurst else {
            throw CameraEngineError.captureInProgress
        }

        let targetCount = min(max(count, 2), 6)
        let safeIntervalNs = UInt64(max(0.05, min(intervalSeconds, 1.0)) * 1_000_000_000)

        isCapturingBurst = true
        burstBuffer = []
        defer { isCapturingBurst = false }

        var frames: [CapturedPhoto] = []
        frames.reserveCapacity(targetCount)

        for index in 0..<targetCount {
            if Task.isCancelled { break }
            latestCaptureSequence &+= 1
            let frameSeq = latestCaptureSequence
            let frame = try await performSinglePhotoCapture(forceFastHEIFForBurst: true)
            frames.append(frame)
            burstBuffer = frames
            if frameSeq >= latestCommittedCaptureSequence {
                latestCommittedCaptureSequence = frameSeq
                lastCapturedPhoto = frame
            }

            if index + 1 < targetCount {
                try? await Task.sleep(nanoseconds: safeIntervalNs)
            }
        }

        guard !frames.isEmpty else {
            throw CameraEngineError.photoCaptureFailed("No burst frames captured.")
        }
        return frames
    }

    /// Clears in-memory burst frames after selection to reclaim RAM promptly.
    public func clearBurstBuffer() {
        burstBuffer = []
    }

    /// Releases heavy raw image bytes (`~75MB` ProRAW) and auxiliary buffers from `lastCapturedPhoto`
    /// once PhotoKit persistence finishes, preserving the lightweight preview thumbnail and metadata (#109 P1-18).
    public func releaseRawDataForLastCapturedPhoto() {
        guard let current = lastCapturedPhoto, !current.imageData.isEmpty else { return }
        lastCapturedPhoto = CapturedPhoto(
            id: current.id,
            capturedAt: current.capturedAt,
            imageData: Data(),
            isRAW: current.isRAW,
            isProRAW: current.isProRAW,
            previewCGImage: current.previewCGImage,
            exifOrientation: current.exifOrientation,
            depthDataImage: nil,
            semanticMasks: nil,
            telemetry: current.telemetry,
            capabilities: current.capabilities,
            appliedRecipe: current.appliedRecipe,
            virtualApertureBlurRadius: current.virtualApertureBlurRadius
        )
    }

    // MARK: - Live Preview Frame Snapshot for DeepSeek AI Director & Preset Thumbnails

    /// Captures the latest live viewfinder frame downscaled to `maxEdge` (default `640px`), mirrored for
    /// front camera and rotated upright for physical gravity orientation (fast GPU downscale before readback).
    public func captureCurrentPreviewCGImage(maxEdge: CGFloat = 640) -> CGImage? {
        guard let pixelBuffer = latestFrameStore.snapshot() else { return nil }
        let isFront = (cameraPosition == .front)
        let physicalOrient = physicalOrientation
        let engine = gradingEngine
        return Self.renderOrientedPreviewCGImage(
            from: pixelBuffer,
            maxEdge: maxEdge,
            isFrontCamera: isFront,
            physicalOrientation: physicalOrient,
            gradingEngine: engine
        )
    }

    /// GPU-downscales the latest portrait `CVPixelBuffer` to `preset.maxEdge` (default `512px`),
    /// mirrors front-camera frames, rotates upright via `GradingEngine.orientPortraitFrameForAI`,
    /// optionally overlays the V2.4 golden subject-selection box (`annotatedSelection`) on the AI copy only,
    /// and encodes JPEG entirely OFF `@MainActor` (`62.5ms -> 0ms` main-thread cost — #137 Section 2 #2).
    public func captureCurrentPreviewForAI(
        preset: ImageEncodingPreset = .viewfinder,
        annotatedSelection: UserSubjectSelection? = nil
    ) async throws -> EncodedImageResult {
        guard let pixelBuffer = latestFrameStore.snapshot() else {
            throw CameraEngineError.previewFrameUnavailable
        }
        let isFront = (cameraPosition == .front)
        let physicalOrient = physicalOrientation
        let engine = gradingEngine
        let selectionSnapshot = annotatedSelection?.clamped()
        let bufferBox = SendablePixelBufferBox(pixelBuffer: pixelBuffer)

        return try await Task.detached(priority: .userInitiated) {
            try autoreleasepool {
                guard let cgImage = Self.renderOrientedPreviewCGImage(
                    from: bufferBox.pixelBuffer,
                    maxEdge: CGFloat(preset.maxEdge),
                    isFrontCamera: isFront,
                    physicalOrientation: physicalOrient,
                    gradingEngine: engine,
                    annotatedSelection: selectionSnapshot
                ) else {
                    throw CameraEngineError.previewFrameUnavailable
                }
                return try ImageEncoder.encode(cgImage: cgImage, preset: preset)
            }
        }.value
    }

    private nonisolated static func renderOrientedPreviewCGImage(
        from pixelBuffer: CVPixelBuffer,
        maxEdge: CGFloat,
        isFrontCamera: Bool,
        physicalOrientation: CameraInterfaceOrientation,
        gradingEngine: GradingEngine,
        annotatedSelection: UserSubjectSelection? = nil
    ) -> CGImage? {
        autoreleasepool {
            var ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            guard !ciImage.extent.isEmpty, !ciImage.extent.isInfinite else { return nil }
            if ciImage.extent.origin != .zero {
                ciImage = ciImage.transformed(
                    by: CGAffineTransform(translationX: -ciImage.extent.origin.x, y: -ciImage.extent.origin.y)
                )
            }

            // 1. GPU-downscale BEFORE createCGImage readback (eliminates 62.5ms 12MP readback stall!).
            let longestEdge = max(ciImage.extent.width, ciImage.extent.height)
            if maxEdge > 1.0 && longestEdge > maxEdge {
                let scale = maxEdge / longestEdge
                ciImage = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }

            // 2. Mirror horizontally in portrait screen space for front selfie camera BEFORE upright rotation
            //    so both rear & front frames share identical screen-edge orientation for orientPortraitFrameForAI.
            if isFrontCamera && !ciImage.extent.isEmpty {
                let width = ciImage.extent.width
                ciImage = ciImage.transformed(
                    by: CGAffineTransform(scaleX: -1.0, y: 1.0)
                        .concatenating(CGAffineTransform(translationX: width, y: 0.0))
                )
            }

            // 3. Rotate upright for DeepSeek Vision using physical gravity orientation (Portrait-Lock-immune!).
            ciImage = GradingEngine.orientPortraitFrameForAI(
                ciImage,
                physicalOrientation: physicalOrientation
            )

            // 4. Optional V2.4 visual subject prompt: paint crisp amber-gold target box on the <=512px AI copy
            //    (live 60fps preview & saved photos remain 100% untouched!).
            if let selection = annotatedSelection {
                ciImage = GradingEngine.annotateSubjectSelection(
                    on: ciImage,
                    selection: selection
                )
            }

            return try? gradingEngine.createCGImage(from: ciImage)
        }
    }

    // MARK: - Private Autopilot Dashboard Pulse & Silent Recovery

    private func computeAdjustedTelemetryFields(
        plan: SolvedHardwarePlan,
        previous: CameraTelemetry
    ) -> Set<TelemetryHighlightField> {
        var fields = Set<TelemetryHighlightField>()
        if let z = plan.zoomFactor, abs(z - previous.zoomFactor) > 0.05 {
            fields.insert(.zoom)
        }
        if plan.usesPhysicalVariableAperture,
           abs(plan.resolvedPhysicalAperture - previous.aperture) > 0.05 {
            fields.insert(.aperture)
        }
        switch plan.exposure {
        case .continuousAuto(let evBias):
            if abs(evBias - previous.evBias) > 0.05 {
                fields.insert(.evBias)
            }
        case .custom(let shutter, let iso, _):
            if abs(shutter - previous.shutterSeconds) / max(previous.shutterSeconds, 1e-6) > 0.08 {
                fields.insert(.shutter)
            }
            if abs(iso - previous.iso) / max(previous.iso, 1.0) > 0.08 {
                fields.insert(.iso)
            }
        }
        if let wb = plan.whiteBalance, abs(wb.kelvin - previous.kelvin) > 120 {
            fields.insert(.kelvin)
        }
        return fields
    }

    private func pulseRecentlyAdjustedFields(_ fields: Set<TelemetryHighlightField>) {
        highlightClearTask?.cancel()
        recentlyAIAdjustedFields = fields
        highlightClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            self?.recentlyAIAdjustedFields = []
        }
    }

    private func triggerSilentAmbientRecoveryIfNeeded() {
        guard isSilentAutoRecoveryEnabled, isHardwareLockedByAI else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastSilentRecoveryTimestamp) >= 1.5 else { return }
        lastSilentRecoveryTimestamp = now
        Task { @MainActor [weak self] in
            await self?.resetToAutomatic()
        }
    }

    // MARK: - Thread-Safe Protected Telemetry Accessors (P1-7 Fix)

    private nonisolated func getPhysicalOrientation() -> CameraInterfaceOrientation {
        telemetryLock.lock()
        defer { telemetryLock.unlock() }
        return protectedPhysicalOrientation
    }

    private nonisolated func getCachedCapabilities() -> CameraCapabilityProfile {
        telemetryLock.lock()
        defer { telemetryLock.unlock() }
        return protectedCapabilities
    }

    private nonisolated func setCachedCapabilities(_ caps: CameraCapabilityProfile) {
        telemetryLock.lock()
        protectedCapabilities = caps
        telemetryLock.unlock()
    }

    private nonisolated func getMainCameraRawZoomFactor() -> Double {
        telemetryLock.lock()
        defer { telemetryLock.unlock() }
        return protectedMainCameraRawZoomFactor
    }

    private nonisolated func setMainCameraRawZoomFactor(_ zoom: Double) {
        telemetryLock.lock()
        protectedMainCameraRawZoomFactor = max(zoom, 1.0)
        telemetryLock.unlock()
    }

    // MARK: - Private Session Configuration (Runs on `sessionQueue`)

    private func configureAndStartOnSessionQueue() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.isPausedForOverlay = false
            if !self.isSessionConfigured {
                let success = self.configureSessionOnSessionQueue(position: self.cachedCameraPosition)
                guard success else { return }
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            let running = self.session.isRunning
            Task { @MainActor [weak self] in
                self?.isSessionRunning = running
            }
        }
    }

    private nonisolated func configureSessionOnSessionQueue(position: AVCaptureDevice.Position) -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        // Keep audio session under app control so SpeechCommandRecognizer does not kill camera video.
        session.automaticallyConfiguresApplicationAudioSession = false
        session.sessionPreset = .photo

        guard let device = discoverBestCameraDevice(position: position) else {
            publishErrorOnMain(CameraEngineError.noCameraAvailable.localizedDescription)
            return false
        }

        do {
            let input = try AVCaptureDeviceInput(device: device)
            if let existingInput = activeVideoInput {
                session.removeInput(existingInput)
            }
            guard session.canAddInput(input) else {
                publishErrorOnMain(CameraEngineError.configurationFailed("Cannot add video input.").localizedDescription)
                return false
            }
            session.addInput(input)
            activeVideoInput = input
            activeDevice = device
            rotationCoordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        } catch {
            publishErrorOnMain(CameraEngineError.configurationFailed(error.localizedDescription).localizedDescription)
            return false
        }

        // Video Data Output (60fps zero-copy CVPixelBuffer -> MetalPreviewRenderer + 5fps analysis)
        if !session.outputs.contains(videoOutput) {
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
            ]
            videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
            if session.canAddOutput(videoOutput) {
                session.addOutput(videoOutput)
            }
        }
        configureVideoConnectionOrientation()

        // Photo Output (Apple ProRAW / Bayer RAW / HEIF + Depth + Portrait & Semantic Mattes)
        if !session.outputs.contains(photoOutput) {
            if session.canAddOutput(photoOutput) {
                session.addOutput(photoOutput)
            }
        }
        configurePhotoOutputCapabilities(for: device)

        // Compute dynamic zoom coordinate anchor and initial 1.0x main lens zoom.
        let mainRawZoom = computeMainCameraRawZoomFactor(for: device)
        setMainCameraRawZoomFactor(mainRawZoom)
        if position == .back && mainRawZoom > 1.01 {
            do {
                try device.lockForConfiguration()
                let initialRaw = clampRawZoom(mainRawZoom, for: device)
                device.videoZoomFactor = initialRaw
                device.unlockForConfiguration()
            } catch {
                // Non-fatal; device retains default zoom factor.
            }
        }

        // Dynamically probe hardware capabilities (no hardcoded device model strings).
        let probedCapabilities = buildCapabilityProfile(for: device)
        setCachedCapabilities(probedCapabilities)

        // Configure iPhone 16 / 18 Pro Camera Control sliders & pickers inside this configuration block.
        cameraControlManager.configureControls(
            on: session,
            device: device,
            capabilities: probedCapabilities,
            pinnedPresets: cachedPinnedPresets,
            selectedPresetID: cachedSelectedPresetID,
            currentAperture: device.lensAperture,
            alreadyInConfiguration: true
        )

        attachKVOObservers(to: device)
        isSessionConfigured = true

        let initialTelemetry = snapshotHardwareTelemetry(from: device, capabilities: probedCapabilities)
        telemetryLock.lock()
        latestTelemetry = initialTelemetry
        telemetryLock.unlock()

        let effectiveFmt = resolveEffectiveCaptureFormat(requested: cachedCaptureFormat, device: device)
        let flashSupported = photoOutput.supportedFlashModes.contains(.on)
            || photoOutput.supportedFlashModes.contains(.auto)

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            self.capabilities = probedCapabilities
            self.telemetry = initialTelemetry
            self.effectiveCaptureFormat = effectiveFmt
            self.isFlashSupported = flashSupported
            if !probedCapabilities.supportsProRAW && self.captureFormat == .proRAW {
                self.captureFormat = .heif
            }
        }
        return true
    }

    private nonisolated func reconfigureDeviceOnSessionQueue(position: AVCaptureDevice.Position) {
        detachKVOObservers()
        _ = configureSessionOnSessionQueue(position: position)
        if !isPausedForOverlay && !session.isRunning {
            session.startRunning()
        }
        let running = session.isRunning
        Task { @MainActor [weak self] in
            self?.isSessionRunning = running
        }
    }

    /// Dynamic hardware discovery — never inspects device model identifier strings.
    private nonisolated func discoverBestCameraDevice(position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let preferredTypes: [AVCaptureDevice.DeviceType]
        if position == .back {
            preferredTypes = [
                .builtInTripleCamera,
                .builtInDualWideCamera,
                .builtInDualCamera,
                .builtInWideAngleCamera
            ]
        } else {
            preferredTypes = [
                .builtInTrueDepthCamera,
                .builtInWideAngleCamera
            ]
        }

        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: preferredTypes,
            mediaType: .video,
            position: position
        )
        for deviceType in preferredTypes {
            if let match = discovery.devices.first(where: { $0.deviceType == deviceType }) {
                return match
            }
        }
        return discovery.devices.first
    }

    /// Locks `videoOutput` permanently at `90°` Portrait (zero mid-session reconfiguration on phone rotation!)
    /// and initializes `photoOutput` fallback angle & mirroring inside session configuration.
    private nonisolated func configureVideoConnectionOrientation() {
        if let videoConnection = videoOutput.connection(with: .video),
           videoConnection.isVideoRotationAngleSupported(90.0) {
            videoConnection.videoRotationAngle = 90.0
        }

        if let photoConnection = photoOutput.connection(with: .video) {
            let fallbackAngle = Self.videoRotationAngle(
                for: getPhysicalOrientation(),
                position: cachedCameraPosition
            )
            if photoConnection.isVideoRotationAngleSupported(fallbackAngle) {
                photoConnection.videoRotationAngle = fallbackAngle
            } else if photoConnection.isVideoRotationAngleSupported(90.0) {
                photoConnection.videoRotationAngle = 90.0
            }
            if photoConnection.isVideoMirroringSupported {
                photoConnection.automaticallyAdjustsVideoMirroring = false
                photoConnection.isVideoMirrored = (cachedCameraPosition == .front && cachedMirrorFrontPhotos)
            }
        }
    }

    /// Computes exact clockwise `AVCaptureConnection.videoRotationAngle` for rear and front iPhone sensors
    /// across `.portrait`, `.landscapeRight` (Dynamic Island left / USB-C right), and `.landscapeLeft`.
    private nonisolated static func videoRotationAngle(
        for orientation: CameraInterfaceOrientation,
        position: AVCaptureDevice.Position
    ) -> CGFloat {
        switch (position, orientation) {
        case (.front, .portrait):
            return 90.0
        case (.front, .landscapeRight):
            return 180.0
        case (.front, .landscapeLeft):
            return 0.0
        case (_, .portrait):
            return 90.0
        case (_, .landscapeRight):
            return 0.0
        case (_, .landscapeLeft):
            return 180.0
        }
    }

    private nonisolated func configurePhotoOutputCapabilities(for device: AVCaptureDevice) {
        photoOutput.maxPhotoQualityPrioritization = .quality

        if let maxDim = device.activeFormat.supportedMaxPhotoDimensions.max(by: {
            Int64($0.width) * Int64($0.height) < Int64($1.width) * Int64($1.height)
        }) {
            photoOutput.maxPhotoDimensions = maxDim
        }

        // P0-4 fix: unconditionally sync `isAppleProRAWEnabled` so switching to a non-ProRAW front
        // camera never leaves `isAppleProRAWEnabled = true` on an unsupported device!
        photoOutput.isAppleProRAWEnabled = photoOutput.isAppleProRAWSupported

        if photoOutput.isDepthDataDeliverySupported {
            photoOutput.isDepthDataDeliveryEnabled = true
            photoOutput.isPortraitEffectsMatteDeliveryEnabled = photoOutput.isPortraitEffectsMatteDeliverySupported
            let dynamicSkyType = AVSemanticSegmentationMatte.MatteType(rawValue: "AVSemanticSegmentationMatteTypeSky")
            let desiredMattes: [AVSemanticSegmentationMatte.MatteType] = [.skin, .hair, .teeth, .glasses, dynamicSkyType]
            let supportedMattes = desiredMattes.filter {
                photoOutput.availableSemanticSegmentationMatteTypes.contains($0)
            }
            photoOutput.enabledSemanticSegmentationMatteTypes = supportedMattes
        } else {
            photoOutput.isDepthDataDeliveryEnabled = false
            photoOutput.isPortraitEffectsMatteDeliveryEnabled = false
            photoOutput.enabledSemanticSegmentationMatteTypes = []
        }
    }

    // MARK: - Dynamic Capability Probing (No Hardcoded Device Strings)

    private nonisolated func computeMainCameraRawZoomFactor(for device: AVCaptureDevice) -> Double {
        let constituents = device.constituentDevices
        let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors.map { $0.doubleValue }
        if constituents.first?.deviceType == .builtInUltraWideCamera, let firstSwitch = switchOvers.first, firstSwitch > 1.0 {
            return firstSwitch
        }
        return 1.0
    }

    private nonisolated func activeConstituentDevice(for device: AVCaptureDevice) -> AVCaptureDevice {
        if let primary = device.activePrimaryConstituent {
            return primary
        }
        let constituents = device.constituentDevices
        guard !constituents.isEmpty else { return device }
        let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors.map { $0.doubleValue }
        let rawZoom = Double(device.videoZoomFactor)
        var index = 0
        for factor in switchOvers where rawZoom >= factor - 0.01 {
            index += 1
        }
        return constituents[min(index, constituents.count - 1)]
    }

    private nonisolated func buildCapabilityProfile(for device: AVCaptureDevice) -> CameraCapabilityProfile {
        let format = device.activeFormat
        let activePhysical = activeConstituentDevice(for: device)
        let mainRawZoom = getMainCameraRawZoomFactor()

        let physicalApertureCaps = VariableApertureBridge.probeCapabilities(
            for: activePhysical,
            format: activePhysical.activeFormat
        )
        let allowVirtualFallback = device.constituentDevices.isEmpty
            || activePhysical.deviceType == .builtInWideAngleCamera
        let resolvedApertureCaps: VariableApertureCapabilities
        if physicalApertureCaps.isSupported {
            resolvedApertureCaps = physicalApertureCaps
        } else if allowVirtualFallback {
            let virtualApertureCaps = VariableApertureBridge.probeCapabilities(
                for: device,
                format: format
            )
            resolvedApertureCaps = virtualApertureCaps.isSupported ? virtualApertureCaps : physicalApertureCaps
        } else {
            resolvedApertureCaps = physicalApertureCaps
        }

        let zoomFactors = deriveAvailableDisplayZoomFactors(for: device, mainRawZoom: mainRawZoom)

        let minDurationSec = max(1e-6, format.minExposureDuration.seconds.isFinite ? format.minExposureDuration.seconds : (1.0 / 80_000.0))
        let rawMaxDurationSec = format.maxExposureDuration.seconds.isFinite ? format.maxExposureDuration.seconds : 1.0
        let handheldMaxDurationSec = min(max(rawMaxDurationSec, minDurationSec), 1.0)

        let hasOIS = activePhysical.deviceType != .builtInUltraWideCamera
            && activePhysical.position == .back

        let baseFocalMM = estimateMainEquivalentFocalLengthMM(for: device)

        return CameraCapabilityProfile.fromDynamicProbe(
            deviceClass: "\(device.localizedName) [\(activePhysical.deviceType.rawValue)]",
            availableZoomFactors: zoomFactors,
            minISO: format.minISO,
            maxISO: format.maxISO,
            minShutterSeconds: minDurationSec,
            maxShutterSeconds: handheldMaxDurationSec,
            minExposureTargetBias: device.minExposureTargetBias,
            maxExposureTargetBias: device.maxExposureTargetBias,
            maxWhiteBalanceGain: max(device.maxWhiteBalanceGain, 1.0),
            minLensAperture: resolvedApertureCaps.minAperture,
            maxLensAperture: resolvedApertureCaps.maxAperture,
            currentLensAperture: resolvedApertureCaps.currentAperture,
            supportsCustomApertureExposure: resolvedApertureCaps.isSupported,
            probedApertureStops: resolvedApertureCaps.supportedStops,
            supportsProRAW: photoOutput.isAppleProRAWSupported,
            hasOpticalImageStabilization: hasOIS,
            baseEquivalentFocalLengthMM: baseFocalMM
        )
    }

    private nonisolated func deriveAvailableDisplayZoomFactors(
        for device: AVCaptureDevice,
        mainRawZoom: Double
    ) -> [Double] {
        let constituents = device.constituentDevices
        let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors.map { $0.doubleValue }
        // P0-2 fix: bound zoom stops strictly by `maxAvailableVideoZoomFactor` (which drops when depth is enabled).
        let maxRawZoom = min(
            Double(device.maxAvailableVideoZoomFactor),
            Double(device.activeFormat.videoMaxZoomFactor),
            mainRawZoom * 16.0
        )
        let minRawZoom = Double(device.minAvailableVideoZoomFactor)
        let maxDisplayZoom = max(1.0, maxRawZoom / mainRawZoom)
        let minDisplayZoom = min(1.0, minRawZoom / mainRawZoom)

        let maxPhotoPixels = device.activeFormat.supportedMaxPhotoDimensions
            .map { Int64($0.width) * Int64($0.height) }
            .max() ?? 0
        let supports48MPInSensorCrop = maxPhotoPixels >= 40_000_000

        var stops: [Double] = []

        if constituents.first?.deviceType == .builtInUltraWideCamera {
            let uwDisplay = (1.0 / mainRawZoom * 10.0).rounded() / 10.0
            stops.append(uwDisplay)
        }

        stops.append(1.0)

        if (supports48MPInSensorCrop || maxDisplayZoom >= 2.0) && 2.0 <= maxDisplayZoom + 0.01 {
            stops.append(2.0)
        }

        let teleSwitchStartIndex = (constituents.first?.deviceType == .builtInUltraWideCamera) ? 1 : 0
        if switchOvers.count > teleSwitchStartIndex {
            for rawFactor in switchOvers[teleSwitchStartIndex...] {
                let teleDisplay = ((rawFactor / mainRawZoom) * 10.0).rounded() / 10.0
                if teleDisplay > 1.0 && teleDisplay <= maxDisplayZoom + 0.01 {
                    stops.append(teleDisplay)
                    let doubleTele = teleDisplay * 2.0
                    if supports48MPInSensorCrop && doubleTele <= maxDisplayZoom + 0.01 {
                        stops.append(doubleTele)
                    }
                }
            }
        }

        let clampedSorted = stops
            .map { min(max($0, minDisplayZoom), maxDisplayZoom) }
            .sorted()

        var unique: [Double] = []
        for zoom in clampedSorted {
            if let last = unique.last, abs(zoom - last) < 0.05 {
                continue
            }
            unique.append(zoom)
        }
        return unique.isEmpty ? [1.0] : unique
    }

    private nonisolated func estimateMainEquivalentFocalLengthMM(for device: AVCaptureDevice) -> Double {
        let wideDevice = device.constituentDevices.first(where: { $0.deviceType == .builtInWideAngleCamera }) ?? device
        let fovDegrees = Double(wideDevice.activeFormat.videoFieldOfView)
        guard fovDegrees.isFinite, fovDegrees > 10.0, fovDegrees < 130.0 else {
            return 24.0
        }
        let radians = fovDegrees * .pi / 180.0
        let focal = 36.0 / (2.0 * tan(radians * 0.5))
        return min(max(focal.rounded(), 18.0), 35.0)
    }

    // MARK: - Atomic Hardware Application (`sessionQueue`)

    private nonisolated func solveAndApplyOnSessionQueue(command: HardwareControlCommand) -> SolvedHardwarePlan {
        guard let device = activeDevice else {
            return ExposureSolver.solve(
                command: command,
                telemetry: currentTelemetrySnapshot(),
                capabilities: getCachedCapabilities()
            )
        }

        let currentCaps = buildCapabilityProfile(for: device)
        setCachedCapabilities(currentCaps)
        let currentTelemetry = snapshotHardwareTelemetry(from: device, capabilities: currentCaps)

        let plan = ExposureSolver.solve(
            command: command,
            telemetry: currentTelemetry,
            capabilities: currentCaps
        )

        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }

            // 1. Zoom factor (P0-2 fix: cancel active ramp + clamp against maxAvailableVideoZoomFactor;
            //    use smooth animated ramp on larger focal-length jumps such as AI Smart Zoom 1x -> 2x).
            if let targetDisplayZoom = plan.zoomFactor {
                let rawZoom = clampRawZoom(targetDisplayZoom * getMainCameraRawZoomFactor(), for: device)
                let zoomDelta = abs(Double(device.videoZoomFactor) - Double(rawZoom))
                if zoomDelta > 0.01 {
                    if device.isRampingVideoZoom {
                        device.cancelVideoZoomRamp()
                    }
                    if zoomDelta > 0.15 {
                        device.ramp(toVideoZoomFactor: rawZoom, withRate: 8.0)
                    } else {
                        device.videoZoomFactor = rawZoom
                    }
                }
            }

            // 2. Focus point or manual lens position (map upright AI focusPoint -> Portrait-locked sensor coords!).
            if let lensPosition = plan.focusLensPosition,
               device.isLockingFocusWithCustomLensPositionSupported {
                let clampedPos = min(max(lensPosition, 0.0), 1.0)
                device.setFocusModeLocked(lensPosition: clampedPos, completionHandler: nil)
            } else if let focusPoint = plan.focusPoint, device.isFocusPointOfInterestSupported {
                let portraitFocus = MotionMath.uprightNormalizedPointToPortrait(
                    focusPoint,
                    orientation: getPhysicalOrientation()
                )
                let devicePoint = convertViewPointToDevicePoint(portraitFocus.cgPoint)
                device.focusPointOfInterest = devicePoint
                if device.isFocusModeSupported(.autoFocus) {
                    device.focusMode = .autoFocus
                }
                if !cachedAEAFUserLocked {
                    device.isSubjectAreaChangeMonitoringEnabled = true
                }
            }

            // 3. Exposure mode (Auto + EV bias OR Custom Shutter + ISO + optional Physical Variable Aperture)
            switch plan.exposure {
            case .continuousAuto(let evBias):
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                let clampedBias = min(max(evBias, device.minExposureTargetBias), device.maxExposureTargetBias)
                device.setExposureTargetBias(clampedBias, completionHandler: nil)

            case .custom(let shutterSeconds, let iso, let physicalAperture):
                let targetCMTime = CMTime(seconds: shutterSeconds, preferredTimescale: 1_000_000_000)
                let clampedTime = VariableApertureBridge.clampedDuration(targetCMTime, for: device.activeFormat)
                let clampedISO = VariableApertureBridge.clampedISO(iso, for: device.activeFormat)

                VariableApertureBridge.applyCustomExposure(
                    on: device,
                    lensAperture: physicalAperture,
                    duration: clampedTime,
                    iso: clampedISO,
                    completionHandler: nil
                )
            }

            // 4. White balance lock (P0-5 fix: check `isLockingWhiteBalanceWithCustomDeviceGainsSupported`
            //    and `maxWhiteBalanceGain >= 1.0` before computing/locking custom gains!)
            if let wb = plan.whiteBalance,
               device.isWhiteBalanceModeSupported(.locked),
               device.isLockingWhiteBalanceWithCustomDeviceGainsSupported,
               device.maxWhiteBalanceGain >= 1.0 {
                let tempTint = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(
                    temperature: wb.kelvin,
                    tint: wb.tint
                )
                let rawGains = device.deviceWhiteBalanceGains(for: tempTint)
                let safeGains = clampedWhiteBalanceGains(rawGains, maxGain: device.maxWhiteBalanceGain)
                device.setWhiteBalanceModeLocked(with: safeGains, completionHandler: nil)
            }
        } catch {
            publishErrorOnMain("写入相机硬件参数失败：\(error.localizedDescription)")
        }

        cachedVirtualBlurRadius = plan.virtualBlurRadius

        telemetryLock.lock()
        if case .custom = plan.exposure {
            lockedBaselineMeanLuma = latestHistogram.meanLuma > 0 ? latestHistogram.meanLuma : currentTelemetry.meanLuma
            lockedIsManualExposure = true
        } else {
            lockedBaselineMeanLuma = nil
            lockedIsManualExposure = false
        }
        telemetryLock.unlock()

        refreshCapabilitiesIfNeededOnSessionQueue(for: device)
        refreshEffectiveCaptureFormatOnSessionQueue()
        return plan
    }

    private nonisolated func applyDisplayZoomLocked(
        _ displayZoom: Double,
        on device: AVCaptureDevice,
        animated: Bool
    ) {
        let rawZoom = clampRawZoom(displayZoom * getMainCameraRawZoomFactor(), for: device)
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            // P0-2 fix: always cancel any in-flight zoom ramp before ramping or assigning videoZoomFactor.
            if device.isRampingVideoZoom {
                device.cancelVideoZoomRamp()
            }
            if animated && abs(Double(device.videoZoomFactor) - Double(rawZoom)) > 0.15 {
                device.ramp(toVideoZoomFactor: rawZoom, withRate: 8.0)
            } else {
                device.videoZoomFactor = rawZoom
            }

            // P0-1 fix: zooming to a new focal length should restore continuous auto-focus unless user explicitly locked AE/AF.
            if !cachedAEAFUserLocked,
               device.focusMode != .continuousAutoFocus,
               device.isFocusModeSupported(.continuousAutoFocus) {
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5)
                }
                device.focusMode = .continuousAutoFocus
                device.isSubjectAreaChangeMonitoringEnabled = false
            }
        } catch {
            publishErrorOnMain("调节变焦失败：\(error.localizedDescription)")
        }
        refreshCapabilitiesIfNeededOnSessionQueue(for: device)
        refreshEffectiveCaptureFormatOnSessionQueue()
    }

    /// P0-2 fix: clamps raw zoom strictly inside `[minAvailableVideoZoomFactor, min(maxAvailableVideoZoomFactor, activeFormat.videoMaxZoomFactor)]`.
    private nonisolated func clampRawZoom(_ rawZoom: Double, for device: AVCaptureDevice) -> CGFloat {
        let minZoom = Double(device.minAvailableVideoZoomFactor)
        let maxZoom = min(
            Double(device.maxAvailableVideoZoomFactor),
            Double(device.activeFormat.videoMaxZoomFactor),
            getMainCameraRawZoomFactor() * 16.0
        )
        let upper = max(minZoom, maxZoom)
        guard rawZoom.isFinite else { return CGFloat(minZoom) }
        return CGFloat(min(max(rawZoom, minZoom), upper))
    }

    private nonisolated func clampedWhiteBalanceGains(
        _ gains: AVCaptureDevice.WhiteBalanceGains,
        maxGain: Float
    ) -> AVCaptureDevice.WhiteBalanceGains {
        let upper = maxGain.isFinite ? max(1.0, maxGain) : 4.0
        func clamp(_ value: Float) -> Float {
            guard value.isFinite else { return 1.0 }
            return min(max(value, 1.0), upper)
        }
        return AVCaptureDevice.WhiteBalanceGains(
            redGain: clamp(gains.redGain),
            greenGain: clamp(gains.greenGain),
            blueGain: clamp(gains.blueGain)
        )
    }

    /// Maps normalized Portrait (`90°`-locked) viewfinder image coordinates (top-left origin)
    /// directly into native landscape sensor coordinates for both rear & front cameras.
    private nonisolated func convertViewPointToDevicePoint(_ viewPoint: CGPoint) -> CGPoint {
        let x = min(max(viewPoint.x, 0.0), 1.0)
        let y = min(max(viewPoint.y, 0.0), 1.0)
        // Undo horizontal preview mirroring on front camera before inverting permanent 90° Portrait rotation.
        let u = (cachedCameraPosition == .front) ? (1.0 - x) : x
        let v = y
        return CGPoint(x: v, y: 1.0 - u)
    }

    // MARK: - Single Photo Capture Plumbing

    private func performSinglePhotoCapture(forceFastHEIFForBurst: Bool = false) async throws -> CapturedPhoto {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async { [weak self] in
                guard let self = self else {
                    continuation.resume(throwing: CameraEngineError.sessionNotRunning)
                    return
                }
                guard self.session.isRunning, let device = self.activeDevice else {
                    continuation.resume(throwing: CameraEngineError.sessionNotRunning)
                    return
                }

                let desiredFormat: CapturePhotoFormat = forceFastHEIFForBurst ? .heif : self.cachedCaptureFormat
                let settingsResult = self.makePhotoSettings(
                    for: desiredFormat,
                    device: device,
                    allowFlash: !forceFastHEIFForBurst
                )
                let settings = settingsResult.settings

                let physicalOrient = self.getPhysicalOrientation()

                // P1-5 & V2.3 Portrait-Lock-Immune Capture: prefer RotationCoordinator's hardware-exact gravity
                // capture angle, falling back to physical gravity orientation, and safely mirror front captures!
                if let photoConnection = self.photoOutput.connection(with: .video) {
                    let fallbackAngle = Self.videoRotationAngle(
                        for: physicalOrient,
                        position: self.cachedCameraPosition
                    )
                    let targetAngle = self.rotationCoordinator?.videoRotationAngleForHorizonLevelCapture ?? fallbackAngle
                    if photoConnection.isVideoRotationAngleSupported(targetAngle) {
                        photoConnection.videoRotationAngle = targetAngle
                    } else if photoConnection.isVideoRotationAngleSupported(fallbackAngle) {
                        photoConnection.videoRotationAngle = fallbackAngle
                    }
                    if photoConnection.isVideoMirroringSupported {
                        photoConnection.automaticallyAdjustsVideoMirroring = false
                        photoConnection.isVideoMirrored = (self.cachedCameraPosition == .front && self.cachedMirrorFrontPhotos)
                    }
                }

                let caps = self.buildCapabilityProfile(for: device)
                let telemetrySnapshot = self.snapshotHardwareTelemetry(from: device, capabilities: caps)

                var captureRecipe = self.cachedRecipe
                if self.cachedCaptureAspectRatio != .ratio4x3 {
                    captureRecipe.geometry.aspectRatio = self.cachedCaptureAspectRatio.exportAspectRatioPreset(
                        for: physicalOrient
                    )
                }

                let engine = self
                let adapter = PhotoCaptureDelegateAdapter(
                    uniqueID: settings.uniqueID,
                    requestedRAW: settingsResult.isRAW,
                    requestedProRAW: settingsResult.isProRAW,
                    gradingEngine: engine.gradingEngine,
                    telemetrySnapshot: telemetrySnapshot,
                    capabilitySnapshot: caps,
                    recipeSnapshot: captureRecipe,
                    virtualBlurSnapshot: engine.cachedVirtualBlurRadius
                ) { [weak engine] finishedID, result in
                    if let activeEngine = engine {
                        activeEngine.sessionQueue.async {
                            activeEngine.inFlightPhotoCaptures.removeValue(forKey: finishedID)
                        }
                    }
                    continuation.resume(with: result)
                }

                engine.inFlightPhotoCaptures[settings.uniqueID] = adapter
                engine.photoOutput.capturePhoto(with: settings, delegate: adapter)
            }
        }
    }

    private nonisolated func resolveEffectiveCaptureFormat(
        requested: CapturePhotoFormat,
        device: AVCaptureDevice
    ) -> CapturePhotoFormat {
        if requested == .proRAW,
           photoOutput.isAppleProRAWEnabled,
           photoOutput.availableRawPhotoPixelFormatTypes.contains(where: {
               AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
           }) {
            return .proRAW
        }

        let isAtNativeRawZoom = abs(Double(device.videoZoomFactor) - 1.0) < 0.001
        if requested == .raw,
           isAtNativeRawZoom,
           photoOutput.availableRawPhotoPixelFormatTypes.contains(where: {
               AVCapturePhotoOutput.isBayerRAWPixelFormat($0)
           }) {
            return .raw
        }

        return .heif
    }

    private nonisolated func refreshEffectiveCaptureFormatOnSessionQueue() {
        guard let device = activeDevice else { return }
        let resolved = resolveEffectiveCaptureFormat(requested: cachedCaptureFormat, device: device)
        Task { @MainActor [weak self] in
            if self?.effectiveCaptureFormat != resolved {
                self?.effectiveCaptureFormat = resolved
            }
        }
    }

    private nonisolated func makePhotoSettings(
        for format: CapturePhotoFormat,
        device: AVCaptureDevice,
        allowFlash: Bool = true
    ) -> (settings: AVCapturePhotoSettings, isRAW: Bool, isProRAW: Bool) {
        let supportedDimensions = device.activeFormat.supportedMaxPhotoDimensions
        let isMaxPhotoDimValid = supportedDimensions.contains(where: {
            $0.width == photoOutput.maxPhotoDimensions.width
                && $0.height == photoOutput.maxPhotoDimensions.height
        })

        // 1. Apple ProRAW (iPhone 18 Pro)
        if format == .proRAW,
           photoOutput.isAppleProRAWEnabled,
           let proRAWFormat = photoOutput.availableRawPhotoPixelFormatTypes.first(where: {
               AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
           }) {
            let settings = AVCapturePhotoSettings(rawPixelFormatType: proRAWFormat)
            settings.photoQualityPrioritization = .quality
            if isMaxPhotoDimValid {
                settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
            }
            applyConfiguredFlashMode(to: settings, allowFlash: allowFlash)
            attachThumbnailPreviewFormat(to: settings)
            return (settings, true, true)
        }

        // 2. Bayer RAW (iPhone 16 / fallback): requires `.speed` AND raw videoZoomFactor == 1.0.
        let isAtNativeRawZoom = abs(Double(device.videoZoomFactor) - 1.0) < 0.001
        if format == .raw,
           isAtNativeRawZoom,
           let bayerRAWFormat = photoOutput.availableRawPhotoPixelFormatTypes.first(where: {
               AVCapturePhotoOutput.isBayerRAWPixelFormat($0)
           }) {
            let settings = AVCapturePhotoSettings(rawPixelFormatType: bayerRAWFormat)
            settings.photoQualityPrioritization = .speed
            applyConfiguredFlashMode(to: settings, allowFlash: allowFlash)
            attachThumbnailPreviewFormat(to: settings)
            return (settings, true, false)
        }

        // 3. Processed High-Efficiency HEIF (supports Depth + Portrait & Semantic Mattes)
        let settings: AVCapturePhotoSettings
        if photoOutput.availablePhotoCodecTypes.contains(.hevc) {
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
        } else {
            settings = AVCapturePhotoSettings()
        }

        settings.photoQualityPrioritization = .quality
        applyConfiguredFlashMode(to: settings, allowFlash: allowFlash)
        attachThumbnailPreviewFormat(to: settings)

        if photoOutput.isDepthDataDeliveryEnabled {
            settings.isDepthDataDeliveryEnabled = true
            settings.embedsDepthDataInPhoto = true
            if photoOutput.isPortraitEffectsMatteDeliveryEnabled {
                settings.isPortraitEffectsMatteDeliveryEnabled = true
                settings.embedsPortraitEffectsMatteInPhoto = true
            }
            if !photoOutput.enabledSemanticSegmentationMatteTypes.isEmpty {
                settings.enabledSemanticSegmentationMatteTypes = photoOutput.enabledSemanticSegmentationMatteTypes
                settings.embedsSemanticSegmentationMattesInPhoto = true
            }
        } else if isMaxPhotoDimValid {
            settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
        }

        return (settings, false, false)
    }

    private nonisolated func applyConfiguredFlashMode(
        to settings: AVCapturePhotoSettings,
        allowFlash: Bool
    ) {
        let desired: AVCaptureDevice.FlashMode = allowFlash ? cachedFlashMode.avFlashMode : .off
        if photoOutput.supportedFlashModes.contains(desired) {
            settings.flashMode = desired
        } else if photoOutput.supportedFlashModes.contains(.off) {
            settings.flashMode = .off
        }
    }

    private nonisolated func attachThumbnailPreviewFormat(to settings: AVCapturePhotoSettings) {
        if let previewType = settings.availablePreviewPhotoPixelFormatTypes.first {
            settings.previewPhotoFormat = [
                kCVPixelBufferPixelFormatTypeKey as String: previewType,
                kCVPixelBufferWidthKey as String: 1024,
                kCVPixelBufferHeightKey as String: 1024
            ]
        }
    }

    // MARK: - Live Hardware KVO Telemetry

    private nonisolated func attachKVOObservers(to device: AVCaptureDevice) {
        detachKVOObservers()

        let handleUpdate: @Sendable (AVCaptureDevice) -> Void = { [weak self] dev in
            self?.handleDeviceTelemetryMutation(dev)
        }

        kvoObservations = [
            device.observe(\.iso, options: [.new]) { dev, _ in handleUpdate(dev) },
            device.observe(\.exposureDuration, options: [.new]) { dev, _ in handleUpdate(dev) },
            device.observe(\.lensAperture, options: [.new]) { dev, _ in handleUpdate(dev) },
            device.observe(\.exposureTargetBias, options: [.new]) { dev, _ in handleUpdate(dev) },
            device.observe(\.exposureTargetOffset, options: [.new]) { dev, _ in handleUpdate(dev) },
            device.observe(\.videoZoomFactor, options: [.new]) { [weak self] dev, _ in
                if let self = self {
                    self.sessionQueue.async { [weak self] in
                        guard let self = self, self.cachedCaptureFormat == .raw else { return }
                        self.refreshEffectiveCaptureFormatOnSessionQueue()
                    }
                }
                handleUpdate(dev)
            },
            device.observe(\.deviceWhiteBalanceGains, options: [.new]) { dev, _ in handleUpdate(dev) },
            device.observe(\.lensPosition, options: [.new]) { dev, _ in handleUpdate(dev) },
            device.observe(\.activePrimaryConstituent, options: [.new]) { [weak self] dev, _ in
                self?.sessionQueue.async { [weak self] in
                    self?.refreshCapabilitiesIfNeededOnSessionQueue(for: dev)
                    self?.refreshEffectiveCaptureFormatOnSessionQueue()
                }
                handleUpdate(dev)
            }
        ]
    }

    private nonisolated func detachKVOObservers() {
        for observation in kvoObservations {
            observation.invalidate()
        }
        kvoObservations.removeAll()
    }

    private nonisolated func refreshCapabilitiesIfNeededOnSessionQueue(for device: AVCaptureDevice) {
        guard isSessionConfigured else { return }
        let updated = buildCapabilityProfile(for: device)
        let current = getCachedCapabilities()
        if updated != current {
            setCachedCapabilities(updated)
            cameraControlManager.updateApertureCapabilities(
                updated,
                on: session,
                currentAperture: device.lensAperture
            )
            Task { @MainActor [weak self] in
                self?.capabilities = updated
            }
        }
    }

    private nonisolated func handleDeviceTelemetryMutation(_ device: AVCaptureDevice) {
        let now = ProcessInfo.processInfo.systemUptime
        telemetryLock.lock()
        let shouldPublish = (now - lastTelemetryPublishTime) >= Self.telemetryPublishIntervalSeconds
        guard shouldPublish else {
            telemetryLock.unlock()
            return
        }
        lastTelemetryPublishTime = now
        let hist = latestHistogram
        let caps = protectedCapabilities
        telemetryLock.unlock()

        let snapshot = snapshotHardwareTelemetry(
            from: device,
            capabilities: caps,
            histogram: hist
        )

        telemetryLock.lock()
        latestTelemetry = snapshot
        let manualLocked = lockedIsManualExposure
        let baselineLuma = lockedBaselineMeanLuma
        telemetryLock.unlock()

        let ambientShifted = computeAmbientLightShift(
            manualLocked: manualLocked,
            baselineLuma: baselineLuma,
            currentLuma: hist.meanLuma,
            exposureOffset: snapshot.exposureTargetOffset
        )

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            if self.telemetry != snapshot {
                self.telemetry = snapshot
            }
            if ambientShifted && self.isSilentAutoRecoveryEnabled {
                if self.isAmbientLightChangedWarning {
                    self.isAmbientLightChangedWarning = false
                }
                self.triggerSilentAmbientRecoveryIfNeeded()
            } else if self.isAmbientLightChangedWarning != ambientShifted {
                self.isAmbientLightChangedWarning = ambientShifted
            }
        }
    }

    private nonisolated func snapshotHardwareTelemetry(
        from device: AVCaptureDevice,
        capabilities: CameraCapabilityProfile,
        histogram: HistogramStats? = nil
    ) -> CameraTelemetry {
        let hist: HistogramStats
        let mainRawZoom: Double
        telemetryLock.lock()
        hist = histogram ?? latestHistogram
        mainRawZoom = protectedMainCameraRawZoomFactor
        telemetryLock.unlock()

        // P0-5 fix: guard `maxWhiteBalanceGain >= 1.0` before calling `temperatureAndTintValues(for:)`.
        let kelvinValue: Float
        let tintValue: Float
        let maxWBGain = device.maxWhiteBalanceGain
        if maxWBGain.isFinite && maxWBGain >= 1.0 {
            let safeGains = clampedWhiteBalanceGains(
                device.deviceWhiteBalanceGains,
                maxGain: maxWBGain
            )
            let tempTint = device.temperatureAndTintValues(for: safeGains)
            kelvinValue = tempTint.temperature
            tintValue = tempTint.tint
        } else {
            kelvinValue = 5500.0
            tintValue = 0.0
        }

        let rawZoom = Double(device.videoZoomFactor)
        let displayZoom = max(0.5, rawZoom / max(mainRawZoom, 1.0))
        let focalMM = max(10, Int((capabilities.baseEquivalentFocalLengthMM * displayZoom).rounded()))
        let durationSec = device.exposureDuration.seconds

        return CameraTelemetry(
            iso: device.iso,
            shutterSeconds: (durationSec.isFinite && durationSec > 0) ? durationSec : (1.0 / 60.0),
            aperture: device.lensAperture,
            evBias: device.exposureTargetBias,
            exposureTargetOffset: device.exposureTargetOffset,
            zoomFactor: displayZoom,
            equivalentFocalLengthMM: focalMM,
            kelvin: kelvinValue,
            tint: tintValue,
            focusLensPosition: device.lensPosition,
            highlightClipPct: hist.highlightClipPct,
            shadowClipPct: hist.shadowClipPct,
            meanLuma: hist.meanLuma
        )
    }

    private nonisolated func currentTelemetrySnapshot() -> CameraTelemetry {
        telemetryLock.lock()
        defer { telemetryLock.unlock() }
        return latestTelemetry
    }

    /// Detects ambient brightness shift > 2.5 EV while AI exposure override is locked (#43 silent recovery).
    private nonisolated func computeAmbientLightShift(
        manualLocked: Bool,
        baselineLuma: Float?,
        currentLuma: Float,
        exposureOffset: Float
    ) -> Bool {
        guard manualLocked else { return false }
        if abs(exposureOffset) >= 2.5 {
            return true
        }
        if let base = baselineLuma, base > 0.02, currentLuma > 0.02 {
            let evShift = abs(log2(Double(currentLuma) / Double(base)))
            return evShift >= 2.5
        }
        return false
    }

    // MARK: - Control Manager, Thermal & Interruption Coordination

    private func configureControlManagerCallbacks() {
        cameraControlManager.onApertureStopSelected = { [weak self] stop in
            Task { @MainActor [weak self] in
                self?.setPhysicalAperture(stop)
            }
        }
        cameraControlManager.onPresetSelected = { [weak self] preset in
            Task { @MainActor [weak self] in
                self?.applyPreset(preset)
            }
        }
        cameraControlManager.onFullscreenAppearanceChanged = { [weak self] isFullscreen in
            Task { @MainActor [weak self] in
                self?.isCameraControlsFullscreen = isFullscreen
            }
        }
    }

    private func registerSystemNotifications() {
        let center = NotificationCenter.default

        let thermalToken = center.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleThermalStateChange(ProcessInfo.processInfo.thermalState)
            }
        }

        let interruptedToken = center.addObserver(
            forName: NSNotification.Name.AVCaptureSessionWasInterrupted,
            object: session,
            queue: .main
        ) { [weak self] notification in
            let reasonRaw = notification.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
            let reason = reasonRaw.flatMap { AVCaptureSession.InterruptionReason(rawValue: $0) }
            Task { @MainActor [weak self] in
                self?.handleSessionInterrupted(reason: reason)
            }
        }

        let endedToken = center.addObserver(
            forName: NSNotification.Name.AVCaptureSessionInterruptionEnded,
            object: session,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isSessionInterrupted = false
                self?.interruptionMessage = nil
                self?.restartSessionIfNeeded()
            }
        }

        let runtimeErrorToken = center.addObserver(
            forName: NSNotification.Name.AVCaptureSessionRuntimeError,
            object: session,
            queue: .main
        ) { [weak self] notification in
            let error = notification.userInfo?[AVCaptureSessionErrorKey] as? AVError
            Task { @MainActor [weak self] in
                self?.handleSessionRuntimeError(error)
            }
        }

        #if os(iOS)
        let subjectAreaDidChangeName = AVCaptureDevice.subjectAreaDidChangeNotification
        #else
        let subjectAreaDidChangeName = Notification.Name("AVCaptureDeviceSubjectAreaDidChangeNotification")
        #endif
        let subjectAreaToken = center.addObserver(
            forName: subjectAreaDidChangeName,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self = self else { return }
            self.sessionQueue.async { [weak self] in
                guard let self = self, !self.cachedAEAFUserLocked else { return }
                self.telemetryLock.lock()
                let manualExp = self.lockedIsManualExposure
                self.telemetryLock.unlock()
                self.resetFocusAndExposureToContinuousAutoOnSessionQueue(
                    resetFocus: true,
                    resetExposure: !manualExp
                )
            }
        }

        #if canImport(UIKit)
        let willResignName = UIApplication.willResignActiveNotification
        let didBackgroundName = UIApplication.didEnterBackgroundNotification
        let didBecomeActiveName = UIApplication.didBecomeActiveNotification
        #else
        let willResignName = Notification.Name("UIApplicationWillResignActiveNotification")
        let didBackgroundName = Notification.Name("UIApplicationDidEnterBackgroundNotification")
        let didBecomeActiveName = Notification.Name("UIApplicationDidBecomeActiveNotification")
        #endif

        let willResignToken = center.addObserver(
            forName: willResignName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.analysisLock.lock()
            self.isAppActiveForAnalysis = false
            self.analysisLock.unlock()
        }

        let didBackgroundToken = center.addObserver(
            forName: didBackgroundName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.analysisLock.lock()
            self.isAppActiveForAnalysis = false
            self.analysisLock.unlock()
        }

        let didBecomeActiveToken = center.addObserver(
            forName: didBecomeActiveName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.analysisLock.lock()
            self.isAppActiveForAnalysis = true
            self.analysisLock.unlock()
        }

        notificationTokens = [
            thermalToken,
            interruptedToken,
            endedToken,
            runtimeErrorToken,
            subjectAreaToken,
            willResignToken,
            didBackgroundToken,
            didBecomeActiveToken
        ]
    }

    private func handleThermalStateChange(_ state: ProcessInfo.ThermalState) {
        let tier = ThermalDegradationLevel(thermalState: state)
        thermalState = state
        thermalDegradationLevel = tier
        shouldPauseAutoPatrol = tier >= .moderate
        isPreviewGradingSuspended = tier >= .severe

        analysisLock.lock()
        currentThermalTier = tier
        analysisLock.unlock()

        previewRenderer.updateGradingSuspended(isPreviewGradingSuspended)
        previewRenderer.updateVirtualApertureBlurRadius(tier >= .moderate ? 0.0 : virtualApertureBlurRadius)
        if tier >= .moderate {
            previewRenderer.updateMasks(nil)
        }
        updateLiveMaskDemand()
    }

    private func handleSessionInterrupted(reason: AVCaptureSession.InterruptionReason?) {
        isSessionInterrupted = true
        switch reason {
        case .audioDeviceInUseByAnotherClient, .videoDeviceInUseByAnotherClient:
            interruptionMessage = "摄像头当前正被其他应用占用"
        case .videoDeviceNotAvailableWithMultipleForegroundApps:
            interruptionMessage = "分屏模式下暂停相机预览"
        case .videoDeviceNotAvailableDueToSystemPressure:
            interruptionMessage = "设备温度较高，暂时暂停相机"
        case .videoDeviceNotAvailableInBackground:
            interruptionMessage = "应用已切到后台"
        default:
            interruptionMessage = "相机预览暂时中断，恢复后将继续"
        }
    }

    private func handleSessionRuntimeError(_ error: AVError?) {
        if let error = error {
            lastErrorMessage = "相机会话异常：\(error.localizedDescription)"
        }
        // P0-8 fix: on mediaServicesWereReset, rebuild AVCaptureSession inputs/outputs from scratch.
        #if os(iOS)
        let isMediaServicesReset = (error?.code == .mediaServicesWereReset)
        #else
        let isMediaServicesReset = (error?.errorCode == -11819)
        #endif
        if isMediaServicesReset {
            sessionQueue.async { [weak self] in
                guard let self = self else { return }
                self.detachKVOObservers()
                self.isSessionConfigured = false
                guard !self.isPausedForOverlay else { return }
                if self.configureSessionOnSessionQueue(position: self.cachedCameraPosition) {
                    self.session.startRunning()
                }
                let running = self.session.isRunning
                Task { @MainActor [weak self] in
                    self?.isSessionRunning = running
                    if running {
                        self?.isSessionInterrupted = false
                        self?.interruptionMessage = nil
                    }
                }
            }
            return
        }
        restartSessionIfNeeded()
    }

    private func restartSessionIfNeeded() {
        sessionQueue.async { [weak self] in
            guard let self = self, self.isSessionConfigured, !self.isPausedForOverlay else { return }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            let running = self.session.isRunning
            Task { @MainActor [weak self] in
                self?.isSessionRunning = running
            }
        }
    }

    private func updateLiveMaskDemand() {
        let local = activeEffectiveRecipe().local
        let needsMasks = thermalDegradationLevel == .none && (
            virtualApertureBlurRadius > 0.1
            || local.backgroundBlurRadius > 0.1
            || abs(local.subjectExposure) > 0.01
            || abs(local.subjectWarmth) > 5.0
            || abs(local.backgroundExposure) > 0.01
        )

        analysisLock.lock()
        shouldRunLiveMasks = needsMasks
        analysisLock.unlock()

        if !needsMasks {
            previewRenderer.updateMasks(nil)
        }
    }

    private nonisolated func publishErrorOnMain(_ message: String) {
        Task { @MainActor [weak self] in
            self?.lastErrorMessage = message
        }
    }
}

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate (60fps Preview + 5fps Analysis)

extension CameraEngine: AVCaptureVideoDataOutputSampleBufferDelegate {

    public nonisolated func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        // 1. Zero-copy 60fps handoff to MetalPreviewRenderer and latest frame buffer.
        latestFrameStore.store(pixelBuffer)
        previewRenderer.enqueueFrame(pixelBuffer)

        // 2. Throttled 5fps (2fps under moderate thermal load, disabled under severe/background/suspended) Histogram + Vision masks (#112 P0-B).
        let now = ProcessInfo.processInfo.systemUptime
        analysisLock.lock()
        let tier = currentThermalTier
        let minInterval: TimeInterval = (tier == .none) ? 0.20 : 0.50
        let runMasks = shouldRunLiveMasks && (tier == .none)
        let shouldDispatch = isAppActiveForAnalysis
            && !isAnalysisSuspendedFlag
            && (tier < .severe)
            && !isAnalysisInFlight
            && ((now - lastAnalysisTimestamp) >= minInterval)

        if shouldDispatch {
            isAnalysisInFlight = true
            lastAnalysisTimestamp = now
        }
        analysisLock.unlock()

        guard shouldDispatch else { return }

        let bufferBox = SendablePixelBufferBox(pixelBuffer: pixelBuffer)
        analysisQueue.async { [weak self] in
            guard let self = self else { return }
            defer {
                self.analysisLock.lock()
                self.isAnalysisInFlight = false
                self.analysisLock.unlock()
            }

            // Re-verify active foreground state immediately before GPU work to guarantee zero background Metal crashes (#112 P0-B).
            self.analysisLock.lock()
            let canRunGPUWork = self.isAppActiveForAnalysis && !self.isAnalysisSuspendedFlag && self.currentThermalTier < .severe
            self.analysisLock.unlock()
            guard canRunGPUWork else { return }

            let stats = autoreleasepool {
                self.histogramAnalyzer.analyze(pixelBuffer: bufferBox.pixelBuffer)
            }

            self.telemetryLock.lock()
            self.latestHistogram = stats
            let updatedTelemetry = CameraTelemetry(
                iso: self.latestTelemetry.iso,
                shutterSeconds: self.latestTelemetry.shutterSeconds,
                aperture: self.latestTelemetry.aperture,
                evBias: self.latestTelemetry.evBias,
                exposureTargetOffset: self.latestTelemetry.exposureTargetOffset,
                zoomFactor: self.latestTelemetry.zoomFactor,
                equivalentFocalLengthMM: self.latestTelemetry.equivalentFocalLengthMM,
                kelvin: self.latestTelemetry.kelvin,
                tint: self.latestTelemetry.tint,
                focusLensPosition: self.latestTelemetry.focusLensPosition,
                highlightClipPct: stats.highlightClipPct,
                shadowClipPct: stats.shadowClipPct,
                meanLuma: stats.meanLuma
            )
            self.latestTelemetry = updatedTelemetry
            let manualLocked = self.lockedIsManualExposure
            let baselineLuma = self.lockedBaselineMeanLuma
            self.telemetryLock.unlock()

            if runMasks {
                self.analysisLock.lock()
                let stillActiveForMasks = self.isAppActiveForAnalysis && !self.isAnalysisSuspendedFlag && self.currentThermalTier == .none
                self.analysisLock.unlock()
                if stillActiveForMasks {
                    let masks = autoreleasepool {
                        let ciImage = CIImage(cvPixelBuffer: bufferBox.pixelBuffer)
                        return self.visionMaskEngine.extractMasks(
                            from: ciImage,
                            mode: .automatic,
                            featherRadius: 3.0
                        )
                    }
                    self.previewRenderer.updateMasks(masks.isEmpty ? nil : masks)
                }
            }

            let ambientShifted = self.computeAmbientLightShift(
                manualLocked: manualLocked,
                baselineLuma: baselineLuma,
                currentLuma: stats.meanLuma,
                exposureOffset: updatedTelemetry.exposureTargetOffset
            )

            let publishNow = ProcessInfo.processInfo.systemUptime
            self.telemetryLock.lock()
            let shouldPublishTelemetry = (publishNow - self.lastTelemetryPublishTime) >= Self.telemetryPublishIntervalSeconds
            if shouldPublishTelemetry {
                self.lastTelemetryPublishTime = publishNow
            }
            self.telemetryLock.unlock()

            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.histogramStats = stats
                if shouldPublishTelemetry && self.telemetry != updatedTelemetry {
                    self.telemetry = updatedTelemetry
                }
                if ambientShifted && self.isSilentAutoRecoveryEnabled {
                    if self.isAmbientLightChangedWarning {
                        self.isAmbientLightChangedWarning = false
                    }
                    self.triggerSilentAmbientRecoveryIfNeeded()
                } else if self.isAmbientLightChangedWarning != ambientShifted {
                    self.isAmbientLightChangedWarning = ambientShifted
                }
            }
        }
    }
}
