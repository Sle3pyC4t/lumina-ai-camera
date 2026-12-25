import LuminaCore
import SwiftUI
@preconcurrency import UIKit

/// V3.0 Flagship Silver-Halide Master Lightbox (`一拍三境 · 大师印相灯箱`):
///
/// Displays 3 radically distinct AI-curated master print interpretations side-by-side in a
/// tactile museum-matted horizontal pager, each rendered directly from Darkroom's already-materialized
/// `1800px` working image + `SemanticMasks` via `GradingEngine.renderPreview` (zero 48MP re-demosaic!).
@MainActor
public struct MasterContactSheetView: View {
    public let variants: [MasterPrintVariant]
    public let curatorNote: String
    public let renderedImages: [String: UIImage]
    public let isRendering: Bool
    public let isExporting: Bool
    public let feedbackToast: String?
    public let errorMessage: String?
    public let onDismissError: (() -> Void)?
    public let onSelectVariant: (MasterPrintVariant) -> Void
    public let onExportVariant: (MasterPrintVariant) -> Void
    public let onRegenerate: (() -> Void)?
    public let onDismiss: () -> Void

    @State private var selectedVariantID: String?

    public init(
        variants: [MasterPrintVariant],
        curatorNote: String,
        renderedImages: [String: UIImage],
        isRendering: Bool = false,
        isExporting: Bool = false,
        feedbackToast: String? = nil,
        errorMessage: String? = nil,
        onDismissError: (() -> Void)? = nil,
        onSelectVariant: @escaping (MasterPrintVariant) -> Void,
        onExportVariant: @escaping (MasterPrintVariant) -> Void,
        onRegenerate: (() -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.variants = variants
        self.curatorNote = curatorNote
        self.renderedImages = renderedImages
        self.isRendering = isRendering
        self.isExporting = isExporting
        self.feedbackToast = feedbackToast
        self.errorMessage = errorMessage
        self.onDismissError = onDismissError
        self.onSelectVariant = onSelectVariant
        self.onExportVariant = onExportVariant
        self.onRegenerate = onRegenerate
        self.onDismiss = onDismiss
        _selectedVariantID = State(initialValue: variants.first?.id)
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                // Darkroom lightbox charcoal backdrop
                Color(white: 0.05).ignoresSafeArea()

                VStack(spacing: 12) {
                    if !curatorNote.isEmpty {
                        HStack(spacing: 7) {
                            Image(systemName: "sparkles")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color("AccentColor"))
                            Text(curatorNote)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white.opacity(0.84))
                                .lineLimit(2)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.7)
                        )
                        .padding(.horizontal, 16)
                    }

                    if let feedbackToast, !feedbackToast.isEmpty {
                        Text(feedbackToast)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(Color(red: 0.28, green: 0.90, blue: 0.56), in: Capsule())
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    if let errorMessage, !errorMessage.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption2)
                                .foregroundStyle(.white)
                            Text(errorMessage)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                            Spacer(minLength: 0)
                            if let onDismissError {
                                Button(action: onDismissError) {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.88))
                                        .frame(width: 32, height: 32)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("关闭错误提示")
                            }
                        }
                        .padding(.leading, 12)
                        .padding(.trailing, 4)
                        .padding(.vertical, 5)
                        .background(Color.red.opacity(0.88), in: Capsule())
                        .padding(.horizontal, 16)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    if variants.isEmpty || (isRendering && renderedImages.isEmpty) {
                        Spacer()
                        VStack(spacing: 12) {
                            ProgressView()
                                .tint(Color("AccentColor"))
                                .scaleEffect(1.15)
                            Text("正在暗房洗出三张大师样片…")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.86))
                        }
                        Spacer()
                    } else {
                        TabView(selection: Binding(
                            get: { selectedVariantID ?? variants.first?.id ?? "" },
                            set: { selectedVariantID = $0 }
                        )) {
                            ForEach(Array(variants.enumerated()), id: \.element.id) { index, variant in
                                masterPrintCard(variant: variant, index: index, total: variants.count)
                                    .tag(variant.id)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 4)
                            }
                        }
                        .tabViewStyle(.page(indexDisplayMode: .never))

                        // Tactile film-frame selector strip
                        HStack(spacing: 10) {
                            ForEach(Array(variants.enumerated()), id: \.element.id) { idx, variant in
                                let isCurrent = (selectedVariantID ?? variants.first?.id) == variant.id
                                Button {
                                    withAnimation(.snappy(duration: 0.24)) {
                                        selectedVariantID = variant.id
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        Text("0\(idx + 1)")
                                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                        Text(variant.aspectBadge)
                                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    }
                                    .foregroundStyle(isCurrent ? .black : .white.opacity(0.74))
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(
                                        isCurrent ? Color("AccentColor") : Color.white.opacity(0.10),
                                        in: Capsule()
                                    )
                                    .frame(minHeight: 36)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.bottom, 10)
                    }
                }
                .padding(.top, 6)
            }
            .navigationTitle("一拍三境 · 大师印相")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("返回") {
                        onDismiss()
                    }
                    .foregroundStyle(.white.opacity(0.9))
                }

                if let onRegenerate {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            onRegenerate()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.caption.weight(.semibold))
                                Text("重洗")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(Color("AccentColor"))
                        }
                        .disabled(isRendering || isExporting)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: variants) { _, updated in
            if let current = selectedVariantID, updated.contains(where: { $0.id == current }) {
                return
            }
            selectedVariantID = updated.first?.id
        }
    }

    // MARK: - Silver-Halide Museum Matted Print Card

    private func masterPrintCard(variant: MasterPrintVariant, index: Int, total: Int) -> some View {
        VStack(spacing: 12) {
            // Matted archival print container
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(red: 0.10, green: 0.10, blue: 0.105))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
                    )

                VStack(spacing: 8) {
                    // Subtle contact-sheet header perforation strip
                    HStack {
                        Text("LUMINA MASTER PRINT · 0\(index + 1)/0\(total)")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color("AccentColor").opacity(0.85))
                        Spacer()
                        Text(variant.aspectBadge)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.86))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.12), in: Capsule())
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 10)

                    // Matted print canvas
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.black)

                        if let image = renderedImages[variant.id] {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .padding(8)
                                .shadow(color: .black.opacity(0.65), radius: 10, y: 4)
                        } else {
                            VStack(spacing: 8) {
                                ProgressView()
                                    .tint(Color("AccentColor"))
                                Text("暗房显影中…")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.65))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 10)

                    // Poetic title & subtitle
                    VStack(alignment: .leading, spacing: 3) {
                        Text(variant.title)
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if !variant.subtitle.isEmpty {
                            Text(variant.subtitle)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.72))
                                .lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Action row: `选用此境` (load into Darkroom) + `无损保存` (48MP lossless export)
            HStack(spacing: 10) {
                Button {
                    onSelectVariant(variant)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.subheadline.weight(.bold))
                        Text("选用此境")
                            .font(.subheadline.weight(.bold))
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 46)
                    .background(Color("AccentColor"), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isExporting)

                Button {
                    onExportVariant(variant)
                } label: {
                    HStack(spacing: 6) {
                        if isExporting {
                            ProgressView()
                                .scaleEffect(0.8)
                                .tint(.white)
                        } else {
                            Image(systemName: "square.and.arrow.down")
                                .font(.subheadline.weight(.semibold))
                        }
                        Text("无损保存")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 46)
                    .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.9)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isExporting)
            }
        }
    }
}
