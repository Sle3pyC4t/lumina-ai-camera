@preconcurrency import CoreImage
import LuminaCore
import SwiftUI
@preconcurrency import UIKit

/// Library screen for managing built-in and AI-generated film color recipes (`UserPresetDTO`).
/// Supports live Display P3 film thumbnail previews via `GradingEngine`, pinning to the live
/// viewfinder preset strip, applying directly, duplicating, renaming, and deleting user presets.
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

    @Environment(\.dismiss) private var dismiss
    @State private var searchText: String = ""
    @State private var filterPinnedOnly: Bool = false
    @State private var renamingPreset: UserPresetDTO?
    @State private var renameDraft: String = ""
    @State private var inspectedPreset: UserPresetDTO?

    private static let builtInIDs: Set<UUID> = Set(UserPresetDTO.builtInPresets.map(\.id))

    public init(
        presets: [UserPresetDTO],
        activePresetID: UUID? = nil,
        previewSampleImage: UIImage? = nil,
        onSelectPreset: @escaping (UserPresetDTO) -> Void,
        onTogglePin: @escaping (UserPresetDTO) -> Void,
        onDuplicatePreset: @escaping (UserPresetDTO) -> Void,
        onDeletePreset: @escaping (UserPresetDTO) -> Void,
        onRenamePreset: ((UserPresetDTO, String) -> Void)? = nil
    ) {
        self.presets = presets
        self.activePresetID = activePresetID
        self.previewSampleImage = previewSampleImage
        self.onSelectPreset = onSelectPreset
        self.onTogglePin = onTogglePin
        self.onDuplicatePreset = onDuplicatePreset
        self.onDeletePreset = onDeletePreset
        self.onRenamePreset = onRenamePreset
    }

    private var filteredPresets: [UserPresetDTO] {
        presets.filter { preset in
            if filterPinnedOnly && !preset.isPinnedToViewfinder {
                return false
            }
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if query.isEmpty {
                return true
            }
            return preset.name.localizedCaseInsensitiveContains(query)
                || preset.recipe.styleName.localizedCaseInsensitiveContains(query)
                || preset.recipe.explanation.localizedCaseInsensitiveContains(query)
        }
    }

    private var pinnedPresets: [UserPresetDTO] {
        filteredPresets.filter(\.isPinnedToViewfinder)
    }

    private var unpinnedPresets: [UserPresetDTO] {
        filteredPresets.filter { !$0.isPinnedToViewfinder }
    }

    public var body: some View {
        NavigationStack {
            Group {
                if filteredPresets.isEmpty {
                    ContentUnavailableView(
                        filterPinnedOnly ? "暂无固定到取景器的预设" : "未找到匹配预设",
                        systemImage: "film.stack",
                        description: Text("在 AI 暗房完成调色后点击「存为预设」，即可收藏为 60fps 实时私人胶片滤镜。")
                    )
                } else {
                    List {
                        if !pinnedPresets.isEmpty {
                            Section {
                                ForEach(pinnedPresets) { preset in
                                    presetRow(preset)
                                }
                            } header: {
                                Label("取景器常驻滤镜条 (\(pinnedPresets.count))", systemImage: "pin.fill")
                            }
                        }

                        if !unpinnedPresets.isEmpty {
                            Section("全部胶片配方 (\(unpinnedPresets.count))") {
                                ForEach(unpinnedPresets) { preset in
                                    presetRow(preset)
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("私人胶片预设库")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "搜索胶片风格或配方说明")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        withAnimation(.snappy) {
                            filterPinnedOnly.toggle()
                        }
                    } label: {
                        Image(systemName: filterPinnedOnly ? "pin.circle.fill" : "pin.circle")
                            .foregroundStyle(filterPinnedOnly ? Color("AccentColor") : .primary)
                    }
                    .accessibilityLabel("仅显示已固定预设")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .alert("重命名预设", isPresented: Binding(
                get: { renamingPreset != nil },
                set: { if !$0 { renamingPreset = nil } }
            )) {
                TextField("预设名称", text: $renameDraft)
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
            .sheet(item: $inspectedPreset) { preset in
                PresetDetailPreviewSheet(
                    preset: preset,
                    sampleImage: previewSampleImage,
                    onApply: {
                        onSelectPreset(preset)
                        inspectedPreset = nil
                        dismiss()
                    },
                    onTogglePin: {
                        onTogglePin(preset)
                    }
                )
                .presentationDetents([.medium, .large])
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Preset Row

    private func presetRow(_ preset: UserPresetDTO) -> some View {
        let isActive = activePresetID == preset.id
        let isBuiltIn = Self.builtInIDs.contains(preset.id)

        return HStack(spacing: 12) {
            PresetThumbnailView(
                preset: preset,
                sampleImage: previewSampleImage
            )
            .frame(width: 58, height: 58)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isActive ? Color("AccentColor") : .white.opacity(0.16), lineWidth: isActive ? 2 : 0.8)
            )
            .onTapGesture {
                inspectedPreset = preset
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(preset.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    if isBuiltIn {
                        Text("内置")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.08), in: Capsule())
                    }

                    if isActive {
                        Text("使用中")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color("AccentColor"), in: Capsule())
                    }
                }

                if !preset.recipe.explanation.isEmpty {
                    Text(preset.recipe.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Text(recipeBadgeSummary(preset.recipe))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                onTogglePin(preset)
            } label: {
                Image(systemName: preset.isPinnedToViewfinder ? "pin.fill" : "pin")
                    .font(.callout)
                    .foregroundStyle(preset.isPinnedToViewfinder ? Color("AccentColor") : .secondary)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(preset.isPinnedToViewfinder ? "取消固定到取景器" : "固定到取景器")
        }
        .contentShape(Rectangle())
        .onTapGesture {
            onSelectPreset(preset)
            dismiss()
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                onTogglePin(preset)
            } label: {
                Label(
                    preset.isPinnedToViewfinder ? "取消固定" : "固定取景器",
                    systemImage: preset.isPinnedToViewfinder ? "pin.slash" : "pin.fill"
                )
            }
            .tint(Color("AccentColor"))
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !isBuiltIn {
                Button(role: .destructive) {
                    onDeletePreset(preset)
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }

            Button {
                onDuplicatePreset(preset)
            } label: {
                Label("复制", systemImage: "doc.on.doc")
            }
            .tint(.indigo)
        }
        .contextMenu {
            Button {
                onSelectPreset(preset)
                dismiss()
            } label: {
                Label("立即应用到取景器", systemImage: "camera.filters")
            }

            Button {
                inspectedPreset = preset
            } label: {
                Label("查看配方详情与预览", systemImage: "eye")
            }

            Button {
                onTogglePin(preset)
            } label: {
                Label(
                    preset.isPinnedToViewfinder ? "从取景器移除" : "固定到取景器滤镜条",
                    systemImage: preset.isPinnedToViewfinder ? "pin.slash" : "pin"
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
                    Label("删除预设", systemImage: "trash")
                }
            }
        }
    }

    private func recipeBadgeSummary(_ recipe: ColorRecipe) -> String {
        if recipe.isIdentity {
            return "无修饰直出 · Display P3"
        }
        var tokens: [String] = []
        if abs(recipe.global.exposure) >= 0.05 {
            tokens.append(String(format: "EV%+.1f", recipe.global.exposure))
        }
        if abs(recipe.global.temperatureDelta) >= 40 {
            tokens.append(String(format: "%+.0fK", recipe.global.temperatureDelta))
        }
        if recipe.film.grainAmount >= 0.05 {
            tokens.append("颗粒\(Int((recipe.film.grainAmount * 100).rounded()))%")
        }
        if recipe.film.halationAmount >= 0.05 {
            tokens.append("光晕\(Int((recipe.film.halationAmount * 100).rounded()))%")
        }
        if recipe.geometry.aspectRatio != .original {
            tokens.append(recipe.geometry.aspectRatio.rawValue)
        }
        return tokens.isEmpty ? "自定义胶片曲线" : tokens.joined(separator: " · ")
    }
}

// MARK: - Live Grading Thumbnail View

@MainActor
private struct PresetThumbnailView: View {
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
                syntheticFilmSwatch
            }
        }
        .task(id: preset.recipe) {
            await renderThumbnailIfPossible()
        }
    }

    private var syntheticFilmSwatch: some View {
        let shadowColor = Color(
            hue: preset.recipe.splitTone.shadowHue / 360.0,
            saturation: max(0.18, preset.recipe.splitTone.shadowSaturation * 1.4),
            brightness: 0.28
        )
        let highlightColor = Color(
            hue: preset.recipe.splitTone.highlightHue / 360.0,
            saturation: max(0.18, preset.recipe.splitTone.highlightSaturation * 1.4),
            brightness: 0.78
        )
        return LinearGradient(
            colors: preset.recipe.isIdentity
                ? [Color(white: 0.22), Color(white: 0.45)]
                : [shadowColor, highlightColor],
            startPoint: .bottomLeading,
            endPoint: .topTrailing
        )
        .overlay(
            Image(systemName: preset.recipe.isIdentity ? "camera.aperture" : "film")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.75))
        )
    }

    private func renderThumbnailIfPossible() async {
        guard preset.thumbnailData == nil,
              let baseUIImage = sampleImage,
              let cgImage = baseUIImage.cgImage else {
            return
        }
        let recipe = preset.recipe
        let graded: UIImage? = await Task.detached(priority: .utility) {
            let source = CIImage(cgImage: cgImage)
            let scale = min(140.0 / max(source.extent.width, 1), 140.0 / max(source.extent.height, 1), 1.0)
            let small = scale < 1.0
                ? source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                : source
            let output = GradingEngine.shared.renderPreview(ciImage: small, recipe: recipe)
            guard let outCG = try? GradingEngine.shared.createCGImage(from: output) else {
                return nil
            }
            return UIImage(cgImage: outCG)
        }.value

        if let graded {
            self.renderedImage = graded
        }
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
                VStack(alignment: .leading, spacing: 16) {
                    PresetThumbnailView(preset: preset, sampleImage: sampleImage)
                        .frame(height: 220)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                    VStack(alignment: .leading, spacing: 6) {
                        Text(preset.name)
                            .font(.title3.weight(.bold))
                        if !preset.recipe.explanation.isEmpty {
                            Text(preset.recipe.explanation)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("核心调色参数")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            metricChip("曝光", String(format: "%+.2f EV", preset.recipe.global.exposure))
                            metricChip("对比度", String(format: "%.2fx", preset.recipe.global.contrast))
                            metricChip("高光 / 阴影", String(format: "%+.0f / %+.0f", preset.recipe.global.highlights * 100, preset.recipe.global.shadows * 100))
                            metricChip("色温偏移", String(format: "%+.0f K", preset.recipe.global.temperatureDelta))
                            metricChip("胶片颗粒", String(format: "%.0f%%", preset.recipe.film.grainAmount * 100))
                            metricChip("黑柔光晕", String(format: "%.0f%%", preset.recipe.film.halationAmount * 100))
                        }
                    }

                    HStack(spacing: 12) {
                        Button(action: onTogglePin) {
                            Label(
                                preset.isPinnedToViewfinder ? "取消固定" : "固定取景器",
                                systemImage: preset.isPinnedToViewfinder ? "pin.slash" : "pin.fill"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        Button(action: onApply) {
                            Label("立即应用", systemImage: "checkmark")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color("AccentColor"))
                        .foregroundStyle(.black)
                    }
                }
                .padding(16)
            }
            .navigationTitle("配方预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func metricChip(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.monospacedDigit().weight(.semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }
}
