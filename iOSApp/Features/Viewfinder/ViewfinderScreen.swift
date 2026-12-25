@preconcurrency import AVFoundation
@preconcurrency import AVKit
import LuminaCore
@preconcurrency import PhotosUI
import SwiftUI
@preconcurrency import UIKit

/// V2 Lumina Viewfinder — **"Look Pro, Operate Like a Fool (看着极度专业，用起来完全傻瓜)"**:
///
/// - **Top Bar**: Minimal & calm — Left `✨ AI引导` (`关` / `点按` / `自动`), Center quiet `P3 · HEIF` badge
///   (interactive RAW toggle only in Pro Mode), Right `44×44pt` Settings gear.
/// - **Live Viewfinder Canvas**: 60fps Display P3 `MetalPreviewView` (auto-pauses on background/covers — P0-3)
///   + `DirectorHUDOverlay` (60fps `MotionGuidanceTracker` visual arrows, target reticle, emerald haptic lock-in,
///   and sleek read-only Cinema Autopilot Telemetry Dashboard).
/// - **Thumb-Zone Bottom Deck**:
///   - Zoom wheel (`0.5 / 1x / 2` on iPhone 16; `0.5 / 1x / 2 / 4 / 8` on iPhone 18 Pro) + **Flip Camera (`40×40pt`)** on right end.
///   - Visual color-signature film filter strip (fixed `原图` + 6 curated looks + inline intensity slider + `全部` 2-col half-sheet).
///   - Gallery thumbnail (P1-3 safe ID pairing + P1-4 upright) | Emerald-halo Shutter (press haptic + hold radial burst) | `✨ 帮我拍` (tap guidance / hold voice).
@MainActor
public struct ViewfinderScreen: View {
    @Environment(\.scenePhase) private var scenePhase

    @ObservedObject public var cameraEngine: CameraEngine
    @ObservedObject public var motionTracker: MotionGuidanceTracker
    @ObservedObject public var settings: AppSettings
    @ObservedObject public var persistenceStore: LuminaPersistenceStore
    @ObservedObject public var speechRecognizer: SpeechCommandRecognizer
    public let deepSeekClient: DeepSeekClient
    public let directorCoordinator: DirectorRequestCoordinator
    public let photoExporter: PhotoExportActor

    // Director & UI feedback state
    @State private var isAnalyzingDirector: Bool = false
    @State private var directorErrorToast: String?
    @State private var showMissingKeyBanner: Bool = false
    @State private var showVoiceCommandOverlay: Bool = false
    @State private var focusReticlePoint: CGPoint?
    @State private var shutterFlashOpacity: Double = 0.0

    // Inline filter intensity & Pro manual strip state
    @State private var showFilterIntensitySlider: Bool = false
    @State private var showProApertureStrip: Bool = false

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

    // Latest capture & navigation state (P1-3 fixed: pair localID with photo.id!)
    @State private var latestThumbnail: UIImage?
    @State private var latestSavedAsset: (photoID: UUID, localID: String)?
    @State private var presetLibrarySampleImage: UIImage?
    @State private var activeCover: ActiveFullScreenCover?
    @State private var pendingCover: ActiveFullScreenCover?
    @State private var showPresetLibrary: Bool = false
    @State private var showSettings: Bool = false
    @State private var showPhotosPicker: Bool = false
    @State private var selectedPhotoPickerItem: PhotosPickerItem?

    private var isPreviewPaused: Bool {
        scenePhase != .active || activeCover != nil
    }

    public init(
        cameraEngine: CameraEngine,
        motionTracker: MotionGuidanceTracker,
        settings: AppSettings,
        persistenceStore: LuminaPersistenceStore,
        speechRecognizer: SpeechCommandRecognizer,
        deepSeekClient: DeepSeekClient,
        directorCoordinator: DirectorRequestCoordinator,
        photoExporter: PhotoExportActor = .shared
    ) {
        self.cameraEngine = cameraEngine
        self.motionTracker = motionTracker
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
        // P2-1 fix: only trigger hardware Camera Control shutter when viewfinder is unobstructed
        .onCameraCaptureEvent { event in
            guard event.phase == .ended,
                  activeCover == nil,
                  !showSettings,
                  !showPresetLibrary,
                  !showPhotosPicker else {
                return
            }
            triggerSingleCapture()
        }
        .onAppear {
            cameraEngine.isSilentAutoRecoveryEnabled = !settings.isProMode
            cameraEngine.startSession()
            motionTracker.hapticsEnabled = settings.enableHaptics
            motionTracker.start()
            syncCaptureFormatPreference()
            cameraEngine.setPinnedPresets(
                persistenceStore.pinnedPresets,
                selectedPresetID: cameraEngine.activePresetID
            )
        }
        .onDisappear {
            motionTracker.stop()
            Task { await directorCoordinator.cancelCurrent() }
        }
        // P0-3 fix: cleanly pause/resume motion & Metal rendering on background / full-screen covers
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                if activeCover == nil {
                    motionTracker.start()
                }
            } else {
                motionTracker.stop()
                Task { await directorCoordinator.cancelCurrent() }
            }
        }
        .onChange(of: activeCover != nil) { _, hasCover in
            if hasCover {
                cameraEngine.pauseForOverlay()
                motionTracker.stop()
                Task { await directorCoordinator.cancelCurrent() }
            } else {
                cameraEngine.resumeFromOverlay()
                if scenePhase == .active {
                    motionTracker.start()
                }
            }
        }
        .onChange(of: persistenceStore.pinnedPresets) { _, updated in
            cameraEngine.setPinnedPresets(updated, selectedPresetID: cameraEngine.activePresetID)
        }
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
        }
        .onChange(of: settings.hasAPIKey) { _, hasKey in
            if hasKey {
                showMissingKeyBanner = false
            }
        }
        .onChange(of: cameraEngine.capabilities.supportsProRAW) { _, _ in
            syncCaptureFormatPreference()
        }
        .onChange(of: settings.directorMode) { _, newMode in
            if newMode != .autoPatrol {
                motionTracker.clearGuidance()
                Task {
                    await directorCoordinator.cancelCurrent()
                    await directorCoordinator.resetSession()
                }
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
        // Auto-guidance loop (pauses when aligned, thermal-throttled, or any sheet/cover is open — P2-2 fix)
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
        // P1-2 fix: passes ONE snapshot captured when tapping "全部" (never re-rendered at 15Hz in body!)
        .sheet(isPresented: $showPresetLibrary) {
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
            .presentationDetents([.medium, .large])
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

    // MARK: - Top Bar (Calm, Cinema-Clean, Zero Anxiety)

    private var topBar: some View {
        let isAutoOn = settings.isAutoGuidanceEnabled
        return HStack {
            // Left: Crystal-clear 2-state toggle (`✨ 自动引导` ON/OFF)
            Button {
                let nextState = !settings.isAutoGuidanceEnabled
                settings.isAutoGuidanceEnabled = nextState
                if !nextState {
                    motionTracker.clearGuidance()
                    Task {
                        await directorCoordinator.cancelCurrent()
                        await directorCoordinator.resetSession()
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isAutoOn ? Color("AccentColor") : .white.opacity(0.65))
                    Text("自动引导")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(isAutoOn ? .white : .white.opacity(0.68))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    isAutoOn ? Color("AccentColor").opacity(0.28) : Color.white.opacity(0.11),
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(
                        isAutoOn ? Color("AccentColor") : Color.white.opacity(0.12),
                        lineWidth: 0.9
                    )
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isAutoOn ? "关闭自动拍照引导" : "开启自动拍照引导")

            Spacer()

            // Center: Quiet P3 format badge (read-only in Consumer Mode; clickable RAW toggle in Pro Mode)
            formatBadgeView

            Spacer()

            // Right: Ergonomic 44×44pt Settings button
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("设置")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var formatBadgeView: some View {
        let label = "P3 · \(cameraEngine.effectiveCaptureFormat.displayName)"
        let badge = Text(label)
            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(cameraEngine.effectiveCaptureFormat == .heif ? .white.opacity(0.62) : Color("AccentColor"))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.07), in: Capsule())

        if settings.isProMode {
            Button {
                cycleCaptureFormat()
            } label: {
                badge
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换 RAW 与 HEIF 格式")
        } else {
            badge
        }
    }

    // MARK: - Viewfinder Canvas (Metal Preview + Grid + 60fps HUD + Voice Bar)

    private var viewfinderCanvas: some View {
        GeometryReader { geo in
            ZStack {
                MetalPreviewView(
                    cameraEngine: cameraEngine,
                    contentMode: .aspectFill,
                    isPaused: isPreviewPaused,
                    onTapToFocus: { normalizedImagePoint in
                        // Tapping to focus also cleanly clears any active visual guide
                        if motionTracker.hasActiveGuidance {
                            motionTracker.clearGuidance()
                        }
                        // P1-6 fix: convert normalized sensor point back through renderer's .aspectFill mapping
                        let mappedRect = cameraEngine.previewRenderer.normalizedImageRectToViewRect(
                            CGRect(x: normalizedImagePoint.x, y: normalizedImagePoint.y, width: 0, height: 0),
                            in: geo.size
                        )
                        showFocusReticle(at: mappedRect.origin)
                    }
                )

                if settings.showGridOverlay {
                    RuleOfThirdsGridOverlay()
                        .allowsHitTesting(false)
                }

                if let reticle = focusReticlePoint {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color("AccentColor"), lineWidth: 1.5)
                        .frame(width: 66, height: 66)
                        .position(reticle)
                        .allowsHitTesting(false)
                        .transition(.scale(scale: 1.25).combined(with: .opacity))
                }

                // Shutter blink feedback
                Color.black
                    .opacity(shutterFlashOpacity)
                    .allowsHitTesting(false)

                // V2.1 Calm Visual Guidance + Single-Line Cinema Autopilot Dashboard
                if !cameraEngine.isCameraControlsFullscreen {
                    DirectorHUDOverlay(
                        motionTracker: motionTracker,
                        telemetry: cameraEngine.telemetry,
                        activeHardwarePlan: cameraEngine.lastSolvedPlan,
                        recentlyAIAdjustedFields: cameraEngine.recentlyAIAdjustedFields,
                        isHardwareLockedByAI: cameraEngine.isHardwareLockedByAI,
                        isAnalyzing: isAnalyzingDirector,
                        thermalWarning: thermalBannerText,
                        isProMode: settings.isProMode,
                        onDismissGuidance: {
                            motionTracker.clearGuidance()
                            Task { await directorCoordinator.cancelCurrent() }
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

                // Actionable No-API-Key banner (tapping "去设置" opens SettingsView directly!)
                if showMissingKeyBanner && !settings.hasAPIKey {
                    VStack {
                        HStack(spacing: 10) {
                            Image(systemName: "sparkles")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color("AccentColor"))
                            Text("配置 AI 密钥后开启拍照引导")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white)
                            Spacer(minLength: 4)
                            Button("去设置") {
                                showMissingKeyBanner = false
                                showSettings = true
                            }
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .background(Color("AccentColor"), in: Capsule())
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.black.opacity(0.80), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color("AccentColor").opacity(0.5), lineWidth: 0.8))
                        .padding(.horizontal, 14)
                        .padding(.top, 12)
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
                            onCancel: {
                                showVoiceCommandOverlay = false
                            },
                            onSubmit: { spoken in
                                showVoiceCommandOverlay = false
                                Task { await triggerDirectorAnalysis(userIntent: spoken) }
                            }
                        )
                        .padding(.horizontal, 12)
                        .padding(.bottom, 54)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                // Transient error toast (plain Chinese)
                if let toast = directorErrorToast ?? cameraEngine.lastErrorMessage {
                    VStack {
                        Text(toast)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.black.opacity(0.78), in: Capsule())
                            .overlay(Capsule().strokeBorder(.orange.opacity(0.55), lineWidth: 0.8))
                            .padding(.top, showMissingKeyBanner ? 62 : 12)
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
                        .background(.black.opacity(0.75), in: Capsule())
                        .padding(.top, 14)
                        Spacer()
                    }
                }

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
            Text(cameraEngine.interruptionMessage ?? "相机画面暂时中断，恢复后自动继续")
                .font(.caption.weight(.medium))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
        }
        .padding(18)
        .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Bottom Control Deck (One-Handed Thumb Ergonomics)

    private var bottomControlDeck: some View {
        VStack(spacing: 10) {
            // Zoom Row + Thumb-Zone Flip Camera Button on the Right End
            HStack(spacing: 10) {
                if settings.isProMode && cameraEngine.capabilities.supportsVariableAperture {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            showProApertureStrip.toggle()
                        }
                    } label: {
                        Text(VariableApertureBridge.formatApertureStop(cameraEngine.telemetry.aperture))
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(showProApertureStrip ? .black : Color("AccentColor"))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(
                                showProApertureStrip ? Color("AccentColor") : Color.white.opacity(0.12),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("手动光圈档位")
                }

                Spacer(minLength: 0)

                zoomWheel

                Spacer(minLength: 0)

                // Flip front/rear camera placed in ergonomic thumb zone (40×40pt)
                Button {
                    motionTracker.clearGuidance()
                    Task { await directorCoordinator.resetSession() }
                    cameraEngine.toggleCameraPosition()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 40, height: 40)
                        .background(Color.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("切换前后镜头")
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            // Optional Pro-Mode Physical Aperture & Manual Reset Strip (hidden by default!)
            if settings.isProMode && showProApertureStrip {
                HStack(spacing: 8) {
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
                                    .padding(.vertical, 5)
                                    .background(
                                        isSelected ? Color("AccentColor") : Color.white.opacity(0.10),
                                        in: Capsule()
                                    )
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
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.16), in: Capsule())
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            // Inline Filter Intensity Slider (shown when tapping active non-original filter)
            if showFilterIntensitySlider && !cameraEngine.activeRecipe.isIdentity {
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
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            // Visual Color-Signature Filter Disc Strip
            visualFilterStrip

            // Primary Action Row: Gallery/Darkroom | Emerald-Halo Shutter | "帮我拍" AI Button
            HStack {
                galleryAndDarkroomButton
                Spacer()
                ProShutterButton(
                    isCapturingPhoto: cameraEngine.isCapturingPhoto,
                    isCapturingBurst: cameraEngine.isCapturingBurst,
                    isAligned: motionTracker.hasActiveGuidance && motionTracker.isAligned,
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
                        .foregroundStyle(isSelected ? Color("AccentColor") : .white.opacity(0.82))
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

    private var visualFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(persistenceStore.pinnedPresets) { preset in
                    let isSelected = cameraEngine.activePresetID == preset.id
                    Button {
                        selectFilterPreset(preset)
                    } label: {
                        VStack(spacing: 4) {
                            ZStack {
                                PresetColorSignatureSwatch(recipe: preset.recipe)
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
                                        .shadow(color: .black.opacity(0.7), radius: 2)
                                }
                            }
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        isSelected ? Color("AccentColor") : Color.white.opacity(0.24),
                                        lineWidth: isSelected ? 2.2 : 0.9
                                    )
                            )

                            Text(preset.name)
                                .font(.system(size: 10.5, weight: isSelected ? .bold : .medium))
                                .foregroundStyle(isSelected ? Color("AccentColor") : .white.opacity(0.82))
                                .lineLimit(1)
                        }
                        .frame(minWidth: 46)
                    }
                    .buttonStyle(.plain)
                }

                // "全部" half-sheet button (snapshots ONE preview image on tap — P1-2 fix!)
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
                        Text("全部")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .frame(minWidth: 42)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开全部滤镜")
            }
            .padding(.horizontal, 16)
        }
    }

    private var galleryAndDarkroomButton: some View {
        Button {
            if let captured = cameraEngine.lastCapturedPhoto {
                // P1-3 fix: only attach phAssetLocalID if it matches this exact captured photo's UUID!
                let matchingLocalID = (latestSavedAsset?.photoID == captured.id) ? latestSavedAsset?.localID : nil
                let existing = matchingLocalID.flatMap { persistenceStore.fetchProject(phAssetLocalID: $0) }
                presentFullScreenCover(.darkroom(DarkroomSessionInput.fromCapturedPhoto(
                    captured,
                    phAssetLocalID: matchingLocalID,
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

    // MARK: - Actions & Pipelines

    private func selectFilterPreset(_ preset: UserPresetDTO) {
        if preset.recipe.isIdentity {
            cameraEngine.applyPreset(preset)
            withAnimation(.snappy(duration: 0.2)) {
                showFilterIntensitySlider = false
            }
        } else if cameraEngine.activePresetID == preset.id {
            withAnimation(.snappy(duration: 0.2)) {
                showFilterIntensitySlider.toggle()
            }
        } else {
            cameraEngine.applyPreset(preset)
            withAnimation(.snappy(duration: 0.2)) {
                showFilterIntensitySlider = false
            }
        }
    }

    private func openPresetLibraryHalfSheet() {
        // P1-2 fix: take ONE snapshot on tap rather than re-creating CGImage at 15Hz in body
        if let cg = cameraEngine.captureCurrentPreviewCGImage() {
            presetLibrarySampleImage = UIImage(cgImage: cg)
        }
        showPresetLibrary = true
    }

    private var autoPatrolTaskKey: String {
        "\(settings.directorMode.rawValue)-\(settings.autoPatrolInterval)-\(cameraEngine.shouldPauseAutoPatrol)-\(activeCover != nil)-\(showSettings)-\(showPresetLibrary)-\(showPhotosPicker)"
    }

    private func runAutoPatrolLoop() async {
        guard settings.directorMode == .autoPatrol,
              !cameraEngine.shouldPauseAutoPatrol,
              activeCover == nil,
              !showSettings,
              !showPresetLibrary,
              !showPhotosPicker else {
            return
        }

        while !Task.isCancelled {
            let intervalNs = UInt64(max(1.5, settings.autoPatrolInterval) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: intervalNs)
            guard !Task.isCancelled else { break }

            // Auto-quiet: stop nagging once already aligned in sweet spot!
            guard settings.directorMode == .autoPatrol,
                  settings.hasAPIKey,
                  cameraEngine.isSessionRunning,
                  !cameraEngine.shouldPauseAutoPatrol,
                  !cameraEngine.isCapturingPhoto,
                  !cameraEngine.isCapturingBurst,
                  !speechRecognizer.isListening,
                  !motionTracker.isAligned else {
                continue
            }

            await triggerDirectorAnalysis(userIntent: nil, silentOnMissingKey: true)
        }
    }

    private func triggerDirectorAnalysis(userIntent: String?, silentOnMissingKey: Bool = false) async {
        if !settings.hasAPIKey {
            if !silentOnMissingKey {
                withAnimation(.snappy) {
                    showMissingKeyBanner = true
                }
            }
            return
        }

        await settings.syncClient(deepSeekClient)

        // Snapshot device physical attitude at the EXACT instant the preview frame is grabbed
        let anchorAttitude = motionTracker.snapshotAnchorAttitude()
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
            // Drive 60fps local visual arrows + reticle + haptic lock-in immediately
            motionTracker.applyGuidance(
                decision.guidance,
                anchor: anchorAttitude,
                zoomFactor: telemetrySnapshot.zoomFactor
            )
            // Silently tune hardware for Cinema Autopilot dashboard (only allow zoom jump on explicit voice intent)
            let allowZoom = (userIntent != nil && !userIntent!.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            _ = await cameraEngine.apply(directorDecision: decision, allowZoomOverride: allowZoom)
        } catch let dsError as DeepSeekError where dsError == .cancelled {
            // Superseded by newer frame — ignore cleanly.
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
                // P1-10 fix: always dismiss voice overlay when microphone startup fails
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

    private func triggerSingleCapture() {
        guard !cameraEngine.isCapturingPhoto, !cameraEngine.isCapturingBurst else { return }

        // Auto-quiet & clear framing history after taking a shot (preserves spoken style preference)
        motionTracker.clearGuidance()
        Task { await directorCoordinator.recordShutterCaptured() }

        withAnimation(.easeIn(duration: 0.05)) { shutterFlashOpacity = 0.65 }
        Task {
            try? await Task.sleep(nanoseconds: 70_000_000)
            withAnimation(.easeOut(duration: 0.14)) { shutterFlashOpacity = 0.0 }
        }

        Task {
            do {
                let photo = try await cameraEngine.capturePhoto()
                // P1-4 fixed: previewCGImage is pre-baked upright by CameraEngine
                if let cg = photo.previewCGImage {
                    latestThumbnail = UIImage(cgImage: cg)
                } else if let img = UIImage(data: photo.imageData) {
                    latestThumbnail = img
                }

                let exported = try await photoExporter.saveCapturedPhoto(photo)
                // P1-3 fix: store paired (photo.id, localID)
                latestSavedAsset = (photoID: photo.id, localID: exported.phAssetLocalID)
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
        motionTracker.clearGuidance()
        Task { await directorCoordinator.recordShutterCaptured() }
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
            presentFullScreenCover(.darkroom(DarkroomSessionInput(
                phAssetLocalID: item.itemIdentifier,
                imageData: data,
                isRAW: false
            )))
        }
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

    private func showFocusReticle(at point: CGPoint) {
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

// MARK: - Tactile Shutter Button (Light Haptic + Emerald Alignment Halo + Radial Burst Ring)

@MainActor
private struct ProShutterButton: View {
    let isCapturingPhoto: Bool
    let isCapturingBurst: Bool
    let isAligned: Bool
    let enableHaptics: Bool
    let onSingleCapture: () -> Void
    let onBurstCapture: () -> Void

    @State private var isPressing: Bool = false
    @State private var holdProgress: CGFloat = 0.0
    @State private var didFireBurst: Bool = false
    @State private var holdTask: Task<Void, Never>?

    private let emerald = Color(red: 0.28, green: 0.90, blue: 0.56)

    var body: some View {
        ZStack {
            // Emerald halo glow when 60fps MotionGuidanceTracker locks into sweet spot!
            if isAligned {
                Circle()
                    .stroke(emerald.opacity(0.85), lineWidth: 3.5)
                    .frame(width: 84, height: 84)
                    .shadow(color: emerald.opacity(0.65), radius: 10)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }

            // Outer white shutter ring
            Circle()
                .strokeBorder(isAligned ? emerald : Color.white, lineWidth: 3.5)
                .frame(width: 74, height: 74)

            // Smooth radial progress arc while holding for burst capture (replaces static "长按连拍" text)
            if holdProgress > 0.01 {
                Circle()
                    .trim(from: 0, to: holdProgress)
                    .stroke(Color("AccentColor"), style: StrokeStyle(lineWidth: 4.0, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 74, height: 74)
            }

            // Inner tactile shutter disc
            Circle()
                .fill(isCapturingBurst ? Color("AccentColor") : (isAligned ? emerald : Color.white))
                .frame(width: 62, height: 62)
                .scaleEffect((isPressing || isCapturingPhoto) ? 0.86 : 1.0)
                .animation(.easeOut(duration: 0.12), value: isPressing)
                .animation(.easeOut(duration: 0.12), value: isCapturingPhoto)
        }
        .frame(width: 86, height: 86)
        .contentShape(Circle())
        .animation(.spring(response: 0.26, dampingFraction: 0.72), value: isAligned)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !isPressing else { return }
                    isPressing = true
                    didFireBurst = false
                    holdProgress = 0.0

                    if enableHaptics {
                        let gen = UIImpactFeedbackGenerator(style: .light)
                        gen.prepare()
                        gen.impactOccurred()
                    }

                    holdTask?.cancel()
                    holdTask = Task { @MainActor in
                        let holdDuration: Double = 0.36
                        let steps = 18
                        let stepNs = UInt64((holdDuration / Double(steps)) * 1_000_000_000)
                        for step in 1...steps {
                            try? await Task.sleep(nanoseconds: stepNs)
                            guard !Task.isCancelled, isPressing else { return }
                            withAnimation(.linear(duration: 0.02)) {
                                holdProgress = CGFloat(step) / CGFloat(steps)
                            }
                        }
                        guard !Task.isCancelled, isPressing else { return }
                        didFireBurst = true
                        if enableHaptics {
                            let gen = UIImpactFeedbackGenerator(style: .medium)
                            gen.impactOccurred()
                        }
                        onBurstCapture()
                    }
                }
                .onEnded { _ in
                    holdTask?.cancel()
                    holdTask = nil
                    let firedBurst = didFireBurst
                    isPressing = false
                    didFireBurst = false
                    withAnimation(.easeOut(duration: 0.15)) {
                        holdProgress = 0.0
                    }
                    if !firedBurst {
                        onSingleCapture()
                    }
                }
        )
        .onDisappear {
            holdTask?.cancel()
            holdTask = nil
        }
        .accessibilityLabel("快门：轻点拍照，按住连拍")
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
