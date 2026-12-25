import LuminaCore
import SwiftUI
@preconcurrency import UIKit

/// Multi-photo burst selector with responsive Portrait & Landscape layouts:
/// - Syncs `AppSettings` before calling DeepSeek (P2-5).
/// - Uses upright pre-baked `CapturedPhoto.previewCGImage` (P1-4).
/// - Landscape side-by-side layout (56% preview / 44% critique + strip + footer) so preview is never crushed.
/// - Safe export handling: NEVER dismisses or discards burst photos when saving fails (with 1-tap Settings recovery).
@MainActor
public struct BurstPickerView: View {
    public let frames: [CapturedPhoto]
    @ObservedObject public var settings: AppSettings
    public let deepSeekClient: DeepSeekClient
    public let photoExporter: PhotoExportActor
    public let onKeepWinner: (CapturedPhoto, String?) -> Void
    public let onDiscardAll: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var selectedIndex: Int = 0
    @State private var selectionResult: BurstSelectionResult?
    @State private var isAnalyzing: Bool = false
    @State private var isSaving: Bool = false
    @State private var showPreferenceField: Bool = false
    @State private var userPreferenceNote: String = ""
    @State private var showDiscardConfirmation: Bool = false
    @State private var showPhotosPermissionAlert: Bool = false
    @State private var errorMessage: String?
    @State private var decodedThumbnails: [UUID: UIImage] = [:]

    private var boundedFrames: [CapturedPhoto] {
        Array(frames.prefix(6))
    }

    public init(
        frames: [CapturedPhoto],
        settings: AppSettings,
        deepSeekClient: DeepSeekClient,
        photoExporter: PhotoExportActor = .shared,
        onKeepWinner: @escaping (CapturedPhoto, String?) -> Void,
        onDiscardAll: @escaping () -> Void
    ) {
        self.frames = frames
        self.settings = settings
        self.deepSeekClient = deepSeekClient
        self.photoExporter = photoExporter
        self.onKeepWinner = onKeepWinner
        self.onDiscardAll = onDiscardAll
    }

    public var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let isLandscape = proxy.size.width > proxy.size.height
                if boundedFrames.isEmpty {
                    ContentUnavailableView(
                        "暂无连拍照片",
                        systemImage: "square.stack.3d.down.right",
                        description: Text("按住快门即可连拍一组照片，AI 会自动帮你挑出最好看的一张。")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if isLandscape {
                    HStack(spacing: 0) {
                        mainPreviewArea
                            .frame(width: max(260, proxy.size.width * 0.56))

                        Rectangle()
                            .fill(Color.white.opacity(0.12))
                            .frame(width: 0.8)

                        VStack(spacing: 0) {
                            ScrollView {
                                aiCritiqueCard
                            }
                            .frame(maxHeight: .infinity)

                            Divider().overlay(Color.white.opacity(0.10))

                            filmstripSelector(compact: true)
                            actionFooter
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(white: 0.06))
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                } else {
                    VStack(spacing: 0) {
                        mainPreviewArea
                        aiCritiqueCard
                        filmstripSelector(compact: false)
                        actionFooter
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("连拍挑片 (\(boundedFrames.count)张)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("放弃", role: .destructive) {
                        showDiscardConfirmation = true
                    }
                    .disabled(isSaving)
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await runAISelection() }
                    } label: {
                        Image(systemName: "sparkles")
                    }
                    .disabled(isAnalyzing || boundedFrames.count < 2 || !settings.hasAPIKey)
                    .accessibilityLabel("重新 AI 挑片")
                }
            }
            .confirmationDialog(
                "确定放弃这 \(boundedFrames.count) 张连拍照片吗？",
                isPresented: $showDiscardConfirmation,
                titleVisibility: .visible
            ) {
                Button("全部放弃", role: .destructive) {
                    onDiscardAll()
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            }
            .alert("需要相册保存权限", isPresented: $showPhotosPermissionAlert) {
                Button("去系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("未获得系统相册写入权限，连拍照片已保留，请在「设置 → Lumina → 照片」中允许添加后重试保存。")
            }
            .task {
                await decodeAllThumbnails()
                if settings.hasAPIKey && boundedFrames.count >= 2 && selectionResult == nil {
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
                Text("第 \(safeIndex + 1) / \(boundedFrames.count) 张")
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.68), in: Capsule())

                if isAIBest {
                    Label("最推荐这张", systemImage: "crown.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color("AccentColor"), in: Capsule())
                }

                Spacer()
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - AI Summary Banner

    private var aiCritiqueCard: some View {
        let safeIndex = min(max(selectedIndex, 0), max(boundedFrames.count - 1, 0))
        let ranking = rankingFor(index: safeIndex)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                if isAnalyzing {
                    ProgressView()
                        .tint(Color("AccentColor"))
                    Text("正在帮你挑最好看的一张…")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.92))
                } else if let result = selectionResult {
                    Image(systemName: "sparkles")
                        .foregroundStyle(Color("AccentColor"))
                        .font(.callout)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(result.summary.isEmpty ? "第 \(result.bestIndex + 1) 张整体最自然清晰。" : result.summary)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                        if let note = ranking?.note, !note.isEmpty {
                            Text("第 \(safeIndex + 1) 张：\(note)")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.72))
                        }
                    }
                } else if let errorMessage {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if !settings.hasAPIKey {
                    Image(systemName: "hand.tap")
                        .foregroundStyle(.secondary)
                    Text("滑动缩略图，挑出你最满意的一张。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                if settings.hasAPIKey && boundedFrames.count >= 2 && !isAnalyzing {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            showPreferenceField.toggle()
                        }
                    } label: {
                        Text(showPreferenceField ? "收起" : "补充偏好")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color("AccentColor"))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.08), in: Capsule())
                            .frame(minHeight: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if let errorMessage, selectionResult != nil {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            if showPreferenceField && settings.hasAPIKey && boundedFrames.count >= 2 {
                HStack(spacing: 8) {
                    TextField("比如：优先选笑容最自然的", text: $userPreferenceNote)
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        .submitLabel(.search)
                        .onSubmit {
                            Task { await runAISelection() }
                        }

                    Button("重挑") {
                        Task { await runAISelection() }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color("AccentColor"), in: RoundedRectangle(cornerRadius: 10))
                    .disabled(isAnalyzing)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.10))
    }

    // MARK: - Filmstrip Thumbnails

    private func filmstripSelector(compact: Bool) -> some View {
        let thumbW: CGFloat = compact ? 58 : 72
        let thumbH: CGFloat = compact ? 70 : 92

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(Array(boundedFrames.enumerated()), id: \.element.id) { index, frame in
                    let isSelected = selectedIndex == index
                    let isBest = selectionResult?.bestIndex == index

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
                            .frame(width: thumbW, height: thumbH)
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
                                Text("#\(index + 1)")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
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
            .padding(.vertical, compact ? 8 : 10)
        }
        .background(Color(white: 0.06))
    }

    // MARK: - Bottom Action Footer

    private var actionFooter: some View {
        let bestIdx = selectionResult?.bestIndex ?? selectedIndex
        let safeSelected = min(max(selectedIndex, 0), boundedFrames.count - 1)
        let safeBest = min(max(bestIdx, 0), boundedFrames.count - 1)
        let primaryTitle: String = {
            guard selectionResult != nil else {
                return "就留这张 (#\(safeSelected + 1))"
            }
            if safeSelected == safeBest {
                return "就留这张（推荐 #\(safeBest + 1)）"
            }
            return "留推荐 #\(safeBest + 1)"
        }()

        return HStack(spacing: 10) {
            if selectionResult != nil && safeSelected != safeBest {
                Button {
                    Task { await commitSelection(index: safeSelected) }
                } label: {
                    Text("留第 \(safeSelected + 1) 张")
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
                    Text(primaryTitle)
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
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
        .padding(.vertical, 10)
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

        await settings.syncClient(deepSeekClient)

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

        do {
            let exported = try await photoExporter.saveCapturedPhoto(winner)
            onKeepWinner(winner, exported.phAssetLocalID)
            dismiss()
        } catch let exportError as PhotoExportError {
            if case .photoLibraryUnauthorized = exportError {
                showPhotosPermissionAlert = true
            }
            errorMessage = exportError.localizedDescription
            // Never call onKeepWinner or dismiss() on export failure — preserves all burst photos safely!
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
