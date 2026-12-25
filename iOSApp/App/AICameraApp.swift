import LuminaCore
import SwiftUI

/// Lumina AI Camera `@main` application entry point.
///
/// Cold-start guarantee (< 0.5s):
/// - Renders `ViewfinderScreen` immediately on launch with zero login, onboarding, or paywall gates.
/// - Hydrates Keychain API credentials (`AppSettings.loadAPIKeyAsync`) and boots the SwiftData
///   `ModelContainer` (`LuminaPersistenceStore.initializeAsync`) asynchronously in parallel so
///   `AVCaptureSession` reaches first frame at full hardware speed.
@main
@MainActor
public struct AICameraApp: App {
    @StateObject private var settings: AppSettings
    @StateObject private var cameraEngine: CameraEngine
    @StateObject private var motionTracker: MotionGuidanceTracker
    @StateObject private var persistenceStore: LuminaPersistenceStore
    @StateObject private var speechRecognizer: SpeechCommandRecognizer

    private let deepSeekClient: DeepSeekClient
    private let directorCoordinator: DirectorRequestCoordinator
    private let photoExporter: PhotoExportActor

    public init() {
        let appSettings = AppSettings()
        let engine = CameraEngine(gradingEngine: .shared)
        let motion = MotionGuidanceTracker(hapticsEnabled: appSettings.enableHaptics)
        let store = LuminaPersistenceStore()
        let speech = SpeechCommandRecognizer()
        let client = appSettings.makeDeepSeekClient()
        let coordinator = DirectorRequestCoordinator(client: client)

        _settings = StateObject(wrappedValue: appSettings)
        _cameraEngine = StateObject(wrappedValue: engine)
        _motionTracker = StateObject(wrappedValue: motion)
        _persistenceStore = StateObject(wrappedValue: store)
        _speechRecognizer = StateObject(wrappedValue: speech)

        self.deepSeekClient = client
        self.directorCoordinator = coordinator
        self.photoExporter = .shared
    }

    public var body: some Scene {
        WindowGroup {
            ViewfinderScreen(
                cameraEngine: cameraEngine,
                motionTracker: motionTracker,
                settings: settings,
                persistenceStore: persistenceStore,
                speechRecognizer: speechRecognizer,
                deepSeekClient: deepSeekClient,
                directorCoordinator: directorCoordinator,
                photoExporter: photoExporter
            )
            .task {
                // Non-blocking parallel hydration of Keychain secrets & SwiftData persistence
                async let keyTask: Void = hydrateCredentials()
                async let storeTask: Void = hydratePersistence()
                _ = await (keyTask, storeTask)
            }
        }
    }

    @MainActor
    private func hydrateCredentials() async {
        await settings.loadAPIKeyAsync()
        await settings.syncClient(deepSeekClient)
    }

    @MainActor
    private func hydratePersistence() async {
        await persistenceStore.initializeAsync()
        cameraEngine.setPinnedPresets(
            persistenceStore.pinnedPresets,
            selectedPresetID: cameraEngine.activePresetID
        )
    }
}
