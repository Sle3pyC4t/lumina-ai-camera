import Combine
import Foundation
import LuminaCore

/// AI Guidance operating mode in the live viewfinder.
public enum DirectorOperatingMode: String, CaseIterable, Identifiable, Sendable {
    case manual = "manual"
    case autoPatrol = "autoPatrol"
    case off = "off"

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .manual: return "点按"
        case .autoPatrol: return "自动"
        case .off: return "关"
        }
    }

    public var displayName: String {
        switch self {
        case .manual: return "点按引导"
        case .autoPatrol: return "自动引导"
        case .off: return "关闭引导"
        }
    }

    public var systemImage: String {
        switch self {
        case .manual: return "sparkles"
        case .autoPatrol: return "dot.radiowaves.left.and.right"
        case .off: return "sparkles.slash"
        }
    }

    public var next: DirectorOperatingMode {
        switch self {
        case .manual: return .autoPatrol
        case .autoPatrol: return .off
        case .off: return .manual
        }
    }
}

/// Centralized application settings backed by Keychain (`SecretStoreProtocol`) for the DeepSeek API Key
/// and `UserDefaults` for endpoint, model, guidance cadence, Pro mode, RAW preference, and haptics.
///
/// Cold-start safe: reads `UserDefaults` synchronously and loads the Keychain secret asynchronously
/// so `AVCaptureSession` startup is never blocked by Keychain IPC.
@MainActor
public final class AppSettings: ObservableObject {

    // MARK: - UserDefaults Keys

    private enum DefaultsKey {
        static let baseURL = "com.lumina.camera.settings.baseURL"
        static let modelName = "com.lumina.camera.settings.modelName"
        static let directorMode = "com.lumina.camera.settings.directorMode"
        static let autoPatrolInterval = "com.lumina.camera.settings.autoPatrolInterval"
        static let darkroomThinkingEnabled = "com.lumina.camera.settings.darkroomThinkingEnabled"
        static let darkroomReasoningEffort = "com.lumina.camera.settings.darkroomReasoningEffort"
        static let preferProRAW = "com.lumina.camera.settings.preferProRAW"
        static let isProMode = "com.lumina.camera.settings.isProMode"
        static let hapticsEnabled = "com.lumina.camera.settings.hapticsEnabled"
        static let showGridOverlay = "com.lumina.camera.settings.showGridOverlay"
        static let mirrorFrontCameraPhotos = "com.lumina.camera.settings.mirrorFrontCameraPhotos"
    }

    // MARK: - Dependencies

    public let secretStore: any SecretStoreProtocol
    private let defaults: UserDefaults
    private var isBootstrapping = false

    // MARK: - Published State

    /// DeepSeek API Key cached in memory after async Keychain hydration.
    @Published public private(set) var apiKey: String = ""

    /// Whether Keychain hydration has completed.
    @Published public private(set) var hasLoadedAPIKey: Bool = false

    /// Last Keychain persistence error, if any.
    @Published public var lastKeychainError: String?

    /// Custom API Base URL (defaults to `https://api.deepseek.com`).
    @Published public var baseURLString: String {
        didSet {
            guard !isBootstrapping else { return }
            let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
            defaults.set(trimmed.isEmpty ? DeepSeekConfiguration.defaultBaseURL.absoluteString : trimmed, forKey: DefaultsKey.baseURL)
        }
    }

    /// DeepSeek model identifier (defaults to `deepseek-flash`).
    @Published public var modelName: String {
        didSet {
            guard !isBootstrapping else { return }
            let trimmed = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
            defaults.set(trimmed.isEmpty ? DeepSeekConfiguration.defaultModel : trimmed, forKey: DefaultsKey.modelName)
        }
    }

    /// Current AI guidance mode (`manual` / `autoPatrol` / `off`).
    @Published public var directorMode: DirectorOperatingMode {
        didSet {
            guard !isBootstrapping else { return }
            defaults.set(directorMode.rawValue, forKey: DefaultsKey.directorMode)
        }
    }

    /// Convenience 2-state toggle backing the top-left `✨ 自动引导` pill:
    /// `true` = continuous auto guidance (`.autoPatrol`), `false` = on-demand via `✨ 帮我拍` (`.manual`).
    public var isAutoGuidanceEnabled: Bool {
        get { directorMode == .autoPatrol }
        set { directorMode = newValue ? .autoPatrol : .manual }
    }

    /// Interval in seconds between automatic viewfinder guidance checks (default `2.5s`).
    @Published public var autoPatrolInterval: Double {
        didSet {
            guard !isBootstrapping else { return }
            let clamped = min(max(autoPatrolInterval, 1.5), 10.0)
            if clamped != autoPatrolInterval {
                autoPatrolInterval = clamped
                return
            }
            defaults.set(clamped, forKey: DefaultsKey.autoPatrolInterval)
        }
    }

    /// Enables DeepSeek reasoning (`thinking: enabled`) in Darkroom post-capture grading & refinement.
    /// Live viewfinder Director ALWAYS disables thinking regardless of this flag for sub-second latency.
    @Published public var enableDarkroomThinking: Bool {
        didSet {
            guard !isBootstrapping else { return }
            defaults.set(enableDarkroomThinking, forKey: DefaultsKey.darkroomThinkingEnabled)
        }
    }

    /// Reasoning effort used when `enableDarkroomThinking` is active.
    @Published public var darkroomReasoningEffort: DeepSeekThinkingConfig.ReasoningEffort {
        didSet {
            guard !isBootstrapping else { return }
            defaults.set(darkroomReasoningEffort.rawValue, forKey: DefaultsKey.darkroomReasoningEffort)
        }
    }

    /// User preference for Apple ProRAW (iPhone 18 Pro) / Bayer RAW (iPhone 16) capture.
    /// Defaults to `false` so everyday shooting uses compact, high-quality HEIF without filling storage.
    @Published public var preferProRAW: Bool {
        didSet {
            guard !isBootstrapping else { return }
            defaults.set(preferProRAW, forKey: DefaultsKey.preferProRAW)
        }
    }

    /// Reveals optional manual hardware controls (physical aperture picker, RAW toggle, full 26-slider drawer).
    /// Defaults to `false` ("Look Pro, Operate Like a Fool" — Cinema Autopilot handles hardware silently).
    @Published public var isProMode: Bool {
        didSet {
            guard !isBootstrapping else { return }
            defaults.set(isProMode, forKey: DefaultsKey.isProMode)
        }
    }

    /// Enables crisp haptic feedback when alignment locks into the sweet spot and on shutter detents.
    @Published public var enableHaptics: Bool {
        didSet {
            guard !isBootstrapping else { return }
            defaults.set(enableHaptics, forKey: DefaultsKey.hapticsEnabled)
        }
    }

    /// Enables subtle rule-of-thirds composition grid lines in the viewfinder (default `false` for clean frame).
    @Published public var showGridOverlay: Bool {
        didSet {
            guard !isBootstrapping else { return }
            defaults.set(showGridOverlay, forKey: DefaultsKey.showGridOverlay)
        }
    }

    /// Mirrors saved front-camera selfie photos so they match the live mirrored preview (default `true`).
    @Published public var mirrorFrontCameraPhotos: Bool {
        didSet {
            guard !isBootstrapping else { return }
            defaults.set(mirrorFrontCameraPhotos, forKey: DefaultsKey.mirrorFrontCameraPhotos)
        }
    }

    // MARK: - Initialization

    public init(
        secretStore: any SecretStoreProtocol = KeychainStore(),
        defaults: UserDefaults = .standard
    ) {
        self.secretStore = secretStore
        self.defaults = defaults
        self.isBootstrapping = true

        self.baseURLString = defaults.string(forKey: DefaultsKey.baseURL)
            ?? DeepSeekConfiguration.defaultBaseURL.absoluteString
        self.modelName = defaults.string(forKey: DefaultsKey.modelName)
            ?? DeepSeekConfiguration.defaultModel

        if let rawMode = defaults.string(forKey: DefaultsKey.directorMode),
           let parsedMode = DirectorOperatingMode(rawValue: rawMode) {
            self.directorMode = parsedMode
        } else {
            self.directorMode = .autoPatrol
        }

        let storedInterval = defaults.object(forKey: DefaultsKey.autoPatrolInterval) as? Double
        self.autoPatrolInterval = min(max(storedInterval ?? 2.5, 1.5), 10.0)

        if defaults.object(forKey: DefaultsKey.darkroomThinkingEnabled) != nil {
            self.enableDarkroomThinking = defaults.bool(forKey: DefaultsKey.darkroomThinkingEnabled)
        } else {
            self.enableDarkroomThinking = true
        }

        if let rawEffort = defaults.string(forKey: DefaultsKey.darkroomReasoningEffort),
           let parsedEffort = DeepSeekThinkingConfig.ReasoningEffort(rawValue: rawEffort) {
            self.darkroomReasoningEffort = parsedEffort
        } else {
            self.darkroomReasoningEffort = .low
        }

        if defaults.object(forKey: DefaultsKey.preferProRAW) != nil {
            self.preferProRAW = defaults.bool(forKey: DefaultsKey.preferProRAW)
        } else {
            self.preferProRAW = false
        }

        if defaults.object(forKey: DefaultsKey.isProMode) != nil {
            self.isProMode = defaults.bool(forKey: DefaultsKey.isProMode)
        } else {
            self.isProMode = false
        }

        if defaults.object(forKey: DefaultsKey.hapticsEnabled) != nil {
            self.enableHaptics = defaults.bool(forKey: DefaultsKey.hapticsEnabled)
        } else {
            self.enableHaptics = true
        }

        if defaults.object(forKey: DefaultsKey.showGridOverlay) != nil {
            self.showGridOverlay = defaults.bool(forKey: DefaultsKey.showGridOverlay)
        } else {
            self.showGridOverlay = false
        }

        if defaults.object(forKey: DefaultsKey.mirrorFrontCameraPhotos) != nil {
            self.mirrorFrontCameraPhotos = defaults.bool(forKey: DefaultsKey.mirrorFrontCameraPhotos)
        } else {
            self.mirrorFrontCameraPhotos = true
        }

        self.isBootstrapping = false
    }

    // MARK: - Async Keychain Hydration & Persistence

    /// Loads the DeepSeek API Key off the main thread so cold-start camera preview stays < 0.5s.
    public func loadAPIKeyAsync() async {
        let store = self.secretStore
        let loaded: Result<String?, Error> = await Task.detached(priority: .utility) {
            do {
                return .success(try store.readDeepSeekAPIKey())
            } catch {
                return .failure(error)
            }
        }.value

        switch loaded {
        case .success(let value):
            self.apiKey = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.lastKeychainError = nil
        case .failure(let error):
            self.lastKeychainError = error.localizedDescription
        }
        self.hasLoadedAPIKey = true
    }

    /// Saves (or deletes when empty) the DeepSeek API Key securely in Keychain.
    @discardableResult
    public func saveAPIKey(_ newKey: String) -> Bool {
        let trimmed = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if trimmed.isEmpty {
                try secretStore.deleteDeepSeekAPIKey()
                self.apiKey = ""
            } else {
                try secretStore.saveDeepSeekAPIKey(trimmed)
                self.apiKey = trimmed
            }
            self.lastKeychainError = nil
            self.hasLoadedAPIKey = true
            return true
        } catch {
            self.lastKeychainError = error.localizedDescription
            return false
        }
    }

    /// Deletes the stored DeepSeek API Key from Keychain.
    public func clearAPIKey() {
        _ = saveAPIKey("")
    }

    // MARK: - Derived Configuration & Client Factory

    public var hasAPIKey: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var resolvedBaseURL: URL {
        let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = URL(string: trimmed),
           let scheme = parsed.scheme?.lowercased(),
           (scheme == "https" || scheme == "http"),
           parsed.host != nil {
            return parsed
        }
        return DeepSeekConfiguration.defaultBaseURL
    }

    public var resolvedModelName: String {
        let trimmed = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? DeepSeekConfiguration.defaultModel : trimmed
    }

    public var deepSeekConfiguration: DeepSeekConfiguration {
        DeepSeekConfiguration(
            baseURL: resolvedBaseURL,
            model: resolvedModelName,
            directorTimeout: DeepSeekConfiguration().directorTimeout,
            darkroomTimeout: 25.0,
            burstTimeout: 25.0,
            connectionTestTimeout: 10.0,
            darkroomReasoningEffort: darkroomReasoningEffort
        )
    }

    /// Builds a `DeepSeekClient` wired to this settings store's Keychain and current configuration.
    public func makeDeepSeekClient() -> DeepSeekClient {
        DeepSeekClient(
            secretStore: secretStore,
            configuration: deepSeekConfiguration
        )
    }

    /// Synchronizes an existing shared `DeepSeekClient` with the latest URL/model/effort preferences.
    public func syncClient(_ client: DeepSeekClient) async {
        await client.updateConfiguration(deepSeekConfiguration)
        await client.updateAPIKey(hasAPIKey ? apiKey : nil)
    }

    /// Resets endpoint & model settings to DeepSeek V4.1 Flash production defaults.
    public func resetAPIEndpointDefaults() {
        baseURLString = DeepSeekConfiguration.defaultBaseURL.absoluteString
        modelName = DeepSeekConfiguration.defaultModel
        enableDarkroomThinking = true
        darkroomReasoningEffort = .low
    }
}
