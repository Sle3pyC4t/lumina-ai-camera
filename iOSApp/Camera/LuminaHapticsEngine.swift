import CoreHaptics
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Bespoke mechanical tactile engine built on `CHHapticEngine` delivering Leica/cinema-camera
/// physical feedback across aperture blades, optical zoom rings, horizon zero-crossing detents,
/// mechanical shutter curtains, and optical cinema-look developing blooms.
///
/// Safety guarantees:
/// - `@MainActor`-confined singleton (`LuminaHapticsEngine.shared`) with automatic `resetHandler`
///   & `stoppedHandler` recovery and `isAutoShutdownEnabled = true` (zero idle power draw).
/// - Observes `willResignActive` / `didEnterBackground` / `didBecomeActive` so background calls
///   never fire into an inactive `CHHapticEngine`.
/// - Gracefully degrades to `UIImpactFeedbackGenerator` on Simulator or unsupported hardware.
@MainActor
public final class LuminaHapticsEngine {

    public static let shared = LuminaHapticsEngine()

    /// Global user preference toggle (synced with `AppSettings.enableHaptics`).
    public var isEnabled: Bool = true

    private nonisolated(unsafe) var engine: CHHapticEngine?
    private var isEngineRunning: Bool = false
    private var isAppActive: Bool = true
    private nonisolated(unsafe) var lifecycleObservers: [NSObjectProtocol] = []

    private var lastZoomTickTimestamp: TimeInterval = 0
    private var lastHorizonDetentTimestamp: TimeInterval = 0
    private var lastCinemaPulseTimestamp: TimeInterval = 0

    #if canImport(UIKit)
    private lazy var lightImpact = UIImpactFeedbackGenerator(style: .light)
    private lazy var mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private lazy var rigidImpact = UIImpactFeedbackGenerator(style: .rigid)
    private lazy var softImpact = UIImpactFeedbackGenerator(style: .soft)
    #endif

    private init() {
        #if canImport(UIKit)
        isAppActive = (UIApplication.shared.applicationState == .active)
        #endif
        prepareEngine()
        registerLifecycleObservers()
    }

    deinit {
        for token in lifecycleObservers {
            NotificationCenter.default.removeObserver(token)
        }
        engine?.stop(completionHandler: nil)
    }

    // MARK: - Mechanical Camera Tactile Signatures

    /// Crisp dual-transient metallic 6-blade physical aperture click (`< 28ms`), synced with acoustic blade click.
    public func playApertureBladeClick() {
        LuminaSoundEngine.shared.playApertureBladeClick()
        guard canPlayHaptics() else { return }

        let events = [
            CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.78),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.92)
                ],
                relativeTime: 0.0
            ),
            CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.36),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.78)
                ],
                relativeTime: 0.022
            )
        ]

        if playPattern(events: events) { return }
        #if canImport(UIKit)
        rigidImpact.prepare()
        rigidImpact.impactOccurred(intensity: 0.8)
        #endif
    }

    /// Fine precision lens-ring gear tick for Camera Control wheel or optical stop steps, synced with dry gear sound.
    public func playZoomGearTick() {
        LuminaSoundEngine.shared.playZoomGearTick()
        guard canPlayHaptics() else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastZoomTickTimestamp) >= 0.035 else { return }
        lastZoomTickTimestamp = now

        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.42),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.88)
            ],
            relativeTime: 0.0
        )

        if playPattern(events: [event]) { return }
        #if canImport(UIKit)
        lightImpact.prepare()
        lightImpact.impactOccurred(intensity: 0.55)
        #endif
    }

    /// Subtle rhythmic focus-ring micro-ticks accompanying smooth optical zoom ramps
    /// (Hidden Frame push & AI Smart Zoom), synced at `55ms` steps with dry mechanical ticks.
    public func playZoomRampCadence(steps: Int = 4) {
        LuminaSoundEngine.shared.playZoomRampCadence(steps: steps)
        guard canPlayHaptics() else { return }
        let clampedSteps = min(max(steps, 2), 8)
        var events: [CHHapticEvent] = []
        events.reserveCapacity(clampedSteps)

        let stepInterval: TimeInterval = 0.055
        for idx in 0..<clampedSteps {
            let progress = Float(idx) / Float(max(clampedSteps - 1, 1))
            let isFinal = (idx == clampedSteps - 1)
            let intensity: Float = isFinal ? 0.62 : (0.30 + progress * 0.22)
            let sharpness: Float = isFinal ? 0.90 : 0.78
            events.append(
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness)
                    ],
                    relativeTime: TimeInterval(idx) * stepInterval
                )
            )
        }

        if playPattern(events: events) { return }
        #if canImport(UIKit)
        mediumImpact.prepare()
        mediumImpact.impactOccurred(intensity: 0.65)
        #endif
    }

    /// Light steel-ball-bearing click as the camera snaps cleanly into `0°` Earth horizon level.
    public func playHorizonZeroDetent() {
        LuminaSoundEngine.shared.playPrecisionDetent(respectHorizonCooldown: true)
        guard canPlayHaptics() else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastHorizonDetentTimestamp) >= 0.45 else { return }
        lastHorizonDetentTimestamp = now

        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.48),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.82)
            ],
            relativeTime: 0.0
        )

        if playPattern(events: [event]) { return }
        #if canImport(UIKit)
        lightImpact.prepare()
        lightImpact.impactOccurred(intensity: 0.6)
        #endif
    }

    /// Tactile film-advance detent + warm brass click when switching Film Roll presets or loading a Look DNA film roll.
    public func playFilmRollDetent() {
        LuminaSoundEngine.shared.playPrecisionDetent(respectHorizonCooldown: false)
        guard canPlayHaptics() else { return }

        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.52),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.80)
            ],
            relativeTime: 0.0
        )

        if playPattern(events: [event]) { return }
        #if canImport(UIKit)
        lightImpact.prepare()
        lightImpact.impactOccurred(intensity: 0.65)
        #endif
    }

    /// Authentic mechanical shutter release: front-curtain damped thud -> brief travel -> crisp rear-curtain snap,
    /// paired with a 16ms brass micro-switch actuation (blends into iOS native shutter with zero double-shutter echo).
    public func playShutterMechanicalRelease() {
        LuminaSoundEngine.shared.playShutterButtonActuate()
        guard canPlayHaptics() else { return }

        let events = [
            CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.62),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.45)
                ],
                relativeTime: 0.0
            ),
            CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.28),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.30)
                ],
                relativeTime: 0.012,
                duration: 0.022
            ),
            CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.90),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.95)
                ],
                relativeTime: 0.034
            )
        ]

        if playPattern(events: events) { return }
        #if canImport(UIKit)
        rigidImpact.prepare()
        rigidImpact.impactOccurred(intensity: 0.9)
        #endif
    }

    /// Gentle low-sharpness warm optical "developing" bloom when Live Cinema Autopilot fades in a film look.
    public func playCinemaDevelopPulse() {
        LuminaSoundEngine.shared.playOpticalLockConfirm()
        guard canPlayHaptics() else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastCinemaPulseTimestamp) >= 0.65 else { return }
        lastCinemaPulseTimestamp = now

        let continuous = CHHapticEvent(
            eventType: .hapticContinuous,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.36),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.22)
            ],
            relativeTime: 0.0,
            duration: 0.24
        )
        let envelope = CHHapticParameterCurve(
            parameterID: .hapticIntensityControl,
            controlPoints: [
                CHHapticParameterCurve.ControlPoint(relativeTime: 0.0, value: 0.15),
                CHHapticParameterCurve.ControlPoint(relativeTime: 0.10, value: 1.0),
                CHHapticParameterCurve.ControlPoint(relativeTime: 0.24, value: 0.0)
            ],
            relativeTime: 0.0
        )

        if playPattern(events: [continuous], parameterCurves: [envelope]) { return }
        #if canImport(UIKit)
        softImpact.prepare()
        softImpact.impactOccurred(intensity: 0.5)
        #endif
    }

    // MARK: - Private CHHapticEngine Lifecycle & Playback

    private func canPlayHaptics() -> Bool {
        guard isEnabled, isAppActive else { return false }
        #if canImport(UIKit)
        guard UIApplication.shared.applicationState == .active else { return false }
        #endif
        return true
    }

    private func prepareEngine() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
            engine = nil
            return
        }
        do {
            let hapticEngine = try CHHapticEngine()
            hapticEngine.isAutoShutdownEnabled = true
            hapticEngine.resetHandler = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    self.isEngineRunning = false
                    if self.isAppActive {
                        _ = self.startEngineIfNeeded()
                    }
                }
            }
            hapticEngine.stoppedHandler = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isEngineRunning = false
                }
            }
            engine = hapticEngine
        } catch {
            engine = nil
        }
    }

    private func startEngineIfNeeded() -> Bool {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return false }
        if engine == nil {
            prepareEngine()
        }
        guard let engine = engine else { return false }
        if isEngineRunning { return true }
        do {
            try engine.start()
            isEngineRunning = true
            return true
        } catch {
            isEngineRunning = false
            return false
        }
    }

    private func playPattern(
        events: [CHHapticEvent],
        parameterCurves: [CHHapticParameterCurve] = []
    ) -> Bool {
        guard startEngineIfNeeded(), let engine = engine else { return false }
        do {
            let pattern = try CHHapticPattern(events: events, parameterCurves: parameterCurves)
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
            return true
        } catch {
            isEngineRunning = false
            return false
        }
    }

    private func handleAppBackgrounded() {
        isAppActive = false
        isEngineRunning = false
        engine?.stop(completionHandler: nil)
    }

    private func registerLifecycleObservers() {
        #if canImport(UIKit)
        let willResignName = UIApplication.willResignActiveNotification
        let didBackgroundName = UIApplication.didEnterBackgroundNotification
        let didBecomeActiveName = UIApplication.didBecomeActiveNotification
        #else
        let willResignName = Notification.Name("UIApplicationWillResignActiveNotification")
        let didBackgroundName = Notification.Name("UIApplicationDidEnterBackgroundNotification")
        let didBecomeActiveName = Notification.Name("UIApplicationDidBecomeActiveNotification")
        #endif

        let center = NotificationCenter.default
        let resignToken = center.addObserver(
            forName: willResignName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAppBackgrounded()
            }
        }

        let backgroundToken = center.addObserver(
            forName: didBackgroundName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAppBackgrounded()
            }
        }

        let activeToken = center.addObserver(
            forName: didBecomeActiveName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isAppActive = true
            }
        }

        lifecycleObservers = [resignToken, backgroundToken, activeToken]
    }
}
