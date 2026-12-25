import Foundation
import XCTest
@testable import LuminaCore

final class ExposureSolverTests: XCTestCase {

    // MARK: - Linear Exposure Factor Math

    func testTargetLinearExposureFactorFormula() {
        let telemetry = CameraTelemetry(
            iso: 100,
            shutterSeconds: 1.0 / 120.0,
            aperture: 1.8,
            evBias: 0.0,
            exposureTargetOffset: 0.3
        )
        let n = Double(Float(1.8))
        let kCur = (1.0 / 120.0 * 100.0) / (n * n)
        XCTAssertEqual(telemetry.linearExposureFactor, kCur, accuracy: 1e-9)

        let kTarget = ExposureSolver.targetLinearExposureFactor(telemetry: telemetry, evBias: -0.7)
        // K_target = K_cur * 2^(-0.7 - 0.3) = K_cur * 0.5
        XCTAssertEqual(kTarget, kCur * 0.5, accuracy: 1e-9)
    }

    // MARK: - Mode 1: Auto With Bias

    func testAutoWithBiasClampsBiasZoomFocusAndWhiteBalance() {
        let telemetry = CameraTelemetry(
            iso: 100,
            shutterSeconds: 1.0 / 250.0,
            aperture: 1.6,
            zoomFactor: 1.0,
            equivalentFocalLengthMM: 26
        )
        let command = HardwareControlCommand(
            mode: .autoWithBias,
            zoomFactor: 4.0, // exceeds iPhone 16 max 2.0x
            evBias: -12.0,   // exceeds min -8.0 EV
            whiteBalanceKelvin: 6200,
            whiteBalanceTint: 12,
            focusPoint: NormalizedPoint(x: 1.4, y: -0.2),
            focusLensPosition: 1.5
        )

        let plan = ExposureSolver.solve(
            command: command,
            telemetry: telemetry,
            capabilities: .iPhone16Main
        )

        XCTAssertEqual(plan.mode, .autoWithBias)
        XCTAssertEqual(plan.exposure, .continuousAuto(evBias: -8.0))
        XCTAssertEqual(plan.zoomFactor, 2.0)
        XCTAssertEqual(plan.focusPoint, NormalizedPoint(x: 1.0, y: 0.0))
        XCTAssertEqual(plan.focusLensPosition, 1.0)
        XCTAssertEqual(plan.whiteBalance?.kelvin, 6200)
        XCTAssertEqual(plan.whiteBalance?.tint, 12)
        XCTAssertTrue(plan.wasClamped)
        XCTAssertEqual(plan.exposureDeltaEV, 0.0, accuracy: 1e-9)
    }

    // MARK: - Mode 2: Aperture Priority (iPhone 18 Pro Variable Aperture)

    func testAperturePrioritySnapsToPhone18ProPhysicalStops() {
        let telemetry = CameraTelemetry(
            iso: 100,
            shutterSeconds: 1.0 / 500.0,
            aperture: 1.48,
            exposureTargetOffset: 0.0,
            zoomFactor: 1.0,
            equivalentFocalLengthMM: 24
        )

        // Request f/2.0 -> snaps in log-stop space to f/1.8
        let command = HardwareControlCommand(
            mode: .aperturePriority,
            zoomFactor: 2.0,
            evBias: -0.7,
            targetAperture: 2.0
        )

        let plan = ExposureSolver.solve(
            command: command,
            telemetry: telemetry,
            capabilities: .iPhone18ProMain
        )

        XCTAssertEqual(plan.mode, .aperturePriority)
        XCTAssertEqual(plan.apertureRouting, .physical(aperture: 1.8))
        XCTAssertTrue(plan.usesPhysicalVariableAperture)
        XCTAssertEqual(plan.virtualBlurRadius, 0.0, accuracy: 1e-9)
        XCTAssertEqual(plan.zoomFactor, 2.0)

        guard case .custom(let shutter, let iso, let physicalAperture) = plan.exposure else {
            return XCTFail("Expected custom exposure for aperturePriority")
        }
        XCTAssertEqual(physicalAperture, 1.8)
        XCTAssertEqual(iso, CameraCapabilityProfile.iPhone18ProMain.minISO, accuracy: 1e-3)
        XCTAssertGreaterThanOrEqual(shutter, CameraCapabilityProfile.iPhone18ProMain.minShutterSeconds)
        XCTAssertLessThanOrEqual(shutter, CameraCapabilityProfile.iPhone18ProMain.maxShutterSeconds)

        // Exact equivalent exposure verification
        let expectedK = ExposureSolver.targetLinearExposureFactor(telemetry: telemetry, evBias: -0.7)
        let achievedK = ExposureSolver.linearExposureFactor(shutterSeconds: shutter, iso: iso, aperture: 1.8)
        XCTAssertEqual(achievedK, expectedK, accuracy: 1e-7)
        XCTAssertEqual(plan.exposureDeltaEV, 0.0, accuracy: 1e-4)
    }

    func testAperturePrioritySnapsAllBoundaryStopsOniPhone18Pro() {
        let profile = CameraCapabilityProfile.iPhone18ProMain
        XCTAssertEqual(profile.nearestSupportedAperture(to: 1.2), 1.48)
        XCTAssertEqual(profile.nearestSupportedAperture(to: 1.48), 1.48)
        XCTAssertEqual(profile.nearestSupportedAperture(to: 1.75), 1.8)
        XCTAssertEqual(profile.nearestSupportedAperture(to: 2.5), 2.8)
        XCTAssertEqual(profile.nearestSupportedAperture(to: 3.5), 4.0)
        XCTAssertEqual(profile.nearestSupportedAperture(to: 8.0), 4.0)
    }

    func testAperturePriorityDimSceneEnforcesHandheldSafeShutterAndRaisesISO() {
        // Dim indoor scene: ISO 800, 1/30s, f/1.48 at 48mm (2x)
        let telemetry = CameraTelemetry(
            iso: 800,
            shutterSeconds: 1.0 / 30.0,
            aperture: 1.48,
            exposureTargetOffset: 0.0,
            zoomFactor: 2.0,
            equivalentFocalLengthMM: 48
        )
        let command = HardwareControlCommand(
            mode: .aperturePriority,
            evBias: 0.0,
            targetAperture: 2.8
        )

        let plan = ExposureSolver.solve(
            command: command,
            telemetry: telemetry,
            capabilities: .iPhone18ProMain
        )

        let expectedSafeShutter = ExposureSolver.handheldSafeShutterSeconds(
            equivalentFocalLengthMM: 48,
            hasOIS: true,
            capabilities: .iPhone18ProMain
        )
        // With OIS at 48mm: min(1 / (0.5 * 48), 1/15) = 1/24s
        XCTAssertEqual(expectedSafeShutter, 1.0 / 24.0, accuracy: 1e-6)

        guard case .custom(let shutter, let iso, let physicalAperture) = plan.exposure else {
            return XCTFail("Expected custom exposure")
        }
        XCTAssertEqual(physicalAperture, 2.8)
        XCTAssertEqual(shutter, expectedSafeShutter, accuracy: 1e-6)
        XCTAssertGreaterThan(iso, CameraCapabilityProfile.iPhone18ProMain.minISO)
        XCTAssertLessThanOrEqual(iso, CameraCapabilityProfile.iPhone18ProMain.maxISO)
        XCTAssertEqual(plan.exposureDeltaEV, 0.0, accuracy: 1e-3)
    }

    // MARK: - Mode 2: Fixed-Aperture Lenses & Automatic Virtual Bokeh Routing

    func testAperturePriorityOniPhone16RoutesShallowDoFToVirtualBokeh() {
        let telemetry = CameraTelemetry(
            iso: 100,
            shutterSeconds: 1.0 / 200.0,
            aperture: 1.6,
            exposureTargetOffset: 0.0,
            zoomFactor: 1.0,
            equivalentFocalLengthMM: 26
        )
        let command = HardwareControlCommand(
            mode: .aperturePriority,
            evBias: -0.5,
            targetAperture: 1.8
        )

        let plan = ExposureSolver.solve(
            command: command,
            telemetry: telemetry,
            capabilities: .iPhone16Main
        )

        XCTAssertFalse(plan.usesPhysicalVariableAperture)
        XCTAssertEqual(plan.resolvedPhysicalAperture, 1.6)
        XCTAssertGreaterThan(plan.virtualBlurRadius, 0.0)

        guard case .virtualBokeh(let phys, let virt, let blur) = plan.apertureRouting else {
            return XCTFail("Expected virtualBokeh routing on iPhone 16 fixed lens")
        }
        XCTAssertEqual(phys, 1.6)
        XCTAssertEqual(virt, 1.8)
        XCTAssertGreaterThan(blur, 5.0)

        guard case .custom(let shutter, let iso, let physicalAperture) = plan.exposure else {
            return XCTFail("Expected custom exposure")
        }
        // Physical aperture MUST be nil on fixed-aperture lens so CameraEngine does not call variable-aperture API
        XCTAssertNil(physicalAperture)

        // Exposure math must use true physical f/1.6 so exposure is exact
        let expectedK = ExposureSolver.targetLinearExposureFactor(telemetry: telemetry, evBias: -0.5)
        let achievedK = ExposureSolver.linearExposureFactor(shutterSeconds: shutter, iso: iso, aperture: 1.6)
        XCTAssertEqual(achievedK, expectedK, accuracy: 1e-7)
        XCTAssertEqual(plan.exposureDeltaEV, 0.0, accuracy: 1e-4)
    }

    func testAperturePriorityOniPhone18ProTelephotoAndUltraWideRoutesToVirtualBokeh() {
        let teleTelemetry = CameraTelemetry(
            iso: 200,
            shutterSeconds: 1.0 / 250.0,
            aperture: 2.8,
            zoomFactor: 4.0,
            equivalentFocalLengthMM: 100
        )
        let telePlan = ExposureSolver.solve(
            command: HardwareControlCommand(mode: .aperturePriority, targetAperture: 1.4),
            telemetry: teleTelemetry,
            capabilities: .iPhone18ProTelephoto
        )
        XCTAssertFalse(telePlan.usesPhysicalVariableAperture)
        XCTAssertEqual(telePlan.resolvedPhysicalAperture, 2.8)
        XCTAssertGreaterThan(telePlan.virtualBlurRadius, 0.0)
        if case .custom(_, _, let physAp) = telePlan.exposure {
            XCTAssertNil(physAp)
        } else {
            XCTFail("Expected custom exposure")
        }

        // Deep DoF request (f/5.6) on fixed lens should NOT inject virtual bokeh blur
        let uwPlan = ExposureSolver.solve(
            command: HardwareControlCommand(mode: .aperturePriority, targetAperture: 5.6),
            telemetry: CameraTelemetry(iso: 100, shutterSeconds: 1.0 / 120.0, aperture: 2.2, zoomFactor: 0.5, equivalentFocalLengthMM: 13),
            capabilities: .iPhone18ProUltraWide
        )
        XCTAssertEqual(uwPlan.apertureRouting, .fixed(aperture: 2.2))
        XCTAssertEqual(uwPlan.virtualBlurRadius, 0.0)

        // Monotonic blur radius check
        XCTAssertGreaterThan(
            ExposureSolver.virtualBokehBlurRadius(forVirtualAperture: 1.4),
            ExposureSolver.virtualBokehBlurRadius(forVirtualAperture: 1.8)
        )
        XCTAssertGreaterThan(
            ExposureSolver.virtualBokehBlurRadius(forVirtualAperture: 1.8),
            ExposureSolver.virtualBokehBlurRadius(forVirtualAperture: 2.8)
        )
        XCTAssertEqual(ExposureSolver.virtualBokehBlurRadius(forVirtualAperture: 4.0), 0.0)
    }

    // MARK: - Mode 3: Shutter Priority

    func testShutterPrioritySlowShutterClosesVariableApertureOniPhone18Pro() {
        // Bright waterfall daylight: 1/400s at ISO 50, f/1.48 -> K_cur = (1/400 * 50) / 1.48^2 = 0.05706
        // User requests slow shutter 1/30s for silky water:
        // At f/1.48: needed ISO = 0.05706 * 2.1904 * 30 = 3.75 (way below minISO 25 -> overexposed!)
        // At f/4.0:  needed ISO = 0.05706 * 16.0 * 30 = 27.39 (>= minISO 25 -> PERFECT exposure!)
        let telemetry = CameraTelemetry(
            iso: 50,
            shutterSeconds: 1.0 / 400.0,
            aperture: 1.48,
            exposureTargetOffset: 0.0,
            zoomFactor: 1.0,
            equivalentFocalLengthMM: 24
        )
        let command = HardwareControlCommand(
            mode: .shutterPriority,
            evBias: 0.0,
            targetShutterSeconds: 1.0 / 30.0
        )

        let plan = ExposureSolver.solve(
            command: command,
            telemetry: telemetry,
            capabilities: .iPhone18ProMain
        )

        XCTAssertEqual(plan.mode, .shutterPriority)
        XCTAssertEqual(plan.apertureRouting, .physical(aperture: 4.0))

        guard case .custom(let shutter, let iso, let physicalAperture) = plan.exposure else {
            return XCTFail("Expected custom exposure")
        }
        XCTAssertEqual(shutter, 1.0 / 30.0, accuracy: 1e-6)
        XCTAssertEqual(physicalAperture, 4.0)
        XCTAssertGreaterThanOrEqual(iso, CameraCapabilityProfile.iPhone18ProMain.minISO)
        XCTAssertLessThanOrEqual(iso, CameraCapabilityProfile.iPhone18ProMain.maxISO)
        XCTAssertEqual(plan.exposureDeltaEV, 0.0, accuracy: 1e-3)
    }

    func testShutterPriorityFastShutterOpensVariableApertureOniPhone18Pro() {
        // Moderate indoor scene shot at f/4.0, ISO 1600, 1/60s.
        // Requesting fast 1/1000s freeze would require ISO ~26667 (> maxISO 6400) at f/4.0,
        // so solver should automatically open physical aperture to f/1.48 or f/1.8!
        let telemetry = CameraTelemetry(
            iso: 1600,
            shutterSeconds: 1.0 / 60.0,
            aperture: 4.0,
            exposureTargetOffset: 0.0
        )
        let command = HardwareControlCommand(
            mode: .shutterPriority,
            targetShutterSeconds: 1.0 / 1000.0
        )

        let plan = ExposureSolver.solve(
            command: command,
            telemetry: telemetry,
            capabilities: .iPhone18ProMain
        )

        guard case .custom(let shutter, let iso, let physicalAperture) = plan.exposure else {
            return XCTFail("Expected custom exposure")
        }
        XCTAssertEqual(shutter, 1.0 / 1000.0, accuracy: 1e-7)
        XCTAssertNotNil(physicalAperture)
        XCTAssertLessThan(physicalAperture ?? 4.0, 2.8)
        XCTAssertLessThanOrEqual(iso, CameraCapabilityProfile.iPhone18ProMain.maxISO)
        XCTAssertEqual(plan.exposureDeltaEV, 0.0, accuracy: 1e-3)
    }

    func testShutterPriorityClampsISOAndShutterOnFixedApertureLens() {
        // Very bright scene on fixed-aperture iPhone 16 with slow shutter -> clamps to minISO & flags overexposure delta
        let telemetry = CameraTelemetry(
            iso: 34,
            shutterSeconds: 1.0 / 2000.0,
            aperture: 1.6
        )
        let command = HardwareControlCommand(
            mode: .shutterPriority,
            targetShutterSeconds: 1.0 / 15.0
        )

        let plan = ExposureSolver.solve(
            command: command,
            telemetry: telemetry,
            capabilities: .iPhone16Main
        )

        guard case .custom(let shutter, let iso, let physicalAperture) = plan.exposure else {
            return XCTFail("Expected custom exposure")
        }
        XCTAssertNil(physicalAperture)
        XCTAssertEqual(shutter, 1.0 / 15.0, accuracy: 1e-6)
        XCTAssertEqual(iso, CameraCapabilityProfile.iPhone16Main.minISO, accuracy: 1e-3)
        XCTAssertTrue(plan.wasClamped)
        XCTAssertGreaterThan(plan.exposureDeltaEV, 5.0)
    }

    // MARK: - Mode 4: Manual Mode & Extreme Clamping

    func testManualModeAppliesExactSettingsAndClampsExtremeValues() {
        let telemetry = CameraTelemetry.neutral

        // Valid astro/fireworks manual settings on iPhone 18 Pro
        let validManual = HardwareControlCommand(
            mode: .manual,
            targetAperture: 1.48,
            targetShutterSeconds: 0.5,
            targetISO: 800,
            whiteBalanceKelvin: 4200,
            whiteBalanceTint: -8,
            focusLensPosition: 1.0
        )
        let validPlan = ExposureSolver.solve(
            command: validManual,
            telemetry: telemetry,
            capabilities: .iPhone18ProMain
        )
        XCTAssertEqual(validPlan.mode, .manual)
        XCTAssertEqual(validPlan.focusLensPosition, 1.0)
        XCTAssertEqual(validPlan.whiteBalance?.kelvin, 4200)
        XCTAssertEqual(validPlan.whiteBalance?.tint, -8)
        XCTAssertFalse(validPlan.wasClamped)
        if case .custom(let shutter, let iso, let physicalAperture) = validPlan.exposure {
            XCTAssertEqual(shutter, 0.5, accuracy: 1e-6)
            XCTAssertEqual(iso, 800, accuracy: 1e-3)
            XCTAssertEqual(physicalAperture, 1.48)
        } else {
            XCTFail("Expected custom exposure")
        }

        // Out-of-bounds manual values MUST be strictly clamped to prevent AVFoundation crash
        let dangerousManual = HardwareControlCommand(
            mode: .manual,
            zoomFactor: 99.0,
            targetAperture: 0.5,
            targetShutterSeconds: 120.0,
            targetISO: 500_000.0,
            whiteBalanceKelvin: 99_999.0,
            whiteBalanceTint: -500.0,
            focusLensPosition: -2.0
        )
        let clampedPlan = ExposureSolver.solve(
            command: dangerousManual,
            telemetry: telemetry,
            capabilities: .iPhone16Main
        )
        XCTAssertTrue(clampedPlan.wasClamped)
        XCTAssertEqual(clampedPlan.zoomFactor, CameraCapabilityProfile.iPhone16Main.maxZoomFactor)
        XCTAssertEqual(clampedPlan.focusLensPosition, 0.0)
        XCTAssertEqual(clampedPlan.whiteBalance?.kelvin, 10_000.0)
        XCTAssertEqual(clampedPlan.whiteBalance?.tint, -150.0)
        if case .custom(let shutter, let iso, let physicalAperture) = clampedPlan.exposure {
            XCTAssertEqual(shutter, CameraCapabilityProfile.iPhone16Main.maxShutterSeconds, accuracy: 1e-6)
            XCTAssertEqual(iso, CameraCapabilityProfile.iPhone16Main.maxISO, accuracy: 1e-3)
            XCTAssertNil(physicalAperture)
        } else {
            XCTFail("Expected custom exposure")
        }
    }

    // MARK: - White Balance & RGBGains Clamping

    func testWhiteBalanceValidationAndRGBGainClamping() {
        let clamped = ExposureSolver.clampWhiteBalanceGains(
            RGBGains(red: 0.2, green: -3.0, blue: 9.5),
            maxGain: 4.0
        )
        XCTAssertEqual(clamped, RGBGains(red: 1.0, green: 1.0, blue: 4.0))

        let nanClamped = RGBGains(red: .nan, green: .infinity, blue: 0.5).normalizedAndClamped(maxGain: 4.0)
        XCTAssertGreaterThanOrEqual(nanClamped.red, 1.0)
        XCTAssertLessThanOrEqual(nanClamped.red, 4.0)
        XCTAssertGreaterThanOrEqual(nanClamped.green, 1.0)
        XCTAssertLessThanOrEqual(nanClamped.green, 4.0)
        XCTAssertGreaterThanOrEqual(nanClamped.blue, 1.0)
        XCTAssertLessThanOrEqual(nanClamped.blue, 4.0)

        let warmWB = ExposureSolver.validateWhiteBalance(kelvin: 7500, tint: 10, maxGain: 4.0)
        let coolWB = ExposureSolver.validateWhiteBalance(kelvin: 3200, tint: -10, maxGain: 4.0)
        // Warmer target Kelvin shifts red/blue balance warmer than cooler Kelvin
        XCTAssertGreaterThan(warmWB.gains.red / warmWB.gains.blue, coolWB.gains.red / coolWB.gains.blue)
        // Every channel strictly inside 1.0 ... 4.0
        for wb in [warmWB, coolWB] {
            XCTAssertTrue((1.0...4.0).contains(wb.gains.red))
            XCTAssertTrue((1.0...4.0).contains(wb.gains.green))
            XCTAssertTrue((1.0...4.0).contains(wb.gains.blue))
        }

        // Extreme / NaN Kelvin & Tint fallback safely
        let extremeWB = ExposureSolver.validateWhiteBalance(kelvin: .nan, tint: .infinity, maxGain: 4.0)
        XCTAssertEqual(extremeWB.kelvin, 5500.0)
        XCTAssertEqual(extremeWB.tint, 0.0)
    }

    // MARK: - Dynamic Probing & Secret Store

    func testDynamicCapabilityProbingDetectsVariableVsFixedAperture() {
        let probedVariable = CameraCapabilityProfile.fromDynamicProbe(
            deviceClass: "ProbedMain",
            availableZoomFactors: [0.5, 1.0, 2.0, 4.0, 8.0],
            minISO: 25,
            maxISO: 6400,
            minShutterSeconds: 1.0 / 80_000.0,
            maxShutterSeconds: 1.0,
            minLensAperture: 1.48,
            maxLensAperture: 4.0,
            currentLensAperture: 1.48,
            supportsCustomApertureExposure: true,
            supportsProRAW: true
        )
        XCTAssertTrue(probedVariable.supportsVariableAperture)
        XCTAssertEqual(probedVariable.supportedApertureStops, [1.48, 1.8, 2.8, 4.0])

        let probedFixed = CameraCapabilityProfile.fromDynamicProbe(
            deviceClass: "ProbedFixed",
            availableZoomFactors: [0.5, 1.0, 2.0],
            minISO: 34,
            maxISO: 3072,
            minShutterSeconds: 1.0 / 80_000.0,
            maxShutterSeconds: 1.0,
            minLensAperture: 1.6,
            maxLensAperture: 1.6,
            currentLensAperture: 1.6,
            supportsCustomApertureExposure: false,
            supportsProRAW: false
        )
        XCTAssertFalse(probedFixed.supportsVariableAperture)
        XCTAssertTrue(probedFixed.supportedApertureStops.isEmpty)
        XCTAssertEqual(probedFixed.fixedAperture, 1.6)
    }

    func testInMemorySecretStoreCRUD() throws {
        let store = InMemorySecretStore()
        XCTAssertNil(try store.readDeepSeekAPIKey())

        try store.saveDeepSeekAPIKey("sk-test-12345")
        XCTAssertEqual(try store.readDeepSeekAPIKey(), "sk-test-12345")

        try store.saveDeepSeekAPIKey("sk-test-updated")
        XCTAssertEqual(try store.readDeepSeekAPIKey(), "sk-test-updated")

        try store.deleteDeepSeekAPIKey()
        XCTAssertNil(try store.readDeepSeekAPIKey())
    }

    // MARK: - V3.0 OpticalIntent Solving (Variable & Fixed Aperture)

    func testOpticalIntentAllFourCasesOniPhone18ProVariableAperture() {
        // 1. .starburst -> narrowest stop (f/4.0) + highlight protection <= -0.30 EV
        let nightTelemetry = CameraTelemetry(
            iso: 200,
            shutterSeconds: 1.0 / 60.0,
            aperture: 1.48,
            zoomFactor: 1.0,
            equivalentFocalLengthMM: 24
        )
        let starburstPlan = ExposureSolver.solve(
            command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .starburst),
            telemetry: nightTelemetry,
            capabilities: .iPhone18ProMain
        )
        XCTAssertEqual(starburstPlan.mode, .aperturePriority)
        XCTAssertEqual(starburstPlan.apertureRouting, .physical(aperture: 4.0))
        if case .custom(_, _, let physAp) = starburstPlan.exposure {
            XCTAssertEqual(physAp, 4.0)
        } else {
            XCTFail("Expected custom exposure for .starburst on variable aperture lens")
        }
        // Highlight protection -0.30 EV reflected in target exposure
        let starburstExpectedK = ExposureSolver.targetLinearExposureFactor(telemetry: nightTelemetry, evBias: -0.30)
        let starburstAchievedK = ExposureSolver.linearExposureFactor(
            shutterSeconds: starburstPlan.resolvedShutterSeconds ?? 0,
            iso: starburstPlan.resolvedISO ?? 0,
            aperture: 4.0
        )
        XCTAssertEqual(starburstAchievedK, starburstExpectedK, accuracy: 1e-6)

        // 2. .edgeToEdgeSharp -> f/2.8 indoors (EV100 < 11), f/4.0 in bright daylight (EV100 >= 11)
        // Indoor: f/1.48, 1/60s, ISO 400 -> EV100 = log2(2.1904*60) - log2(4) ≈ 5.04 (< 11)
        let indoorTelemetry = CameraTelemetry(iso: 400, shutterSeconds: 1.0 / 60.0, aperture: 1.48)
        XCTAssertLessThan(ExposureSolver.estimatedSceneEV100(telemetry: indoorTelemetry), 11.0)
        let indoorSharp = ExposureSolver.solve(
            command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .edgeToEdgeSharp),
            telemetry: indoorTelemetry,
            capabilities: .iPhone18ProMain
        )
        XCTAssertEqual(indoorSharp.apertureRouting, .physical(aperture: 2.8))

        // Bright sun: f/1.48, 1/2000s, ISO 50 -> EV100 = log2(2.1904*2000) - log2(0.5) ≈ 13.1 (>= 11)
        let sunnyTelemetry = CameraTelemetry(iso: 50, shutterSeconds: 1.0 / 2000.0, aperture: 1.48)
        XCTAssertGreaterThanOrEqual(ExposureSolver.estimatedSceneEV100(telemetry: sunnyTelemetry), 11.0)
        let sunnySharp = ExposureSolver.solve(
            command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .edgeToEdgeSharp),
            telemetry: sunnyTelemetry,
            capabilities: .iPhone18ProMain
        )
        XCTAssertEqual(sunnySharp.apertureRouting, .physical(aperture: 4.0))

        // 3. .bokeh -> widest stop (f/1.48)
        let bokehPlan = ExposureSolver.solve(
            command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .bokeh),
            telemetry: indoorTelemetry,
            capabilities: .iPhone18ProMain
        )
        XCTAssertEqual(bokehPlan.apertureRouting, .physical(aperture: 1.48))
        XCTAssertEqual(bokehPlan.virtualBlurRadius, 0.0, accuracy: 1e-9)

        // 4. .freezeMotion -> shutter <= 1/500s, opens aperture wide first; speeds faster in bright sun
        let actionIndoor = CameraTelemetry(iso: 200, shutterSeconds: 1.0 / 120.0, aperture: 2.8)
        let freezeIndoor = ExposureSolver.solve(
            command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .freezeMotion),
            telemetry: actionIndoor,
            capabilities: .iPhone18ProMain
        )
        XCTAssertEqual(freezeIndoor.mode, .shutterPriority)
        XCTAssertEqual(freezeIndoor.apertureRouting, .physical(aperture: 1.48))
        XCTAssertLessThanOrEqual(freezeIndoor.resolvedShutterSeconds ?? 1.0, 1.0 / 500.0 + 1e-9)
        XCTAssertEqual(freezeIndoor.exposureDeltaEV, 0.0, accuracy: 1e-3)

        let freezeSunny = ExposureSolver.solve(
            command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .freezeMotion),
            telemetry: sunnyTelemetry,
            capabilities: .iPhone18ProMain
        )
        XCTAssertEqual(freezeSunny.mode, .shutterPriority)
        XCTAssertLessThan(freezeSunny.resolvedShutterSeconds ?? 1.0, 1.0 / 500.0)
        XCTAssertEqual(freezeSunny.exposureDeltaEV, 0.0, accuracy: 1e-3)

        // 5. Explicit targetAperture overrides opticalIntent default stop
        let explicitOverride = ExposureSolver.solve(
            command: HardwareControlCommand(mode: .aperturePriority, targetAperture: 1.8, opticalIntent: .starburst),
            telemetry: nightTelemetry,
            capabilities: .iPhone18ProMain
        )
        XCTAssertEqual(explicitOverride.apertureRouting, .physical(aperture: 1.8))
    }

    func testOpticalIntentAllFourCasesOniPhone16FixedAperture() {
        let telemetry = CameraTelemetry(iso: 100, shutterSeconds: 1.0 / 250.0, aperture: 1.6, equivalentFocalLengthMM: 26)

        // 1. .starburst -> fixed lens biases EV <= -0.35, no physical variable aperture
        let starburst = ExposureSolver.solve(
            command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .starburst),
            telemetry: telemetry,
            capabilities: .iPhone16Main
        )
        XCTAssertEqual(starburst.mode, .autoWithBias)
        XCTAssertFalse(starburst.usesPhysicalVariableAperture)
        XCTAssertLessThanOrEqual(starburst.resolvedEVBias ?? 0.0, -0.35)

        // 2. .bokeh -> routes to virtualBokeh (virtualBlurRadius > 0), fixed physical f/1.6
        let bokeh = ExposureSolver.solve(
            command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .bokeh),
            telemetry: telemetry,
            capabilities: .iPhone16Main
        )
        XCTAssertFalse(bokeh.usesPhysicalVariableAperture)
        XCTAssertEqual(bokeh.resolvedPhysicalAperture, 1.6)
        XCTAssertGreaterThan(bokeh.virtualBlurRadius, 0.0)

        // 3. .edgeToEdgeSharp -> remains fixed f/1.6 with zero virtual blur
        let sharp = ExposureSolver.solve(
            command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .edgeToEdgeSharp),
            telemetry: telemetry,
            capabilities: .iPhone16Main
        )
        XCTAssertEqual(sharp.apertureRouting, .fixed(aperture: 1.6))
        XCTAssertEqual(sharp.virtualBlurRadius, 0.0, accuracy: 1e-9)

        // 4. .freezeMotion -> shutter <= 1/500s, physicalAperture == nil
        let freeze = ExposureSolver.solve(
            command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .freezeMotion),
            telemetry: telemetry,
            capabilities: .iPhone16Main
        )
        XCTAssertEqual(freeze.mode, .shutterPriority)
        guard case .custom(let shutter, let iso, let physAp) = freeze.exposure else {
            return XCTFail("Expected custom exposure for .freezeMotion")
        }
        XCTAssertNil(physAp)
        XCTAssertLessThanOrEqual(shutter, 1.0 / 500.0 + 1e-9)
        XCTAssertGreaterThanOrEqual(iso, CameraCapabilityProfile.iPhone16Main.minISO)
        XCTAssertEqual(freeze.exposureDeltaEV, 0.0, accuracy: 1e-3)
    }
}
