import Combine
import CoreGraphics
@preconcurrency import CoreHaptics
@preconcurrency import CoreMotion
import Foundation
import LuminaCore
import UIKit

/// Snapshot of device physical orientation in portrait camera coordinates captured at the exact
/// instant a viewfinder frame is sent to DeepSeek AI Director.
public struct MotionAttitudeSnapshot: Equatable, Sendable {
    /// Camera tilt up/down in degrees (`0°` = horizontal level, `+` = tilted up, `-` = tilted down).
    public let pitchDegrees: Double
    /// Portrait horizon roll in degrees (`0°` = upright level, `+` = clockwise, `-` = counter-clockwise).
    public let rollDegrees: Double
    /// Horizontal pan heading in degrees (`+` = panned right, `-` = panned left).
    public let yawDegrees: Double
    /// Monotonic system uptime timestamp when this attitude was sampled.
    public let timestamp: TimeInterval

    public init(
        pitchDegrees: Double,
        rollDegrees: Double,
        yawDegrees: Double,
        timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        self.pitchDegrees = pitchDegrees
        self.rollDegrees = rollDegrees
        self.yawDegrees = yawDegrees
        self.timestamp = timestamp
    }
}

/// Real-time 60Hz local motion & haptic lock-in tracker bridging one-shot AI `SpatialGuidance`
/// to instant zero-latency viewfinder visual arrows, target reticle alignment, and offline horizon level.
///
/// Uses `CMMotionManager.startDeviceMotionUpdates` (gyro + accelerometer sensor fusion — requires
/// ZERO system privacy prompts on iOS) and `CoreHaptics` crisp double-detent feedback upon sweet-spot lock-in.
@MainActor
public final class MotionGuidanceTracker: ObservableObject {

    // MARK: - Published 60Hz HUD State

    /// True while `CMMotionManager` is actively streaming 60Hz updates.
    @Published public private(set) var isTrackingActive: Bool = false
    /// True when an active AI `SpatialGuidance` target is currently being tracked on the reticle.
    @Published public private(set) var hasActiveGuidance: Bool = false

    /// Normalized horizontal target reticle offset (`-1.0 ... +1.0`; `0.0` = centered in ring; `+` = move/pan right).
    @Published public private(set) var dotOffsetX: Double = 0.0
    /// Normalized vertical target reticle offset (`-1.0 ... +1.0`; `0.0` = centered in ring; `-` = tilt/move up, `+` = down).
    @Published public private(set) var dotOffsetY: Double = 0.0
    /// Remaining roll correction needed to match target horizon (degrees).
    @Published public private(set) var rollErrorDegrees: Double = 0.0

    /// Live movement direction updated at 60Hz as the user moves/tilts the iPhone.
    @Published public private(set) var liveDirection: MoveDirection = .holdStill
    /// Live movement magnitude updated at 60Hz.
    @Published public private(set) var liveAmount: MoveAmount = .none
    /// Concise 2–4 Chinese char cue (`往左移`, `蹲低点`, `凑近点`, `完美`).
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

    /// Enables or mutes lock-in & horizon haptic taps.
    @Published public var hapticsEnabled: Bool = true

    // MARK: - Tuning Constants

    private static let enterAlignedThreshold: Double = 0.14
    private static let holdAlignedThreshold: Double = 0.22
    private static let enterRollThresholdDegrees: Double = 2.2
    private static let holdRollThresholdDegrees: Double = 3.5
    private static let lockInDwellSeconds: TimeInterval = 0.16
    private static let reticleSpanDegrees: Double = 14.0
    private static let hapticCooldownSeconds: TimeInterval = 0.9

    // MARK: - Private Motion & Haptics State

    private nonisolated(unsafe) let motionManager = CMMotionManager()
    private let motionQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.lumina.camera.motion.queue"
        queue.qualityOfService = .userInteractive
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    private var latestAttitude: MotionAttitudeSnapshot?
    private var smoothedHorizonRoll: Double = 0.0
    private var hasHorizonSample = false

    private struct ActiveTarget {
        let guidance: SpatialGuidance
        let targetPitchDegrees: Double
        let targetRollDegrees: Double
        let targetYawDegrees: Double
        /// True for pure step-distance instructions (`closer`/`back`) that gyro alone cannot measure.
        let isDistanceOnlyInstruction: Bool
    }

    private var activeTarget: ActiveTarget?
    private var alignedCandidateSince: TimeInterval?
    private var lastLockHapticTimestamp: TimeInterval = 0
    private nonisolated(unsafe) var hapticEngine: CHHapticEngine?

    // MARK: - Initialization & Lifecycle

    public init(hapticsEnabled: Bool = true) {
        self.hapticsEnabled = hapticsEnabled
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
            guard let motion = motion else { return }
            let sample = Self.extractSample(from: motion)
            Task { @MainActor [weak self] in
                self?.processMotionSample(sample)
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

    /// Captures the current attitude right when a viewfinder frame is sent to DeepSeek Director.
    public func snapshotAnchorAttitude() -> MotionAttitudeSnapshot? {
        if let latest = latestAttitude {
            return latest
        }
        if let motion = motionManager.deviceMotion {
            let sample = Self.extractSample(from: motion)
            latestAttitude = sample.attitude
            return sample.attitude
        }
        return nil
    }

    /// Installs a new AI `SpatialGuidance` target relative to the frame capture `anchor` attitude
    /// and immediately begins driving 60fps local alignment arrows, reticle dot, and haptic lock-in.
    public func applyGuidance(
        _ guidance: SpatialGuidance?,
        anchor: MotionAttitudeSnapshot?,
        zoomFactor: Double = 1.0
    ) {
        guard let rawGuidance = guidance else {
            clearGuidance()
            return
        }

        let sanitized = rawGuidance.clamped()
        let baseAttitude = anchor ?? latestAttitude ?? MotionAttitudeSnapshot(
            pitchDegrees: 0,
            rollDegrees: 0,
            yawDegrees: 0
        )

        // Already aligned from AI -> immediately lock in cleanly!
        if sanitized.isAligned || (sanitized.direction == .holdStill && sanitized.amount == .none) {
            activeTarget = ActiveTarget(
                guidance: sanitized,
                targetPitchDegrees: baseAttitude.pitchDegrees,
                targetRollDegrees: baseAttitude.rollDegrees,
                targetYawDegrees: baseAttitude.yawDegrees,
                isDistanceOnlyInstruction: false
            )
            hasActiveGuidance = true
            dotOffsetX = 0.0
            dotOffsetY = 0.0
            rollErrorDegrees = 0.0
            liveDirection = .holdStill
            liveAmount = .none
            liveShortLabel = sanitized.shortLabel
            alignmentProgress = 1.0

            let wasAligned = isAligned
            isAligned = true
            alignedCandidateSince = ProcessInfo.processInfo.systemUptime
            if !wasAligned {
                triggerLockInHaptic()
            }
            return
        }

        // Compute angular deltas from explicit AI degrees, point projection, or direction fallback.
        var yawDelta = sanitized.yawDeltaDegrees
        var pitchDelta = sanitized.pitchDeltaDegrees
        var rollDelta = sanitized.rollDeltaDegrees

        if abs(yawDelta) < 0.5 && abs(pitchDelta) < 0.5,
           let subject = sanitized.currentSubjectPoint,
           let target = sanitized.targetPoint {
            let safeZoom = max(zoomFactor.isFinite ? zoomFactor : 1.0, 0.5)
            let hFOV = 55.0 / safeZoom
            let vFOV = 70.0 / safeZoom
            // Subject right of target (subject.x > target.x) -> pan camera right (+yaw) to move subject left.
            yawDelta = Self.clamp((subject.x - target.x) * hFOV, -30.0, 30.0)
            // Subject above target (subject.y < target.y) -> tilt camera up (+pitch) to move subject down.
            pitchDelta = Self.clamp((target.y - subject.y) * vFOV, -30.0, 30.0)
        }

        let isDistanceOnly = (sanitized.direction == .closer || sanitized.direction == .back)
            && abs(yawDelta) < 1.0
            && abs(pitchDelta) < 1.0
            && abs(rollDelta) < 1.0

        // Synthesize fallback reticle offset when AI gave a direction + amount without numeric degrees.
        if !isDistanceOnly && abs(yawDelta) < 0.5 && abs(pitchDelta) < 0.5 && abs(rollDelta) < 0.5 {
            let magnitude: Double
            switch sanitized.amount {
            case .none: magnitude = 0.0
            case .small: magnitude = 4.5
            case .medium: magnitude = 8.5
            case .large: magnitude = 13.5
            }
            switch sanitized.direction {
            case .left: yawDelta = -magnitude
            case .right: yawDelta = magnitude
            case .up, .tiltUp: pitchDelta = magnitude
            case .down, .tiltDown: pitchDelta = -magnitude
            case .levelLeft: rollDelta = -min(magnitude, 10.0)
            case .levelRight: rollDelta = min(magnitude, 10.0)
            case .closer, .back, .holdStill: break
            }
        }

        activeTarget = ActiveTarget(
            guidance: sanitized,
            targetPitchDegrees: Self.clamp(baseAttitude.pitchDegrees + pitchDelta, -85.0, 85.0),
            targetRollDegrees: Self.clamp(baseAttitude.rollDegrees + rollDelta, -45.0, 45.0),
            targetYawDegrees: Self.wrapDegrees(baseAttitude.yawDegrees + yawDelta),
            isDistanceOnlyInstruction: isDistanceOnly
        )

        hasActiveGuidance = true
        isAligned = false
        alignedCandidateSince = nil
        liveDirection = sanitized.direction
        liveAmount = sanitized.amount
        liveShortLabel = sanitized.shortLabel

        // Evaluate immediately against current attitude so UI shows instant arrow/dot on frame 0.
        let current = latestAttitude ?? baseAttitude
        evaluateAlignment(against: current, now: ProcessInfo.processInfo.systemUptime)
    }

    /// Clears active spatial guidance cleanly (e.g., right after shutter capture or disabling AI guidance).
    public func clearGuidance() {
        activeTarget = nil
        hasActiveGuidance = false
        dotOffsetX = 0.0
        dotOffsetY = 0.0
        rollErrorDegrees = 0.0
        liveDirection = .holdStill
        liveAmount = .none
        liveShortLabel = MoveDirection.holdStill.defaultShortLabel
        alignmentProgress = 0.0
        isAligned = false
        alignedCandidateSince = nil
    }

    // MARK: - 60Hz Sensor Processing

    private struct MotionSample: Sendable {
        let attitude: MotionAttitudeSnapshot
        let isUprightForHorizon: Bool
    }

    private nonisolated static func extractSample(from motion: CMDeviceMotion) -> MotionSample {
        let g = motion.gravity
        let radToDeg = 180.0 / Double.pi

        // Portrait horizon roll: 0° = vertical upright, +CW, -CCW.
        let rawRoll = atan2(g.x, -g.y) * radToDeg
        let clampedRoll = clamp(rawRoll, -45.0, 45.0)

        // Pitch: 0° = level horizontal rear camera, +up toward sky, -down toward ground (zero gimbal lock).
        let horizontalMag = hypot(g.x, g.y)
        let pitchDeg = atan2(g.z, max(horizontalMag, 1e-4)) * radToDeg

        // Yaw: negate right-handed Z-up yaw so +yaw = pan right, -yaw = pan left.
        let yawDeg = wrapDegrees(-motion.attitude.yaw * radToDeg)

        let isUpright = abs(g.z) < 0.85
        let snapshot = MotionAttitudeSnapshot(
            pitchDegrees: pitchDeg,
            rollDegrees: clampedRoll,
            yawDegrees: yawDeg,
            timestamp: ProcessInfo.processInfo.systemUptime
        )
        return MotionSample(attitude: snapshot, isUprightForHorizon: isUpright)
    }

    private func processMotionSample(_ sample: MotionSample) {
        latestAttitude = sample.attitude

        // 1. Offline horizon level smoothing (EMA alpha = 0.25)
        if !hasHorizonSample {
            smoothedHorizonRoll = sample.attitude.rollDegrees
            hasHorizonSample = true
        } else {
            smoothedHorizonRoll = smoothedHorizonRoll * 0.75 + sample.attitude.rollDegrees * 0.25
        }
        horizonRollDegrees = smoothedHorizonRoll

        let absHorizon = abs(smoothedHorizonRoll)
        isWithinHorizonIndicatorRange = sample.isUprightForHorizon && absHorizon <= 12.0
        if isHorizonLevel {
            isHorizonLevel = sample.isUprightForHorizon && absHorizon <= 2.2
        } else {
            isHorizonLevel = sample.isUprightForHorizon && absHorizon <= 1.5
        }

        // 2. Live AI target reticle tracking
        if activeTarget != nil {
            evaluateAlignment(against: sample.attitude, now: sample.attitude.timestamp)
        }
    }

    private func evaluateAlignment(against current: MotionAttitudeSnapshot, now: TimeInterval) {
        guard let target = activeTarget else { return }

        if target.isDistanceOnlyInstruction {
            dotOffsetX = 0.0
            dotOffsetY = 0.0
            rollErrorDegrees = 0.0
            liveDirection = target.guidance.direction
            liveAmount = target.guidance.amount
            liveShortLabel = target.guidance.shortLabel
            alignmentProgress = 0.35
            isAligned = false
            return
        }

        // Remaining angular error needed to reach target (+yaw = pan right, +pitch = tilt up, +roll = rotate CW).
        let errYaw = Self.shortestAngleDeltaDegrees(from: current.yawDegrees, to: target.targetYawDegrees)
        let errPitch = target.targetPitchDegrees - current.pitchDegrees
        let errRoll = target.targetRollDegrees - current.rollDegrees

        let rawX = Self.clamp(errYaw / Self.reticleSpanDegrees, -1.0, 1.0)
        // SwiftUI Y increases downward, so tilting UP (+errPitch) puts the target dot above center (-Y).
        let rawY = Self.clamp(-errPitch / Self.reticleSpanDegrees, -1.0, 1.0)
        let rollNorm = abs(errRoll) / 10.0

        // Smooth reticle dot gently at 60Hz.
        let alpha = 0.32
        let nextX = dotOffsetX * (1.0 - alpha) + rawX * alpha
        let nextY = dotOffsetY * (1.0 - alpha) + rawY * alpha
        let radialError = hypot(nextX, nextY)
        let combinedError = max(radialError, rollNorm * 0.6)

        rollErrorDegrees = errRoll
        alignmentProgress = Self.clamp(1.0 - combinedError, 0.0, 1.0)

        if isAligned {
            if combinedError < Self.holdAlignedThreshold && abs(errRoll) < Self.holdRollThresholdDegrees {
                // Magnetic snap inside sweet spot.
                dotOffsetX = 0.0
                dotOffsetY = 0.0
                liveDirection = .holdStill
                liveAmount = .none
                liveShortLabel = MoveDirection.holdStill.defaultShortLabel
                return
            } else {
                // User moved clearly out of sweet spot -> resume live directional cue.
                isAligned = false
                alignedCandidateSince = nil
            }
        } else {
            if combinedError < Self.enterAlignedThreshold && abs(errRoll) < Self.enterRollThresholdDegrees {
                if let since = alignedCandidateSince {
                    if (now - since) >= Self.lockInDwellSeconds {
                        isAligned = true
                        dotOffsetX = 0.0
                        dotOffsetY = 0.0
                        liveDirection = .holdStill
                        liveAmount = .none
                        liveShortLabel = MoveDirection.holdStill.defaultShortLabel
                        alignmentProgress = 1.0
                        triggerLockInHaptic()
                        return
                    }
                } else {
                    alignedCandidateSince = now
                }
            } else {
                alignedCandidateSince = nil
            }
        }

        dotOffsetX = nextX
        dotOffsetY = nextY

        // Dynamically derive the dominant live direction so if the user overshoots, the arrow flips instantly.
        let resolvedDir: MoveDirection
        if abs(errRoll) >= 3.0 && abs(errRoll) >= max(abs(errYaw), abs(errPitch)) {
            resolvedDir = errRoll > 0 ? .levelRight : .levelLeft
        } else if abs(errYaw) >= abs(errPitch) {
            resolvedDir = errYaw > 0 ? .right : .left
        } else {
            // Preserve AI's physical raise/lower semantics (`up`/`down`) if original direction matched the sign.
            if errPitch > 0 {
                resolvedDir = (target.guidance.direction == .up) ? .up : .tiltUp
            } else {
                resolvedDir = (target.guidance.direction == .down) ? .down : .tiltDown
            }
        }

        let resolvedAmount: MoveAmount
        if combinedError < 0.28 {
            resolvedAmount = .small
        } else if combinedError < 0.62 {
            resolvedAmount = .medium
        } else {
            resolvedAmount = .large
        }

        liveDirection = resolvedDir
        liveAmount = resolvedAmount
        // Use AI's concise label if live direction matches AI's original direction; otherwise use crisp live label.
        if resolvedDir == target.guidance.direction && !target.guidance.shortLabel.isEmpty {
            liveShortLabel = target.guidance.shortLabel
        } else {
            liveShortLabel = resolvedDir.defaultShortLabel
        }
    }

    // MARK: - CoreHaptics Double-Detent Lock-In Feedback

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
                // Fall back to UIImpactFeedbackGenerator below.
            }
        }

        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.success)
    }

    // MARK: - Angle Math Utilities

    private nonisolated static func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        guard value.isFinite else { return (lower + upper) * 0.5 }
        return min(max(value, lower), upper)
    }

    private nonisolated static func wrapDegrees(_ degrees: Double) -> Double {
        var wrapped = degrees.truncatingRemainder(dividingBy: 360.0)
        if wrapped > 180.0 { wrapped -= 360.0 }
        if wrapped < -180.0 { wrapped += 360.0 }
        return wrapped
    }

    private nonisolated static func shortestAngleDeltaDegrees(from current: Double, to target: Double) -> Double {
        wrapDegrees(target - current)
    }
}
