@preconcurrency import AVFoundation
import Combine
import CoreGraphics
@preconcurrency import CoreImage
import CoreImage.CIFilterBuiltins
import CoreMedia
@preconcurrency import CoreVideo
import Foundation
import ImageIO
import LuminaCore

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

/// Capture encoding format selectable from the viewfinder top bar.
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
/// depth map, semantic segmentation mattes, and exact optical telemetry snapshot.
public struct CapturedPhoto: Identifiable, @unchecked Sendable {
    public let id: UUID
    public let capturedAt: Date
    public let imageData: Data
    public let isRAW: Bool
    public let isProRAW: Bool
    public let previewCGImage: CGImage?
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
        self.depthDataImage = depthDataImage
        self.semanticMasks = semanticMasks
        self.telemetry = telemetry
        self.capabilities = capabilities
        self.appliedRecipe = appliedRecipe
        self.virtualApertureBlurRadius = virtualApertureBlurRadius
    }
}

// MARK: - Thread-Safe Latest Frame Buffer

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
    private let telemetrySnapshot: CameraTelemetry
    private let capabilitySnapshot: CameraCapabilityProfile
    private let recipeSnapshot: ColorRecipe
    private let virtualBlurSnapshot: Double
    private let onComplete: (Int64, Result<CapturedPhoto, Error>) -> Void

    private var capturedData: Data?
    private var capturedIsRAW: Bool = false
    private var previewCGImage: CGImage?
    private var depthImage: CIImage?
    private var semanticMasks: SemanticMasks?
    private var captureError: Error?
    private var didFinish = false

    init(
        uniqueID: Int64,
        requestedRAW: Bool,
        requestedProRAW: Bool,
        telemetrySnapshot: CameraTelemetry,
        capabilitySnapshot: CameraCapabilityProfile,
        recipeSnapshot: ColorRecipe,
        virtualBlurSnapshot: Double,
        onComplete: @escaping (Int64, Result<CapturedPhoto, Error>) -> Void
    ) {
        self.uniqueID = uniqueID
        self.requestedRAW = requestedRAW
        self.requestedProRAW = requestedProRAW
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

        if let data = photo.fileDataRepresentation() {
            // Prefer RAW file bytes when requested RAW/ProRAW; retain processed fallback otherwise.
            if photo.isRawPhoto || capturedData == nil {
                capturedData = data
                capturedIsRAW = photo.isRawPhoto || requestedRAW
            }
        }

        if previewCGImage == nil {
            let preview: CGImage? = photo.previewCGImageRepresentation()
            if let preview = preview {
                previewCGImage = preview
            } else {
                let full: CGImage? = photo.cgImageRepresentation()
                previewCGImage = full
            }
        }

        let exifOrientation = Self.extractExifOrientation(from: photo)

        if let depthData = photo.depthData {
            depthImage = Self.extractNormalizedBlurDepthMap(
                from: depthData,
                exifOrientation: exifOrientation
            )
        }

        let extractedMasks = Self.extractSemanticMasks(
            from: photo,
            exifOrientation: exifOrientation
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

    /// Converts `AVDepthData` (disparity in diopters = 1/meters, which may exceed [0, 1] or contain NaNs)
    /// into an upright, EXIF-oriented, normalized `[0, 1]` blur weight map where near foreground subject = `0.0` (sharp)
    /// and far background = `1.0` (full blur) for `CIMaskedVariableBlur`.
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

        // Pass 1: Measure finite disparity min/max across the frame (ignoring NaN/Inf holes).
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

        // Pass 2: Normalize finite disparity to [0, 1] and invert so far background -> 1.0 (blur),
        // near foreground -> 0.0 (sharp), sanitizing any NaN/Inf pixels to 0.0.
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

    /// Extracts upright EXIF-oriented portrait effects matte and semantic segmentation mattes
    /// (skin / hair / optional sky) delivered by `AVCapturePhoto`.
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

        // Probe sky matte dynamically by raw identifier so we compile cleanly on iOS 18 SDK
        // and automatically capture sky mattes if advertised by newer iOS runtimes.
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
/// `camera.session.queue` (`.userInteractive`) for `AVCaptureSession` and a dedicated
/// `camera.video.queue` for 60fps zero-copy Metal preview and 5fps telemetry/Vision analysis.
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

    /// Live hardware capability profile probed dynamically from the active camera/lens.
    @Published public private(set) var capabilities: CameraCapabilityProfile = .iPhone16Main
    /// Live optical, exposure, WB, focus, and luminance clipping telemetry (~15Hz throttled).
    @Published public private(set) var telemetry: CameraTelemetry = .neutral
    /// Latest 5fps downsampled histogram statistics from `HistogramAnalyzer`.
    @Published public private(set) var histogramStats: HistogramStats = .empty

    /// Active exposure mode driven by user or AI Director.
    @Published public private(set) var activeExposureMode: ExposurePriorityMode = .autoWithBias
    /// True when AI Director or manual aperture/shutter/WB overrides are currently active.
    @Published public private(set) var isHardwareLockedByAI: Bool = false
    /// Most recently applied solved hardware plan (for diagnostics & HUD).
    @Published public private(set) var lastSolvedPlan: SolvedHardwarePlan?
    /// True when locked manual exposure experiences a large ambient brightness shift (> 3 EV).
    @Published public private(set) var isAmbientLightChangedWarning: Bool = false

    /// Active photo output capture format (HEIF / Bayer RAW / Apple ProRAW).
    @Published public private(set) var captureFormat: CapturePhotoFormat = .heif
    /// Active real-time color grading recipe rendered at 60fps in `MetalPreviewView`.
    @Published public private(set) var activeRecipe: ColorRecipe = .identity
    /// Currently selected preset ID synchronized with viewfinder strip & Camera Control.
    @Published public private(set) var activePresetID: UUID?
    /// Virtual depth/mask bokeh radius routed by `ExposureSolver` on fixed-aperture lenses.
    @Published public private(set) var virtualApertureBlurRadius: Double = 0.0

    /// Current thermal state and automatic degradation flags.
    @Published public private(set) var thermalState: ProcessInfo.ThermalState
    @Published public private(set) var thermalDegradationLevel: ThermalDegradationLevel
    @Published public private(set) var shouldPauseAutoPatrol: Bool = false
    @Published public private(set) var isPreviewGradingSuspended: Bool = false

    /// True while Camera Control fullscreen overlay is displayed (viewfinder should hide HUD chrome).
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

    // Session-queue confined hardware references (nonisolated so sessionQueue can access safely).
    private nonisolated(unsafe) var activeDevice: AVCaptureDevice?
    private nonisolated(unsafe) var activeVideoInput: AVCaptureDeviceInput?
    private nonisolated(unsafe) var isSessionConfigured = false
    private nonisolated(unsafe) var mainCameraRawZoomFactor: Double = 1.0
    private nonisolated(unsafe) var cachedCapabilities: CameraCapabilityProfile = .iPhone16Main
    private nonisolated(unsafe) var cachedPinnedPresets: [UserPresetDTO] = UserPresetDTO.builtInPresets
    private nonisolated(unsafe) var cachedSelectedPresetID: UUID? = UserPresetDTO.builtInPresets.first?.id
    private nonisolated(unsafe) var cachedCaptureFormat: CapturePhotoFormat = .heif
    private nonisolated(unsafe) var cachedRecipe: ColorRecipe = .identity
    private nonisolated(unsafe) var cachedVirtualBlurRadius: Double = 0.0
    private nonisolated(unsafe) var cachedCameraPosition: AVCaptureDevice.Position = .back
    private nonisolated(unsafe) var inFlightPhotoCaptures: [Int64: PhotoCaptureDelegateAdapter] = [:]
    private nonisolated(unsafe) var kvoObservations: [NSKeyValueObservation] = []

    // Shared lock-protected telemetry & analysis pipeline state.
    private let telemetryLock = NSLock()
    private nonisolated(unsafe) var latestTelemetry: CameraTelemetry = .neutral
    private nonisolated(unsafe) var latestHistogram: HistogramStats = .empty
    private nonisolated(unsafe) var lastTelemetryPublishTime: TimeInterval = 0
    private nonisolated(unsafe) var lockedBaselineMeanLuma: Float?
    private nonisolated(unsafe) var lockedIsManualExposure: Bool = false

    private let analysisLock = NSLock()
    private nonisolated(unsafe) var lastAnalysisTimestamp: TimeInterval = 0
    private nonisolated(unsafe) var isAnalysisInFlight: Bool = false
    private nonisolated(unsafe) var currentThermalTier: ThermalDegradationLevel = .none
    private nonisolated(unsafe) var shouldRunLiveMasks: Bool = false

    private let latestFrameStore = LatestFrameStore()
    private var notificationTokens: [NSObjectProtocol] = []

    // MARK: - Initialization & Teardown

    public init(gradingEngine: GradingEngine = .shared) {
        self.gradingEngine = gradingEngine
        self.previewRenderer = MetalPreviewRenderer(gradingEngine: gradingEngine)
        self.histogramAnalyzer = HistogramAnalyzer(ciContext: gradingEngine.context)
        self.visionMaskEngine = VisionMaskEngine(ciContext: gradingEngine.context)
        self.cameraControlManager = CameraControlManager(
            sessionQueue: sessionQueue,
            actionQueue: .main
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

        self.activePresetID = UserPresetDTO.builtInPresets.first?.id
        configureControlManagerCallbacks()
        registerSystemNotifications()
        previewRenderer.updateGradingSuspended(isPreviewGradingSuspended)
    }

    deinit {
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
            configureAndStartOnSessionQueue()
        case .notDetermined:
            Task { [weak self] in
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                guard let self = self else { return }
                self.authorizationStatus = granted ? .authorized : .denied
                if granted {
                    self.configureAndStartOnSessionQueue()
                }
            }
        case .denied, .restricted:
            lastErrorMessage = CameraEngineError.unauthorized.localizedDescription
        @unknown default:
            authorizationStatus = .denied
        }
    }

    /// Stops `AVCaptureSession` cleanly on `sessionQueue`.
    public func stopSession() {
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

    /// Switches between rear multi-camera system and front-facing camera.
    public func toggleCameraPosition() {
        let target: AVCaptureDevice.Position = (cameraPosition == .back) ? .front : .back
        cameraPosition = target
        previewRenderer.updateMirrored(target == .front)

        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.cachedCameraPosition = target
            self.reconfigureDeviceOnSessionQueue(position: target)
        }
    }

    // MARK: - Format, Recipe & Preset Controls

    /// Selects capture photo encoding format (`.heif`, `.raw`, `.proRAW`), validating hardware support.
    public func setCaptureFormat(_ format: CapturePhotoFormat) {
        let resolved: CapturePhotoFormat
        if format == .proRAW && !capabilities.supportsProRAW {
            resolved = .raw
        } else {
            resolved = format
        }
        captureFormat = resolved
        sessionQueue.async { [weak self] in
            self?.cachedCaptureFormat = resolved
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
            self.cameraControlManager.updatePinnedPresets(
                effectivePresets,
                selectedPresetID: targetSelectedID,
                on: self.session
            )
        }
    }

    /// Applies a live `ColorRecipe` to the 60fps Metal viewfinder preview (and subsequent photo captures).
    public func setLiveRecipe(_ recipe: ColorRecipe, presetID: UUID? = nil) {
        let sanitized = recipe.clamped()
        activeRecipe = sanitized
        activePresetID = presetID
        previewRenderer.updateRecipe(sanitized)
        updateLiveMaskDemand()

        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.cachedRecipe = sanitized
            self.cachedSelectedPresetID = presetID
            if let presetID = presetID {
                self.cameraControlManager.syncSelectedPreset(id: presetID)
            }
        }
    }

    /// Applies a `UserPresetDTO` to live preview and synchronizes Camera Control picker selection.
    public func applyPreset(_ preset: UserPresetDTO) {
        setLiveRecipe(preset.recipe, presetID: preset.id)
    }

    // MARK: - Direct User Hardware Adjustments

    /// Sets zoom factor in user-facing display coordinates relative to 1.0x main lens
    /// (e.g., `0.5`, `1.0`, `2.0`, `4.0`, `8.0`).
    public func setDisplayZoomFactor(_ displayZoom: Double, animated: Bool = true) {
        guard displayZoom.isFinite, displayZoom > 0 else { return }
        sessionQueue.async { [weak self] in
            guard let self = self, let device = self.activeDevice else { return }
            self.applyDisplayZoomLocked(displayZoom, on: device, animated: animated)
        }
    }

    /// Applies an incremental pinch gesture scale delta smoothly to the active camera zoom.
    public func applyPinchZoomDelta(_ scaleDelta: CGFloat) {
        guard scaleDelta.isFinite, scaleDelta > 0 else { return }
        let delta = Double(scaleDelta)
        sessionQueue.async { [weak self] in
            guard let self = self, let device = self.activeDevice else { return }
            let currentDisplay = Double(device.videoZoomFactor) / max(self.mainCameraRawZoomFactor, 0.01)
            let nextDisplay = currentDisplay * delta
            self.applyDisplayZoomLocked(nextDisplay, on: device, animated: false)
        }
    }

    /// Adjusts continuous auto-exposure target bias (EV compensation).
    public func setExposureBias(_ bias: Float) {
        guard bias.isFinite else { return }
        sessionQueue.async { [weak self] in
            guard let self = self, let device = self.activeDevice else { return }
            let clamped = min(max(bias, device.minExposureTargetBias), device.maxExposureTargetBias)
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
            _ = await self?.apply(hardwareCommand: command)
        }
    }

    /// Tap-to-focus and tap-to-expose at a normalized `[0, 1]` point in portrait viewfinder coordinates.
    public func focusAndExpose(at normalizedPoint: CGPoint) {
        let clampedX = min(max(Double(normalizedPoint.x), 0.0), 1.0)
        let clampedY = min(max(Double(normalizedPoint.y), 0.0), 1.0)
        let viewPoint = CGPoint(x: clampedX, y: clampedY)

        sessionQueue.async { [weak self] in
            guard let self = self, let device = self.activeDevice else { return }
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

    // MARK: - Closed-Loop AI Director Hardware Execution

    /// Solves `command` via `ExposureSolver` against live telemetry & capabilities and applies every
    /// hardware parameter atomically inside `device.lockForConfiguration()` on `sessionQueue`.
    @discardableResult
    public func apply(hardwareCommand command: HardwareControlCommand) async -> SolvedHardwarePlan {
        let plan: SolvedHardwarePlan = await withCheckedContinuation { continuation in
            sessionQueue.async { [weak self] in
                guard let self = self else {
                    let fallback = ExposureSolver.solve(
                        command: command,
                        telemetry: .neutral,
                        capabilities: .iPhone16Main
                    )
                    continuation.resume(returning: fallback)
                    return
                }
                let result = self.solveAndApplyOnSessionQueue(command: command)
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
        }

        return plan
    }

    /// Applies both the hardware control command and optional live preview recipe from a `DirectorDecision`.
    @discardableResult
    public func apply(directorDecision decision: DirectorDecision) async -> SolvedHardwarePlan {
        let sanitized = decision.clamped()
        let plan = await apply(hardwareCommand: sanitized.hardware)
        if let liveRecipe = sanitized.livePreviewRecipe {
            setLiveRecipe(liveRecipe, presetID: nil)
        }
        return plan
    }

    /// One-tap reset restoring `.continuousAutoExposure`, `.continuousAutoWhiteBalance`,
    /// `.continuousAutoFocus`, `0.0 EV` bias, and clearing virtual bokeh / AI lock state.
    public func resetToAutomatic() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sessionQueue.async { [weak self] in
                guard let self = self else {
                    continuation.resume()
                    return
                }
                if let device = self.activeDevice {
                    do {
                        try device.lockForConfiguration()
                        defer { device.unlockForConfiguration() }

                        if device.isExposureModeSupported(.continuousAutoExposure) {
                            device.exposureMode = .continuousAutoExposure
                        }
                        let zeroBias = min(max(0.0, device.minExposureTargetBias), device.maxExposureTargetBias)
                        device.setExposureTargetBias(zeroBias, completionHandler: nil)

                        if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                            device.whiteBalanceMode = .continuousAutoWhiteBalance
                        }
                        if device.isFocusModeSupported(.continuousAutoFocus) {
                            device.focusMode = .continuousAutoFocus
                        }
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
        isHardwareLockedByAI = false
        lastSolvedPlan = nil
        virtualApertureBlurRadius = 0.0
        isAmbientLightChangedWarning = false
        previewRenderer.updateVirtualApertureBlurRadius(0.0)
        updateLiveMaskDemand()
    }

    // MARK: - Still & Burst Photo Capture

    /// Captures a single full-resolution photo (Apple ProRAW / Bayer RAW / HEIF) along with
    /// depth data, semantic segmentation mattes (when supported), and live optical telemetry.
    public func capturePhoto() async throws -> CapturedPhoto {
        guard authorizationStatus == .authorized else {
            throw CameraEngineError.unauthorized
        }
        guard isSessionRunning else {
            throw CameraEngineError.sessionNotRunning
        }

        isCapturingPhoto = true
        defer { isCapturingPhoto = false }

        let captured = try await performSinglePhotoCapture()
        lastCapturedPhoto = captured
        return captured
    }

    /// Captures a bounded burst sequence (`2...6` frames by default) stored into `burstBuffer`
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
            let frame = try await performSinglePhotoCapture(forceFastHEIFForBurst: true)
            frames.append(frame)
            burstBuffer = frames
            lastCapturedPhoto = frame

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

    // MARK: - Live Preview Frame Snapshot for DeepSeek AI Director

    /// Captures the latest live viewfinder frame as a `CGImage` for AI analysis or thumbnails.
    public func captureCurrentPreviewCGImage() -> CGImage? {
        guard let pixelBuffer = latestFrameStore.snapshot() else { return nil }
        return autoreleasepool {
            let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            return try? gradingEngine.createCGImage(from: ciImage)
        }
    }

    /// Encodes the latest live viewfinder frame using `LuminaCore.ImageEncoder` (default 512px JPEG)
    /// ready to transmit to `DeepSeekClient.analyzeViewfinder`.
    public func captureCurrentPreviewForAI(
        preset: ImageEncodingPreset = .viewfinder
    ) throws -> EncodedImageResult {
        guard let cgImage = captureCurrentPreviewCGImage() else {
            throw CameraEngineError.previewFrameUnavailable
        }
        return try ImageEncoder.encode(cgImage: cgImage, preset: preset)
    }

    // MARK: - Private Session Configuration (Runs on `sessionQueue`)

    private func configureAndStartOnSessionQueue() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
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
        configureVideoConnectionPortraitRotation()

        // Photo Output (Apple ProRAW / Bayer RAW / HEIF + Depth + Semantic Segmentation Mattes)
        if !session.outputs.contains(photoOutput) {
            if session.canAddOutput(photoOutput) {
                session.addOutput(photoOutput)
            }
        }
        configurePhotoOutputCapabilities(for: device)

        // Compute dynamic zoom coordinate anchor and initial 1.0x main lens zoom.
        mainCameraRawZoomFactor = computeMainCameraRawZoomFactor(for: device)
        if position == .back && mainCameraRawZoomFactor > 1.01 {
            do {
                try device.lockForConfiguration()
                let initialRaw = clampRawZoom(mainCameraRawZoomFactor, for: device)
                device.videoZoomFactor = initialRaw
                device.unlockForConfiguration()
            } catch {
                // Non-fatal; device retains default zoom factor.
            }
        }

        // Dynamically probe hardware capabilities (no hardcoded device model strings).
        let probedCapabilities = buildCapabilityProfile(for: device)
        cachedCapabilities = probedCapabilities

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

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            self.capabilities = probedCapabilities
            self.telemetry = initialTelemetry
            if !probedCapabilities.supportsProRAW && self.captureFormat == .proRAW {
                self.captureFormat = .heif
            }
        }
        return true
    }

    private nonisolated func reconfigureDeviceOnSessionQueue(position: AVCaptureDevice.Position) {
        detachKVOObservers()
        _ = configureSessionOnSessionQueue(position: position)
        if !session.isRunning {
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

    private nonisolated func configureVideoConnectionPortraitRotation() {
        if let connection = videoOutput.connection(with: .video) {
            if connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
        }
        if let photoConnection = photoOutput.connection(with: .video) {
            if photoConnection.isVideoRotationAngleSupported(90) {
                photoConnection.videoRotationAngle = 90
            }
        }
    }

    private nonisolated func configurePhotoOutputCapabilities(for device: AVCaptureDevice) {
        photoOutput.maxPhotoQualityPrioritization = .quality

        // Enable highest supported resolution (up to 48MP on iPhone 16 & iPhone 18 Pro).
        if let maxDim = device.activeFormat.supportedMaxPhotoDimensions.max(by: {
            Int64($0.width) * Int64($0.height) < Int64($1.width) * Int64($1.height)
        }) {
            photoOutput.maxPhotoDimensions = maxDim
        }

        // Enable Apple ProRAW dynamically when hardware supports it (iPhone 18 Pro).
        if photoOutput.isAppleProRAWSupported {
            photoOutput.isAppleProRAWEnabled = true
        }

        // Enable depth data, portrait effects matte, and semantic segmentation mattes when supported.
        if photoOutput.isDepthDataDeliverySupported {
            photoOutput.isDepthDataDeliveryEnabled = true
            if photoOutput.isPortraitEffectsMatteDeliverySupported {
                photoOutput.isPortraitEffectsMatteDeliveryEnabled = true
            }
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
        let mainRawZoom = max(mainCameraRawZoomFactor, 1.0)

        // Probe variable aperture on the active physical constituent lens.
        // Only allow falling back to the virtual device probe when there are no constituent lenses
        // or the active physical lens is the main wide-angle camera, so fixed-aperture Ultra-Wide
        // and Telephoto lenses on multi-camera systems never inherit variable-aperture support.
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

        // Dynamically derive optical & optical-quality zoom presets from virtual switchover factors.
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
            maxWhiteBalanceGain: device.maxWhiteBalanceGain,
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
        let maxRawZoom = Double(device.activeFormat.videoMaxZoomFactor)
        let minRawZoom = Double(device.minAvailableVideoZoomFactor)
        let maxDisplayZoom = maxRawZoom / mainRawZoom
        let minDisplayZoom = minRawZoom / mainRawZoom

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

        // 2x optical-quality in-sensor crop on 48MP main sensors (iPhone 16 & 18 Pro)
        if (supports48MPInSensorCrop || maxDisplayZoom >= 2.0) && 2.0 <= maxDisplayZoom + 0.01 {
            stops.append(2.0)
        }

        // Telephoto optical switchover stops (e.g. 4.0x on iPhone 18 Pro, 5.0x on 16 Pro, 3.0x on older Pro)
        let teleSwitchStartIndex = (constituents.first?.deviceType == .builtInUltraWideCamera) ? 1 : 0
        if switchOvers.count > teleSwitchStartIndex {
            for rawFactor in switchOvers[teleSwitchStartIndex...] {
                let teleDisplay = ((rawFactor / mainRawZoom) * 10.0).rounded() / 10.0
                if teleDisplay > 1.0 && teleDisplay <= maxDisplayZoom + 0.01 {
                    stops.append(teleDisplay)
                    // 2x optical-quality in-sensor crop on 48MP telephoto (e.g. 8x on iPhone 18 Pro)
                    let doubleTele = teleDisplay * 2.0
                    if supports48MPInSensorCrop && doubleTele <= maxDisplayZoom + 0.01 {
                        stops.append(doubleTele)
                    }
                }
            }
        }

        // Deduplicate & clamp inside hardware bounds.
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
                capabilities: cachedCapabilities
            )
        }

        let currentCaps = buildCapabilityProfile(for: device)
        cachedCapabilities = currentCaps
        let currentTelemetry = snapshotHardwareTelemetry(from: device, capabilities: currentCaps)

        let plan = ExposureSolver.solve(
            command: command,
            telemetry: currentTelemetry,
            capabilities: currentCaps
        )

        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }

            // 1. Zoom factor (clamped strictly to hardware bounds)
            if let targetDisplayZoom = plan.zoomFactor {
                let rawZoom = clampRawZoom(targetDisplayZoom * mainCameraRawZoomFactor, for: device)
                if abs(Double(device.videoZoomFactor) - Double(rawZoom)) > 0.01 {
                    device.videoZoomFactor = rawZoom
                }
            }

            // 2. Focus point or manual lens position
            if let lensPosition = plan.focusLensPosition,
               device.isLockingFocusWithCustomLensPositionSupported {
                let clampedPos = min(max(lensPosition, 0.0), 1.0)
                device.setFocusModeLocked(lensPosition: clampedPos, completionHandler: nil)
            } else if let focusPoint = plan.focusPoint, device.isFocusPointOfInterestSupported {
                let devicePoint = convertViewPointToDevicePoint(focusPoint.cgPoint)
                device.focusPointOfInterest = devicePoint
                if device.isFocusModeSupported(.autoFocus) {
                    device.focusMode = .autoFocus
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

            // 4. White balance lock with strict per-channel gain clamping (1.0 ... maxWhiteBalanceGain)
            if let wb = plan.whiteBalance, device.isWhiteBalanceModeSupported(.locked) {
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

        // Record ambient luma baseline for lighting-shift alert when exposure is locked.
        telemetryLock.lock()
        if case .custom = plan.exposure {
            lockedBaselineMeanLuma = latestHistogram.meanLuma > 0 ? latestHistogram.meanLuma : currentTelemetry.meanLuma
            lockedIsManualExposure = true
        } else {
            lockedBaselineMeanLuma = nil
            lockedIsManualExposure = false
        }
        telemetryLock.unlock()

        // Re-probe capabilities if zoom switched physical lenses.
        refreshCapabilitiesIfNeededOnSessionQueue(for: device)
        return plan
    }

    private nonisolated func applyDisplayZoomLocked(
        _ displayZoom: Double,
        on device: AVCaptureDevice,
        animated: Bool
    ) {
        let rawZoom = clampRawZoom(displayZoom * mainCameraRawZoomFactor, for: device)
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if animated && abs(Double(device.videoZoomFactor) - Double(rawZoom)) > 0.15 {
                device.ramp(toVideoZoomFactor: rawZoom, withRate: 8.0)
            } else {
                device.cancelVideoZoomRamp()
                device.videoZoomFactor = rawZoom
            }
        } catch {
            publishErrorOnMain("调节变焦失败：\(error.localizedDescription)")
        }
        refreshCapabilitiesIfNeededOnSessionQueue(for: device)
    }

    private nonisolated func clampRawZoom(_ rawZoom: Double, for device: AVCaptureDevice) -> CGFloat {
        let minZoom = Double(device.minAvailableVideoZoomFactor)
        let maxZoom = min(Double(device.activeFormat.videoMaxZoomFactor), mainCameraRawZoomFactor * 16.0)
        guard rawZoom.isFinite else { return CGFloat(minZoom) }
        return CGFloat(min(max(rawZoom, minZoom), max(minZoom, maxZoom)))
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

    /// Maps normalized portrait viewfinder coordinates (top-left origin) to sensor coordinates.
    private nonisolated func convertViewPointToDevicePoint(_ viewPoint: CGPoint) -> CGPoint {
        let x = min(max(viewPoint.x, 0.0), 1.0)
        let y = min(max(viewPoint.y, 0.0), 1.0)
        if cachedCameraPosition == .front {
            return CGPoint(x: y, y: x)
        }
        return CGPoint(x: y, y: 1.0 - x)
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
                let settingsResult = self.makePhotoSettings(for: desiredFormat, device: device)
                let settings = settingsResult.settings

                if let photoConnection = self.photoOutput.connection(with: .video),
                   photoConnection.isVideoRotationAngleSupported(90) {
                    photoConnection.videoRotationAngle = 90
                }

                let caps = self.buildCapabilityProfile(for: device)
                let telemetrySnapshot = self.snapshotHardwareTelemetry(from: device, capabilities: caps)

                let engine = self
                let adapter = PhotoCaptureDelegateAdapter(
                    uniqueID: settings.uniqueID,
                    requestedRAW: settingsResult.isRAW,
                    requestedProRAW: settingsResult.isProRAW,
                    telemetrySnapshot: telemetrySnapshot,
                    capabilitySnapshot: caps,
                    recipeSnapshot: engine.cachedRecipe,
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

    private nonisolated func makePhotoSettings(
        for format: CapturePhotoFormat,
        device: AVCaptureDevice
    ) -> (settings: AVCapturePhotoSettings, isRAW: Bool, isProRAW: Bool) {
        // 1. Apple ProRAW (iPhone 18 Pro)
        if format == .proRAW,
           photoOutput.isAppleProRAWEnabled,
           let proRAWFormat = photoOutput.availableRawPhotoPixelFormatTypes.first(where: {
               AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
           }) {
            let settings = AVCapturePhotoSettings(rawPixelFormatType: proRAWFormat)
            settings.photoQualityPrioritization = .quality
            settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
            attachThumbnailPreviewFormat(to: settings)
            return (settings, true, true)
        }

        // 2. Bayer RAW (iPhone 16 / fallback):
        // AVFoundation requires `.speed` photoQualityPrioritization AND raw videoZoomFactor == 1.0
        // for Bayer RAW capture; otherwise capturePhoto throws NSInvalidArgumentException.
        let isAtNativeRawZoom = abs(Double(device.videoZoomFactor) - 1.0) < 0.001
        if format == .raw,
           isAtNativeRawZoom,
           let bayerRAWFormat = photoOutput.availableRawPhotoPixelFormatTypes.first(where: {
               AVCapturePhotoOutput.isBayerRAWPixelFormat($0)
           }) {
            let settings = AVCapturePhotoSettings(rawPixelFormatType: bayerRAWFormat)
            settings.photoQualityPrioritization = .speed
            attachThumbnailPreviewFormat(to: settings)
            return (settings, true, false)
        }

        // 3. Processed High-Efficiency HEIF (supports Depth + Skin/Hair/Sky Semantic Mattes!)
        let settings: AVCapturePhotoSettings
        if photoOutput.availablePhotoCodecTypes.contains(.hevc) {
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
        } else {
            settings = AVCapturePhotoSettings()
        }

        settings.photoQualityPrioritization = .quality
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
        } else {
            settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
        }

        return (settings, false, false)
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
            device.observe(\.videoZoomFactor, options: [.new]) { dev, _ in handleUpdate(dev) },
            device.observe(\.deviceWhiteBalanceGains, options: [.new]) { dev, _ in handleUpdate(dev) },
            device.observe(\.lensPosition, options: [.new]) { dev, _ in handleUpdate(dev) },
            device.observe(\.activePrimaryConstituent, options: [.new]) { [weak self] dev, _ in
                self?.sessionQueue.async { [weak self] in
                    self?.refreshCapabilitiesIfNeededOnSessionQueue(for: dev)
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
        let updated = buildCapabilityProfile(for: device)
        if updated != cachedCapabilities {
            cachedCapabilities = updated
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
        let shouldPublish = (now - lastTelemetryPublishTime) >= (1.0 / 15.0)
        if shouldPublish {
            lastTelemetryPublishTime = now
        }
        let hist = latestHistogram
        telemetryLock.unlock()

        let snapshot = snapshotHardwareTelemetry(
            from: device,
            capabilities: cachedCapabilities,
            histogram: hist
        )

        telemetryLock.lock()
        latestTelemetry = snapshot
        let manualLocked = lockedIsManualExposure
        let baselineLuma = lockedBaselineMeanLuma
        telemetryLock.unlock()

        guard shouldPublish else { return }

        let ambientWarning = computeAmbientLightWarning(
            manualLocked: manualLocked,
            baselineLuma: baselineLuma,
            currentLuma: hist.meanLuma,
            exposureOffset: snapshot.exposureTargetOffset
        )

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            self.telemetry = snapshot
            self.isAmbientLightChangedWarning = ambientWarning
        }
    }

    private nonisolated func snapshotHardwareTelemetry(
        from device: AVCaptureDevice,
        capabilities: CameraCapabilityProfile,
        histogram: HistogramStats? = nil
    ) -> CameraTelemetry {
        let hist: HistogramStats
        if let provided = histogram {
            hist = provided
        } else {
            telemetryLock.lock()
            hist = latestHistogram
            telemetryLock.unlock()
        }

        let safeGains = clampedWhiteBalanceGains(
            device.deviceWhiteBalanceGains,
            maxGain: device.maxWhiteBalanceGain
        )
        let tempTint = device.temperatureAndTintValues(for: safeGains)

        let rawZoom = Double(device.videoZoomFactor)
        let displayZoom = max(0.5, rawZoom / max(mainCameraRawZoomFactor, 1.0))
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
            kelvin: tempTint.temperature,
            tint: tempTint.tint,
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

    private nonisolated func computeAmbientLightWarning(
        manualLocked: Bool,
        baselineLuma: Float?,
        currentLuma: Float,
        exposureOffset: Float
    ) -> Bool {
        guard manualLocked else { return false }
        if abs(exposureOffset) >= 3.0 {
            return true
        }
        if let base = baselineLuma, base > 0.02, currentLuma > 0.02 {
            let evShift = abs(log2(Double(currentLuma) / Double(base)))
            return evShift >= 3.0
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

        notificationTokens = [thermalToken, interruptedToken, endedToken, runtimeErrorToken]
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
            interruptionMessage = "多任务分屏模式下暂停相机预览"
        case .videoDeviceNotAvailableDueToSystemPressure:
            interruptionMessage = "设备温度过高，系统暂时暂停摄像头"
        case .videoDeviceNotAvailableInBackground:
            interruptionMessage = "应用进入后台，相机已暂停"
        default:
            interruptionMessage = "相机预览暂时中断，恢复后将自动续拍"
        }
    }

    private func handleSessionRuntimeError(_ error: AVError?) {
        if let error = error {
            lastErrorMessage = "相机会话异常：\(error.localizedDescription)"
        }
        // Automatically attempt recovery on media services reset or transient errors.
        restartSessionIfNeeded()
    }

    private func restartSessionIfNeeded() {
        sessionQueue.async { [weak self] in
            guard let self = self, self.isSessionConfigured else { return }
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
        let local = activeRecipe.local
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

        // 2. Throttled 5fps (2fps under moderate thermal load, disabled under severe) Histogram + Vision masks.
        let now = ProcessInfo.processInfo.systemUptime
        analysisLock.lock()
        let tier = currentThermalTier
        let minInterval: TimeInterval = (tier == .none) ? 0.20 : 0.50
        let runMasks = shouldRunLiveMasks && (tier == .none)
        let shouldDispatch = (tier < .severe)
            && !isAnalysisInFlight
            && ((now - lastAnalysisTimestamp) >= minInterval)

        if shouldDispatch {
            isAnalysisInFlight = true
            lastAnalysisTimestamp = now
        }
        analysisLock.unlock()

        guard shouldDispatch else { return }

        let capturedBuffer = pixelBuffer
        analysisQueue.async { [weak self] in
            guard let self = self else { return }
            defer {
                self.analysisLock.lock()
                self.isAnalysisInFlight = false
                self.analysisLock.unlock()
            }

            let stats = autoreleasepool {
                self.histogramAnalyzer.analyze(pixelBuffer: capturedBuffer)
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
                let masks = autoreleasepool {
                    let ciImage = CIImage(cvPixelBuffer: capturedBuffer)
                    return self.visionMaskEngine.extractMasks(
                        from: ciImage,
                        mode: .automatic,
                        featherRadius: 3.0
                    )
                }
                self.previewRenderer.updateMasks(masks.isEmpty ? nil : masks)
            }

            let ambientWarning = self.computeAmbientLightWarning(
                manualLocked: manualLocked,
                baselineLuma: baselineLuma,
                currentLuma: stats.meanLuma,
                exposureOffset: updatedTelemetry.exposureTargetOffset
            )

            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.histogramStats = stats
                self.telemetry = updatedTelemetry
                self.isAmbientLightChangedWarning = ambientWarning
            }
        }
    }
}
