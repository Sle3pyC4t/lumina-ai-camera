@preconcurrency import CoreImage
import LuminaCore
@preconcurrency import PhotosUI
import SwiftUI
@preconcurrency import UIKit

/// V3.0 Look DNA Compiler Sheet (`偷光偷色 · 电影 DNA 引擎`):
///
/// Lets the user pick ANY movie still or favorite reference photograph via native `PhotosPicker`,
/// deconstructs its light & color chemistry via DeepSeek Vision (`extractFilmDNA`), compiles a real
/// 33×33×33 Display P3 3D LUT in `<12ms` (`FilmLUTEngine.compileAndRegisterFilmDNA`), previews the
/// extracted private film stock card (3 shadow/midtone/highlight swatches + poetic name + usage note),
/// and loads it straight onto the 60fps viewfinder with one tap (`装卷开拍`).
@MainActor
public struct FilmDNAExtractorSheet: View {
    @ObservedObject public var settings: AppSettings
    @ObservedObject public var persistenceStore: LuminaPersistenceStore
    public let deepSeekClient: DeepSeekClient
    public let samplePreviewImage: UIImage?
    public let onOpenSettings: (() -> Void)?
    public let onLoadFilmRoll: (UserPresetDTO) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var pickedItem: PhotosPickerItem?
    @State private var referenceThumbnail: UIImage?
    @State private var referenceJPEGData: Data?
    @State private var extractedDNA: FilmDNARecipe?
    @State private var gradedSamplePreview: UIImage?
    @State private var isExtracting: Bool = false
    @State private var extractionGeneration: UInt64 = 0
    @State private var errorMessage: String?
    @State private var scanPhase: Bool = false
    @State private var extractionTask: Task<Void, Never>?

    public init(
        settings: AppSettings,
        persistenceStore: LuminaPersistenceStore,
        deepSeekClient: DeepSeekClient,
        samplePreviewImage: UIImage? = nil,
        onOpenSettings: (() -> Void)? = nil,
        onLoadFilmRoll: @escaping (UserPresetDTO) -> Void
    ) {
        self.settings = settings
        self.persistenceStore = persistenceStore
        self.deepSeekClient = deepSeekClient
        self.samplePreviewImage = samplePreviewImage
        self.onOpenSettings = onOpenSettings
        self.onLoadFilmRoll = onLoadFilmRoll
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                Color(white: 0.05).ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 18) {
                        if !settings.hasAPIKey {
                            missingKeyCard
                        }

                        if let dna = extractedDNA {
                            extractedFilmRollCard(dna)
                        } else if isExtracting {
                            analyzingSpectrumCard
                        } else {
                            referencePickerHeroCard
                        }

                        if let errorMessage {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                Text(errorMessage)
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.9))
                                Spacer(minLength: 0)
                            }
                            .padding(12)
                            .background(Color.red.opacity(0.22), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.red.opacity(0.45), lineWidth: 0.8)
                            )
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("偷光偷色 · 电影 DNA")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        extractionTask?.cancel()
                        dismiss()
                    }
                }
            }
            .onChange(of: pickedItem) { _, newItem in
                guard let newItem else { return }
                startExtraction(from: newItem)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active {
                    extractionGeneration &+= 1
                    extractionTask?.cancel()
                    extractionTask = nil
                    isExtracting = false
                }
            }
            .onDisappear {
                extractionGeneration &+= 1
                extractionTask?.cancel()
                extractionTask = nil
                isExtracting = false
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Empty Picker Hero Card

    private var referencePickerHeroCard: some View {
        VStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.08, green: 0.24, blue: 0.30),
                                Color(red: 0.16, green: 0.14, blue: 0.18),
                                Color(red: 0.34, green: 0.22, blue: 0.10)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(height: 186)
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(Color("AccentColor").opacity(0.42), lineWidth: 1.0)
                    )

                VStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Color.black.opacity(0.45))
                            .frame(width: 62, height: 62)
                        Image(systemName: "film.stack")
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(Color("AccentColor"))
                    }

                    VStack(spacing: 4) {
                        Text("把喜欢的剧照炼成你的专属胶片卷")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                        Text("提取暗部、肤色、高光与光晕 DNA，编译为永久离线 60fps 胶片")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.75))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                    }
                }
            }

            PhotosPicker(selection: $pickedItem, matching: .images, photoLibrary: .shared()) {
                HStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.subheadline.weight(.bold))
                    Text("从相册选择参考剧照")
                        .font(.subheadline.weight(.bold))
                }
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 50)
                .background(Color("AccentColor"), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!settings.hasAPIKey)
            .opacity(settings.hasAPIKey ? 1.0 : 0.45)
        }
    }

    // MARK: - Optical Spectrum Scanning State

    private var analyzingSpectrumCard: some View {
        VStack(spacing: 16) {
            ZStack {
                if let thumb = referenceThumbnail {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                        .frame(height: 220)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(Color.black.opacity(0.38).clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)))
                } else {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .frame(height: 220)
                }

                // Subtle optical scanning beam
                GeometryReader { geo in
                    Rectangle()
                        .fill(
                            LinearGradient(
                                colors: [.clear, Color("AccentColor").opacity(0.75), .clear],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(height: 44)
                        .offset(y: scanPhase ? max(0, geo.size.height - 44) : 0)
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .allowsHitTesting(false)

                VStack(spacing: 10) {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(Color("AccentColor"))
                        .scaleEffect(1.15)
                    Text("正在解析光影 DNA…")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                    Text("读取暗部色调、高光柔肩与胶片颗粒特征")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.76))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .frame(height: 220)
            .onAppear {
                scanPhase = false
                withAnimation(.easeInOut(duration: 1.35).repeatForever(autoreverses: true)) {
                    scanPhase = true
                }
            }
            .onDisappear {
                scanPhase = false
            }
        }
    }

    // MARK: - Extracted Private Film Roll Card

    private func extractedFilmRollCard(_ dna: FilmDNARecipe) -> some View {
        let clamped = dna.clamped()
        return VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 14) {
                // Header tag
                HStack {
                    Text("LUMINA PRIVATE FILM STOCK")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color("AccentColor"))
                    Spacer()
                    if clamped.isMonochrome {
                        Text("银盐黑白")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.14), in: Capsule())
                    } else if let intent = clamped.preferredOpticalIntent {
                        Text(intent.displayLabel)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color("AccentColor"), in: Capsule())
                    }
                }

                // Reference still + live compiled-LUT sample side-by-side when available
                HStack(spacing: 10) {
                    if let refImg = referenceThumbnail {
                        VStack(spacing: 4) {
                            Image(uiImage: refImg)
                                .resizable()
                                .scaledToFill()
                                .frame(height: 132)
                                .frame(maxWidth: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            Text("参考剧照")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.white.opacity(0.60))
                        }
                    }

                    if let graded = gradedSamplePreview {
                        VStack(spacing: 4) {
                            Image(uiImage: graded)
                                .resizable()
                                .scaledToFill()
                                .frame(height: 132)
                                .frame(maxWidth: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(Color("AccentColor").opacity(0.75), lineWidth: 1.2)
                                )
                            Text("胶片直出预览")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Color("AccentColor"))
                        }
                    }
                }

                // 3 Shadow / Midtone / Highlight Color DNA Swatches
                HStack(spacing: 8) {
                    let labels = ["暗部", "中灰", "高光"]
                    ForEach(Array(clamped.swatches.prefix(3).enumerated()), id: \.offset) { idx, swatch in
                        let c = swatch.clamped()
                        VStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color(red: c.r, green: c.g, blue: c.b))
                                .frame(height: 36)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.8)
                                )
                            Text(idx < labels.count ? labels[idx] : "色调")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.white.opacity(0.65))
                        }
                    }
                }

                // Evocative name + usage note
                VStack(alignment: .leading, spacing: 4) {
                    Text(clamped.name)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                    if !clamped.usageNote.isEmpty {
                        Text(clamped.usageNote)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.76))
                    }
                }
            }
            .padding(16)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color("AccentColor").opacity(0.55), lineWidth: 1.0)
            )

            // Primary CTA: `装卷开拍` (saves DNA preset + fires Leica film-roll detent + loads live on viewfinder!)
            Button {
                installFilmRollAndShoot(clamped)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "camera.aperture")
                        .font(.subheadline.weight(.bold))
                    Text("装卷开拍")
                        .font(.headline.weight(.bold))
                }
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 52)
                .background(Color("AccentColor"), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Secondary CTA: pick another still
            PhotosPicker(selection: $pickedItem, matching: .images, photoLibrary: .shared()) {
                Text("换一张剧照重新提取")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.80))
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var missingKeyCard: some View {
        HStack(spacing: 10) {
            Image(systemName: "key.fill")
                .foregroundStyle(Color("AccentColor"))
            Text("配置 AI 密钥后即可提取任意剧照的电影 DNA")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.9))
            Spacer(minLength: 4)
            if let onOpenSettings {
                Button("去设置") {
                    onOpenSettings()
                    dismiss()
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(.black)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color("AccentColor"), in: Capsule())
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Extraction & Compilation Pipeline

    private func startExtraction(from item: PhotosPickerItem) {
        extractionTask?.cancel()
        extractionGeneration &+= 1
        let myGen = extractionGeneration
        pickedItem = nil

        guard settings.hasAPIKey else {
            errorMessage = "请先在设置中填写 DeepSeek AI 密钥。"
            return
        }

        errorMessage = nil
        extractedDNA = nil
        gradedSamplePreview = nil
        isExtracting = true

        let client = deepSeekClient
        let sampleCG = samplePreviewImage?.cgImage

        extractionTask = Task { @MainActor in
            defer {
                if extractionGeneration == myGen {
                    isExtracting = false
                }
            }

            guard let rawData = try? await item.loadTransferable(type: Data.self), !rawData.isEmpty else {
                if extractionGeneration == myGen {
                    errorMessage = "读取参考照片失败，请换一张图片试试。"
                }
                return
            }
            guard !Task.isCancelled, extractionGeneration == myGen, scenePhase == .active else { return }

            // Downscale & bake EXIF orientation off-main-thread to <=1024px JPEG
            let encodedResult: EncodedImageResult
            do {
                encodedResult = try await Task.detached(priority: .userInitiated) {
                    try ImageEncoder.encode(imageData: rawData, preset: .darkroom)
                }.value
            } catch {
                if extractionGeneration == myGen {
                    errorMessage = "图片格式暂不支持，请换一张常见照片试试。"
                }
                return
            }

            guard !Task.isCancelled, extractionGeneration == myGen, scenePhase == .active else { return }
            referenceJPEGData = encodedResult.jpegData
            referenceThumbnail = UIImage(data: encodedResult.jpegData)

            await settings.syncClient(client)
            guard !Task.isCancelled, extractionGeneration == myGen, scenePhase == .active else { return }

            do {
                let dna = try await client.extractFilmDNA(referenceImageData: encodedResult.jpegData)
                guard !Task.isCancelled, extractionGeneration == myGen, scenePhase == .active else { return }

                // Compile 33×33×33 Display P3 3D LUT off-main-thread (<12ms!)
                let compiledRecipe = await Task.detached(priority: .userInitiated) { () -> ColorRecipe in
                    _ = FilmLUTEngine.compileAndRegisterFilmDNA(dna)
                    return dna.toColorRecipe()
                }.value

                guard !Task.isCancelled, extractionGeneration == myGen, scenePhase == .active else { return }

                // Render a crisp preview thumbnail through the freshly compiled 33³ LUT (foreground-safe!)
                if scenePhase == .active {
                    let previewSourceCG = sampleCG ?? referenceThumbnail?.cgImage
                    if let cg = previewSourceCG {
                        let previewUIImage: UIImage? = await Task.detached(priority: .userInitiated) {
                            autoreleasepool {
                                let ci = CIImage(cgImage: cg)
                                let longest = max(ci.extent.width, ci.extent.height, 1.0)
                                let scale = min(480.0 / longest, 1.0)
                                let small = scale < 1.0
                                    ? ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                                    : ci
                                let graded = GradingEngine.shared.renderPreview(
                                    ciImage: small,
                                    recipe: compiledRecipe.ignoringGeometry(),
                                    applyGeometry: false
                                )
                                guard let outCG = try? GradingEngine.shared.createCGImage(from: graded) else {
                                    return nil
                                }
                                return UIImage(cgImage: outCG)
                            }
                        }.value
                        if !Task.isCancelled, extractionGeneration == myGen, scenePhase == .active {
                            gradedSamplePreview = previewUIImage
                        }
                    }
                }

                guard !Task.isCancelled, extractionGeneration == myGen else { return }
                extractedDNA = dna.clamped()
            } catch let dsError as DeepSeekError where dsError == .cancelled {
                // Cancelled cleanly
            } catch {
                if extractionGeneration == myGen {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func installFilmRollAndShoot(_ dna: FilmDNARecipe) {
        let thumbData = gradedSamplePreview?.jpegData(compressionQuality: 0.70)
            ?? referenceThumbnail?.jpegData(compressionQuality: 0.60)
        let savedPreset = persistenceStore.saveFilmDNAPreset(
            dna,
            thumbnailData: thumbData,
            pinnedToViewfinder: true
        )
        LuminaHapticsEngine.shared.playFilmRollDetent()
        onLoadFilmRoll(savedPreset)
        dismiss()
    }
}
