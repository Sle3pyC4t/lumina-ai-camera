import LuminaCore
import SwiftUI

/// Lumina AI Camera `@main` application entry point.
///
/// Cold-start guarantee (< 0.5s):
/// - Renders `ViewfinderScreen` immediately on launch with zero login, onboarding, or paywall gates.
/// - Hydrates Keychain API credentials (`AppSettings.loadAPIKeyAsync`), SwiftData `ModelContainer`
///   (`LuminaPersistenceStore.initializeAsync`), and silent SideStore release feed check
///   (`AppUpdateChecker.checkForUpdates(silent: true)`) asynchronously in parallel so
///   `AVCaptureSession` reaches first frame at full hardware speed.
@main
@MainActor
public struct AICameraApp: App {
    @StateObject private var settings: AppSettings
    @StateObject private var cameraEngine: CameraEngine
    @StateObject private var persistenceStore: LuminaPersistenceStore
    @StateObject private var speechRecognizer: SpeechCommandRecognizer
    @StateObject private var updateChecker: AppUpdateChecker

    // Plain `let` (NOT @StateObject!) so 20–60Hz MotionGuidanceTracker ticks NEVER re-evaluate AICameraApp.body!
    private let motionTracker: MotionGuidanceTracker
    private let deepSeekClient: DeepSeekClient
    private let directorCoordinator: DirectorRequestCoordinator
    private let photoExporter: PhotoExportActor

    public init() {
        let appSettings = AppSettings()
        LuminaHapticsEngine.shared.isEnabled = appSettings.enableHaptics
        let engine = CameraEngine(gradingEngine: .shared)
        let motion = MotionGuidanceTracker(hapticsEnabled: appSettings.enableHaptics)
        let store = LuminaPersistenceStore()
        let speech = SpeechCommandRecognizer()
        let updater = AppUpdateChecker()
        let client = appSettings.makeDeepSeekClient()
        let coordinator = DirectorRequestCoordinator(client: client)

        _settings = StateObject(wrappedValue: appSettings)
        _cameraEngine = StateObject(wrappedValue: engine)
        _persistenceStore = StateObject(wrappedValue: store)
        _speechRecognizer = StateObject(wrappedValue: speech)
        _updateChecker = StateObject(wrappedValue: updater)

        self.motionTracker = motion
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
                updateChecker: updateChecker,
                deepSeekClient: deepSeekClient,
                directorCoordinator: directorCoordinator,
                photoExporter: photoExporter
            )
            .task {
                // Non-blocking parallel hydration of Keychain secrets, SwiftData persistence, and SideStore updates
                async let keyTask: Void = hydrateCredentials()
                async let storeTask: Void = hydratePersistence()
                async let updateTask: Void = updateChecker.checkForUpdates(silent: true)
                _ = await (keyTask, storeTask, updateTask)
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
        persistenceStore.rehydrateFilmDNALUTs()
        cameraEngine.setPinnedPresets(
            persistenceStore.pinnedPresets,
            selectedPresetID: cameraEngine.activePresetID
        )
    }
}
