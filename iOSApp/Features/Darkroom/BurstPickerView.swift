import LuminaCore
import SwiftUI
@preconcurrency import UIKit

/// Multi-photo burst selector powered by `DeepSeekClient.selectBestBurstShot`.
/// Highlights the AI-selected best shot with score badges, per-frame critiques,
/// and one-tap "Keep Best & Discard Rest" (saving to PhotoKit and opening Darkroom).
@MainActor
public struct BurstPickerView: View {
    public let frames: [CapturedPhoto]
    public let deepSeekClient: DeepSeekClient
    public let photoExporter: PhotoExportActor
    public let hasAPIKey: Bool
    public let onKeepWinner: (CapturedPhoto, String?) -> Void
    public let onDiscardAll: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var selectedIndex: Int = 0
    @State private var selectionResult: BurstSelectionResult?
    @State private var isAnalyzing: Bool = false
    @State private var isSaving: Bool = false
    @State private var userPreferenceNote: String = ""
    @State private var errorMessage: String?
    @State private var decodedThumbnails: [UUID: UIImage] = [:]

    private var boundedFrames: [CapturedPhoto] {
        Array(frames.prefix(6))
    }

    public init(
        frames: [CapturedPhoto],
        deepSeekClient: DeepSeekClient,
        photoExporter: PhotoExportActor = .shared,
        hasAPIKey: Bool = true,
        onKeepWinner: @escaping (CapturedPhoto, String?) -> Void,
        onDiscardAll: @escaping () -> Void
    ) {
        self.frames = frames
        self.deepSeekClient = deepSeekClient
        self.photoExporter = photoExporter
        self.hasAPIKey = hasAPIKey
        self.onKeepWinner = onKeepWinner
        self.onDiscardAll = onDiscardAll
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if boundedFrames.isEmpty {
                    ContentUnavailableView(
                        "暂无连拍照片",
                        systemImage: "square.stack.3d.down.right",
                        description: Text("长按快门或点击连拍按钮即可连拍 2–6 张照片，由 DeepSeek 自动挑选最佳一帧。")
                    )
                } else {
                    mainPreviewArea
                    aiCritiqueCard
                    filmstripSelector
                    actionFooter
                }
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("连拍 AI 挑片 (\(boundedFrames.count)张)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("全部放弃", role: .destructive) {
                        onDiscardAll()
                        dismiss()
                    }
                    .disabled(isSaving)
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await runAISelection() }
                    } label: {
                        Image(systemName: "sparkles")
                    }
                    .disabled(isAnalyzing || boundedFrames.count < 2 || !hasAPIKey)
                    .accessibilityLabel("重新 AI 挑片")
                }
            }
            .task {
                await decodeAllThumbnails()
                if hasAPIKey && boundedFrames.count >= 2 && selectionResult == nil {
                    await runAISelection()
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Large Selected Frame Preview

    private var mainPreviewArea: some View {
        let safeIndex = min(max(selectedIndex, 0), max(boundedFrames.count - 1, 0))
        let frame = boundedFrames[safeIndex]
        let ranking = rankingFor(index: safeIndex)
        let isAIBest = selectionResult?.bestIndex == safeIndex

        return ZStack(alignment: .topLeading) {
            Color.black

            if let image = imageFor(frame: frame) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView()
                    .tint(.white)
            }

            HStack(spacing: 8) {
                Text("#\(safeIndex + 1) / \(boundedFrames.count)")
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.65), in: Capsule())

                if isAIBest {
                    Label("AI 最佳推荐", systemImage: "crown.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color("AccentColor"), in: Capsule())
                }

                if let ranking {
                    Text("\(ranking.score)分")
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundStyle(ranking.score >= 85 ? .black : .white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            ranking.score >= 85
                                ? Color(red: 0.30, green: 0.88, blue: 0.56)
                                : Color.white.opacity(0.22),
                            in: Capsule()
                        )
                }

                Spacer()
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - AI Summary & Critique Banner

    private var aiCritiqueCard: some View {
        let safeIndex = min(max(selectedIndex, 0), max(boundedFrames.count - 1, 0))
        let ranking = rankingFor(index: safeIndex)

        return VStack(alignment: .leading, spacing: 8) {
            if isAnalyzing {
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(Color("AccentColor"))
                    Text("DeepSeek V4.1 Flash 正在对比合焦清晰度、眼神表情与构图…")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.9))
                }
            } else if let result = selectionResult {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(Color("AccentColor"))
                        .font(.callout)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(result.summary.isEmpty ? "已选出第 \(result.bestIndex + 1) 张作为最佳成片。" : result.summary)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                        if let note = ranking?.note, !note.isEmpty {
                            Text("当前第 \(safeIndex + 1) 张点评：\(note)")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.75))
                        }
                    }
                }
            } else if let errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } else if !hasAPIKey {
                HStack(spacing: 8) {
                    Image(systemName: "wifi.slash")
                        .foregroundStyle(.secondary)
                    Text("未配置 DeepSeek API Key：可手动滑动挑选最佳一帧。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // Optional preference refinement bar
            if hasAPIKey && boundedFrames.count >= 2 {
                HStack(spacing: 8) {
                    TextField("补充挑片偏好（如：优先看笑容自然）", text: $userPreferenceNote)
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        .submitLabel(.search)
                        .onSubmit {
                            Task { await runAISelection() }
                        }

                    Button("AI 挑片") {
                        Task { await runAISelection() }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color("AccentColor"), in: RoundedRectangle(cornerRadius: 10))
                    .disabled(isAnalyzing)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.10))
    }

    // MARK: - Filmstrip Thumbnails

    private var filmstripSelector: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(Array(boundedFrames.enumerated()), id: \.element.id) { index, frame in
                    let isSelected = selectedIndex == index
                    let isBest = selectionResult?.bestIndex == index
                    let score = rankingFor(index: index)?.score

                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            selectedIndex = index
                        }
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Group {
                                if let thumb = imageFor(frame: frame) {
                                    Image(uiImage: thumb)
                                        .resizable()
                                        .scaledToFill()
                                } else {
                                    Color(white: 0.18)
                                }
                            }
                            .frame(width: 72, height: 92)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? Color("AccentColor") : (isBest ? Color.green.opacity(0.8) : Color.white.opacity(0.18)),
                                        lineWidth: isSelected ? 2.5 : (isBest ? 1.5 : 0.8)
                                    )
                            )

                            if isBest {
                                Image(systemName: "crown.fill")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.black)
                                    .padding(4)
                                    .background(Color("AccentColor"), in: Circle())
                                    .offset(x: -4, y: 4)
                            }

                            VStack {
                                Spacer()
                                HStack(spacing: 3) {
                                    Text("#\(index + 1)")
                                    if let score {
                                        Text("\(score)")
                                            .foregroundStyle(Color("AccentColor"))
                                    }
                                }
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.black.opacity(0.7), in: Capsule())
                                .padding(.bottom, 4)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(Color(white: 0.06))
    }

    // MARK: - Bottom Action Footer

    private var actionFooter: some View {
        let bestIdx = selectionResult?.bestIndex ?? selectedIndex
        let safeSelected = min(max(selectedIndex, 0), boundedFrames.count - 1)
        let safeBest = min(max(bestIdx, 0), boundedFrames.count - 1)

        return HStack(spacing: 10) {
            if selectionResult != nil && safeSelected != safeBest {
                Button {
                    Task { await commitSelection(index: safeSelected) }
                } label: {
                    Text("保留当前 #\(safeSelected + 1)")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.bordered)
                .disabled(isSaving)
            }

            Button {
                Task { await commitSelection(index: selectionResult != nil ? safeBest : safeSelected) }
            } label: {
                HStack(spacing: 6) {
                    if isSaving {
                        ProgressView()
                            .tint(.black)
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                    }
                    Text(selectionResult != nil ? "保留 AI 最佳 (#\(safeBest + 1)) · 丢弃其余" : "保留第 #\(safeSelected + 1) 张 · 丢弃其余")
                        .font(.subheadline.weight(.bold))
                }
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Color("AccentColor"), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(isSaving)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color(white: 0.06))
    }

    // MARK: - Logic

    private func rankingFor(index: Int) -> BurstShotRanking? {
        selectionResult?.rankings.first { $0.index == index }
    }

    private func imageFor(frame: CapturedPhoto) -> UIImage? {
        if let cached = decodedThumbnails[frame.id] {
            return cached
        }
        if let cg = frame.previewCGImage {
            return UIImage(cgImage: cg)
        }
        return nil
    }

    private func decodeAllThumbnails() async {
        for frame in boundedFrames {
            if let cg = frame.previewCGImage {
                decodedThumbnails[frame.id] = UIImage(cgImage: cg)
                continue
            }
            let data = frame.imageData
            let decoded: UIImage? = await Task.detached(priority: .userInitiated) {
                UIImage(data: data)
            }.value
            if let decoded {
                decodedThumbnails[frame.id] = decoded
            }
        }
    }

    private func runAISelection() async {
        guard boundedFrames.count >= 2 else { return }
        isAnalyzing = true
        errorMessage = nil
        defer { isAnalyzing = false }

        let imageDatas = boundedFrames.map(\.imageData)
        let intent = userPreferenceNote.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            let result = try await deepSeekClient.selectBestBurstShot(
                images: imageDatas,
                userIntent: intent.isEmpty ? nil : intent
            )
            selectionResult = result
            withAnimation(.snappy) {
                selectedIndex = min(max(result.bestIndex, 0), boundedFrames.count - 1)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func commitSelection(index: Int) async {
        guard boundedFrames.indices.contains(index) else { return }
        let winner = boundedFrames[index]
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }

        var savedLocalID: String?
        do {
            let exported = try await photoExporter.saveCapturedPhoto(winner)
            savedLocalID = exported.phAssetLocalID
        } catch {
            // Still allow proceeding into Darkroom even if PhotoKit permission is denied.
            errorMessage = error.localizedDescription
        }

        onKeepWinner(winner, savedLocalID)
        dismiss()
    }
}
