@preconcurrency import AVFoundation
@preconcurrency import AVKit
import LuminaCore
@preconcurrency import PhotosUI
import SwiftUI
@preconcurrency import UIKit

/// Minimal, one-handed pro camera viewfinder built for iPhone 16 & iPhone 18 Pro.
///
/// Layout (from top to bottom):
/// - Top bar: Capture format toggle (ProRAW/RAW/HEIF), Highlight clip warning pill, AI Director mode toggle, Settings
/// - Live 60fps Display P3 `MetalPreviewView` + rule-of-thirds grid + `DirectorHUDOverlay` + `VoiceCommandBar`
/// - Dynamic optical/in-sensor zoom wheel (`0.5/1/2` on iPhone 16; `0.5/1/2/4/8` on iPhone 18 Pro)
///   + conditional iPhone 18 Pro physical aperture stop strip (`ƒ/1.48 / 1.8 / 2.8 / 4.0`)
/// - Pinned private film preset strip (`原图 | 富士 CC | 日落暖金 | 雨夜青橙 | +`)
/// - Bottom action bar: Latest photo / Photos import | Shutter (tap = single, long-press = burst) | `🎙AI` Director/Voice
@MainActor
public struct ViewfinderScreen: View {
    @ObservedObject public var cameraEngine: CameraEngine
    @ObservedObject public var settings: AppSettings
    @ObservedObject public var persistenceStore: LuminaPersistenceStore
    @ObservedObject public var speechRecognizer: SpeechCommandRecognizer
    public let deepSeekClient: DeepSeekClient
    public let directorCoordinator: DirectorRequestCoordinator
    public let photoExporter: PhotoExportActor

    // Director HUD state
    @State private var latestDecision: DirectorDecision?
    @State private var smoothedGuideBox: GuideBox?
    @State private var guideBoxSmoother = GuideBoxSmoother()
    @State private var isAnalyzingDirector: Bool = false
    @State private var directorErrorToast: String?
    @State private var showVoiceCommandOverlay: Bool = false
    @State private var focusReticlePoint: CGPoint?
    @State private var shutterFlashOpacity: Double = 0.0

    private enum ActiveFullScreenCover: Identifiable {
        case darkroom(DarkroomSessionInput)
        case burst

        var id: String {
            switch self {
            case .darkroom(let input): return "darkroom-\(input.id.uuidString)"
            case .burst: return "burst"
            }
        }
    }

    // Latest capture & navigation sheets
    @State private var latestThumbnail: UIImage?
    @State private var latestCapturedLocalID: String?
    @State private var activeCover: ActiveFullScreenCover?
    @State private var pendingCover: ActiveFullScreenCover?
    @State private var showPresetLibrary: Bool = false
    @State private var showSettings: Bool = false
    @State private var showApertureStrip: Bool = false
    @State private var showPhotosPicker: Bool = false
    @State private var selectedPhotoPickerItem: PhotosPickerItem?

    public init(
        cameraEngine: CameraEngine,
        settings: AppSettings,
        persistenceStore: LuminaPersistenceStore,
        speechRecognizer: SpeechCommandRecognizer,
        deepSeekClient: DeepSeekClient,
        directorCoordinator: DirectorRequestCoordinator,
        photoExporter: PhotoExportActor = .shared
    ) {
        self.cameraEngine = cameraEngine
        self.settings = settings
        self.persistenceStore = persistenceStore
        self.speechRecognizer = speechRecognizer
        self.deepSeekClient = deepSeekClient
        self.directorCoordinator = directorCoordinator
        self.photoExporter = photoExporter
    }

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                if !cameraEngine.isCameraControlsFullscreen {
                    topBar
                }

                // Live Metal Viewfinder Surface + Overlays
                viewfinderCanvas
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .padding(.horizontal, 4)

                if !cameraEngine.isCameraControlsFullscreen {
                    bottomControlDeck
                }
            }
        }
        .statusBarHidden(true)
        .preferredColorScheme(.dark)
        // iPhone 16 & iPhone 18 Pro Hardware Camera Control shutter button
        .onCameraCaptureEvent { event in
            if event.phase == .ended {
                triggerSingleCapture()
            }
        }
        .onAppear {
            cameraEngine.startSession()
            syncCaptureFormatPreference()
            cameraEngine.setPinnedPresets(
                persistenceStore.pinnedPresets,
                selectedPresetID: cameraEngine.activePresetID
            )
        }
        .onDisappear {
            Task { await directorCoordinator.cancelCurrent() }
        }
        .onChange(of: persistenceStore.pinnedPresets) { _, updated in
            cameraEngine.setPinnedPresets(updated, selectedPresetID: cameraEngine.activePresetID)
        }
        .onChange(of: settings.preferProRAW) { _, _ in
            syncCaptureFormatPreference()
        }
        .onChange(of: cameraEngine.capabilities.supportsProRAW) { _, _ in
            syncCaptureFormatPreference()
        }
        .onChange(of: settings.directorMode) { _, newMode in
            if newMode == .off {
                Task { await directorCoordinator.cancelCurrent() }
                latestDecision = nil
                guideBoxSmoother.reset()
                smoothedGuideBox = nil
            }
        }
        .photosPicker(
            isPresented: $showPhotosPicker,
            selection: $selectedPhotoPickerItem,
            matching: .images,
            photoLibrary: .shared()
        )
        .onChange(of: selectedPhotoPickerItem) { _, newItem in
            guard let newItem else { return }
            Task { await openPickedPhotoInDarkroom(newItem) }
        }
        // Auto-Patrol 2.5s director loop (automatically suspends on thermal >= .serious or sheets open)
        .task(id: autoPatrolTaskKey) {
            await runAutoPatrolLoop()
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(
                settings: settings,
                capabilities: cameraEngine.capabilities,
                deepSeekClient: deepSeekClient
            )
        }
        .sheet(isPresented: $showPresetLibrary) {
            PresetLibraryView(
                presets: persistenceStore.presets,
                activePresetID: cameraEngine.activePresetID,
                previewSampleImage: cameraEngine.captureCurrentPreviewCGImage().map { UIImage(cgImage: $0) },
                onSelectPreset: { preset in
                    cameraEngine.applyPreset(preset)
                },
                onTogglePin: { preset in
                    persistenceStore.togglePinPreset(id: preset.id)
                },
                onDuplicatePreset: { preset in
                    let copy = UserPresetDTO(
                        name: "\(preset.name) 副本",
                        recipe: preset.recipe,
                        thumbnailData: preset.thumbnailData,
                        isPinnedToViewfinder: false
                    )
                    persistenceStore.savePreset(copy)
                },
                onDeletePreset: { preset in
                    persistenceStore.deletePreset(id: preset.id)
                },
                onRenamePreset: { preset, newName in
                    var updated = preset
                    updated.name = newName
                    updated.updatedAt = Date()
                    persistenceStore.savePreset(updated)
                }
            )
        }
        .fullScreenCover(item: $activeCover, onDismiss: {
            promotePendingCoverIfNeeded()
        }) { cover in
            switch cover {
            case .darkroom(let input):
                DarkroomScreen(
                    input: input,
                    settings: settings,
                    deepSeekClient: deepSeekClient,
                    photoExporter: photoExporter,
                    speechRecognizer: speechRecognizer,
                    persistenceStore: persistenceStore,
                    burstFrames: cameraEngine.burstBuffer,
                    onOpenBurstPicker: {
                        pendingCover = .burst
                        activeCover = nil
                    }
                )
            case .burst:
                BurstPickerView(
                    frames: cameraEngine.burstBuffer,
                    deepSeekClient: deepSeekClient,
                    photoExporter: photoExporter,
                    hasAPIKey: settings.hasAPIKey,
                    onKeepWinner: { winner, savedLocalID in
                        latestCapturedLocalID = savedLocalID
                        if let cg = winner.previewCGImage {
                            latestThumbnail = UIImage(cgImage: cg)
                        } else if let img = UIImage(data: winner.imageData) {
                            latestThumbnail = img
                        }
                        let existing = savedLocalID.flatMap { persistenceStore.fetchProject(phAssetLocalID: $0) }
                        let nextInput = DarkroomSessionInput.fromCapturedPhoto(
                            winner,
                            phAssetLocalID: savedLocalID,
                            existingProject: existing
                        )
                        cameraEngine.clearBurstBuffer()
                        pendingCover = .darkroom(nextInput)
                    },
                    onDiscardAll: {
                        cameraEngine.clearBurstBuffer()
                    }
                )
            }
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 8) {
            // Capture format toggle (ProRAW / RAW / HEIF)
            Button {
                cycleCaptureFormat()
            } label: {
                Text(cameraEngine.captureFormat.displayName)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(cameraEngine.captureFormat == .heif ? .white.opacity(0.85) : .black)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        cameraEngine.captureFormat == .heif ? Color.white.opacity(0.14) : Color("AccentColor"),
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换拍摄格式 RAW 或 HEIF")

            // Highlight clip indicator
            highlightClipBadge

            Spacer(minLength: 4)

            // AI Director mode switch (Manual / Auto-Patrol 2.5s / Off)
            Button {
                settings.directorMode = settings.directorMode.next
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: settings.directorMode.systemImage)
                        .font(.system(size: 11, weight: .semibold))
                    Text(directorModeBadgeLabel)
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(settings.directorMode == .off ? .white.opacity(0.55) : .white)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    settings.directorMode == .autoPatrol
                        ? Color("AccentColor").opacity(0.28)
                        : Color.white.opacity(0.12),
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(
                        settings.directorMode == .autoPatrol ? Color("AccentColor") : Color.clear,
                        lineWidth: 0.8
                    )
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换 AI 导演模式")

            // Flip front/rear camera
            Button {
                cameraEngine.toggleCameraPosition()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换前后镜头")

            // Settings
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开设置")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var highlightClipBadge: some View {
        let clipPct = cameraEngine.telemetry.highlightClipPct
        let isWarning = clipPct >= 5.0
        return HStack(spacing: 4) {
            Image(systemName: isWarning ? "sun.max.trianglebadge.exclamationmark.fill" : "chart.bar.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isWarning ? Color.orange : Color.white.opacity(0.65))
            Text(isWarning ? "高光溢出 \(Int(clipPct.rounded()))%" : "高光 \(Int(clipPct.rounded()))%")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(isWarning ? Color.orange : Color.white.opacity(0.75))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            isWarning ? Color.orange.opacity(0.18) : Color.white.opacity(0.08),
            in: Capsule()
        )
    }

    private var directorModeBadgeLabel: String {
        if settings.directorMode == .autoPatrol {
            if cameraEngine.shouldPauseAutoPatrol {
                return "巡检(温控暂停)"
            }
            return String(format: "巡检 %.1fs", settings.autoPatrolInterval)
        }
        return "AI:\(settings.directorMode.shortLabel)"
    }

    // MARK: - Viewfinder Canvas (Metal Preview + Grid + HUD + Voice Bar)

    private var viewfinderCanvas: some View {
        GeometryReader { geo in
            ZStack {
                MetalPreviewView(
                    cameraEngine: cameraEngine,
                    contentMode: .aspectFill,
                    onTapToFocus: { normalizedPoint in
                        showFocusReticle(at: normalizedPoint, in: geo.size)
                    }
                )

                if settings.showGridOverlay {
                    RuleOfThirdsGridOverlay()
                        .allowsHitTesting(false)
                }

                // Focus reticle animation
                if let reticle = focusReticlePoint {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color("AccentColor"), lineWidth: 1.5)
                        .frame(width: 66, height: 66)
                        .position(reticle)
                        .allowsHitTesting(false)
                        .transition(.scale(scale: 1.25).combined(with: .opacity))
                }

                // Shutter flash pulse
                Color.black
                    .opacity(shutterFlashOpacity)
                    .allowsHitTesting(false)

                // Director HUD Overlay
                if !cameraEngine.isCameraControlsFullscreen {
                    DirectorHUDOverlay(
                        decision: settings.directorMode == .off ? nil : latestDecision,
                        smoothedGuideBox: settings.directorMode == .off ? nil : smoothedGuideBox,
                        telemetry: cameraEngine.telemetry,
                        capabilities: cameraEngine.capabilities,
                        activeHardwarePlan: cameraEngine.lastSolvedPlan,
                        isHardwareLockedByAI: cameraEngine.isHardwareLockedByAI,
                        isAnalyzing: isAnalyzingDirector,
                        lightingShiftWarning: cameraEngine.isAmbientLightChangedWarning
                            ? "环境光已明显变化，点此恢复自动测光"
                            : nil,
                        thermalWarning: thermalBannerText,
                        enableHaptics: settings.enableHaptics,
                        onResetToAuto: {
                            Task { await cameraEngine.resetToAutomatic() }
                        },
                        onApplySuggestedPreset: { suggestedName in
                            applySuggestedPreset(named: suggestedName)
                        }
                    )
                }

                // Live Hold-to-Talk Voice Command Bar
                if showVoiceCommandOverlay {
                    VStack {
                        Spacer()
                        VoiceCommandBar(
                            recognizer: speechRecognizer,
                            onCancel: {
                                showVoiceCommandOverlay = false
                            },
                            onSubmit: { spoken in
                                showVoiceCommandOverlay = false
                                Task { await triggerDirectorAnalysis(userIntent: spoken) }
                            }
                        )
                        .padding(.horizontal, 12)
                        .padding(.bottom, 58)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                // Transient error / status toast
                if let toast = directorErrorToast ?? cameraEngine.lastErrorMessage {
                    VStack {
                        Text(toast)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.black.opacity(0.78), in: Capsule())
                            .overlay(Capsule().strokeBorder(.orange.opacity(0.6), lineWidth: 0.8))
                            .padding(.top, 12)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }

                // Burst capture indicator
                if cameraEngine.isCapturingBurst {
                    VStack {
                        HStack(spacing: 6) {
                            Circle().fill(.red).frame(width: 8, height: 8)
                            Text("连拍中 \(cameraEngine.burstBuffer.count)/5")
                                .font(.caption.monospacedDigit().weight(.bold))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.75), in: Capsule())
                        .padding(.top, 14)
                        Spacer()
                    }
                }

                // Authorization or session interruption overlay
                if cameraEngine.authorizationStatus == .denied || cameraEngine.authorizationStatus == .restricted {
                    cameraPermissionOverlay
                } else if cameraEngine.isSessionInterrupted {
                    sessionInterruptionOverlay
                }
            }
        }
    }

    private var thermalBannerText: String? {
        switch cameraEngine.thermalDegradationLevel {
        case .none:
            return nil
        case .moderate:
            return "机身温度较高：已自动暂停 AI 自动巡检与实时虚化预览"
        case .severe:
            return "机身过热保护：已切换硬件直出预览以保障稳定拍摄"
        }
    }

    private var cameraPermissionOverlay: some View {
        VStack(spacing: 12) {
            Image(systemName: "camera.fill")
                .font(.largeTitle)
                .foregroundStyle(Color("AccentColor"))
            Text("需要相机访问权限")
                .font(.headline)
            Text("请在系统“设置 -> Lumina”中开启相机权限，即可启动 60fps Display P3 专业取景器。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                Link("前往系统设置", destination: settingsURL)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color("AccentColor"), in: Capsule())
            }
        }
        .padding(24)
        .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 20))
    }

    private var sessionInterruptionOverlay: some View {
        VStack(spacing: 8) {
            Image(systemName: "pause.circle.fill")
                .font(.title)
                .foregroundStyle(.orange)
            Text(cameraEngine.interruptionMessage ?? "相机预览暂时中断，恢复后自动继续")
                .font(.caption.weight(.medium))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
        }
        .padding(18)
        .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Bottom Control Deck (Zoom Wheel, Variable Aperture, Presets, Shutter, AI Voice)

    private var bottomControlDeck: some View {
        VStack(spacing: 10) {
            // Dynamic Zoom Wheel + Conditional iPhone 18 Pro Physical Aperture Control
            HStack(spacing: 8) {
                zoomWheel

                if cameraEngine.capabilities.supportsVariableAperture,
                   !cameraEngine.capabilities.supportedApertureStops.isEmpty {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            showApertureStrip.toggle()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "camera.aperture")
                                .font(.system(size: 11, weight: .semibold))
                            Text(VariableApertureBridge.formatApertureStop(cameraEngine.telemetry.aperture))
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                        }
                        .foregroundStyle(showApertureStrip ? .black : Color("AccentColor"))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(
                            showApertureStrip ? Color("AccentColor") : Color.white.opacity(0.12),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("切换实体可变光圈档位")
                }
            }
            .padding(.top, 8)

            // Expandable iPhone 18 Pro Physical Aperture Stops Strip (f/1.48 / 1.8 / 2.8 / 4.0)
            if showApertureStrip && cameraEngine.capabilities.supportsVariableAperture {
                HStack(spacing: 8) {
                    ForEach(cameraEngine.capabilities.supportedApertureStops, id: \.self) { stop in
                        let isSelected = abs(cameraEngine.telemetry.aperture - stop) < 0.12
                        Button {
                            cameraEngine.setPhysicalAperture(stop)
                        } label: {
                            Text(VariableApertureBridge.formatApertureStop(stop))
                                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(isSelected ? .black : .white)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .background(
                                    isSelected ? Color("AccentColor") : Color.white.opacity(0.10),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            // Pinned Private Film Preset Strip
            pinnedPresetStrip

            // Primary Shutter Bar: Gallery/Darkroom | Shutter (+Burst) | AI Voice/Director
            HStack {
                galleryAndDarkroomButton
                Spacer()
                shutterControlCluster
                Spacer()
                VoiceDirectorButton(
                    isAnalyzing: isAnalyzingDirector,
                    isListening: speechRecognizer.isListening,
                    audioLevel: speechRecognizer.audioLevel,
                    onSingleTapDirector: {
                        Task { await triggerDirectorAnalysis(userIntent: nil) }
                    },
                    onHoldStartListening: {
                        startVoiceCommandCapture()
                    },
                    onHoldEndListening: {
                        endVoiceCommandCapture()
                    }
                )
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        }
        .background(Color.black)
    }

    private var zoomWheel: some View {
        let stops = cameraEngine.capabilities.availableZoomFactors
        let currentZoom = cameraEngine.telemetry.zoomFactor

        return HStack(spacing: 6) {
            ForEach(stops, id: \.self) { factor in
                let isSelected = isZoomFactorActive(factor, current: currentZoom, allStops: stops)
                Button {
                    cameraEngine.setDisplayZoomFactor(factor, animated: true)
                } label: {
                    Text(formatZoomStop(factor, isSelected: isSelected))
                        .font(.system(size: isSelected ? 12 : 11, weight: isSelected ? .bold : .medium, design: .monospaced))
                        .foregroundStyle(isSelected ? Color("AccentColor") : .white.opacity(0.8))
                        .frame(minWidth: 34, minHeight: 30)
                        .background(
                            Circle()
                                .fill(isSelected ? Color.white.opacity(0.18) : Color.white.opacity(0.07))
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(isSelected ? Color("AccentColor").opacity(0.85) : Color.clear, lineWidth: 1.0)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.white.opacity(0.06), in: Capsule())
    }

    private var pinnedPresetStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(persistenceStore.pinnedPresets) { preset in
                    let isSelected = cameraEngine.activePresetID == preset.id
                    Button {
                        cameraEngine.applyPreset(preset)
                    } label: {
                        Text(preset.name)
                            .font(.caption.weight(isSelected ? .bold : .medium))
                            .foregroundStyle(isSelected ? .black : .white.opacity(0.82))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? Color("AccentColor") : Color.white.opacity(0.10),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    showPresetLibrary = true
                } label: {
                    Image(systemName: "plus")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开私人胶片预设库")
            }
            .padding(.horizontal, 14)
        }
    }

    private var galleryAndDarkroomButton: some View {
        Button {
            if let captured = cameraEngine.lastCapturedPhoto {
                let existing = latestCapturedLocalID.flatMap { persistenceStore.fetchProject(phAssetLocalID: $0) }
                presentFullScreenCover(.darkroom(DarkroomSessionInput.fromCapturedPhoto(
                    captured,
                    phAssetLocalID: latestCapturedLocalID,
                    existingProject: existing
                )))
            } else {
                showPhotosPicker = true
            }
        } label: {
            thumbnailBox
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                showPhotosPicker = true
            } label: {
                Label("从系统相册导入精修", systemImage: "photo.on.rectangle")
            }
            if !cameraEngine.burstBuffer.isEmpty {
                Button {
                    presentFullScreenCover(.burst)
                } label: {
                    Label("打开连拍挑片 (\(cameraEngine.burstBuffer.count)张)", systemImage: "square.stack.3d.down.right")
                }
            }
        }
        .accessibilityLabel("打开 AI 暗房或系统相册")
    }

    private var thumbnailBox: some View {
        ZStack {
            if let latestThumbnail {
                Image(uiImage: latestThumbnail)
                    .resizable()
                    .scaledToFill()
            } else {
                Color.white.opacity(0.12)
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 18))
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .frame(width: 50, height: 50)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.white.opacity(0.35), lineWidth: 1.0)
        )
    }

    private var shutterControlCluster: some View {
        VStack(spacing: 4) {
            ZStack {
                Circle()
                    .strokeBorder(.white, lineWidth: 3.5)
                    .frame(width: 74, height: 74)

                Circle()
                    .fill(cameraEngine.isCapturingBurst ? Color("AccentColor") : Color.white)
                    .frame(width: 62, height: 62)
                    .scaleEffect(cameraEngine.isCapturingPhoto ? 0.86 : 1.0)
                    .animation(.easeOut(duration: 0.12), value: cameraEngine.isCapturingPhoto)
            }
            .contentShape(Circle())
            .onTapGesture {
                triggerSingleCapture()
            }
            .onLongPressGesture(minimumDuration: 0.35) {
                triggerBurstCapture()
            }
            .accessibilityLabel("快门：轻点拍单张，长按连拍 5 张并 AI 挑片")

            Text("长按连拍")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))
        }
    }

    // MARK: - Actions & Pipelines

    private var autoPatrolTaskKey: String {
        "\(settings.directorMode.rawValue)-\(settings.autoPatrolInterval)-\(cameraEngine.shouldPauseAutoPatrol)-\(activeCover != nil)-\(showSettings)"
    }

    private func runAutoPatrolLoop() async {
        guard settings.directorMode == .autoPatrol,
              !cameraEngine.shouldPauseAutoPatrol,
              activeCover == nil,
              !showSettings else {
            return
        }

        while !Task.isCancelled {
            let intervalNs = UInt64(max(1.5, settings.autoPatrolInterval) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: intervalNs)
            guard !Task.isCancelled else { break }

            guard settings.directorMode == .autoPatrol,
                  settings.hasAPIKey,
                  cameraEngine.isSessionRunning,
                  !cameraEngine.shouldPauseAutoPatrol,
                  !cameraEngine.isCapturingPhoto,
                  !cameraEngine.isCapturingBurst,
                  !speechRecognizer.isListening else {
                continue
            }

            await triggerDirectorAnalysis(userIntent: nil, silentOnMissingKey: true)
        }
    }

    private func triggerDirectorAnalysis(userIntent: String?, silentOnMissingKey: Bool = false) async {
        if !settings.hasAPIKey {
            if !silentOnMissingKey {
                flashToast("请先在设置中填写 DeepSeek API Key 以启用 AI 导演控光")
            }
            return
        }

        await settings.syncClient(deepSeekClient)

        let encodedFrame: EncodedImageResult
        do {
            encodedFrame = try cameraEngine.captureCurrentPreviewForAI(preset: .viewfinder)
        } catch {
            if !silentOnMissingKey {
                flashToast(error.localizedDescription)
            }
            return
        }

        let telemetrySnapshot = cameraEngine.telemetry
        let capabilitiesSnapshot = cameraEngine.capabilities

        isAnalyzingDirector = true
        defer { isAnalyzingDirector = false }

        do {
            let decision = try await directorCoordinator.requestAnalysis(
                imageData: encodedFrame.jpegData,
                telemetry: telemetrySnapshot,
                capabilities: capabilitiesSnapshot,
                userIntent: userIntent
            )
            latestDecision = decision
            smoothedGuideBox = guideBoxSmoother.update(guideBox: decision.guideBox)
            _ = await cameraEngine.apply(directorDecision: decision)
        } catch let dsError as DeepSeekError where dsError == .cancelled {
            // Superseded by newer frame or user action — ignore cleanly.
        } catch {
            if !silentOnMissingKey {
                flashToast(error.localizedDescription)
            }
        }
    }

    private func startVoiceCommandCapture() {
        showVoiceCommandOverlay = true
        Task {
            do {
                try await speechRecognizer.startListening()
            } catch {
                flashToast(error.localizedDescription)
            }
        }
    }

    private func endVoiceCommandCapture() {
        Task {
            let spoken = await speechRecognizer.stopListening()
            showVoiceCommandOverlay = false
            let trimmed = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                await triggerDirectorAnalysis(userIntent: trimmed)
            }
        }
    }

    private func triggerSingleCapture() {
        guard !cameraEngine.isCapturingPhoto, !cameraEngine.isCapturingBurst else { return }

        // Crisp shutter blink feedback
        withAnimation(.easeIn(duration: 0.05)) { shutterFlashOpacity = 0.65 }
        Task {
            try? await Task.sleep(nanoseconds: 70_000_000)
            withAnimation(.easeOut(duration: 0.14)) { shutterFlashOpacity = 0.0 }
        }

        Task {
            do {
                let photo = try await cameraEngine.capturePhoto()
                if let cg = photo.previewCGImage {
                    latestThumbnail = UIImage(cgImage: cg)
                } else if let img = UIImage(data: photo.imageData) {
                    latestThumbnail = img
                }

                // Persist original + non-destructive live recipe off-main-thread via serial PhotoExportActor
                let exported = try await photoExporter.saveCapturedPhoto(photo)
                latestCapturedLocalID = exported.phAssetLocalID
                let project = PhotoProjectDTO(
                    id: photo.id,
                    phAssetLocalID: exported.phAssetLocalID,
                    telemetry: photo.telemetry,
                    currentRecipe: exported.appliedRecipe
                )
                persistenceStore.saveProject(project)
            } catch {
                flashToast(error.localizedDescription)
            }
        }
    }

    private func triggerBurstCapture() {
        guard !cameraEngine.isCapturingBurst, !cameraEngine.isCapturingPhoto else { return }
        Task {
            do {
                let frames = try await cameraEngine.captureBurst(count: 5, intervalSeconds: 0.16)
                if frames.count >= 2 {
                    presentFullScreenCover(.burst)
                } else if let single = frames.first {
                    let exported = try? await photoExporter.saveCapturedPhoto(single)
                    latestCapturedLocalID = exported?.phAssetLocalID
                    presentFullScreenCover(.darkroom(DarkroomSessionInput.fromCapturedPhoto(
                        single,
                        phAssetLocalID: exported?.phAssetLocalID
                    )))
                }
            } catch {
                flashToast(error.localizedDescription)
            }
        }
    }

    private func presentFullScreenCover(_ cover: ActiveFullScreenCover) {
        if activeCover == nil {
            activeCover = cover
        } else {
            pendingCover = cover
            activeCover = nil
        }
    }

    private func promotePendingCoverIfNeeded() {
        guard activeCover == nil, let next = pendingCover else { return }
        pendingCover = nil
        activeCover = next
    }

    private func openPickedPhotoInDarkroom(_ item: PhotosPickerItem) async {
        defer { selectedPhotoPickerItem = nil }

        if let localID = item.itemIdentifier, !localID.isEmpty {
            do {
                let loaded = try await photoExporter.loadAssetForDarkroom(localIdentifier: localID)
                let existing = persistenceStore.fetchProject(phAssetLocalID: localID)
                presentFullScreenCover(.darkroom(DarkroomSessionInput.fromLoadedAsset(loaded, existingProject: existing)))
                return
            } catch {
                // Fall back to Transferable bytes below if full PhotoKit read fails.
            }
        }

        if let data = try? await item.loadTransferable(type: Data.self), !data.isEmpty {
            presentFullScreenCover(.darkroom(DarkroomSessionInput(
                phAssetLocalID: item.itemIdentifier,
                imageData: data,
                isRAW: false
            )))
        }
    }

    private func cycleCaptureFormat() {
        if cameraEngine.capabilities.supportsProRAW {
            let next: CapturePhotoFormat
            switch cameraEngine.captureFormat {
            case .heif: next = .proRAW
            case .proRAW: next = .heif
            case .raw: next = .heif
            }
            cameraEngine.setCaptureFormat(next)
            settings.preferProRAW = (next == .proRAW)
        } else {
            let next: CapturePhotoFormat = (cameraEngine.captureFormat == .heif) ? .raw : .heif
            cameraEngine.setCaptureFormat(next)
            settings.preferProRAW = (next == .raw)
        }
    }

    private func syncCaptureFormatPreference() {
        if settings.preferProRAW {
            cameraEngine.setCaptureFormat(cameraEngine.capabilities.supportsProRAW ? .proRAW : .raw)
        } else {
            cameraEngine.setCaptureFormat(.heif)
        }
    }

    private func applySuggestedPreset(named name: String) {
        if let match = persistenceStore.presets.first(where: {
            $0.name.localizedCaseInsensitiveContains(name) || name.localizedCaseInsensitiveContains($0.name)
        }) {
            cameraEngine.applyPreset(match)
            flashToast("已套用推荐预设：\(match.name)")
        } else if let liveRecipe = latestDecision?.livePreviewRecipe {
            cameraEngine.setLiveRecipe(liveRecipe, presetID: nil)
            flashToast("已应用推荐实时色彩配方")
        }
    }

    private func showFocusReticle(at normalizedPoint: CGPoint, in size: CGSize) {
        let point = CGPoint(x: normalizedPoint.x * size.width, y: normalizedPoint.y * size.height)
        withAnimation(.spring(response: 0.22, dampingFraction: 0.78)) {
            focusReticlePoint = point
        }
        Task {
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            if focusReticlePoint == point {
                withAnimation(.easeOut(duration: 0.25)) {
                    focusReticlePoint = nil
                }
            }
        }
    }

    private func flashToast(_ message: String) {
        directorErrorToast = message
        Task {
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            if directorErrorToast == message {
                directorErrorToast = nil
            }
        }
    }

    // MARK: - Zoom Formatting Helpers

    private func isZoomFactorActive(_ factor: Double, current: Double, allStops: [Double]) -> Bool {
        guard let closest = allStops.min(by: { abs($0 - current) < abs($1 - current) }) else {
            return false
        }
        return abs(closest - factor) < 0.01
    }

    private func formatZoomStop(_ factor: Double, isSelected: Bool) -> String {
        let base: String
        if abs(factor.rounded() - factor) < 0.05 {
            base = "\(Int(factor.rounded()))"
        } else {
            base = String(format: "%.1f", factor)
        }
        return isSelected ? "\(base)x" : base
    }
}

// MARK: - Rule-of-Thirds Composition Grid

private struct RuleOfThirdsGridOverlay: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            Path { path in
                for i in 1...2 {
                    let x = w * CGFloat(i) / 3.0
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: h))

                    let y = h * CGFloat(i) / 3.0
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: w, y: y))
                }
            }
            .stroke(Color.white.opacity(0.16), lineWidth: 0.6)
        }
    }
}
