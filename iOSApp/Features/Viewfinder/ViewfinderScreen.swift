@preconcurrency import AVFoundation
@preconcurrency import AVKit
import ImageIO
import LuminaCore
@preconcurrency import PhotosUI
import SwiftUI
@preconcurrency import UIKit

/// V2.3 Zero-Lag Lumina Viewfinder — Apple Native Camera Architecture:
///
/// - **Zero 65Hz Root Storm**: Holds `motionTracker` as a plain non-observed `let` reference so
///   20–60Hz gyro updates NEVER re-evaluate `ViewfinderScreen.body` (only isolated HUD leaves & ~0Hz
///   `AlignmentBadgeModel` observe motion state!).
/// - **Portrait-Lock-Immune Gravity Rotation**: Window stays locked to Portrait (`Info.plist`) so `MTKView`
///   NEVER rebuilds or flashes; `DeviceOrientationModel` (`0Hz` idle) smoothly rotates all icons, pills,
///   HUD arrows/reticle/horizon/telemetry bar, and `16:9` aspect framing by `0° / +90° / -90°` via CoreMotion gravity.
/// - **Hands-Free Auto-Steady Guidance**: Driven by `SteadyHoldDetector` (`0.55s` steady upright trigger,
///   quiet while moving, auto-re-arms on shutter or `>= 22°` scene turn, respects `✕` dismiss cooldown).
/// - **Ironclad Zero-Fake-Green Invariant**: ONLY turns emerald `拍！` when DeepSeek Vision has JUST
///   verified the CURRENT frame and `GuidanceStateMachine.shouldAcceptVerificationPass(decision:)` is `true`
///   (`defects.isEmpty && guidance?.isAligned == true`). Zero timeout/error/round-cap fake greens!
@MainActor
public struct ViewfinderScreen: View {
    @Environment(\.scenePhase) private var scenePhase

    @ObservedObject public var cameraEngine: CameraEngine
    // Plain non-observed reference — eliminates 65Hz root SwiftUI re-evaluation storm!
    public let motionTracker: MotionGuidanceTracker
    // 0Hz-idle gravity orientation model (publishes ONLY on discrete 90° physical turns!)
    @ObservedObject public var orientationModel: DeviceOrientationModel
    @ObservedObject public var settings: AppSettings
    @ObservedObject public var persistenceStore: LuminaPersistenceStore
    @ObservedObject public var speechRecognizer: SpeechCommandRecognizer
    @ObservedObject public var updateChecker: AppUpdateChecker
    public let deepSeekClient: DeepSeekClient
    public let directorCoordinator: DirectorRequestCoordinator
    public let photoExporter: PhotoExportActor

    private enum SelfTimerDuration: Int, CaseIterable {
        case off = 0
        case three = 3
        case ten = 10

        var next: SelfTimerDuration {
            switch self {
            case .off: return .three
            case .three: return .ten
            case .ten: return .off
            }
        }

        var badgeLabel: String? {
            switch self {
            case .off: return nil
            case .three: return "3s"
            case .ten: return "10s"
            }
        }
    }

    // Director, verification & slow-LTE concurrency guards
    @State private var isAnalyzingDirector: Bool = false
    @State private var isSlowNetworkAnalyzing: Bool = false
    @State private var slowNetworkHintTask: Task<Void, Never>?
    @State private var analysisGeneration: UInt64 = 0
    @State private var captureSequence: UInt64 = 0
    @State private var verificationGeneration: UInt64 = 0
    @State private var verificationRound: Int = 0
    @State private var verificationTask: Task<Void, Never>?
    @State private var smartZoomVerifyTask: Task<Void, Never>?
    @State private var autoSteadyOfflineBackoffUntil: Date?

    // UI feedback, focus/EV & camera essentials state
    @State private var directorErrorToast: String?
    @State private var showMissingKeyBanner: Bool = false
    @State private var missingKeyDismissTask: Task<Void, Never>?
    @State private var showVoiceCommandOverlay: Bool = false
    @State private var focusReticlePoint: CGPoint?
    @State private var focusReticleHideTask: Task<Void, Never>?
    @State private var isAdjustingExposureDrag: Bool = false
    @State private var interactiveExposureBias: Float = 0.0
    @State private var shutterFlashOpacity: Double = 0.0
    @State private var frontScreenFlashOpacity: Double = 0.0
    @State private var selfTimer: SelfTimerDuration = .off
    @State private var countdownRemaining: Int?
    @State private var countdownTask: Task<Void, Never>?

    // Permission recovery alerts
    @State private var showPhotosPermissionAlert: Bool = false
    @State private var showMicPermissionAlert: Bool = false

    // Inline filter intensity, Pro manual strip, V2.4 subject alignment & V3.0 Cinema/HiddenFrame/DNA state
    @State private var showFilterIntensitySlider: Bool = false
    @State private var showProApertureStrip: Bool = false
    @State private var isSubjectSelectionMode: Bool = false
    @State private var lockedSubject: UserSubjectSelection?
    @State private var lockedSubjectAnchor: MotionAttitudeSnapshot?
    @State private var detectedSubjectName: String?
    @State private var detectedSubjectBox: NormalizedRect?
    @State private var confirmedSubjectFlashToken: UUID = UUID()
    @State private var pendingCandidates: [SubjectCandidate] = []
    @State private var isLiveCinemaLookEnabled: Bool = true
    @State private var isLiveCinemaLookDismissedForScene: Bool = false
    @State private var activeCinemaLook: CinemaLookDirective?
    @State private var activeOpticalIntent: OpticalIntent?
    @State private var cinemaWhisperText: String?
    @State private var cinemaWhisperTask: Task<Void, Never>?
    @State private var activeHiddenFrame: HiddenFrameSuggestion?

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

    private enum ActiveModalSheet: String, Identifiable {
        case settings
        case presetLibrary
        case filmDNAExtractor

        var id: String { rawValue }
    }

    // Cached gallery thumbnail (updated ONLY when lastCapturedPhoto.id changes — zero per-frame allocation!)
    @State private var cachedGalleryThumbnail: UIImage?
    @State private var latestSavedAsset: (photoID: UUID, localID: String)?
    @State private var pendingPhotoSave: (photoID: UUID, task: Task<String?, Never>)?
    @State private var presetLibrarySampleImage: UIImage?
    @State private var activeCover: ActiveFullScreenCover?
    @State private var pendingCover: ActiveFullScreenCover?
    @State private var activeSheet: ActiveModalSheet?
    @State private var pendingSheet: ActiveModalSheet?
    @State private var showPhotosPicker: Bool = false
    @State private var selectedPhotoPickerItem: PhotosPickerItem?

    private var isPreviewPaused: Bool {
        scenePhase != .active || activeCover != nil
    }

    private var hasAnyModalSheet: Bool {
        activeSheet != nil || showPhotosPicker
    }

    private var isUserOnNeutralOrCinemaLook: Bool {
        cameraEngine.activePresetID == nil || cameraEngine.activePresetID == UserPresetDTO.originalPresetID
    }

    private var isCameraCaptureReady: Bool {
        activeCover == nil
            && !hasAnyModalSheet
            && cameraEngine.isSessionRunning
            && cameraEngine.authorizationStatus == .authorized
    }

    private var shouldKeepScreenAwake: Bool {
        scenePhase == .active
            && activeCover == nil
            && !hasAnyModalSheet
            && cameraEngine.authorizationStatus == .authorized
            && !cameraEngine.isSessionInterrupted
            && cameraEngine.thermalDegradationLevel < .severe
    }

    private var shouldAutoSteadyRun: Bool {
        settings.isAutoGuidanceEnabled
            && settings.hasAPIKey
            && scenePhase == .active
            && activeCover == nil
            && !hasAnyModalSheet
            && cameraEngine.isSessionRunning
            && !cameraEngine.shouldPauseAutoPatrol
            && !cameraEngine.isCapturingPhoto
            && !cameraEngine.isCapturingBurst
            && countdownRemaining == nil
            && !speechRecognizer.isListening
    }

    private var activeSubjectLabel: String? {
        if let name = detectedSubjectName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let name = lockedSubject?.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return nil
    }

    private var isSubjectInteractionActive: Bool {
        isSubjectSelectionMode || !pendingCandidates.isEmpty
    }

    private var iconRotationAngle: Angle {
        .degrees(orientationModel.rotationAngleDegrees)
    }

    public init(
        cameraEngine: CameraEngine,
        motionTracker: MotionGuidanceTracker,
        settings: AppSettings,
        persistenceStore: LuminaPersistenceStore,
        speechRecognizer: SpeechCommandRecognizer,
        updateChecker: AppUpdateChecker = AppUpdateChecker(),
        deepSeekClient: DeepSeekClient,
        directorCoordinator: DirectorRequestCoordinator,
        photoExporter: PhotoExportActor = .shared
    ) {
        self.cameraEngine = cameraEngine
        self.motionTracker = motionTracker
        self.orientationModel = motionTracker.orientationModel
        self.settings = settings
        self.persistenceStore = persistenceStore
        self.speechRecognizer = speechRecognizer
        self.updateChecker = updateChecker
        self.deepSeekClient = deepSeekClient
        self.directorCoordinator = directorCoordinator
        self.photoExporter = photoExporter
    }

    // MARK: - Staged View Body (Fast Swift Typecheck, Zero Constraint Blowup)

    public var body: some View {
        bodyStage3
            .alert("需要相册保存权限", isPresented: $showPhotosPermissionAlert) {
                Button("去系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("照片已拍摄但无法写入系统相册，请在「设置 → Lumina → 照片」中允许访问。")
            }
            .alert("需要麦克风与语音权限", isPresented: $showMicPermissionAlert) {
                Button("去系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("请在「设置 → Lumina」中开启麦克风和语音识别权限，即可按住说话指挥相机。")
            }
            .sheet(item: $activeSheet, onDismiss: {
                promotePendingSheetIfNeeded()
            }) { sheet in
                switch sheet {
                case .settings:
                    SettingsView(
                        settings: settings,
                        updateChecker: updateChecker,
                        capabilities: cameraEngine.capabilities,
                        deepSeekClient: deepSeekClient
                    )
                case .presetLibrary:
                    PresetLibraryView(
                        presets: persistenceStore.presets,
                        activePresetID: cameraEngine.activePresetID,
                        previewSampleImage: presetLibrarySampleImage,
                        onSelectPreset: { preset in
                            selectFilterPreset(preset)
                        },
                        onTogglePin: { preset in
                            persistenceStore.togglePinPreset(id: preset.id)
                        },
                        onDuplicatePreset: { preset in
                            let copy = UserPresetDTO(
                                name: "\(preset.name) 副本",
                                recipe: preset.recipe,
                                thumbnailData: preset.thumbnailData,
                                isPinnedToViewfinder: false,
                                filmDNA: preset.filmDNA
                            )
                            persistenceStore.savePreset(copy)
                        },
                        onDeletePreset: { preset in
                            if cameraEngine.activePresetID == preset.id {
                                activeCinemaLook = nil
                                activeOpticalIntent = nil
                                showFilterIntensitySlider = false
                                cameraEngine.animateLivePreviewRecipe(
                                    to: .identity,
                                    presetID: UserPresetDTO.originalPresetID,
                                    intensity: 1.0,
                                    duration: 0.25
                                )
                            }
                            persistenceStore.deletePreset(id: preset.id)
                        },
                        onRenamePreset: { preset, newName in
                            var updated = preset
                            updated.name = newName
                            updated.updatedAt = Date()
                            persistenceStore.savePreset(updated)
                        },
                        onOpenFilmDNAExtractor: {
                            openFilmDNAExtractorSheet()
                        }
                    )
                    .presentationDetents([.medium, .large])
                case .filmDNAExtractor:
                    FilmDNAExtractorSheet(
                        settings: settings,
                        persistenceStore: persistenceStore,
                        deepSeekClient: deepSeekClient,
                        samplePreviewImage: presetLibrarySampleImage,
                        onOpenSettings: {
                            presentModalSheet(.settings)
                        },
                        onLoadFilmRoll: { preset in
                            loadNewlyExtractedFilmRoll(preset)
                        }
                    )
                    .presentationDetents([.large])
                }
            }
            .fullScreenCover(item: $activeCover, onDismiss: {
                promotePendingCoverIfNeeded()
            }) { cover in
                switch cover {
                case .darkroom(let input):
                    DarkroomScreen(
                        input: input,
                        settings: settings,
                        updateChecker: updateChecker,
                        capabilities: cameraEngine.capabilities,
                        deepSeekClient: deepSeekClient,
                        photoExporter: photoExporter,
                        speechRecognizer: speechRecognizer,
                        persistenceStore: persistenceStore,
                        burstFrames: cameraEngine.burstBuffer,
                        onOpenBurstPicker: {
                            pendingCover = .burst
                            activeCover = nil
                        },
                        onReplacePhoto: { replacement in
                            pendingCover = .darkroom(replacement)
                            activeCover = nil
                        }
                    )
                case .burst:
                    BurstPickerView(
                        frames: cameraEngine.burstBuffer,
                        settings: settings,
                        deepSeekClient: deepSeekClient,
                        photoExporter: photoExporter,
                        onKeepWinner: { winner, savedLocalID in
                            if let savedLocalID {
                                latestSavedAsset = (photoID: winner.id, localID: savedLocalID)
                            }
                            if let cg = winner.previewCGImage {
                                cachedGalleryThumbnail = UIImage(cgImage: cg)
                            } else if let img = UIImage(data: winner.imageData) {
                                cachedGalleryThumbnail = img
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

    private var bodyStage1: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // ONE lean Portrait VStack — MTKView NEVER rebuilds or resizes on physical rotation!
            VStack(spacing: 0) {
                if !cameraEngine.isCameraControlsFullscreen {
                    topBar
                }

                viewfinderCanvas
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .padding(.horizontal, 4)

                if !cameraEngine.isCameraControlsFullscreen {
                    bottomControlDeck
                }
            }

            // Front Retina Screen-Flash illumination overlay
            if frontScreenFlashOpacity > 0.001 {
                Color(red: 1.0, green: 0.97, blue: 0.92)
                    .opacity(frontScreenFlashOpacity)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
        }
        .statusBarHidden(true)
        .preferredColorScheme(.dark)
        .onCameraCaptureEvent(isEnabled: isCameraCaptureReady) { event in
            guard event.phase == .ended else { return }
            triggerSingleCapture()
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = shouldKeepScreenAwake
            cameraEngine.isSilentAutoRecoveryEnabled = !settings.isProMode
            cameraEngine.setMirrorFrontCameraPhotos(settings.mirrorFrontCameraPhotos)
            cameraEngine.startSession()

            motionTracker.attach(cameraEngine: cameraEngine)
            motionTracker.hapticsEnabled = settings.enableHaptics
            LuminaHapticsEngine.shared.isEnabled = settings.enableHaptics
            motionTracker.isFrontCamera = (cameraEngine.cameraPosition == .front)
            motionTracker.isAutoSteadyEnabled = shouldAutoSteadyRun
            motionTracker.setAutoSteadyPaused(isSubjectInteractionActive)
            motionTracker.onReadyForVisualVerification = {
                triggerVisualVerification()
            }
            motionTracker.onAutoSteadyTrigger = {
                if let backoff = autoSteadyOfflineBackoffUntil, Date() < backoff {
                    return
                }
                Task { await triggerDirectorAnalysis(userIntent: nil, selectedSubject: nil, silentOnMissingKey: true) }
            }
            motionTracker.onPhysicalOrientationChanged = { _ in
                focusReticlePoint = nil
                isAdjustingExposureDrag = false
                activeHiddenFrame = nil
                clearSubjectAlignmentState()
                cancelVerificationAndResetRound()
                cancelInFlightDirectorAnalysis()
            }
            motionTracker.onSubjectAnchorExceededDrift = {
                activeHiddenFrame = nil
                isLiveCinemaLookDismissedForScene = false
                clearSubjectAlignmentState()
            }
            motionTracker.start()

            syncCaptureFormatPreference()
            cameraEngine.setPinnedPresets(
                persistenceStore.pinnedPresets,
                selectedPresetID: cameraEngine.activePresetID
            )
            refreshCachedGalleryThumbnail()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            cancelCountdown()
            missingKeyDismissTask?.cancel()
            focusReticleHideTask?.cancel()
            cinemaWhisperTask?.cancel()
            motionTracker.onReadyForVisualVerification = nil
            motionTracker.onAutoSteadyTrigger = nil
            motionTracker.onPhysicalOrientationChanged = nil
            motionTracker.onSubjectAnchorExceededDrift = nil
            motionTracker.setSubjectDriftAnchor(nil)
            cancelVerificationAndResetRound()
            cancelInFlightDirectorAnalysis()
            motionTracker.stop()
        }
        .onChange(of: shouldKeepScreenAwake) { _, keepAwake in
            UIApplication.shared.isIdleTimerDisabled = keepAwake
        }
        .onChange(of: shouldAutoSteadyRun) { _, canAutoRun in
            motionTracker.isAutoSteadyEnabled = canAutoRun
        }
        .onChange(of: hasAnyModalSheet) { _, hasModal in
            cameraEngine.setAnalysisSuspended(hasModal)
            if hasModal {
                cancelCountdown()
                cancelVerificationAndResetRound()
                cancelInFlightDirectorAnalysis()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                cameraEngine.ensureSessionActive()
                if activeCover == nil {
                    motionTracker.start()
                }
            } else {
                cancelCountdown()
                activeHiddenFrame = nil
                clearSubjectAlignmentState()
                cancelVerificationAndResetRound()
                cancelInFlightDirectorAnalysis()
                motionTracker.clearGuidance()
                motionTracker.stop()
            }
        }
    }

    private var bodyStage2: some View {
        bodyStage1
            .onChange(of: isSubjectInteractionActive) { _, paused in
                motionTracker.setAutoSteadyPaused(paused)
            }
            .onChange(of: activeCover != nil) { _, hasCover in
                if hasCover {
                    cancelCountdown()
                    activeHiddenFrame = nil
                    clearSubjectAlignmentState()
                    cancelVerificationAndResetRound()
                    cancelInFlightDirectorAnalysis()
                    motionTracker.clearGuidance()
                    cameraEngine.pauseForOverlay()
                    motionTracker.stop()
                } else {
                    cameraEngine.resumeFromOverlay()
                    if scenePhase == .active {
                        motionTracker.start()
                    }
                }
            }
            .onChange(of: cameraEngine.cameraPosition) { _, newPos in
                motionTracker.isFrontCamera = (newPos == .front)
            }
            .onChange(of: cameraEngine.lastCapturedPhoto?.id) { _, _ in
                refreshCachedGalleryThumbnail()
            }
            .onChange(of: settings.mirrorFrontCameraPhotos) { _, mirror in
                cameraEngine.setMirrorFrontCameraPhotos(mirror)
            }
            .onChange(of: persistenceStore.pinnedPresets) { _, updated in
                cameraEngine.setPinnedPresets(updated, selectedPresetID: cameraEngine.activePresetID)
            }
    }

    private var bodyStage3: some View {
        bodyStage2
            .onChange(of: settings.preferProRAW) { _, _ in
                syncCaptureFormatPreference()
            }
            .onChange(of: settings.isProMode) { _, isPro in
                cameraEngine.isSilentAutoRecoveryEnabled = !isPro
                if !isPro {
                    showProApertureStrip = false
                }
            }
            .onChange(of: settings.enableHaptics) { _, enabled in
                motionTracker.hapticsEnabled = enabled
                LuminaHapticsEngine.shared.isEnabled = enabled
            }
            .onChange(of: settings.hasAPIKey) { _, hasKey in
                if hasKey {
                    showMissingKeyBanner = false
                    autoSteadyOfflineBackoffUntil = nil
                }
            }
            .onChange(of: cameraEngine.capabilities.supportsProRAW) { _, _ in
                syncCaptureFormatPreference()
            }
            .onChange(of: settings.directorMode) { _, newMode in
                if newMode != .autoPatrol {
                    activeHiddenFrame = nil
                    resetLiveCinemaLookIfActive(markDismissedForScene: false)
                    clearSubjectAlignmentState()
                    cancelVerificationAndResetRound()
                    cancelInFlightDirectorAnalysis(resetSession: true)
                    motionTracker.clearGuidance()
                }
            }
            .onChange(of: cameraEngine.activePresetID) { _, newID in
                // Yield Cinema Autopilot cleanly if preset changes externally (e.g. Camera Control wheel)
                if activeCinemaLook != nil, let id = newID, id != UserPresetDTO.originalPresetID {
                    activeCinemaLook = nil
                    cinemaWhisperTask?.cancel()
                    cinemaWhisperText = nil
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
    }

    // MARK: - Top Bar (True ZStack-Centered, Icons Rotate Smoothly via CoreMotion Gravity!)

    private var topBar: some View {
        let isAutoOn = settings.isAutoGuidanceEnabled
        return ZStack {
            // Center: Aspect Ratio (+ RAW & Variable Aperture toggles in Pro Mode — cleanly fits 393pt with zero Zoom Row overlap!)
            HStack(spacing: 4) {
                aspectRatioPillButton
                if settings.isProMode {
                    Button {
                        cycleCaptureFormat()
                    } label: {
                        Text(cameraEngine.effectiveCaptureFormat.displayName)
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(cameraEngine.effectiveCaptureFormat == .heif ? .white.opacity(0.75) : Color("AccentColor"))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.09), in: Capsule())
                            .rotationEffect(iconRotationAngle)
                            .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("切换 RAW 与 HEIF 格式")

                    if cameraEngine.capabilities.supportsVariableAperture {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                showProApertureStrip.toggle()
                            }
                        } label: {
                            Text(VariableApertureBridge.formatApertureStop(cameraEngine.telemetry.aperture))
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(showProApertureStrip ? .black : Color("AccentColor"))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 5)
                                .background(
                                    showProApertureStrip ? Color("AccentColor") : Color.white.opacity(0.09),
                                    in: Capsule()
                                )
                                .rotationEffect(iconRotationAngle)
                                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("手动光圈档位")
                    }
                }
            }

            HStack(spacing: 0) {
                // Left: Compact Auto Guidance toggle (rotates cleanly ±90°!) + Flash
                HStack(spacing: 2) {
                    Button {
                        toggleAutoGuidance()
                    } label: {
                        VStack(spacing: 1) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(isAutoOn ? Color("AccentColor") : .white.opacity(0.68))
                            Text("自动")
                                .font(.system(size: 9.5, weight: .bold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isAutoOn ? .white : .white.opacity(0.72))
                        .frame(width: 44, height: 36)
                        .background(
                            isAutoOn ? Color("AccentColor").opacity(0.28) : Color.white.opacity(0.11),
                            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(
                                isAutoOn ? Color("AccentColor") : Color.white.opacity(0.12),
                                lineWidth: 0.9
                            )
                        )
                        .rotationEffect(iconRotationAngle)
                        .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                        .frame(width: 48, height: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isAutoOn ? "关闭自动拍照引导" : "开启自动拍照引导")

                    flashToggleButton
                }

                Spacer(minLength: 0)

                // Right: Self-Timer + Settings gear (with SideStore update dot)
                HStack(spacing: 0) {
                    timerToggleButton
                    settingsGearButton
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
    }

    private var flashToggleButton: some View {
        let isAvailable = cameraEngine.isFlashSupported || cameraEngine.cameraPosition == .front
        let iconName: String = {
            switch cameraEngine.flashMode {
            case .auto: return "bolt.badge.automatic.fill"
            case .on: return "bolt.fill"
            case .off: return "bolt.slash.fill"
            }
        }()
        let tintColor: Color = {
            switch cameraEngine.flashMode {
            case .on: return Color("AccentColor")
            case .auto: return .white.opacity(0.90)
            case .off: return .white.opacity(0.48)
            }
        }()

        return Button {
            cameraEngine.cycleFlashMode()
            flashToast("闪光灯：\(cameraEngine.flashMode.displayName)")
        } label: {
            Image(systemName: iconName)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isAvailable ? tintColor : .white.opacity(0.28))
                .rotationEffect(iconRotationAngle)
                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isAvailable)
        .accessibilityLabel("闪光灯：\(cameraEngine.flashMode.displayName)")
    }

    private var timerToggleButton: some View {
        Button {
            selfTimer = selfTimer.next
            if let badge = selfTimer.badgeLabel {
                flashToast("定时拍摄：\(badge)")
            } else {
                cancelCountdown()
                flashToast("定时拍摄：关闭")
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "timer")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(selfTimer == .off ? .white.opacity(0.80) : Color("AccentColor"))
                if let badge = selfTimer.badgeLabel {
                    Text(badge)
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color("AccentColor"), in: Capsule())
                        .offset(x: 9, y: -7)
                }
            }
            .rotationEffect(iconRotationAngle)
            .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(selfTimer == .off ? "定时拍摄：关闭" : "定时拍摄：\(selfTimer.rawValue)秒")
    }

    private var aspectRatioPillButton: some View {
        Button {
            activeHiddenFrame = nil
            cameraEngine.cycleCaptureAspectRatio()
        } label: {
            Text(cameraEngine.captureAspectRatio.rawValue)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(cameraEngine.captureAspectRatio == .ratio4x3 ? .white.opacity(0.84) : Color("AccentColor"))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.09), in: Capsule())
                .overlay(
                    Capsule().strokeBorder(
                        cameraEngine.captureAspectRatio == .ratio4x3 ? Color.white.opacity(0.14) : Color("AccentColor").opacity(0.65),
                        lineWidth: 0.75
                    )
                )
                .rotationEffect(iconRotationAngle)
                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("切换画面比例：当前 \(cameraEngine.captureAspectRatio.rawValue)")
    }

    private var settingsGearButton: some View {
        Button {
            presentModalSheet(.settings)
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white.opacity(0.90))
                if updateChecker.availableUpdate != nil {
                    Circle()
                        .fill(Color("AccentColor"))
                        .frame(width: 8, height: 8)
                        .overlay(Circle().strokeBorder(.black, lineWidth: 1.2))
                        .offset(x: 4, y: -3)
                }
            }
            .rotationEffect(iconRotationAngle)
            .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(updateChecker.availableUpdate != nil ? "设置（有新版本可用）" : "设置")
    }

    private var flipCameraButton: some View {
        Button {
            captureSequence &+= 1
            cancelCountdown()
            activeHiddenFrame = nil
            clearSubjectAlignmentState()
            resetLiveCinemaLookIfActive(markDismissedForScene: false)
            cancelVerificationAndResetRound()
            cancelInFlightDirectorAnalysis(resetSession: true)
            motionTracker.clearGuidance()
            cameraEngine.toggleCameraPosition()
        } label: {
            Image(systemName: "arrow.triangle.2.circlepath.camera")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.white.opacity(0.92))
                .frame(width: 40, height: 40)
                .background(Color.white.opacity(0.12), in: Circle())
                .rotationEffect(iconRotationAngle)
                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("切换前后镜头")
    }

    private func toggleAutoGuidance() {
        let nextState = !settings.isAutoGuidanceEnabled
        if nextState && !settings.hasAPIKey {
            presentMissingKeyBanner()
            return
        }
        settings.isAutoGuidanceEnabled = nextState
        if !nextState {
            activeHiddenFrame = nil
            resetLiveCinemaLookIfActive(markDismissedForScene: false)
            clearSubjectAlignmentState()
            cancelVerificationAndResetRound()
            cancelInFlightDirectorAnalysis(resetSession: true)
            motionTracker.clearGuidance()
        }
    }

    // MARK: - Viewfinder Canvas (Zero-Rebuild Metal Preview + Gravity-Rotated HUD)

    private var viewfinderCanvas: some View {
        GeometryReader { geo in
            ZStack {
                MetalPreviewView(
                    cameraEngine: cameraEngine,
                    contentMode: .aspectFill,
                    isPaused: isPreviewPaused,
                    onTapToFocus: { normalizedImagePoint in
                        if !pendingCandidates.isEmpty {
                            clearSubjectAlignmentState()
                            motionTracker.dismissGuidanceByUser()
                        }
                        if motionTracker.hasActiveGuidance || motionTracker.isAwaitingVerification {
                            cancelVerificationAndResetRound()
                            motionTracker.dismissGuidanceByUser()
                        }
                        let mappedRect = cameraEngine.previewRenderer.normalizedImageRectToViewRect(
                            CGRect(x: normalizedImagePoint.x, y: normalizedImagePoint.y, width: 0, height: 0),
                            in: geo.size
                        )
                        interactiveExposureBias = cameraEngine.telemetry.evBias
                        showFocusReticle(at: mappedRect.origin, locked: false)
                    },
                    onLongPressLockAEAF: { normalizedImagePoint in
                        // MetalPreviewView.init(cameraEngine:) already invoked cameraEngine.lockAEAF(atNormalizedPoint:)
                        if settings.enableHaptics {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        }
                        let mappedRect = cameraEngine.previewRenderer.normalizedImageRectToViewRect(
                            CGRect(x: normalizedImagePoint.x, y: normalizedImagePoint.y, width: 0, height: 0),
                            in: geo.size
                        )
                        interactiveExposureBias = cameraEngine.telemetry.evBias
                        showFocusReticle(at: mappedRect.origin, locked: true)
                    },
                    onVerticalExposureDrag: { normalizedDeltaY in
                        if !isAdjustingExposureDrag {
                            interactiveExposureBias = cameraEngine.telemetry.evBias
                            isAdjustingExposureDrag = true
                        }
                        let nextBias = min(max(interactiveExposureBias + Float(-normalizedDeltaY * 4.5), -2.5), 2.5)
                        interactiveExposureBias = nextBias
                        cameraEngine.setExposureBias(nextBias)
                        if focusReticlePoint == nil {
                            showFocusReticle(at: CGPoint(x: geo.size.width * 0.5, y: geo.size.height * 0.5), locked: cameraEngine.isAEAFUserLocked)
                        } else {
                            scheduleFocusReticleAutoHide(locked: cameraEngine.isAEAFUserLocked)
                        }
                    },
                    onPinchZoomScaleDelta: { _ in
                        if activeHiddenFrame != nil {
                            activeHiddenFrame = nil
                        }
                    }
                )

                // Live WYSIWYG Aspect Ratio Crop Mask (portrait-locked surface: 9:16 portrait == 16:9 landscape!)
                if cameraEngine.captureAspectRatio != .ratio4x3 {
                    AspectRatioFramingMask(aspectRatio: cameraEngine.captureAspectRatio)
                        .allowsHitTesting(false)
                }

                if settings.showGridOverlay {
                    RuleOfThirdsGridOverlay()
                        .allowsHitTesting(false)
                }

                // Focus Reticle + Vertical Sun EV Drag Indicator
                if let reticle = focusReticlePoint {
                    focusReticleWithExposureSun(at: reticle, in: geo.size)
                        .allowsHitTesting(false)
                        .transition(.scale(scale: 1.22).combined(with: .opacity))
                }

                // Shutter blink feedback
                Color.black
                    .opacity(shutterFlashOpacity)
                    .allowsHitTesting(false)

                // V2.4 Gravity-Rotated HUD Overlay (Prominent AI Thinking Pill + Breathing Glow + Subject Badge + Disambiguation Strip!)
                if !cameraEngine.isCameraControlsFullscreen {
                    DirectorHUDOverlay(
                        motionTracker: motionTracker,
                        orientationModel: orientationModel,
                        telemetry: cameraEngine.telemetry,
                        activeHardwarePlan: cameraEngine.lastSolvedPlan,
                        recentlyAIAdjustedFields: cameraEngine.recentlyAIAdjustedFields,
                        isHardwareLockedByAI: cameraEngine.isHardwareLockedByAI,
                        isAnalyzing: isAnalyzingDirector,
                        isSlowNetworkAnalyzing: isSlowNetworkAnalyzing,
                        isAEAFUserLocked: cameraEngine.isAEAFUserLocked,
                        countdownRemaining: countdownRemaining,
                        thermalWarning: thermalBannerText,
                        isProMode: settings.isProMode,
                        hideCenterGuidance: showVoiceCommandOverlay,
                        activeSubjectLabel: activeSubjectLabel,
                        hasLockedSubjectSelection: lockedSubject != nil,
                        pendingCandidates: pendingCandidates,
                        isSubjectSelectionMode: isSubjectSelectionMode,
                        isCinemaLookActive: activeCinemaLook != nil && isUserOnNeutralOrCinemaLook,
                        cinemaLookCaption: activeCinemaLook.map { cleanCinemaPillTitle(for: $0) },
                        cinemaWhisperText: cinemaWhisperText,
                        activeOpticalIntent: activeOpticalIntent,
                        onDismissGuidance: {
                            cancelVerificationAndResetRound()
                            cancelInFlightDirectorAnalysis()
                            motionTracker.dismissGuidanceByUser()
                        },
                        onCancelAnalyzing: {
                            cancelInFlightDirectorAnalysis()
                            if lockedSubject != nil && activeSubjectLabel == nil {
                                clearSubjectAlignmentState()
                            }
                        },
                        onUnlockAEAF: {
                            cameraEngine.unlockAEAF()
                            focusReticlePoint = nil
                            isAdjustingExposureDrag = false
                        },
                        onCancelCountdown: {
                            cancelCountdown()
                        },
                        onClearLockedSubject: {
                            clearSubjectAlignmentState()
                            cancelVerificationAndResetRound()
                            cancelInFlightDirectorAnalysis(resetSession: true)
                            motionTracker.dismissGuidanceByUser()
                        },
                        onDismissCandidates: {
                            clearSubjectAlignmentState()
                            cancelVerificationAndResetRound()
                            cancelInFlightDirectorAnalysis()
                            motionTracker.dismissGuidanceByUser()
                        },
                        onSelectCandidate: { candidate in
                            handleCandidateSelected(candidate)
                        },
                        onEnterLassoMode: {
                            enterSubjectSelectionMode()
                        },
                        onResetCinemaLook: {
                            resetLiveCinemaLookIfActive(markDismissedForScene: true)
                        },
                        onTapTelemetryBar: {
                            if settings.isProMode {
                                withAnimation(.snappy(duration: 0.2)) {
                                    showProApertureStrip.toggle()
                                }
                            }
                        }
                    )
                }

                // V2.4/V3.0 Interactive Candidate Pins, Confirmation Brackets, Leica Hidden Frame & Freehand Lasso Canvas
                if !cameraEngine.isCameraControlsFullscreen {
                    SubjectSelectionOverlay(
                        previewRenderer: cameraEngine.previewRenderer,
                        orientationModel: orientationModel,
                        isSelectionMode: isSubjectSelectionMode && countdownRemaining == nil,
                        candidates: (isAnalyzingDirector || countdownRemaining != nil) ? [] : pendingCandidates,
                        confirmedSubjectBox: detectedSubjectBox,
                        confirmedSubjectName: activeSubjectLabel,
                        confirmedFlashToken: confirmedSubjectFlashToken,
                        hiddenFrame: (isAnalyzingDirector || countdownRemaining != nil || isSubjectSelectionMode || !pendingCandidates.isEmpty) ? nil : activeHiddenFrame,
                        onSelectCandidate: { candidate in
                            handleCandidateSelected(candidate)
                        },
                        onCompleteUserSelection: { selection in
                            handleUserSelectionCompleted(selection)
                        },
                        onCancelSelectionMode: {
                            withAnimation(.snappy(duration: 0.18)) {
                                isSubjectSelectionMode = false
                            }
                        },
                        onAcceptHiddenFrame: { frame in
                            acceptHiddenFrame(frame)
                        },
                        onDismissHiddenFrame: {
                            withAnimation(.easeOut(duration: 0.18)) {
                                activeHiddenFrame = nil
                            }
                        }
                    )
                }

                // Gravity-rotated overlays (banners, voice bar, toasts, burst & permission cards stay upright in landscape!)
                let isRotatedLandscape = orientationModel.physicalOrientation != .portrait
                let overlayW = isRotatedLandscape ? geo.size.height : geo.size.width
                let overlayH = isRotatedLandscape ? geo.size.width : geo.size.height

                ZStack {
                    // Actionable No-API-Key banner with 44×44 dismiss button + auto-dismiss
                    if showMissingKeyBanner && !settings.hasAPIKey {
                        VStack {
                            HStack(spacing: 8) {
                                Image(systemName: "sparkles")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(Color("AccentColor"))
                                Text("配置 AI 密钥后开启拍照引导")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                Spacer(minLength: 2)
                                Button("去设置") {
                                    dismissMissingKeyBanner()
                                    presentModalSheet(.settings)
                                }
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(Color("AccentColor"), in: Capsule())

                                Button {
                                    dismissMissingKeyBanner()
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.78))
                                        .frame(width: 36, height: 36)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("关闭提示")
                            }
                            .padding(.leading, 14)
                            .padding(.trailing, 4)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.84), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color("AccentColor").opacity(0.55), lineWidth: 0.8))
                            .padding(.horizontal, 12)
                            .padding(.top, cameraEngine.isAEAFUserLocked ? 52 : 10)
                            Spacer()
                        }
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    // Live Hold-to-Talk Voice Command Overlay
                    if showVoiceCommandOverlay {
                        VStack {
                            Spacer()
                            VoiceCommandBar(
                                recognizer: speechRecognizer,
                                isPushToTalk: true,
                                onCancel: {
                                    showVoiceCommandOverlay = false
                                },
                                onSubmit: { spoken in
                                    showVoiceCommandOverlay = false
                                    Task { await triggerDirectorAnalysis(userIntent: spoken) }
                                }
                            )
                            .frame(maxWidth: 420)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 48)
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    // Transient toast (hidden when camera permission is denied)
                    if cameraEngine.authorizationStatus == .authorized,
                       let toast = directorErrorToast ?? cameraEngine.lastErrorMessage {
                        VStack {
                            Text(toast)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(.black.opacity(0.80), in: Capsule())
                                .overlay(Capsule().strokeBorder(.orange.opacity(0.55), lineWidth: 0.8))
                                .padding(.top, (showMissingKeyBanner || cameraEngine.isAEAFUserLocked || isAnalyzingDirector || activeSubjectLabel != nil || lockedSubject != nil) ? 62 : 14)
                            Spacer()
                        }
                        .allowsHitTesting(false)
                    }

                    // Burst capture badge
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
                            .background(.black.opacity(0.78), in: Capsule())
                            .padding(.top, 14)
                            Spacer()
                        }
                        .allowsHitTesting(false)
                    }

                    if cameraEngine.authorizationStatus == .denied || cameraEngine.authorizationStatus == .restricted {
                        cameraPermissionOverlay
                    } else if cameraEngine.isSessionInterrupted {
                        sessionInterruptionOverlay
                    }
                }
                .frame(width: overlayW, height: overlayH)
                .rotationEffect(iconRotationAngle)
                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                .position(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
            }
        }
    }

    private func focusReticleWithExposureSun(at point: CGPoint, in size: CGSize) -> some View {
        let clampedX = min(max(point.x, 42), max(42, size.width - 42))
        let clampedY = min(max(point.y, 42), max(42, size.height - 42))
        let sunOnLeft = clampedX > size.width - 78
        let displayEV = isAdjustingExposureDrag ? interactiveExposureBias : cameraEngine.telemetry.evBias
        let normalizedEV = CGFloat(min(max(displayEV / 2.5, -1.0), 1.0))

        return HStack(spacing: 8) {
            if sunOnLeft {
                exposureSunBar(normalizedEV: normalizedEV)
            }
            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color.black.opacity(0.65), lineWidth: 3.0)
                    .frame(width: 66, height: 66)
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color("AccentColor"), lineWidth: 1.6)
                    .frame(width: 66, height: 66)
            }
            if !sunOnLeft {
                exposureSunBar(normalizedEV: normalizedEV)
            }
        }
        .position(x: clampedX + (sunOnLeft ? -14 : 14), y: clampedY)
    }

    private func exposureSunBar(normalizedEV: CGFloat) -> some View {
        ZStack {
            if isAdjustingExposureDrag || abs(cameraEngine.telemetry.evBias) > 0.08 {
                Capsule()
                    .fill(Color.black.opacity(0.55))
                    .frame(width: 3, height: 64)
                Capsule()
                    .fill(Color("AccentColor").opacity(0.9))
                    .frame(width: 1.6, height: 64)
            }
            Image(systemName: "sun.max.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color("AccentColor"))
                .shadow(color: .black.opacity(0.85), radius: 2.5)
                .offset(y: -normalizedEV * 26.0)
        }
        .frame(width: 20, height: 68)
    }

    private var thermalBannerText: String? {
        switch cameraEngine.thermalDegradationLevel {
        case .none:
            return nil
        case .moderate:
            return "手机有点烫，已暂停自动引导"
        case .severe:
            return "机身过热保护，已优先保证稳定拍摄"
        }
    }

    private var cameraPermissionOverlay: some View {
        VStack(spacing: 12) {
            Image(systemName: "camera.fill")
                .font(.largeTitle)
                .foregroundStyle(Color("AccentColor"))
            Text("需要相机权限")
                .font(.headline)
            Text("请在系统「设置 → Lumina」中打开相机开关，即可开始拍照。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                Link("去开启权限", destination: settingsURL)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Color("AccentColor"), in: Capsule())
            }
        }
        .padding(24)
        .background(.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 20))
    }

    private var sessionInterruptionOverlay: some View {
        VStack(spacing: 8) {
            Image(systemName: "pause.circle.fill")
                .font(.title)
                .foregroundStyle(.orange)
            Text(cameraEngine.interruptionMessage ?? "相机画面暂时中断，恢复后自动继续")
                .font(.caption.weight(.medium))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
        }
        .padding(18)
        .background(.black.opacity(0.80), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Bottom Control Deck (Lean One-Handed Ergonomics + Gravity-Rotated Icons)

    private var bottomControlDeck: some View {
        VStack(spacing: 8) {
            // Zoom Row: ZStack-centered above Shutter, `◎ 主角` (44pt) on left & Flip (44pt) on right — zero overlap even at 5 zoom stops on 393pt!
            ZStack {
                zoomWheel

                HStack(spacing: 0) {
                    subjectLassoButton
                    Spacer(minLength: 0)
                    flipCameraButton
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)

            if settings.isProMode && showProApertureStrip {
                proApertureStripContent
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if showFilterIntensitySlider && !cameraEngine.activeRecipe.isIdentity {
                filterIntensitySliderBar
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            visualFilterStrip

            // Primary Action Row: Gallery | Isolated ~0Hz AlignedShutterButton | Gravity-Rotated "帮我拍"
            HStack {
                galleryAndDarkroomButton
                Spacer()
                AlignedShutterButton(
                    alignmentBadge: motionTracker.alignmentBadgeModel,
                    isCapturingPhoto: cameraEngine.isCapturingPhoto,
                    isCapturingBurst: cameraEngine.isCapturingBurst,
                    isCountingDown: countdownRemaining != nil,
                    isDisabled: cameraEngine.authorizationStatus == .denied || cameraEngine.authorizationStatus == .restricted,
                    enableHaptics: settings.enableHaptics,
                    onSingleCapture: {
                        triggerSingleCapture()
                    },
                    onBurstCapture: {
                        triggerBurstCapture()
                    }
                )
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
                    },
                    onHoldCancelListening: {
                        cancelVoiceCommandCapture()
                    }
                )
                .rotationEffect(iconRotationAngle)
                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                .disabled(cameraEngine.authorizationStatus == .denied || cameraEngine.authorizationStatus == .restricted)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 10)
        }
        .background(Color.black)
    }

    private var zoomWheel: some View {
        let stops = cameraEngine.capabilities.availableZoomFactors
        let currentZoom = cameraEngine.telemetry.zoomFactor

        return HStack(spacing: 2) {
            ForEach(stops, id: \.self) { factor in
                let isSelected = isZoomFactorActive(factor, current: currentZoom, allStops: stops)
                Button {
                    activeHiddenFrame = nil
                    cameraEngine.setDisplayZoomFactor(factor, animated: true)
                } label: {
                    Text(formatZoomStop(factor, currentZoom: currentZoom, isSelected: isSelected))
                        .font(.system(size: isSelected ? 11.5 : 10.5, weight: isSelected ? .bold : .medium, design: .monospaced))
                        .foregroundStyle(isSelected ? Color("AccentColor") : .white.opacity(0.84))
                        .frame(minWidth: 32, minHeight: 30)
                        .background(
                            Circle()
                                .fill(isSelected ? Color.white.opacity(0.18) : Color.white.opacity(0.07))
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(isSelected ? Color("AccentColor").opacity(0.85) : Color.clear, lineWidth: 1.0)
                        )
                        .rotationEffect(iconRotationAngle)
                        .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                        .frame(minWidth: 38, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 6)
        .background(Color.white.opacity(0.06), in: Capsule())
    }

    private var visualFilterStrip: some View {
        let pinned = persistenceStore.pinnedPresets
        let neutralPreset = pinned.first { $0.recipe.isIdentity }
        let filmPresets = pinned.filter { $0.id != neutralPreset?.id }

        return HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if let neutralPreset {
                        filterRollChip(neutralPreset)
                    }

                    // V3.0.1 `+ 偷色` Look DNA shortcut immediately visible in slot 1 right next to `原图`!
                    Button {
                        openFilmDNAExtractorSheet()
                    } label: {
                        VStack(spacing: 4) {
                            ZStack {
                                Circle()
                                    .fill(Color("AccentColor").opacity(0.18))
                                    .frame(width: 34, height: 34)
                                Image(systemName: "eyedropper.halffull")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(Color("AccentColor"))
                            }
                            .overlay(
                                Circle()
                                    .strokeBorder(Color("AccentColor").opacity(0.78), style: StrokeStyle(lineWidth: 1.1, dash: [3, 2]))
                            )
                            .rotationEffect(iconRotationAngle)
                            .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)

                            Text("+ 偷色")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(Color("AccentColor"))
                                .lineLimit(1)
                        }
                        .frame(minWidth: 48, minHeight: 52)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("偷光偷色，从剧照提取专属胶片")

                    ForEach(filmPresets) { preset in
                        filterRollChip(preset)
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, 8)
            }

            Rectangle()
                .fill(Color.white.opacity(0.14))
                .frame(width: 0.8, height: 30)

            Button {
                openPresetLibraryHalfSheet()
            } label: {
                VStack(spacing: 4) {
                    ZStack {
                        Circle()
                            .fill(Color.white.opacity(0.14))
                            .frame(width: 34, height: 34)
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .rotationEffect(iconRotationAngle)
                    .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)

                    Text("全部")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.80))
                        .lineLimit(1)
                }
                .frame(minWidth: 48, minHeight: 52)
                .contentShape(Rectangle())
                .padding(.leading, 6)
                .padding(.trailing, 12)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开全部滤镜")
        }
    }

    private func filterRollChip(_ preset: UserPresetDTO) -> some View {
        let isSelected = cameraEngine.activePresetID == preset.id
            || (preset.recipe.isIdentity && cameraEngine.activePresetID == nil && activeCinemaLook == nil)
        return Button {
            selectFilterPreset(preset)
        } label: {
            VStack(spacing: 4) {
                ZStack {
                    PresetColorSignatureSwatch(recipe: preset.recipe, filmDNA: preset.filmDNA)
                        .frame(width: 34, height: 34)
                        .clipShape(Circle())
                    if preset.recipe.isIdentity {
                        Image(systemName: "circle.slash")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.82))
                    } else if isSelected {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.75), radius: 2)
                    }

                    // Signature 3-dot palette accent for custom Look DNA film rolls
                    if let dna = preset.filmDNA {
                        VStack {
                            Spacer()
                            FilmDNASwatchDotsView(swatches: dna.swatches, dotSize: 4.5)
                                .padding(.horizontal, 3.5)
                                .padding(.vertical, 1.5)
                                .background(.black.opacity(0.75), in: Capsule())
                                .offset(y: 3)
                        }
                    }
                }
                .frame(width: 34, height: 34)
                .overlay(
                    Circle()
                        .strokeBorder(
                            isSelected ? Color("AccentColor") : Color.white.opacity(0.24),
                            lineWidth: isSelected ? 2.2 : 0.9
                        )
                )
                .rotationEffect(iconRotationAngle)
                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)

                Text(preset.name)
                    .font(.system(size: 10.5, weight: isSelected ? .bold : .medium))
                    .foregroundStyle(isSelected ? Color("AccentColor") : .white.opacity(0.84))
                    .lineLimit(1)
            }
            .frame(minWidth: 48, minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var galleryAndDarkroomButton: some View {
        Button {
            Task { await openLatestOrPhotosInDarkroom() }
        } label: {
            thumbnailBox
                .rotationEffect(iconRotationAngle)
                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                showPhotosPicker = true
            } label: {
                Label("从相册选照片修图", systemImage: "photo.on.rectangle")
            }
            if !cameraEngine.burstBuffer.isEmpty {
                Button {
                    presentFullScreenCover(.burst)
                } label: {
                    Label("打开连拍挑片 (\(cameraEngine.burstBuffer.count)张)", systemImage: "square.stack.3d.down.right")
                }
            }
        }
        .accessibilityLabel("打开修图或系统相册")
    }

    private var thumbnailBox: some View {
        ZStack {
            if let thumbnail = cachedGalleryThumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
                    .transaction { $0.animation = nil }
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

    // MARK: - Actions & Pipelines

    private func refreshCachedGalleryThumbnail() {
        guard let captured = cameraEngine.lastCapturedPhoto else { return }
        if let cg = captured.previewCGImage {
            cachedGalleryThumbnail = UIImage(cgImage: cg)
        } else if !captured.imageData.isEmpty, let img = UIImage(data: captured.imageData) {
            cachedGalleryThumbnail = img
        }
    }

    /// Zero-Freeze Darkroom Open: opens IMMEDIATELY (<16ms) from in-memory capture bytes without
    /// blocking on `pendingPhotoSave`, passing `pendingAssetSaveTask` so Darkroom attaches `phAssetLocalID` async!
    private func openLatestOrPhotosInDarkroom() async {
        guard let captured = cameraEngine.lastCapturedPhoto else {
            showPhotosPicker = true
            return
        }

        let matchingLocalID: String? = (latestSavedAsset?.photoID == captured.id) ? latestSavedAsset?.localID : nil
        let pendingSaveTask: Task<String?, Never>? = (matchingLocalID == nil && pendingPhotoSave?.photoID == captured.id)
            ? pendingPhotoSave?.task
            : nil

        let existing = matchingLocalID.flatMap { persistenceStore.fetchProject(phAssetLocalID: $0) }

        if !captured.imageData.isEmpty {
            presentFullScreenCover(.darkroom(DarkroomSessionInput.fromCapturedPhoto(
                captured,
                phAssetLocalID: matchingLocalID,
                existingProject: existing,
                pendingAssetSaveTask: pendingSaveTask
            )))
            return
        }

        // Raw bytes were already released AFTER PhotoKit save completed — load from PhotoKit!
        if let localID = matchingLocalID {
            do {
                let loaded = try await photoExporter.loadAssetForDarkroom(localIdentifier: localID)
                presentFullScreenCover(.darkroom(DarkroomSessionInput.fromLoadedAsset(loaded, existingProject: existing)))
                return
            } catch {
                showPhotosPicker = true
                return
            }
        }

        showPhotosPicker = true
    }

    private func selectFilterPreset(_ preset: UserPresetDTO) {
        let wasDifferentPreset = (cameraEngine.activePresetID != preset.id) || (activeCinemaLook != nil)
        activeCinemaLook = nil
        cinemaWhisperTask?.cancel()
        cinemaWhisperText = nil

        if preset.recipe.isIdentity {
            isLiveCinemaLookDismissedForScene = false
            cameraEngine.animateLivePreviewRecipe(to: .identity, presetID: preset.id, intensity: 1.0, duration: 0.30)
            if wasDifferentPreset {
                LuminaHapticsEngine.shared.playFilmRollDetent()
            }
            withAnimation(.snappy(duration: 0.2)) {
                showFilterIntensitySlider = false
            }
        } else if !wasDifferentPreset {
            withAnimation(.snappy(duration: 0.2)) {
                showFilterIntensitySlider.toggle()
            }
        } else {
            cameraEngine.animateLivePreviewRecipe(to: preset.recipe, presetID: preset.id, intensity: 1.0, duration: 0.28)
            LuminaHapticsEngine.shared.playFilmRollDetent()
            withAnimation(.snappy(duration: 0.2)) {
                showFilterIntensitySlider = false
            }
        }
    }

    private func openFilmDNAExtractorSheet() {
        let engine = cameraEngine
        if let cg = engine.captureCurrentPreviewCGImage(maxEdge: 640) {
            presetLibrarySampleImage = UIImage(cgImage: cg)
        }
        presentModalSheet(.filmDNAExtractor)
    }

    private func loadNewlyExtractedFilmRoll(_ preset: UserPresetDTO) {
        activeCinemaLook = nil
        activeOpticalIntent = preset.filmDNA?.preferredOpticalIntent
        cinemaWhisperTask?.cancel()
        cameraEngine.animateLivePreviewRecipe(to: preset.recipe, presetID: preset.id, intensity: 1.0, duration: 0.38)
        withAnimation(.snappy(duration: 0.2)) {
            showFilterIntensitySlider = false
        }
        flashCinemaWhisper("已装卷「\(preset.name)」")
    }

    private func resetLiveCinemaLookIfActive(markDismissedForScene: Bool) {
        if markDismissedForScene {
            isLiveCinemaLookDismissedForScene = true
        }
        let hadLook = (activeCinemaLook != nil)
        activeCinemaLook = nil
        activeOpticalIntent = nil
        cinemaWhisperTask?.cancel()
        cinemaWhisperText = nil
        if hadLook {
            cameraEngine.animateLivePreviewRecipe(
                to: .identity,
                presetID: UserPresetDTO.originalPresetID,
                intensity: 1.0,
                duration: 0.35
            )
            LuminaHapticsEngine.shared.playFilmRollDetent()
        }
    }

    /// Extracts a crisp, whole-word Chinese title (`<= 6` chars) for the calm Cinema Autopilot chip,
    /// falling back to the clean LUT stock name so captions are NEVER sliced mid-word (`清透纪实·白`).
    private func cleanCinemaPillTitle(for look: CinemaLookDirective) -> String {
        let caption = look.moodCaption.trimmingCharacters(in: .whitespacesAndNewlines)
        let separators = CharacterSet(charactersIn: "·・，,、 ")
        if let firstSegment = caption
            .components(separatedBy: separators)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !firstSegment.isEmpty,
           firstSegment.count <= 6 {
            return firstSegment
        }

        switch look.lutID {
        case "fuji_classic_chrome": return "富士经典"
        case "kodak_portra_400": return "柯达暖调"
        case "ricoh_positive": return "理光街头"
        case "cinestill_800t": return "港风青橙"
        case "leica_monochrom": return "徕卡黑白"
        default:
            if !look.lutID.isEmpty,
               let dnaPreset = persistenceStore.presets.first(where: { $0.filmDNA?.lutID == look.lutID }) {
                return String(dnaPreset.name.prefix(6))
            }
            return "电影氛围"
        }
    }

    private func flashCinemaWhisper(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        cinemaWhisperTask?.cancel()
        withAnimation(.easeOut(duration: 0.22)) {
            cinemaWhisperText = trimmed
        }
        cinemaWhisperTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.35)) {
                if cinemaWhisperText == trimmed {
                    cinemaWhisperText = nil
                }
            }
        }
    }

    private func acceptHiddenFrame(_ frame: HiddenFrameSuggestion) {
        let portraitFocus = MotionMath.uprightNormalizedPointToPortrait(
            frame.box.center,
            orientation: orientationModel.physicalOrientation
        )
        let targetAspect: CaptureAspectRatio? = (frame.recommendedAspect == .original)
            ? nil
            : CaptureAspectRatio.from(preset: frame.recommendedAspect)

        withAnimation(.easeOut(duration: 0.16)) {
            activeHiddenFrame = nil
        }
        cancelVerificationAndResetRound()
        motionTracker.clearGuidance()

        cameraEngine.applyHiddenFrame(
            zoomFactor: frame.recommendedZoom,
            aspectRatio: targetAspect,
            portraitFocusPoint: portraitFocus
        )

        let label = frame.tag.isEmpty ? "已切入隐藏大师构图" : "已切入 · \(frame.tag)"
        flashCinemaWhisper(label)
    }

    private func openPresetLibraryHalfSheet() {
        presentModalSheet(.presetLibrary)
        let engine = cameraEngine
        Task { @MainActor in
            if let cg = engine.captureCurrentPreviewCGImage(maxEdge: 640) {
                presetLibrarySampleImage = UIImage(cgImage: cg)
            }
        }
    }

    private func presentModalSheet(_ sheet: ActiveModalSheet) {
        if activeSheet == nil {
            activeSheet = sheet
        } else if activeSheet != sheet {
            pendingSheet = sheet
            activeSheet = nil
        }
    }

    private func promotePendingSheetIfNeeded() {
        guard activeSheet == nil, let next = pendingSheet else { return }
        pendingSheet = nil
        activeSheet = next
    }

    private var subjectLassoButton: some View {
        let isHighlighted = isSubjectSelectionMode || lockedSubject != nil
        return Button {
            if isSubjectSelectionMode {
                withAnimation(.snappy(duration: 0.18)) {
                    isSubjectSelectionMode = false
                }
            } else {
                enterSubjectSelectionMode()
            }
        } label: {
            VStack(spacing: 1) {
                Image(systemName: "scope")
                    .font(.system(size: 13, weight: .semibold))
                Text("主角")
                    .font(.system(size: 9, weight: .bold))
                    .lineLimit(1)
            }
            .foregroundStyle(isSubjectSelectionMode ? .black : (isHighlighted ? Color("AccentColor") : .white.opacity(0.90)))
            .frame(width: 40, height: 38)
            .background(
                isSubjectSelectionMode
                    ? Color("AccentColor")
                    : (isHighlighted ? Color("AccentColor").opacity(0.24) : Color.white.opacity(0.12)),
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        isHighlighted ? Color("AccentColor") : Color.white.opacity(0.14),
                        lineWidth: 0.9
                    )
            )
            .rotationEffect(iconRotationAngle)
            .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(cameraEngine.authorizationStatus == .denied || cameraEngine.authorizationStatus == .restricted)
        .accessibilityLabel(isSubjectSelectionMode ? "取消圈选主角" : "圈选拍摄主角")
    }

    private func enterSubjectSelectionMode() {
        if !settings.hasAPIKey {
            presentMissingKeyBanner()
            return
        }
        if settings.enableHaptics {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        cancelVerificationAndResetRound()
        cancelInFlightDirectorAnalysis()
        activeHiddenFrame = nil
        motionTracker.clearGuidance()
        pendingCandidates = []
        withAnimation(.snappy(duration: 0.18)) {
            isSubjectSelectionMode = true
        }
    }

    private func handleCandidateSelected(_ candidate: SubjectCandidate) {
        if settings.enableHaptics {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        let selection = UserSubjectSelection(
            name: candidate.name,
            normalizedBox: candidate.box,
            normalizedPoint: candidate.box.center,
            mode: .candidateTap
        ).clamped()
        commitSubjectSelection(selection)
    }

    private func handleUserSelectionCompleted(_ selection: UserSubjectSelection) {
        if settings.enableHaptics {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
        withAnimation(.snappy(duration: 0.16)) {
            isSubjectSelectionMode = false
        }
        commitSubjectSelection(selection)
    }

    private func commitSubjectSelection(_ selection: UserSubjectSelection) {
        pendingCandidates = []
        lockedSubject = selection
        detectedSubjectName = selection.name
        detectedSubjectBox = selection.normalizedBox
        confirmedSubjectFlashToken = UUID()

        let anchor = motionTracker.currentAttitudeSnapshot()
        lockedSubjectAnchor = anchor
        motionTracker.setSubjectDriftAnchor(anchor, thresholdDegrees: 35.0)

        // Focus & expose hardware lens directly onto the user's selected subject!
        let portraitPt = MotionMath.uprightNormalizedPointToPortrait(
            selection.normalizedPoint,
            orientation: orientationModel.physicalOrientation
        )
        cameraEngine.focusAndExpose(at: CGPoint(x: portraitPt.x, y: portraitPt.y))

        Task {
            await triggerDirectorAnalysis(
                userIntent: nil,
                selectedSubject: selection,
                silentOnMissingKey: false
            )
        }
    }

    private func clearSubjectAlignmentState() {
        isSubjectSelectionMode = false
        lockedSubject = nil
        lockedSubjectAnchor = nil
        detectedSubjectName = nil
        detectedSubjectBox = nil
        pendingCandidates = []
        motionTracker.setSubjectDriftAnchor(nil)
    }

    private func cancelInFlightDirectorAnalysis(resetSession: Bool = false) {
        analysisGeneration &+= 1
        isAnalyzingDirector = false
        isSlowNetworkAnalyzing = false
        slowNetworkHintTask?.cancel()
        slowNetworkHintTask = nil
        motionTracker.notifyBusyAnalyzing(verificationTask != nil)
        Task {
            await directorCoordinator.cancelCurrent()
            if resetSession {
                await directorCoordinator.resetSession()
            }
        }
    }

    private func cancelVerificationAndResetRound() {
        verificationGeneration &+= 1
        verificationTask?.cancel()
        verificationTask = nil
        smartZoomVerifyTask?.cancel()
        smartZoomVerifyTask = nil
        verificationRound = 0
        motionTracker.clearVerificationPending()
        motionTracker.notifyBusyAnalyzing(isAnalyzingDirector)
    }

    /// Triggers AI Director framing analysis (called by hands-free `SteadyHoldDetector`, manual `✨ 帮我拍` / voice,
    /// or V2.4 Subject Alignment tap/lasso). Immediately clears prior guidance and displays prominent thinking state
    /// BEFORE off-main-thread GPU capture. Enforces Subject Disambiguation + Ironclad Zero-Fake-Green Invariant!
    private func triggerDirectorAnalysis(
        userIntent: String?,
        selectedSubject: UserSubjectSelection? = nil,
        silentOnMissingKey: Bool = false
    ) async {
        if !settings.hasAPIKey {
            if !silentOnMissingKey {
                presentMissingKeyBanner()
            }
            return
        }

        if !silentOnMissingKey && selectedSubject == nil && settings.enableHaptics {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }

        // Clear prior guidance & candidates immediately so cancel/error can NEVER resurrect stale green `拍！`
        pendingCandidates = []
        activeHiddenFrame = nil
        if !silentOnMissingKey {
            // Manual `✨ 帮我拍` / voice / lasso re-enables Cinema Autopilot for this scene
            isLiveCinemaLookDismissedForScene = false
        }
        if selectedSubject == nil,
           let intent = userIntent?.trimmingCharacters(in: .whitespacesAndNewlines),
           !intent.isEmpty {
            // Explicit new voice/text intent replaces any previously locked subject
            lockedSubject = nil
            lockedSubjectAnchor = nil
            detectedSubjectName = nil
            detectedSubjectBox = nil
            motionTracker.setSubjectDriftAnchor(nil)
        }
        motionTracker.clearGuidance()
        cancelVerificationAndResetRound()

        analysisGeneration &+= 1
        let myGen = analysisGeneration
        let myCapSeq = captureSequence
        isAnalyzingDirector = true
        isSlowNetworkAnalyzing = false
        motionTracker.notifyBusyAnalyzing(true)

        slowNetworkHintTask?.cancel()
        slowNetworkHintTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, analysisGeneration == myGen, isAnalyzingDirector else { return }
            isSlowNetworkAnalyzing = true
        }

        defer {
            if analysisGeneration == myGen {
                slowNetworkHintTask?.cancel()
                slowNetworkHintTask = nil
                isSlowNetworkAnalyzing = false
                isAnalyzingDirector = false
                motionTracker.notifyBusyAnalyzing(verificationTask != nil)
            }
        }

        await settings.syncClient(deepSeekClient)

        let anchorAttitude = motionTracker.snapshotAnchorAttitude()
        let encodedFrame: EncodedImageResult
        do {
            // Paint crisp golden highlight box ONLY when the user just tapped/circled `selectedSubject` on THIS frame!
            encodedFrame = try await cameraEngine.captureCurrentPreviewForAI(
                preset: .viewfinder,
                annotatedSelection: selectedSubject
            )
        } catch {
            if selectedSubject != nil && detectedSubjectName == nil {
                clearSubjectAlignmentState()
            }
            if !silentOnMissingKey {
                flashToast(error.localizedDescription)
            }
            return
        }

        guard !Task.isCancelled,
              analysisGeneration == myGen,
              captureSequence == myCapSeq,
              activeCover == nil,
              !hasAnyModalSheet else {
            return
        }

        let telemetrySnapshot = cameraEngine.telemetry
        let capabilitiesSnapshot = cameraEngine.capabilities

        do {
            let decision = try await directorCoordinator.requestAnalysis(
                imageData: encodedFrame.jpegData,
                telemetry: telemetrySnapshot,
                capabilities: capabilitiesSnapshot,
                userIntent: userIntent,
                selectedSubject: selectedSubject
            )
            guard !Task.isCancelled,
                  analysisGeneration == myGen,
                  captureSequence == myCapSeq,
                  activeCover == nil,
                  !hasAnyModalSheet else {
                return
            }

            // Drop stale slow-LTE responses if user already turned > 28° away
            if let anchor = anchorAttitude, motionTracker.angularDriftDegrees(from: anchor) > 28.0 {
                if selectedSubject != nil && detectedSubjectName == nil {
                    clearSubjectAlignmentState()
                }
                if !silentOnMissingKey {
                    flashToast("画面已移动，请重新对准")
                }
                return
            }

            autoSteadyOfflineBackoffUntil = nil

            // Case 3: Ambiguous cluttered scene -> ask user to pick a subject candidate instead of guessing an arrow!
            // If the user already locked a subject (e.g. post-Smart-Zoom recheck), NEVER bounce back to `.ambiguous`
            // or drop the locked subject!
            if selectedSubject == nil, decision.subjectStatus == .ambiguous {
                motionTracker.clearGuidance()
                cinemaWhisperTask?.cancel()
                cinemaWhisperText = nil
                if lockedSubject == nil, !decision.subjectCandidates.isEmpty {
                    detectedSubjectName = nil
                    detectedSubjectBox = nil
                    pendingCandidates = decision.subjectCandidates
                    motionTracker.setSubjectDriftAnchor(anchorAttitude, thresholdDegrees: 35.0)
                }
                return
            }

            // Clear subject confirmed -> update subject label/box (skipping stale pre-zoom box flash if AI auto-zoomed!)
            pendingCandidates = []
            let resolvedName: String? = {
                if let named = decision.detectedSubjectName, !named.isEmpty {
                    return named
                }
                if let explicit = selectedSubject?.name, !explicit.isEmpty {
                    return explicit
                }
                if let lockedName = lockedSubject?.name, !lockedName.isEmpty {
                    return lockedName
                }
                return nil
            }()
            let resolvedBox = decision.detectedSubjectBox ?? selectedSubject?.normalizedBox
            detectedSubjectName = resolvedName
            if let selected = selectedSubject {
                var updated = selected
                if let resolvedName, !resolvedName.isEmpty {
                    updated.name = resolvedName
                }
                lockedSubject = updated
            } else if let resolvedName,
                      let priorName = lockedSubject?.name,
                      !priorName.isEmpty,
                      priorName != resolvedName {
                // Scene changed to a different subject without explicit re-selection — release stale lock box
                lockedSubject = nil
                lockedSubjectAnchor = nil
            }

            let allowZoom = (userIntent != nil && !userIntent!.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            let isSmartZoom = (decision.guidance?.direction == .zoomIn || decision.guidance?.direction == .zoomOut)
            let currentZoom = telemetrySnapshot.zoomFactor
            let targetAutoZoom = decision.hardware.zoomFactor ?? (isSmartZoom ? decision.guidance?.recommendedZoomFactor : nil)
            let didAutoZoom = (allowZoom || isSmartZoom)
                && (targetAutoZoom != nil && abs((targetAutoZoom ?? currentZoom) - currentZoom) > 0.12)

            if didAutoZoom {
                // Never flash stale pre-zoom coordinates over a newly zoomed frame; wait for post-zoom verify!
                detectedSubjectBox = nil
            } else {
                detectedSubjectBox = resolvedBox
                if resolvedBox != nil {
                    confirmedSubjectFlashToken = UUID()
                }
            }
            if resolvedName != nil || lockedSubject != nil {
                motionTracker.setSubjectDriftAnchor(anchorAttitude, thresholdDegrees: 35.0)
            }

            _ = await cameraEngine.apply(
                directorDecision: decision,
                allowZoomOverride: allowZoom,
                isVerificationPass: false
            )

            let hasDirectionalMovementCue: Bool = {
                guard let g = decision.guidance else { return false }
                return !g.isAligned && g.direction != .holdStill
            }()

            // V3.0.1 Live Cinema Autopilot (`一键入戏`) + Optical Intent Whisper
            // Respects manual Film Roll overrides & suppresses whisper while directional guidance card is active!
            activeOpticalIntent = decision.hardware.opticalIntent
            if let look = decision.cinemaLook,
               isLiveCinemaLookEnabled,
               isUserOnNeutralOrCinemaLook,
               !isLiveCinemaLookDismissedForScene {
                let isSameLook = (activeCinemaLook == look)
                activeCinemaLook = look
                cameraEngine.animateLivePreviewRecipe(
                    to: look.toColorRecipe(),
                    presetID: nil,
                    intensity: 1.0,
                    duration: 0.45
                )
                if hasDirectionalMovementCue || isSmartZoom {
                    cinemaWhisperTask?.cancel()
                    cinemaWhisperText = nil
                } else if !isSameLook {
                    LuminaHapticsEngine.shared.playCinemaDevelopPulse()
                    let caption = look.moodCaption.isEmpty ? cleanCinemaPillTitle(for: look) : look.moodCaption
                    flashCinemaWhisper(caption)
                }
            } else if hasDirectionalMovementCue {
                cinemaWhisperTask?.cancel()
                cinemaWhisperText = nil
            }

            // V3.0 Director's Hidden Frame (`寻景魔镜 · 徕卡亮线框`) — suppressed whenever a directional
            // movement arrow/reticle cue is active so brightlines NEVER clash with guidance arrows!
            if let hidden = decision.hiddenFrame,
               !hasDirectionalMovementCue,
               !isSubjectSelectionMode,
               countdownRemaining == nil {
                activeHiddenFrame = hidden
                if resolvedName == nil && lockedSubject == nil {
                    motionTracker.setSubjectDriftAnchor(anchorAttitude, thresholdDegrees: 35.0)
                }
            } else {
                activeHiddenFrame = nil
            }

            let driftFromAnchor = anchorAttitude.map { motionTracker.angularDriftDegrees(from: $0) } ?? 0.0

            if GuidanceStateMachine.shouldAcceptVerificationPass(decision: decision) {
                // Only accept immediate green lock-in if the phone stayed still (<= 6° drift) since frame capture!
                if driftFromAnchor <= 6.0 {
                    motionTracker.applyGuidance(
                        decision.guidance,
                        anchor: anchorAttitude,
                        zoomFactor: telemetrySnapshot.zoomFactor,
                        reasonShort: decision.reasonShort,
                        requiresVisualVerification: false
                    )
                } else {
                    motionTracker.clearGuidance()
                }
            } else if isSmartZoom, let recZoom = decision.guidance?.recommendedZoomFactor {
                let zoomLabel = abs(recZoom.rounded() - recZoom) < 0.05
                    ? "\(Int(recZoom.rounded()))×"
                    : String(format: "%.1f×", recZoom)
                flashToast("已切至 \(zoomLabel)")
                motionTracker.clearGuidance()
                schedulePostSmartZoomVerification(expectedCaptureSeq: myCapSeq)
            } else {
                // ALWAYS requiresVisualVerification: true for every directional/adjustment cue!
                motionTracker.applyGuidance(
                    decision.guidance,
                    anchor: anchorAttitude,
                    zoomFactor: telemetrySnapshot.zoomFactor,
                    reasonShort: decision.reasonShort,
                    requiresVisualVerification: true
                )
            }
        } catch let dsError as DeepSeekError where dsError == .cancelled {
            // Superseded by newer frame, shutter, or user cancel — ignore cleanly.
        } catch {
            if selectedSubject != nil && detectedSubjectName == nil {
                clearSubjectAlignmentState()
            }
            if silentOnMissingKey {
                autoSteadyOfflineBackoffUntil = Date().addingTimeInterval(10.0)
            } else {
                flashToast(error.localizedDescription)
            }
        }
    }

    private func schedulePostSmartZoomVerification(expectedCaptureSeq: UInt64) {
        smartZoomVerifyTask?.cancel()
        smartZoomVerifyTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 750_000_000)
            guard !Task.isCancelled,
                  captureSequence == expectedCaptureSeq,
                  activeCover == nil,
                  !hasAnyModalSheet,
                  cameraEngine.isSessionRunning,
                  !cameraEngine.isCapturingPhoto,
                  !cameraEngine.isCapturingBurst else {
                return
            }
            await triggerDirectorAnalysis(userIntent: nil, silentOnMissingKey: true)
        }
    }

    /// V2.3 IRONCLAD ZERO-FAKE-GREEN Verify-on-Align Loop:
    /// - NEVER calls `confirmVerificationAligned` on timeout, error, capture failure, or round cap!
    /// - ONLY turns green `拍！` when DeepSeek JUST inspected the fresh frame AND
    ///   `GuidanceStateMachine.shouldAcceptVerificationPass(decision:)` returns `true` (`defects.isEmpty && isAligned == true`).
    private func triggerVisualVerification() {
        guard settings.hasAPIKey,
              cameraEngine.isSessionRunning,
              activeCover == nil,
              !hasAnyModalSheet,
              !cameraEngine.isCapturingPhoto,
              !cameraEngine.isCapturingBurst else {
            motionTracker.clearGuidance()
            return
        }

        verificationTask?.cancel()
        verificationGeneration &+= 1
        let myVerifyGen = verificationGeneration
        verificationRound += 1
        let currentRound = verificationRound
        let myCapSeq = captureSequence
        motionTracker.notifyBusyAnalyzing(true)

        verificationTask = Task { @MainActor in
            defer {
                if verificationGeneration == myVerifyGen {
                    verificationTask = nil
                    motionTracker.notifyBusyAnalyzing(isAnalyzingDirector)
                }
            }

            // 5.0s LTE verification timeout: honestly clears guidance + toast + backoff — NEVER fake green `拍！`!
            let timeoutTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled, verificationGeneration == myVerifyGen else { return }
                if motionTracker.isAwaitingVerification {
                    verificationTask?.cancel()
                    Task { await directorCoordinator.cancelCurrent() }
                    motionTracker.clearGuidance()
                    autoSteadyOfflineBackoffUntil = Date().addingTimeInterval(10.0)
                    flashToast("网络较慢，复检未完成")
                }
            }
            defer { timeoutTask.cancel() }

            await settings.syncClient(deepSeekClient)

            let anchorAttitude = motionTracker.snapshotAnchorAttitude()
            let encodedFrame: EncodedImageResult
            do {
                encodedFrame = try await cameraEngine.captureCurrentPreviewForAI(preset: .viewfinder)
            } catch {
                if !Task.isCancelled, verificationGeneration == myVerifyGen {
                    motionTracker.clearGuidance()
                }
                return
            }

            guard !Task.isCancelled,
                  verificationGeneration == myVerifyGen,
                  captureSequence == myCapSeq,
                  motionTracker.isAwaitingVerification else {
                return
            }

            let telemetrySnapshot = cameraEngine.telemetry
            let capabilitiesSnapshot = cameraEngine.capabilities

            do {
                let decision = try await directorCoordinator.verifyAlignment(
                    imageData: encodedFrame.jpegData,
                    telemetry: telemetrySnapshot,
                    capabilities: capabilitiesSnapshot,
                    verificationRound: currentRound
                )
                guard !Task.isCancelled,
                      verificationGeneration == myVerifyGen,
                      captureSequence == myCapSeq,
                      motionTracker.isAwaitingVerification else {
                    return
                }

                // IRONCLAD INVARIANT: ONLY place `confirmVerificationAligned` can EVER be called!
                // Also verify the user's hand didn't drift > 6° away while waiting on DeepSeek!
                let verifyDrift = anchorAttitude.map { motionTracker.angularDriftDegrees(from: $0) } ?? 0.0
                if GuidanceStateMachine.shouldAcceptVerificationPass(decision: decision) {
                    if verifyDrift <= 6.0 {
                        motionTracker.confirmVerificationAligned(reasonShort: decision.reasonShort)
                        _ = await cameraEngine.apply(
                            directorDecision: decision,
                            allowZoomOverride: false,
                            isVerificationPass: true
                        )
                    } else {
                        motionTracker.clearGuidance()
                    }
                } else if decision.subjectStatus == .ambiguous {
                    motionTracker.clearGuidance()
                    // Never wipe an explicitly locked subject or pop disambiguation over it during Verify-on-Align!
                    if lockedSubject == nil, !decision.subjectCandidates.isEmpty, currentRound < 3 {
                        detectedSubjectName = nil
                        detectedSubjectBox = nil
                        pendingCandidates = decision.subjectCandidates
                        motionTracker.setSubjectDriftAnchor(anchorAttitude, thresholdDegrees: 35.0)
                    }
                } else if currentRound >= 3 {
                    // Honest exit after 3 failed verification rounds — NEVER fake green `拍！`!
                    motionTracker.clearGuidance()
                    flashToast("这个角度不太理想，换个位置试试")
                } else if let nextGuidance = decision.guidance,
                          nextGuidance.direction == .zoomIn || nextGuidance.direction == .zoomOut {
                    // Verification pass does not auto-ramp zoom; show clean tip instead of a stuck magnifying glass!
                    motionTracker.clearGuidance()
                    let zoomTip = nextGuidance.shortLabel.isEmpty ? "可尝试切焦段构图" : nextGuidance.shortLabel
                    flashToast(zoomTip)
                } else if let nextGuidance = decision.guidance {
                    // ALWAYS requiresVisualVerification: true on every adjustment round!
                    cinemaWhisperTask?.cancel()
                    cinemaWhisperText = nil
                    motionTracker.applyGuidance(
                        nextGuidance,
                        anchor: anchorAttitude,
                        zoomFactor: telemetrySnapshot.zoomFactor,
                        reasonShort: decision.reasonShort,
                        requiresVisualVerification: true
                    )
                    _ = await cameraEngine.apply(
                        directorDecision: decision,
                        allowZoomOverride: false,
                        isVerificationPass: true
                    )
                } else {
                    motionTracker.clearGuidance()
                }
            } catch let dsError as DeepSeekError where dsError == .cancelled {
                // Superseded or cancelled cleanly.
            } catch {
                guard !Task.isCancelled, verificationGeneration == myVerifyGen else { return }
                motionTracker.clearGuidance()
                autoSteadyOfflineBackoffUntil = Date().addingTimeInterval(10.0)
                flashToast("复检失败，请检查网络")
            }
        }
    }

    private func startVoiceCommandCapture() {
        showVoiceCommandOverlay = true
        Task {
            do {
                try await speechRecognizer.startListening()
            } catch let speechError as SpeechRecognizerError {
                showVoiceCommandOverlay = false
                if case .unauthorized = speechError {
                    showMicPermissionAlert = true
                } else {
                    flashToast(speechError.localizedDescription)
                }
            } catch {
                showVoiceCommandOverlay = false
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

    private func cancelVoiceCommandCapture() {
        speechRecognizer.cancelListening()
        showVoiceCommandOverlay = false
    }

    private func triggerSingleCapture() {
        guard !cameraEngine.isCapturingPhoto,
              !cameraEngine.isCapturingBurst,
              cameraEngine.authorizationStatus == .authorized else {
            return
        }

        if countdownRemaining != nil {
            cancelCountdown()
            return
        }

        if selfTimer != .off {
            startSelfTimerCountdown(seconds: selfTimer.rawValue)
            return
        }

        performImmediateSingleCapture()
    }

    private func startSelfTimerCountdown(seconds: Int) {
        countdownTask?.cancel()
        isSubjectSelectionMode = false
        pendingCandidates = []
        activeHiddenFrame = nil
        cancelVerificationAndResetRound()
        cancelInFlightDirectorAnalysis()
        motionTracker.clearGuidance()
        countdownRemaining = seconds
        countdownTask = Task { @MainActor in
            for remaining in stride(from: seconds, through: 1, by: -1) {
                guard !Task.isCancelled else { return }
                countdownRemaining = remaining
                if settings.enableHaptics {
                    UIImpactFeedbackGenerator(style: remaining == 1 ? .medium : .light).impactOccurred()
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard !Task.isCancelled else { return }
            countdownRemaining = nil
            countdownTask = nil
            performImmediateSingleCapture()
        }
    }

    private func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        countdownRemaining = nil
    }

    private func performImmediateSingleCapture() {
        guard !cameraEngine.isCapturingPhoto, !cameraEngine.isCapturingBurst else { return }

        captureSequence &+= 1
        activeHiddenFrame = nil
        isLiveCinemaLookDismissedForScene = false
        clearSubjectAlignmentState()
        cancelVerificationAndResetRound()
        cancelInFlightDirectorAnalysis()
        motionTracker.clearGuidance()
        motionTracker.recordShotCaptured()
        Task {
            await directorCoordinator.recordShutterCaptured()
        }

        if cameraEngine.cameraPosition == .front && cameraEngine.flashMode == .on {
            frontScreenFlashOpacity = 0.96
            Task {
                try? await Task.sleep(nanoseconds: 220_000_000)
                withAnimation(.easeOut(duration: 0.16)) {
                    frontScreenFlashOpacity = 0.0
                }
            }
        } else {
            withAnimation(.easeIn(duration: 0.05)) { shutterFlashOpacity = 0.65 }
            Task {
                try? await Task.sleep(nanoseconds: 70_000_000)
                withAnimation(.easeOut(duration: 0.14)) { shutterFlashOpacity = 0.0 }
            }
        }

        Task {
            do {
                let photo = try await cameraEngine.capturePhoto()
                refreshCachedGalleryThumbnail()

                // Track background PhotoKit save so Darkroom opens in <16ms and attaches phAssetLocalID asynchronously!
                let saveTask = Task<String?, Never> { @MainActor in
                    do {
                        let exported = try await photoExporter.saveCapturedPhoto(photo)
                        latestSavedAsset = (photoID: photo.id, localID: exported.phAssetLocalID)
                        let project = PhotoProjectDTO(
                            id: photo.id,
                            phAssetLocalID: exported.phAssetLocalID,
                            telemetry: photo.telemetry,
                            currentRecipe: exported.appliedRecipe
                        )
                        persistenceStore.saveProject(project)
                        cameraEngine.releaseRawDataForLastCapturedPhoto()
                        return exported.phAssetLocalID
                    } catch let exportError as PhotoExportError {
                        if case .photoLibraryUnauthorized = exportError {
                            showPhotosPermissionAlert = true
                        }
                        flashToast(exportError.localizedDescription)
                        return nil
                    } catch {
                        flashToast(error.localizedDescription)
                        return nil
                    }
                }
                pendingPhotoSave = (photoID: photo.id, task: saveTask)
                _ = await saveTask.value
                if pendingPhotoSave?.photoID == photo.id {
                    pendingPhotoSave = nil
                }
            } catch {
                flashToast(error.localizedDescription)
            }
        }
    }

    private func triggerBurstCapture() {
        guard !cameraEngine.isCapturingBurst,
              !cameraEngine.isCapturingPhoto,
              cameraEngine.authorizationStatus == .authorized else {
            return
        }
        captureSequence &+= 1
        cancelCountdown()
        activeHiddenFrame = nil
        isLiveCinemaLookDismissedForScene = false
        clearSubjectAlignmentState()
        cancelVerificationAndResetRound()
        cancelInFlightDirectorAnalysis()
        motionTracker.clearGuidance()
        motionTracker.recordShotCaptured()
        Task {
            await directorCoordinator.recordShutterCaptured()
        }
        Task {
            do {
                let frames = try await cameraEngine.captureBurst(count: 5, intervalSeconds: 0.16)
                if frames.count >= 2 {
                    presentFullScreenCover(.burst)
                } else if let single = frames.first {
                    let exported = try? await photoExporter.saveCapturedPhoto(single)
                    if let localID = exported?.phAssetLocalID {
                        latestSavedAsset = (photoID: single.id, localID: localID)
                    }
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
            let isRAW = Self.detectIsRAWData(data)
            presentFullScreenCover(.darkroom(DarkroomSessionInput(
                phAssetLocalID: item.itemIdentifier,
                imageData: data,
                isRAW: isRAW,
                isProRAW: isRAW
            )))
        }
    }

    private nonisolated static func detectIsRAWData(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let uti = CGImageSourceGetType(source) as String? else {
            return false
        }
        let lower = uti.lowercased()
        return lower.contains("raw") || lower.contains("dng")
    }

    private func cycleCaptureFormat() {
        if cameraEngine.capabilities.supportsProRAW {
            let next: CapturePhotoFormat = (cameraEngine.captureFormat == .heif) ? .proRAW : .heif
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

    private func showFocusReticle(at point: CGPoint, locked: Bool) {
        withAnimation(.spring(response: 0.22, dampingFraction: 0.78)) {
            focusReticlePoint = point
        }
        scheduleFocusReticleAutoHide(locked: locked)
    }

    private func scheduleFocusReticleAutoHide(locked: Bool) {
        focusReticleHideTask?.cancel()
        let durationNs: UInt64 = locked ? 2_800_000_000 : 2_000_000_000
        focusReticleHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: durationNs)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                focusReticlePoint = nil
                isAdjustingExposureDrag = false
            }
        }
    }

    private func presentMissingKeyBanner() {
        withAnimation(.snappy) {
            showMissingKeyBanner = true
        }
        missingKeyDismissTask?.cancel()
        missingKeyDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                showMissingKeyBanner = false
            }
        }
    }

    private func dismissMissingKeyBanner() {
        missingKeyDismissTask?.cancel()
        missingKeyDismissTask = nil
        withAnimation(.easeOut(duration: 0.18)) {
            showMissingKeyBanner = false
        }
    }

    private func flashToast(_ message: String) {
        directorErrorToast = message
        Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if directorErrorToast == message {
                directorErrorToast = nil
            }
        }
    }

    private var proApertureStripContent: some View {
        HStack(spacing: 6) {
            if cameraEngine.capabilities.supportsVariableAperture {
                ForEach(cameraEngine.capabilities.supportedApertureStops, id: \.self) { stop in
                    let isSelected = abs(cameraEngine.telemetry.aperture - stop) < 0.12
                    Button {
                        cameraEngine.setPhysicalAperture(stop)
                    } label: {
                        Text(VariableApertureBridge.formatApertureStop(stop))
                            .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(isSelected ? .black : .white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? Color("AccentColor") : Color.white.opacity(0.10),
                                in: Capsule()
                            )
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if cameraEngine.isHardwareLockedByAI {
                Button("恢复自动") {
                    Task { await cameraEngine.resetToAutomatic() }
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.16), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
        }
    }

    private var filterIntensitySliderBar: some View {
        HStack(spacing: 10) {
            Text("滤镜浓淡")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.75))
            Slider(
                value: Binding(
                    get: { cameraEngine.filterIntensity },
                    set: { cameraEngine.setFilterIntensity($0) }
                ),
                in: 0.0...1.0
            )
            .tint(Color("AccentColor"))
            Text("\(Int((cameraEngine.filterIntensity * 100).rounded()))%")
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(Color("AccentColor"))
                .frame(width: 34, alignment: .trailing)
        }
        .padding(.horizontal, 18)
    }

    // MARK: - Zoom Formatting Helpers (Live Pinch Readout e.g. `1.7x`)

    private func isZoomFactorActive(_ factor: Double, current: Double, allStops: [Double]) -> Bool {
        guard let closest = allStops.min(by: { abs($0 - current) < abs($1 - current) }) else {
            return false
        }
        return abs(closest - factor) < 0.01
    }

    private func formatZoomStop(_ factor: Double, currentZoom: Double, isSelected: Bool) -> String {
        if isSelected {
            let value = abs(currentZoom - factor) > 0.08 ? currentZoom : factor
            if abs(value.rounded() - value) < 0.05 {
                return "\(Int(value.rounded()))x"
            }
            return String(format: "%.1fx", value)
        }
        if abs(factor.rounded() - factor) < 0.05 {
            return "\(Int(factor.rounded()))"
        }
        return String(format: "%.1f", factor)
    }
}

// MARK: - Isolated ~0Hz Shutter Halo Leaf (Observes ONLY `AlignmentBadgeModel.isAligned`!)

@MainActor
private struct AlignedShutterButton: View {
    @ObservedObject var alignmentBadge: AlignmentBadgeModel
    let isCapturingPhoto: Bool
    let isCapturingBurst: Bool
    let isCountingDown: Bool
    let isDisabled: Bool
    let enableHaptics: Bool
    let onSingleCapture: () -> Void
    let onBurstCapture: () -> Void

    var body: some View {
        ProShutterButton(
            isCapturingPhoto: isCapturingPhoto,
            isCapturingBurst: isCapturingBurst,
            isCountingDown: isCountingDown,
            isAligned: alignmentBadge.isAligned,
            isDisabled: isDisabled,
            enableHaptics: enableHaptics,
            onSingleCapture: onSingleCapture,
            onBurstCapture: onBurstCapture
        )
    }
}

// MARK: - Live WYSIWYG Aspect Ratio Framing Mask (Swaps 16:9 / 9:16 via Physical Gravity Orientation!)

private struct AspectRatioFramingMask: View {
    let aspectRatio: CaptureAspectRatio

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            // On a Portrait-locked viewfinder surface (`w < h`), a `9:16` width:height crop box is
            // identically a `9:16` vertical widescreen frame in Portrait AND a `16:9` cinema letterbox
            // frame when the phone is rotated 90° sideways into Landscape!
            let targetRatio: CGFloat = {
                switch aspectRatio {
                case .ratio4x3: return w / max(h, 1)
                case .ratio1x1: return 1.0
                case .ratio16x9: return 9.0 / 16.0
                }
            }()

            let currentRatio = w / max(h, 1)
            let cropWidth: CGFloat = currentRatio > targetRatio ? h * targetRatio : w
            let cropHeight: CGFloat = currentRatio > targetRatio ? h : w / targetRatio
            let barW = max(0, (w - cropWidth) * 0.5)
            let barH = max(0, (h - cropHeight) * 0.5)

            ZStack {
                if barH > 1 {
                    VStack(spacing: 0) {
                        Color.black.opacity(0.66).frame(height: barH)
                        Spacer(minLength: 0)
                        Color.black.opacity(0.66).frame(height: barH)
                    }
                }
                if barW > 1 {
                    HStack(spacing: 0) {
                        Color.black.opacity(0.66).frame(width: barW)
                        Spacer(minLength: 0)
                        Color.black.opacity(0.66).frame(width: barW)
                    }
                }
                Rectangle()
                    .strokeBorder(Color.white.opacity(0.35), lineWidth: 0.7)
                    .frame(width: cropWidth, height: cropHeight)
            }
        }
    }
}

// MARK: - Unfreezable @GestureState Tactile Shutter Button (Drag-Out Cancel <= 52pt!)

@MainActor
private struct ProShutterButton: View {
    let isCapturingPhoto: Bool
    let isCapturingBurst: Bool
    let isCountingDown: Bool
    let isAligned: Bool
    let isDisabled: Bool
    let enableHaptics: Bool
    let onSingleCapture: () -> Void
    let onBurstCapture: () -> Void

    @GestureState private var isFingerDown: Bool = false
    @State private var holdProgress: CGFloat = 0.0
    @State private var didFireBurst: Bool = false
    @State private var handledNormalEnd: Bool = false
    @State private var holdTask: Task<Void, Never>?

    private let emerald = Color(red: 0.28, green: 0.90, blue: 0.56)

    var body: some View {
        ZStack {
            if isAligned && !isCountingDown {
                Circle()
                    .stroke(emerald.opacity(0.85), lineWidth: 3.5)
                    .frame(width: 84, height: 84)
                    .shadow(color: emerald.opacity(0.65), radius: 10)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }

            Circle()
                .strokeBorder(isCountingDown ? Color.red : (isAligned ? emerald : Color.white), lineWidth: 3.5)
                .frame(width: 74, height: 74)

            if holdProgress > 0.01 {
                Circle()
                    .trim(from: 0, to: holdProgress)
                    .stroke(Color("AccentColor"), style: StrokeStyle(lineWidth: 4.0, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 74, height: 74)
            }

            if isCountingDown {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.red)
                    .frame(width: 28, height: 28)
            } else {
                Circle()
                    .fill(isCapturingBurst ? Color("AccentColor") : (isAligned ? emerald : Color.white))
                    .frame(width: 62, height: 62)
                    .scaleEffect((isFingerDown || isCapturingPhoto) ? 0.86 : 1.0)
                    .animation(.easeOut(duration: 0.12), value: isFingerDown)
                    .animation(.easeOut(duration: 0.12), value: isCapturingPhoto)
            }
        }
        .frame(width: 86, height: 86)
        .opacity(isDisabled ? 0.38 : 1.0)
        .contentShape(Circle())
        .animation(.spring(response: 0.26, dampingFraction: 0.72), value: isAligned)
        .allowsHitTesting(!isDisabled)
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($isFingerDown) { _, state, _ in
                    state = true
                }
                .onEnded { value in
                    handledNormalEnd = true
                    holdTask?.cancel()
                    holdTask = nil
                    let firedBurst = didFireBurst
                    didFireBurst = false
                    withAnimation(.easeOut(duration: 0.15)) {
                        holdProgress = 0.0
                    }
                    let dx = value.location.x - 43.0
                    let dy = value.location.y - 43.0
                    if !firedBurst && hypot(dx, dy) <= 52.0 {
                        onSingleCapture()
                    }
                }
        )
        .onChange(of: isFingerDown) { _, isDown in
            if isDown {
                handledNormalEnd = false
                didFireBurst = false
                holdProgress = 0.0

                if enableHaptics {
                    let gen = UIImpactFeedbackGenerator(style: .light)
                    gen.prepare()
                    gen.impactOccurred()
                }

                guard !isCountingDown else { return }

                holdTask?.cancel()
                holdTask = Task { @MainActor in
                    let holdDuration: Double = 0.36
                    let steps = 18
                    let stepNs = UInt64((holdDuration / Double(steps)) * 1_000_000_000)
                    for step in 1...steps {
                        try? await Task.sleep(nanoseconds: stepNs)
                        guard !Task.isCancelled, isFingerDown else { return }
                        withAnimation(.linear(duration: 0.02)) {
                            holdProgress = CGFloat(step) / CGFloat(steps)
                        }
                    }
                    guard !Task.isCancelled, isFingerDown else { return }
                    didFireBurst = true
                    if enableHaptics {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    }
                    onBurstCapture()
                }
            } else if !handledNormalEnd {
                holdTask?.cancel()
                holdTask = nil
                didFireBurst = false
                withAnimation(.easeOut(duration: 0.15)) {
                    holdProgress = 0.0
                }
            }
        }
        .onDisappear {
            holdTask?.cancel()
            holdTask = nil
            didFireBurst = false
            holdProgress = 0.0
        }
        .accessibilityLabel(isCountingDown ? "取消定时拍摄" : "快门：轻点拍照，按住连拍")
    }
}

// MARK: - Rule-of-Thirds Composition Grid (Outdoor Contrast Shadow)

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
            .stroke(Color.white.opacity(0.28), lineWidth: 0.65)
            .shadow(color: .black.opacity(0.65), radius: 1.5)
        }
    }
}
