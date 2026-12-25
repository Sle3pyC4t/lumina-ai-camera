import Foundation
import XCTest
@testable import LuminaCore

final class MotionMathTests: XCTestCase {

    // MARK: - Orientation Extraction & Zero Gimbal Lock

    func testUprightPortraitOrientationPanPitchRollAndZeroGimbalLock() {
        // 1. Exact upright portrait Rx(+90°): camera level facing +Y_world, gravity = (0, -1, 0)
        let upright = RotationMatrix3x3.rotationX(degrees: 90.0)
        let uprightGravity = GravityVector3(x: -upright.m31, y: -upright.m32, z: -upright.m33)
        let o0 = MotionMath.extractPortraitOrientation(rotationMatrix: upright, gravity: uprightGravity)
        XCTAssertEqual(o0.pitchDegrees, 0.0, accuracy: 1e-6)
        XCTAssertEqual(o0.headingDegrees, 0.0, accuracy: 1e-6)
        XCTAssertEqual(o0.rollDegrees, 0.0, accuracy: 1e-6)
        XCTAssertTrue(o0.isUprightForHorizon)
        XCTAssertTrue(o0.isHeadingReliable)

        // 2. Pan RIGHT +15°: Rz(-15°) * Rx(+90°)
        let panRight = RotationMatrix3x3.rotationZ(degrees: -15.0) * upright
        let gRight = GravityVector3(x: -panRight.m31, y: -panRight.m32, z: -panRight.m33)
        let oRight = MotionMath.extractPortraitOrientation(rotationMatrix: panRight, gravity: gRight)
        XCTAssertEqual(oRight.headingDegrees, 15.0, accuracy: 1e-6)
        XCTAssertEqual(oRight.pitchDegrees, 0.0, accuracy: 1e-6)
        XCTAssertEqual(oRight.rollDegrees, 0.0, accuracy: 1e-6)

        // Also verify convention invariance when transposed (world -> device R^T)
        let oRightTransposed = MotionMath.extractPortraitOrientation(
            rotationMatrix: panRight.transposed,
            gravity: gRight
        )
        XCTAssertEqual(oRightTransposed.headingDegrees, 15.0, accuracy: 1e-6)
        XCTAssertEqual(oRightTransposed.pitchDegrees, 0.0, accuracy: 1e-6)

        // 3. Pan LEFT -15°: Rz(+15°) * Rx(+90°)
        let panLeft = RotationMatrix3x3.rotationZ(degrees: 15.0) * upright
        let gLeft = GravityVector3(x: -panLeft.m31, y: -panLeft.m32, z: -panLeft.m33)
        let oLeft = MotionMath.extractPortraitOrientation(rotationMatrix: panLeft, gravity: gLeft)
        XCTAssertEqual(oLeft.headingDegrees, -15.0, accuracy: 1e-6)
        XCTAssertEqual(oLeft.pitchDegrees, 0.0, accuracy: 1e-6)

        // 4. Tilt UP +12° (Rx(+102°)) and Tilt DOWN -12° (Rx(+78°))
        let tiltUp = RotationMatrix3x3.rotationX(degrees: 102.0)
        let gUp = GravityVector3(x: -tiltUp.m31, y: -tiltUp.m32, z: -tiltUp.m33)
        let oUp = MotionMath.extractPortraitOrientation(rotationMatrix: tiltUp, gravity: gUp)
        XCTAssertEqual(oUp.pitchDegrees, 12.0, accuracy: 1e-6)
        XCTAssertEqual(oUp.headingDegrees, 0.0, accuracy: 1e-6)

        let tiltDown = RotationMatrix3x3.rotationX(degrees: 78.0)
        let gDown = GravityVector3(x: -tiltDown.m31, y: -tiltDown.m32, z: -tiltDown.m33)
        let oDown = MotionMath.extractPortraitOrientation(rotationMatrix: tiltDown, gravity: gDown)
        XCTAssertEqual(oDown.pitchDegrees, -12.0, accuracy: 1e-6)

        // 5. CW roll (+10°) and CCW roll (-10°) at upright portrait
        let rollCW = upright * RotationMatrix3x3.rotationZ(degrees: -10.0)
        let gCW = GravityVector3(x: -rollCW.m31, y: -rollCW.m32, z: -rollCW.m33)
        let oCW = MotionMath.extractPortraitOrientation(rotationMatrix: rollCW, gravity: gCW)
        XCTAssertEqual(oCW.rollDegrees, 10.0, accuracy: 1e-6)
        XCTAssertEqual(oCW.headingDegrees, 0.0, accuracy: 0.1)

        let rollCCW = upright * RotationMatrix3x3.rotationZ(degrees: 10.0)
        let gCCW = GravityVector3(x: -rollCCW.m31, y: -rollCCW.m32, z: -rollCCW.m33)
        let oCCW = MotionMath.extractPortraitOrientation(rotationMatrix: rollCCW, gravity: gCCW)
        XCTAssertEqual(oCCW.rollDegrees, -10.0, accuracy: 1e-6)
        XCTAssertEqual(oCCW.headingDegrees, 0.0, accuracy: 0.1)

        // 6. Gimbal-lock immunity stress test: upright ±0.5° pitch crossing 90° + ±1° wrist roll jitter!
        // Under Euler yaw this violently jumps 10°–180°; matrix forward projection must stay < 0.1° error.
        let targetPan = 22.0
        for pitchOffset in [-0.5, 0.0, 0.5] {
            for rollJitter in [-1.0, 1.0] {
                let m = RotationMatrix3x3.rotationZ(degrees: -targetPan)
                    * RotationMatrix3x3.rotationX(degrees: 90.0 + pitchOffset)
                    * RotationMatrix3x3.rotationZ(degrees: -rollJitter)
                let g = GravityVector3(x: -m.m31, y: -m.m32, z: -m.m33)
                let o = MotionMath.extractPortraitOrientation(rotationMatrix: m, gravity: g)
                XCTAssertEqual(o.headingDegrees, targetPan, accuracy: 0.1)
                XCTAssertEqual(o.pitchDegrees, pitchOffset, accuracy: 0.1)
                XCTAssertEqual(o.rollDegrees, rollJitter, accuracy: 0.1)
            }
        }

        // 7. Flat on table -> heading unreliable, not upright for horizon
        let flat = MotionMath.extractPortraitOrientation(
            rotationMatrix: .identity,
            gravity: GravityVector3(x: 0, y: 0, z: -1)
        )
        XCTAssertFalse(flat.isHeadingReliable)
        XCTAssertFalse(flat.isUprightForHorizon)
        XCTAssertEqual(flat.pitchDegrees, -90.0, accuracy: 0.1)

        // 8. Shortest angle delta wrapping across ±180° seam
        XCTAssertEqual(MotionMath.shortestAngleDeltaDegrees(from: 170.0, to: -170.0), 20.0, accuracy: 1e-6)
        XCTAssertEqual(MotionMath.shortestAngleDeltaDegrees(from: -170.0, to: 170.0), -20.0, accuracy: 1e-6)
    }

    // MARK: - GuidanceStateMachine Hysteresis, Roll Gating, Lock-In & Auto-Expire

    func testGuidanceStateMachineHumanToleranceInstantLockInAndHoldBand() {
        var machine = GuidanceStateMachine()
        let anchor = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 0)
        let guidance = SpatialGuidance(
            direction: .right,
            amount: .medium,
            pitchDeltaDegrees: 0,
            rollDeltaDegrees: 0,
            yawDeltaDegrees: 10.0,
            shortLabel: "往右移",
            isAligned: false
        )

        let s0 = machine.setTarget(guidance, anchor: anchor, now: 10.0)
        XCTAssertTrue(s0.hasActiveGuidance)
        XCTAssertFalse(s0.isAligned)
        XCTAssertEqual(s0.liveDirection, .right)
        XCTAssertEqual(s0.liveShortLabel, "往右移")
        XCTAssertEqual(s0.visualStyle, .reticle)

        // Pan within 3.0° human sweet spot (<= 3.8°), even with 3.5° minor wrist roll!
        // Roll must NOT block lock-in because AI did not request roll and 3.5° <= 5.0°.
        let nearTarget = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 3.5, headingDegrees: 7.0)
        let s1 = machine.update(orientation: nearTarget, now: 10.20)
        XCTAssertFalse(s1.isAligned) // waiting 0.12s dwell

        // After 0.13s dwell (still inside 0.60s direction hold -> lock-in MUST be instant!)
        let s2 = machine.update(orientation: nearTarget, now: 10.33)
        XCTAssertTrue(s2.isAligned)
        XCTAssertTrue(s2.justLockedIn)
        XCTAssertEqual(s2.liveDirection, .holdStill)
        XCTAssertEqual(s2.liveShortLabel, "完美")
        XCTAssertEqual(s2.visualStyle, .aligned)
        XCTAssertEqual(s2.dotOffsetX, 0.0, accuracy: 1e-9)
        XCTAssertEqual(s2.dotOffsetY, 0.0, accuracy: 1e-9)

        // Drift slightly to 5.2° error (inside 6.0° hold band) -> stays locked in, justLockedIn == false
        let slightDrift = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 2.0, headingDegrees: 4.8)
        let s3 = machine.update(orientation: slightDrift, now: 10.50)
        XCTAssertTrue(s3.isAligned)
        XCTAssertFalse(s3.justLockedIn)

        // Swing outside 6.0° hold band for >= 1.2s -> cleanly dismisses (NEVER allows gyro-only fake-green re-lock!)
        let movedAway = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 1.0)
        _ = machine.update(orientation: movedAway, now: 10.60)
        let s4 = machine.update(orientation: movedAway, now: 11.85)
        XCTAssertFalse(s4.isAligned)
        XCTAssertTrue(s4.shouldAutoDismiss)
        XCTAssertFalse(machine.hasActiveGuidance)

        // Returning back within 3.8° after exit NEVER locally flips isAligned back to true!
        let sBack = machine.update(orientation: nearTarget, now: 12.50)
        XCTAssertFalse(sBack.isAligned)
        XCTAssertFalse(sBack.justLockedIn)
    }

    func testGuidanceStateMachineDirectionHoldHysteresisAndAxisMargin() {
        var machine = GuidanceStateMachine()
        let anchor = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 0)
        let guidance = SpatialGuidance(
            direction: .right,
            amount: .medium,
            pitchDeltaDegrees: 0,
            rollDeltaDegrees: 0,
            yawDeltaDegrees: 10.0,
            shortLabel: "往右移",
            isAligned: false
        )
        _ = machine.setTarget(guidance, anchor: anchor, now: 0.0)

        // At t = 0.20s (< 0.60s hold): large pitch jitter (+12° > +8° yaw) MUST NOT flip direction!
        let jitter = PortraitCameraOrientation(pitchDegrees: -12.0, rollDegrees: 3.5, headingDegrees: 2.0)
        let sJitter = machine.update(orientation: jitter, now: 0.20)
        XCTAssertEqual(sJitter.liveDirection, .right)
        XCTAssertEqual(sJitter.liveShortLabel, "往右移")

        // At t = 0.65s (>= 0.60s hold): pitch (+9.5°) beats yaw (+8.0°) by only +1.5° (< +2.5° margin) -> STILL .right!
        let closeAxis = PortraitCameraOrientation(pitchDegrees: -9.5, rollDegrees: 3.0, headingDegrees: 2.0)
        let sClose = machine.update(orientation: closeAxis, now: 0.65)
        XCTAssertEqual(sClose.liveDirection, .right)

        // At t = 0.70s: pitch (+11.0°) beats yaw (+8.0°) by +3.0° (>= +2.5° margin) -> switches cleanly to .tiltUp!
        let dominantPitch = PortraitCameraOrientation(pitchDegrees: -11.0, rollDegrees: 3.0, headingDegrees: 2.0)
        let sSwitch = machine.update(orientation: dominantPitch, now: 0.70)
        XCTAssertEqual(sSwitch.liveDirection, .tiltUp)
        XCTAssertEqual(sSwitch.liveShortLabel, "抬高镜头")
        XCTAssertEqual(sSwitch.visualStyle, .reticle)
    }

    func testGuidanceStateMachineExplicitRollLevelOnlyAndAutoExpire() {
        var machine = GuidanceStateMachine()
        let anchor = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: -8.0, headingDegrees: 0)
        let rollGuidance = SpatialGuidance(
            direction: .levelRight,
            amount: .medium,
            pitchDeltaDegrees: 0,
            rollDeltaDegrees: 8.0,
            yawDeltaDegrees: 0,
            shortLabel: "拿正一点",
            isAligned: false
        )
        let s0 = machine.setTarget(rollGuidance, anchor: anchor, now: 100.0)
        XCTAssertEqual(s0.liveDirection, .levelRight)
        XCTAssertEqual(s0.visualStyle, .levelOnly)
        XCTAssertEqual(s0.liveShortLabel, "拿正一点")
        XCTAssertFalse(s0.shouldAutoDismiss)

        // Still not aligned at 14.9s
        let sBefore = machine.update(orientation: anchor, now: 114.9)
        XCTAssertFalse(sBefore.shouldAutoDismiss)

        // Auto-expires cleanly at 15.0s without lock-in
        let sExpire = machine.update(orientation: anchor, now: 115.0)
        XCTAssertTrue(sExpire.shouldAutoDismiss)
        XCTAssertEqual(sExpire.visualStyle, .none)

        // Distance-only cue uses `.distance` style and also auto-expires after 15s
        let distGuidance = SpatialGuidance(
            direction: .closer,
            amount: .small,
            shortLabel: "凑近点",
            isAligned: false
        )
        let d0 = machine.setTarget(distGuidance, anchor: anchor, now: 200.0)
        XCTAssertEqual(d0.visualStyle, .distance)
        XCTAssertEqual(d0.liveDirection, .closer)
        let dExpire = machine.update(orientation: anchor, now: 215.1)
        XCTAssertTrue(dExpire.shouldAutoDismiss)
    }

    func testGuidanceStateMachineVerifyOnAlignAndZoomStyles() {
        var machine = GuidanceStateMachine()
        let anchor = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 0)

        // Smart zoom cues render with `.distance` visual style
        let zoomIn = SpatialGuidance(direction: .zoomIn, amount: .medium, shortLabel: "切2倍更干净", isAligned: false, recommendedZoomFactor: 2.0)
        let z0 = machine.setTarget(zoomIn, anchor: anchor, now: 0.0)
        XCTAssertEqual(z0.visualStyle, .distance)
        XCTAssertEqual(z0.liveDirection, .zoomIn)
        XCTAssertFalse(z0.needsVisualVerification)

        let zoomOut = SpatialGuidance(direction: .zoomOut, amount: .medium, shortLabel: "换广角", isAligned: false, recommendedZoomFactor: 0.5)
        let z1 = machine.setTarget(zoomOut, anchor: anchor, now: 1.0)
        XCTAssertEqual(z1.visualStyle, .distance)
        XCTAssertEqual(z1.liveDirection, .zoomOut)

        // Verify-on-Align flow: dwell triggers one-shot `needsVisualVerification = true` while holding `isAligned = false`
        let panRight = SpatialGuidance(
            direction: .right,
            amount: .medium,
            pitchDeltaDegrees: 0,
            rollDeltaDegrees: 0,
            yawDeltaDegrees: 14.0,
            shortLabel: "往右移",
            isAligned: false
        )
        let s0 = machine.setTarget(panRight, anchor: anchor, now: 10.0, requiresVisualVerification: true)
        XCTAssertFalse(s0.isAligned)
        XCTAssertFalse(s0.needsVisualVerification)

        let alignedOrientation = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 13.0)
        let sEnter = machine.update(orientation: alignedOrientation, now: 10.20)
        XCTAssertFalse(sEnter.isAligned)
        XCTAssertFalse(sEnter.needsVisualVerification)

        // At 0.13s (< 0.25s verification settle dwell): still settling, must NOT trigger early or set isAligned!
        let sSettling = machine.update(orientation: alignedOrientation, now: 10.33)
        XCTAssertFalse(sSettling.needsVisualVerification)
        XCTAssertFalse(sSettling.isAligned)

        // Dwell completed (0.26s >= 0.25s): emits one-shot verification trigger, NOT green aligned yet!
        let sTrigger = machine.update(orientation: alignedOrientation, now: 10.46)
        XCTAssertTrue(sTrigger.needsVisualVerification)
        XCTAssertFalse(sTrigger.isAligned)
        XCTAssertFalse(sTrigger.justLockedIn)

        // Next 60Hz tick while waiting for AI (within 5.5s window): one-shot trigger cleared, still awaiting confirmation
        let sWaiting = machine.update(orientation: alignedOrientation, now: 11.0)
        XCTAssertFalse(sWaiting.needsVisualVerification)
        XCTAssertFalse(sWaiting.isAligned)
        XCTAssertFalse(sWaiting.shouldAutoDismiss)

        // AI confirms frame is clean -> snaps green `isAligned = true` + `justLockedIn = true` + `.aligned`
        let sConfirmed = machine.confirmVisualVerificationAligned(shortLabel: "完美")
        XCTAssertTrue(sConfirmed.isAligned)
        XCTAssertTrue(sConfirmed.justLockedIn)
        XCTAssertFalse(sConfirmed.needsVisualVerification)
        XCTAssertEqual(sConfirmed.visualStyle, .aligned)
        XCTAssertEqual(sConfirmed.liveDirection, .holdStill)
        XCTAssertEqual(sConfirmed.liveShortLabel, "完美")

        // Subsequent tick inside hold band keeps `isAligned = true`, `justLockedIn = false`
        let sSteady = machine.update(orientation: alignedOrientation, now: 11.1)
        XCTAssertTrue(sSteady.isAligned)
        XCTAssertFalse(sSteady.justLockedIn)
        XCTAssertFalse(sSteady.needsVisualVerification)

        // Post-confirm: drifting outside 6° for >= 1.2s exits cleanly & NEVER locally re-locks from gyro!
        let driftedOut = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 5.0)
        _ = machine.update(orientation: driftedOut, now: 11.5)
        let sExited = machine.update(orientation: driftedOut, now: 12.75)
        XCTAssertFalse(sExited.isAligned)
        XCTAssertTrue(sExited.shouldAutoDismiss)
        XCTAssertFalse(machine.hasActiveGuidance)

        let sReturnLater = machine.update(orientation: alignedOrientation, now: 15.0)
        XCTAssertFalse(sReturnLater.isAligned)
        XCTAssertFalse(sReturnLater.justLockedIn)

        // Aligned TTL (10.0s unshot): auto-clears cleanly so old green `拍！` never sticks forever
        _ = machine.setTarget(.aligned, anchor: anchor, now: 50.0, requiresVisualVerification: false)
        XCTAssertTrue(machine.currentState.isAligned)
        let sStillValid = machine.update(orientation: anchor, now: 59.5)
        XCTAssertTrue(sStillValid.isAligned)
        let sTTLExpired = machine.update(orientation: anchor, now: 60.05)
        XCTAssertFalse(sTTLExpired.isAligned)
        XCTAssertTrue(sTTLExpired.shouldAutoDismiss)
        XCTAssertFalse(machine.hasActiveGuidance)

        // Scene abandonment (>= 22° turn): immediately clears BOTH aligned and non-aligned cues!
        _ = machine.setTarget(.aligned, anchor: anchor, now: 70.0, requiresVisualVerification: false)
        let turnedAway = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 25.0)
        let sAbandonAligned = machine.update(orientation: turnedAway, now: 70.2)
        XCTAssertTrue(sAbandonAligned.shouldAutoDismiss)
        XCTAssertFalse(machine.hasActiveGuidance)

        _ = machine.setTarget(panRight, anchor: anchor, now: 80.0, requiresVisualVerification: true)
        let turnedOpposite = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: -25.0)
        let sAbandonActive = machine.update(orientation: turnedOpposite, now: 80.2)
        XCTAssertTrue(sAbandonActive.shouldAutoDismiss)
        XCTAssertFalse(machine.hasActiveGuidance)
    }

    func testFrontCameraOrientationAndVerificationAbortGuards() {
        let upright = RotationMatrix3x3.rotationX(degrees: 90.0)

        // 1. Front camera pitch is negated relative to rear (tilting top back -> rear up +12°, front down -12°)
        let tiltBack = RotationMatrix3x3.rotationX(degrees: 102.0)
        let gTiltBack = GravityVector3(x: -tiltBack.m31, y: -tiltBack.m32, z: -tiltBack.m33)
        let rearBack = MotionMath.extractOrientation(rotationMatrix: tiltBack, gravity: gTiltBack, isFrontCamera: false)
        let frontBack = MotionMath.extractOrientation(rotationMatrix: tiltBack, gravity: gTiltBack, isFrontCamera: true)
        XCTAssertEqual(rearBack.pitchDegrees, 12.0, accuracy: 1e-6)
        XCTAssertEqual(frontBack.pitchDegrees, -12.0, accuracy: 1e-6)

        // Front camera yaw is mirrored, while Earth horizon roll keeps the physical screen roll sign (+10° CW)
        let frontPanRight = RotationMatrix3x3.rotationZ(degrees: 15.0) * upright
        let gPanRight = GravityVector3(x: -frontPanRight.m31, y: -frontPanRight.m32, z: -frontPanRight.m33)
        let oFrontRight = MotionMath.extractOrientation(rotationMatrix: frontPanRight, gravity: gPanRight, isFrontCamera: true)
        XCTAssertEqual(oFrontRight.headingDegrees, 15.0, accuracy: 1e-6)

        let rollCW = upright * RotationMatrix3x3.rotationZ(degrees: -10.0)
        let gRollCW = GravityVector3(x: -rollCW.m31, y: -rollCW.m32, z: -rollCW.m33)
        let oFrontRoll = MotionMath.extractOrientation(rotationMatrix: rollCW, gravity: gRollCW, isFrontCamera: true)
        XCTAssertEqual(oFrontRoll.rollDegrees, 10.0, accuracy: 1e-6)

        // 2. cancelVisualVerification resumes tracking without wiping target
        var machine = GuidanceStateMachine()
        let anchor = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 0)
        let panRight = SpatialGuidance(direction: .right, amount: .medium, yawDeltaDegrees: 14.0, shortLabel: "往右移", isAligned: false)
        _ = machine.setTarget(panRight, anchor: anchor, now: 0.0, requiresVisualVerification: true)
        let atTarget = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 13.5)
        _ = machine.update(orientation: atTarget, now: 0.1)
        let trig = machine.update(orientation: atTarget, now: 0.36)
        XCTAssertTrue(trig.needsVisualVerification)
        XCTAssertFalse(trig.isAligned)

        machine.cancelVisualVerification()
        XCTAssertTrue(machine.hasActiveGuidance)
        let resumed = machine.update(orientation: anchor, now: 0.45)
        XCTAssertTrue(resumed.hasActiveGuidance)
        XCTAssertFalse(resumed.isAligned)
        XCTAssertFalse(resumed.shouldAutoDismiss)

        // 3. >12° drift during awaiting verification aborts cleanly with shouldAutoDismiss = true & isAligned = false
        _ = machine.update(orientation: atTarget, now: 1.0)
        let trig2 = machine.update(orientation: atTarget, now: 1.26)
        XCTAssertTrue(trig2.needsVisualVerification)
        let driftedFar = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 0.0) // 14° away > 12°
        let abortDrift = machine.update(orientation: driftedFar, now: 1.35)
        XCTAssertTrue(abortDrift.shouldAutoDismiss)
        XCTAssertFalse(abortDrift.isAligned)
        XCTAssertFalse(machine.hasActiveGuidance)

        // 4. Lowering phone (!isUprightForHorizon) during verification aborts cleanly & NEVER aligns
        _ = machine.setTarget(panRight, anchor: anchor, now: 5.0, requiresVisualVerification: true)
        _ = machine.update(orientation: atTarget, now: 5.1)
        _ = machine.update(orientation: atTarget, now: 5.36)
        let loweredPhone = PortraitCameraOrientation(pitchDegrees: -70, rollDegrees: 0, headingDegrees: 13.5, isUprightForHorizon: false)
        let abortLowered = machine.update(orientation: loweredPhone, now: 5.45)
        XCTAssertTrue(abortLowered.shouldAutoDismiss)
        XCTAssertFalse(abortLowered.isAligned)
        XCTAssertFalse(machine.hasActiveGuidance)

        // 5. Hard 5.5s wall-clock timeout during verification aborts cleanly & NEVER aligns
        _ = machine.setTarget(panRight, anchor: anchor, now: 10.0, requiresVisualVerification: true)
        _ = machine.update(orientation: atTarget, now: 10.1)
        _ = machine.update(orientation: atTarget, now: 10.36)
        let stillWaiting = machine.update(orientation: atTarget, now: 15.5) // 5.14s < 5.5s
        XCTAssertFalse(stillWaiting.shouldAutoDismiss)
        XCTAssertFalse(stillWaiting.isAligned)
        let abortTimeout = machine.update(orientation: atTarget, now: 15.90) // 5.54s >= 5.5s
        XCTAssertTrue(abortTimeout.shouldAutoDismiss)
        XCTAssertFalse(abortTimeout.isAligned)
        XCTAssertFalse(machine.hasActiveGuidance)
    }

    // MARK: - V2.3 PhysicalOrientationDetector, SteadyHoldDetector & Anti-Fake-Green Invariants

    func testPhysicalOrientationDetectorHysteresisDwellAndRotationDegrees() {
        XCTAssertEqual(CameraInterfaceOrientation.portrait.uiRotationDegrees, 0.0)
        XCTAssertEqual(CameraInterfaceOrientation.landscapeRight.uiRotationDegrees, 90.0)
        XCTAssertEqual(CameraInterfaceOrientation.landscapeLeft.uiRotationDegrees, -90.0)

        var detector = PhysicalOrientationDetector()
        XCTAssertEqual(detector.currentOrientation, .portrait)

        // LandscapeRight gravity (-0.95, 0.1, 0): must dwell >= 0.25s before switching
        let gLR = GravityVector3(x: -0.95, y: 0.10, z: 0.0)
        XCTAssertEqual(detector.update(gravity: gLR, now: 1.00), .portrait)
        XCTAssertEqual(detector.update(gravity: gLR, now: 1.20), .portrait)
        XCTAssertEqual(detector.update(gravity: gLR, now: 1.26), .landscapeRight)

        // Flat phone (|g.z| = 0.85 > 0.75) MUST be ignored (keeps .landscapeRight)
        let gFlat = GravityVector3(x: 0.0, y: -0.52, z: -0.85)
        XCTAssertEqual(detector.update(gravity: gFlat, now: 2.00), .landscapeRight)
        XCTAssertEqual(detector.update(gravity: gFlat, now: 3.00), .landscapeRight)

        // Diagonal hysteresis deadband (45°, |x| = 0.60 < 0.68, |y| = 0.60) keeps .landscapeRight
        let gDiag = GravityVector3(x: 0.60, y: -0.60, z: 0.0)
        XCTAssertEqual(detector.update(gravity: gDiag, now: 4.00), .landscapeRight)
        XCTAssertEqual(detector.update(gravity: gDiag, now: 4.50), .landscapeRight)

        // LandscapeLeft gravity (+0.95, 0.05, 0) switches after 0.25s dwell
        let gLL = GravityVector3(x: 0.95, y: 0.05, z: 0.0)
        XCTAssertEqual(detector.update(gravity: gLL, now: 5.00), .landscapeRight)
        XCTAssertEqual(detector.update(gravity: gLL, now: 5.26), .landscapeLeft)

        // Back to portrait (0.05, -0.95, 0) switches after 0.25s dwell
        let gPort = GravityVector3(x: 0.05, y: -0.95, z: 0.0)
        XCTAssertEqual(detector.update(gravity: gPort, now: 6.00), .landscapeLeft)
        XCTAssertEqual(detector.update(gravity: gPort, now: 6.26), .portrait)
    }

    func testSteadyHoldDetectorMotionCooldownSceneChangeAndPostShot() {
        var detector = SteadyHoldDetector()
        let o0 = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 0)

        // 1. Swinging fast (> 6°/s) -> never triggers
        XCTAssertFalse(detector.update(orientation: o0, now: 0.0, isBusy: false, isAutoEnabled: true))
        let oMoving = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 5.0)
        XCTAssertFalse(detector.update(orientation: oMoving, now: 0.2, isBusy: false, isAutoEnabled: true)) // 25°/s

        // 2. Hold steady at oMoving for 0.55s -> fires true once
        XCTAssertFalse(detector.update(orientation: oMoving, now: 0.4, isBusy: false, isAutoEnabled: true))
        XCTAssertFalse(detector.update(orientation: oMoving, now: 0.85, isBusy: false, isAutoEnabled: true)) // 0.45s < 0.55s
        XCTAssertTrue(detector.update(orientation: oMoving, now: 0.96, isBusy: false, isAutoEnabled: true)) // 0.56s >= 0.55s
        detector.markTriggered(at: oMoving, now: 0.96)

        // 3. Same stationary spot NEVER auto-retriggers (not at 6s, not at 60s!) — zero spam!
        XCTAssertFalse(detector.update(orientation: oMoving, now: 1.6, isBusy: false, isAutoEnabled: true))
        XCTAssertFalse(detector.update(orientation: oMoving, now: 7.5, isBusy: false, isAutoEnabled: true))
        XCTAssertFalse(detector.update(orientation: oMoving, now: 65.0, isBusy: false, isAutoEnabled: true))

        // Dismissed spot ALSO never re-triggers while stationary at 6s or 60s
        detector.markDismissed(at: oMoving, now: 66.0)
        XCTAssertFalse(detector.update(orientation: oMoving, now: 73.0, isBusy: false, isAutoEnabled: true))
        XCTAssertFalse(detector.update(orientation: oMoving, now: 130.0, isBusy: false, isAutoEnabled: true))

        // 4. Turn >= 22° to a new scene (heading = 30°, delta = 25° >= 22°) + hold steady 0.55s -> fires immediately!
        let oNewScene = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 30.0)
        XCTAssertFalse(detector.update(orientation: oNewScene, now: 130.2, isBusy: false, isAutoEnabled: true)) // moving
        XCTAssertFalse(detector.update(orientation: oNewScene, now: 130.3, isBusy: false, isAutoEnabled: true)) // steady starts
        XCTAssertTrue(detector.update(orientation: oNewScene, now: 130.86, isBusy: false, isAutoEnabled: true))
        detector.markTriggered(at: oNewScene, now: 130.86)

        // 5. markShotCaptured resets scene lock with 1.2s settle pause -> then holding steady 0.55s triggers!
        detector.markShotCaptured(now: 131.0)
        XCTAssertFalse(detector.update(orientation: oNewScene, now: 131.6, isBusy: false, isAutoEnabled: true)) // inside 1.2s settle
        XCTAssertFalse(detector.update(orientation: oNewScene, now: 132.25, isBusy: false, isAutoEnabled: true)) // steady starts post-settle
        XCTAssertTrue(detector.update(orientation: oNewScene, now: 132.81, isBusy: false, isAutoEnabled: true))

        // 6. Auto disabled or busy or lowered phone -> always false
        XCTAssertFalse(detector.update(orientation: oNewScene, now: 134.0, isBusy: true, isAutoEnabled: true))
        XCTAssertFalse(detector.update(orientation: oNewScene, now: 134.8, isBusy: false, isAutoEnabled: false))
        let oDown = PortraitCameraOrientation(pitchDegrees: -75, rollDegrees: 0, headingDegrees: 30, isUprightForHorizon: false)
        XCTAssertFalse(detector.update(orientation: oDown, now: 135.6, isBusy: false, isAutoEnabled: true))
    }

    func testAntiFakeGreenInvariantExhaustive() {
        // 1. shouldAcceptVerificationPass strictly requires defects.isEmpty && guidance?.isAligned == true
        let cleanAligned = DirectorDecision(
            compositionScore: 92,
            guidance: .aligned,
            defects: [],
            reasonShort: "干净了，正好拍"
        )
        XCTAssertTrue(GuidanceStateMachine.shouldAcceptVerificationPass(decision: cleanAligned))

        // Any defect present -> MUST reject even if guidance claims isAligned == true!
        let flawedButClaimedAligned = DirectorDecision(
            compositionScore: 90,
            guidance: .aligned,
            defects: ["左侧有窗框遮挡"],
            reasonShort: "避开窗框"
        )
        XCTAssertFalse(GuidanceStateMachine.shouldAcceptVerificationPass(decision: flawedButClaimedAligned))

        // Empty defects but guidance nil or isAligned == false -> MUST reject!
        let noGuidance = DirectorDecision(compositionScore: 95, guidance: nil, defects: [])
        XCTAssertFalse(GuidanceStateMachine.shouldAcceptVerificationPass(decision: noGuidance))

        let unalignedGuidance = DirectorDecision(
            compositionScore: 80,
            guidance: SpatialGuidance(direction: .left, amount: .small, shortLabel: "往左移", isAligned: false),
            defects: []
        )
        XCTAssertFalse(GuidanceStateMachine.shouldAcceptVerificationPass(decision: unalignedGuidance))

        // Ambiguous subject status -> MUST strictly reject even if defects empty & guidance aligned!
        let ambiguousAligned = DirectorDecision(
            compositionScore: 95,
            guidance: .aligned,
            defects: [],
            subjectStatus: .ambiguous
        )
        XCTAssertFalse(GuidanceStateMachine.shouldAcceptVerificationPass(decision: ambiguousAligned))

        // 2. GuidanceStateMachine with requiresVisualVerification == true NEVER sets isAligned = true locally
        // (even if direction == .holdStill && amount == .none with isAligned == false, or across dwell/timeout/drift!)
        var machine = GuidanceStateMachine()
        let anchor = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 0)
        let unalignedHoldStill = SpatialGuidance(direction: .holdStill, amount: .none, shortLabel: "稳住", isAligned: false)
        let holdState = machine.setTarget(unalignedHoldStill, anchor: anchor, now: 0.0, requiresVisualVerification: true)
        XCTAssertFalse(holdState.isAligned)

        let targetCue = SpatialGuidance(direction: .left, amount: .medium, yawDeltaDegrees: -12.0, shortLabel: "往左移", isAligned: false)
        let atTarget = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: -12.0)

        let initState = machine.setTarget(targetCue, anchor: anchor, now: 0.0, requiresVisualVerification: true)
        XCTAssertFalse(initState.isAligned)
        for step in 1...100 {
            let t = Double(step) * 0.1 // 0.1s .. 10.0s (covers dwell, waiting, and 5.5s timeout abort!)
            let st = machine.update(orientation: atTarget, now: t)
            XCTAssertFalse(st.isAligned, "GuidanceStateMachine MUST NEVER fabricate isAligned=true locally under requiresVisualVerification")
        }
    }

    func testLandscapeAndPortraitInterfaceOrientationRollAndHeading() {
        let upright = RotationMatrix3x3.rotationX(degrees: 90.0)

        // Helper: rotate upright phone by baseRollDeg (0° portrait, +90° landscapeRight, -90° landscapeLeft)
        // plus user CW tilt (+tiltCWDeg rotates screen clockwise = -tiltCWDeg about +Z_dev), plus panRightDeg.
        func sample(
            interfaceOrientation: CameraInterfaceOrientation,
            baseZDeg: Double,
            tiltCWDeg: Double,
            panRightDeg: Double = 0.0
        ) -> PortraitCameraOrientation {
            let m = RotationMatrix3x3.rotationZ(degrees: -panRightDeg)
                * upright
                * RotationMatrix3x3.rotationZ(degrees: baseZDeg - tiltCWDeg)
            let g = GravityVector3(x: -m.m31, y: -m.m32, z: -m.m33)
            return MotionMath.extractOrientation(
                rotationMatrix: m,
                gravity: g,
                interfaceOrientation: interfaceOrientation
            )
        }

        // 1. Portrait (baseZ = 0°)
        XCTAssertEqual(sample(interfaceOrientation: .portrait, baseZDeg: 0, tiltCWDeg: 0).rollDegrees, 0.0, accuracy: 1e-6)
        XCTAssertEqual(sample(interfaceOrientation: .portrait, baseZDeg: 0, tiltCWDeg: 10).rollDegrees, 10.0, accuracy: 1e-6)
        XCTAssertEqual(sample(interfaceOrientation: .portrait, baseZDeg: 0, tiltCWDeg: -10).rollDegrees, -10.0, accuracy: 1e-6)

        // 2. LandscapeRight (Dynamic Island left, USB-C right -> phone rotated +90° CCW around +Z_dev; gravity = (-1, 0, 0))
        let lrLevel = sample(interfaceOrientation: .landscapeRight, baseZDeg: 90, tiltCWDeg: 0, panRightDeg: 15)
        XCTAssertEqual(lrLevel.rollDegrees, 0.0, accuracy: 1e-6)
        XCTAssertEqual(lrLevel.headingDegrees, 15.0, accuracy: 1e-6)
        XCTAssertEqual(lrLevel.pitchDegrees, 0.0, accuracy: 1e-6)
        XCTAssertTrue(lrLevel.isUprightForHorizon)
        XCTAssertEqual(sample(interfaceOrientation: .landscapeRight, baseZDeg: 90, tiltCWDeg: 10, panRightDeg: 15).rollDegrees, 10.0, accuracy: 1e-6)
        XCTAssertEqual(sample(interfaceOrientation: .landscapeRight, baseZDeg: 90, tiltCWDeg: -10, panRightDeg: 15).rollDegrees, -10.0, accuracy: 1e-6)

        // 3. LandscapeLeft (Dynamic Island right, USB-C left -> phone rotated -90° CW around +Z_dev; gravity = (+1, 0, 0))
        let llLevel = sample(interfaceOrientation: .landscapeLeft, baseZDeg: -90, tiltCWDeg: 0, panRightDeg: -20)
        XCTAssertEqual(llLevel.rollDegrees, 0.0, accuracy: 1e-6)
        XCTAssertEqual(llLevel.headingDegrees, -20.0, accuracy: 1e-6)
        XCTAssertEqual(llLevel.pitchDegrees, 0.0, accuracy: 1e-6)
        XCTAssertTrue(llLevel.isUprightForHorizon)
        XCTAssertEqual(sample(interfaceOrientation: .landscapeLeft, baseZDeg: -90, tiltCWDeg: 10, panRightDeg: -20).rollDegrees, 10.0, accuracy: 1e-6)
        XCTAssertEqual(sample(interfaceOrientation: .landscapeLeft, baseZDeg: -90, tiltCWDeg: -10, panRightDeg: -20).rollDegrees, -10.0, accuracy: 1e-6)
    }

    func testPortraitToUprightNormalizedCoordinateMappingAllOrientations() {
        // Corner checks matching `GradingEngine.orientPortraitFrameForAI` pixel-for-pixel:
        // Portrait top-left (0,0), top-right (1,0), bottom-right (1,1), bottom-left (0,1)
        let pTL = NormalizedPoint(x: 0.0, y: 0.0)
        let pTR = NormalizedPoint(x: 1.0, y: 0.0)
        let pBR = NormalizedPoint(x: 1.0, y: 1.0)
        let pBL = NormalizedPoint(x: 0.0, y: 1.0)

        // 1. Portrait = identity
        XCTAssertEqual(MotionMath.portraitNormalizedPointToUpright(pTL, orientation: .portrait), pTL)
        XCTAssertEqual(MotionMath.portraitNormalizedPointToUpright(pTR, orientation: .portrait), pTR)

        // 2. LandscapeRight (90° CCW): right edge (x=1) -> top (y'=0), top edge (y=0) -> left (x'=0)
        XCTAssertEqual(MotionMath.portraitNormalizedPointToUpright(pTL, orientation: .landscapeRight), NormalizedPoint(x: 0.0, y: 1.0))
        XCTAssertEqual(MotionMath.portraitNormalizedPointToUpright(pTR, orientation: .landscapeRight), NormalizedPoint(x: 0.0, y: 0.0))
        XCTAssertEqual(MotionMath.portraitNormalizedPointToUpright(pBR, orientation: .landscapeRight), NormalizedPoint(x: 1.0, y: 0.0))
        XCTAssertEqual(MotionMath.portraitNormalizedPointToUpright(pBL, orientation: .landscapeRight), NormalizedPoint(x: 1.0, y: 1.0))

        // 3. LandscapeLeft (90° CW): left edge (x=0) -> top (y'=0), top edge (y=0) -> right (x'=1)
        XCTAssertEqual(MotionMath.portraitNormalizedPointToUpright(pTL, orientation: .landscapeLeft), NormalizedPoint(x: 1.0, y: 0.0))
        XCTAssertEqual(MotionMath.portraitNormalizedPointToUpright(pTR, orientation: .landscapeLeft), NormalizedPoint(x: 1.0, y: 1.0))
        XCTAssertEqual(MotionMath.portraitNormalizedPointToUpright(pBR, orientation: .landscapeLeft), NormalizedPoint(x: 0.0, y: 1.0))
        XCTAssertEqual(MotionMath.portraitNormalizedPointToUpright(pBL, orientation: .landscapeLeft), NormalizedPoint(x: 0.0, y: 0.0))

        // 4. Exact inverse round-trip on arbitrary asymmetric points & rectangles across all 3 orientations
        let samplePoint = NormalizedPoint(x: 0.23, y: 0.71)
        let sampleRect = NormalizedRect(x: 0.15, y: 0.25, w: 0.35, h: 0.45)

        for orientation in CameraInterfaceOrientation.allCases {
            let upPt = MotionMath.portraitNormalizedPointToUpright(samplePoint, orientation: orientation)
            let rtPt = MotionMath.uprightNormalizedPointToPortrait(upPt, orientation: orientation)
            XCTAssertEqual(rtPt.x, samplePoint.x, accuracy: 1e-9)
            XCTAssertEqual(rtPt.y, samplePoint.y, accuracy: 1e-9)

            let upRect = MotionMath.portraitNormalizedRectToUpright(sampleRect, orientation: orientation)
            let rtRect = MotionMath.uprightNormalizedRectToPortrait(upRect, orientation: orientation)
            XCTAssertEqual(rtRect.x, sampleRect.x, accuracy: 1e-9)
            XCTAssertEqual(rtRect.y, sampleRect.y, accuracy: 1e-9)
            XCTAssertEqual(rtRect.w, sampleRect.w, accuracy: 1e-9)
            XCTAssertEqual(rtRect.h, sampleRect.h, accuracy: 1e-9)
        }

        // Verify red right strip (x: 0.85..1.0, y: 0..1) lands at upright TOP strip in .landscapeRight
        let rightStrip = NormalizedRect(x: 0.85, y: 0.0, w: 0.15, h: 1.0)
        let upRightStrip = MotionMath.portraitNormalizedRectToUpright(rightStrip, orientation: .landscapeRight)
        XCTAssertEqual(upRightStrip.x, 0.0, accuracy: 1e-9)
        XCTAssertEqual(upRightStrip.y, 0.0, accuracy: 1e-9)
        XCTAssertEqual(upRightStrip.w, 1.0, accuracy: 1e-9)
        XCTAssertEqual(upRightStrip.h, 0.15, accuracy: 1e-9)
    }
}
