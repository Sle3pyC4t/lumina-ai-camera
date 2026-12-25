@preconcurrency import CoreImage
import Foundation
import ImageIO
import LuminaCore
@preconcurrency import Photos
@preconcurrency import UIKit
import UniformTypeIdentifiers

// MARK: - Export Errors & Results

public enum PhotoExportError: Error, LocalizedError, Sendable {
    case photoLibraryUnauthorized
    case assetCreationFailed
    case assetNotFound(String)
    case contentEditingInputUnavailable
    case fullSizeImageURLMissing
    case failedToReadSourceData
    case encodingAdjustmentDataFailed
    case exportFailed(String)

    public var errorDescription: String? {
        switch self {
        case .photoLibraryUnauthorized:
            return "未获得系统相册读写权限，请在“设置”中允许访问照片。"
        case .assetCreationFailed:
            return "无法在系统相册中创建照片记录。"
        case .assetNotFound(let localID):
            return "在系统相册中找不到对应照片 (\(localID))。"
        case .contentEditingInputUnavailable:
            return "无法获取系统相册无损编辑上下文。"
        case .fullSizeImageURLMissing:
            return "无法读取原始高分辨率照片文件。"
        case .failedToReadSourceData:
            return "读取源照片数据失败。"
        case .encodingAdjustmentDataFailed:
            return "无法保存调色配方数据。"
        case .exportFailed(let reason):
            return "照片导出失败：\(reason)"
        }
    }
}

/// Output summary after persisting an original asset and/or non-destructive edit to PhotoKit.
public struct PhotoExportResult: Equatable, Sendable {
    /// `PHAsset.localIdentifier` of the saved or updated asset in Apple Photos.
    public let phAssetLocalID: String
    /// Whether the saved asset contains a reversible `PHAdjustmentData` recipe edit.
    public let isNonDestructiveEdit: Bool
    /// The clamped `ColorRecipe` persisted with the photo.
    public let appliedRecipe: ColorRecipe

    public init(
        phAssetLocalID: String,
        isNonDestructiveEdit: Bool,
        appliedRecipe: ColorRecipe
    ) {
        self.phAssetLocalID = phAssetLocalID
        self.isNonDestructiveEdit = isNonDestructiveEdit
        self.appliedRecipe = appliedRecipe
    }
}

/// Payload loaded back from an existing PhotoKit asset for Darkroom re-editing.
public struct LoadedPhotoAsset: Sendable {
    public let phAssetLocalID: String
    public let imageData: Data
    public let isRAW: Bool
    public let savedRecipe: ColorRecipe?

    public init(
        phAssetLocalID: String,
        imageData: Data,
        isRAW: Bool,
        savedRecipe: ColorRecipe?
    ) {
        self.phAssetLocalID = phAssetLocalID
        self.imageData = imageData
        self.isRAW = isRAW
        self.savedRecipe = savedRecipe
    }
}

// MARK: - Thread-Safe Closure Capture Helper

private final class LockedResultBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initial: Value) {
        self.storage = initial
    }

    func set(_ value: Value) {
        lock.lock()
        storage = value
        lock.unlock()
    }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

// MARK: - PhotoExportActor

/// Strictly serial background actor for 12MP–48MP ProRAW/HEIF rendering, interactive Darkroom
/// working-resolution preview generation (P0-7 OOM fix), and PhotoKit persistence.
///
/// Design invariants:
/// - Actor isolation guarantees only one full-resolution `CIRAWFilter` / `GradingEngine` render
///   executes at a time, eliminating OOM spikes during rapid shooting or burst export.
/// - Interactive Darkroom slider dragging uses `prepareWorkingPreviewImage(...)` (decoded once at
///   `<= 1800px` via `CIRAWFilter.scaleFactor` / `CGImageSourceCreateThumbnailAtIndex`) +
///   `renderWorkingPreview(baseImage:...)`, keeping RAM under ~30MB per edit!
/// - Non-destructive edits write `ColorRecipe` JSON into `PHAdjustmentData` alongside the rendered
///   Display P3 JPEG at `PHContentEditingOutput.renderedContentURL`, so native Apple Photos can
///   seamlessly **Revert to Original** at any time.
public actor PhotoExportActor {

    public static let shared = PhotoExportActor()

    /// Unique PhotoKit adjustment data format identifier for Lumina ColorRecipe payloads.
    public static let adjustmentFormatIdentifier = "com.lumina.aicamera.color-recipe"
    /// Schema version stored in `PHAdjustmentData.formatVersion`.
    public static let adjustmentFormatVersion = "1.0"

    private let gradingEngine: GradingEngine
    private let jsonEncoder: JSONEncoder
    private let jsonDecoder: JSONDecoder

    public init(gradingEngine: GradingEngine = .shared) {
        self.gradingEngine = gradingEngine
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        self.jsonEncoder = encoder
        self.jsonDecoder = JSONDecoder()
    }

    // MARK: - Authorization

    /// Ensures PhotoKit `.readWrite` permission is granted before reading or mutating assets.
    public func ensurePhotoLibraryAuthorization() async throws {
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        switch current {
        case .authorized, .limited:
            return
        case .notDetermined:
            let granted = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            guard granted == .authorized || granted == .limited else {
                throw PhotoExportError.photoLibraryUnauthorized
            }
        case .denied, .restricted:
            throw PhotoExportError.photoLibraryUnauthorized
        @unknown default:
            throw PhotoExportError.photoLibraryUnauthorized
        }
    }

    // MARK: - 1. Save Original Photo (ProRAW / Bayer RAW / HEIF / JPEG)

    /// Saves the unmodified original high-resolution capture to the user's system Photos library
    /// and returns its `PHAsset.localIdentifier`. Automatically inspects image bytes via
    /// `CGImageSourceGetType` (P2-7 fix) so JPEG fallbacks are never mis-tagged as HEIC.
    public func saveOriginalPhoto(
        imageData: Data,
        isRAW: Bool,
        uniformTypeIdentifier: String? = nil
    ) async throws -> String {
        try await withBackgroundExportTask(name: "com.lumina.export.saveOriginal") {
            try await ensurePhotoLibraryAuthorization()

            let resolvedUTI: String
            if let customUTI = uniformTypeIdentifier, !customUTI.isEmpty {
                resolvedUTI = customUTI
            } else if let detectedUTI = Self.detectUniformTypeIdentifier(from: imageData) {
                resolvedUTI = detectedUTI
            } else if isRAW {
                resolvedUTI = UTType("com.adobe.raw-image")?.identifier ?? UTType.rawImage.identifier
            } else {
                resolvedUTI = UTType.heic.identifier
            }

            let identifierBox = LockedResultBox<String?>(nil)
            try await Self.performPhotoLibraryChanges {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.uniformTypeIdentifier = resolvedUTI
                request.addResource(with: .photo, data: imageData, options: options)
                identifierBox.set(request.placeholderForCreatedAsset?.localIdentifier)
            }

            guard let localIdentifier = identifierBox.get(), !localIdentifier.isEmpty else {
                throw PhotoExportError.assetCreationFailed
            }
            return localIdentifier
        }
    }

    // MARK: - 2. Non-Destructive Edit via PHContentEditingOutput + PHAdjustmentData

    /// Renders `recipe` onto an existing `PHAsset` and commits a reversible non-destructive edit
    /// via `PHContentEditingOutput` + `PHAdjustmentData` (encoding `ColorRecipe` JSON).
    public func applyNonDestructiveEdit(
        toAssetLocalID localIdentifier: String,
        sourceImageData: Data? = nil,
        isRAW: Bool = false,
        recipe: ColorRecipe,
        masks: SemanticMasks? = nil,
        depthData: CIImage? = nil,
        virtualApertureBlurRadius: Double = 0.0,
        compressionQuality: Double = 0.95
    ) async throws -> PhotoExportResult {
        try await withBackgroundExportTask(name: "com.lumina.export.nonDestructiveEdit") {
            try await ensurePhotoLibraryAuthorization()

            let asset = try fetchAsset(localIdentifier: localIdentifier)
            let editingInput = try await requestContentEditingInput(for: asset)
            let sanitizedRecipe = recipe.clamped()

            let adjustmentPayload: Data
            do {
                adjustmentPayload = try jsonEncoder.encode(sanitizedRecipe)
            } catch {
                throw PhotoExportError.encodingAdjustmentDataFailed
            }

            let resolvedSourceData: Data
            let resolvedIsRAW: Bool
            if let providedData = sourceImageData, !providedData.isEmpty {
                resolvedSourceData = providedData
                resolvedIsRAW = isRAW || Self.dataIndicatesRAW(providedData)
            } else if let fullURL = editingInput.fullSizeImageURL {
                do {
                    resolvedSourceData = try Data(contentsOf: fullURL, options: .mappedIfSafe)
                } catch {
                    throw PhotoExportError.failedToReadSourceData
                }
                resolvedIsRAW = isRAW || Self.urlIndicatesRAW(fullURL) || Self.dataIndicatesRAW(resolvedSourceData)
            } else {
                throw PhotoExportError.fullSizeImageURLMissing
            }

            let output = PHContentEditingOutput(contentEditingInput: editingInput)
            output.adjustmentData = PHAdjustmentData(
                formatIdentifier: Self.adjustmentFormatIdentifier,
                formatVersion: Self.adjustmentFormatVersion,
                data: adjustmentPayload
            )

            // Render full-resolution Display P3 JPEG inside autoreleasepool to bound peak RAM on 48MP ProRAW.
            try autoreleasepool {
                let renderedJPEG = try gradingEngine.renderAndExport(
                    imageData: resolvedSourceData,
                    isRAW: resolvedIsRAW,
                    recipe: sanitizedRecipe,
                    masks: masks,
                    depthData: depthData,
                    virtualApertureBlurRadius: virtualApertureBlurRadius,
                    format: .jpeg,
                    compressionQuality: compressionQuality,
                    preserveMetadata: true
                )
                try renderedJPEG.write(to: output.renderedContentURL, options: .atomic)
            }

            try await Self.performPhotoLibraryChanges {
                let changeRequest = PHAssetChangeRequest(for: asset)
                changeRequest.contentEditingOutput = output
            }

            return PhotoExportResult(
                phAssetLocalID: localIdentifier,
                isNonDestructiveEdit: true,
                appliedRecipe: sanitizedRecipe
            )
        }
    }

    // MARK: - 3. Save Original + Optional Immediate Non-Destructive Edit

    /// Convenience pipeline for shutter capture: saves original ProRAW/HEIF first, then applies a
    /// non-destructive `PHContentEditingOutput` if a non-identity live recipe or virtual bokeh is active.
    public func saveCapturedPhoto(
        _ photo: CapturedPhoto,
        overrideRecipe: ColorRecipe? = nil
    ) async throws -> PhotoExportResult {
        try await withBackgroundExportTask(name: "com.lumina.export.saveCapturedPhoto") {
            let targetRecipe = (overrideRecipe ?? photo.appliedRecipe).clamped()
            let localID = try await saveOriginalPhoto(
                imageData: photo.imageData,
                isRAW: photo.isRAW
            )

            let needsGrading = !targetRecipe.isIdentity || photo.virtualApertureBlurRadius > 0.05
            guard needsGrading else {
                return PhotoExportResult(
                    phAssetLocalID: localID,
                    isNonDestructiveEdit: false,
                    appliedRecipe: .identity
                )
            }

            return try await applyNonDestructiveEdit(
                toAssetLocalID: localID,
                sourceImageData: photo.imageData,
                isRAW: photo.isRAW,
                recipe: targetRecipe,
                masks: photo.semanticMasks,
                depthData: photo.depthDataImage,
                virtualApertureBlurRadius: photo.virtualApertureBlurRadius
            )
        }
    }

    // MARK: - 4. Save Graded Photo as New Copy

    /// Renders full-resolution graded photo data inside `autoreleasepool` and saves it as a
    /// standalone new asset in Apple Photos (HEIC or JPEG, Display P3, preserved EXIF).
    public func saveAsNewCopy(
        imageData: Data,
        isRAW: Bool,
        recipe: ColorRecipe,
        masks: SemanticMasks? = nil,
        depthData: CIImage? = nil,
        virtualApertureBlurRadius: Double = 0.0,
        format: GradingExportFormat = .heic,
        compressionQuality: Double = 0.94
    ) async throws -> PhotoExportResult {
        try await withBackgroundExportTask(name: "com.lumina.export.saveAsNewCopy") {
            try await ensurePhotoLibraryAuthorization()

            let sanitizedRecipe = recipe.clamped()
            let exportedData: Data = try autoreleasepool {
                try gradingEngine.renderAndExport(
                    imageData: imageData,
                    isRAW: isRAW,
                    recipe: sanitizedRecipe,
                    masks: masks,
                    depthData: depthData,
                    virtualApertureBlurRadius: virtualApertureBlurRadius,
                    format: format,
                    compressionQuality: compressionQuality,
                    preserveMetadata: true
                )
            }

            let uti = Self.detectUniformTypeIdentifier(from: exportedData) ?? (format.utTypeIdentifier as String)
            let identifierBox = LockedResultBox<String?>(nil)
            try await Self.performPhotoLibraryChanges {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.uniformTypeIdentifier = uti
                request.addResource(with: .photo, data: exportedData, options: options)
                identifierBox.set(request.placeholderForCreatedAsset?.localIdentifier)
            }

            guard let newLocalID = identifierBox.get(), !newLocalID.isEmpty else {
                throw PhotoExportError.assetCreationFailed
            }

            return PhotoExportResult(
                phAssetLocalID: newLocalID,
                isNonDestructiveEdit: false,
                appliedRecipe: sanitizedRecipe
            )
        }
    }

    // MARK: - 5. Read Saved Recipe & Revert to Original

    /// Loads original source bytes and any Lumina `ColorRecipe` stored in `PHAdjustmentData`
    /// from an existing `PHAsset`.
    public func loadAssetForDarkroom(localIdentifier: String) async throws -> LoadedPhotoAsset {
        try await ensurePhotoLibraryAuthorization()

        let asset = try fetchAsset(localIdentifier: localIdentifier)
        let editingInput = try await requestContentEditingInput(for: asset)

        guard let fullURL = editingInput.fullSizeImageURL else {
            throw PhotoExportError.fullSizeImageURLMissing
        }
        let data: Data
        do {
            data = try Data(contentsOf: fullURL, options: .mappedIfSafe)
        } catch {
            throw PhotoExportError.failedToReadSourceData
        }

        var decodedRecipe: ColorRecipe?
        if let adjustmentData = editingInput.adjustmentData,
           adjustmentData.formatIdentifier == Self.adjustmentFormatIdentifier {
            decodedRecipe = try? jsonDecoder.decode(ColorRecipe.self, from: adjustmentData.data).clamped()
        }

        return LoadedPhotoAsset(
            phAssetLocalID: localIdentifier,
            imageData: data,
            isRAW: Self.urlIndicatesRAW(fullURL) || Self.dataIndicatesRAW(data),
            savedRecipe: decodedRecipe
        )
    }

    /// Reverts a non-destructively edited `PHAsset` back to its untouched ProRAW/HEIF original.
    public func revertToOriginal(assetLocalID localIdentifier: String) async throws {
        try await ensurePhotoLibraryAuthorization()
        let asset = try fetchAsset(localIdentifier: localIdentifier)

        try await Self.performPhotoLibraryChanges {
            let changeRequest = PHAssetChangeRequest(for: asset)
            changeRequest.revertAssetContentToOriginal()
        }
    }

    // MARK: - 6. Fast Working-Resolution Darkroom Preview (P0-7 OOM Elimination)

    /// Decodes/demosaics the source image ONCE into an upright, Display P3 working `CIImage`
    /// bounded to `maxDisplayDimension` (default `1800px`).
    ///
    /// For 48MP ProRAW/Bayer RAW files, applies `CIRAWFilter.scaleFactor` BEFORE demosaicing so
    /// Darkroom interactive slider scrubbing never allocates 48MP GPU intermediates or triggers Jetsam OOM.
    public func prepareWorkingPreviewImage(
        imageData: Data,
        isRAW: Bool,
        maxDisplayDimension: CGFloat = 1800.0
    ) throws -> CIImage {
        try autoreleasepool {
            let maxEdge = max(256.0, maxDisplayDimension)
            var decoded: CIImage?

            if isRAW,
               let rawFilter = CIRAWFilter(imageData: imageData),
               rawFilter.nativeSize.width > 0,
               rawFilter.nativeSize.height > 0 {
                let longestNative = max(rawFilter.nativeSize.width, rawFilter.nativeSize.height)
                if longestNative > maxEdge {
                    rawFilter.scaleFactor = Float(min(1.0, maxEdge / longestNative))
                }
                decoded = rawFilter.outputImage
            }

            if decoded == nil,
               let source = CGImageSourceCreateWithData(imageData as CFData, nil),
               CGImageSourceGetCount(source) > 0 {
                let thumbOptions: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: false,
                    kCGImageSourceThumbnailMaxPixelSize: Int(maxEdge.rounded())
                ]
                if let thumbCG = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
                    decoded = CIImage(cgImage: thumbCG)
                }
            }

            if decoded == nil,
               let fullCI = CIImage(data: imageData, options: [.applyOrientationProperty: true]),
               !fullCI.extent.isEmpty,
               !fullCI.extent.isInfinite {
                let longest = max(fullCI.extent.width, fullCI.extent.height)
                if longest > maxEdge {
                    let scale = maxEdge / longest
                    decoded = fullCI.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                } else {
                    decoded = fullCI
                }
            }

            guard var result = decoded, !result.extent.isEmpty, !result.extent.isInfinite else {
                throw GradingError.failedToDecodeImage
            }

            if result.extent.origin != .zero {
                result = result.transformed(
                    by: CGAffineTransform(translationX: -result.extent.origin.x, y: -result.extent.origin.y)
                )
            }

            // Materialize ONCE into a rasterized upright Display P3 CGImage (#112 P1-3 fix) so
            // lazy `CIRAWFilter` never re-demosaics 48MP RAW on every Darkroom thumbnail & slider tick!
            let materializedCG = try gradingEngine.createCGImage(from: result)
            return CIImage(cgImage: materializedCG)
        }
    }

    /// Encodes a fast AI upload JPEG directly from a materialized working `CIImage` so Darkroom AI
    /// never re-decodes 48MP–75MB ProRAW bytes (#109 P1-18).
    public func makeAIUploadJPEG(
        from workingBaseCIImage: CIImage,
        preset: ImageEncodingPreset = .darkroom
    ) throws -> EncodedImageResult {
        try autoreleasepool {
            let cgImage = try gradingEngine.createCGImage(from: workingBaseCIImage)
            return try ImageEncoder.encode(cgImage: cgImage, preset: preset)
        }
    }

    /// Renders an interactive Darkroom preview `CGImage` from a pre-decoded working `CIImage`
    /// (typically < 15ms and < 30MB RAM even for 48MP ProRAW sources).
    public func renderWorkingPreview(
        baseImage: CIImage,
        recipe: ColorRecipe,
        masks: SemanticMasks? = nil,
        depthData: CIImage? = nil,
        virtualApertureBlurRadius: Double = 0.0
    ) throws -> CGImage {
        try autoreleasepool {
            let graded = gradingEngine.renderPreview(
                ciImage: baseImage,
                recipe: recipe.clamped(),
                masks: masks,
                depthMap: depthData,
                virtualApertureBlurRadius: virtualApertureBlurRadius
            )
            return try gradingEngine.createCGImage(from: graded)
        }
    }

    /// One-shot preview `CGImage` helper (internally downscales before grading via
    /// `prepareWorkingPreviewImage` so it stays safe on 48MP ProRAW inputs).
    public func renderPreviewCGImage(
        imageData: Data,
        isRAW: Bool,
        recipe: ColorRecipe,
        masks: SemanticMasks? = nil,
        depthData: CIImage? = nil,
        virtualApertureBlurRadius: Double = 0.0,
        maxDisplayDimension: CGFloat = 1800.0
    ) throws -> CGImage {
        let working = try prepareWorkingPreviewImage(
            imageData: imageData,
            isRAW: isRAW,
            maxDisplayDimension: maxDisplayDimension
        )
        return try renderWorkingPreview(
            baseImage: working,
            recipe: recipe,
            masks: masks,
            depthData: depthData,
            virtualApertureBlurRadius: virtualApertureBlurRadius
        )
    }

    // MARK: - Private Background Task & PhotoKit Helpers

    /// Protects multi-second 48MP ProRAW rendering & PhotoKit writes when the user switches apps (#112 P0-B).
    private func withBackgroundExportTask<T: Sendable>(
        name: String,
        _ operation: () async throws -> T
    ) async throws -> T {
        let taskIDBox = LockedResultBox<UIBackgroundTaskIdentifier>(.invalid)
        let startedID: UIBackgroundTaskIdentifier = await MainActor.run {
            let id = UIApplication.shared.beginBackgroundTask(withName: name) {
                MainActor.assumeIsolated {
                    let expiredID = taskIDBox.get()
                    if expiredID != .invalid {
                        taskIDBox.set(.invalid)
                        UIApplication.shared.endBackgroundTask(expiredID)
                    }
                }
            }
            taskIDBox.set(id)
            return id
        }

        defer {
            if startedID != .invalid {
                Task { @MainActor in
                    let activeID = taskIDBox.get()
                    if activeID != .invalid {
                        taskIDBox.set(.invalid)
                        UIApplication.shared.endBackgroundTask(activeID)
                    }
                }
            }
        }

        return try await operation()
    }

    private nonisolated static func performPhotoLibraryChanges(
        _ changes: @escaping @Sendable () -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges(changes) { success, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else if success {
                    continuation.resume(returning: ())
                } else {
                    continuation.resume(throwing: PhotoExportError.exportFailed("PhotoKit rejected change transaction."))
                }
            }
        }
    }

    private func fetchAsset(localIdentifier: String) throws -> PHAsset {
        let result = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = result.firstObject else {
            throw PhotoExportError.assetNotFound(localIdentifier)
        }
        return asset
    }

    private func requestContentEditingInput(for asset: PHAsset) async throws -> PHContentEditingInput {
        try await withCheckedThrowingContinuation { continuation in
            let options = PHContentEditingInputRequestOptions()
            options.isNetworkAccessAllowed = true
            options.canHandleAdjustmentData = { adjustmentData in
                adjustmentData.formatIdentifier == Self.adjustmentFormatIdentifier
                    && adjustmentData.formatVersion == Self.adjustmentFormatVersion
            }

            asset.requestContentEditingInput(with: options) { input, info in
                if let error = info[PHContentEditingInputErrorKey] as? Error {
                    continuation.resume(throwing: error)
                    return
                }
                if let cancelled = info[PHContentEditingInputCancelledKey] as? Bool, cancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                guard let contentEditingInput = input else {
                    continuation.resume(throwing: PhotoExportError.contentEditingInputUnavailable)
                    return
                }
                continuation.resume(returning: contentEditingInput)
            }
        }
    }

    private static func detectUniformTypeIdentifier(from imageData: Data) -> String? {
        guard !imageData.isEmpty,
              let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let typeCF = CGImageSourceGetType(source) else {
            return nil
        }
        let identifier = typeCF as String
        return identifier.isEmpty ? nil : identifier
    }

    private static func dataIndicatesRAW(_ imageData: Data) -> Bool {
        guard let utiString = detectUniformTypeIdentifier(from: imageData) else { return false }
        if let utType = UTType(utiString), utType.conforms(to: .rawImage) {
            return true
        }
        let lower = utiString.lowercased()
        return lower.contains("raw") || lower.contains("dng")
    }

    private static func urlIndicatesRAW(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "dng" || ext == "raw" || ext == "arw" || ext == "cr2" || ext == "cr3" || ext == "nef"
    }
}
