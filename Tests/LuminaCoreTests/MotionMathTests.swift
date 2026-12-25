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

        // Swing outside 6.0° hold band -> cleanly resumes live guidance
        let movedAway = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 1.0)
        let s4 = machine.update(orientation: movedAway, now: 10.60)
        XCTAssertFalse(s4.isAligned)
        XCTAssertEqual(s4.liveDirection, .right)
        XCTAssertEqual(s4.visualStyle, .reticle)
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

        // Dwell completed (0.13s >= 0.12s): emits one-shot verification trigger, NOT green aligned yet!
        let sTrigger = machine.update(orientation: alignedOrientation, now: 10.33)
        XCTAssertTrue(sTrigger.needsVisualVerification)
        XCTAssertFalse(sTrigger.isAligned)
        XCTAssertFalse(sTrigger.justLockedIn)

        // Next 60Hz tick while waiting for AI (within 4.0s window): one-shot trigger cleared, still awaiting confirmation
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

        // Post-confirm: drifting past 6° and returning to sweet spot MUST re-lock directly without infinite re-verification!
        let driftedOut = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 5.0)
        let sOut = machine.update(orientation: driftedOut, now: 11.5)
        XCTAssertFalse(sOut.isAligned)
        _ = machine.update(orientation: alignedOrientation, now: 11.7)
        let sRelocked = machine.update(orientation: alignedOrientation, now: 11.85)
        XCTAssertTrue(sRelocked.isAligned)
        XCTAssertTrue(sRelocked.justLockedIn)
        XCTAssertFalse(sRelocked.needsVisualVerification)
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

        // Front camera yaw & roll are mirrored so selfie guidance & horizon match the user's true direction
        let frontPanRight = RotationMatrix3x3.rotationZ(degrees: 15.0) * upright
        let gPanRight = GravityVector3(x: -frontPanRight.m31, y: -frontPanRight.m32, z: -frontPanRight.m33)
        let oFrontRight = MotionMath.extractOrientation(rotationMatrix: frontPanRight, gravity: gPanRight, isFrontCamera: true)
        XCTAssertEqual(oFrontRight.headingDegrees, 15.0, accuracy: 1e-6)

        let rollCW = upright * RotationMatrix3x3.rotationZ(degrees: -10.0)
        let gRollCW = GravityVector3(x: -rollCW.m31, y: -rollCW.m32, z: -rollCW.m33)
        let oFrontRoll = MotionMath.extractOrientation(rotationMatrix: rollCW, gravity: gRollCW, isFrontCamera: true)
        XCTAssertEqual(oFrontRoll.rollDegrees, -10.0, accuracy: 1e-6)

        // 2. cancelVisualVerification resumes tracking without wiping target
        var machine = GuidanceStateMachine()
        let anchor = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 0)
        let panRight = SpatialGuidance(direction: .right, amount: .medium, yawDeltaDegrees: 14.0, shortLabel: "往右移", isAligned: false)
        _ = machine.setTarget(panRight, anchor: anchor, now: 0.0, requiresVisualVerification: true)
        let atTarget = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 13.5)
        _ = machine.update(orientation: atTarget, now: 0.1)
        let trig = machine.update(orientation: atTarget, now: 0.25)
        XCTAssertTrue(trig.needsVisualVerification)

        machine.cancelVisualVerification()
        XCTAssertTrue(machine.hasActiveGuidance)
        let resumed = machine.update(orientation: anchor, now: 0.35)
        XCTAssertTrue(resumed.hasActiveGuidance)
        XCTAssertFalse(resumed.shouldAutoDismiss)

        // 3. >12° drift during awaiting verification aborts cleanly with shouldAutoDismiss = true
        _ = machine.update(orientation: atTarget, now: 1.0)
        let trig2 = machine.update(orientation: atTarget, now: 1.15)
        XCTAssertTrue(trig2.needsVisualVerification)
        let driftedFar = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 0.0) // 14° away > 12°
        let abortDrift = machine.update(orientation: driftedFar, now: 1.25)
        XCTAssertTrue(abortDrift.shouldAutoDismiss)
        XCTAssertFalse(machine.hasActiveGuidance)

        // 4. Lowering phone (!isUprightForHorizon) during verification aborts cleanly
        _ = machine.setTarget(panRight, anchor: anchor, now: 5.0, requiresVisualVerification: true)
        _ = machine.update(orientation: atTarget, now: 5.1)
        _ = machine.update(orientation: atTarget, now: 5.25)
        let loweredPhone = PortraitCameraOrientation(pitchDegrees: -70, rollDegrees: 0, headingDegrees: 13.5, isUprightForHorizon: false)
        let abortLowered = machine.update(orientation: loweredPhone, now: 5.35)
        XCTAssertTrue(abortLowered.shouldAutoDismiss)
        XCTAssertFalse(machine.hasActiveGuidance)

        // 5. Hard 4.0s wall-clock timeout during verification aborts cleanly
        _ = machine.setTarget(panRight, anchor: anchor, now: 10.0, requiresVisualVerification: true)
        _ = machine.update(orientation: atTarget, now: 10.1)
        _ = machine.update(orientation: atTarget, now: 10.25)
        let stillWaiting = machine.update(orientation: atTarget, now: 14.0) // 3.75s < 4.0s
        XCTAssertFalse(stillWaiting.shouldAutoDismiss)
        let abortTimeout = machine.update(orientation: atTarget, now: 14.30) // 4.05s >= 4.0s
        XCTAssertTrue(abortTimeout.shouldAutoDismiss)
        XCTAssertFalse(machine.hasActiveGuidance)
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
}
