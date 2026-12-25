@preconcurrency import CoreImage
import LuminaCore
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

/// Post-capture AI Darkroom screen:
/// - Hold-to-compare unmodified original photo
/// - Pinch-to-zoom & pan preview rendered in Display P3 via `GradingEngine` / `PhotoExportActor`
/// - 3 context-aware quick edit capsules
/// - Multi-turn natural language grading (text + push-to-talk voice; zero image re-upload on follow-up turns)
/// - Two-way manual sliders (`ManualSlidersSheet`)
/// - Non-destructive PhotoKit edit (`PHAdjustmentData`), Save as New Copy, and Save as Preset
@MainActor
public struct DarkroomScreen: View {
    private enum BottomTab: String, CaseIterable, Identifiable {
        case aiChat = "AI 对话"
        case sliders = "手动滑块"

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

    @Environment(\.dismiss) private var dismiss

    @State private var activeRecipe: ColorRecipe
    @State private var recipeHistory: [ColorRecipe] = []
    @State private var redoHistory: [ColorRecipe] = []
    @State private var chatHistory: [ChatTurnDTO]
    @State private var activeAssetLocalID: String?

    @State private var originalPreviewImage: UIImage?
    @State private var gradedPreviewImage: UIImage?
    @State private var resolvedMasks: SemanticMasks?

    @State private var isComparingOriginal: Bool = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero

    @State private var selectedTab: BottomTab = .aiChat
    @State private var promptInput: String = ""
    @State private var isGeneratingAI: Bool = false
    @State private var isRenderingPreview: Bool = false
    @State private var isExporting: Bool = false
    @State private var showVoiceOverlay: Bool = false
    @State private var showSavePresetAlert: Bool = false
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
        onOpenBurstPicker: (() -> Void)? = nil
    ) {
        self.input = input
        self.settings = settings
        self.deepSeekClient = deepSeekClient
        self.photoExporter = photoExporter
        self.speechRecognizer = speechRecognizer
        self.persistenceStore = persistenceStore
        self.burstFrames = burstFrames
        self.onOpenBurstPicker = onOpenBurstPicker
        _activeRecipe = State(initialValue: input.initialRecipe)
        _chatHistory = State(initialValue: input.initialChatHistory)
        _activeAssetLocalID = State(initialValue: input.phAssetLocalID)
        _resolvedMasks = State(initialValue: input.semanticMasks)
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                previewCanvas
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 280)
                    .layoutPriority(1)

                Divider().overlay(Color.white.opacity(0.12))

                // Tab bar & actions
                controlHeaderBar

                // Tab body
                Group {
                    switch selectedTab {
                    case .aiChat:
                        aiDarkroomPanel
                    case .sliders:
                        ManualSlidersSheet(
                            recipe: $activeRecipe,
                            hasSemanticMasks: !(resolvedMasks?.isEmpty ?? true),
                            onCommitChange: {
                                schedulePreviewRender()
                                persistProjectSnapshot()
                            }
                        )
                    }
                }
                .frame(height: 300)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(activeRecipe.styleName.isEmpty ? "AI 暗房" : activeRecipe.styleName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        dismiss()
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

                    Menu {
                        Button {
                            Task { await exportNonDestructive() }
                        } label: {
                            Label("无损写入系统相册（支持复原）", systemImage: "square.and.arrow.down.on.square")
                        }

                        Button {
                            Task { await exportAsNewCopy(format: .heic) }
                        } label: {
                            Label("另存为新照片 (HEIC · Display P3)", systemImage: "photo.badge.plus")
                        }

                        Button {
                            Task { await exportAsNewCopy(format: .jpeg) }
                        } label: {
                            Label("另存为兼容 JPEG (Display P3)", systemImage: "doc.richtext")
                        }

                        Divider()

                        Button {
                            presetNameDraft = activeRecipe.styleName == "Original" ? "我的 AI 胶片" : activeRecipe.styleName
                            showSavePresetAlert = true
                        } label: {
                            Label("存为私人胶片预设", systemImage: "film.stack")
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
                        if isExporting {
                            ProgressView()
                                .tint(Color("AccentColor"))
                        } else {
                            Text("保存")
                                .fontWeight(.semibold)
                                .foregroundStyle(Color("AccentColor"))
                        }
                    }
                    .disabled(isExporting)
                }
            }
            .alert("存为私人胶片预设", isPresented: $showSavePresetAlert) {
                TextField("预设名称（如：日落暖金）", text: $presetNameDraft)
                Button("取消", role: .cancel) {}
                Button("保存并固定取景器") {
                    pinNewPresetToViewfinder = true
                    saveCurrentRecipeAsPreset()
                }
                Button("仅存入预设库") {
                    pinNewPresetToViewfinder = false
                    saveCurrentRecipeAsPreset()
                }
            } message: {
                Text("收藏后可在取景器底部一键 60fps 实时套用此胶片配方。")
            }
            .task {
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

    // MARK: - Top Preview Canvas (Hold-to-Compare + Pinch-Zoom)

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
                    .onLongPressGesture(minimumDuration: 0.18, perform: {}, onPressingChanged: { pressing in
                        withAnimation(.easeInOut(duration: 0.12)) {
                            isComparingOriginal = pressing
                        }
                    })
            } else {
                ProgressView("加载 Display P3 预览…")
                    .tint(.white)
            }

            // Overlays
            VStack {
                HStack {
                    if isComparingOriginal {
                        Text("原图对比中")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color("AccentColor"), in: Capsule())
                    } else if input.isProRAW {
                        Text("ProRAW 12-bit")
                            .font(.caption2.monospaced().weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.55), in: Capsule())
                    } else if input.isRAW {
                        Text("RAW")
                            .font(.caption2.monospaced().weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.55), in: Capsule())
                    }

                    Spacer()

                    if isRenderingPreview || isGeneratingAI {
                        HStack(spacing: 6) {
                            ProgressView()
                                .scaleEffect(0.75)
                                .tint(.white)
                            Text(isGeneratingAI ? "AI 调色思考中…" : "渲染中…")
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
                        placeholder: "说出调色想法，如“暗部再亮一点，胶片颗粒减半”",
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
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color(red: 0.30, green: 0.88, blue: 0.56), in: Capsule())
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

                if !isComparingOriginal && !showVoiceOverlay {
                    Text("长按画面对比原图 · 双指缩放看细节")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(.bottom, 6)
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

    // MARK: - Middle Control Header

    private var controlHeaderBar: some View {
        HStack(spacing: 10) {
            Picker("模式", selection: $selectedTab) {
                ForEach(BottomTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 200)

            Spacer()

            Button {
                presetNameDraft = activeRecipe.styleName == "Original" ? "私人胶片配方" : activeRecipe.styleName
                showSavePresetAlert = true
            } label: {
                Label("存为预设", systemImage: "film.stack")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color("AccentColor"))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.08), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(white: 0.08))
    }

    // MARK: - AI Chat & Quick Capsules Panel

    private var aiDarkroomPanel: some View {
        VStack(spacing: 0) {
            // 3 Context-Aware Quick Edit Capsules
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

            // Multi-turn chat transcript
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if chatHistory.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("多轮自然语言 AI 暗房")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.85))
                                Text("首轮发送 1024px 图像分析风格；后续追问（如“高光再压一点，裁剪成 16:9”）仅传上一轮配方 JSON，响应飞快且不重复耗流。")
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

            // Natural language input bar (Text + Voice)
            HStack(spacing: 8) {
                Button {
                    toggleVoiceRefinement()
                } label: {
                    Image(systemName: speechRecognizer.isListening ? "waveform.circle.fill" : "mic.circle.fill")
                        .font(.title2)
                        .foregroundStyle(speechRecognizer.isListening ? Color("AccentColor") : .white.opacity(0.8))
                }
                .buttonStyle(.plain)
                .disabled(isGeneratingAI)

                TextField("描述调色或裁剪想法（如：富士胶片感，拉直地平线）", text: $promptInput)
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
                if let recipe = turn.resultingRecipe {
                    Text("已应用：\(recipe.styleName)")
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

    // MARK: - Context-Aware Quick Edit Capsules (Exactly 3 tailored suggestions)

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
                    title: "压高光保色彩",
                    icon: "sun.min",
                    prompt: "压低高光溢出并保留亮部层次，阴影轻提，整体自然通透"
                ))
            } else if telemetry.meanLuma < 0.30 {
                capsules.append(QuickCapsule(
                    title: "雨夜青橙电影",
                    icon: "moon.stars",
                    prompt: "做成雨夜青橙电影感：霓虹高光加轻微黑柔光晕，阴影偏青蓝，适当提亮主体"
                ))
            } else if telemetry.kelvin >= 5900 {
                capsules.append(QuickCapsule(
                    title: "日落暖金胶片",
                    icon: "sunset",
                    prompt: "强化日落暖金氛围与黑柔高光光晕，暗部柔和有胶片颗粒感"
                ))
            }
        }

        if !(resolvedMasks?.isEmpty ?? true) {
            capsules.append(QuickCapsule(
                title: "人像提亮 · 焦外",
                icon: "person.crop.rectangle",
                prompt: "单独提亮人物面部 0.25 档并柔和肤色，背景压暗并增加自然浅景深虚化"
            ))
        }

        let fallbacks: [QuickCapsule] = [
            QuickCapsule(
                title: "富士 Classic Chrome",
                icon: "film",
                prompt: "调成富士 Classic Chrome 纪实胶片风：克制饱和度，阴影微冷，细腻颗粒"
            ),
            QuickCapsule(
                title: "16:9 电影裁剪",
                icon: "aspectratio",
                prompt: "保持画面自然色彩，自动拉直地平线并裁剪成 16:9 电影感构图"
            ),
            QuickCapsule(
                title: "徕卡黑白纪实",
                icon: "circle.lefthalf.filled",
                prompt: "调成高质感徕卡单色黑白胶片，强光影对比与经典细颗粒"
            )
        ]

        for item in fallbacks where capsules.count < 3 {
            if !capsules.contains(where: { $0.title == item.title }) {
                capsules.append(item)
            }
        }
        return Array(capsules.prefix(3))
    }

    // MARK: - Rendering, AI & Export Pipelines

    private func loadInitialImagesAndMasks() async {
        // 1. Render original preview
        do {
            let origCG = try await photoExporter.renderPreviewCGImage(
                imageData: input.imageData,
                isRAW: input.isRAW,
                recipe: .identity,
                masks: nil,
                depthData: nil,
                virtualApertureBlurRadius: 0.0,
                maxDisplayDimension: 1800.0
            )
            originalPreviewImage = UIImage(cgImage: origCG)
        } catch {
            if let fallback = UIImage(data: input.imageData) {
                originalPreviewImage = fallback
            }
        }

        // 2. If semantic masks weren't delivered by AVCapturePhoto, extract offline via Vision
        // Prefer the already-demosaiced upright Display P3 preview CGImage (<=1800px) so RAW DNGs
        // don't decode 48MP buffers on MainActor; GradingEngine scales masks cleanly on full-res export.
        if resolvedMasks == nil || resolvedMasks?.isEmpty == true {
            let maskSource: CIImage?
            if let cg = originalPreviewImage?.cgImage {
                maskSource = CIImage(cgImage: cg)
            } else {
                maskSource = CIImage(data: input.imageData, options: [.applyOrientationProperty: true])
            }
            if let ci = maskSource {
                let extracted = await visionMaskEngine.extractMasksAsync(from: ci)
                if !extracted.isEmpty {
                    resolvedMasks = extracted
                }
            }
        }

        // 3. Render initial graded preview
        schedulePreviewRender()
    }

    private func schedulePreviewRender() {
        renderTask?.cancel()
        let currentRecipe = activeRecipe.clamped()
        let masks = resolvedMasks
        let imageData = input.imageData
        let isRAW = input.isRAW
        let depthData = input.depthDataImage
        let blur = input.virtualApertureBlurRadius
        let exporter = photoExporter

        renderTask = Task { @MainActor in
            // Brief debounce while dragging manual sliders
            try? await Task.sleep(nanoseconds: 45_000_000)
            guard !Task.isCancelled else { return }

            isRenderingPreview = true
            defer { isRenderingPreview = false }

            do {
                let cg = try await exporter.renderPreviewCGImage(
                    imageData: imageData,
                    isRAW: isRAW,
                    recipe: currentRecipe,
                    masks: masks,
                    depthData: depthData,
                    virtualApertureBlurRadius: blur,
                    maxDisplayDimension: 1800.0
                )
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
            activeRecipe = newRecipe.clamped()

            let replyText = newRecipe.explanation.isEmpty
                ? "已为你调整为「\(newRecipe.styleName)」。"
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
            // Roll back failed user turn so retries cleanly re-attempt initial image grading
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
                    errorBanner = error.localizedDescription
                }
            }
        }
    }

    private func undoRecipe() {
        guard let previous = recipeHistory.popLast() else { return }
        redoHistory.append(activeRecipe)
        activeRecipe = previous
        persistProjectSnapshot()
    }

    private func redoRecipe() {
        guard let next = redoHistory.popLast() else { return }
        recipeHistory.append(activeRecipe)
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
            showToast("已无损写入系统相册（可在照片 App 随时复原原图）")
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
            showToast("已另存为新照片 (\(format.rawValue.uppercased()) · Display P3)")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    private func saveCurrentRecipeAsPreset() {
        let name = presetNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = name.isEmpty ? activeRecipe.styleName : name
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
        showToast(pinNewPresetToViewfinder ? "已存为预设并固定到取景器" : "已存入私人预设库")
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
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if statusToast == message {
                statusToast = nil
            }
        }
    }
}
