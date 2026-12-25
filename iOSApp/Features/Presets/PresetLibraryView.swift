@preconcurrency import CoreImage
import LuminaCore
import SwiftUI
@preconcurrency import UIKit

/// Visual 2-column film preset sheet ("Look Pro, Operate Like a Fool"):
/// - Zero EV/Kelvin/Display P3 technical jargon.
/// - Safe serial thumbnail rendering off the main thread using a single snapshot image.
/// - Live ID-based lookup for detail sheet pin state (fixes P2-3).
@MainActor
public struct PresetLibraryView: View {
    public let presets: [UserPresetDTO]
    public let activePresetID: UUID?
    public let previewSampleImage: UIImage?
    public let onSelectPreset: (UserPresetDTO) -> Void
    public let onTogglePin: (UserPresetDTO) -> Void
    public let onDuplicatePreset: (UserPresetDTO) -> Void
    public let onDeletePreset: (UserPresetDTO) -> Void
    public let onRenamePreset: ((UserPresetDTO, String) -> Void)?
    public let onOpenFilmDNAExtractor: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var filterPinnedOnly: Bool = false
    @State private var renamingPreset: UserPresetDTO?
    @State private var renameDraft: String = ""
    @State private var inspectedPresetID: UUID?

    private static let builtInIDs: Set<UUID> = Set(UserPresetDTO.builtInPresets.map(\.id))
    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    public init(
        presets: [UserPresetDTO],
        activePresetID: UUID? = nil,
        previewSampleImage: UIImage? = nil,
        onSelectPreset: @escaping (UserPresetDTO) -> Void,
        onTogglePin: @escaping (UserPresetDTO) -> Void,
        onDuplicatePreset: @escaping (UserPresetDTO) -> Void,
        onDeletePreset: @escaping (UserPresetDTO) -> Void,
        onRenamePreset: ((UserPresetDTO, String) -> Void)? = nil,
        onOpenFilmDNAExtractor: (() -> Void)? = nil
    ) {
        self.presets = presets
        self.activePresetID = activePresetID
        self.previewSampleImage = previewSampleImage
        self.onSelectPreset = onSelectPreset
        self.onTogglePin = onTogglePin
        self.onDuplicatePreset = onDuplicatePreset
        self.onDeletePreset = onDeletePreset
        self.onRenamePreset = onRenamePreset
        self.onOpenFilmDNAExtractor = onOpenFilmDNAExtractor
    }

    private var displayedPresets: [UserPresetDTO] {
        if filterPinnedOnly {
            return presets.filter(\.isPinnedToViewfinder)
        }
        return presets
    }

    private var liveInspectedPreset: UserPresetDTO? {
        guard let id = inspectedPresetID else { return nil }
        return presets.first { $0.id == id }
    }

    public var body: some View {
        NavigationStack {
            Group {
                if displayedPresets.isEmpty {
                    ContentUnavailableView(
                        "还没有常用滤镜",
                        systemImage: "camera.filters",
                        description: Text("点击任意滤镜右上角的星标，即可固定到拍照底部滤镜条。")
                    )
                } else {
                    ScrollView {
                        VStack(spacing: 14) {
                            if let onOpenFilmDNAExtractor {
                                filmDNAHeroBanner(action: onOpenFilmDNAExtractor)
                            }

                            LazyVGrid(columns: columns, spacing: 14) {
                                ForEach(displayedPresets) { preset in
                                    presetCard(preset)
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                }
            }
            .background(Color(white: 0.06).ignoresSafeArea())
            .navigationTitle("全部滤镜")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        withAnimation(.snappy) {
                            filterPinnedOnly.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: filterPinnedOnly ? "star.fill" : "star")
                                .font(.caption)
                            Text(filterPinnedOnly ? "仅常用" : "全部")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(filterPinnedOnly ? Color("AccentColor") : .white.opacity(0.85))
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .alert("重命名滤镜", isPresented: Binding(
                get: { renamingPreset != nil },
                set: { if !$0 { renamingPreset = nil } }
            )) {
                TextField("滤镜名称", text: $renameDraft)
                Button("取消", role: .cancel) {
                    renamingPreset = nil
                }
                Button("保存") {
                    if let target = renamingPreset {
                        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            onRenamePreset?(target, trimmed)
                        }
                    }
                    renamingPreset = nil
                }
            }
            .sheet(isPresented: Binding(
                get: { liveInspectedPreset != nil },
                set: { if !$0 { inspectedPresetID = nil } }
            )) {
                if let livePreset = liveInspectedPreset {
                    PresetDetailPreviewSheet(
                        preset: livePreset,
                        sampleImage: previewSampleImage,
                        onApply: {
                            onSelectPreset(livePreset)
                            inspectedPresetID = nil
                            dismiss()
                        },
                        onTogglePin: {
                            onTogglePin(livePreset)
                        }
                    )
                    .presentationDetents([.medium, .large])
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - V3.0 Look DNA Hero Banner (`偷光偷色`)

    private func filmDNAHeroBanner(action: @escaping () -> Void) -> some View {
        Button {
            action()
            dismiss()
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.14, green: 0.42, blue: 0.48),
                                    Color("AccentColor")
                                ],
                                startPoint: .bottomLeading,
                                endPoint: .topTrailing
                            )
                        )
                        .frame(width: 44, height: 44)
                    Image(systemName: "eyedropper.halffull")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.black)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("偷光偷色 · 提取电影 DNA")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                    Text("选一张喜欢的电影剧照，1 秒炼成专属 60fps 实时胶片卷")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color("AccentColor"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color("AccentColor").opacity(0.55), lineWidth: 1.0)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Visual Filter Card

    private func presetCard(_ preset: UserPresetDTO) -> some View {
        let isActive = activePresetID == preset.id
        let isBuiltIn = Self.builtInIDs.contains(preset.id)

        return VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                PresetThumbnailView(
                    preset: preset,
                    sampleImage: previewSampleImage
                )
                .frame(height: 112)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                // Quick pin toggle star with full 44×44pt Apple HIG hit area so taps never hit card dismissal
                Button {
                    onTogglePin(preset)
                } label: {
                    Image(systemName: preset.isPinnedToViewfinder ? "star.fill" : "star")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(preset.isPinnedToViewfinder ? Color("AccentColor") : .white.opacity(0.85))
                        .padding(7)
                        .background(.black.opacity(0.56), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(preset.isPinnedToViewfinder ? "取消固定到拍照滤镜条" : "固定到拍照滤镜条")

                if isActive || preset.filmDNA != nil {
                    VStack {
                        Spacer()
                        HStack(spacing: 6) {
                            if isActive {
                                Text("使用中")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color("AccentColor"), in: Capsule())
                            }
                            if let dna = preset.filmDNA {
                                FilmDNASwatchDotsView(swatches: dna.swatches, dotSize: 7.5)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3.5)
                                    .background(.black.opacity(0.68), in: Capsule())
                                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6))
                            }
                            Spacer()
                        }
                        .padding(8)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(preset.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isActive ? Color("AccentColor") : .white)
                    .lineLimit(1)

                if !preset.recipe.explanation.isEmpty {
                    Text(preset.recipe.explanation)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 4)
        }
        .padding(6)
        .background(Color.white.opacity(isActive ? 0.12 : 0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(isActive ? Color("AccentColor") : Color.white.opacity(0.10), lineWidth: isActive ? 2.0 : 0.8)
        )
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onTapGesture {
            onSelectPreset(preset)
            dismiss()
        }
        .contextMenu {
            Button {
                onSelectPreset(preset)
                dismiss()
            } label: {
                Label("立即使用", systemImage: "camera.filters")
            }

            Button {
                inspectedPresetID = preset.id
            } label: {
                Label("大图预览", systemImage: "eye")
            }

            Button {
                onTogglePin(preset)
            } label: {
                Label(
                    preset.isPinnedToViewfinder ? "从常用滤镜条移除" : "固定到常用滤镜条",
                    systemImage: preset.isPinnedToViewfinder ? "star.slash" : "star.fill"
                )
            }

            Button {
                onDuplicatePreset(preset)
            } label: {
                Label("复制一份", systemImage: "doc.on.doc")
            }

            if !isBuiltIn, onRenamePreset != nil {
                Button {
                    renameDraft = preset.name
                    renamingPreset = preset
                } label: {
                    Label("重命名", systemImage: "pencil")
                }
            }

            if !isBuiltIn {
                Divider()
                Button(role: .destructive) {
                    onDeletePreset(preset)
                } label: {
                    Label("删除滤镜", systemImage: "trash")
                }
            }
        }
    }
}

// MARK: - Serial Thumbnail Renderer (Zero GPU Contention)

private actor PresetThumbnailRenderer {
    static let shared = PresetThumbnailRenderer()

    func render(cgImage: CGImage, recipe: ColorRecipe) -> UIImage? {
        autoreleasepool {
            let source = CIImage(cgImage: cgImage)
            let longest = max(source.extent.width, source.extent.height, 1.0)
            let scale = min(220.0 / longest, 1.0)
            let small = scale < 1.0
                ? source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                : source
            let output = GradingEngine.shared.renderPreview(
                ciImage: small,
                recipe: recipe.ignoringGeometry(),
                applyGeometry: false
            )
            guard let outCG = try? GradingEngine.shared.createCGImage(from: output) else {
                return nil
            }
            return UIImage(cgImage: outCG)
        }
    }
}

// MARK: - Live Grading Thumbnail View

@MainActor
private struct PresetThumbnailView: View {
    @Environment(\.scenePhase) private var scenePhase

    let preset: UserPresetDTO
    let sampleImage: UIImage?

    @State private var renderedImage: UIImage?

    var body: some View {
        ZStack {
            if let renderedImage {
                Image(uiImage: renderedImage)
                    .resizable()
                    .scaledToFill()
            } else if let data = preset.thumbnailData, let img = UIImage(data: data) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                PresetColorSignatureSwatch(recipe: preset.recipe, filmDNA: preset.filmDNA)
            }
        }
        .task(id: "\(preset.id.uuidString)-\(scenePhase == .active)") {
            guard scenePhase == .active else { return }
            await renderThumbnailIfPossible()
        }
    }

    private func renderThumbnailIfPossible() async {
        guard scenePhase == .active,
              renderedImage == nil,
              preset.thumbnailData == nil,
              let baseUIImage = sampleImage,
              let cgImage = baseUIImage.cgImage else {
            return
        }
        let graded = await PresetThumbnailRenderer.shared.render(cgImage: cgImage, recipe: preset.recipe)
        if !Task.isCancelled, scenePhase == .active, let graded {
            self.renderedImage = graded
        }
    }
}

/// Compact 3-dot palette signature pill for custom Look DNA film stocks (`偷光偷色`).
public struct FilmDNASwatchDotsView: View {
    public let swatches: [FilmDNASwatch]
    public let dotSize: CGFloat

    public init(swatches: [FilmDNASwatch], dotSize: CGFloat = 6.5) {
        self.swatches = swatches
        self.dotSize = dotSize
    }

    public var body: some View {
        let items = Array((swatches.isEmpty ? FilmDNARecipe.defaultSwatches : swatches).prefix(3))
        HStack(spacing: 3) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, swatch in
                let c = swatch.clamped()
                Circle()
                    .fill(Color(red: c.r, green: c.g, blue: c.b))
                    .frame(width: dotSize, height: dotSize)
                    .overlay(Circle().strokeBorder(.white.opacity(0.45), lineWidth: 0.5))
            }
        }
    }
}

/// Visual gradient color signature used on viewfinder filter discs and fallback thumbnails.
public struct PresetColorSignatureSwatch: View {
    public let recipe: ColorRecipe
    public let filmDNA: FilmDNARecipe?

    public init(recipe: ColorRecipe, filmDNA: FilmDNARecipe? = nil) {
        self.recipe = recipe
        self.filmDNA = filmDNA
    }

    public var body: some View {
        let colors = signatureColors(for: recipe)
        LinearGradient(
            colors: colors,
            startPoint: .bottomLeading,
            endPoint: .topTrailing
        )
    }

    private func signatureColors(for recipe: ColorRecipe) -> [Color] {
        if let dna = filmDNA, !dna.swatches.isEmpty {
            return dna.swatches.prefix(3).map { s in
                let c = s.clamped()
                return Color(red: c.r, green: c.g, blue: c.b)
            }
        }
        if let lutID = recipe.film.lutID, recipe.film.lutIntensity > 0.01 {
            switch lutID {
            case "fuji_classic_chrome":
                return [
                    Color(red: 0.16, green: 0.30, blue: 0.36),
                    Color(red: 0.44, green: 0.49, blue: 0.43),
                    Color(red: 0.78, green: 0.28, blue: 0.26)
                ]
            case "kodak_portra_400":
                return [
                    Color(red: 0.38, green: 0.30, blue: 0.28),
                    Color(red: 0.85, green: 0.68, blue: 0.48),
                    Color(red: 0.96, green: 0.87, blue: 0.72)
                ]
            case "ricoh_positive":
                return [
                    Color(red: 0.10, green: 0.18, blue: 0.38),
                    Color(red: 0.24, green: 0.42, blue: 0.68),
                    Color(red: 0.90, green: 0.42, blue: 0.22)
                ]
            case "cinestill_800t":
                return [
                    Color(red: 0.05, green: 0.34, blue: 0.42),
                    Color(red: 0.14, green: 0.56, blue: 0.58),
                    Color(red: 0.96, green: 0.56, blue: 0.22)
                ]
            case "leica_monochrom":
                return [
                    Color(white: 0.07),
                    Color(white: 0.42),
                    Color(white: 0.92)
                ]
            default:
                break
            }
        }

        if recipe.isIdentity {
            return [Color(white: 0.22), Color(white: 0.44)]
        }
        if recipe.global.saturation <= -0.85 {
            return [Color(white: 0.10), Color(white: 0.82)]
        }
        let shadowHue = recipe.splitTone.shadowSaturation > 0.04
            ? recipe.splitTone.shadowHue / 360.0
            : (recipe.global.temperatureDelta >= 0 ? 0.08 : 0.58)
        let highlightHue = recipe.splitTone.highlightSaturation > 0.04
            ? recipe.splitTone.highlightHue / 360.0
            : (recipe.global.temperatureDelta >= 0 ? 0.11 : 0.54)

        let shadowColor = Color(
            hue: shadowHue,
            saturation: min(max(0.28, recipe.splitTone.shadowSaturation * 1.6 + 0.18), 0.78),
            brightness: 0.34
        )
        let highlightColor = Color(
            hue: highlightHue,
            saturation: min(max(0.26, recipe.splitTone.highlightSaturation * 1.5 + 0.22), 0.75),
            brightness: 0.84
        )
        return [shadowColor, highlightColor]
    }
}

// MARK: - Detail Preview Sheet

@MainActor
private struct PresetDetailPreviewSheet: View {
    let preset: UserPresetDTO
    let sampleImage: UIImage?
    let onApply: () -> Void
    let onTogglePin: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    PresetThumbnailView(preset: preset, sampleImage: sampleImage)
                        .frame(height: 200)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                    VStack(alignment: .leading, spacing: 6) {
                        Text(preset.name)
                            .font(.title3.weight(.bold))
                        if !preset.recipe.explanation.isEmpty {
                            Text(preset.recipe.explanation)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 12) {
                        Button(action: onTogglePin) {
                            Label(
                                preset.isPinnedToViewfinder ? "已固定常用" : "固定常用",
                                systemImage: preset.isPinnedToViewfinder ? "star.fill" : "star"
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.bordered)
                        .tint(preset.isPinnedToViewfinder ? Color("AccentColor") : .white)

                        Button(action: onApply) {
                            Label("使用滤镜", systemImage: "checkmark")
                                .fontWeight(.semibold)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color("AccentColor"))
                        .foregroundStyle(.black)
                    }
                    .padding(.top, 4)
                }
                .padding(16)
            }
            .navigationTitle("滤镜预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
