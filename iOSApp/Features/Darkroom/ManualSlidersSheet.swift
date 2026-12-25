import LuminaCore
import SwiftUI

/// Professional grouped manual adjustment sheet two-way bound directly to `ColorRecipe`.
/// Any AI-generated darkroom recipe can be refined down to individual parameters at any time.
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
    public let onCommitChange: (() -> Void)?

    @State private var selectedTab: SectionTab = .global

    public init(
        recipe: Binding<ColorRecipe>,
        hasSemanticMasks: Bool = true,
        onCommitChange: (() -> Void)? = nil
    ) {
        self._recipe = recipe
        self.hasSemanticMasks = hasSemanticMasks
        self.onCommitChange = onCommitChange
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Section selector strip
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
                            .padding(.vertical, 7)
                            .background(
                                selectedTab == tab ? Color("AccentColor") : Color.white.opacity(0.10),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }

            Divider()
                .overlay(Color.white.opacity(0.12))

            // Active parameter group
            ScrollView {
                VStack(spacing: 16) {
                    sectionHeader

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
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
        }
        .background(Color(white: 0.08))
        .preferredColorScheme(.dark)
    }

    // MARK: - Section Header

    private var sectionHeader: some View {
        HStack {
            Text(selectedTab.rawValue)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
            Spacer()
            Button("重置本组") {
                resetCurrentSection()
                onCommitChange?()
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(Color("AccentColor"))

            Button("全部归零") {
                recipe = ColorRecipe(
                    styleName: "原图",
                    explanation: "已手动重置所有参数"
                )
                onCommitChange?()
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.white.opacity(0.65))
            .padding(.leading, 10)
        }
    }

    // MARK: - Global Controls

    private var globalControls: some View {
        VStack(spacing: 14) {
            RecipeSliderRow(
                title: "曝光",
                value: $recipe.global.exposure,
                range: -3.0...3.0,
                neutral: 0.0,
                format: { String(format: "%+.2f EV", $0) },
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "对比度",
                value: $recipe.global.contrast,
                range: 0.5...1.75,
                neutral: 1.0,
                format: { String(format: "%.2fx", $0) },
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "高光",
                value: $recipe.global.highlights,
                range: -1.0...1.0,
                neutral: 0.0,
                format: signedPercent,
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "阴影",
                value: $recipe.global.shadows,
                range: -1.0...1.0,
                neutral: 0.0,
                format: signedPercent,
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "黑色色阶",
                value: $recipe.global.blacks,
                range: -0.5...0.5,
                neutral: 0.0,
                format: signedPercent,
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "白色色阶",
                value: $recipe.global.whites,
                range: -0.5...0.5,
                neutral: 0.0,
                format: signedPercent,
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "色温偏移",
                value: $recipe.global.temperatureDelta,
                range: -3000.0...3000.0,
                neutral: 0.0,
                format: { String(format: "%+.0f K", $0) },
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "色调偏移",
                value: $recipe.global.tintDelta,
                range: -100.0...100.0,
                neutral: 0.0,
                format: { String(format: "%+.0f", $0) },
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "自然饱和度",
                value: $recipe.global.vibrance,
                range: -1.0...1.0,
                neutral: 0.0,
                format: signedPercent,
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "饱和度",
                value: $recipe.global.saturation,
                range: -1.0...1.0,
                neutral: 0.0,
                format: signedPercent,
                onEditingEnded: onCommitChange
            )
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
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "阴影染色强度",
                value: $recipe.splitTone.shadowSaturation,
                range: 0.0...1.0,
                neutral: 0.0,
                format: unsignedPercent,
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "高光色相",
                value: $recipe.splitTone.highlightHue,
                range: 0.0...360.0,
                neutral: 0.0,
                swatchColor: Color(hue: recipe.splitTone.highlightHue / 360.0, saturation: max(0.35, recipe.splitTone.highlightSaturation), brightness: 0.95),
                format: { String(format: "%.0f°", $0) },
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "高光染色强度",
                value: $recipe.splitTone.highlightSaturation,
                range: 0.0...1.0,
                neutral: 0.0,
                format: unsignedPercent,
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "冷暖平衡",
                value: $recipe.splitTone.balance,
                range: -1.0...1.0,
                neutral: 0.0,
                format: signedPercent,
                onEditingEnded: onCommitChange
            )
        }
    }

    // MARK: - Film Controls

    private var filmControls: some View {
        VStack(spacing: 14) {
            RecipeSliderRow(
                title: "胶片颗粒",
                value: $recipe.film.grainAmount,
                range: 0.0...1.0,
                neutral: 0.0,
                format: unsignedPercent,
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "颗粒粒径",
                value: $recipe.film.grainSize,
                range: 0.5...3.0,
                neutral: 1.0,
                format: { String(format: "%.2fx", $0) },
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "黑柔光晕 (Halation)",
                value: $recipe.film.halationAmount,
                range: 0.0...1.0,
                neutral: 0.0,
                format: unsignedPercent,
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "镜头暗角",
                value: $recipe.film.vignetteIntensity,
                range: 0.0...1.0,
                neutral: 0.0,
                format: unsignedPercent,
                onEditingEnded: onCommitChange
            )
        }
    }

    // MARK: - Local Masking Controls

    private var localControls: some View {
        VStack(spacing: 14) {
            if !hasSemanticMasks {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.orange)
                    Text("当前照片未检测到人像/主体遮罩，局部调光仅在可用语义遮罩存在时生效。")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.75))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            }

            RecipeSliderRow(
                title: "主体曝光",
                value: $recipe.local.subjectExposure,
                range: -2.0...2.0,
                neutral: 0.0,
                format: { String(format: "%+.2f EV", $0) },
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "主体暖度",
                value: $recipe.local.subjectWarmth,
                range: -1500.0...1500.0,
                neutral: 0.0,
                format: { String(format: "%+.0f K", $0) },
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "背景曝光",
                value: $recipe.local.backgroundExposure,
                range: -2.5...2.0,
                neutral: 0.0,
                format: { String(format: "%+.2f EV", $0) },
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "虚拟景深虚化",
                value: $recipe.local.backgroundBlurRadius,
                range: 0.0...30.0,
                neutral: 0.0,
                format: { String(format: "%.1f px", $0) },
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "天空曝光",
                value: $recipe.local.skyExposure,
                range: -2.5...2.0,
                neutral: 0.0,
                format: { String(format: "%+.2f EV", $0) },
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "天空饱和度",
                value: $recipe.local.skySaturation,
                range: -1.0...1.0,
                neutral: 0.0,
                format: signedPercent,
                onEditingEnded: onCommitChange
            )
        }
    }

    // MARK: - Geometry Controls

    private var geometryControls: some View {
        VStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("画幅比例")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.75))

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(AspectRatioPreset.allCases, id: \.self) { ratio in
                            Button {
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

            RecipeSliderRow(
                title: "水平拉直",
                value: $recipe.geometry.straightenDegrees,
                range: -45.0...45.0,
                neutral: 0.0,
                format: { String(format: "%+.1f°", $0) },
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "裁剪缩放",
                value: $recipe.geometry.cropScale,
                range: 0.25...1.0,
                neutral: 1.0,
                format: { String(format: "%.0f%%", $0 * 100.0) },
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "裁剪水平偏移",
                value: $recipe.geometry.cropCenterOffset.x,
                range: -0.5...0.5,
                neutral: 0.0,
                format: signedPercent,
                onEditingEnded: onCommitChange
            )
            RecipeSliderRow(
                title: "裁剪垂直偏移",
                value: $recipe.geometry.cropCenterOffset.y,
                range: -0.5...0.5,
                neutral: 0.0,
                format: signedPercent,
                onEditingEnded: onCommitChange
            )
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
                value = neutral
                onEditingEnded?()
            }

            Slider(value: $value, in: range) { editing in
                if !editing {
                    onEditingEnded?()
                }
            }
            .tint(Color("AccentColor"))
        }
    }
}
