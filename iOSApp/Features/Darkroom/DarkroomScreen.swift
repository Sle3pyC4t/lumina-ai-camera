@preconcurrency import CoreImage
import ImageIO
import LuminaCore
@preconcurrency import PhotosUI
import SwiftUI
@preconcurrency import UIKit

/// Input payload handed into `DarkroomScreen` from either a fresh camera capture or Apple Photos.
public struct DarkroomSessionInput: Identifiable, @unchecked Sendable {
    public let id: UUID
    public var phAssetLocalID: String?
    public let imageData: Data
    public let isRAW: Bool
    public let isProRAW: Bool
    public let telemetry: CameraTelemetry?
    public let semanticMasks: SemanticMasks?
    public let depthDataImage: CIImage?
    public let virtualApertureBlurRadius: Double
    public let initialRecipe: ColorRecipe
    public let initialChatHistory: [ChatTurnDTO]
    /// Optional in-flight PhotoKit save task started right after shutter so Darkroom opens in <16ms
    /// and attaches the resulting `phAssetLocalID` asynchronously (zero open freeze, zero duplicate saves).
    public let pendingAssetSaveTask: Task<String?, Never>?

    public init(
        id: UUID = UUID(),
        phAssetLocalID: String? = nil,
        imageData: Data,
        isRAW: Bool,
        isProRAW: Bool = false,
        telemetry: CameraTelemetry? = nil,
        semanticMasks: SemanticMasks? = nil,
        depthDataImage: CIImage? = nil,
        virtualApertureBlurRadius: Double = 0.0,
        initialRecipe: ColorRecipe = .identity,
        initialChatHistory: [ChatTurnDTO] = [],
        pendingAssetSaveTask: Task<String?, Never>? = nil
    ) {
        self.id = id
        self.phAssetLocalID = phAssetLocalID
        self.imageData = imageData
        self.isRAW = isRAW
        self.isProRAW = isProRAW
        self.telemetry = telemetry
        self.semanticMasks = semanticMasks
        self.depthDataImage = depthDataImage
        self.virtualApertureBlurRadius = virtualApertureBlurRadius
        self.initialRecipe = initialRecipe
        self.initialChatHistory = initialChatHistory
        self.pendingAssetSaveTask = pendingAssetSaveTask
    }

    public static func fromCapturedPhoto(
        _ photo: CapturedPhoto,
        phAssetLocalID: String? = nil,
        existingProject: PhotoProjectDTO? = nil,
        pendingAssetSaveTask: Task<String?, Never>? = nil
    ) -> DarkroomSessionInput {
        DarkroomSessionInput(
            id: photo.id,
            phAssetLocalID: phAssetLocalID ?? existingProject?.phAssetLocalID,
            imageData: photo.imageData,
            isRAW: photo.isRAW,
            isProRAW: photo.isProRAW,
            telemetry: photo.telemetry,
            semanticMasks: photo.semanticMasks,
            depthDataImage: photo.depthDataImage,
            virtualApertureBlurRadius: photo.virtualApertureBlurRadius,
            initialRecipe: existingProject?.currentRecipe ?? photo.appliedRecipe,
            initialChatHistory: existingProject?.chatHistory ?? [],
            pendingAssetSaveTask: pendingAssetSaveTask
        )
    }

    public static func fromLoadedAsset(
        _ asset: LoadedPhotoAsset,
        existingProject: PhotoProjectDTO? = nil
    ) -> DarkroomSessionInput {
        DarkroomSessionInput(
            phAssetLocalID: asset.phAssetLocalID,
            imageData: asset.imageData,
            isRAW: asset.isRAW,
            isProRAW: asset.isRAW,
            telemetry: existingProject?.telemetry,
            semanticMasks: nil,
            depthDataImage: nil,
            virtualApertureBlurRadius: 0.0,
            initialRecipe: existingProject?.currentRecipe ?? asset.savedRecipe ?? .identity,
            initialChatHistory: existingProject?.chatHistory ?? []
        )
    }
}

/// V2.2 Final Post-Capture Editor ("Look Pro, Operate Like a Fool"):
/// - Proportional keyboard-safe Portrait & side-by-side Landscape layout using `AnyLayout` (zero identity teardown on rotation).
/// - Clean top bar (`关闭 | 修图 | 保存 ···`), floating canvas Undo/Redo pills (`44×44`), `@GestureState` `按住对比` (`44×44`),
///   and bounded pinch/pan disabled cleanly at `1.0x`.
/// - Zero background Metal GPU execution (`scenePhase` cancellation), single-demosaic materialized working preview + 160px
///   preset thumbnails + fast AI JPEG upload, Undo snapshots on filter strength slider, and 1-tap Settings recovery on errors.
@MainActor
public struct DarkroomScreen: View {
    private enum BottomTab: String, CaseIterable, Identifiable {
        case filters = "滤镜"
        case aiEdit = "AI 修图"
        case adjust = "微调"

        var id: String { rawValue }
    }

    public let input: DarkroomSessionInput
    @ObservedObject public var settings: AppSettings
    public let updateChecker: AppUpdateChecker
    public let capabilities: CameraCapabilityProfile
    public let deepSeekClient: DeepSeekClient
    public let photoExporter: PhotoExportActor
    @ObservedObject public var speechRecognizer: SpeechCommandRecognizer
    @ObservedObject public var persistenceStore: LuminaPersistenceStore
    public let burstFrames: [CapturedPhoto]
    public let onOpenBurstPicker: (() -> Void)?
    public let onReplacePhoto: ((DarkroomSessionInput) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var activeRecipe: ColorRecipe
    @State private var selectedPresetID: UUID?
    @State private var selectedPresetBaseRecipe: ColorRecipe?
    @State private var filterStrength: Double = 1.0
    @State private var preFilterStrengthSnapshot: ColorRecipe?
    @State private var recipeHistory: [ColorRecipe] = []
    @State private var redoHistory: [ColorRecipe] = []
    @State private var preSliderRecipeSnapshot: ColorRecipe?
    @State private var chatHistory: [ChatTurnDTO]
    @State private var activeAssetLocalID: String?

    // Materialized <=1800px working CIImage eliminating 48MP re-demosaic & OOM
    @State private var workingBaseCIImage: CIImage?
    @State private var originalPreviewImage: UIImage?
    @State private var gradedPreviewImage: UIImage?
    @State private var presetThumbnails: [UUID: UIImage] = [:]
    @State private var resolvedMasks: SemanticMasks?

    @GestureState private var isComparingOriginal: Bool = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero

    @State private var selectedTab: BottomTab = .filters
    @State private var promptInput: String = ""
    @State private var isGeneratingAI: Bool = false
    @State private var isRenderingPreview: Bool = false
    @State private var isExporting: Bool = false
    @State private var showVoiceOverlay: Bool = false
    @State private var showSavePresetAlert: Bool = false
    @State private var showPhotosPicker: Bool = false
    @State private var showSettingsSheet: Bool = false
    @State private var showMissingKeyPrompt: Bool = false
    @State private var showPhotosPermissionAlert: Bool = false
    @State private var showMicPermissionAlert: Bool = false
    @State private var pickedPhotoItem: PhotosPickerItem?
    @State private var presetNameDraft: String = ""
    @State private var pinNewPresetToViewfinder: Bool = true
    @State private var statusToast: String?
    @State private var errorBanner: String?

    @State private var renderTask: Task<Void, Never>?
    @State private var thumbnailTask: Task<Void, Never>?
    private let visionMaskEngine = VisionMaskEngine()

    public init(
        input: DarkroomSessionInput,
        settings: AppSettings,
        updateChecker: AppUpdateChecker = AppUpdateChecker(),
        capabilities: CameraCapabilityProfile = .iPhone16Main,
        deepSeekClient: DeepSeekClient,
        photoExporter: PhotoExportActor = .shared,
        speechRecognizer: SpeechCommandRecognizer,
        persistenceStore: LuminaPersistenceStore,
        burstFrames: [CapturedPhoto] = [],
        onOpenBurstPicker: (() -> Void)? = nil,
        onReplacePhoto: ((DarkroomSessionInput) -> Void)? = nil
    ) {
        self.input = input
        self.settings = settings
        self.updateChecker = updateChecker
        self.capabilities = capabilities
        self.deepSeekClient = deepSeekClient
        self.photoExporter = photoExporter
        self.speechRecognizer = speechRecognizer
        self.persistenceStore = persistenceStore
        self.burstFrames = burstFrames
        self.onOpenBurstPicker = onOpenBurstPicker
        self.onReplacePhoto = onReplacePhoto
        _activeRecipe = State(initialValue: input.initialRecipe)
        _chatHistory = State(initialValue: input.initialChatHistory)
        _activeAssetLocalID = State(initialValue: input.phAssetLocalID)
        _resolvedMasks = State(initialValue: input.semanticMasks)
    }

    public var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let isLandscape = proxy.size.width > proxy.size.height
                let isKeyboardCompactPortrait = !isLandscape && proxy.size.height < 460
                let portraitPanelHeight = isKeyboardCompactPortrait
                    ? max(190, proxy.size.height * 0.62)
                    : min(290, max(230, proxy.size.height * 0.39))

                let layout = isLandscape
                    ? AnyLayout(HStackLayout(spacing: 0))
                    : AnyLayout(VStackLayout(spacing: 0))

                layout {
                    // Persistent Preview Pane (same SwiftUI identity across Portrait <-> Landscape)
                    VStack(spacing: 0) {
                        if let exifLine = formattedExifCaption, !isKeyboardCompactPortrait {
                            exifCaptionBar(exifLine)
                        }
                        previewCanvas
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(
                        width: isLandscape ? max(240, proxy.size.width * 0.54) : nil,
                        height: isLandscape ? proxy.size.height : max(110, proxy.size.height - portraitPanelHeight - 1)
                    )

                    Rectangle()
                        .fill(Color.white.opacity(0.12))
                        .frame(
                            width: isLandscape ? 0.8 : nil,
                            height: isLandscape ? nil : 0.8
                        )

                    // Persistent Controls Pane (keeps ManualSlidersSheet state intact across rotation!)
                    VStack(spacing: 0) {
                        tabSelectorBar
                        activeTabPanel
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(
                        width: isLandscape ? max(240, proxy.size.width - max(240, proxy.size.width * 0.54) - 1) : nil,
                        height: isLandscape ? proxy.size.height : portraitPanelHeight
                    )
                    .background(Color(white: 0.08))
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("修图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Clean 393pt-safe top bar: `关闭 | 修图 | 保存 ···` (Undo/Redo float subtly on canvas; 换一张 in `···`)
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        dismiss()
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        Task { await exportNonDestructive() }
                    } label: {
                        if isExporting {
                            ProgressView()
                                .tint(Color("AccentColor"))
                        } else {
                            Text("保存")
                                .fontWeight(activeRecipe.isIdentity ? .semibold : .bold)
                                .foregroundStyle(activeRecipe.isIdentity ? .white.opacity(0.90) : Color("AccentColor"))
                        }
                    }
                    .disabled(isExporting)

                    Menu {
                        if onReplacePhoto != nil {
                            Button {
                                showPhotosPicker = true
                            } label: {
                                Label("换一张照片", systemImage: "photo.on.rectangle")
                            }
                            Divider()
                        }

                        Button {
                            Task { await exportAsNewCopy(format: .heic) }
                        } label: {
                            Label("另存为新照片", systemImage: "photo.badge.plus")
                        }

                        Button {
                            Task { await exportAsNewCopy(format: .jpeg) }
                        } label: {
                            Label("导出通用 JPEG", systemImage: "doc.richtext")
                        }

                        Divider()

                        Button {
                            let defaultName = (activeRecipe.styleName.isEmpty || activeRecipe.styleName == "Original" || activeRecipe.styleName == "原图")
                                ? "我的滤镜"
                                : activeRecipe.styleName
                            presetNameDraft = defaultName
                            showSavePresetAlert = true
                        } label: {
                            Label("存为我的滤镜", systemImage: "camera.filters")
                        }

                        if !burstFrames.isEmpty, let onOpenBurstPicker {
                            Divider()
                            Button {
                                onOpenBurstPicker()
                            } label: {
                                Label("返回连拍挑片 (\(burstFrames.count)张)", systemImage: "square.stack.3d.down.right")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(.white.opacity(0.88))
                    }
                    .disabled(isExporting)
                }
            }
            .photosPicker(
                isPresented: $showPhotosPicker,
                selection: $pickedPhotoItem,
                matching: .images,
                photoLibrary: .shared()
            )
            .onChange(of: pickedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task { await replacePhotoFromPicker(newItem) }
            }
            .sheet(isPresented: $showSettingsSheet) {
                SettingsView(
                    settings: settings,
                    updateChecker: updateChecker,
                    capabilities: capabilities,
                    deepSeekClient: deepSeekClient
                )
            }
            .alert("存为我的滤镜", isPresented: $showSavePresetAlert) {
                TextField("给滤镜起个名字", text: $presetNameDraft)
                Button("取消", role: .cancel) {}
                Button("保存并固定常用") {
                    pinNewPresetToViewfinder = true
                    saveCurrentRecipeAsPreset()
                }
                Button("仅存入全部滤镜") {
                    pinNewPresetToViewfinder = false
                    saveCurrentRecipeAsPreset()
                }
            } message: {
                Text("保存后可在拍照界面一键实时套用同款效果。")
            }
            .alert("需要相册保存权限", isPresented: $showPhotosPermissionAlert) {
                Button("去系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("请在系统「设置 → Lumina → 照片」中允许读写相册，再点保存。")
            }
            .alert("需要麦克风与语音权限", isPresented: $showMicPermissionAlert) {
                Button("去系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("请在系统「设置 → Lumina」中开启麦克风和语音识别权限。")
            }
            .task(id: input.id) {
                async let attachTask: Void = attachPendingAssetLocalIDIfNeeded()
                await loadInitialImagesAndMasks()
                _ = await attachTask
            }
            .onChange(of: activeRecipe) { _, _ in
                if scenePhase == .active {
                    schedulePreviewRender()
                }
            }
            // P0-B fix: NEVER submit Metal GPU work while backgrounded!
            .onChange(of: scenePhase) { _, phase in
                if phase != .active {
                    renderTask?.cancel()
                    renderTask = nil
                    thumbnailTask?.cancel()
                    thumbnailTask = nil
                } else {
                    schedulePreviewRender()
                    if let working = workingBaseCIImage, presetThumbnails.count < persistenceStore.presets.count {
                        startRealFilterThumbnailGeneration(from: working)
                    }
                }
            }
            .onChange(of: settings.hasAPIKey) { _, hasKey in
                if hasKey {
                    showMissingKeyPrompt = false
                }
            }
            .onDisappear {
                renderTask?.cancel()
                thumbnailTask?.cancel()
                if speechRecognizer.isListening {
                    speechRecognizer.cancelListening()
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var formattedExifCaption: String? {
        guard let t = input.telemetry else { return nil }
        let apertureStr = abs(t.aperture - 1.48) < 0.02 ? "ƒ/1.48" : String(format: "ƒ/%.1f", t.aperture)
        let formatBadge = input.isProRAW ? " · ProRAW" : (input.isRAW ? " · RAW" : "")
        return "\(t.equivalentFocalLengthMM)mm · \(apertureStr) · \(t.formattedShutterSpeed) · ISO \(Int(t.iso.rounded()))\(formatBadge)"
    }

    private func exifCaptionBar(_ exifLine: String) -> some View {
        Text(exifLine)
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(.white.opacity(0.60))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 12)
            .padding(.top, 5)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity)
            .background(Color.black)
    }

    @ViewBuilder
    private var activeTabPanel: some View {
        switch selectedTab {
        case .filters:
            filtersTabPanel
        case .aiEdit:
            aiDarkroomPanel
        case .adjust:
            ManualSlidersSheet(
                recipe: $activeRecipe,
                hasSemanticMasks: !(resolvedMasks?.isEmpty ?? true),
                defaultExpandedPro: settings.isProMode,
                onEditingBegan: {
                    if preSliderRecipeSnapshot == nil {
                        preSliderRecipeSnapshot = activeRecipe
                    }
                },
                onCommitChange: {
                    if let snapshot = preSliderRecipeSnapshot, snapshot != activeRecipe {
                        recipeHistory.append(snapshot)
                        redoHistory.removeAll()
                    }
                    preSliderRecipeSnapshot = nil
                    selectedPresetID = nil
                    selectedPresetBaseRecipe = nil
                    persistProjectSnapshot()
                }
            )
        }
    }

    // MARK: - Preview Canvas (Clamped Pinch/Pan + Canvas Undo/Redo + @GestureState Compare)

    private var previewCanvas: some View {
        GeometryReader { canvasGeo in
            ZStack {
                Color.black

                let displayImage = isComparingOriginal ? originalPreviewImage : (gradedPreviewImage ?? originalPreviewImage)
                if let displayImage {
                    Image(uiImage: displayImage)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(zoomScale)
                        .offset(panOffset)
                        .gesture(magnificationGesture(canvasSize: canvasGeo.size))
                        .simultaneousGesture(
                            panGesture(canvasSize: canvasGeo.size),
                            including: zoomScale > 1.02 ? .all : .subviews
                        )
                        .onTapGesture(count: 2) {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                if zoomScale > 1.05 {
                                    zoomScale = 1.0
                                    lastZoomScale = 1.0
                                    panOffset = .zero
                                    lastPanOffset = .zero
                                } else {
                                    zoomScale = 2.4
                                    lastZoomScale = 2.4
                                }
                            }
                        }
                } else {
                    ProgressView("加载照片中…")
                        .tint(.white)
                }

                // Canvas overlays
                VStack {
                    HStack(spacing: 8) {
                        if isComparingOriginal {
                            Text("原图")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .background(Color("AccentColor"), in: Capsule())
                        } else if !recipeHistory.isEmpty || !redoHistory.isEmpty {
                            HStack(spacing: 2) {
                                Button {
                                    undoRecipe()
                                } label: {
                                    Image(systemName: "arrow.uturn.backward")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(recipeHistory.isEmpty ? .white.opacity(0.32) : .white)
                                        .frame(width: 40, height: 36)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(recipeHistory.isEmpty)
                                .accessibilityLabel("撤销")

                                Rectangle()
                                    .fill(.white.opacity(0.18))
                                    .frame(width: 0.8, height: 14)

                                Button {
                                    redoRecipe()
                                } label: {
                                    Image(systemName: "arrow.uturn.forward")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(redoHistory.isEmpty ? .white.opacity(0.32) : .white)
                                        .frame(width: 40, height: 36)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(redoHistory.isEmpty)
                                .accessibilityLabel("重做")
                            }
                            .background(.black.opacity(0.62), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.7))
                        }

                        Spacer()

                        if isRenderingPreview || isGeneratingAI {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .scaleEffect(0.75)
                                    .tint(.white)
                                Text(isGeneratingAI ? "AI 修图中…" : "更新中…")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.white)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.68), in: Capsule())
                        }
                    }
                    .padding(10)

                    Spacer()

                    if showVoiceOverlay {
                        VoiceCommandBar(
                            recognizer: speechRecognizer,
                            placeholder: "说出修图想法，比如：亮一点、更有氛围感",
                            isPushToTalk: false,
                            onCancel: {
                                showVoiceOverlay = false
                            },
                            onSubmit: { spoken in
                                showVoiceOverlay = false
                                Task { await submitNaturalLanguageInstruction(spoken) }
                            }
                        )
                        .frame(maxWidth: 420)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    if showMissingKeyPrompt && !settings.hasAPIKey {
                        HStack(spacing: 8) {
                            Image(systemName: "sparkles")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color("AccentColor"))
                            Text("配置 AI 密钥后可使用自然语言修图")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Button("去设置") {
                                showMissingKeyPrompt = false
                                showSettingsSheet = true
                            }
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color("AccentColor"), in: Capsule())
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.black.opacity(0.82), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color("AccentColor").opacity(0.55), lineWidth: 0.8))
                        .padding(.bottom, 8)
                    }

                    if let statusToast {
                        Text(statusToast)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 6)
                            .background(Color(red: 0.28, green: 0.90, blue: 0.56), in: Capsule())
                            .padding(.bottom, 8)
                    }

                    if let errorBanner {
                        HStack(spacing: 6) {
                            Text(errorBanner)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                            Button {
                                self.errorBanner = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.85))
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("关闭错误提示")
                        }
                        .padding(.leading, 12)
                        .padding(.trailing, 4)
                        .padding(.vertical, 4)
                        .background(Color.red.opacity(0.86), in: Capsule())
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                    }

                    // Bottom-right dedicated @GestureState hold-to-compare button (44×44pt HIG target, unfreezable!)
                    if !showVoiceOverlay && !activeRecipe.isIdentity {
                        HStack {
                            Spacer()
                            HStack(spacing: 5) {
                                Image(systemName: "rectangle.lefthalf.inset.filled.arrow.left")
                                    .font(.caption2.weight(.semibold))
                                Text("按住对比")
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(isComparingOriginal ? .black : .white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                isComparingOriginal ? Color("AccentColor") : Color.black.opacity(0.70),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(.white.opacity(0.26), lineWidth: 0.7)
                            )
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .updating($isComparingOriginal) { _, state, _ in
                                        state = true
                                    }
                            )
                            .padding(.trailing, 10)
                            .padding(.bottom, 4)
                        }
                    }
                }
            }
        }
        .clipped()
    }

    private func clampPanOffset(_ proposed: CGSize, scale: CGFloat, canvasSize: CGSize) -> CGSize {
        guard scale > 1.02 else { return .zero }
        let maxX = max(0, (scale - 1.0) * canvasSize.width * 0.5)
        let maxY = max(0, (scale - 1.0) * canvasSize.height * 0.5)
        return CGSize(
            width: min(max(proposed.width, -maxX), maxX),
            height: min(max(proposed.height, -maxY), maxY)
        )
    }

    private func magnificationGesture(canvasSize: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let next = min(max(lastZoomScale * value.magnification, 1.0), 5.0)
                zoomScale = next
                panOffset = clampPanOffset(panOffset, scale: next, canvasSize: canvasSize)
            }
            .onEnded { _ in
                lastZoomScale = zoomScale
                if zoomScale <= 1.02 {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        zoomScale = 1.0
                        lastZoomScale = 1.0
                        panOffset = .zero
                        lastPanOffset = .zero
                    }
                } else {
                    let clamped = clampPanOffset(panOffset, scale: zoomScale, canvasSize: canvasSize)
                    panOffset = clamped
                    lastPanOffset = clamped
                }
            }
    }

    private func panGesture(canvasSize: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                guard zoomScale > 1.02 else { return }
                let proposed = CGSize(
                    width: lastPanOffset.width + value.translation.width,
                    height: lastPanOffset.height + value.translation.height
                )
                panOffset = clampPanOffset(proposed, scale: zoomScale, canvasSize: canvasSize)
            }
            .onEnded { _ in
                lastPanOffset = panOffset
            }
    }

    // MARK: - 3-Tab Selector

    private var tabSelectorBar: some View {
        HStack {
            Picker("修图模式", selection: $selectedTab) {
                ForEach(BottomTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(white: 0.08))
    }

    // MARK: - Tab 1: 滤镜 (Default — 1-Tap Looks + Intensity + AI One-Tap Enhance)

    private var filtersTabPanel: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 12) {
                // Top bar: AI 1-Tap Auto Enhance + Reset
                HStack(spacing: 10) {
                    Button {
                        Task {
                            await submitNaturalLanguageInstruction("智能分析这张照片的光线和主题，自动美化成高级自然的质感，画面更通透好看")
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                                .font(.caption.weight(.bold))
                            Text("AI 一键美化")
                                .font(.subheadline.weight(.bold))
                        }
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color("AccentColor"), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(isGeneratingAI)

                    if !activeRecipe.isIdentity {
                        Button {
                            recipeHistory.append(activeRecipe)
                            redoHistory.removeAll()
                            activeRecipe = .identity
                            selectedPresetID = UserPresetDTO.originalPresetID
                            selectedPresetBaseRecipe = nil
                            filterStrength = 1.0
                            persistProjectSnapshot()
                        } label: {
                            Text("还原原图")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.88))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .frame(minHeight: 40)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)

                // Filter intensity slider with Undo snapshot recording on drag begin/end
                if let base = selectedPresetBaseRecipe, !base.isIdentity {
                    HStack(spacing: 10) {
                        Text("滤镜浓淡")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.75))
                        Slider(value: $filterStrength, in: 0.0...1.0) { editing in
                            if editing {
                                if preFilterStrengthSnapshot == nil {
                                    preFilterStrengthSnapshot = activeRecipe
                                }
                            } else {
                                if let snapshot = preFilterStrengthSnapshot, snapshot != activeRecipe {
                                    recipeHistory.append(snapshot)
                                    redoHistory.removeAll()
                                }
                                preFilterStrengthSnapshot = nil
                                persistProjectSnapshot()
                            }
                        }
                        .tint(Color("AccentColor"))
                        .onChange(of: filterStrength) { _, newValue in
                            activeRecipe = base.interpolated(strength: newValue)
                        }
                        Text("\(Int((filterStrength * 100).rounded()))%")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(Color("AccentColor"))
                            .frame(width: 38, alignment: .trailing)
                    }
                    .padding(.horizontal, 14)
                }

                // Swipeable real-photo filter thumbnails (swatch shown only while rendering <120ms)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(persistenceStore.presets) { preset in
                            let isSelected = selectedPresetID == preset.id
                                || (selectedPresetID == nil && preset.recipe.isIdentity && activeRecipe.isIdentity)

                            Button {
                                applyDarkroomPreset(preset)
                            } label: {
                                VStack(spacing: 6) {
                                    ZStack {
                                        if let thumb = presetThumbnails[preset.id] {
                                            Image(uiImage: thumb)
                                                .resizable()
                                                .scaledToFill()
                                        } else {
                                            PresetColorSignatureSwatch(recipe: preset.recipe)
                                            if preset.recipe.isIdentity {
                                                Image(systemName: "circle.slash")
                                                    .font(.callout.weight(.semibold))
                                                    .foregroundStyle(.white.opacity(0.8))
                                            }
                                        }
                                    }
                                    .frame(width: 64, height: 64)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .strokeBorder(isSelected ? Color("AccentColor") : .white.opacity(0.18), lineWidth: isSelected ? 2.4 : 0.8)
                                    )

                                    Text(preset.name)
                                        .font(.caption2.weight(isSelected ? .bold : .medium))
                                        .foregroundStyle(isSelected ? Color("AccentColor") : .white.opacity(0.88))
                                        .lineLimit(1)
                                }
                                .frame(width: 68)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                }
            }
            .padding(.bottom, 10)
        }
        .background(Color(white: 0.08))
    }

    // MARK: - Tab 2: AI 修图 (Plain-Chinese Conversational Refinement)

    private var aiDarkroomPanel: some View {
        VStack(spacing: 0) {
            // 3 plain-Chinese quick edit capsules
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(contextAwareCapsules, id: \.title) { capsule in
                        Button {
                            Task { await submitNaturalLanguageInstruction(capsule.prompt) }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: capsule.icon)
                                    .font(.caption2)
                                Text(capsule.title)
                                    .font(.caption.weight(.medium))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(Color.white.opacity(0.10), in: Capsule())
                            .overlay(
                                Capsule().strokeBorder(Color("AccentColor").opacity(0.38), lineWidth: 0.7)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isGeneratingAI)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if chatHistory.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("说句话就能修图")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.9))
                                Text("点一下上方快捷效果，或直接打字/语音说「亮一点、更有氛围感、裁成 16:9」。")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
                        } else {
                            ForEach(chatHistory) { turn in
                                chatBubble(turn)
                                    .id(turn.id)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                }
                .onChange(of: chatHistory.count) { _, _ in
                    if let lastID = chatHistory.last?.id {
                        withAnimation {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
            }

            HStack(spacing: 6) {
                Button {
                    toggleVoiceRefinement()
                } label: {
                    Image(systemName: speechRecognizer.isListening ? "waveform.circle.fill" : "mic.circle.fill")
                        .font(.title2)
                        .foregroundStyle(speechRecognizer.isListening ? Color("AccentColor") : .white.opacity(0.85))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isGeneratingAI)
                .accessibilityLabel("语音修图")

                TextField("比如：再亮一点、温柔日落感", text: $promptInput)
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.white.opacity(0.10), in: Capsule())
                    .submitLabel(.send)
                    .onSubmit {
                        let text = promptInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { return }
                        promptInput = ""
                        Task { await submitNaturalLanguageInstruction(text) }
                    }

                Button {
                    let text = promptInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }
                    promptInput = ""
                    Task { await submitNaturalLanguageInstruction(text) }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                        .foregroundStyle(promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .gray : Color("AccentColor"))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isGeneratingAI || promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("发送修图指令")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(white: 0.06))
        }
        .background(Color(white: 0.08))
    }

    private func chatBubble(_ turn: ChatTurnDTO) -> some View {
        let isUser = turn.role == .user
        return HStack {
            if isUser { Spacer(minLength: 36) }
            VStack(alignment: .leading, spacing: 3) {
                Text(turn.text)
                    .font(.caption)
                    .foregroundStyle(isUser ? .black : .white)
                if let recipe = turn.resultingRecipe, !recipe.styleName.isEmpty {
                    Text("已套用：\(recipe.styleName)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color("AccentColor"))
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(
                isUser ? Color("AccentColor") : Color.white.opacity(0.10),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            if !isUser { Spacer(minLength: 36) }
        }
    }

    // MARK: - Context-Aware Plain-Chinese Quick Capsules

    private struct QuickCapsule {
        let title: String
        let icon: String
        let prompt: String
    }

    private var contextAwareCapsules: [QuickCapsule] {
        var capsules: [QuickCapsule] = []
        if let telemetry = input.telemetry {
            if telemetry.highlightClipPct >= 4.0 {
                capsules.append(QuickCapsule(
                    title: "画面更通透",
                    icon: "sun.min",
                    prompt: "把刺眼亮部调柔和一点，暗部自然提亮，整体通透耐看"
                ))
            } else if telemetry.meanLuma < 0.30 {
                capsules.append(QuickCapsule(
                    title: "夜景电影感",
                    icon: "moon.stars",
                    prompt: "做成高级夜景电影色调，灯光带微柔和光晕，画面干净有层次"
                ))
            } else if telemetry.kelvin >= 5900 {
                capsules.append(QuickCapsule(
                    title: "温柔日落感",
                    icon: "sunset",
                    prompt: "做成温柔暖金日落胶片氛围，光影柔和温暖"
                ))
            }
        }

        if !(resolvedMasks?.isEmpty ?? true) {
            capsules.append(QuickCapsule(
                title: "人像更立体",
                icon: "person.crop.rectangle",
                prompt: "让人物肤色更清透自然，背景微微虚化并压暗一点突出人物"
            ))
        }

        let fallbacks: [QuickCapsule] = [
            QuickCapsule(
                title: "复古胶片感",
                icon: "film",
                prompt: "调成耐看的复古日系胶片感，柔和颗粒，色彩自然不夸张"
            ),
            QuickCapsule(
                title: "电影宽屏裁剪",
                icon: "aspectratio",
                prompt: "帮我拉直画面并裁成 16:9 电影宽屏比例，色彩自然通透"
            ),
            QuickCapsule(
                title: "高级黑白",
                icon: "circle.lefthalf.filled",
                prompt: "调成高级黑白纪实风格，光影立体有胶片质感"
            )
        ]

        for item in fallbacks where capsules.count < 3 {
            if !capsules.contains(where: { $0.title == item.title }) {
                capsules.append(item)
            }
        }
        return Array(capsules.prefix(3))
    }

    // MARK: - Materialized Working Preview, Thumbnails, AI & Export Pipelines

    private func applyDarkroomPreset(_ preset: UserPresetDTO) {
        recipeHistory.append(activeRecipe)
        redoHistory.removeAll()
        selectedPresetID = preset.id
        selectedPresetBaseRecipe = preset.recipe
        filterStrength = 1.0
        activeRecipe = preset.recipe
        persistProjectSnapshot()
    }

    private func loadInitialImagesAndMasks() async {
        guard scenePhase == .active else { return }

        // 1. Materialize ONE upright Display P3 <=1800px working CGImage (eliminates lazy 48MP RAW re-demosaic!)
        do {
            let working = try await photoExporter.prepareWorkingPreviewImage(
                imageData: input.imageData,
                isRAW: input.isRAW,
                maxDisplayDimension: 1800.0
            )
            let origCG = try await photoExporter.renderWorkingPreview(
                baseImage: working,
                recipe: .identity,
                masks: nil,
                depthData: nil,
                virtualApertureBlurRadius: 0.0
            )
            let materialized = CIImage(cgImage: origCG)
            workingBaseCIImage = materialized
            originalPreviewImage = UIImage(cgImage: origCG)
            startRealFilterThumbnailGeneration(from: materialized)
        } catch {
            // Preserve EXIF orientation cleanly on fallback decode!
            if let orientedCI = CIImage(data: input.imageData, options: [.applyOrientationProperty: true]) {
                workingBaseCIImage = orientedCI
                if let fallbackCG = try? await photoExporter.renderWorkingPreview(
                    baseImage: orientedCI,
                    recipe: .identity,
                    masks: nil,
                    depthData: nil,
                    virtualApertureBlurRadius: 0.0
                ) {
                    let materialized = CIImage(cgImage: fallbackCG)
                    workingBaseCIImage = materialized
                    originalPreviewImage = UIImage(cgImage: fallbackCG)
                    startRealFilterThumbnailGeneration(from: materialized)
                }
            } else if let fallback = UIImage(data: input.imageData) {
                originalPreviewImage = fallback
            }
        }

        // 2. Offline Vision mask extraction on the materialized upright <=1800px working CIImage
        if resolvedMasks == nil || resolvedMasks?.isEmpty == true {
            if let ci = workingBaseCIImage {
                let extracted = await visionMaskEngine.extractMasksAsync(from: ci)
                if !extracted.isEmpty {
                    resolvedMasks = extracted
                }
            }
        }

        // 3. Initial graded preview
        schedulePreviewRender()
    }

    /// Generates actual 160px miniature previews of the current photo through every preset serially
    /// from ONE rasterized 160px CGImage (<120ms total, foreground-only, zero GPU contention).
    private func startRealFilterThumbnailGeneration(from baseCIImage: CIImage) {
        thumbnailTask?.cancel()
        presetThumbnails = [:]
        let presetsSnapshot = persistenceStore.presets
        let exporter = photoExporter

        thumbnailTask = Task { @MainActor in
            guard scenePhase == .active else { return }
            let extent = baseCIImage.extent
            let longest = max(extent.width, extent.height, 1.0)
            let scale = min(160.0 / longest, 1.0)
            var scaled = (scale < 1.0)
                ? baseCIImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                : baseCIImage
            if scaled.extent.origin != .zero {
                scaled = scaled.transformed(
                    by: CGAffineTransform(translationX: -scaled.extent.origin.x, y: -scaled.extent.origin.y)
                )
            }

            // Rasterize tiny 160px base once so preset renders never touch 1800px pixels
            let tinyBase: CIImage
            if let tinyCG = try? await exporter.renderWorkingPreview(
                baseImage: scaled,
                recipe: .identity,
                masks: nil,
                depthData: nil,
                virtualApertureBlurRadius: 0.0
            ) {
                tinyBase = CIImage(cgImage: tinyCG)
            } else {
                tinyBase = scaled
            }

            for preset in presetsSnapshot {
                guard !Task.isCancelled, scenePhase == .active else { return }
                let previewRecipe = preset.recipe.ignoringGeometry()
                if let cg = try? await exporter.renderWorkingPreview(
                    baseImage: tinyBase,
                    recipe: previewRecipe,
                    masks: nil,
                    depthData: nil,
                    virtualApertureBlurRadius: 0.0
                ) {
                    guard !Task.isCancelled, scenePhase == .active else { return }
                    presetThumbnails[preset.id] = UIImage(cgImage: cg)
                }
            }
        }
    }

    private func schedulePreviewRender() {
        renderTask?.cancel()
        guard scenePhase == .active else { return }

        let currentRecipe = activeRecipe.clamped()
        let masks = resolvedMasks
        let baseCI = workingBaseCIImage
        let imageData = input.imageData
        let isRAW = input.isRAW
        let depthData = input.depthDataImage
        let blur = input.virtualApertureBlurRadius
        let exporter = photoExporter

        renderTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 35_000_000)
            guard !Task.isCancelled, scenePhase == .active else { return }

            isRenderingPreview = true
            defer { isRenderingPreview = false }

            do {
                let cg: CGImage
                if let baseCI {
                    cg = try await exporter.renderWorkingPreview(
                        baseImage: baseCI,
                        recipe: currentRecipe,
                        masks: masks,
                        depthData: depthData,
                        virtualApertureBlurRadius: blur
                    )
                } else {
                    cg = try await exporter.renderPreviewCGImage(
                        imageData: imageData,
                        isRAW: isRAW,
                        recipe: currentRecipe,
                        masks: masks,
                        depthData: depthData,
                        virtualApertureBlurRadius: blur,
                        maxDisplayDimension: 1800.0
                    )
                }
                guard !Task.isCancelled, scenePhase == .active else { return }
                self.gradedPreviewImage = UIImage(cgImage: cg)
            } catch {
                guard !Task.isCancelled else { return }
                self.errorBanner = error.localizedDescription
            }
        }
    }

    private func submitNaturalLanguageInstruction(_ instruction: String) async {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if !settings.hasAPIKey {
            withAnimation(.snappy) {
                showMissingKeyPrompt = true
            }
            return
        }

        isGeneratingAI = true
        errorBanner = nil
        showMissingKeyPrompt = false
        defer { isGeneratingAI = false }

        await settings.syncClient(deepSeekClient)

        let priorHistory = chatHistory
        let hasCompletedInitialGrading = priorHistory.contains {
            $0.role == .assistant && $0.resultingRecipe != nil
        }
        let userTurn = ChatTurnDTO(role: .user, text: trimmed)
        chatHistory.append(userTurn)

        do {
            let newRecipe: ColorRecipe
            if !hasCompletedInitialGrading {
                // Encode fast AI JPEG directly from materialized workingBaseCIImage (avoids re-decoding 75MB ProRAW!)
                let uploadBytes: Data
                if let baseCI = workingBaseCIImage,
                   let encoded = try? await photoExporter.makeAIUploadJPEG(from: baseCI, preset: .darkroom) {
                    uploadBytes = encoded.jpegData
                } else {
                    uploadBytes = input.imageData
                }

                newRecipe = try await deepSeekClient.generateColorRecipe(
                    imageData: uploadBytes,
                    telemetry: input.telemetry,
                    userIntent: trimmed,
                    enableThinking: settings.enableDarkroomThinking
                )
            } else {
                newRecipe = try await deepSeekClient.refineColorRecipe(
                    currentRecipe: activeRecipe,
                    conversationHistory: priorHistory,
                    userIntent: trimmed,
                    enableThinking: settings.enableDarkroomThinking
                )
            }

            recipeHistory.append(activeRecipe)
            redoHistory.removeAll()
            selectedPresetID = nil
            selectedPresetBaseRecipe = nil
            activeRecipe = newRecipe.clamped()

            let replyText = newRecipe.explanation.isEmpty
                ? "已调整为「\(newRecipe.styleName)」。"
                : newRecipe.explanation
            chatHistory.append(
                ChatTurnDTO(
                    role: .assistant,
                    text: replyText,
                    resultingRecipe: activeRecipe
                )
            )
            persistProjectSnapshot()
        } catch {
            chatHistory.removeAll { $0.id == userTurn.id }
            errorBanner = error.localizedDescription
        }
    }

    private func toggleVoiceRefinement() {
        if speechRecognizer.isListening {
            Task {
                let spoken = await speechRecognizer.stopListening()
                showVoiceOverlay = false
                if !spoken.isEmpty {
                    await submitNaturalLanguageInstruction(spoken)
                }
            }
        } else {
            showVoiceOverlay = true
            Task {
                do {
                    try await speechRecognizer.startListening()
                } catch let speechError as SpeechRecognizerError {
                    showVoiceOverlay = false
                    if case .unauthorized = speechError {
                        showMicPermissionAlert = true
                    } else {
                        errorBanner = speechError.localizedDescription
                    }
                } catch {
                    showVoiceOverlay = false
                    errorBanner = error.localizedDescription
                }
            }
        }
    }

    private func undoRecipe() {
        guard let previous = recipeHistory.popLast() else { return }
        redoHistory.append(activeRecipe)
        selectedPresetID = nil
        selectedPresetBaseRecipe = nil
        activeRecipe = previous
        persistProjectSnapshot()
    }

    private func redoRecipe() {
        guard let next = redoHistory.popLast() else { return }
        recipeHistory.append(activeRecipe)
        selectedPresetID = nil
        selectedPresetBaseRecipe = nil
        activeRecipe = next
        persistProjectSnapshot()
    }

    private func attachPendingAssetLocalIDIfNeeded() async {
        guard (activeAssetLocalID == nil || activeAssetLocalID?.isEmpty == true),
              let saveTask = input.pendingAssetSaveTask else {
            return
        }
        if let resolvedID = await saveTask.value, !resolvedID.isEmpty {
            activeAssetLocalID = resolvedID
        }
    }

    private func exportNonDestructive() async {
        // Ensure any in-flight shutter save finishes before deciding whether to save a new original
        if (activeAssetLocalID == nil || activeAssetLocalID?.isEmpty == true),
           let saveTask = input.pendingAssetSaveTask {
            if let resolvedID = await saveTask.value, !resolvedID.isEmpty {
                activeAssetLocalID = resolvedID
            }
        }

        // Short-circuit unmodified originals already persisted in Apple Photos (avoids lossy 48MP re-encode!)
        if activeRecipe.isIdentity, let existingID = activeAssetLocalID, !existingID.isEmpty, recipeHistory.isEmpty {
            showToast("✓ 已保存原图在相册")
            return
        }

        isExporting = true
        errorBanner = nil
        defer { isExporting = false }

        do {
            let localID: String
            if let existingID = activeAssetLocalID, !existingID.isEmpty {
                localID = existingID
            } else {
                localID = try await photoExporter.saveOriginalPhoto(
                    imageData: input.imageData,
                    isRAW: input.isRAW
                )
                activeAssetLocalID = localID
            }

            if !activeRecipe.isIdentity || !recipeHistory.isEmpty {
                _ = try await photoExporter.applyNonDestructiveEdit(
                    toAssetLocalID: localID,
                    sourceImageData: input.imageData,
                    isRAW: input.isRAW,
                    recipe: activeRecipe,
                    masks: resolvedMasks,
                    depthData: input.depthDataImage,
                    virtualApertureBlurRadius: input.virtualApertureBlurRadius
                )
            }
            persistProjectSnapshot()
            showToast("✓ 已保存到相册")
        } catch let exportError as PhotoExportError {
            if case .photoLibraryUnauthorized = exportError {
                showPhotosPermissionAlert = true
            }
            errorBanner = exportError.localizedDescription
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    private func exportAsNewCopy(format: GradingExportFormat) async {
        isExporting = true
        errorBanner = nil
        defer { isExporting = false }

        do {
            _ = try await photoExporter.saveAsNewCopy(
                imageData: input.imageData,
                isRAW: input.isRAW,
                recipe: activeRecipe,
                masks: resolvedMasks,
                depthData: input.depthDataImage,
                virtualApertureBlurRadius: input.virtualApertureBlurRadius,
                format: format
            )
            showToast("✓ 已另存为新照片")
        } catch let exportError as PhotoExportError {
            if case .photoLibraryUnauthorized = exportError {
                showPhotosPermissionAlert = true
            }
            errorBanner = exportError.localizedDescription
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    private func saveCurrentRecipeAsPreset() {
        let name = presetNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = name.isEmpty ? "我的滤镜" : name
        let thumbData = gradedPreviewImage?.jpegData(compressionQuality: 0.65)
        var savedRecipe = activeRecipe.clamped()
        savedRecipe.styleName = resolvedName

        let dto = UserPresetDTO(
            name: resolvedName,
            recipe: savedRecipe,
            thumbnailData: thumbData,
            isPinnedToViewfinder: pinNewPresetToViewfinder
        )
        persistenceStore.savePreset(dto)
        showToast(pinNewPresetToViewfinder ? "✓ 已存为常用滤镜" : "✓ 已存入全部滤镜")
    }

    private func replacePhotoFromPicker(_ item: PhotosPickerItem) async {
        defer { pickedPhotoItem = nil }
        guard let onReplacePhoto else { return }

        if let localID = item.itemIdentifier, !localID.isEmpty {
            do {
                let loaded = try await photoExporter.loadAssetForDarkroom(localIdentifier: localID)
                let existing = persistenceStore.fetchProject(phAssetLocalID: localID)
                onReplacePhoto(DarkroomSessionInput.fromLoadedAsset(loaded, existingProject: existing))
                return
            } catch {
                // Fall back to transferable image bytes
            }
        }

        if let data = try? await item.loadTransferable(type: Data.self), !data.isEmpty {
            let detectedRAW = Self.detectIsRAWData(data)
            onReplacePhoto(DarkroomSessionInput(
                phAssetLocalID: item.itemIdentifier,
                imageData: data,
                isRAW: detectedRAW,
                isProRAW: detectedRAW
            ))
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

    private func persistProjectSnapshot() {
        guard let assetID = activeAssetLocalID, !assetID.isEmpty else { return }
        let existing = persistenceStore.fetchProject(phAssetLocalID: assetID)
        let dto = PhotoProjectDTO(
            id: existing?.id ?? input.id,
            phAssetLocalID: assetID,
            createdAt: existing?.createdAt ?? Date(),
            updatedAt: Date(),
            telemetry: input.telemetry ?? existing?.telemetry,
            currentRecipe: activeRecipe.clamped(),
            recipeHistory: recipeHistory,
            chatHistory: chatHistory
        )
        persistenceStore.saveProject(dto)
    }

    private func showToast(_ message: String) {
        statusToast = message
        Task {
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            if statusToast == message {
                statusToast = nil
            }
        }
    }
}
