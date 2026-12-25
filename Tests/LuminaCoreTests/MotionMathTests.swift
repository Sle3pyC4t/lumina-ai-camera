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
}
