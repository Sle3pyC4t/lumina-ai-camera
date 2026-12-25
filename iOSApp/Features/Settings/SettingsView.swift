import LuminaCore
import SwiftUI

/// Settings sheet for DeepSeek V4.1 Flash credentials (Keychain), endpoint/model configuration,
/// thinking mode toggle, connectivity verification, and live iPhone 16 / 18 Pro hardware capability inspection.
@MainActor
public struct SettingsView: View {
    @ObservedObject public var settings: AppSettings
    public let capabilities: CameraCapabilityProfile
    public let deepSeekClient: DeepSeekClient?
    public let onSettingsChanged: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    @State private var apiKeyDraft: String = ""
    @State private var revealAPIKey: Bool = false
    @State private var keySavedToast: String?
    @State private var isTestingConnection: Bool = false
    @State private var connectionResult: ConnectionTestState = .idle

    private enum ConnectionTestState: Equatable {
        case idle
        case success(latencyMs: Int)
        case failure(String)
    }

    public init(
        settings: AppSettings,
        capabilities: CameraCapabilityProfile,
        deepSeekClient: DeepSeekClient? = nil,
        onSettingsChanged: (() -> Void)? = nil
    ) {
        self.settings = settings
        self.capabilities = capabilities
        self.deepSeekClient = deepSeekClient
        self.onSettingsChanged = onSettingsChanged
    }

    public var body: some View {
        NavigationStack {
            Form {
                deepSeekCredentialsSection
                aiBehaviorSection
                capturePreferencesSection
                hardwareInspectorSection
            }
            .navigationTitle("Lumina 设置")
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

    // MARK: - Section 1: DeepSeek API Credentials & Connection Test

    private var deepSeekCredentialsSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("DeepSeek API Key")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if settings.hasAPIKey {
                        Label("已加密存于 Keychain", systemImage: "lock.shield.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                    } else {
                        Label("未配置（离线专业相机模式）", systemImage: "exclamationmark.triangle")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }

                HStack(spacing: 8) {
                    Group {
                        if revealAPIKey {
                            TextField("sk-...", text: $apiKeyDraft)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        } else {
                            SecureField("sk-...", text: $apiKeyDraft)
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
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack {
                Button("保存密钥") {
                    persistAPIKey()
                }
                .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines) == settings.apiKey)

                Spacer()

                if settings.hasAPIKey {
                    Button("清除密钥", role: .destructive) {
                        apiKeyDraft = ""
                        settings.clearAPIKey()
                        keySavedToast = "已从 Keychain 清除 API Key"
                        connectionResult = .idle
                        syncActiveClientAsync()
                    }
                }
            }

            if let keySavedToast {
                Text(keySavedToast)
                    .font(.caption)
                    .foregroundStyle(Color("AccentColor"))
            }

            if let err = settings.lastKeychainError {
                Text("Keychain 错误：\(err)")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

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

            Button {
                Task {
                    await runConnectionTest()
                }
            } label: {
                HStack {
                    if isTestingConnection {
                        ProgressView()
                            .padding(.trailing, 4)
                        Text("正在测试 DeepSeek 连通性…")
                    } else {
                        Label("测试连通性", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    Spacer()
                    connectionBadge
                }
            }
            .disabled(isTestingConnection)

            if case .failure(let message) = connectionResult {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Button("恢复默认 DeepSeek V4.1 Flash 配置") {
                settings.resetAPIEndpointDefaults()
                syncActiveClientAsync()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } header: {
            Text("DeepSeek V4.1 Flash 直连")
        } footer: {
            Text("纯端侧直连，无任何中转服务器。断网或未填写密钥时，Lumina 仍可作为专业相机与本地实时胶片滤镜相机正常拍摄。")
        }
    }

    @ViewBuilder
    private var connectionBadge: some View {
        switch connectionResult {
        case .idle:
            EmptyView()
        case .success(let latencyMs):
            Label("\(latencyMs) ms", systemImage: "checkmark.circle.fill")
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(.green)
        case .failure:
            Label("失败", systemImage: "xmark.circle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.red)
        }
    }

    // MARK: - Section 2: AI Director & Darkroom Thinking

    private var aiBehaviorSection: some View {
        Section {
            Picker("拍前导演模式", selection: $settings.directorMode) {
                ForEach(DirectorOperatingMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("自动巡检间隔")
                    Spacer()
                    Text(String(format: "%.1f 秒", settings.autoPatrolInterval))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(Color("AccentColor"))
                }
                Slider(value: $settings.autoPatrolInterval, in: 1.5...6.0, step: 0.5)
                    .tint(Color("AccentColor"))
            }

            Toggle("暗房启用深度思考 (Thinking)", isOn: $settings.enableDarkroomThinking)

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
        } header: {
            Text("AI 导演与暗房推理策略")
        } footer: {
            Text("实拍取景器导演强制发送 thinking=disabled 以确保亚秒级控光响应；拍后暗房与连拍挑片默认使用低开销思考提升审美判断。")
        }
    }

    // MARK: - Section 3: Capture Preferences

    private var capturePreferencesSection: some View {
        Section("拍摄与交互偏好") {
            Toggle(capabilities.supportsProRAW ? "优先拍摄 Apple ProRAW (DNG)" : "优先拍摄 RAW (DNG)", isOn: $settings.preferProRAW)
            Toggle("构图高分震动提示 (≥85分)", isOn: $settings.enableHaptics)
            Toggle("显示三分法辅助网格", isOn: $settings.showGridOverlay)
        }
    }

    // MARK: - Section 4: Live Hardware Capability Inspector

    private var hardwareInspectorSection: some View {
        Section {
            inspectorRow(label: "探测镜头配置", value: capabilities.deviceClass)
            inspectorRow(
                label: "可用焦段",
                value: capabilities.availableZoomFactors.map { zoomLabel($0) }.joined(separator: " / ")
            )
            inspectorRow(
                label: "光圈能力",
                value: capabilities.supportsVariableAperture
                    ? "实体可变光圈 (\(capabilities.supportedApertureStops.map { formatStop($0) }.joined(separator: ", ")))"
                    : "固定 \(formatStop(capabilities.fixedAperture)) → 虚拟景深自动路由"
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
                value: capabilities.supportsProRAW ? "支持 (12-bit 线性动态范围)" : "不支持（使用 HEIF / Bayer RAW）"
            )
            inspectorRow(
                label: "光学防抖 (OIS)",
                value: capabilities.hasOpticalImageStabilization ? "已启用（放宽 1 档安全快门）" : "无"
            )
        } header: {
            Text("实时硬件能力探测 (CameraCapabilityProfile)")
        } footer: {
            Text("所有能力均在启动和切换镜头时动态向 AVFoundation 探测，无任何硬编码机型判断，并作为边界约束随每次请求发送给 DeepSeek。")
        }
    }

    private func inspectorRow(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.primary)
        }
        .padding(.vertical, 2)
    }

    // MARK: - Actions

    private func persistAPIKey() {
        if settings.saveAPIKey(apiKeyDraft) {
            keySavedToast = settings.hasAPIKey ? "API Key 已安全写入 Keychain" : "已清除 API Key"
            syncActiveClientAsync()
            onSettingsChanged?()
        }
    }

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

    private func runConnectionTest() async {
        persistAPIKeyIfModified()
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
            } else {
                connectionResult = .failure("服务器返回非预期响应。")
            }
        } catch {
            connectionResult = .failure(error.localizedDescription)
        }
    }

    // MARK: - Formatting Helpers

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
