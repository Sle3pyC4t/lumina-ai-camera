import Combine
import CoreGraphics
@preconcurrency import CoreHaptics
@preconcurrency import CoreMotion
import Foundation
import LuminaCore
import UIKit

/// Snapshot of gimbal-lock-free rear-camera orientation captured at the exact instant
/// a viewfinder frame is sent to DeepSeek AI Director.
public struct MotionAttitudeSnapshot: Equatable, Sendable {
    /// Camera tilt up/down in degrees (`0°` = horizontal level, `+` = tilted up, `-` = tilted down).
    public let pitchDegrees: Double
    /// Portrait horizon roll in degrees (`0°` = upright level, `+` = clockwise, `-` = counter-clockwise).
    public let rollDegrees: Double
    /// Horizontal pan heading in degrees (`+` = panned right / CW from above, `-` = panned left / CCW).
    public let yawDegrees: Double
    /// True when the phone is upright enough for horizon level display.
    public let isUprightForHorizon: Bool
    /// True when horizontal heading projection is reliable (`horizMag > 0.25`).
    public let isHeadingReliable: Bool
    /// Monotonic system uptime timestamp when this attitude was sampled.
    public let timestamp: TimeInterval

    public init(
        pitchDegrees: Double,
        rollDegrees: Double,
        yawDegrees: Double,
        isUprightForHorizon: Bool = true,
        isHeadingReliable: Bool = true,
        timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        self.pitchDegrees = pitchDegrees
        self.rollDegrees = rollDegrees
        self.yawDegrees = yawDegrees
        self.isUprightForHorizon = isUprightForHorizon
        self.isHeadingReliable = isHeadingReliable
        self.timestamp = timestamp
    }

    public init(
        orientation: PortraitCameraOrientation,
        timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        self.pitchDegrees = orientation.pitchDegrees
        self.rollDegrees = orientation.rollDegrees
        self.yawDegrees = orientation.headingDegrees
        self.isUprightForHorizon = orientation.isUprightForHorizon
        self.isHeadingReliable = orientation.isHeadingReliable
        self.timestamp = timestamp
    }

    public var portraitOrientation: PortraitCameraOrientation {
        PortraitCameraOrientation(
            pitchDegrees: pitchDegrees,
            rollDegrees: rollDegrees,
            headingDegrees: yawDegrees,
            isUprightForHorizon: isUprightForHorizon,
            isHeadingReliable: isHeadingReliable
        )
    }
}

/// Real-time 60Hz gimbal-lock-free motion & haptic lock-in tracker bridging one-shot AI `SpatialGuidance`
/// to calm, non-flickering viewfinder visual cues, target reticle alignment, and offline horizon level.
///
/// Architecture (V2.1 gimbal-lock elimination):
/// - Projects the rear camera optical axis directly through `CMDeviceMotion.attitude.rotationMatrix`
///   via `LuminaCore.MotionMath.extractPortraitOrientation(rotationMatrix:gravity:)` — completely
///   eliminating Euler `attitude.yaw` gimbal lock at upright portrait `pitch ≈ 90°`.
/// - Delegates all alignment math, human-friendly sweet-spot (`3.8°`/`6.0°`), roll anti-hijack gating,
///   `0.60s` direction-hold hysteresis, `+2.5°` axis-switch margin, and `15s` auto-expire to
///   `LuminaCore.GuidanceStateMachine`.
/// - Uses `CMMotionManager.startDeviceMotionUpdates` (zero iOS privacy prompts) and `CoreHaptics`
///   double-detent lock-in feedback.
@MainActor
public final class MotionGuidanceTracker: ObservableObject {

    // MARK: - Published 60Hz HUD State

    /// True while `CMMotionManager` is actively streaming 60Hz updates.
    @Published public private(set) var isTrackingActive: Bool = false
    /// Atomic alignment state emitted by `GuidanceStateMachine` (arrow, label, dot, and style never diverge).
    @Published public private(set) var alignmentState: GuidanceAlignmentState = .idle
    /// Single, calm HUD visual mode (`.none`, `.reticle`, `.levelOnly`, `.distance`, `.aligned`).
    @Published public private(set) var activeVisualStyle: GuidanceVisualStyle = .none
    /// True when an active AI `SpatialGuidance` target is currently being tracked on screen.
    @Published public private(set) var hasActiveGuidance: Bool = false
    /// True while user has reached the sweet spot and a Verify-on-Align AI frame check is in flight (~0.6s).
    @Published public private(set) var isAwaitingVerification: Bool = false
    /// Short plain-Chinese reason explaining *why* AI is guiding (e.g., `"避开左侧窗框"` / `"窗框已避开"`).
    @Published public private(set) var liveReasonShort: String? = nil
    /// Recommended optical zoom factor when AI suggests `.zoomIn` / `.zoomOut` (e.g., `2.0`).
    @Published public private(set) var recommendedZoomFactor: Double? = nil

    /// Normalized horizontal target reticle offset (`-1.0 ... +1.0`; `0.0` = centered in ring; `+` = pan right).
    @Published public private(set) var dotOffsetX: Double = 0.0
    /// Normalized vertical target reticle offset (`-1.0 ... +1.0`; `0.0` = centered in ring; `-` = tilt up, `+` = down).
    @Published public private(set) var dotOffsetY: Double = 0.0
    /// Remaining roll correction needed to match target horizon (degrees; `0` when roll gating is inactive).
    @Published public private(set) var rollErrorDegrees: Double = 0.0

    /// Live movement direction updated atomically with `0.60s` anti-flicker hold hysteresis.
    @Published public private(set) var liveDirection: MoveDirection = .holdStill
    /// Live movement magnitude updated at 60Hz.
    @Published public private(set) var liveAmount: MoveAmount = .none
    /// Concise 2–4 Chinese char cue (`往左移`, `蹲低点`, `凑近点`, `拿正一点`, `完美`).
    @Published public private(set) var liveShortLabel: String = MoveDirection.holdStill.defaultShortLabel
    /// Alignment progress (`0.0 ... 1.0`, `1.0` = dead center inside sweet spot).
    @Published public private(set) var alignmentProgress: Double = 0.0
    /// True when user has entered and dwelled inside the target sweet spot (emerald lock-in state).
    @Published public private(set) var isAligned: Bool = false

    /// Continuous offline portrait horizon tilt in degrees (`-45...45`, `0°` = perfectly level).
    @Published public private(set) var horizonRollDegrees: Double = 0.0
    /// True when offline horizon tilt is crisp-level (`<= 1.5°`, with hysteresis to `2.2°`).
    @Published public private(set) var isHorizonLevel: Bool = false
    /// True when device is upright (not pointed straight down/up) and within `±12°` of level.
    @Published public private(set) var isWithinHorizonIndicatorRange: Bool = false

    /// Enables or mutes lock-in haptic taps.
    @Published public var hapticsEnabled: Bool = true

    /// Active UI interface orientation (`portrait` / `landscapeLeft` / `landscapeRight`) driving
    /// exact landscape horizon level, directional arrows, and reticle alignment.
    @Published public var interfaceOrientation: CameraInterfaceOrientation = .portrait {
        didSet {
            guard interfaceOrientation != oldValue else { return }
            orientationLock.lock()
            protectedInterfaceOrientation = interfaceOrientation
            orientationLock.unlock()
            // Snap horizon smoothing cleanly on 90° rotation and clear any stale cross-orientation AI target.
            hasHorizonSample = false
            if stateMachine.hasActiveGuidance {
                clearGuidance()
            }
        }
    }

    /// True when the front-facing selfie camera is active so pitch, yaw, and roll signs match the mirrored preview (#109 P0-4).
    @Published public var isFrontCamera: Bool = false {
        didSet {
            guard isFrontCamera != oldValue else { return }
            orientationLock.lock()
            protectedIsFrontCamera = isFrontCamera
            orientationLock.unlock()
            hasHorizonSample = false
            hasReliableHeading = false
            if stateMachine.hasActiveGuidance {
                clearGuidance()
            }
        }
    }

    /// Invoked on `@MainActor` the instant the user enters and dwells inside the target sweet spot
    /// when `requiresVisualVerification` is enabled, prompting the viewfinder to capture a fresh
    /// verification frame for AI confirmation.
    public var onReadyForVisualVerification: (() -> Void)?

    // MARK: - Private Motion, State Machine & Haptics

    private static let hapticCooldownSeconds: TimeInterval = 0.9

    private nonisolated(unsafe) let motionManager = CMMotionManager()
    private let motionQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.lumina.camera.motion.queue"
        queue.qualityOfService = .userInteractive
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    private var stateMachine: GuidanceStateMachine
    private let orientationLock = NSLock()
    private nonisolated(unsafe) var protectedInterfaceOrientation: CameraInterfaceOrientation = .portrait
    private nonisolated(unsafe) var protectedIsFrontCamera: Bool = false
    private var latestOrientation: PortraitCameraOrientation?
    private var lastReliableHeadingDegrees: Double = 0.0
    private var hasReliableHeading: Bool = false
    private var smoothedHorizonRoll: Double = 0.0
    private var hasHorizonSample: Bool = false

    private var lastLockHapticTimestamp: TimeInterval = 0
    private nonisolated(unsafe) var hapticEngine: CHHapticEngine?

    // MARK: - Initialization & Lifecycle

    public init(
        hapticsEnabled: Bool = true,
        configuration: GuidanceStateMachine.Configuration = .default
    ) {
        self.hapticsEnabled = hapticsEnabled
        self.stateMachine = GuidanceStateMachine(configuration: configuration)
        prepareHapticEngine()
    }

    deinit {
        motionManager.stopDeviceMotionUpdates()
        hapticEngine?.stop(completionHandler: nil)
    }

    /// Starts 60Hz `CMMotionManager` sensor fusion (zero system permission prompts).
    public func start() {
        guard motionManager.isDeviceMotionAvailable else { return }
        guard !motionManager.isDeviceMotionActive else {
            isTrackingActive = true
            return
        }

        motionManager.deviceMotionUpdateInterval = 1.0 / 60.0
        motionManager.startDeviceMotionUpdates(
            using: .xArbitraryZVertical,
            to: motionQueue
        ) { [weak self] motion, _ in
            guard let self = self, let motion = motion else { return }
            let (activeInterface, frontCamera) = self.currentSensorContextSnapshot()
            let rawOrientation = Self.extractOrientation(
                from: motion,
                interfaceOrientation: activeInterface,
                isFrontCamera: frontCamera
            )
            let timestamp = ProcessInfo.processInfo.systemUptime
            Task { @MainActor [weak self] in
                self?.processOrientationSample(rawOrientation, at: timestamp)
            }
        }
        isTrackingActive = true
        restartHapticEngineIfNeeded()
    }

    /// Pauses `CMMotionManager` updates (e.g., when app backgrounds or Darkroom full-screen cover opens).
    public func stop() {
        if motionManager.isDeviceMotionActive {
            motionManager.stopDeviceMotionUpdates()
        }
        isTrackingActive = false
        hapticEngine?.stop(completionHandler: nil)
    }

    // MARK: - Anchor & Guidance Target API

    /// Captures the current gimbal-lock-free portrait orientation right when a frame is sent to AI Director.
    public func snapshotAnchorAttitude() -> MotionAttitudeSnapshot? {
        if let latest = latestOrientation {
            return MotionAttitudeSnapshot(
                orientation: latest,
                timestamp: ProcessInfo.processInfo.systemUptime
            )
        }
        if let motion = motionManager.deviceMotion {
            let (activeInterface, frontCamera) = currentSensorContextSnapshot()
            let stabilized = stabilizeHeading(
                Self.extractOrientation(
                    from: motion,
                    interfaceOrientation: activeInterface,
                    isFrontCamera: frontCamera
                )
            )
            latestOrientation = stabilized
            return MotionAttitudeSnapshot(
                orientation: stabilized,
                timestamp: ProcessInfo.processInfo.systemUptime
            )
        }
        return nil
    }

    /// Computes the maximum angular drift in degrees (`max(|Δyaw|, |Δpitch|, |Δroll|)`) between
    /// `anchor` (captured when a frame was dispatched to AI) and the latest live sensor orientation,
    /// allowing the viewfinder to discard stale responses when the phone moved `>28°` over LTE (#111 Gate 2 #3).
    public func angularDriftDegrees(from anchor: MotionAttitudeSnapshot) -> Double {
        guard let current = latestOrientation else { return 0.0 }
        let dYaw = abs(MotionMath.shortestAngleDeltaDegrees(from: anchor.yawDegrees, to: current.headingDegrees))
        let dPitch = abs(current.pitchDegrees - anchor.pitchDegrees)
        let dRoll = abs(current.rollDegrees - anchor.rollDegrees)
        return max(dYaw, max(dPitch, dRoll))
    }

    /// Installs a new AI `SpatialGuidance` target relative to the frame capture `anchor` attitude
    /// and begins driving calm, anti-flicker 60fps alignment cues.
    ///
    /// - Parameters:
    ///   - guidance: Spatial instruction from DeepSeek Director (passing `nil` clears active guidance).
    ///   - anchor: Orientation snapshot captured at the moment the frame was grabbed.
    ///   - zoomFactor: Active display zoom factor (used for point-to-angle projection if needed).
    ///   - reasonShort: Concise plain-Chinese reason (e.g. `"避开左侧窗框"`) shown under the action cue.
    ///   - requiresVisualVerification: When `true` (default for non-aligned cues), entering the sweet spot
    ///     triggers a light single tick + `onReadyForVisualVerification` instead of immediately declaring `"完美"`.
    public func applyGuidance(
        _ guidance: SpatialGuidance?,
        anchor: MotionAttitudeSnapshot?,
        zoomFactor: Double = 1.0,
        reasonShort: String? = nil,
        requiresVisualVerification: Bool = true
    ) {
        guard let guidance = guidance else {
            clearGuidance()
            return
        }

        let trimmedReason = reasonShort?.trimmingCharacters(in: .whitespacesAndNewlines)
        liveReasonShort = (trimmedReason?.isEmpty == false) ? trimmedReason : nil
        recommendedZoomFactor = guidance.recommendedZoomFactor
        isAwaitingVerification = false

        let now = ProcessInfo.processInfo.systemUptime
        let anchorOrientation = anchor?.portraitOrientation
            ?? latestOrientation
            ?? PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 0)
        let currentOrientation = latestOrientation ?? anchorOrientation

        let nextState = stateMachine.setTarget(
            guidance,
            anchor: anchorOrientation,
            current: currentOrientation,
            zoomFactor: zoomFactor,
            now: now,
            requiresVisualVerification: requiresVisualVerification
        )
        publishAlignmentState(nextState)
    }

    /// Confirms AI visual verification passed (or timed out safely after 2.5s): clears verification state,
    /// snaps to emerald lock-in (`isAligned = true`), updates optional reason, and fires celebratory double-detent haptic.
    public func confirmVerificationAligned(
        reasonShort: String? = nil,
        shortLabel: String = "完美"
    ) {
        isAwaitingVerification = false
        if let reason = reasonShort?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
            liveReasonShort = reason
        }
        recommendedZoomFactor = nil

        let nextState = stateMachine.confirmVisualVerificationAligned(shortLabel: shortLabel)
        publishAlignmentState(nextState)
    }

    /// Clears pending visual verification state cleanly (e.g., on network failure or before applying a follow-up adjustment) (#112 P0-A).
    public func clearVerificationPending() {
        isAwaitingVerification = false
        stateMachine.cancelVisualVerification()
    }

    /// Clears active spatial guidance cleanly (after shutter, user `✕` tap, Auto-Guide OFF, or 15s auto-expire).
    public func clearGuidance() {
        isAwaitingVerification = false
        liveReasonShort = nil
        recommendedZoomFactor = nil
        stateMachine.clear()
        publishAlignmentState(.idle)
    }

    // MARK: - 60Hz Sensor Fusion -> Gimbal-Lock-Free MotionMath

    private nonisolated func currentSensorContextSnapshot() -> (CameraInterfaceOrientation, Bool) {
        orientationLock.lock()
        defer { orientationLock.unlock() }
        return (protectedInterfaceOrientation, protectedIsFrontCamera)
    }

    private nonisolated static func extractOrientation(
        from motion: CMDeviceMotion,
        interfaceOrientation: CameraInterfaceOrientation,
        isFrontCamera: Bool
    ) -> PortraitCameraOrientation {
        let rm = motion.attitude.rotationMatrix
        let matrix = RotationMatrix3x3(
            m11: rm.m11, m12: rm.m12, m13: rm.m13,
            m21: rm.m21, m22: rm.m22, m23: rm.m23,
            m31: rm.m31, m32: rm.m32, m33: rm.m33
        )
        let g = motion.gravity
        let gravity = GravityVector3(x: g.x, y: g.y, z: g.z)
        return MotionMath.extractOrientation(
            rotationMatrix: matrix,
            gravity: gravity,
            interfaceOrientation: interfaceOrientation,
            isFrontCamera: isFrontCamera
        )
    }

    /// Preserves the last reliable heading whenever the phone points nearly straight up/down (`!isHeadingReliable`).
    private func stabilizeHeading(_ raw: PortraitCameraOrientation) -> PortraitCameraOrientation {
        let heading: Double
        if raw.isHeadingReliable {
            lastReliableHeadingDegrees = raw.headingDegrees
            hasReliableHeading = true
            heading = raw.headingDegrees
        } else if hasReliableHeading {
            heading = lastReliableHeadingDegrees
        } else {
            heading = raw.headingDegrees
        }

        return PortraitCameraOrientation(
            pitchDegrees: raw.pitchDegrees,
            rollDegrees: raw.rollDegrees,
            headingDegrees: heading,
            isUprightForHorizon: raw.isUprightForHorizon,
            isHeadingReliable: raw.isHeadingReliable
        )
    }

    private func processOrientationSample(_ rawOrientation: PortraitCameraOrientation, at now: TimeInterval) {
        let orientation = stabilizeHeading(rawOrientation)
        latestOrientation = orientation

        // 1. Offline horizon level smoothing (EMA alpha = 0.25)
        if !hasHorizonSample {
            smoothedHorizonRoll = orientation.rollDegrees
            hasHorizonSample = true
        } else {
            smoothedHorizonRoll = smoothedHorizonRoll * 0.75 + orientation.rollDegrees * 0.25
        }
        horizonRollDegrees = smoothedHorizonRoll

        let absHorizon = abs(smoothedHorizonRoll)
        isWithinHorizonIndicatorRange = orientation.isUprightForHorizon && absHorizon <= 12.0
        if isHorizonLevel {
            isHorizonLevel = orientation.isUprightForHorizon && absHorizon <= 2.2
        } else {
            isHorizonLevel = orientation.isUprightForHorizon && absHorizon <= 1.5
        }

        // 2. Advance pure-Swift anti-flicker alignment state machine
        guard stateMachine.hasActiveGuidance else { return }
        let nextState = stateMachine.update(orientation: orientation, now: now)
        if nextState.shouldAutoDismiss {
            clearGuidance()
            return
        }
        publishAlignmentState(nextState)
    }

    private func publishAlignmentState(_ state: GuidanceAlignmentState) {
        alignmentState = state
        activeVisualStyle = state.visualStyle
        hasActiveGuidance = state.hasActiveGuidance
        dotOffsetX = state.dotOffsetX
        dotOffsetY = state.dotOffsetY
        rollErrorDegrees = state.rollErrorDegrees
        liveDirection = state.liveDirection
        liveAmount = state.liveAmount
        liveShortLabel = state.liveShortLabel
        alignmentProgress = state.alignmentProgress
        isAligned = state.isAligned

        if state.needsVisualVerification {
            isAwaitingVerification = true
            triggerVerificationReadyTick()
            onReadyForVisualVerification?()
        } else if state.justLockedIn {
            isAwaitingVerification = false
            triggerLockInHaptic()
        } else if !state.hasActiveGuidance {
            isAwaitingVerification = false
        }
    }

    // MARK: - CoreHaptics Feedback (Single Light Verification Tick vs Double-Detent Lock-In)

    private func prepareHapticEngine() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            let engine = try CHHapticEngine()
            engine.isAutoShutdownEnabled = true
            engine.resetHandler = { [weak self] in
                Task { @MainActor [weak self] in
                    self?.restartHapticEngineIfNeeded()
                }
            }
            engine.stoppedHandler = { _ in }
            hapticEngine = engine
        } catch {
            hapticEngine = nil
        }
    }

    private func restartHapticEngineIfNeeded() {
        guard let engine = hapticEngine else { return }
        try? engine.start()
    }

    /// Subtle single light tap when the user enters the target sweet spot and AI verification begins.
    private func triggerVerificationReadyTick() {
        guard hapticsEnabled else { return }

        if let engine = hapticEngine, CHHapticEngine.capabilitiesForHardware().supportsHaptics {
            do {
                try engine.start()
                let lightTap = CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.42),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.65)
                    ],
                    relativeTime: 0.0
                )
                let pattern = try CHHapticPattern(events: [lightTap], parameters: [])
                let player = try engine.makePlayer(with: pattern)
                try player.start(atTime: CHHapticTimeImmediate)
                return
            } catch {
                // Fall back to UIImpactFeedbackGenerator below.
            }
        }

        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.prepare()
        generator.impactOccurred(intensity: 0.6)
    }

    /// Celebratory crisp double-detent haptic when AI confirms the shot is clean and locked in!
    private func triggerLockInHaptic() {
        guard hapticsEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastLockHapticTimestamp) >= Self.hapticCooldownSeconds else { return }
        lastLockHapticTimestamp = now

        if let engine = hapticEngine, CHHapticEngine.capabilitiesForHardware().supportsHaptics {
            do {
                try engine.start()
                let tap1 = CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.65),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.85)
                    ],
                    relativeTime: 0.0
                )
                let tap2 = CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.90),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.95)
                    ],
                    relativeTime: 0.065
                )
                let pattern = try CHHapticPattern(events: [tap1, tap2], parameters: [])
                let player = try engine.makePlayer(with: pattern)
                try player.start(atTime: CHHapticTimeImmediate)
                return
            } catch {
                // Fall back to UINotificationFeedbackGenerator below.
            }
        }

        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.success)
    }
}
