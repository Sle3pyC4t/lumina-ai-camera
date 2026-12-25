import LuminaCore
import SwiftUI

/// Clean 2-tier Settings screen ("Look Pro, Operate Like a Fool"):
/// - Main page: (1) AI 连接 (API Key + 1-tap 保存并测试), (2) 拍摄体验, (3) 高级与开发者设置 >
/// - Advanced subpage: Custom Base URL, Model, Thinking depth, Auto cadence, ProRAW/RAW, Hardware Inspector.
/// Persists any edited API Key on both Done tap AND `.onDisappear` swipe dismissal (fixes P2-4).
@MainActor
public struct SettingsView: View {
    @ObservedObject public var settings: AppSettings
    @ObservedObject public var updateChecker: AppUpdateChecker
    public let capabilities: CameraCapabilityProfile
    public let deepSeekClient: DeepSeekClient?
    public let onSettingsChanged: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    @State private var apiKeyDraft: String = ""
    @State private var revealAPIKey: Bool = false
    @State private var isTestingConnection: Bool = false
    @State private var connectionResult: ConnectionTestState = .idle
    @AppStorage("lumina.enableSoundEffects") private var enableSoundEffects: Bool = true

    private enum ConnectionTestState: Equatable {
        case idle
        case success(latencyMs: Int)
        case failure(String)
    }

    public init(
        settings: AppSettings,
        updateChecker: AppUpdateChecker = AppUpdateChecker(),
        capabilities: CameraCapabilityProfile,
        deepSeekClient: DeepSeekClient? = nil,
        onSettingsChanged: (() -> Void)? = nil
    ) {
        self.settings = settings
        self.updateChecker = updateChecker
        self.capabilities = capabilities
        self.deepSeekClient = deepSeekClient
        self.onSettingsChanged = onSettingsChanged
    }

    public var body: some View {
        NavigationStack {
            Form {
                if let update = updateChecker.availableUpdate {
                    updateAvailableSection(update)
                }
                aiConnectionSection
                shootingExperienceSection
                appUpdateAndInfoSection
                advancedLinkSection
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        persistAPIKeyIfModified()
                        onSettingsChanged?()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                apiKeyDraft = settings.apiKey
                LuminaSoundEngine.shared.setEnabled(enableSoundEffects)
            }
            .onChange(of: enableSoundEffects) { _, enabled in
                LuminaSoundEngine.shared.setEnabled(enabled)
            }
            .onDisappear {
                // Ensure swipe-to-dismiss never discards a typed API key (P2-4)
                persistAPIKeyIfModified()
                onSettingsChanged?()
            }
            .task {
                if !settings.hasLoadedAPIKey {
                    await settings.loadAPIKeyAsync()
                    apiKeyDraft = settings.apiKey
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Section 0: SideStore One-Tap Update Banner (Shown when a newer release exists)

    private func updateAvailableSection(_ update: AvailableAppUpdate) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color("AccentColor"))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("发现新版本 v\(update.version)")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                        Text("当前版本 \(updateChecker.currentVersionDisplay)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                if !update.releaseNotes.isEmpty {
                    Text(update.releaseNotes)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(3)
                }

                Button {
                    updateChecker.openSideStoreUpdate()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.bold))
                        Text("发现新版本 v\(update.version) → 一键更新")
                            .font(.subheadline.weight(.bold))
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color("AccentColor"), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Section 1: AI Connection

    private var hasUnsavedAPIKeyDraft: Bool {
        apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines) != settings.apiKey
    }

    private var aiConnectionSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("AI 密钥")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if hasUnsavedAPIKeyDraft {
                        Label("未保存", systemImage: "pencil.circle.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                    } else if case .success(let latencyMs) = connectionResult {
                        Label("已连接 (\(latencyMs)ms)", systemImage: "checkmark.circle.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.green)
                    } else if settings.hasAPIKey {
                        Label("已安全保存", systemImage: "lock.shield.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                    } else {
                        Label("未填写（离线拍照与滤镜可用）", systemImage: "info.circle")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 4) {
                    Group {
                        if revealAPIKey {
                            TextField("输入 DeepSeek API Key (sk-...)", text: $apiKeyDraft)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        } else {
                            SecureField("输入 DeepSeek API Key (sk-...)", text: $apiKeyDraft)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                    }
                    .font(.system(.callout, design: .monospaced))

                    Button {
                        revealAPIKey.toggle()
                    } label: {
                        Image(systemName: revealAPIKey ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(revealAPIKey ? "隐藏密钥" : "显示密钥")
                }
            }

            Button {
                Task { await saveAndTestConnection() }
            } label: {
                HStack {
                    if isTestingConnection {
                        ProgressView()
                            .padding(.trailing, 4)
                        Text("正在保存并测试连接…")
                    } else {
                        Label("保存并测试", systemImage: "checkmark.shield")
                            .fontWeight(.semibold)
                    }
                    Spacer()
                    if case .success = connectionResult {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else if case .failure = connectionResult {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
            .disabled(isTestingConnection)

            if case .failure(let message) = connectionResult {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if let err = settings.lastKeychainError {
                Text("密钥保存失败：\(err)")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if settings.hasAPIKey {
                Button("清除密钥", role: .destructive) {
                    apiKeyDraft = ""
                    settings.clearAPIKey()
                    connectionResult = .idle
                    syncActiveClientAsync()
                }
                .font(.caption)
            }
        } header: {
            Text("AI 连接")
        } footer: {
            Text("密钥仅加密保存在你的 iPhone 本地钥匙串中。不填密钥也能随时使用全部滤镜与专业自动拍照。")
        }
    }

    // MARK: - Section 2: Shooting Experience

    private var shootingExperienceSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { settings.isAutoGuidanceEnabled },
                set: { settings.isAutoGuidanceEnabled = $0 }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自动拍照引导")
                    Text("开启后自动分析画面；关闭时仍可随时点「帮我拍」单次引导")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle("到位震动提醒", isOn: $settings.enableHaptics)

            Toggle(isOn: $enableSoundEffects) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("机械微声")
                    Text("轻柔的镜头拨盘与光圈机械声，遵循系统静音键，不打断音乐")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle("画面参考网格线", isOn: $settings.showGridOverlay)

            Toggle(isOn: $settings.mirrorFrontCameraPhotos) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("镜像前置照片")
                    Text("开启后自拍成片与预览镜像一致")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: $settings.isProMode) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("专业摄影师模式")
                    Text("开启后可手动切换光圈、RAW 格式与展开全部调色参数")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("拍摄体验")
        } footer: {
            Text("默认由 AI 自动托管曝光、色温与光圈，你只需跟着屏幕箭头移动，绿灯一震直接按快门。")
        }
    }

    // MARK: - Section 3: App Version & SideStore One-Tap Update

    private var appUpdateAndInfoSection: some View {
        Section {
            HStack {
                Text("当前版本")
                Spacer()
                Text(updateChecker.currentVersionDisplay)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Button {
                Task { await updateChecker.checkForUpdates(silent: false) }
            } label: {
                HStack {
                    if updateChecker.isChecking {
                        ProgressView()
                            .padding(.trailing, 4)
                        Text("正在检查更新…")
                    } else {
                        Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                    }
                    Spacer()
                    if let message = updateChecker.lastCheckMessage, !updateChecker.isChecking {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(updateChecker.availableUpdate != nil ? Color("AccentColor") : .secondary)
                    }
                }
            }
            .disabled(updateChecker.isChecking)

            Button {
                updateChecker.openSideStoreUpdate()
            } label: {
                Label("导入 SideStore 源（免电脑一键更新）", systemImage: "arrow.up.forward.app")
            }
        } header: {
            Text("应用更新")
        } footer: {
            Text("通过 SideStore 订阅公开源后，新版本发布时可直接点击一键更新，无需连接电脑。")
        }
    }

    // MARK: - Section 4: Advanced & Developer Settings Subpage

    private var advancedLinkSection: some View {
        Section {
            NavigationLink {
                AdvancedSettingsView(
                    settings: settings,
                    capabilities: capabilities,
                    deepSeekClient: deepSeekClient
                )
            } label: {
                Label("高级与开发者设置", systemImage: "slider.horizontal.3")
            }
        }
    }

    // MARK: - Actions

    private func persistAPIKeyIfModified() {
        let trimmed = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != settings.apiKey {
            _ = settings.saveAPIKey(trimmed)
            syncActiveClientAsync()
        }
    }

    private func syncActiveClientAsync() {
        guard let deepSeekClient else { return }
        Task {
            await settings.syncClient(deepSeekClient)
        }
    }

    private func saveAndTestConnection() async {
        persistAPIKeyIfModified()
        let trimmed = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            connectionResult = .failure("请先输入 AI 密钥")
            return
        }

        isTestingConnection = true
        connectionResult = .idle
        defer { isTestingConnection = false }

        let client: DeepSeekClient
        if let existing = deepSeekClient {
            await settings.syncClient(existing)
            client = existing
        } else {
            client = settings.makeDeepSeekClient()
        }

        let start = Date()
        do {
            let ok = try await client.testConnection()
            let elapsedMs = max(1, Int((Date().timeIntervalSince(start) * 1000.0).rounded()))
            if ok {
                connectionResult = .success(latencyMs: elapsedMs)
                onSettingsChanged?()
            } else {
                connectionResult = .failure("连接未返回预期结果，请检查接口地址")
            }
        } catch {
            connectionResult = .failure(error.localizedDescription)
        }
    }
}

// MARK: - Advanced & Developer Settings Subpage

@MainActor
private struct AdvancedSettingsView: View {
    @ObservedObject var settings: AppSettings
    let capabilities: CameraCapabilityProfile
    let deepSeekClient: DeepSeekClient?

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("自定义 Base URL")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("https://api.deepseek.com", text: $settings.baseURLString)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.callout, design: .monospaced))
                        .onChange(of: settings.baseURLString) { _, _ in
                            syncActiveClientAsync()
                        }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("模型名称")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("deepseek-flash", text: $settings.modelName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.callout, design: .monospaced))
                        .onChange(of: settings.modelName) { _, _ in
                            syncActiveClientAsync()
                        }
                }

                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.caption)
                        .foregroundStyle(Color("AccentColor"))
                    Text("举稳手机 0.5 秒自动分析构图，切新景自动续接")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Toggle("修图启用深度思考 (Thinking)", isOn: $settings.enableDarkroomThinking)

                if settings.enableDarkroomThinking {
                    Picker("思考推理深度", selection: $settings.darkroomReasoningEffort) {
                        Text("Low（推荐 · 约 1.5–3s）").tag(DeepSeekThinkingConfig.ReasoningEffort.low)
                        Text("Medium（更细腻）").tag(DeepSeekThinkingConfig.ReasoningEffort.medium)
                        Text("High（最深入）").tag(DeepSeekThinkingConfig.ReasoningEffort.high)
                    }
                    .onChange(of: settings.darkroomReasoningEffort) { _, _ in
                        syncActiveClientAsync()
                    }
                }

                Button("恢复默认 DeepSeek 配置") {
                    settings.resetAPIEndpointDefaults()
                    syncActiveClientAsync()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } header: {
                Text("接口与推理参数")
            }

            Section {
                Toggle(
                    capabilities.supportsProRAW ? "优先拍摄 Apple ProRAW (DNG)" : "优先拍摄 RAW (DNG)",
                    isOn: $settings.preferProRAW
                )
            } header: {
                Text("专业原片格式")
            } footer: {
                Text("RAW / ProRAW 保留更高后期宽容度，但单张照片会占用 25–60 MB 空间；日常拍摄建议关闭。")
            }

            Section("当前设备镜头能力探测") {
                inspectorRow(label: "探测镜头", value: capabilities.deviceClass)
                inspectorRow(
                    label: "可用焦段",
                    value: capabilities.availableZoomFactors.map { zoomLabel($0) }.joined(separator: " / ")
                )
                inspectorRow(
                    label: "光圈能力",
                    value: capabilities.supportsVariableAperture
                        ? "实体可变光圈 (\(capabilities.supportedApertureStops.map { formatStop($0) }.joined(separator: ", ")))"
                        : "固定 \(formatStop(capabilities.fixedAperture))（浅景深自动虚化）"
                )
                inspectorRow(
                    label: "ISO 范围",
                    value: "\(Int(capabilities.minISO)) – \(Int(capabilities.maxISO))"
                )
                inspectorRow(
                    label: "快门范围",
                    value: "\(formatShutter(capabilities.minShutterSeconds)) – \(formatShutter(capabilities.maxShutterSeconds))"
                )
                inspectorRow(
                    label: "Apple ProRAW",
                    value: capabilities.supportsProRAW ? "支持" : "不支持"
                )
                inspectorRow(
                    label: "光学防抖 (OIS)",
                    value: capabilities.hasOpticalImageStabilization ? "已启用" : "无"
                )
            }
        }
        .navigationTitle("高级与开发者设置")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func syncActiveClientAsync() {
        guard let deepSeekClient else { return }
        Task {
            await settings.syncClient(deepSeekClient)
        }
    }

    private func inspectorRow(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.monospacedDigit())
        }
        .padding(.vertical, 2)
    }

    private func zoomLabel(_ factor: Double) -> String {
        if abs(factor.rounded() - factor) < 0.05 {
            return "\(Int(factor.rounded()))x"
        }
        return String(format: "%.1fx", factor)
    }

    private func formatStop(_ f: Float) -> String {
        if abs(f - 1.48) < 0.02 {
            return "ƒ/1.48"
        }
        return String(format: "ƒ/%.1f", f)
    }

    private func formatShutter(_ seconds: Double) -> String {
        if seconds >= 0.5 {
            return String(format: "%.1fs", seconds)
        }
        let denom = max(1, Int((1.0 / max(seconds, 1e-6)).rounded()))
        return "1/\(denom)s"
    }
}
