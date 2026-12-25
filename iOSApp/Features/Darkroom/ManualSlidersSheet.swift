import LuminaCore
import SwiftUI

/// Two-tier adjustment panel bound two-way to `ColorRecipe`:
/// - Default Everyday Tier: 6 plain-Chinese high-frequency sliders + quick crop ratios & straighten.
/// - Collapsible Pro Tier ("展开专业调色"): all 5 precision groups (Global, Split Tone, Film, Local, Geometry).
/// Supports Undo snapshots via `onEditingBegan` + `onCommitChange` (fixes P1-11).
@MainActor
public struct ManualSlidersSheet: View {
    public enum SectionTab: String, CaseIterable, Identifiable {
        case global = "全局光影"
        case splitTone = "分离色调"
        case film = "胶片质感"
        case local = "局部遮罩"
        case geometry = "裁剪构图"

        public var id: String { rawValue }

        public var icon: String {
            switch self {
            case .global: return "sun.max"
            case .splitTone: return "paintpalette"
            case .film: return "film"
            case .local: return "person.and.background.dotted"
            case .geometry: return "crop.rotate"
            }
        }
    }

    @Binding public var recipe: ColorRecipe
    public let hasSemanticMasks: Bool
    public let defaultExpandedPro: Bool
    public let onEditingBegan: (() -> Void)?
    public let onCommitChange: (() -> Void)?

    @State private var showProControls: Bool
    @State private var selectedTab: SectionTab = .global

    public init(
        recipe: Binding<ColorRecipe>,
        hasSemanticMasks: Bool = true,
        defaultExpandedPro: Bool = false,
        onEditingBegan: (() -> Void)? = nil,
        onCommitChange: (() -> Void)? = nil
    ) {
        self._recipe = recipe
        self.hasSemanticMasks = hasSemanticMasks
        self.defaultExpandedPro = defaultExpandedPro
        self.onEditingBegan = onEditingBegan
        self.onCommitChange = onCommitChange
        _showProControls = State(initialValue: defaultExpandedPro)
    }

    public var body: some View {
        VStack(spacing: 0) {
            if showProControls {
                proSectionStrip
                Divider().overlay(Color.white.opacity(0.12))
            }

            ScrollView {
                VStack(spacing: 14) {
                    if showProControls {
                        proSectionHeader
                        switch selectedTab {
                        case .global:
                            globalControls
                        case .splitTone:
                            splitToneControls
                        case .film:
                            filmControls
                        case .local:
                            localControls
                        case .geometry:
                            geometryControls
                        }
                    } else {
                        simpleEverydayControls
                    }

                    // Tier toggle footer
                    Button {
                        withAnimation(.snappy(duration: 0.22)) {
                            showProControls.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(showProControls ? "收起专业调色" : "展开专业调色")
                                .font(.caption.weight(.semibold))
                            Image(systemName: showProControls ? "chevron.up" : "chevron.down")
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(Color("AccentColor"))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .background(Color(white: 0.08))
        .preferredColorScheme(.dark)
    }

    // MARK: - Default Everyday 6 Sliders (Foolproof)

    private var simpleEverydayControls: some View {
        VStack(spacing: 14) {
            HStack {
                Text("常用微调")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Button("全部还原") {
                    onEditingBegan?()
                    recipe = ColorRecipe(styleName: "原图")
                    onCommitChange?()
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.68))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }

            RecipeSliderRow(
                title: "亮度",
                value: $recipe.global.exposure,
                range: -2.0...2.0,
                neutral: 0.0,
                format: { String(format: "%+.1f", $0) },
                onEditingBegan: onEditingBegan,
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "通透度",
                value: $recipe.global.contrast,
                range: 0.6...1.5,
                neutral: 1.0,
                format: { String(format: "%+.0f", ($0 - 1.0) * 100.0) },
                onEditingBegan: onEditingBegan,
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "冷暖色调",
                value: $recipe.global.temperatureDelta,
                range: -2000.0...2000.0,
                neutral: 0.0,
                format: {
                    if abs($0) < 30 { return "自然" }
                    return $0 > 0 ? "暖 +\(Int($0 / 40))" : "冷 \(Int($0 / 40))"
                },
                onEditingBegan: onEditingBegan,
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "鲜艳度",
                value: $recipe.global.vibrance,
                range: -1.0...1.0,
                neutral: 0.0,
                format: signedPercent,
                onEditingBegan: onEditingBegan,
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "复古颗粒",
                value: $recipe.film.grainAmount,
                range: 0.0...1.0,
                neutral: 0.0,
                format: unsignedPercent,
                onEditingBegan: onEditingBegan,
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "背景虚化",
                value: $recipe.local.backgroundBlurRadius,
                range: 0.0...25.0,
                neutral: 0.0,
                format: { $0 < 0.5 ? "关" : String(format: "%.0f%%", ($0 / 25.0) * 100.0) },
                onEditingBegan: onEditingBegan,
                onEditingEnded: onCommitChange
            )

            // Quick straighten + popular aspect ratios
            RecipeSliderRow(
                title: "画面拉直",
                value: $recipe.geometry.straightenDegrees,
                range: -15.0...15.0,
                neutral: 0.0,
                format: { String(format: "%+.1f°", $0) },
                onEditingBegan: onEditingBegan,
                onEditingEnded: onCommitChange
            )

            aspectRatioStrip(presets: [.original, .ratio4x3, .ratio3x4, .ratio1x1, .ratio16x9])
        }
    }

    // MARK: - Pro Mode Section Strip & Header

    private var proSectionStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SectionTab.allCases) { tab in
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            selectedTab = tab
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: tab.icon)
                                .font(.caption.weight(.semibold))
                            Text(tab.rawValue)
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(selectedTab == tab ? .black : .white.opacity(0.8))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            selectedTab == tab ? Color("AccentColor") : Color.white.opacity(0.10),
                            in: Capsule()
                        )
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private var proSectionHeader: some View {
        HStack {
            Text(selectedTab.rawValue)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
            Spacer()
            Button("重置本组") {
                onEditingBegan?()
                resetCurrentSection()
                onCommitChange?()
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(Color("AccentColor"))
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())

            Button("全部归零") {
                onEditingBegan?()
                recipe = ColorRecipe(styleName: "原图")
                onCommitChange?()
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.white.opacity(0.68))
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .padding(.leading, 4)
        }
    }

    // MARK: - Global Controls

    private var globalControls: some View {
        VStack(spacing: 14) {
            RecipeSliderRow(title: "曝光", value: $recipe.global.exposure, range: -3.0...3.0, neutral: 0.0, format: { String(format: "%+.2f EV", $0) }, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
            RecipeSliderRow(title: "对比度", value: $recipe.global.contrast, range: 0.5...1.75, neutral: 1.0, format: { String(format: "%.2fx", $0) }, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
            RecipeSliderRow(title: "高光", value: $recipe.global.highlights, range: -1.0...1.0, neutral: 0.0, format: signedPercent, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
            RecipeSliderRow(title: "阴影", value: $recipe.global.shadows, range: -1.0...1.0, neutral: 0.0, format: signedPercent, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
            RecipeSliderRow(title: "黑色色阶", value: $recipe.global.blacks, range: -0.5...0.5, neutral: 0.0, format: signedPercent, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
            RecipeSliderRow(title: "白色色阶", value: $recipe.global.whites, range: -0.5...0.5, neutral: 0.0, format: signedPercent, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
            RecipeSliderRow(title: "色温偏移", value: $recipe.global.temperatureDelta, range: -3000.0...3000.0, neutral: 0.0, format: { String(format: "%+.0f K", $0) }, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
            RecipeSliderRow(title: "色调偏移", value: $recipe.global.tintDelta, range: -100.0...100.0, neutral: 0.0, format: { String(format: "%+.0f", $0) }, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
            RecipeSliderRow(title: "自然饱和度", value: $recipe.global.vibrance, range: -1.0...1.0, neutral: 0.0, format: signedPercent, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
            RecipeSliderRow(title: "饱和度", value: $recipe.global.saturation, range: -1.0...1.0, neutral: 0.0, format: signedPercent, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
        }
    }

    // MARK: - Split Tone Controls

    private var splitToneControls: some View {
        VStack(spacing: 14) {
            RecipeSliderRow(
                title: "阴影色相",
                value: $recipe.splitTone.shadowHue,
                range: 0.0...360.0,
                neutral: 0.0,
                swatchColor: Color(hue: recipe.splitTone.shadowHue / 360.0, saturation: max(0.35, recipe.splitTone.shadowSaturation), brightness: 0.85),
                format: { String(format: "%.0f°", $0) },
                onEditingBegan: onEditingBegan,
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(title: "阴影染色强度", value: $recipe.splitTone.shadowSaturation, range: 0.0...1.0, neutral: 0.0, format: unsignedPercent, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
            RecipeSliderRow(
                title: "高光色相",
                value: $recipe.splitTone.highlightHue,
                range: 0.0...360.0,
                neutral: 0.0,
                swatchColor: Color(hue: recipe.splitTone.highlightHue / 360.0, saturation: max(0.35, recipe.splitTone.highlightSaturation), brightness: 0.95),
                format: { String(format: "%.0f°", $0) },
                onEditingBegan: onEditingBegan,
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(title: "高光染色强度", value: $recipe.splitTone.highlightSaturation, range: 0.0...1.0, neutral: 0.0, format: unsignedPercent, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
            RecipeSliderRow(title: "冷暖平衡", value: $recipe.splitTone.balance, range: -1.0...1.0, neutral: 0.0, format: signedPercent, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
        }
    }

    // MARK: - Film Controls

    private var filmControls: some View {
        VStack(spacing: 14) {
            if recipe.film.lutID != nil {
                RecipeSliderRow(
                    title: "滤镜强度",
                    value: $recipe.film.lutIntensity,
                    range: 0.0...1.0,
                    neutral: 1.0,
                    format: unsignedPercent,
                    onEditingBegan: onEditingBegan,
                    onEditingEnded: onCommitChange
                )
            }
            RecipeSliderRow(title: "胶片颗粒", value: $recipe.film.grainAmount, range: 0.0...1.0, neutral: 0.0, format: unsignedPercent, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
            RecipeSliderRow(title: "颗粒粒径", value: $recipe.film.grainSize, range: 0.5...3.0, neutral: 1.0, format: { String(format: "%.2fx", $0) }, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
            RecipeSliderRow(title: "高光柔晕", value: $recipe.film.halationAmount, range: 0.0...1.0, neutral: 0.0, format: unsignedPercent, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
            RecipeSliderRow(title: "镜头暗角", value: $recipe.film.vignetteIntensity, range: 0.0...1.0, neutral: 0.0, format: unsignedPercent, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
        }
    }

    // MARK: - Local Masking Controls

    private var localControls: some View {
        VStack(spacing: 14) {
            if !hasSemanticMasks {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.orange)
                    Text("当前照片未识别出前景人物或主体，局部虚化与提亮仅在有前景主体时生效。")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.75))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            }

            RecipeSliderRow(title: "主体亮度", value: $recipe.local.subjectExposure, range: -2.0...2.0, neutral: 0.0, format: { String(format: "%+.2f EV", $0) }, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
            RecipeSliderRow(title: "主体暖度", value: $recipe.local.subjectWarmth, range: -1500.0...1500.0, neutral: 0.0, format: { String(format: "%+.0f K", $0) }, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
            RecipeSliderRow(title: "背景亮度", value: $recipe.local.backgroundExposure, range: -2.5...2.0, neutral: 0.0, format: { String(format: "%+.2f EV", $0) }, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
            RecipeSliderRow(
                title: "背景虚化",
                value: $recipe.local.backgroundBlurRadius,
                range: 0.0...30.0,
                neutral: 0.0,
                format: { $0 < 0.5 ? "关" : String(format: "%.0f%%", ($0 / 30.0) * 100.0) },
                onEditingBegan: onEditingBegan,
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(title: "天空亮度", value: $recipe.local.skyExposure, range: -2.5...2.0, neutral: 0.0, format: { String(format: "%+.2f EV", $0) }, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
            RecipeSliderRow(title: "天空色彩", value: $recipe.local.skySaturation, range: -1.0...1.0, neutral: 0.0, format: signedPercent, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
        }
    }

    // MARK: - Geometry Controls

    private var geometryControls: some View {
        VStack(spacing: 14) {
            aspectRatioStrip(presets: AspectRatioPreset.allCases)
            RecipeSliderRow(title: "水平拉直", value: $recipe.geometry.straightenDegrees, range: -45.0...45.0, neutral: 0.0, format: { String(format: "%+.1f°", $0) }, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
            RecipeSliderRow(title: "裁剪缩放", value: $recipe.geometry.cropScale, range: 0.25...1.0, neutral: 1.0, format: { String(format: "%.0f%%", $0 * 100.0) }, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
            RecipeSliderRow(title: "裁剪水平偏移", value: $recipe.geometry.cropCenterOffset.x, range: -0.5...0.5, neutral: 0.0, format: signedPercent, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
            RecipeSliderRow(title: "裁剪垂直偏移", value: $recipe.geometry.cropCenterOffset.y, range: -0.5...0.5, neutral: 0.0, format: signedPercent, onEditingBegan: onEditingBegan, onEditingEnded: onCommitChange)
        }
    }

    private func aspectRatioStrip(presets: [AspectRatioPreset]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("画幅比例")
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.75))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(presets, id: \.self) { ratio in
                        Button {
                            onEditingBegan?()
                            recipe.geometry.aspectRatio = ratio
                            onCommitChange?()
                        } label: {
                            Text(ratio == .original ? "原比例" : ratio.rawValue)
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(recipe.geometry.aspectRatio == ratio ? .black : .white)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(
                                    recipe.geometry.aspectRatio == ratio
                                        ? Color("AccentColor")
                                        : Color.white.opacity(0.10),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func resetCurrentSection() {
        switch selectedTab {
        case .global:
            recipe.global = .identity
        case .splitTone:
            recipe.splitTone = .identity
        case .film:
            recipe.film = .identity
        case .local:
            recipe.local = .identity
        case .geometry:
            recipe.geometry = .identity
        }
    }

    private func signedPercent(_ v: Double) -> String {
        String(format: "%+.0f", v * 100.0)
    }

    private func unsignedPercent(_ v: Double) -> String {
        String(format: "%.0f%%", v * 100.0)
    }
}

// MARK: - Individual Slider Row

private struct RecipeSliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let neutral: Double
    var swatchColor: Color? = nil
    let format: (Double) -> String
    let onEditingBegan: (() -> Void)?
    let onEditingEnded: (() -> Void)?

    private var isModified: Bool {
        abs(value - neutral) > 0.005
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                if let swatchColor {
                    Circle()
                        .fill(swatchColor)
                        .frame(width: 10, height: 10)
                        .overlay(Circle().strokeBorder(.white.opacity(0.4), lineWidth: 0.6))
                }
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(isModified ? .white : .white.opacity(0.72))

                Spacer()

                Text(format(value))
                    .font(.caption.monospacedDigit().weight(isModified ? .semibold : .regular))
                    .foregroundStyle(isModified ? Color("AccentColor") : .white.opacity(0.55))
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                onEditingBegan?()
                value = neutral
                onEditingEnded?()
            }

            Slider(value: $value, in: range) { editing in
                if editing {
                    onEditingBegan?()
                } else {
                    onEditingEnded?()
                }
            }
            .tint(Color("AccentColor"))
        }
    }
}
