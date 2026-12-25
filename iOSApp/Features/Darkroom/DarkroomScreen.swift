@preconcurrency import CoreImage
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
        initialChatHistory: [ChatTurnDTO] = []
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
    }

    public static func fromCapturedPhoto(
        _ photo: CapturedPhoto,
        phAssetLocalID: String? = nil,
        existingProject: PhotoProjectDTO? = nil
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
            initialChatHistory: existingProject?.chatHistory ?? []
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

/// V2 Post-capture Editor ("Look Pro, Operate Like a Fool"):
/// - Quiet Leica EXIF subtitle (`24mm · ƒ/1.6 · 1/250s · ISO 100`).
/// - P0-7 OOM fix: decodes ONE `<=1800px` working `CIImage` via `PhotoExportActor.prepareWorkingPreviewImage`
///   and grades interactively in `< 15ms` via `renderWorkingPreview`.
/// - P1-11 fix: dedicated hold-to-compare `对比` button (zero gesture conflict with pinch/pan) + full
///   Undo/Redo snapshot stack for manual sliders.
/// - 3 foolproof tabs: **`滤镜`** (default: 1-tap looks + intensity + `✨ AI 一键美化`) | **`AI 修图`** | **`微调`**.
/// - Direct **1-tap `保存`** (`✓ 已保存到相册`) + `···` menu + explicit `换一张` Photos picker.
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
    public let deepSeekClient: DeepSeekClient
    public let photoExporter: PhotoExportActor
    @ObservedObject public var speechRecognizer: SpeechCommandRecognizer
    @ObservedObject public var persistenceStore: LuminaPersistenceStore
    public let burstFrames: [CapturedPhoto]
    public let onOpenBurstPicker: (() -> Void)?
    public let onReplacePhoto: ((DarkroomSessionInput) -> Void)?

    @Environment(\.dismiss) private var dismiss

    @State private var activeRecipe: ColorRecipe
    @State private var selectedPresetID: UUID?
    @State private var selectedPresetBaseRecipe: ColorRecipe?
    @State private var filterStrength: Double = 1.0
    @State private var recipeHistory: [ColorRecipe] = []
    @State private var redoHistory: [ColorRecipe] = []
    @State private var preSliderRecipeSnapshot: ColorRecipe?
    @State private var chatHistory: [ChatTurnDTO]
    @State private var activeAssetLocalID: String?

    // Cached <=1800px working CIImage eliminating 48MP OOM during interactive editing (P0-7 fix)
    @State private var workingBaseCIImage: CIImage?
    @State private var originalPreviewImage: UIImage?
    @State private var gradedPreviewImage: UIImage?
    @State private var resolvedMasks: SemanticMasks?

    @State private var isComparingOriginal: Bool = false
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
    @State private var pickedPhotoItem: PhotosPickerItem?
    @State private var presetNameDraft: String = ""
    @State private var pinNewPresetToViewfinder: Bool = true
    @State private var statusToast: String?
    @State private var errorBanner: String?

    @State private var renderTask: Task<Void, Never>?
    private let visionMaskEngine = VisionMaskEngine()

    public init(
        input: DarkroomSessionInput,
        settings: AppSettings,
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
            VStack(spacing: 0) {
                // Quiet Leica-craft EXIF caption strip when telemetry is available
                if let exifLine = formattedExifCaption {
                    Text(exifLine)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity)
                        .background(Color.black)
                }

                previewCanvas
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 280)
                    .layoutPriority(1)

                Divider().overlay(Color.white.opacity(0.12))

                tabSelectorBar

                Group {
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
                .frame(height: 286)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("修图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("关闭") {
                        dismiss()
                    }
                    if onReplacePhoto != nil {
                        Button("换一张") {
                            showPhotosPicker = true
                        }
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        undoRecipe()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .disabled(recipeHistory.isEmpty)

                    Button {
                        redoRecipe()
                    } label: {
                        Image(systemName: "arrow.uturn.forward")
                    }
                    .disabled(redoHistory.isEmpty)

                    // Direct 1-tap save to Apple Photos (non-destructive)
                    Button {
                        Task { await exportNonDestructive() }
                    } label: {
                        if isExporting {
                            ProgressView()
                                .tint(Color("AccentColor"))
                        } else {
                            Text("保存")
                                .fontWeight(.bold)
                                .foregroundStyle(Color("AccentColor"))
                        }
                    }
                    .disabled(isExporting)

                    // Secondary actions tucked cleanly in `···` menu
                    Menu {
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
                            .foregroundStyle(.white.opacity(0.85))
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
            .task(id: input.id) {
                await loadInitialImagesAndMasks()
            }
            .onChange(of: activeRecipe) { _, _ in
                schedulePreviewRender()
            }
            .onDisappear {
                renderTask?.cancel()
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

    // MARK: - Preview Canvas (Dedicated Hold-to-Compare Button + Clean Pinch-Zoom & Pan)

    private var previewCanvas: some View {
        ZStack {
            Color.black

            let displayImage = isComparingOriginal ? originalPreviewImage : (gradedPreviewImage ?? originalPreviewImage)
            if let displayImage {
                Image(uiImage: displayImage)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(zoomScale)
                    .offset(panOffset)
                    .gesture(magnificationGesture)
                    .simultaneousGesture(panGesture)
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
                HStack {
                    if isComparingOriginal {
                        Text("原图")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .background(Color("AccentColor"), in: Capsule())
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
                        .background(.black.opacity(0.65), in: Capsule())
                    }
                }
                .padding(12)

                Spacer()

                if showVoiceOverlay {
                    VoiceCommandBar(
                        recognizer: speechRecognizer,
                        placeholder: "说出修图想法，比如：亮一点、更有氛围感",
                        onCancel: {
                            showVoiceOverlay = false
                        },
                        onSubmit: { spoken in
                            showVoiceOverlay = false
                            Task { await submitNaturalLanguageInstruction(spoken) }
                        }
                    )
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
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
                    Text(errorBanner)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.red.opacity(0.85), in: Capsule())
                        .padding(.bottom, 8)
                }

                // Bottom-right dedicated hold-to-compare button (P1-11 fix: zero gesture conflict!)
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
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(
                            isComparingOriginal ? Color("AccentColor") : Color.black.opacity(0.62),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.7)
                        )
                        .contentShape(Capsule())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { _ in
                                    if !isComparingOriginal {
                                        isComparingOriginal = true
                                    }
                                }
                                .onEnded { _ in
                                    isComparingOriginal = false
                                }
                        )
                        .padding(.trailing, 12)
                        .padding(.bottom, 10)
                    }
                }
            }
        }
        .clipped()
    }

    private var magnificationGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let next = min(max(lastZoomScale * value.magnification, 1.0), 5.0)
                zoomScale = next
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
                }
            }
    }

    private var panGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                guard zoomScale > 1.05 else { return }
                panOffset = CGSize(
                    width: lastPanOffset.width + value.translation.width,
                    height: lastPanOffset.height + value.translation.height
                )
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
        VStack(spacing: 12) {
            // Top bar: AI 1-Tap Auto Enhance + Save Look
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
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)

            // Filter intensity slider when a non-identity preset is selected
            if let base = selectedPresetBaseRecipe, !base.isIdentity {
                HStack(spacing: 10) {
                    Text("滤镜浓淡")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.75))
                    Slider(value: $filterStrength, in: 0.0...1.0) { editing in
                        if !editing {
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

            // Swipeable visual filter discs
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
                                    PresetColorSignatureSwatch(recipe: preset.recipe)
                                        .frame(width: 62, height: 62)
                                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    if preset.recipe.isIdentity {
                                        Image(systemName: "circle.slash")
                                            .font(.callout.weight(.semibold))
                                            .foregroundStyle(.white.opacity(0.8))
                                    }
                                }
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .strokeBorder(isSelected ? Color("AccentColor") : .white.opacity(0.16), lineWidth: isSelected ? 2.4 : 0.8)
                                )

                                Text(preset.name)
                                    .font(.caption2.weight(isSelected ? .bold : .medium))
                                    .foregroundStyle(isSelected ? Color("AccentColor") : .white.opacity(0.85))
                                    .lineLimit(1)
                            }
                            .frame(width: 66)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
            }

            Spacer(minLength: 0)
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

            HStack(spacing: 8) {
                Button {
                    toggleVoiceRefinement()
                } label: {
                    Image(systemName: speechRecognizer.isListening ? "waveform.circle.fill" : "mic.circle.fill")
                        .font(.title2)
                        .foregroundStyle(speechRecognizer.isListening ? Color("AccentColor") : .white.opacity(0.85))
                }
                .buttonStyle(.plain)
                .disabled(isGeneratingAI)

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
                }
                .buttonStyle(.plain)
                .disabled(isGeneratingAI || promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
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

    // MARK: - P0-7 Safe Working Preview Rendering, AI & Export Pipelines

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
        // 1. Decode ONE <=1800px working CIImage via PhotoExportActor (P0-7 OOM fix!)
        do {
            let working = try await photoExporter.prepareWorkingPreviewImage(
                imageData: input.imageData,
                isRAW: input.isRAW,
                maxDisplayDimension: 1800.0
            )
            workingBaseCIImage = working

            let origCG = try await photoExporter.renderWorkingPreview(
                baseImage: working,
                recipe: .identity,
                masks: nil,
                depthData: nil,
                virtualApertureBlurRadius: 0.0
            )
            originalPreviewImage = UIImage(cgImage: origCG)
        } catch {
            if let fallback = UIImage(data: input.imageData) {
                originalPreviewImage = fallback
            }
        }

        // 2. Offline Vision mask extraction on the already-demosaiced upright <=1800px working CIImage
        if resolvedMasks == nil || resolvedMasks?.isEmpty == true {
            let maskSource: CIImage? = workingBaseCIImage
                ?? originalPreviewImage?.cgImage.map { CIImage(cgImage: $0) }
            if let ci = maskSource {
                let extracted = await visionMaskEngine.extractMasksAsync(from: ci)
                if !extracted.isEmpty {
                    resolvedMasks = extracted
                }
            }
        }

        // 3. Initial graded preview
        schedulePreviewRender()
    }

    private func schedulePreviewRender() {
        renderTask?.cancel()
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
            guard !Task.isCancelled else { return }

            isRenderingPreview = true
            defer { isRenderingPreview = false }

            do {
                let cg: CGImage
                if let baseCI {
                    // Ultra-fast <15ms render on cached working CIImage (zero 48MP re-demosaic!)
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
                guard !Task.isCancelled else { return }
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

        isGeneratingAI = true
        errorBanner = nil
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
                newRecipe = try await deepSeekClient.generateColorRecipe(
                    imageData: input.imageData,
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
                } catch {
                    // P1-10 fix: always dismiss voice overlay when startup fails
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

    private func exportNonDestructive() async {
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

            _ = try await photoExporter.applyNonDestructiveEdit(
                toAssetLocalID: localID,
                sourceImageData: input.imageData,
                isRAW: input.isRAW,
                recipe: activeRecipe,
                masks: resolvedMasks,
                depthData: input.depthDataImage,
                virtualApertureBlurRadius: input.virtualApertureBlurRadius
            )
            persistProjectSnapshot()
            showToast("✓ 已保存到相册")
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
            onReplacePhoto(DarkroomSessionInput(
                phAssetLocalID: item.itemIdentifier,
                imageData: data,
                isRAW: false
            ))
        }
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
