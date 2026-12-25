@preconcurrency import AVFoundation
import Foundation
import LuminaCore

/// Coordinates iPhone 16 & iPhone 18 Pro hardware Camera Control (`AVCaptureControl`) bindings
/// directly against `AVCaptureSession`.
///
/// Crash-safety guarantees (P0-1 & P0-4 fixes):
/// - Every read/write to `AVCaptureIndexPicker.selectedIndex` runs strictly on `actionQueue`
///   (never off-queue) and is bounds-checked against `0 ..< picker.numberOfIndexes` plus
///   active picker identity, eliminating the AVFoundation `NSInvalidArgumentException` crash
///   when tapping filter pills or aperture stops.
/// - `AVCaptureSystemZoomSlider` is guarded by `videoMaxZoomFactor > 1.0`,
///   `minAvailableVideoZoomFactor < maxAvailableVideoZoomFactor`, and
///   `systemRecommendedVideoZoomRange != nil` (safe on 1x-only front cameras).
/// - `AVCaptureSystemExposureBiasSlider` is guarded by `minExposureTargetBias < maxExposureTargetBias`.
@available(iOS 18.0, *)
public final class CameraControlManager: NSObject, @unchecked Sendable {

    // MARK: - Callbacks (invoked on `actionQueue`; callers dispatch UI work to `@MainActor`)

    /// Invoked when the user picks a physical aperture stop from Camera Control on iPhone 18 Pro.
    public var onApertureStopSelected: (@Sendable (Float) -> Void)?
    /// Invoked when the user selects a pinned film preset from Camera Control.
    public var onPresetSelected: (@Sendable (UserPresetDTO) -> Void)?
    /// Invoked on the main queue whenever Camera Control fullscreen overlay enters/exits
    /// so the viewfinder can hide overlapping HUD chrome.
    public var onFullscreenAppearanceChanged: (@Sendable (Bool) -> Void)?
    /// Invoked on the main queue whenever Camera Control overlay becomes active/inactive.
    public var onActiveStateChanged: (@Sendable (Bool) -> Void)?

    // MARK: - State

    public private(set) var isControlsSupported: Bool = false
    public private(set) var isControlsActive: Bool = false
    public private(set) var isFullscreenAppearance: Bool = false

    private let sessionQueue: DispatchQueue
    private let actionQueue: DispatchQueue
    private let usesSharedSessionActionQueue: Bool

    private var zoomSlider: AVCaptureSystemZoomSlider?
    private var exposureBiasSlider: AVCaptureSystemExposureBiasSlider?
    private var aperturePicker: AVCaptureIndexPicker?
    private var presetPicker: AVCaptureIndexPicker?

    private var currentApertureStops: [Float] = []
    private var currentPinnedPresets: [UserPresetDTO] = []

    // MARK: - Initialization

    /// Initializes Camera Control management. Passing `actionQueue: sessionQueue` (default) keeps
    /// session configuration, control state, and `AVCaptureIndexPicker.selectedIndex` strictly
    /// confined to a single serial queue with zero cross-queue races.
    public init(
        sessionQueue: DispatchQueue,
        actionQueue: DispatchQueue? = nil
    ) {
        self.sessionQueue = sessionQueue
        let resolvedActionQueue = actionQueue ?? sessionQueue
        self.actionQueue = resolvedActionQueue
        self.usesSharedSessionActionQueue = (resolvedActionQueue === sessionQueue)
        super.init()
    }

    // MARK: - Full Configuration (Call on `sessionQueue`)

    /// Configures all Camera Control sliders & pickers on `session` for the active `device`.
    /// Must be invoked on `sessionQueue`. Pass `alreadyInConfiguration: true` when called inside an
    /// active `session.beginConfiguration() ... commitConfiguration()` block.
    public func configureControls(
        on session: AVCaptureSession,
        device: AVCaptureDevice,
        capabilities: CameraCapabilityProfile,
        pinnedPresets: [UserPresetDTO],
        selectedPresetID: UUID? = nil,
        currentAperture: Float? = nil,
        alreadyInConfiguration: Bool = false
    ) {
        guard session.supportsControls else {
            isControlsSupported = false
            return
        }
        isControlsSupported = true

        if !alreadyInConfiguration {
            session.beginConfiguration()
        }
        defer {
            if !alreadyInConfiguration {
                session.commitConfiguration()
            }
        }

        // Remove any stale controls from a previous camera device / configuration.
        for existing in session.controls {
            session.removeControl(existing)
        }
        zoomSlider = nil
        exposureBiasSlider = nil
        aperturePicker = nil
        presetPicker = nil

        // Attach controls delegate on sessionQueue for deterministic lifecycle events.
        session.setControlsDelegate(self, queue: sessionQueue)

        // 1. System Zoom Slider (only when the active camera/format genuinely supports zooming)
        if Self.supportsZoomSlider(for: device) {
            let zoom = AVCaptureSystemZoomSlider(device: device)
            if session.canAddControl(zoom) {
                session.addControl(zoom)
                zoomSlider = zoom
            }
        }

        // 2. System Exposure Bias Slider (only when EV bias range is non-degenerate)
        if device.minExposureTargetBias < device.maxExposureTargetBias {
            let exposure = AVCaptureSystemExposureBiasSlider(device: device)
            if session.canAddControl(exposure) {
                session.addControl(exposure)
                exposureBiasSlider = exposure
            }
        }

        // 3. Physical Variable Aperture Picker (iPhone 18 Pro main lens only)
        if capabilities.supportsVariableAperture && !capabilities.supportedApertureStops.isEmpty {
            let picker = makeAperturePicker(
                stops: capabilities.supportedApertureStops,
                currentAperture: currentAperture ?? capabilities.fixedAperture
            )
            if session.canAddControl(picker) {
                session.addControl(picker)
                aperturePicker = picker
                currentApertureStops = capabilities.supportedApertureStops
            }
        } else {
            currentApertureStops = []
        }

        // 4. Pinned Film Preset Picker
        let effectivePresets = sanitizePinnedPresets(pinnedPresets)
        if !effectivePresets.isEmpty {
            let picker = makePresetPicker(
                presets: effectivePresets,
                selectedPresetID: selectedPresetID
            )
            if session.canAddControl(picker) {
                session.addControl(picker)
                presetPicker = picker
                currentPinnedPresets = effectivePresets
            }
        } else {
            currentPinnedPresets = []
        }
    }

    // MARK: - Incremental Updates (Call on `sessionQueue`)

    /// Updates the physical aperture picker dynamically when the active lens changes
    /// (e.g., switching between iPhone 18 Pro 1x variable aperture and 0.5x/4x fixed aperture).
    public func updateApertureCapabilities(
        _ capabilities: CameraCapabilityProfile,
        on session: AVCaptureSession,
        currentAperture: Float? = nil
    ) {
        guard session.supportsControls else { return }

        let targetStops = capabilities.supportsVariableAperture ? capabilities.supportedApertureStops : []
        if targetStops == currentApertureStops {
            if let currentAperture = currentAperture {
                syncSelectedApertureOnSessionQueue(currentAperture)
            }
            return
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if let existingPicker = aperturePicker {
            session.removeControl(existingPicker)
            aperturePicker = nil
        }
        currentApertureStops = targetStops

        guard !targetStops.isEmpty else { return }

        let picker = makeAperturePicker(
            stops: targetStops,
            currentAperture: currentAperture ?? capabilities.fixedAperture
        )
        if session.canAddControl(picker) {
            session.addControl(picker)
            aperturePicker = picker
        }
    }

    /// Rebuilds the pinned preset picker whenever the user pins, unpins, or renames film presets.
    public func updatePinnedPresets(
        _ pinnedPresets: [UserPresetDTO],
        selectedPresetID: UUID? = nil,
        on session: AVCaptureSession
    ) {
        guard session.supportsControls else { return }

        let effectivePresets = sanitizePinnedPresets(pinnedPresets)
        let sameList = effectivePresets.map(\.id) == currentPinnedPresets.map(\.id)
            && effectivePresets.map(\.name) == currentPinnedPresets.map(\.name)

        if sameList {
            if let selectedPresetID = selectedPresetID {
                syncSelectedPresetOnSessionQueue(id: selectedPresetID)
            }
            return
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if let existingPicker = presetPicker {
            session.removeControl(existingPicker)
            presetPicker = nil
        }
        currentPinnedPresets = effectivePresets

        guard !effectivePresets.isEmpty else { return }

        let picker = makePresetPicker(
            presets: effectivePresets,
            selectedPresetID: selectedPresetID
        )
        if session.canAddControl(picker) {
            session.addControl(picker)
            presetPicker = picker
        }
    }

    /// Synchronizes the aperture picker index safely on `actionQueue` when changed from AI Director or UI.
    public func syncSelectedAperture(_ aperture: Float) {
        sessionQueue.async { [weak self] in
            self?.syncSelectedApertureOnSessionQueue(aperture)
        }
    }

    /// Synchronizes the preset picker index safely on `actionQueue` when changed from the viewfinder strip.
    public func syncSelectedPreset(id: UUID) {
        sessionQueue.async { [weak self] in
            self?.syncSelectedPresetOnSessionQueue(id: id)
        }
    }

    /// Removes all registered controls cleanly from `session` (must be called on `sessionQueue`).
    public func removeAllControls(from session: AVCaptureSession) {
        guard session.supportsControls else { return }
        session.beginConfiguration()
        for existing in session.controls {
            session.removeControl(existing)
        }
        session.setControlsDelegate(nil, queue: nil)
        session.commitConfiguration()

        zoomSlider = nil
        exposureBiasSlider = nil
        aperturePicker = nil
        presetPicker = nil
        currentApertureStops = []
        currentPinnedPresets = []
    }

    // MARK: - Private Builders & Strict Queue-Confined Sync

    private static func supportsZoomSlider(for device: AVCaptureDevice) -> Bool {
        guard device.activeFormat.videoMaxZoomFactor > 1.0,
              device.minAvailableVideoZoomFactor < device.maxAvailableVideoZoomFactor else {
            return false
        }
        return device.activeFormat.systemRecommendedVideoZoomRange != nil
    }

    private func makeAperturePicker(
        stops: [Float],
        currentAperture: Float
    ) -> AVCaptureIndexPicker {
        let titles = stops.map { VariableApertureBridge.formatApertureStop($0) }
        let picker = AVCaptureIndexPicker(
            "光圈",
            symbolName: "camera.aperture",
            localizedIndexTitles: titles
        )
        picker.accessibilityIdentifier = "lumina.cameraControl.aperture"

        let initialIndex = nearestStopIndex(to: currentAperture, in: stops)
        if initialIndex >= 0 && initialIndex < picker.numberOfIndexes {
            picker.selectedIndex = initialIndex
        }

        let capturedStops = stops
        picker.setActionQueue(actionQueue) { [weak self] selectedIndex in
            guard capturedStops.indices.contains(selectedIndex) else { return }
            let stop = capturedStops[selectedIndex]
            Task { @MainActor in
                LuminaHapticsEngine.shared.playApertureBladeClick()
            }
            self?.onApertureStopSelected?(stop)
        }
        return picker
    }

    private func makePresetPicker(
        presets: [UserPresetDTO],
        selectedPresetID: UUID?
    ) -> AVCaptureIndexPicker {
        let titles = presets.map { preset in
            let trimmed = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "原图" : trimmed
        }
        let picker = AVCaptureIndexPicker(
            "滤镜",
            symbolName: "camera.filters",
            localizedIndexTitles: titles
        )
        picker.accessibilityIdentifier = "lumina.cameraControl.presets"

        let initialIndex: Int
        if let targetID = selectedPresetID,
           let idx = presets.firstIndex(where: { $0.id == targetID }) {
            initialIndex = idx
        } else {
            initialIndex = 0
        }
        if initialIndex >= 0 && initialIndex < picker.numberOfIndexes {
            picker.selectedIndex = initialIndex
        }

        let capturedPresets = presets
        picker.setActionQueue(actionQueue) { [weak self] selectedIndex in
            guard capturedPresets.indices.contains(selectedIndex) else { return }
            Task { @MainActor in
                LuminaHapticsEngine.shared.playZoomGearTick()
            }
            self?.onPresetSelected?(capturedPresets[selectedIndex])
        }
        return picker
    }

    private func syncSelectedApertureOnSessionQueue(_ aperture: Float) {
        guard let picker = aperturePicker, !currentApertureStops.isEmpty else { return }
        let targetIndex = nearestStopIndex(to: aperture, in: currentApertureStops)
        applySelectedIndexOnActionQueue(picker: picker, index: targetIndex, isAperturePicker: true)
    }

    private func syncSelectedPresetOnSessionQueue(id: UUID) {
        guard let picker = presetPicker,
              let targetIndex = currentPinnedPresets.firstIndex(where: { $0.id == id }) else {
            return
        }
        applySelectedIndexOnActionQueue(picker: picker, index: targetIndex, isAperturePicker: false)
    }

    /// Guarantees `AVCaptureIndexPicker.selectedIndex` is ONLY read/mutated on `actionQueue`
    /// with active picker identity and `0 ..< picker.numberOfIndexes` bounds validation.
    private func applySelectedIndexOnActionQueue(
        picker: AVCaptureIndexPicker,
        index: Int,
        isAperturePicker: Bool
    ) {
        let mutate: @Sendable () -> Void = { [weak self, weak picker] in
            guard let self = self, let picker = picker else { return }
            let currentActive = isAperturePicker ? self.aperturePicker : self.presetPicker
            guard currentActive === picker else { return }
            guard index >= 0 && index < picker.numberOfIndexes else { return }
            if picker.selectedIndex != index {
                picker.selectedIndex = index
            }
        }

        if usesSharedSessionActionQueue {
            mutate()
        } else {
            actionQueue.async(execute: mutate)
        }
    }

    private func nearestStopIndex(to aperture: Float, in stops: [Float]) -> Int {
        guard !stops.isEmpty, aperture.isFinite, aperture > 0 else { return 0 }
        let targetLog = log2(Double(max(aperture, 0.5)))
        var bestIndex = 0
        var bestDistance = Double.greatestFiniteMagnitude
        for (idx, stop) in stops.enumerated() {
            let distance = abs(log2(Double(max(stop, 0.5))) - targetLog)
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = idx
            }
        }
        return bestIndex
    }

    private func sanitizePinnedPresets(_ presets: [UserPresetDTO]) -> [UserPresetDTO] {
        var seen = Set<UUID>()
        var result: [UserPresetDTO] = []
        for preset in presets {
            if seen.insert(preset.id).inserted {
                result.append(preset)
                if result.count >= 12 { break }
            }
        }
        return result
    }
}

// MARK: - AVCaptureSessionControlsDelegate

@available(iOS 18.0, *)
extension CameraControlManager: AVCaptureSessionControlsDelegate {

    public func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {
        isControlsActive = true
        DispatchQueue.main.async { [weak self] in
            self?.onActiveStateChanged?(true)
        }
    }

    public func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {
        isFullscreenAppearance = true
        DispatchQueue.main.async { [weak self] in
            self?.onFullscreenAppearanceChanged?(true)
        }
    }

    public func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {
        isFullscreenAppearance = false
        DispatchQueue.main.async { [weak self] in
            self?.onFullscreenAppearanceChanged?(false)
        }
    }

    public func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {
        isControlsActive = false
        isFullscreenAppearance = false
        DispatchQueue.main.async { [weak self] in
            self?.onFullscreenAppearanceChanged?(false)
            self?.onActiveStateChanged?(false)
        }
    }
}
