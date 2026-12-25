import Foundation

// MARK: - 3D Orientation Primitives

/// Pure-Swift 3×3 rotation matrix mirroring Apple's `CMRotationMatrix` (`m11...m33`).
/// Foundation-only and cross-platform between macOS and iOS.
public struct RotationMatrix3x3: Equatable, Hashable, Sendable {
    public let m11: Double
    public let m12: Double
    public let m13: Double
    public let m21: Double
    public let m22: Double
    public let m23: Double
    public let m31: Double
    public let m32: Double
    public let m33: Double

    public static let identity = RotationMatrix3x3(
        m11: 1, m12: 0, m13: 0,
        m21: 0, m22: 1, m23: 0,
        m31: 0, m32: 0, m33: 1
    )

    public init(
        m11: Double, m12: Double, m13: Double,
        m21: Double, m22: Double, m23: Double,
        m31: Double, m32: Double, m33: Double
    ) {
        self.m11 = m11; self.m12 = m12; self.m13 = m13
        self.m21 = m21; self.m22 = m22; self.m23 = m23
        self.m31 = m31; self.m32 = m32; self.m33 = m33
    }

    public var transposed: RotationMatrix3x3 {
        RotationMatrix3x3(
            m11: m11, m12: m21, m13: m31,
            m21: m12, m22: m22, m23: m32,
            m31: m13, m32: m23, m33: m33
        )
    }

    /// Right-handed rotation about the X axis by `degrees`.
    public static func rotationX(degrees: Double) -> RotationMatrix3x3 {
        let rad = degrees * Double.pi / 180.0
        let c = cos(rad)
        let s = sin(rad)
        return RotationMatrix3x3(
            m11: 1, m12: 0, m13: 0,
            m21: 0, m22: c, m23: -s,
            m31: 0, m32: s, m33: c
        )
    }

    /// Right-handed rotation about the Y axis by `degrees`.
    public static func rotationY(degrees: Double) -> RotationMatrix3x3 {
        let rad = degrees * Double.pi / 180.0
        let c = cos(rad)
        let s = sin(rad)
        return RotationMatrix3x3(
            m11: c, m12: 0, m13: s,
            m21: 0, m22: 1, m23: 0,
            m31: -s, m32: 0, m33: c
        )
    }

    /// Right-handed rotation about the Z axis by `degrees`.
    public static func rotationZ(degrees: Double) -> RotationMatrix3x3 {
        let rad = degrees * Double.pi / 180.0
        let c = cos(rad)
        let s = sin(rad)
        return RotationMatrix3x3(
            m11: c, m12: -s, m13: 0,
            m21: s, m22: c, m23: 0,
            m31: 0, m32: 0, m33: 1
        )
    }

    /// Standard 3×3 matrix product `lhs * rhs`.
    public static func * (lhs: RotationMatrix3x3, rhs: RotationMatrix3x3) -> RotationMatrix3x3 {
        RotationMatrix3x3(
            m11: lhs.m11 * rhs.m11 + lhs.m12 * rhs.m21 + lhs.m13 * rhs.m31,
            m12: lhs.m11 * rhs.m12 + lhs.m12 * rhs.m22 + lhs.m13 * rhs.m32,
            m13: lhs.m11 * rhs.m13 + lhs.m12 * rhs.m23 + lhs.m13 * rhs.m33,
            m21: lhs.m21 * rhs.m11 + lhs.m22 * rhs.m21 + lhs.m23 * rhs.m31,
            m22: lhs.m21 * rhs.m12 + lhs.m22 * rhs.m22 + lhs.m23 * rhs.m32,
            m23: lhs.m21 * rhs.m13 + lhs.m22 * rhs.m23 + lhs.m23 * rhs.m33,
            m31: lhs.m31 * rhs.m11 + lhs.m32 * rhs.m21 + lhs.m33 * rhs.m31,
            m32: lhs.m31 * rhs.m12 + lhs.m32 * rhs.m22 + lhs.m33 * rhs.m32,
            m33: lhs.m31 * rhs.m13 + lhs.m32 * rhs.m23 + lhs.m33 * rhs.m33
        )
    }
}

/// Device-frame gravity acceleration unit vector mirroring `CMAcceleration` (`x, y, z`).
public struct GravityVector3: Equatable, Hashable, Sendable {
    public let x: Double
    public let y: Double
    public let z: Double

    /// Upright portrait gravity pulling straight down toward the bottom of the iPhone (`-Y`).
    public static let uprightPortrait = GravityVector3(x: 0, y: -1, z: 0)

    public init(x: Double, y: Double, z: Double) {
        self.x = x
        self.y = y
        self.z = z
    }
}

/// Active UI interface orientation matching `UIInterfaceOrientation` for portrait & landscape camera support.
public enum CameraInterfaceOrientation: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    /// Dynamic Island at top, USB-C at bottom (`gravity ≈ (0, -1, 0)` when upright level).
    case portrait
    /// `UIInterfaceOrientation.landscapeLeft`: Dynamic Island on right, USB-C on left (`gravity ≈ (+1, 0, 0)` when level).
    case landscapeLeft
    /// `UIInterfaceOrientation.landscapeRight`: Dynamic Island on left, USB-C on right, Camera Control on top (`gravity ≈ (-1, 0, 0)` when level).
    case landscapeRight
}

/// Gimbal-lock-free rear-camera orientation in active screen shooting coordinates.
public struct PortraitCameraOrientation: Equatable, Hashable, Sendable {
    /// Rear camera pitch relative to horizon in degrees (`0°` = horizontal, `+` = tilt up, `-` = tilt down).
    public let pitchDegrees: Double
    /// Portrait horizon roll in degrees (`0°` = upright level, `+` = tilted CW, `-` = tilted CCW, clamped `-45...45`).
    public let rollDegrees: Double
    /// Horizontal pan heading in degrees (`+` = pan right / CW from above, `-` = pan left / CCW, wrapped `-180...180`).
    public let headingDegrees: Double
    /// True when the phone is held upright enough (`|gravity.z| < 0.85`) for a meaningful horizon level indicator.
    public let isUprightForHorizon: Bool
    /// True when the rear camera is not pointing nearly straight up/down (`horizMag > 0.25`) so horizontal heading is reliable.
    public let isHeadingReliable: Bool

    public init(
        pitchDegrees: Double,
        rollDegrees: Double,
        headingDegrees: Double,
        isUprightForHorizon: Bool = true,
        isHeadingReliable: Bool = true
    ) {
        self.pitchDegrees = pitchDegrees
        self.rollDegrees = rollDegrees
        self.headingDegrees = headingDegrees
        self.isUprightForHorizon = isUprightForHorizon
        self.isHeadingReliable = isHeadingReliable
    }
}

// MARK: - MotionMath (Gimbal-Lock-Free Portrait Camera Orientation)

/// Pure-Swift rigid-body orientation utilities eliminating Euler gimbal lock at upright portrait `pitch ≈ 90°`.
public enum MotionMath: Sendable {

    private static let radToDeg = 180.0 / Double.pi

    /// Extracts gimbal-lock-free rear-camera orientation directly from a 3×3 rotation matrix and gravity vector
    /// for the active `interfaceOrientation` (`.portrait`, `.landscapeLeft`, or `.landscapeRight`).
    ///
    /// In CoreMotion (`xArbitraryZVertical`), the rear camera optical axis is `(0, 0, -1)` in device coordinates,
    /// while world gravity is `(0, 0, -1)` in world coordinates.
    /// - `headingDegrees` (+pan right) and `pitchDegrees` (+tilt up) are computed from the world rear-camera
    ///   forward vector and remain identical across portrait and landscape orientations with zero gimbal lock.
    /// - `rollDegrees` is computed relative to the active screen's `(screenRight, screenDown)` axes via
    ///   `atan2(dot(screenRight, gravity), dot(screenDown, gravity))`:
    ///   - `.portrait` (Dynamic Island top): `screenRight = +X`, `screenDown = -Y` -> `atan2(g.x, -g.y)`
    ///   - `.landscapeRight` (Dynamic Island left, USB-C right): `screenRight = -Y`, `screenDown = -X` -> `atan2(-g.y, -g.x)`
    ///   - `.landscapeLeft` (Dynamic Island right, USB-C left): `screenRight = +Y`, `screenDown = +X` -> `atan2(g.y, g.x)`
    public static func extractPortraitOrientation(
        rotationMatrix r: RotationMatrix3x3,
        gravity: GravityVector3,
        interfaceOrientation: CameraInterfaceOrientation = .portrait,
        isFrontCamera: Bool = false
    ) -> PortraitCameraOrientation {
        let gx = gravity.x.isFinite ? gravity.x : 0.0
        let gy = gravity.y.isFinite ? gravity.y : -1.0
        let gz = gravity.z.isFinite ? gravity.z : 0.0
        let gMag = sqrt(gx * gx + gy * gy + gz * gz)

        // Two candidate vectors: R^T * (0, 0, -1) and R * (0, 0, -1).
        let row3Neg = (x: -r.m31, y: -r.m32, z: -r.m33)
        let col3Neg = (x: -r.m13, y: -r.m23, z: -r.m33)

        let rearFwd: (x: Double, y: Double, z: Double)
        if gMag > 1e-4 {
            let ngx = gx / gMag
            let ngy = gy / gMag
            let ngz = gz / gMag
            let rowDotG = row3Neg.x * ngx + row3Neg.y * ngy + row3Neg.z * ngz
            let colDotG = col3Neg.x * ngx + col3Neg.y * ngy + col3Neg.z * ngz
            // Whichever candidate aligns closer with device-frame gravity is g_device; the other is rear-camera forward.
            if rowDotG >= colDotG {
                rearFwd = col3Neg
            } else {
                rearFwd = row3Neg
            }
        } else {
            rearFwd = col3Neg
        }

        let rearX = rearFwd.x.isFinite ? rearFwd.x : 0.0
        let rearY = rearFwd.y.isFinite ? rearFwd.y : 1.0
        let rearZ = rearFwd.z.isFinite ? rearFwd.z : 0.0

        // Front selfie camera looks along (0, 0, +1)_dev = -rearFwd, and mirrored preview flips yaw & roll signs.
        let horizMag = hypot(rearX, rearY)
        let effectiveZ = isFrontCamera ? -rearZ : rearZ
        let pitchDegrees = atan2(effectiveZ, max(horizMag, 1e-4)) * radToDeg
        let rearHeadingDegrees = wrapDegrees(atan2(rearX, rearY) * radToDeg)
        let headingDegrees = isFrontCamera ? wrapDegrees(-rearHeadingDegrees) : rearHeadingDegrees
        let isHeadingReliable = horizMag > 0.25

        let rawRearRoll: Double
        switch interfaceOrientation {
        case .portrait:
            // screenRight = +X, screenDown = -Y
            rawRearRoll = atan2(gx, -gy) * radToDeg
        case .landscapeRight:
            // Dynamic Island left (+Y), USB-C right (-Y), Camera Control top (+X), Volume bottom (-X)
            // screenRight = -Y, screenDown = -X
            rawRearRoll = atan2(-gy, -gx) * radToDeg
        case .landscapeLeft:
            // Dynamic Island right (+Y), USB-C left (-Y), Volume top (-X), Camera Control bottom (+X)
            // screenRight = +Y, screenDown = +X
            rawRearRoll = atan2(gy, gx) * radToDeg
        }
        let rawRoll = isFrontCamera ? -rawRearRoll : rawRearRoll
        let rollDegrees = clampFinite(rawRoll, to: -45.0...45.0, fallback: 0.0)
        let isUprightForHorizon = abs(gz) < 0.85

        return PortraitCameraOrientation(
            pitchDegrees: pitchDegrees,
            rollDegrees: rollDegrees,
            headingDegrees: headingDegrees,
            isUprightForHorizon: isUprightForHorizon,
            isHeadingReliable: isHeadingReliable
        )
    }

    /// Orientation-aware convenience alias for `extractPortraitOrientation(rotationMatrix:gravity:interfaceOrientation:isFrontCamera:)`.
    public static func extractOrientation(
        rotationMatrix r: RotationMatrix3x3,
        gravity: GravityVector3,
        interfaceOrientation: CameraInterfaceOrientation = .portrait,
        isFrontCamera: Bool = false
    ) -> PortraitCameraOrientation {
        extractPortraitOrientation(
            rotationMatrix: r,
            gravity: gravity,
            interfaceOrientation: interfaceOrientation,
            isFrontCamera: isFrontCamera
        )
    }

    /// Wraps any angle in degrees into the canonical `[-180, 180]` range.
    public static func wrapDegrees(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0.0 }
        var wrapped = degrees.truncatingRemainder(dividingBy: 360.0)
        if wrapped > 180.0 { wrapped -= 360.0 }
        if wrapped < -180.0 { wrapped += 360.0 }
        return wrapped
    }

    /// Returns the shortest signed angular delta (`to - from`) wrapped cleanly into `[-180, 180]`.
    public static func shortestAngleDeltaDegrees(from current: Double, to target: Double) -> Double {
        wrapDegrees(target - current)
    }
}

// MARK: - GuidanceVisualStyle & GuidanceAlignmentState

/// Single, calm, non-colliding HUD visual mode rendered by the viewfinder overlay.
public enum GuidanceVisualStyle: String, Equatable, Hashable, Sendable {
    /// No active guidance on screen.
    case none
    /// Pan / tilt reticle (center ring + gliding dot + outside directional chevron).
    case reticle
    /// Roll-only horizontal balance bar (`levelLeft` / `levelRight`).
    case levelOnly
    /// Step-distance cue (`closer` / `back`).
    case distance
    /// Locked-in emerald sweet spot (`✓ 拍！`).
    case aligned
}

/// Atomic snapshot emitted by `GuidanceStateMachine` on every 60Hz tick so directional arrow,
/// label text, reticle dot, and visual style NEVER contradict one another.
public struct GuidanceAlignmentState: Equatable, Hashable, Sendable {
    public let hasActiveGuidance: Bool
    /// Normalized horizontal dot offset (`-1...1`; `+` = pan right).
    public let dotOffsetX: Double
    /// Normalized vertical dot offset (`-1...1`; `-` = tilt up, `+` = tilt down).
    public let dotOffsetY: Double
    /// Remaining roll correction in degrees (`0` when roll gating is inactive or aligned).
    public let rollErrorDegrees: Double
    public let liveDirection: MoveDirection
    public let liveAmount: MoveAmount
    public let liveShortLabel: String
    /// Alignment progress (`0...1`, `1.0` = locked in).
    public let alignmentProgress: Double
    public let isAligned: Bool
    public let visualStyle: GuidanceVisualStyle
    /// True ONLY on the transition tick when `isAligned` flips `false -> true` (trigger for double-detent haptic).
    public let justLockedIn: Bool
    /// True when active guidance has timed out (`>= 15.0s`) without achieving lock-in.
    public let shouldAutoDismiss: Bool
    /// One-shot trigger tick emitted when the user reaches the sweet spot under `requiresVisualVerification = true`
    /// and a fresh AI verification pass should inspect the new frame before snapping green `isAligned = true`.
    public let needsVisualVerification: Bool

    public static let idle = GuidanceAlignmentState(
        hasActiveGuidance: false,
        dotOffsetX: 0.0,
        dotOffsetY: 0.0,
        rollErrorDegrees: 0.0,
        liveDirection: .holdStill,
        liveAmount: .none,
        liveShortLabel: MoveDirection.holdStill.defaultShortLabel,
        alignmentProgress: 0.0,
        isAligned: false,
        visualStyle: .none,
        justLockedIn: false,
        shouldAutoDismiss: false,
        needsVisualVerification: false
    )

    public init(
        hasActiveGuidance: Bool,
        dotOffsetX: Double,
        dotOffsetY: Double,
        rollErrorDegrees: Double,
        liveDirection: MoveDirection,
        liveAmount: MoveAmount,
        liveShortLabel: String,
        alignmentProgress: Double,
        isAligned: Bool,
        visualStyle: GuidanceVisualStyle,
        justLockedIn: Bool,
        shouldAutoDismiss: Bool,
        needsVisualVerification: Bool = false
    ) {
        self.hasActiveGuidance = hasActiveGuidance
        self.dotOffsetX = dotOffsetX
        self.dotOffsetY = dotOffsetY
        self.rollErrorDegrees = rollErrorDegrees
        self.liveDirection = liveDirection
        self.liveAmount = liveAmount
        self.liveShortLabel = liveShortLabel
        self.alignmentProgress = alignmentProgress
        self.isAligned = isAligned
        self.visualStyle = visualStyle
        self.justLockedIn = justLockedIn
        self.shouldAutoDismiss = shouldAutoDismiss
        self.needsVisualVerification = needsVisualVerification
    }
}

// MARK: - GuidanceStateMachine (Anti-Flicker Hysteresis & Human Sweet-Spot Lock-In)

/// Pure-Swift stateful 60Hz alignment state machine with generous human tolerance,
/// roll anti-hijack gating, 0.60s direction-hold hysteresis, +2.5° axis-switch margin,
/// instant emerald lock-in, and 15s auto-expire.
public struct GuidanceStateMachine: Sendable {

    public struct Configuration: Equatable, Hashable, Sendable {
        public var enterAlignedDegrees: Double
        public var holdAlignedDegrees: Double
        public var reticleSpanDegrees: Double
        public var lockInDwellSeconds: Double
        public var rollExplicitThresholdDegrees: Double
        public var rollCurrentTriggerDegrees: Double
        public var enterRollAlignedDegrees: Double
        public var holdRollAlignedDegrees: Double
        public var minDirectionHoldSeconds: Double
        public var axisSwitchMarginDegrees: Double
        public var autoExpireSeconds: Double
        public var dotSmoothingAlpha: Double
        public var verificationTimeoutSeconds: Double
        public var verificationMaxDriftDegrees: Double

        public static let `default` = Configuration()

        public init(
            enterAlignedDegrees: Double = 3.8,
            holdAlignedDegrees: Double = 6.0,
            reticleSpanDegrees: Double = 16.0,
            lockInDwellSeconds: Double = 0.12,
            rollExplicitThresholdDegrees: Double = 3.0,
            rollCurrentTriggerDegrees: Double = 5.0,
            enterRollAlignedDegrees: Double = 4.0,
            holdRollAlignedDegrees: Double = 5.5,
            minDirectionHoldSeconds: Double = 0.60,
            axisSwitchMarginDegrees: Double = 2.5,
            autoExpireSeconds: Double = 15.0,
            dotSmoothingAlpha: Double = 0.30,
            verificationTimeoutSeconds: Double = 4.0,
            verificationMaxDriftDegrees: Double = 12.0
        ) {
            self.enterAlignedDegrees = enterAlignedDegrees
            self.holdAlignedDegrees = holdAlignedDegrees
            self.reticleSpanDegrees = reticleSpanDegrees
            self.lockInDwellSeconds = lockInDwellSeconds
            self.rollExplicitThresholdDegrees = rollExplicitThresholdDegrees
            self.rollCurrentTriggerDegrees = rollCurrentTriggerDegrees
            self.enterRollAlignedDegrees = enterRollAlignedDegrees
            self.holdRollAlignedDegrees = holdRollAlignedDegrees
            self.minDirectionHoldSeconds = minDirectionHoldSeconds
            self.axisSwitchMarginDegrees = axisSwitchMarginDegrees
            self.autoExpireSeconds = autoExpireSeconds
            self.dotSmoothingAlpha = dotSmoothingAlpha
            self.verificationTimeoutSeconds = verificationTimeoutSeconds
            self.verificationMaxDriftDegrees = verificationMaxDriftDegrees
        }
    }

    private enum GuidanceAxis: Equatable {
        case yaw
        case pitch
        case roll
    }

    private struct ActiveTarget: Sendable {
        let guidance: SpatialGuidance
        let targetPitchDegrees: Double
        let targetRollDegrees: Double
        let targetYawDegrees: Double
        let explicitRollRequested: Bool
        let isDistanceOnly: Bool
        let startedAt: Double
    }

    public let configuration: Configuration
    public private(set) var currentState: GuidanceAlignmentState = .idle

    private var activeTarget: ActiveTarget?
    private var isAligned: Bool = false
    private var hasEverLockedIn: Bool = false
    private var alignedCandidateSince: Double?
    private var rollGateActive: Bool = false
    private var requiresVisualVerification: Bool = false
    private var awaitingVisualVerification: Bool = false
    private var verificationStartedAt: Double?
    private var dotOffsetX: Double = 0.0
    private var dotOffsetY: Double = 0.0
    private var hasDotSample: Bool = false
    private var liveDirection: MoveDirection = .holdStill
    private var directionHeldSince: Double = -.greatestFiniteMagnitude

    public init(configuration: Configuration = .default) {
        self.configuration = configuration
    }

    public var hasActiveGuidance: Bool {
        activeTarget != nil
    }

    /// Resets the state machine cleanly to `.idle`.
    public mutating func clear() {
        activeTarget = nil
        isAligned = false
        hasEverLockedIn = false
        alignedCandidateSince = nil
        rollGateActive = false
        requiresVisualVerification = false
        awaitingVisualVerification = false
        verificationStartedAt = nil
        dotOffsetX = 0.0
        dotOffsetY = 0.0
        hasDotSample = false
        liveDirection = .holdStill
        directionHeldSince = -.greatestFiniteMagnitude
        currentState = .idle
    }

    /// Cancels an in-flight Verify-on-Align wait without clearing the active target, allowing tracking to resume cleanly.
    public mutating func cancelVisualVerification() {
        awaitingVisualVerification = false
        alignedCandidateSince = nil
        verificationStartedAt = nil
    }

    /// Installs a new AI `SpatialGuidance` target anchored to `anchor` orientation and evaluates immediately.
    @discardableResult
    public mutating func setTarget(
        _ guidance: SpatialGuidance?,
        anchor: PortraitCameraOrientation,
        current: PortraitCameraOrientation? = nil,
        zoomFactor: Double = 1.0,
        now: Double,
        requiresVisualVerification: Bool = false
    ) -> GuidanceAlignmentState {
        guard let rawGuidance = guidance else {
            clear()
            return currentState
        }

        let sanitized = rawGuidance.clamped()
        let wasAligned = isAligned
        self.requiresVisualVerification = requiresVisualVerification
        self.awaitingVisualVerification = false
        self.verificationStartedAt = nil

        // AI already considers framing aligned -> lock in immediately.
        if sanitized.isAligned || (sanitized.direction == .holdStill && sanitized.amount == .none) {
            activeTarget = ActiveTarget(
                guidance: sanitized,
                targetPitchDegrees: anchor.pitchDegrees,
                targetRollDegrees: 0.0,
                targetYawDegrees: anchor.headingDegrees,
                explicitRollRequested: false,
                isDistanceOnly: false,
                startedAt: now
            )
            isAligned = true
            hasEverLockedIn = true
            alignedCandidateSince = now
            rollGateActive = false
            dotOffsetX = 0.0
            dotOffsetY = 0.0
            hasDotSample = true
            liveDirection = .holdStill
            directionHeldSince = now

            currentState = GuidanceAlignmentState(
                hasActiveGuidance: true,
                dotOffsetX: 0.0,
                dotOffsetY: 0.0,
                rollErrorDegrees: 0.0,
                liveDirection: .holdStill,
                liveAmount: .none,
                liveShortLabel: sanitized.shortLabel,
                alignmentProgress: 1.0,
                isAligned: true,
                visualStyle: .aligned,
                justLockedIn: !wasAligned,
                shouldAutoDismiss: false,
                needsVisualVerification: false
            )
            return currentState
        }

        // Resolve angular deltas from explicit AI degrees, normalized point projection, or direction fallback.
        var yawDelta = sanitized.yawDeltaDegrees
        var pitchDelta = sanitized.pitchDeltaDegrees
        var rollDelta = sanitized.rollDeltaDegrees

        if abs(yawDelta) < 0.5 && abs(pitchDelta) < 0.5,
           let subject = sanitized.currentSubjectPoint,
           let target = sanitized.targetPoint {
            let safeZoom = max(zoomFactor.isFinite ? zoomFactor : 1.0, 0.5)
            let hFOV = 55.0 / safeZoom
            let vFOV = 70.0 / safeZoom
            yawDelta = clampFinite((subject.x - target.x) * hFOV, to: -30.0...30.0, fallback: 0.0)
            pitchDelta = clampFinite((target.y - subject.y) * vFOV, to: -30.0...30.0, fallback: 0.0)
        }

        let isDistanceOrZoom = sanitized.direction == .closer
            || sanitized.direction == .back
            || sanitized.direction == .zoomIn
            || sanitized.direction == .zoomOut

        let isDistanceOnly = isDistanceOrZoom
            && abs(yawDelta) < 1.0
            && abs(pitchDelta) < 1.0
            && abs(rollDelta) < 1.0

        if !isDistanceOnly && abs(yawDelta) < 0.5 && abs(pitchDelta) < 0.5 && abs(rollDelta) < 0.5 {
            let magnitude: Double
            switch sanitized.amount {
            case .none: magnitude = 0.0
            case .small: magnitude = 5.0
            case .medium: magnitude = 9.0
            case .large: magnitude = 14.0
            }
            switch sanitized.direction {
            case .left: yawDelta = -magnitude
            case .right: yawDelta = magnitude
            case .up, .tiltUp: pitchDelta = magnitude
            case .down, .tiltDown: pitchDelta = -magnitude
            case .levelLeft: rollDelta = -min(magnitude, 10.0)
            case .levelRight: rollDelta = min(magnitude, 10.0)
            case .closer, .back, .zoomIn, .zoomOut, .holdStill: break
            }
        }

        let explicitRoll = abs(rollDelta) >= configuration.rollExplicitThresholdDegrees
            || sanitized.direction == .levelLeft
            || sanitized.direction == .levelRight

        let targetRoll: Double = explicitRoll
            ? clampFinite(anchor.rollDegrees + rollDelta, to: -45.0...45.0, fallback: 0.0)
            : 0.0

        activeTarget = ActiveTarget(
            guidance: sanitized,
            targetPitchDegrees: clampFinite(anchor.pitchDegrees + pitchDelta, to: -85.0...85.0, fallback: 0.0),
            targetRollDegrees: targetRoll,
            targetYawDegrees: MotionMath.wrapDegrees(anchor.headingDegrees + yawDelta),
            explicitRollRequested: explicitRoll,
            isDistanceOnly: isDistanceOnly,
            startedAt: now
        )

        isAligned = false
        hasEverLockedIn = false
        alignedCandidateSince = nil
        rollGateActive = explicitRoll
        hasDotSample = false
        dotOffsetX = 0.0
        dotOffsetY = 0.0
        liveDirection = sanitized.direction
        directionHeldSince = now

        return update(orientation: current ?? anchor, now: now)
    }

    /// Confirms visual verification passed (or timed out gracefully) and snaps the active target into
    /// emerald lock-in (`isAligned = true`, `justLockedIn = true`, `visualStyle = .aligned`).
    /// Disables `requiresVisualVerification` for the remainder of this target so slight drift never causes infinite re-verification.
    @discardableResult
    public mutating func confirmVisualVerificationAligned(
        shortLabel: String = "完美"
    ) -> GuidanceAlignmentState {
        guard activeTarget != nil else {
            currentState = .idle
            return currentState
        }
        let trimmed = shortLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = trimmed.isEmpty ? MoveDirection.holdStill.defaultShortLabel : trimmed
        let wasAligned = isAligned

        requiresVisualVerification = false
        awaitingVisualVerification = false
        verificationStartedAt = nil
        isAligned = true
        hasEverLockedIn = true
        dotOffsetX = 0.0
        dotOffsetY = 0.0
        liveDirection = .holdStill

        currentState = GuidanceAlignmentState(
            hasActiveGuidance: true,
            dotOffsetX: 0.0,
            dotOffsetY: 0.0,
            rollErrorDegrees: 0.0,
            liveDirection: .holdStill,
            liveAmount: .none,
            liveShortLabel: label,
            alignmentProgress: 1.0,
            isAligned: true,
            visualStyle: .aligned,
            justLockedIn: !wasAligned,
            shouldAutoDismiss: false,
            needsVisualVerification: false
        )
        return currentState
    }

    /// Advances the alignment state machine by one 60Hz orientation sample.
    @discardableResult
    public mutating func update(
        orientation: PortraitCameraOrientation,
        now: Double
    ) -> GuidanceAlignmentState {
        guard let target = activeTarget else {
            currentState = .idle
            return currentState
        }

        // While a Verify-on-Align AI inspection is in flight:
        // enforce hard 4.0s wall-clock abort, lowered-phone abort, and >12° sweet-spot drift abort.
        if awaitingVisualVerification {
            let errYawVerify = MotionMath.shortestAngleDeltaDegrees(
                from: orientation.headingDegrees,
                to: target.targetYawDegrees
            )
            let errPitchVerify = target.targetPitchDegrees - orientation.pitchDegrees
            let verifyDriftDegrees = hypot(errYawVerify, errPitchVerify)
            let timedOut: Bool = {
                guard let started = verificationStartedAt else { return false }
                return (now - started) >= configuration.verificationTimeoutSeconds
            }()

            if timedOut || !orientation.isUprightForHorizon || verifyDriftDegrees > configuration.verificationMaxDriftDegrees {
                clear()
                let abortedState = GuidanceAlignmentState(
                    hasActiveGuidance: false,
                    dotOffsetX: 0.0,
                    dotOffsetY: 0.0,
                    rollErrorDegrees: 0.0,
                    liveDirection: .holdStill,
                    liveAmount: .none,
                    liveShortLabel: MoveDirection.holdStill.defaultShortLabel,
                    alignmentProgress: 0.0,
                    isAligned: false,
                    visualStyle: .none,
                    justLockedIn: false,
                    shouldAutoDismiss: true,
                    needsVisualVerification: false
                )
                currentState = abortedState
                return abortedState
            }

            currentState = GuidanceAlignmentState(
                hasActiveGuidance: true,
                dotOffsetX: 0.0,
                dotOffsetY: 0.0,
                rollErrorDegrees: 0.0,
                liveDirection: liveDirection,
                liveAmount: .none,
                liveShortLabel: currentState.liveShortLabel,
                alignmentProgress: 1.0,
                isAligned: false,
                visualStyle: Self.visualStyle(for: liveDirection, isAligned: false),
                justLockedIn: false,
                shouldAutoDismiss: false,
                needsVisualVerification: false
            )
            return currentState
        }

        // 1. Auto-expire after `autoExpireSeconds` (15s) if lock-in has never been achieved.
        if !hasEverLockedIn && (now - target.startedAt) >= configuration.autoExpireSeconds {
            currentState = GuidanceAlignmentState(
                hasActiveGuidance: false,
                dotOffsetX: 0.0,
                dotOffsetY: 0.0,
                rollErrorDegrees: 0.0,
                liveDirection: .holdStill,
                liveAmount: .none,
                liveShortLabel: MoveDirection.holdStill.defaultShortLabel,
                alignmentProgress: 0.0,
                isAligned: false,
                visualStyle: .none,
                justLockedIn: false,
                shouldAutoDismiss: true,
                needsVisualVerification: false
            )
            return currentState
        }

        // 2. Pure distance / zoom instructions (`closer`, `back`, `zoomIn`, `zoomOut`) cannot be measured by gyro alone.
        if target.isDistanceOnly {
            let dir = target.guidance.direction
            let label = target.guidance.shortLabel.isEmpty ? dir.defaultShortLabel : target.guidance.shortLabel
            currentState = GuidanceAlignmentState(
                hasActiveGuidance: true,
                dotOffsetX: 0.0,
                dotOffsetY: 0.0,
                rollErrorDegrees: 0.0,
                liveDirection: dir,
                liveAmount: target.guidance.amount,
                liveShortLabel: label,
                alignmentProgress: 0.35,
                isAligned: false,
                visualStyle: .distance,
                justLockedIn: false,
                shouldAutoDismiss: false,
                needsVisualVerification: false
            )
            return currentState
        }

        // 3. Compute exact angular errors (+yaw = pan right, +pitch = tilt up, +roll = CW).
        let errYaw = MotionMath.shortestAngleDeltaDegrees(
            from: orientation.headingDegrees,
            to: target.targetYawDegrees
        )
        let errPitch = target.targetPitchDegrees - orientation.pitchDegrees
        let radialDegrees = hypot(errYaw, errPitch)

        // Roll gating: only activate roll checks if AI requested roll (>=3°) OR current roll exceeds 5°.
        let rawErrRoll = target.targetRollDegrees - orientation.rollDegrees
        if target.explicitRollRequested {
            rollGateActive = true
        } else if abs(orientation.rollDegrees) > configuration.rollCurrentTriggerDegrees {
            rollGateActive = true
        } else if rollGateActive && abs(rawErrRoll) <= configuration.enterRollAlignedDegrees {
            rollGateActive = false
        }

        let rollOKForEnter = !rollGateActive || abs(rawErrRoll) <= configuration.enterRollAlignedDegrees
        let rollOKForHold = !rollGateActive || abs(rawErrRoll) <= configuration.holdRollAlignedDegrees
        let effectiveErrRoll = rollGateActive ? rawErrRoll : 0.0

        // 4. Reticle dot coordinates & alignment progress.
        let span = max(configuration.reticleSpanDegrees, 1.0)
        let rawX = clampFinite(errYaw / span, to: -1.0...1.0, fallback: 0.0)
        // SwiftUI Y increases downward, so tilting up (+errPitch) places target dot above center (-Y).
        let rawY = clampFinite(-errPitch / span, to: -1.0...1.0, fallback: 0.0)

        let nextX: Double
        let nextY: Double
        if !hasDotSample {
            nextX = rawX
            nextY = rawY
            hasDotSample = true
        } else {
            let alpha = clampFinite(configuration.dotSmoothingAlpha, to: 0.05...1.0, fallback: 0.30)
            nextX = dotOffsetX * (1.0 - alpha) + rawX * alpha
            nextY = dotOffsetY * (1.0 - alpha) + rawY * alpha
        }

        let panTiltNorm = min(1.0, radialDegrees / span)
        let rollNorm = rollGateActive ? min(1.0, abs(rawErrRoll) / 12.0) : 0.0
        let progress = clampFinite(1.0 - max(panTiltNorm, rollNorm * 0.7), to: 0.0...1.0, fallback: 0.0)

        // 5. Sweet-spot lock-in & hold hysteresis (lock-in ALWAYS bypasses 0.60s direction hold).
        if isAligned {
            if radialDegrees <= configuration.holdAlignedDegrees && rollOKForHold {
                dotOffsetX = 0.0
                dotOffsetY = 0.0
                liveDirection = .holdStill
                currentState = GuidanceAlignmentState(
                    hasActiveGuidance: true,
                    dotOffsetX: 0.0,
                    dotOffsetY: 0.0,
                    rollErrorDegrees: 0.0,
                    liveDirection: .holdStill,
                    liveAmount: .none,
                    liveShortLabel: MoveDirection.holdStill.defaultShortLabel,
                    alignmentProgress: 1.0,
                    isAligned: true,
                    visualStyle: .aligned,
                    justLockedIn: false,
                    shouldAutoDismiss: false,
                    needsVisualVerification: false
                )
                return currentState
            } else {
                // Moved clearly outside hold band -> resume directional cues immediately.
                isAligned = false
                alignedCandidateSince = nil
                directionHeldSince = -.greatestFiniteMagnitude
            }
        } else {
            if radialDegrees <= configuration.enterAlignedDegrees && rollOKForEnter {
                if let since = alignedCandidateSince {
                    if (now - since) >= configuration.lockInDwellSeconds {
                        if requiresVisualVerification {
                            awaitingVisualVerification = true
                            verificationStartedAt = now
                            dotOffsetX = 0.0
                            dotOffsetY = 0.0
                            currentState = GuidanceAlignmentState(
                                hasActiveGuidance: true,
                                dotOffsetX: 0.0,
                                dotOffsetY: 0.0,
                                rollErrorDegrees: 0.0,
                                liveDirection: liveDirection,
                                liveAmount: .none,
                                liveShortLabel: currentState.liveShortLabel,
                                alignmentProgress: 1.0,
                                isAligned: false,
                                visualStyle: Self.visualStyle(for: liveDirection, isAligned: false),
                                justLockedIn: false,
                                shouldAutoDismiss: false,
                                needsVisualVerification: true
                            )
                            return currentState
                        }
                        isAligned = true
                        hasEverLockedIn = true
                        dotOffsetX = 0.0
                        dotOffsetY = 0.0
                        liveDirection = .holdStill
                        directionHeldSince = now
                        currentState = GuidanceAlignmentState(
                            hasActiveGuidance: true,
                            dotOffsetX: 0.0,
                            dotOffsetY: 0.0,
                            rollErrorDegrees: 0.0,
                            liveDirection: .holdStill,
                            liveAmount: .none,
                            liveShortLabel: MoveDirection.holdStill.defaultShortLabel,
                            alignmentProgress: 1.0,
                            isAligned: true,
                            visualStyle: .aligned,
                            justLockedIn: true,
                            shouldAutoDismiss: false,
                            needsVisualVerification: false
                        )
                        return currentState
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

        // 6. Resolve calm live direction with 0.60s minimum hold & +2.5° axis-switch hysteresis.
        let resolvedDir = resolveDirection(
            errYaw: errYaw,
            errPitch: errPitch,
            rawErrRoll: rawErrRoll,
            rollGateActive: rollGateActive,
            target: target,
            now: now
        )
        if resolvedDir != liveDirection {
            liveDirection = resolvedDir
            directionHeldSince = now
        }

        let maxErrorDegrees = max(radialDegrees, rollGateActive ? abs(rawErrRoll) : 0.0)
        let resolvedAmount: MoveAmount
        if maxErrorDegrees < 5.5 {
            resolvedAmount = .small
        } else if maxErrorDegrees < 11.0 {
            resolvedAmount = .medium
        } else {
            resolvedAmount = .large
        }

        let resolvedLabel: String
        if resolvedDir == target.guidance.direction && !target.guidance.shortLabel.isEmpty {
            resolvedLabel = target.guidance.shortLabel
        } else {
            resolvedLabel = resolvedDir.defaultShortLabel
        }

        let style = Self.visualStyle(for: resolvedDir, isAligned: false)

        currentState = GuidanceAlignmentState(
            hasActiveGuidance: true,
            dotOffsetX: dotOffsetX,
            dotOffsetY: dotOffsetY,
            rollErrorDegrees: effectiveErrRoll,
            liveDirection: resolvedDir,
            liveAmount: resolvedAmount,
            liveShortLabel: resolvedLabel,
            alignmentProgress: progress,
            isAligned: false,
            visualStyle: style,
            justLockedIn: false,
            shouldAutoDismiss: false
        )
        return currentState
    }

    // MARK: - Private Direction Hysteresis Helpers

    private func resolveDirection(
        errYaw: Double,
        errPitch: Double,
        rawErrRoll: Double,
        rollGateActive: Bool,
        target: ActiveTarget,
        now: Double
    ) -> MoveDirection {
        let absYaw = abs(errYaw)
        let absPitch = abs(errPitch)
        let absRoll = (rollGateActive && abs(rawErrRoll) > configuration.enterRollAlignedDegrees) ? abs(rawErrRoll) : 0.0

        let currentAxis = Self.axis(for: liveDirection)
        let elapsed = now - directionHeldSince

        // Rule 1: Keep any active non-aligned direction for at least `minDirectionHoldSeconds` (0.60s).
        if currentAxis != nil, elapsed < configuration.minDirectionHoldSeconds {
            return liveDirection
        }

        // Determine dominant competing axis.
        let bestAxis: GuidanceAxis
        let bestMag: Double
        if absRoll > max(absYaw, absPitch) {
            bestAxis = .roll
            bestMag = absRoll
        } else if absYaw >= absPitch {
            bestAxis = .yaw
            bestMag = absYaw
        } else {
            bestAxis = .pitch
            bestMag = absPitch
        }

        // Rule 2: Require competing axis to beat current axis by `+axisSwitchMarginDegrees` (+2.5°)
        // unless the current axis is already comfortably aligned while the competing axis is not.
        let chosenAxis: GuidanceAxis
        if let activeAxis = currentAxis, bestAxis != activeAxis {
            let currentMag: Double
            let currentThreshold: Double
            switch activeAxis {
            case .yaw:
                currentMag = absYaw
                currentThreshold = configuration.enterAlignedDegrees
            case .pitch:
                currentMag = absPitch
                currentThreshold = configuration.enterAlignedDegrees
            case .roll:
                currentMag = absRoll
                currentThreshold = configuration.enterRollAlignedDegrees
            }

            let competingThreshold = (bestAxis == .roll)
                ? configuration.enterRollAlignedDegrees
                : configuration.enterAlignedDegrees

            let beatByMargin = bestMag >= currentMag + configuration.axisSwitchMarginDegrees
            let currentDoneCompetingNot = (currentMag <= currentThreshold) && (bestMag > competingThreshold)
            chosenAxis = (beatByMargin || currentDoneCompetingNot) ? bestAxis : activeAxis
        } else {
            chosenAxis = bestAxis
        }

        // Map chosen axis to concrete MoveDirection (preserving sign deadzone when staying on same axis).
        switch chosenAxis {
        case .roll:
            if currentAxis == .roll && abs(rawErrRoll) < 1.5 {
                return liveDirection
            }
            return rawErrRoll >= 0 ? .levelRight : .levelLeft

        case .yaw:
            if currentAxis == .yaw && absYaw < 1.5 {
                return liveDirection
            }
            return errYaw >= 0 ? .right : .left

        case .pitch:
            if currentAxis == .pitch && absPitch < 1.5 {
                return liveDirection
            }
            if errPitch >= 0 {
                return (target.guidance.direction == .up) ? .up : .tiltUp
            } else {
                return (target.guidance.direction == .down) ? .down : .tiltDown
            }
        }
    }

    private static func axis(for direction: MoveDirection) -> GuidanceAxis? {
        switch direction {
        case .left, .right:
            return .yaw
        case .up, .down, .tiltUp, .tiltDown:
            return .pitch
        case .levelLeft, .levelRight:
            return .roll
        case .closer, .back, .zoomIn, .zoomOut, .holdStill:
            return nil
        }
    }

    public static func visualStyle(for direction: MoveDirection, isAligned: Bool) -> GuidanceVisualStyle {
        if isAligned || direction == .holdStill {
            return .aligned
        }
        switch direction {
        case .levelLeft, .levelRight:
            return .levelOnly
        case .closer, .back, .zoomIn, .zoomOut:
            return .distance
        case .left, .right, .up, .down, .tiltUp, .tiltDown:
            return .reticle
        case .holdStill:
            return .aligned
        }
    }
}
