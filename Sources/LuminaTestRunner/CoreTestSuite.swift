import Foundation
import LuminaCore

/// Ports all 22 ExposureSolver & ColorRecipeCodec unit tests for native local execution via `swift run LuminaTestRunner`.
public enum CoreTestSuite {

    public static func runAll(_ runner: inout TestRunner) async {
        print("\n[CoreTestSuite — ExposureSolver, ColorRecipeCodec & MotionMath]")
        runExposureSolverTests(&runner)
        runColorRecipeCodecTests(&runner)
        runMotionMathTests(&runner)
    }

    // MARK: - ExposureSolver Tests (14)

    private static func runExposureSolverTests(_ runner: inout TestRunner) {
        runner.run("Core.ExposureSolver.testTargetLinearExposureFactorFormula") {
            let telemetry = CameraTelemetry(
                iso: 100,
                shutterSeconds: 1.0 / 120.0,
                aperture: 1.8,
                evBias: 0.0,
                exposureTargetOffset: 0.3
            )
            let n = Double(Float(1.8))
            let kCur = (1.0 / 120.0 * 100.0) / (n * n)
            try assertEqual(telemetry.linearExposureFactor, kCur, accuracy: 1e-9)

            let kTarget = ExposureSolver.targetLinearExposureFactor(telemetry: telemetry, evBias: -0.7)
            try assertEqual(kTarget, kCur * 0.5, accuracy: 1e-9)
        }

        runner.run("Core.ExposureSolver.testAutoWithBiasClampsBiasZoomFocusAndWhiteBalance") {
            let telemetry = CameraTelemetry(
                iso: 100,
                shutterSeconds: 1.0 / 250.0,
                aperture: 1.6,
                zoomFactor: 1.0,
                equivalentFocalLengthMM: 26
            )
            let command = HardwareControlCommand(
                mode: .autoWithBias,
                zoomFactor: 4.0,
                evBias: -12.0,
                whiteBalanceKelvin: 6200,
                whiteBalanceTint: 12,
                focusPoint: NormalizedPoint(x: 1.4, y: -0.2),
                focusLensPosition: 1.5
            )
            let plan = ExposureSolver.solve(command: command, telemetry: telemetry, capabilities: .iPhone16Main)
            try assertEqual(plan.mode, .autoWithBias)
            try assertEqual(plan.exposure, .continuousAuto(evBias: -8.0))
            try assertEqual(plan.zoomFactor, 2.0)
            try assertEqual(plan.focusPoint, NormalizedPoint(x: 1.0, y: 0.0))
            try assertEqual(plan.focusLensPosition, 1.0)
            try assertEqual(plan.whiteBalance?.kelvin, 6200)
            try assertEqual(plan.whiteBalance?.tint, 12)
            try assertTrue(plan.wasClamped)
            try assertEqual(plan.exposureDeltaEV, 0.0, accuracy: 1e-9)
        }

        runner.run("Core.ExposureSolver.testAperturePrioritySnapsToPhone18ProPhysicalStops") {
            let telemetry = CameraTelemetry(
                iso: 100,
                shutterSeconds: 1.0 / 500.0,
                aperture: 1.48,
                exposureTargetOffset: 0.0,
                zoomFactor: 1.0,
                equivalentFocalLengthMM: 24
            )
            let command = HardwareControlCommand(
                mode: .aperturePriority,
                zoomFactor: 2.0,
                evBias: -0.7,
                targetAperture: 2.0
            )
            let plan = ExposureSolver.solve(command: command, telemetry: telemetry, capabilities: .iPhone18ProMain)
            try assertEqual(plan.mode, .aperturePriority)
            try assertEqual(plan.apertureRouting, .physical(aperture: 1.8))
            try assertTrue(plan.usesPhysicalVariableAperture)
            try assertEqual(plan.virtualBlurRadius, 0.0, accuracy: 1e-9)
            try assertEqual(plan.zoomFactor, 2.0)

            guard case .custom(let shutter, let iso, let physicalAperture) = plan.exposure else {
                try fail("Expected custom exposure for aperturePriority")
            }
            try assertEqual(physicalAperture, 1.8)
            try assertEqual(iso, CameraCapabilityProfile.iPhone18ProMain.minISO, accuracy: 1e-3)
            try assertGreaterThanOrEqual(shutter, CameraCapabilityProfile.iPhone18ProMain.minShutterSeconds)
            try assertLessThanOrEqual(shutter, CameraCapabilityProfile.iPhone18ProMain.maxShutterSeconds)

            let expectedK = ExposureSolver.targetLinearExposureFactor(telemetry: telemetry, evBias: -0.7)
            let achievedK = ExposureSolver.linearExposureFactor(shutterSeconds: shutter, iso: iso, aperture: 1.8)
            try assertEqual(achievedK, expectedK, accuracy: 1e-7)
            try assertEqual(plan.exposureDeltaEV, 0.0, accuracy: 1e-4)
        }

        runner.run("Core.ExposureSolver.testAperturePrioritySnapsAllBoundaryStopsOniPhone18Pro") {
            let profile = CameraCapabilityProfile.iPhone18ProMain
            try assertEqual(profile.nearestSupportedAperture(to: 1.2), 1.48)
            try assertEqual(profile.nearestSupportedAperture(to: 1.48), 1.48)
            try assertEqual(profile.nearestSupportedAperture(to: 1.75), 1.8)
            try assertEqual(profile.nearestSupportedAperture(to: 2.5), 2.8)
            try assertEqual(profile.nearestSupportedAperture(to: 3.5), 4.0)
            try assertEqual(profile.nearestSupportedAperture(to: 8.0), 4.0)
        }

        runner.run("Core.ExposureSolver.testAperturePriorityDimSceneEnforcesHandheldSafeShutterAndRaisesISO") {
            let telemetry = CameraTelemetry(
                iso: 800,
                shutterSeconds: 1.0 / 30.0,
                aperture: 1.48,
                exposureTargetOffset: 0.0,
                zoomFactor: 2.0,
                equivalentFocalLengthMM: 48
            )
            let command = HardwareControlCommand(mode: .aperturePriority, evBias: 0.0, targetAperture: 2.8)
            let plan = ExposureSolver.solve(command: command, telemetry: telemetry, capabilities: .iPhone18ProMain)

            let expectedSafeShutter = ExposureSolver.handheldSafeShutterSeconds(
                equivalentFocalLengthMM: 48,
                hasOIS: true,
                capabilities: .iPhone18ProMain
            )
            try assertEqual(expectedSafeShutter, 1.0 / 24.0, accuracy: 1e-6)

            guard case .custom(let shutter, let iso, let physicalAperture) = plan.exposure else {
                try fail("Expected custom exposure")
            }
            try assertEqual(physicalAperture, 2.8)
            try assertEqual(shutter, expectedSafeShutter, accuracy: 1e-6)
            try assertGreaterThan(iso, CameraCapabilityProfile.iPhone18ProMain.minISO)
            try assertLessThanOrEqual(iso, CameraCapabilityProfile.iPhone18ProMain.maxISO)
            try assertEqual(plan.exposureDeltaEV, 0.0, accuracy: 1e-3)
        }

        runner.run("Core.ExposureSolver.testAperturePriorityOniPhone16RoutesShallowDoFToVirtualBokeh") {
            let telemetry = CameraTelemetry(
                iso: 100,
                shutterSeconds: 1.0 / 200.0,
                aperture: 1.6,
                exposureTargetOffset: 0.0,
                zoomFactor: 1.0,
                equivalentFocalLengthMM: 26
            )
            let command = HardwareControlCommand(mode: .aperturePriority, evBias: -0.5, targetAperture: 1.8)
            let plan = ExposureSolver.solve(command: command, telemetry: telemetry, capabilities: .iPhone16Main)

            try assertFalse(plan.usesPhysicalVariableAperture)
            try assertEqual(plan.resolvedPhysicalAperture, 1.6)
            try assertGreaterThan(plan.virtualBlurRadius, 0.0)

            guard case .virtualBokeh(let phys, let virt, let blur) = plan.apertureRouting else {
                try fail("Expected virtualBokeh routing on iPhone 16 fixed lens")
            }
            try assertEqual(phys, 1.6)
            try assertEqual(virt, 1.8)
            try assertGreaterThan(blur, 5.0)

            guard case .custom(let shutter, let iso, let physicalAperture) = plan.exposure else {
                try fail("Expected custom exposure")
            }
            try assertNil(physicalAperture)

            let expectedK = ExposureSolver.targetLinearExposureFactor(telemetry: telemetry, evBias: -0.5)
            let achievedK = ExposureSolver.linearExposureFactor(shutterSeconds: shutter, iso: iso, aperture: 1.6)
            try assertEqual(achievedK, expectedK, accuracy: 1e-7)
            try assertEqual(plan.exposureDeltaEV, 0.0, accuracy: 1e-4)
        }

        runner.run("Core.ExposureSolver.testAperturePriorityOniPhone18ProTelephotoAndUltraWideRoutesToVirtualBokeh") {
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
            try assertFalse(telePlan.usesPhysicalVariableAperture)
            try assertEqual(telePlan.resolvedPhysicalAperture, 2.8)
            try assertGreaterThan(telePlan.virtualBlurRadius, 0.0)
            guard case .custom(_, _, let physAp) = telePlan.exposure else {
                try fail("Expected custom exposure")
            }
            try assertNil(physAp)

            let uwPlan = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .aperturePriority, targetAperture: 5.6),
                telemetry: CameraTelemetry(iso: 100, shutterSeconds: 1.0 / 120.0, aperture: 2.2, zoomFactor: 0.5, equivalentFocalLengthMM: 13),
                capabilities: .iPhone18ProUltraWide
            )
            try assertEqual(uwPlan.apertureRouting, .fixed(aperture: 2.2))
            try assertEqual(uwPlan.virtualBlurRadius, 0.0, accuracy: 1e-9)

            try assertGreaterThan(
                ExposureSolver.virtualBokehBlurRadius(forVirtualAperture: 1.4),
                ExposureSolver.virtualBokehBlurRadius(forVirtualAperture: 1.8)
            )
            try assertGreaterThan(
                ExposureSolver.virtualBokehBlurRadius(forVirtualAperture: 1.8),
                ExposureSolver.virtualBokehBlurRadius(forVirtualAperture: 2.8)
            )
            try assertEqual(ExposureSolver.virtualBokehBlurRadius(forVirtualAperture: 4.0), 0.0, accuracy: 1e-9)
        }

        runner.run("Core.ExposureSolver.testShutterPrioritySlowShutterClosesVariableApertureOniPhone18Pro") {
            let telemetry = CameraTelemetry(
                iso: 50,
                shutterSeconds: 1.0 / 400.0,
                aperture: 1.48,
                exposureTargetOffset: 0.0,
                zoomFactor: 1.0,
                equivalentFocalLengthMM: 24
            )
            let command = HardwareControlCommand(mode: .shutterPriority, evBias: 0.0, targetShutterSeconds: 1.0 / 30.0)
            let plan = ExposureSolver.solve(command: command, telemetry: telemetry, capabilities: .iPhone18ProMain)

            try assertEqual(plan.mode, .shutterPriority)
            try assertEqual(plan.apertureRouting, .physical(aperture: 4.0))
            guard case .custom(let shutter, let iso, let physicalAperture) = plan.exposure else {
                try fail("Expected custom exposure")
            }
            try assertEqual(shutter, 1.0 / 30.0, accuracy: 1e-6)
            try assertEqual(physicalAperture, 4.0)
            try assertGreaterThanOrEqual(iso, CameraCapabilityProfile.iPhone18ProMain.minISO)
            try assertLessThanOrEqual(iso, CameraCapabilityProfile.iPhone18ProMain.maxISO)
            try assertEqual(plan.exposureDeltaEV, 0.0, accuracy: 1e-3)
        }

        runner.run("Core.ExposureSolver.testShutterPriorityFastShutterOpensVariableApertureOniPhone18Pro") {
            let telemetry = CameraTelemetry(
                iso: 1600,
                shutterSeconds: 1.0 / 60.0,
                aperture: 4.0,
                exposureTargetOffset: 0.0
            )
            let command = HardwareControlCommand(mode: .shutterPriority, targetShutterSeconds: 1.0 / 1000.0)
            let plan = ExposureSolver.solve(command: command, telemetry: telemetry, capabilities: .iPhone18ProMain)

            guard case .custom(let shutter, let iso, let physicalAperture) = plan.exposure else {
                try fail("Expected custom exposure")
            }
            try assertEqual(shutter, 1.0 / 1000.0, accuracy: 1e-7)
            let aperture = try assertNotNil(physicalAperture)
            try assertLessThan(aperture, 2.8)
            try assertLessThanOrEqual(iso, CameraCapabilityProfile.iPhone18ProMain.maxISO)
            try assertEqual(plan.exposureDeltaEV, 0.0, accuracy: 1e-3)
        }

        runner.run("Core.ExposureSolver.testShutterPriorityClampsISOAndShutterOnFixedApertureLens") {
            let telemetry = CameraTelemetry(iso: 34, shutterSeconds: 1.0 / 2000.0, aperture: 1.6)
            let command = HardwareControlCommand(mode: .shutterPriority, targetShutterSeconds: 1.0 / 15.0)
            let plan = ExposureSolver.solve(command: command, telemetry: telemetry, capabilities: .iPhone16Main)

            guard case .custom(let shutter, let iso, let physicalAperture) = plan.exposure else {
                try fail("Expected custom exposure")
            }
            try assertNil(physicalAperture)
            try assertEqual(shutter, 1.0 / 15.0, accuracy: 1e-6)
            try assertEqual(iso, CameraCapabilityProfile.iPhone16Main.minISO, accuracy: 1e-3)
            try assertTrue(plan.wasClamped)
            try assertGreaterThan(plan.exposureDeltaEV, 5.0)
        }

        runner.run("Core.ExposureSolver.testManualModeAppliesExactSettingsAndClampsExtremeValues") {
            let telemetry = CameraTelemetry.neutral
            let validManual = HardwareControlCommand(
                mode: .manual,
                targetAperture: 1.48,
                targetShutterSeconds: 0.5,
                targetISO: 800,
                whiteBalanceKelvin: 4200,
                whiteBalanceTint: -8,
                focusLensPosition: 1.0
            )
            let validPlan = ExposureSolver.solve(command: validManual, telemetry: telemetry, capabilities: .iPhone18ProMain)
            try assertEqual(validPlan.mode, .manual)
            try assertEqual(validPlan.focusLensPosition, 1.0)
            try assertEqual(validPlan.whiteBalance?.kelvin, 4200)
            try assertEqual(validPlan.whiteBalance?.tint, -8)
            try assertFalse(validPlan.wasClamped)
            guard case .custom(let s1, let i1, let a1) = validPlan.exposure else {
                try fail("Expected custom exposure")
            }
            try assertEqual(s1, 0.5, accuracy: 1e-6)
            try assertEqual(i1, 800, accuracy: 1e-3)
            try assertEqual(a1, 1.48)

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
            let clampedPlan = ExposureSolver.solve(command: dangerousManual, telemetry: telemetry, capabilities: .iPhone16Main)
            try assertTrue(clampedPlan.wasClamped)
            try assertEqual(clampedPlan.zoomFactor, CameraCapabilityProfile.iPhone16Main.maxZoomFactor)
            try assertEqual(clampedPlan.focusLensPosition, 0.0)
            try assertEqual(clampedPlan.whiteBalance?.kelvin, 10_000.0)
            try assertEqual(clampedPlan.whiteBalance?.tint, -150.0)
            guard case .custom(let s2, let i2, let a2) = clampedPlan.exposure else {
                try fail("Expected custom exposure")
            }
            try assertEqual(s2, CameraCapabilityProfile.iPhone16Main.maxShutterSeconds, accuracy: 1e-6)
            try assertEqual(i2, CameraCapabilityProfile.iPhone16Main.maxISO, accuracy: 1e-3)
            try assertNil(a2)
        }

        runner.run("Core.ExposureSolver.testWhiteBalanceValidationAndRGBGainClamping") {
            let clamped = ExposureSolver.clampWhiteBalanceGains(
                RGBGains(red: 0.2, green: -3.0, blue: 9.5),
                maxGain: 4.0
            )
            try assertEqual(clamped, RGBGains(red: 1.0, green: 1.0, blue: 4.0))

            let nanClamped = RGBGains(red: .nan, green: .infinity, blue: 0.5).normalizedAndClamped(maxGain: 4.0)
            try assertTrue((1.0...4.0).contains(nanClamped.red))
            try assertTrue((1.0...4.0).contains(nanClamped.green))
            try assertTrue((1.0...4.0).contains(nanClamped.blue))

            let warmWB = ExposureSolver.validateWhiteBalance(kelvin: 7500, tint: 10, maxGain: 4.0)
            let coolWB = ExposureSolver.validateWhiteBalance(kelvin: 3200, tint: -10, maxGain: 4.0)
            try assertGreaterThan(warmWB.gains.red / warmWB.gains.blue, coolWB.gains.red / coolWB.gains.blue)
            for wb in [warmWB, coolWB] {
                try assertTrue((1.0...4.0).contains(wb.gains.red))
                try assertTrue((1.0...4.0).contains(wb.gains.green))
                try assertTrue((1.0...4.0).contains(wb.gains.blue))
            }

            let extremeWB = ExposureSolver.validateWhiteBalance(kelvin: .nan, tint: .infinity, maxGain: 4.0)
            try assertEqual(extremeWB.kelvin, 5500.0)
            try assertEqual(extremeWB.tint, 0.0)
        }

        runner.run("Core.ExposureSolver.testDynamicCapabilityProbingDetectsVariableVsFixedAperture") {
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
            try assertTrue(probedVariable.supportsVariableAperture)
            try assertEqual(probedVariable.supportedApertureStops, [1.48, 1.8, 2.8, 4.0])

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
            try assertFalse(probedFixed.supportsVariableAperture)
            try assertTrue(probedFixed.supportedApertureStops.isEmpty)
            try assertEqual(probedFixed.fixedAperture, 1.6)
        }

        runner.run("Core.Storage.testInMemorySecretStoreCRUD") {
            let store = InMemorySecretStore()
            try assertNil(try store.readDeepSeekAPIKey())
            try store.saveDeepSeekAPIKey("sk-test-12345")
            try assertEqual(try store.readDeepSeekAPIKey(), "sk-test-12345")
            try store.saveDeepSeekAPIKey("sk-test-updated")
            try assertEqual(try store.readDeepSeekAPIKey(), "sk-test-updated")
            try store.deleteDeepSeekAPIKey()
            try assertNil(try store.readDeepSeekAPIKey())
        }

        runner.run("Core.ExposureSolver.testOpticalIntentAllFourCasesOniPhone18ProVariableAperture") {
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
            try assertEqual(starburstPlan.mode, .aperturePriority)
            try assertEqual(starburstPlan.apertureRouting, .physical(aperture: 4.0))
            guard case .custom(_, _, let physAp) = starburstPlan.exposure else {
                try fail("Expected custom exposure for .starburst on variable aperture lens")
            }
            try assertEqual(physAp, 4.0)
            let starburstExpectedK = ExposureSolver.targetLinearExposureFactor(telemetry: nightTelemetry, evBias: -0.30)
            let starburstAchievedK = ExposureSolver.linearExposureFactor(
                shutterSeconds: starburstPlan.resolvedShutterSeconds ?? 0,
                iso: starburstPlan.resolvedISO ?? 0,
                aperture: 4.0
            )
            try assertEqual(starburstAchievedK, starburstExpectedK, accuracy: 1e-6)

            let indoorTelemetry = CameraTelemetry(iso: 400, shutterSeconds: 1.0 / 60.0, aperture: 1.48)
            try assertLessThan(ExposureSolver.estimatedSceneEV100(telemetry: indoorTelemetry), 11.0)
            let indoorSharp = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .edgeToEdgeSharp),
                telemetry: indoorTelemetry,
                capabilities: .iPhone18ProMain
            )
            try assertEqual(indoorSharp.apertureRouting, .physical(aperture: 2.8))

            let sunnyTelemetry = CameraTelemetry(iso: 50, shutterSeconds: 1.0 / 2000.0, aperture: 1.48)
            try assertGreaterThanOrEqual(ExposureSolver.estimatedSceneEV100(telemetry: sunnyTelemetry), 11.0)
            let sunnySharp = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .edgeToEdgeSharp),
                telemetry: sunnyTelemetry,
                capabilities: .iPhone18ProMain
            )
            try assertEqual(sunnySharp.apertureRouting, .physical(aperture: 4.0))

            let bokehPlan = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .bokeh),
                telemetry: indoorTelemetry,
                capabilities: .iPhone18ProMain
            )
            try assertEqual(bokehPlan.apertureRouting, .physical(aperture: 1.48))
            try assertEqual(bokehPlan.virtualBlurRadius, 0.0, accuracy: 1e-9)

            let actionIndoor = CameraTelemetry(iso: 200, shutterSeconds: 1.0 / 120.0, aperture: 2.8)
            let freezeIndoor = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .freezeMotion),
                telemetry: actionIndoor,
                capabilities: .iPhone18ProMain
            )
            try assertEqual(freezeIndoor.mode, .shutterPriority)
            try assertEqual(freezeIndoor.apertureRouting, .physical(aperture: 1.48))
            try assertLessThanOrEqual(freezeIndoor.resolvedShutterSeconds ?? 1.0, 1.0 / 500.0 + 1e-9)
            try assertEqual(freezeIndoor.exposureDeltaEV, 0.0, accuracy: 1e-3)

            let freezeSunny = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .freezeMotion),
                telemetry: sunnyTelemetry,
                capabilities: .iPhone18ProMain
            )
            try assertEqual(freezeSunny.mode, .shutterPriority)
            try assertLessThan(freezeSunny.resolvedShutterSeconds ?? 1.0, 1.0 / 500.0)
            try assertEqual(freezeSunny.exposureDeltaEV, 0.0, accuracy: 1e-3)

            let explicitOverride = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .aperturePriority, targetAperture: 1.8, opticalIntent: .starburst),
                telemetry: nightTelemetry,
                capabilities: .iPhone18ProMain
            )
            try assertEqual(explicitOverride.apertureRouting, .physical(aperture: 1.8))
        }

        runner.run("Core.ExposureSolver.testOpticalIntentAllFourCasesOniPhone16FixedAperture") {
            let telemetry = CameraTelemetry(iso: 100, shutterSeconds: 1.0 / 250.0, aperture: 1.6, equivalentFocalLengthMM: 26)

            let starburst = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .starburst),
                telemetry: telemetry,
                capabilities: .iPhone16Main
            )
            try assertEqual(starburst.mode, .autoWithBias)
            try assertFalse(starburst.usesPhysicalVariableAperture)
            try assertLessThanOrEqual(starburst.resolvedEVBias ?? 0.0, -0.35)

            let bokeh = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .bokeh),
                telemetry: telemetry,
                capabilities: .iPhone16Main
            )
            try assertFalse(bokeh.usesPhysicalVariableAperture)
            try assertEqual(bokeh.resolvedPhysicalAperture, 1.6)
            try assertGreaterThan(bokeh.virtualBlurRadius, 0.0)

            let sharp = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .edgeToEdgeSharp),
                telemetry: telemetry,
                capabilities: .iPhone16Main
            )
            try assertEqual(sharp.apertureRouting, .fixed(aperture: 1.6))
            try assertEqual(sharp.virtualBlurRadius, 0.0, accuracy: 1e-9)

            let freeze = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .freezeMotion),
                telemetry: telemetry,
                capabilities: .iPhone16Main
            )
            try assertEqual(freeze.mode, .shutterPriority)
            guard case .custom(let shutter, let iso, let physAp) = freeze.exposure else {
                try fail("Expected custom exposure for .freezeMotion")
            }
            try assertNil(physAp)
            try assertLessThanOrEqual(shutter, 1.0 / 500.0 + 1e-9)
            try assertGreaterThanOrEqual(iso, CameraCapabilityProfile.iPhone16Main.minISO)
            try assertEqual(freeze.exposureDeltaEV, 0.0, accuracy: 1e-3)
        }
    }

    // MARK: - ColorRecipeCodec Tests (8)

    private static func runColorRecipeCodecTests(_ runner: inout TestRunner) {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        runner.run("Core.ColorRecipeCodec.testDecodeSpecColorRecipeProtocolBAndRoundTrip") {
            let json = """
            {
              "styleName": "富士 Classic Chrome 蓝调",
              "explanation": "压低高光霓虹保留色彩层次，阴影微冷，主体面部单独提亮 0.25 档",
              "global": {
                "exposure": -0.1,
                "contrast": 1.08,
                "highlights": -0.45,
                "shadows": 0.30,
                "blacks": -0.05,
                "whites": 0.05,
                "temperatureDelta": -280,
                "tintDelta": 6,
                "vibrance": 0.15,
                "saturation": -0.05
              },
              "splitTone": {
                "shadowHue": 208,
                "shadowSaturation": 0.18,
                "highlightHue": 40,
                "highlightSaturation": 0.10,
                "balance": 0.0
              },
              "film": {
                "grainAmount": 0.16,
                "grainSize": 1.1,
                "halationAmount": 0.20,
                "vignetteIntensity": 0.28
              },
              "local": {
                "subjectExposure": 0.25,
                "subjectWarmth": 120,
                "backgroundExposure": -0.30,
                "backgroundBlurRadius": 6.0,
                "skyExposure": -0.35,
                "skySaturation": 0.20
              },
              "geometry": {
                "straightenDegrees": -1.4,
                "aspectRatio": "16:9",
                "cropCenterOffset": { "x": 0.0, "y": -0.04 },
                "cropScale": 0.92
              }
            }
            """
            let recipe = try decoder.decode(ColorRecipe.self, from: Data(json.utf8))
            try assertEqual(recipe.styleName, "富士 Classic Chrome 蓝调")
            try assertEqual(recipe.global.exposure, -0.1, accuracy: 1e-6)
            try assertEqual(recipe.global.contrast, 1.08, accuracy: 1e-6)
            try assertEqual(recipe.global.temperatureDelta, -280, accuracy: 1e-6)
            try assertEqual(recipe.splitTone.shadowHue, 208, accuracy: 1e-6)
            try assertEqual(recipe.film.halationAmount, 0.20, accuracy: 1e-6)
            try assertEqual(recipe.local.backgroundBlurRadius, 6.0, accuracy: 1e-6)
            try assertEqual(recipe.geometry.straightenDegrees, -1.4, accuracy: 1e-6)
            try assertEqual(recipe.geometry.aspectRatio, .ratio16x9)
            try assertEqual(recipe.geometry.cropCenterOffset, NormalizedPoint(x: 0.0, y: -0.04))
            try assertEqual(recipe.geometry.cropScale, 0.92, accuracy: 1e-6)
            try assertFalse(recipe.isIdentity)

            let encoded = try encoder.encode(recipe)
            let roundTripped = try decoder.decode(ColorRecipe.self, from: encoded)
            try assertEqual(roundTripped, recipe)
        }

        runner.run("Core.ColorRecipeCodec.testTolerantDecodingOfEmptyAndPartialColorRecipeJSON") {
            let emptyRecipe = try decoder.decode(ColorRecipe.self, from: Data("{}".utf8))
            try assertEqual(emptyRecipe, .identity)
            try assertTrue(emptyRecipe.isIdentity)

            let partialJSON = """
            {
              "styleName": "Soft Film",
              "global": {
                "exposure": "-0.35",
                "contrast": null,
                "shadows": 0.25
              },
              "splitTone": null,
              "film": { "grainAmount": 0.22 },
              "geometry": { "aspectRatio": "unknown_ratio", "cropScale": null }
            }
            """
            let partial = try decoder.decode(ColorRecipe.self, from: Data(partialJSON.utf8))
            try assertEqual(partial.styleName, "Soft Film")
            try assertEqual(partial.explanation, "")
            try assertEqual(partial.global.exposure, -0.35, accuracy: 1e-6)
            try assertEqual(partial.global.contrast, 1.0, accuracy: 1e-6)
            try assertEqual(partial.global.shadows, 0.25, accuracy: 1e-6)
            try assertEqual(partial.splitTone, .identity)
            try assertEqual(partial.film.grainAmount, 0.22, accuracy: 1e-6)
            try assertEqual(partial.film.grainSize, 1.0, accuracy: 1e-6)
            try assertEqual(partial.local, .identity)
            try assertEqual(partial.geometry.aspectRatio, .original)
            try assertEqual(partial.geometry.cropScale, 1.0, accuracy: 1e-6)

            let aliasRecipe = try decoder.decode(ColorRecipe.self, from: Data(#"{"geometry": {"aspectRatio": "16 x 9"}}"#.utf8))
            try assertEqual(aliasRecipe.geometry.aspectRatio, .ratio16x9)
            try assertEqual(aliasRecipe.geometry.aspectRatio.numericRatio ?? 0, 16.0 / 9.0, accuracy: 1e-6)
        }

        runner.run("Core.ColorRecipeCodec.testInvalidRootJSONThrowsDecodingError") {
            try assertThrows(try decoder.decode(ColorRecipe.self, from: Data("not-json".utf8)))
            try assertThrows(try decoder.decode(ColorRecipe.self, from: Data("[1, 2, 3]".utf8)))
        }

        runner.run("Core.ColorRecipeCodec.testExtremeAndNonFiniteColorRecipeValuesAreClamped") {
            let extreme = ColorRecipe(
                styleName: "   ",
                explanation: "Extreme test",
                global: GlobalAdjustments(
                    exposure: 99.0, contrast: -5.0, highlights: -10.0, shadows: 10.0,
                    blacks: -9.0, whites: 9.0, temperatureDelta: 50_000.0, tintDelta: -999.0,
                    vibrance: .nan, saturation: .infinity
                ),
                splitTone: SplitToneAdjustments(
                    shadowHue: -45.0, shadowSaturation: 5.0,
                    highlightHue: 720.0, highlightSaturation: -2.0, balance: 4.0
                ),
                film: FilmAdjustments(
                    grainAmount: 3.0, grainSize: 0.01, halationAmount: -1.0, vignetteIntensity: 8.0
                ),
                local: LocalAdjustments(
                    subjectExposure: 12.0, subjectWarmth: -9000.0, backgroundExposure: -20.0,
                    backgroundBlurRadius: 500.0, skyExposure: 15.0, skySaturation: -5.0
                ),
                geometry: GeometryAdjustments(
                    straightenDegrees: 180.0, aspectRatio: .ratio1x1,
                    cropCenterOffset: NormalizedPoint(x: 2.5, y: -3.0), cropScale: 0.02
                )
            )
            let clamped = extreme.clamped()
            try assertEqual(clamped.styleName, "Original")
            try assertEqual(clamped.global.exposure, 3.0)
            try assertEqual(clamped.global.contrast, 0.5)
            try assertEqual(clamped.global.highlights, -1.0)
            try assertEqual(clamped.global.shadows, 1.0)
            try assertEqual(clamped.global.blacks, -0.5)
            try assertEqual(clamped.global.whites, 0.5)
            try assertEqual(clamped.global.temperatureDelta, 3000.0)
            try assertEqual(clamped.global.tintDelta, -100.0)
            try assertEqual(clamped.global.vibrance, 0.0)
            try assertEqual(clamped.global.saturation, 0.0)
            try assertEqual(clamped.splitTone.shadowHue, 0.0)
            try assertEqual(clamped.splitTone.shadowSaturation, 1.0)
            try assertEqual(clamped.splitTone.highlightHue, 360.0)
            try assertEqual(clamped.splitTone.highlightSaturation, 0.0)
            try assertEqual(clamped.splitTone.balance, 1.0)
            try assertEqual(clamped.film.grainAmount, 1.0)
            try assertEqual(clamped.film.grainSize, 0.5)
            try assertEqual(clamped.film.halationAmount, 0.0)
            try assertEqual(clamped.film.vignetteIntensity, 1.0)
            try assertEqual(clamped.local.subjectExposure, 2.0)
            try assertEqual(clamped.local.subjectWarmth, -1500.0)
            try assertEqual(clamped.local.backgroundExposure, -2.5)
            try assertEqual(clamped.local.backgroundBlurRadius, 30.0)
            try assertEqual(clamped.local.skyExposure, 2.0)
            try assertEqual(clamped.local.skySaturation, -1.0)
            try assertEqual(clamped.geometry.straightenDegrees, 45.0)
            try assertEqual(clamped.geometry.aspectRatio, .ratio1x1)
            try assertEqual(clamped.geometry.cropCenterOffset, NormalizedPoint(x: 0.5, y: -0.5))
            try assertEqual(clamped.geometry.cropScale, 0.25)
        }

        runner.run("Core.DirectorDecisionCodec.testDecodeSpecDirectorDecisionProtocolA") {
            let json = """
            {
              "sceneType": "sunset_portrait",
              "compositionScore": 78,
              "tip": "向右移半步避开背景路灯，机位略低更显修长",
              "guideBox": { "x": 0.35, "y": 0.22, "w": 0.32, "h": 0.58 },
              "hardware": {
                "mode": "aperturePriority",
                "zoomFactor": 2.0,
                "evBias": -0.7,
                "targetAperture": 1.8,
                "targetShutterSeconds": null,
                "targetISO": null,
                "whiteBalanceKelvin": 6200,
                "whiteBalanceTint": 5,
                "focusPoint": { "x": 0.51, "y": 0.34 },
                "focusLensPosition": null
              },
              "suggestedPresetName": "日落暖金胶片",
              "livePreviewRecipe": null
            }
            """
            let decision = try decoder.decode(DirectorDecision.self, from: Data(json.utf8))
            try assertEqual(decision.sceneType, "sunset_portrait")
            try assertEqual(decision.compositionScore, 78)
            try assertEqual(decision.guideBox, GuideBox(x: 0.35, y: 0.22, w: 0.32, h: 0.58))
            try assertEqual(decision.hardware.mode, .aperturePriority)
            try assertEqual(decision.hardware.zoomFactor, 2.0)
            try assertEqual(decision.hardware.evBias, -0.7)
            try assertEqual(decision.hardware.targetAperture, 1.8)
            try assertNil(decision.hardware.targetShutterSeconds)
            try assertNil(decision.hardware.targetISO)
            try assertEqual(decision.hardware.whiteBalanceKelvin, 6200)
            try assertEqual(decision.hardware.whiteBalanceTint, 5)
            try assertEqual(decision.hardware.focusPoint, NormalizedPoint(x: 0.51, y: 0.34))
            try assertEqual(decision.suggestedPresetName, "日落暖金胶片")
            try assertNil(decision.livePreviewRecipe)
        }

        runner.run("Core.DirectorDecisionCodec.testTolerantDirectorDecisionDecodingAndClamping") {
            let partialJSON = """
            {
              "compositionScore": 142.6,
              "guideBox": { "x": 0.8, "y": 0.9, "width": 0.5, "height": 0.5 },
              "hardware": { "mode": "bogus_mode", "evBias": 15.0 }
            }
            """
            let decoded = try decoder.decode(DirectorDecision.self, from: Data(partialJSON.utf8)).clamped()
            try assertEqual(decoded.sceneType, "general")
            try assertEqual(decoded.compositionScore, 100)
            try assertEqual(decoded.hardware.mode, .autoWithBias)
            try assertEqual(decoded.hardware.evBias, 8.0)
            let box = try assertNotNil(decoded.guideBox)
            try assertEqual(box.x, 0.8, accuracy: 1e-6)
            try assertEqual(box.w, 0.2, accuracy: 1e-6)
            try assertEqual(box.y, 0.9, accuracy: 1e-6)
            try assertEqual(box.h, 0.1, accuracy: 1e-6)
        }

        runner.run("Core.BurstSelectionCodec.testDecodeAndValidateBurstSelectionResultProtocolC") {
            let json = """
            {
              "bestIndex": 2,
              "summary": "第 3 张眼神最自然、人物完全合焦，且背景行人最少",
              "rankings": [
                { "index": 2, "score": 92, "note": "主体清晰、表情放松、构图平衡" },
                { "index": 0, "score": 76, "note": "人物略微闭眼" },
                { "index": 1, "score": 71, "note": "手部轻微动态模糊" }
              ]
            }
            """
            let result = try decoder.decode(BurstSelectionResult.self, from: Data(json.utf8))
            try assertEqual(result.bestIndex, 2)
            try assertEqual(result.rankings.count, 3)
            try assertEqual(result.rankings[0].score, 92)

            let dirtyJSON = """
            {
              "bestIndex": 99,
              "summary": "Burst summary",
              "rankings": [
                { "index": 1, "score": 88, "note": "Sharp" },
                { "index": 0, "score": 120, "note": "Top" },
                { "index": 5, "score": 95, "note": "Ghost frame" }
              ]
            }
            """
            let validated = try decoder.decode(BurstSelectionResult.self, from: Data(dirtyJSON.utf8)).validated(shotCount: 3)
            try assertEqual(validated.rankings.count, 2)
            try assertEqual(validated.rankings[0].index, 0)
            try assertEqual(validated.rankings[0].score, 100)
            try assertEqual(validated.bestIndex, 0)
        }

        runner.run("Core.PresetModelsCodec.testPresetModelsAndCapabilitiesRoundTrip") {
            let presets = UserPresetDTO.builtInPresets
            try assertGreaterThanOrEqual(presets.count, 4)

            let project = PhotoProjectDTO(
                phAssetLocalID: "ASSET-LOCAL-ID-1234",
                telemetry: .neutral,
                currentRecipe: presets[1].recipe,
                recipeHistory: [.identity, presets[1].recipe],
                chatHistory: [
                    ChatTurnDTO(role: .user, text: "暗部再亮一点，颗粒减半"),
                    ChatTurnDTO(role: .assistant, text: "已为你微调暗部和颗粒", resultingRecipe: presets[1].recipe)
                ]
            )
            let encoded = try encoder.encode(project)
            let decoded = try decoder.decode(PhotoProjectDTO.self, from: encoded)
            try assertEqual(decoded.phAssetLocalID, "ASSET-LOCAL-ID-1234")
            try assertEqual(decoded.chatHistory.count, 2)
            try assertEqual(decoded.currentRecipe, presets[1].recipe)

            let minimalCapJSON = """
            {
              "deviceClass": "iPhone 18 Pro",
              "availableZoomFactors": [0.5, 1.0, 2.0, 4.0, 8.0],
              "minISO": 25,
              "maxISO": 6400,
              "minShutterSeconds": 0.0000125,
              "maxShutterSeconds": 1.0,
              "supportsVariableAperture": true,
              "supportedApertureStops": [1.48, 1.8, 2.8, 4.0],
              "fixedAperture": 1.48,
              "supportsProRAW": true
            }
            """
            let cap = try decoder.decode(CameraCapabilityProfile.self, from: Data(minimalCapJSON.utf8))
            try assertTrue(cap.supportsVariableAperture)
            try assertEqual(cap.supportedApertureStops, [1.48, 1.8, 2.8, 4.0])
            try assertEqual(cap.minExposureTargetBias, -8.0)
            try assertEqual(cap.maxWhiteBalanceGain, 4.0)
        }

        runner.run("Core.SpatialGuidanceCodec.testDecodingClampingAndLegacyFallback") {
            let v2JSON = """
            {
              "sceneType": "portrait",
              "compositionScore": 64,
              "hardware": { "mode": "autoWithBias", "evBias": -0.3 },
              "guidance": {
                "direction": "left",
                "amount": "medium",
                "currentSubjectPoint": { "x": 0.62, "y": 0.48 },
                "targetPoint": { "x": 0.50, "y": 0.45 },
                "pitchDeltaDegrees": 3.5,
                "rollDeltaDegrees": -1.2,
                "yawDeltaDegrees": -6.0,
                "shortLabel": "往左移",
                "isAligned": false
              }
            }
            """
            let decision = try decoder.decode(DirectorDecision.self, from: Data(v2JSON.utf8))
            let guidance = try assertNotNil(decision.guidance)
            try assertEqual(guidance.direction, .left)
            try assertEqual(guidance.amount, .medium)
            try assertEqual(guidance.currentSubjectPoint, NormalizedPoint(x: 0.62, y: 0.48))
            try assertEqual(guidance.targetPoint, NormalizedPoint(x: 0.50, y: 0.45))
            try assertEqual(guidance.pitchDeltaDegrees, 3.5, accuracy: 1e-6)
            try assertEqual(guidance.rollDeltaDegrees, -1.2, accuracy: 1e-6)
            try assertEqual(guidance.yawDeltaDegrees, -6.0, accuracy: 1e-6)
            try assertEqual(guidance.shortLabel, "往左移")
            try assertFalse(guidance.isAligned)
            try assertEqual(decision.tip, "往左移")

            let extremeGuidance = SpatialGuidance(
                direction: .tiltUp,
                amount: .large,
                currentSubjectPoint: NormalizedPoint(x: -0.5, y: 1.8),
                targetPoint: NormalizedPoint(x: 2.0, y: -1.0),
                pitchDeltaDegrees: 75.0,
                rollDeltaDegrees: -90.0,
                yawDeltaDegrees: .nan,
                shortLabel: "   ",
                isAligned: false
            ).clamped()
            try assertEqual(extremeGuidance.currentSubjectPoint, NormalizedPoint(x: 0.0, y: 1.0))
            try assertEqual(extremeGuidance.targetPoint, NormalizedPoint(x: 1.0, y: 0.0))
            try assertEqual(extremeGuidance.pitchDeltaDegrees, 30.0, accuracy: 1e-6)
            try assertEqual(extremeGuidance.rollDeltaDegrees, -30.0, accuracy: 1e-6)
            try assertEqual(extremeGuidance.yawDeltaDegrees, 0.0, accuracy: 1e-6)
            try assertEqual(extremeGuidance.shortLabel, "抬高镜头")

            for dir in MoveDirection.allCases {
                try assertFalse(dir.defaultShortLabel.isEmpty)
                try assertLessThanOrEqual(dir.defaultShortLabel.count, 6)
            }
            try assertEqual(MoveDirection.zoomIn.defaultShortLabel, "切2倍更干净")
            try assertEqual(MoveDirection.zoomOut.defaultShortLabel, "换广角")
            try assertEqual(MoveDirection.zoomIn.formattedShortLabel(recommendedZoomFactor: 4.0), "切4倍更干净")
            try assertEqual(MoveDirection.zoomIn.formattedShortLabel(recommendedZoomFactor: 2.0), "切2倍更干净")
            try assertEqual(MoveDirection.zoomIn.formattedShortLabel(recommendedZoomFactor: nil), "切2倍更干净")
            try assertEqual(MoveDirection.zoomOut.formattedShortLabel(recommendedZoomFactor: 0.5), "切0.5倍广角")
            try assertEqual(MoveDirection.zoomOut.formattedShortLabel(recommendedZoomFactor: 1.0), "切1倍")
            try assertEqual(MoveDirection.zoomOut.formattedShortLabel(recommendedZoomFactor: nil), "换广角")
            try assertEqual(MoveDirection.left.formattedShortLabel(recommendedZoomFactor: 2.0), "往左移")

            let legacyAligned = try decoder.decode(
                DirectorDecision.self,
                from: Data(#"{"sceneType":"street","compositionScore":88,"tip":"不错"}"#.utf8)
            )
            try assertEqual(legacyAligned.guidance, .aligned)
            try assertEqual(legacyAligned.guidance?.isAligned, true)
            try assertEqual(legacyAligned.guidance?.shortLabel, "完美")

            let legacyBelow88 = try decoder.decode(
                DirectorDecision.self,
                from: Data(#"{"sceneType":"street","compositionScore":87,"tip":"不错"}"#.utf8)
            )
            try assertNil(legacyBelow88.guidance)

            let legacyWithDefects = try decoder.decode(
                DirectorDecision.self,
                from: Data(#"{"sceneType":"street","compositionScore":95,"defects":["左侧有窗框遮挡"],"reasonShort":"避开左侧窗框"}"#.utf8)
            )
            try assertEqual(legacyWithDefects.defects, ["左侧有窗框遮挡"])
            try assertEqual(legacyWithDefects.reasonShort, "避开左侧窗框")
            try assertNil(legacyWithDefects.guidance)

            let zoomJSON = """
            {
              "defects": ["边缘有窗框杂物"],
              "reasonShort": "切2倍画面更干净",
              "compositionScore": 62,
              "guidance": {
                "direction": "zoomIn",
                "amount": "medium",
                "recommendedZoomFactor": 2.0,
                "shortLabel": "切2倍更干净",
                "isAligned": false
              }
            }
            """
            let zoomDecision = try decoder.decode(DirectorDecision.self, from: Data(zoomJSON.utf8)).clamped()
            try assertEqual(zoomDecision.defects, ["边缘有窗框杂物"])
            try assertEqual(zoomDecision.reasonShort, "切2倍画面更干净")
            try assertEqual(zoomDecision.guidance?.direction, .zoomIn)
            try assertEqual(zoomDecision.guidance?.recommendedZoomFactor, 2.0)

            let clampedZoom = SpatialGuidance(direction: .zoomIn, recommendedZoomFactor: 50.0).clamped()
            try assertEqual(clampedZoom.recommendedZoomFactor, 10.0)
        }

        runner.run("Core.ColorRecipe.testInterpolatedAndIgnoringGeometry") {
            let styled = ColorRecipe(
                styleName: "复古胶片",
                explanation: "测试配方",
                global: GlobalAdjustments(
                    exposure: -0.4,
                    contrast: 1.20,
                    highlights: -0.50,
                    shadows: 0.40,
                    blacks: -0.10,
                    whites: 0.10,
                    temperatureDelta: 400,
                    tintDelta: 10,
                    vibrance: 0.20,
                    saturation: -0.20
                ),
                splitTone: SplitToneAdjustments(
                    shadowHue: 208,
                    shadowSaturation: 0.20,
                    highlightHue: 40,
                    highlightSaturation: 0.10,
                    balance: 0.20
                ),
                film: FilmAdjustments(
                    grainAmount: 0.20,
                    grainSize: 1.40,
                    halationAmount: 0.30,
                    vignetteIntensity: 0.40,
                    lutID: "cinestill_800t",
                    lutIntensity: 0.90
                ),
                local: LocalAdjustments(
                    subjectExposure: 0.40,
                    subjectWarmth: 200,
                    backgroundExposure: -0.40,
                    backgroundBlurRadius: 10.0,
                    skyExposure: -0.50,
                    skySaturation: 0.30
                ),
                geometry: GeometryAdjustments(
                    straightenDegrees: -2.0,
                    aspectRatio: .ratio16x9,
                    cropCenterOffset: NormalizedPoint(x: 0.05, y: -0.05),
                    cropScale: 0.90
                )
            )

            try assertEqual(styled.interpolated(strength: 0.0), .identity)
            try assertEqual(styled.interpolated(strength: -0.5), .identity)
            try assertEqual(styled.interpolated(strength: .nan), .identity)
            try assertEqual(styled.interpolated(strength: 1.0), styled)
            try assertEqual(styled.interpolated(strength: 2.5), styled)

            let half = styled.interpolated(strength: 0.5)
            try assertEqual(half.styleName, "复古胶片")
            try assertEqual(half.global.exposure, -0.2, accuracy: 1e-9)
            try assertEqual(half.global.contrast, 1.10, accuracy: 1e-9)
            try assertEqual(half.global.temperatureDelta, 200, accuracy: 1e-9)
            try assertEqual(half.global.saturation, -0.10, accuracy: 1e-9)
            try assertEqual(half.splitTone.shadowHue, 208, accuracy: 1e-9)
            try assertEqual(half.splitTone.shadowSaturation, 0.10, accuracy: 1e-9)
            try assertEqual(half.splitTone.highlightHue, 40, accuracy: 1e-9)
            try assertEqual(half.splitTone.highlightSaturation, 0.05, accuracy: 1e-9)
            try assertEqual(half.splitTone.balance, 0.10, accuracy: 1e-9)
            try assertEqual(half.film.grainAmount, 0.10, accuracy: 1e-9)
            try assertEqual(half.film.grainSize, 1.20, accuracy: 1e-9)
            try assertEqual(half.film.halationAmount, 0.15, accuracy: 1e-9)
            try assertEqual(half.film.vignetteIntensity, 0.20, accuracy: 1e-9)
            try assertEqual(half.film.lutID, "cinestill_800t")
            try assertEqual(half.film.lutIntensity, 0.45, accuracy: 1e-9)
            try assertEqual(half.local.subjectExposure, 0.20, accuracy: 1e-9)
            try assertEqual(half.local.backgroundBlurRadius, 5.0, accuracy: 1e-9)
            try assertEqual(half.geometry, styled.geometry)

            let zeroLUTRecipe = ColorRecipe(film: FilmAdjustments(lutID: "fuji_classic_chrome", lutIntensity: 0.0))
            try assertTrue(zeroLUTRecipe.film.isIdentity)
            try assertTrue(zeroLUTRecipe.isIdentity)
            try assertNil(styled.interpolated(strength: 0.0).film.lutID)

            let noGeo = styled.ignoringGeometry()
            try assertEqual(noGeo.geometry, .identity)
            try assertEqual(noGeo.global, styled.global)
            try assertEqual(noGeo.splitTone, styled.splitTone)
            try assertEqual(noGeo.film, styled.film)
            try assertEqual(noGeo.local, styled.local)
            try assertEqual(noGeo.styleName, styled.styleName)
        }

        runner.run("Core.PresetModels.testBuiltInPresetsOrderingTimestampsAndSafety") {
            let presets = UserPresetDTO.builtInPresets
            try assertEqual(presets.count, 6)
            try assertEqual(
                presets.map(\.name),
                ["原图", "富士经典", "柯达暖调", "理光街头", "港风青橙", "徕卡黑白"]
            )
            try assertEqual(
                presets.map { $0.recipe.film.lutID },
                [nil, "fuji_classic_chrome", "kodak_portra_400", "ricoh_positive", "cinestill_800t", "leica_monochrom"]
            )
            try assertEqual(presets[0].id, UserPresetDTO.originalPresetID)
            try assertEqual(presets[0].recipe, .identity)
            try assertTrue(presets[0].recipe.isIdentity)
            try assertEqual(presets[2].recipe.film.halationAmount, 0.10, accuracy: 1e-6)
            try assertEqual(presets[4].recipe.film.halationAmount, 0.24, accuracy: 1e-6)
            try assertEqual(presets[5].recipe.film.lutIntensity, 1.0, accuracy: 1e-6)
            for lutPreset in presets.dropFirst() {
                try assertEqual(lutPreset.recipe.global.contrast, 1.0, accuracy: 1e-6)
                try assertEqual(lutPreset.recipe.global.blacks, 0.0, accuracy: 1e-6)
                try assertEqual(lutPreset.recipe.global.whites, 0.0, accuracy: 1e-6)
                try assertTrue((-0.06...0.0).contains(lutPreset.recipe.global.highlights))
                try assertLessThanOrEqual(lutPreset.recipe.film.vignetteIntensity, 0.14)
                try assertTrue((0.08...0.16).contains(lutPreset.recipe.film.grainAmount))
            }
            try assertEqual(Set(presets.map(\.id)).count, 6)
            for i in 1..<presets.count {
                try assertLessThan(presets[i - 1].createdAt, presets[i].createdAt)
            }
            let sortedByDate = presets.sorted { $0.createdAt < $1.createdAt }
            try assertEqual(sortedByDate.map(\.id), presets.map(\.id))

            for preset in presets {
                try assertTrue(preset.isPinnedToViewfinder)
                try assertEqual(preset.recipe.geometry, .identity)
                try assertEqual(preset.recipe, preset.recipe.clamped())
            }
        }

        runner.run("Core.SubjectModels.testCandidatesSelectionAndAmbiguousCodec") {
            let ambiguousJSON = """
            {
              "sceneType": "cluttered_street",
              "subjectStatus": "ambiguous",
              "detectedSubjectName": null,
              "detectedSubjectBox": null,
              "subjectCandidates": [
                { "id": "bridge", "name": "蓝色天桥", "box": { "x": 0.1, "y": 0.2, "w": 0.7, "h": 0.25 }, "hint": "横跨画面更大气" },
                { "name": "红色巴士", "box": { "x": 0.6, "y": 0.55, "w": 0.6, "h": 0.5 }, "hint": "切2倍更有港味" },
                { "id": "empty_skip", "name": "   ", "box": { "x": 0.0, "y": 0.0, "w": 0.1, "h": 0.1 }, "hint": "ignored" },
                { "id": "sign", "name": "街角招牌", "box": { "x": 0.05, "y": 0.1, "w": 0.2, "h": 0.3 }, "hint": "拍局部细节" },
                { "id": "fourth", "name": "第四个候选", "box": { "x": 0.4, "y": 0.4, "w": 0.2, "h": 0.2 }, "hint": "应被截断" }
              ],
              "defects": [],
              "compositionScore": 92,
              "reasonShort": "请点选你想拍的主角"
            }
            """
            let decision = try decoder.decode(DirectorDecision.self, from: Data(ambiguousJSON.utf8)).clamped()
            try assertEqual(decision.subjectStatus, .ambiguous)
            try assertNil(decision.detectedSubjectName)
            try assertNil(decision.detectedSubjectBox)
            try assertNil(decision.guidance)
            try assertEqual(decision.subjectCandidates.count, 3)
            try assertEqual(decision.subjectCandidates.map(\.name), ["蓝色天桥", "红色巴士", "街角招牌"])
            try assertFalse(decision.subjectCandidates[1].id.isEmpty)
            try assertEqual(decision.subjectCandidates[1].box.w, 0.4, accuracy: 1e-6)
            try assertEqual(decision.subjectCandidates[1].box.h, 0.45, accuracy: 1e-6)

            let clearJSON = """
            {
              "sceneType": "cafe",
              "subjectStatus": "clear",
              "detectedSubjectName": "桌角咖啡",
              "detectedSubjectBox": { "x": 0.3, "y": 0.4, "w": 0.25, "h": 0.3 },
              "subjectCandidates": [],
              "compositionScore": 90,
              "defects": [],
              "reasonShort": "杯口干净，正好拍"
            }
            """
            let clearDecision = try decoder.decode(DirectorDecision.self, from: Data(clearJSON.utf8))
            try assertEqual(clearDecision.subjectStatus, .clear)
            try assertEqual(clearDecision.detectedSubjectName, "桌角咖啡")
            try assertEqual(clearDecision.detectedSubjectBox, NormalizedRect(x: 0.3, y: 0.4, w: 0.25, h: 0.3))
            try assertEqual(clearDecision.guidance, .aligned)

            let selection = UserSubjectSelection(
                name: "  蓝色天桥  ",
                normalizedBox: NormalizedRect(x: -0.2, y: 0.8, w: 0.5, h: 0.5),
                normalizedPoint: NormalizedPoint(x: 1.5, y: -0.1),
                mode: .freehandLasso
            ).clamped()
            try assertEqual(selection.name, "蓝色天桥")
            try assertEqual(selection.normalizedBox.x, 0.0, accuracy: 1e-9)
            try assertEqual(selection.normalizedBox.y, 0.8, accuracy: 1e-9)
            try assertEqual(selection.normalizedBox.w, 0.5, accuracy: 1e-9)
            try assertEqual(selection.normalizedBox.h, 0.2, accuracy: 1e-9)
            try assertEqual(selection.normalizedPoint, NormalizedPoint(x: 1.0, y: 0.0))
            try assertEqual(selection.mode, .freehandLasso)

            let encodedSelection = try encoder.encode(selection)
            let decodedSelection = try decoder.decode(UserSubjectSelection.self, from: encodedSelection)
            try assertEqual(decodedSelection, selection)
        }

        runner.run("Core.V30Models.testOpticalIntentResilientDecodingAndLabels") {
            struct Wrapper: Codable {
                var intent: OpticalIntent?
                init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: CodingKeys.self)
                    self.intent = try? c.decodeIfPresent(OpticalIntent.self, forKey: .intent)
                }
                enum CodingKeys: String, CodingKey { case intent }
            }

            try assertEqual(OpticalIntent.bokeh.displayLabel, "奶油虚化")
            try assertEqual(OpticalIntent.starburst.displayLabel, "光学星芒")
            try assertEqual(OpticalIntent.edgeToEdgeSharp.displayLabel, "全景清晰")
            try assertEqual(OpticalIntent.freezeMotion.displayLabel, "凝结瞬间")

            let cases: [(String, OpticalIntent?)] = [
                (#"{"intent":"bokeh"}"#, .bokeh),
                (#"{"intent":"STARBURST"}"#, .starburst),
                (#"{"intent":"edge_to_edge_sharp"}"#, .edgeToEdgeSharp),
                (#"{"intent":"freeze-motion"}"#, .freezeMotion),
                (#"{"intent":"unknown_optical_mode"}"#, nil),
                (#"{"intent":null}"#, nil)
            ]
            for (json, expected) in cases {
                let decoded = try decoder.decode(Wrapper.self, from: Data(json.utf8))
                try assertEqual(decoded.intent, expected)
            }

            let cmd = try decoder.decode(
                HardwareControlCommand.self,
                from: Data(#"{"mode":"autoWithBias","opticalIntent":"edge_to_edge_sharp"}"#.utf8)
            )
            try assertEqual(cmd.opticalIntent, .edgeToEdgeSharp)

            let unknownCmd = try decoder.decode(
                HardwareControlCommand.self,
                from: Data(#"{"mode":"autoWithBias","opticalIntent":"laser_beam"}"#.utf8)
            )
            try assertNil(unknownCmd.opticalIntent)
        }

        runner.run("Core.V30Models.testCinemaLookDirectiveCodecClampingAndToColorRecipe") {
            let json = """
            {
              "lutID": "cinestill_800t",
              "lutIntensity": 1.4,
              "halation": 0.9,
              "grain": 0.8,
              "exposureDelta": -2.5,
              "contrast": 1.9,
              "highlightsDelta": -0.95,
              "shadowsDelta": 0.8,
              "temperatureDelta": 3000,
              "tintDelta": -90,
              "vibrance": 0.9,
              "vignette": 0.8,
              "moodCaption": "这是一个超过十六个字的超长电影感氛围描述文案测试"
            }
            """
            let clamped = try decoder.decode(CinemaLookDirective.self, from: Data(json.utf8)).clamped()
            try assertEqual(clamped.lutID, "cinestill_800t")
            try assertEqual(clamped.lutIntensity, 1.0, accuracy: 1e-6)
            try assertEqual(clamped.halation, 0.65, accuracy: 1e-6)
            try assertEqual(clamped.grain, 0.35, accuracy: 1e-6)
            try assertEqual(clamped.exposureDelta, -1.2, accuracy: 1e-6)
            try assertEqual(clamped.contrast, 1.30, accuracy: 1e-6)
            try assertEqual(clamped.highlightsDelta, -0.65, accuracy: 1e-6)
            try assertEqual(clamped.shadowsDelta, 0.45, accuracy: 1e-6)
            try assertEqual(clamped.temperatureDelta, 1200.0, accuracy: 1e-6)
            try assertEqual(clamped.tintDelta, -35.0, accuracy: 1e-6)
            try assertEqual(clamped.vibrance, 0.35, accuracy: 1e-6)
            try assertEqual(clamped.vignette, 0.45, accuracy: 1e-6)
            try assertEqual(clamped.moodCaption.count, 16)

            let recipe = clamped.toColorRecipe()
            try assertEqual(recipe.styleName, clamped.moodCaption)
            try assertEqual(recipe.film.lutID, "cinestill_800t")
            try assertEqual(recipe.film.lutIntensity, 1.0, accuracy: 1e-6)
            try assertEqual(recipe.film.halationAmount, 0.65, accuracy: 1e-6)
            try assertEqual(recipe.film.grainAmount, 0.35, accuracy: 1e-6)
            try assertEqual(recipe.film.vignetteIntensity, 0.45, accuracy: 1e-6)
            try assertEqual(recipe.global.exposure, -1.2, accuracy: 1e-6)
            try assertEqual(recipe.global.contrast, 1.30, accuracy: 1e-6)

            let noLUT = CinemaLookDirective(lutID: "  ", lutIntensity: 0.7, moodCaption: "素净日光").toColorRecipe()
            try assertNil(noLUT.film.lutID)
            try assertEqual(noLUT.styleName, "素净日光")
        }

        runner.run("Core.V30Models.testHiddenFrameSuggestionZoomSnapAndRejection") {
            let zooms = [0.5, 1.0, 2.0, 4.0, 8.0]
            let validJSON = """
            {
              "box": { "x": 0.20, "y": 0.30, "w": 0.55, "h": 0.25 },
              "recommendedZoom": 3.2,
              "recommendedAspect": "2.39:1",
              "tag": "四倍超长电影画幅标签超限",
              "reasonShort": "夕阳斜照在窗框上形成超长电影构图说明"
            }
            """
            let decoded = try decoder.decode(HiddenFrameSuggestion.self, from: Data(validJSON.utf8))
            let snapped = try assertNotNil(decoded.clamped(availableZoomFactors: zooms))
            try assertEqual(snapped.recommendedZoom, 4.0, accuracy: 1e-6)
            try assertEqual(snapped.recommendedAspect, .ratio239x100)
            try assertEqual(snapped.tag.count, 12)
            try assertEqual(snapped.reasonShort.count, 14)

            let wideCinema = HiddenFrameSuggestion(
                box: NormalizedRect(x: 0.02, y: 0.30, w: 0.95, h: 0.40),
                recommendedZoom: 1.0,
                recommendedAspect: .ratio239x100,
                tag: "2.39电影宽银幕",
                reasonShort: "裁掉杂乱天与地"
            )
            _ = try assertNotNil(wideCinema.clamped(availableZoomFactors: zooms))

            let tinyBox = HiddenFrameSuggestion(box: NormalizedRect(x: 0.4, y: 0.4, w: 0.12, h: 0.30), recommendedZoom: 4.0)
            try assertNil(tinyBox.clamped(availableZoomFactors: zooms))

            let flatBox = HiddenFrameSuggestion(box: NormalizedRect(x: 0.2, y: 0.4, w: 0.50, h: 0.10), recommendedZoom: 2.0)
            try assertNil(flatBox.clamped(availableZoomFactors: zooms))

            let fullBox = HiddenFrameSuggestion(box: NormalizedRect(x: 0.02, y: 0.02, w: 0.95, h: 0.95), recommendedZoom: 1.0)
            try assertNil(fullBox.clamped(availableZoomFactors: zooms))
            try assertNil(decoded.clamped(availableZoomFactors: []))

            let v3DecisionJSON = """
            {
              "sceneType": "night_street",
              "compositionScore": 84,
              "hardware": { "mode": "autoWithBias", "opticalIntent": "starburst" },
              "cinemaLook": { "lutID": "cinestill_800t", "lutIntensity": 0.85, "halation": 0.32, "moodCaption": "雨夜青橙 · 压光留霓虹" },
              "hiddenFrame": { "box": { "x": 0.3, "y": 0.25, "w": 0.4, "h": 0.35 }, "recommendedZoom": 2.0, "recommendedAspect": "16:9", "tag": "2× 霓虹切片", "reasonShort": "避开地面积水杂光" }
            }
            """
            let v3Decision = try decoder.decode(DirectorDecision.self, from: Data(v3DecisionJSON.utf8)).clamped()
            try assertEqual(v3Decision.hardware.opticalIntent, .starburst)
            try assertEqual(v3Decision.cinemaLook?.lutID, "cinestill_800t")
            try assertEqual(v3Decision.cinemaLook?.moodCaption, "雨夜青橙 · 压光留霓虹")
            try assertEqual(v3Decision.hiddenFrame?.recommendedAspect, .ratio16x9)
            try assertEqual(v3Decision.hiddenFrame?.recommendedZoom, 2.0)
        }

        runner.run("Core.V30Models.testMasterContactSheetFilmDNAAndPresetDNARoundTrip") {
            let sheetJSON = """
            {
              "curatorNote": "三版分别呈现日光纪实、电影宽银幕与银盐黑白",
              "variants": [
                {
                  "id": "v1",
                  "title": "境一 · 午后胶片",
                  "subtitle": "柔和暖光留白",
                  "aspectBadge": "",
                  "recipe": {
                    "styleName": "午后胶片",
                    "film": { "lutID": "kodak_portra_400", "lutIntensity": 0.9 },
                    "geometry": { "aspectRatio": "3:2" }
                  }
                },
                {
                  "title": "",
                  "subtitle": "雨夜霓虹",
                  "aspectBadge": "2.39:1",
                  "recipe": {
                    "styleName": "夜色青橙",
                    "global": { "exposure": 99.0 },
                    "geometry": { "aspectRatio": "2.39:1" }
                  }
                }
              ]
            }
            """
            let sheet = try decoder.decode(MasterContactSheetResult.self, from: Data(sheetJSON.utf8)).clamped()
            try assertEqual(sheet.variants.count, 2)
            try assertEqual(sheet.variants[0].id, "v1")
            try assertEqual(sheet.variants[0].aspectBadge, "3:2")
            try assertEqual(sheet.variants[1].title, "夜色青橙")
            try assertEqual(sheet.variants[1].recipe.global.exposure, 3.0, accuracy: 1e-6)
            try assertFalse(sheet.variants[1].id.isEmpty)

            let dnaJSON = """
            {
              "id": "conv800",
              "name": "深宵便利店800T超过十四个字会被截断",
              "usageNote": "适合夜晚霓虹街景与雨后反光路面超过二十四个字截断测试",
              "swatches": [{ "r": 1.5, "g": -0.2, "b": 0.4 }],
              "redBand": { "hueShiftDegrees": 80, "saturationDelta": 2.0, "luminanceDelta": -1.0 },
              "skinProtection": 1.8,
              "contrast": 2.5,
              "pivot": 0.1,
              "toeLift": 0.5,
              "shoulderRoll": 0.9,
              "isMonochrome": true,
              "monochromeWeights": { "r": 0.6, "g": 0.6, "b": 0.0 },
              "shadowTintHue": 420,
              "shadowTintSat": 0.9,
              "highlightTintHue": -30,
              "highlightTintSat": 0.8,
              "halation": 0.95,
              "grain": 0.7,
              "vignette": 0.9,
              "preferredEVBias": -2.5,
              "preferredOpticalIntent": "starburst"
            }
            """
            let dna = try decoder.decode(FilmDNARecipe.self, from: Data(dnaJSON.utf8)).clamped()
            try assertEqual(dna.id, "conv800")
            try assertEqual(dna.lutID, "dna_conv800")
            try assertEqual(dna.name.count, 14)
            try assertEqual(dna.usageNote.count, 24)
            try assertEqual(dna.swatches.count, 3)
            try assertEqual(dna.swatches[0], FilmDNASwatch(r: 1.0, g: 0.0, b: 0.4))
            try assertEqual(dna.redBand.hueShiftDegrees, 35.0, accuracy: 1e-6)
            try assertEqual(dna.redBand.saturationDelta, 0.65, accuracy: 1e-6)
            try assertEqual(dna.redBand.luminanceDelta, -0.35, accuracy: 1e-6)
            try assertEqual(dna.skinProtection, 1.0, accuracy: 1e-6)
            try assertEqual(dna.contrast, 1.45, accuracy: 1e-6)
            try assertEqual(dna.pivot, 0.25, accuracy: 1e-6)
            try assertEqual(dna.toeLift, 0.10, accuracy: 1e-6)
            try assertEqual(dna.shoulderRoll, 0.35, accuracy: 1e-6)
            try assertTrue(dna.isMonochrome)
            let weightSum = dna.monochromeWeights.r + dna.monochromeWeights.g + dna.monochromeWeights.b
            try assertEqual(weightSum, 1.0, accuracy: 1e-6)
            try assertEqual(dna.monochromeWeights.r, 0.5, accuracy: 1e-6)
            try assertEqual(dna.monochromeWeights.g, 0.5, accuracy: 1e-6)
            try assertEqual(dna.shadowTintHue, 360.0, accuracy: 1e-6)
            try assertEqual(dna.shadowTintSat, 0.45, accuracy: 1e-6)
            try assertEqual(dna.highlightTintHue, 0.0, accuracy: 1e-6)
            try assertEqual(dna.highlightTintSat, 0.45, accuracy: 1e-6)
            try assertEqual(dna.halation, 0.60, accuracy: 1e-6)
            try assertEqual(dna.grain, 0.35, accuracy: 1e-6)
            try assertEqual(dna.vignette, 0.40, accuracy: 1e-6)
            try assertEqual(dna.preferredEVBias, -1.2, accuracy: 1e-6)
            try assertEqual(dna.preferredOpticalIntent, .starburst)
            try assertEqual(FilmDNASwatch(r: 0, g: 0, b: 0).normalizedWeights(), .defaultMonochromeWeights)

            let monoRecipe = dna.toColorRecipe()
            try assertEqual(monoRecipe.film.lutID, "dna_conv800")
            try assertEqual(monoRecipe.film.lutIntensity, 1.0, accuracy: 1e-6)
            try assertEqual(monoRecipe.film.halationAmount, 0.0, accuracy: 1e-6)
            try assertEqual(monoRecipe.film.grainAmount, 0.35, accuracy: 1e-6)
            try assertEqual(monoRecipe.film.vignetteIntensity, 0.40, accuracy: 1e-6)
            try assertEqual(monoRecipe.global, .identity)

            var colorDNA = dna
            colorDNA.isMonochrome = false
            let colorRecipe = colorDNA.toColorRecipe()
            try assertEqual(colorRecipe.film.lutID, "dna_conv800")
            try assertEqual(colorRecipe.film.lutIntensity, 0.92, accuracy: 1e-6)
            try assertEqual(colorRecipe.film.halationAmount, 0.60, accuracy: 1e-6)
            try assertEqual(colorRecipe.film.grainAmount, 0.35, accuracy: 1e-6)
            try assertEqual(colorRecipe.film.vignetteIntensity, 0.40, accuracy: 1e-6)
            try assertEqual(colorRecipe.global, .identity)

            let dnaPreset = UserPresetDTO(name: dna.name, recipe: monoRecipe, isPinnedToViewfinder: true, filmDNA: dna)
            let encodedPreset = try encoder.encode(dnaPreset)
            let decodedPreset = try decoder.decode(UserPresetDTO.self, from: encodedPreset)
            try assertEqual(decodedPreset.filmDNA, dna)
            try assertEqual(decodedPreset.recipe.film.lutID, "dna_conv800")
        }

        runner.run("Core.ColorRecipe.testInterpolatedToOtherSmoothLUTTransitions") {
            let recipeA = ColorRecipe(
                styleName: "日落暖金",
                global: GlobalAdjustments(exposure: 0.4, contrast: 1.20, temperatureDelta: 400),
                splitTone: SplitToneAdjustments(shadowHue: 350, shadowSaturation: 0.20, highlightHue: 30, highlightSaturation: 0.10, balance: -0.2),
                film: FilmAdjustments(grainAmount: 0.20, grainSize: 1.20, halationAmount: 0.40, vignetteIntensity: 0.30, lutID: "kodak_portra_400", lutIntensity: 0.80)
            )
            let recipeB = ColorRecipe(
                styleName: "夜色青橙",
                global: GlobalAdjustments(exposure: -0.4, contrast: 1.00, temperatureDelta: -400),
                splitTone: SplitToneAdjustments(shadowHue: 10, shadowSaturation: 0.40, highlightHue: 210, highlightSaturation: 0.20, balance: 0.4),
                film: FilmAdjustments(grainAmount: 0.10, grainSize: 1.00, halationAmount: 0.10, vignetteIntensity: 0.10, lutID: "cinestill_800t", lutIntensity: 1.00)
            )

            let n0 = ColorRecipe.identity.interpolated(to: recipeA, t: 0.0)
            let n25 = ColorRecipe.identity.interpolated(to: recipeA, t: 0.25)
            let n50 = ColorRecipe.identity.interpolated(to: recipeA, t: 0.50)
            let n75 = ColorRecipe.identity.interpolated(to: recipeA, t: 0.75)
            let n100 = ColorRecipe.identity.interpolated(to: recipeA, t: 1.0)
            try assertEqual(n0, .identity)
            try assertEqual(n25.film.lutID, "kodak_portra_400")
            try assertEqual(n25.film.lutIntensity, 0.20, accuracy: 1e-6)
            try assertEqual(n50.film.lutID, "kodak_portra_400")
            try assertEqual(n50.film.lutIntensity, 0.40, accuracy: 1e-6)
            try assertEqual(n75.film.lutID, "kodak_portra_400")
            try assertEqual(n75.film.lutIntensity, 0.60, accuracy: 1e-6)
            try assertEqual(n100, recipeA)
            try assertEqual(n50.global.exposure, 0.20, accuracy: 1e-6)
            try assertEqual(n50.global.contrast, 1.10, accuracy: 1e-6)
            try assertEqual(n50.splitTone.shadowHue, 350.0, accuracy: 1e-6)

            let back25 = recipeA.interpolated(to: .identity, t: 0.25)
            let back75 = recipeA.interpolated(to: .identity, t: 0.75)
            try assertEqual(back25.film.lutID, "kodak_portra_400")
            try assertEqual(back25.film.lutIntensity, 0.60, accuracy: 1e-6)
            try assertEqual(back75.film.lutID, "kodak_portra_400")
            try assertEqual(back75.film.lutIntensity, 0.20, accuracy: 1e-6)

            let ab25 = recipeA.interpolated(to: recipeB, t: 0.25)
            let ab50 = recipeA.interpolated(to: recipeB, t: 0.50)
            let ab75 = recipeA.interpolated(to: recipeB, t: 0.75)
            try assertEqual(ab25.film.lutID, "kodak_portra_400")
            try assertEqual(ab25.film.lutIntensity, 0.40, accuracy: 1e-6)
            try assertEqual(ab50.film.lutID, "cinestill_800t")
            try assertEqual(ab50.film.lutIntensity, 0.0, accuracy: 1e-6)
            try assertEqual(ab75.film.lutID, "cinestill_800t")
            try assertEqual(ab75.film.lutIntensity, 0.50, accuracy: 1e-6)
            try assertEqual(ab50.splitTone.shadowHue, 0.0, accuracy: 1e-6)
            try assertEqual(ab50.global.exposure, 0.0, accuracy: 1e-6)
            try assertEqual(ab50.global.temperatureDelta, 0.0, accuracy: 1e-6)

            var recipeAStrong = recipeA
            recipeAStrong.film.lutIntensity = 1.0
            let sameMid = recipeA.interpolated(to: recipeAStrong, t: 0.5)
            try assertEqual(sameMid.film.lutID, "kodak_portra_400")
            try assertEqual(sameMid.film.lutIntensity, 0.90, accuracy: 1e-6)
        }
    }

    // MARK: - MotionMath & GuidanceStateMachine Tests (4)

    private static func runMotionMathTests(_ runner: inout TestRunner) {
        runner.run("Core.MotionMath.testUprightPortraitPanPitchRollAndZeroGimbalLock") {
            let upright = RotationMatrix3x3.rotationX(degrees: 90.0)
            let uprightGravity = GravityVector3(x: -upright.m31, y: -upright.m32, z: -upright.m33)
            let o0 = MotionMath.extractPortraitOrientation(rotationMatrix: upright, gravity: uprightGravity)
            try assertEqual(o0.pitchDegrees, 0.0, accuracy: 1e-6)
            try assertEqual(o0.headingDegrees, 0.0, accuracy: 1e-6)
            try assertEqual(o0.rollDegrees, 0.0, accuracy: 1e-6)
            try assertTrue(o0.isUprightForHorizon)
            try assertTrue(o0.isHeadingReliable)

            let panRight = RotationMatrix3x3.rotationZ(degrees: -15.0) * upright
            let gRight = GravityVector3(x: -panRight.m31, y: -panRight.m32, z: -panRight.m33)
            let oRight = MotionMath.extractPortraitOrientation(rotationMatrix: panRight, gravity: gRight)
            try assertEqual(oRight.headingDegrees, 15.0, accuracy: 1e-6)
            try assertEqual(oRight.pitchDegrees, 0.0, accuracy: 1e-6)

            let oRightT = MotionMath.extractPortraitOrientation(rotationMatrix: panRight.transposed, gravity: gRight)
            try assertEqual(oRightT.headingDegrees, 15.0, accuracy: 1e-6)
            try assertEqual(oRightT.pitchDegrees, 0.0, accuracy: 1e-6)

            let panLeft = RotationMatrix3x3.rotationZ(degrees: 15.0) * upright
            let gLeft = GravityVector3(x: -panLeft.m31, y: -panLeft.m32, z: -panLeft.m33)
            let oLeft = MotionMath.extractPortraitOrientation(rotationMatrix: panLeft, gravity: gLeft)
            try assertEqual(oLeft.headingDegrees, -15.0, accuracy: 1e-6)

            let tiltUp = RotationMatrix3x3.rotationX(degrees: 102.0)
            let gUp = GravityVector3(x: -tiltUp.m31, y: -tiltUp.m32, z: -tiltUp.m33)
            let oUp = MotionMath.extractPortraitOrientation(rotationMatrix: tiltUp, gravity: gUp)
            try assertEqual(oUp.pitchDegrees, 12.0, accuracy: 1e-6)

            let tiltDown = RotationMatrix3x3.rotationX(degrees: 78.0)
            let gDown = GravityVector3(x: -tiltDown.m31, y: -tiltDown.m32, z: -tiltDown.m33)
            let oDown = MotionMath.extractPortraitOrientation(rotationMatrix: tiltDown, gravity: gDown)
            try assertEqual(oDown.pitchDegrees, -12.0, accuracy: 1e-6)

            let rollCW = upright * RotationMatrix3x3.rotationZ(degrees: -10.0)
            let gCW = GravityVector3(x: -rollCW.m31, y: -rollCW.m32, z: -rollCW.m33)
            let oCW = MotionMath.extractPortraitOrientation(rotationMatrix: rollCW, gravity: gCW)
            try assertEqual(oCW.rollDegrees, 10.0, accuracy: 1e-6)
            try assertEqual(oCW.headingDegrees, 0.0, accuracy: 0.1)

            let rollCCW = upright * RotationMatrix3x3.rotationZ(degrees: 10.0)
            let gCCW = GravityVector3(x: -rollCCW.m31, y: -rollCCW.m32, z: -rollCCW.m33)
            let oCCW = MotionMath.extractPortraitOrientation(rotationMatrix: rollCCW, gravity: gCCW)
            try assertEqual(oCCW.rollDegrees, -10.0, accuracy: 1e-6)

            let targetPan = 22.0
            for pitchOffset in [-0.5, 0.0, 0.5] {
                for rollJitter in [-1.0, 1.0] {
                    let m = RotationMatrix3x3.rotationZ(degrees: -targetPan)
                        * RotationMatrix3x3.rotationX(degrees: 90.0 + pitchOffset)
                        * RotationMatrix3x3.rotationZ(degrees: -rollJitter)
                    let g = GravityVector3(x: -m.m31, y: -m.m32, z: -m.m33)
                    let o = MotionMath.extractPortraitOrientation(rotationMatrix: m, gravity: g)
                    try assertEqual(o.headingDegrees, targetPan, accuracy: 0.1)
                    try assertEqual(o.pitchDegrees, pitchOffset, accuracy: 0.1)
                    try assertEqual(o.rollDegrees, rollJitter, accuracy: 0.1)
                }
            }

            let flat = MotionMath.extractPortraitOrientation(
                rotationMatrix: .identity,
                gravity: GravityVector3(x: 0, y: 0, z: -1)
            )
            try assertFalse(flat.isHeadingReliable)
            try assertFalse(flat.isUprightForHorizon)
            try assertEqual(MotionMath.shortestAngleDeltaDegrees(from: 170.0, to: -170.0), 20.0, accuracy: 1e-6)
            try assertEqual(MotionMath.shortestAngleDeltaDegrees(from: -170.0, to: 170.0), -20.0, accuracy: 1e-6)
        }

        runner.run("Core.GuidanceStateMachine.testHumanToleranceInstantLockInAndHoldBand") {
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
            try assertTrue(s0.hasActiveGuidance)
            try assertFalse(s0.isAligned)
            try assertEqual(s0.liveDirection, .right)
            try assertEqual(s0.visualStyle, .reticle)

            let nearTarget = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 3.5, headingDegrees: 7.0)
            let s1 = machine.update(orientation: nearTarget, now: 10.20)
            try assertFalse(s1.isAligned)

            let s2 = machine.update(orientation: nearTarget, now: 10.33)
            try assertTrue(s2.isAligned)
            try assertTrue(s2.justLockedIn)
            try assertEqual(s2.liveDirection, .holdStill)
            try assertEqual(s2.liveShortLabel, "完美")
            try assertEqual(s2.visualStyle, .aligned)

            let slightDrift = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 2.0, headingDegrees: 4.8)
            let s3 = machine.update(orientation: slightDrift, now: 10.50)
            try assertTrue(s3.isAligned)
            try assertFalse(s3.justLockedIn)

            let movedAway = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 1.0)
            _ = machine.update(orientation: movedAway, now: 10.60)
            let s4 = machine.update(orientation: movedAway, now: 11.85)
            try assertFalse(s4.isAligned)
            try assertTrue(s4.shouldAutoDismiss)
            try assertFalse(machine.hasActiveGuidance)

            let sBack = machine.update(orientation: nearTarget, now: 12.50)
            try assertFalse(sBack.isAligned)
            try assertFalse(sBack.justLockedIn)
        }

        runner.run("Core.GuidanceStateMachine.testDirectionHoldHysteresisAndAxisMargin") {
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

            let jitter = PortraitCameraOrientation(pitchDegrees: -12.0, rollDegrees: 3.5, headingDegrees: 2.0)
            let sJitter = machine.update(orientation: jitter, now: 0.20)
            try assertEqual(sJitter.liveDirection, .right)
            try assertEqual(sJitter.liveShortLabel, "往右移")

            let closeAxis = PortraitCameraOrientation(pitchDegrees: -9.5, rollDegrees: 3.0, headingDegrees: 2.0)
            let sClose = machine.update(orientation: closeAxis, now: 0.65)
            try assertEqual(sClose.liveDirection, .right)

            let dominantPitch = PortraitCameraOrientation(pitchDegrees: -11.0, rollDegrees: 3.0, headingDegrees: 2.0)
            let sSwitch = machine.update(orientation: dominantPitch, now: 0.70)
            try assertEqual(sSwitch.liveDirection, .tiltUp)
            try assertEqual(sSwitch.liveShortLabel, "抬高镜头")
            try assertEqual(sSwitch.visualStyle, .reticle)
        }

        runner.run("Core.GuidanceStateMachine.testExplicitRollLevelOnlyAndAutoExpire") {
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
            try assertEqual(s0.liveDirection, .levelRight)
            try assertEqual(s0.visualStyle, .levelOnly)
            try assertFalse(s0.shouldAutoDismiss)

            let sBefore = machine.update(orientation: anchor, now: 114.9)
            try assertFalse(sBefore.shouldAutoDismiss)

            let sExpire = machine.update(orientation: anchor, now: 115.0)
            try assertTrue(sExpire.shouldAutoDismiss)
            try assertEqual(sExpire.visualStyle, .none)

            let distGuidance = SpatialGuidance(direction: .closer, amount: .small, shortLabel: "凑近点", isAligned: false)
            let d0 = machine.setTarget(distGuidance, anchor: anchor, now: 200.0)
            try assertEqual(d0.visualStyle, .distance)
            try assertEqual(d0.liveDirection, .closer)
            let dExpire = machine.update(orientation: anchor, now: 215.1)
            try assertTrue(dExpire.shouldAutoDismiss)
        }

        runner.run("Core.GuidanceStateMachine.testVerifyOnAlignAndZoomStyles") {
            var machine = GuidanceStateMachine()
            let anchor = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 0)

            let zoomIn = SpatialGuidance(direction: .zoomIn, amount: .medium, shortLabel: "切2倍更干净", isAligned: false, recommendedZoomFactor: 2.0)
            let z0 = machine.setTarget(zoomIn, anchor: anchor, now: 0.0)
            try assertEqual(z0.visualStyle, .distance)
            try assertEqual(z0.liveDirection, .zoomIn)
            try assertFalse(z0.needsVisualVerification)

            let zoomOut = SpatialGuidance(direction: .zoomOut, amount: .medium, shortLabel: "换广角", isAligned: false, recommendedZoomFactor: 0.5)
            let z1 = machine.setTarget(zoomOut, anchor: anchor, now: 1.0)
            try assertEqual(z1.visualStyle, .distance)
            try assertEqual(z1.liveDirection, .zoomOut)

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
            try assertFalse(s0.isAligned)
            try assertFalse(s0.needsVisualVerification)

            let alignedOrientation = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 13.0)
            let sEnter = machine.update(orientation: alignedOrientation, now: 10.20)
            try assertFalse(sEnter.isAligned)
            try assertFalse(sEnter.needsVisualVerification)

            let sSettling = machine.update(orientation: alignedOrientation, now: 10.33)
            try assertFalse(sSettling.needsVisualVerification)
            try assertFalse(sSettling.isAligned)

            let sTrigger = machine.update(orientation: alignedOrientation, now: 10.46)
            try assertTrue(sTrigger.needsVisualVerification)
            try assertFalse(sTrigger.isAligned)
            try assertFalse(sTrigger.justLockedIn)

            let sWaiting = machine.update(orientation: alignedOrientation, now: 11.0)
            try assertFalse(sWaiting.needsVisualVerification)
            try assertFalse(sWaiting.isAligned)
            try assertFalse(sWaiting.shouldAutoDismiss)

            let sConfirmed = machine.confirmVisualVerificationAligned(shortLabel: "完美")
            try assertTrue(sConfirmed.isAligned)
            try assertTrue(sConfirmed.justLockedIn)
            try assertFalse(sConfirmed.needsVisualVerification)
            try assertEqual(sConfirmed.visualStyle, .aligned)
            try assertEqual(sConfirmed.liveDirection, .holdStill)
            try assertEqual(sConfirmed.liveShortLabel, "完美")

            let sSteady = machine.update(orientation: alignedOrientation, now: 11.1)
            try assertTrue(sSteady.isAligned)
            try assertFalse(sSteady.justLockedIn)
            try assertFalse(sSteady.needsVisualVerification)

            // Post-confirm: drifting outside 6° for >= 1.2s exits cleanly & NEVER locally re-locks from gyro!
            let driftedOut = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 5.0)
            _ = machine.update(orientation: driftedOut, now: 11.5)
            let sExited = machine.update(orientation: driftedOut, now: 12.75)
            try assertFalse(sExited.isAligned)
            try assertTrue(sExited.shouldAutoDismiss)
            try assertFalse(machine.hasActiveGuidance)

            let sReturnLater = machine.update(orientation: alignedOrientation, now: 15.0)
            try assertFalse(sReturnLater.isAligned)
            try assertFalse(sReturnLater.justLockedIn)

            // Aligned 10s TTL auto-clears cleanly
            _ = machine.setTarget(.aligned, anchor: anchor, now: 50.0, requiresVisualVerification: false)
            try assertTrue(machine.currentState.isAligned)
            let sStillValid = machine.update(orientation: anchor, now: 59.5)
            try assertTrue(sStillValid.isAligned)
            let sTTLExpired = machine.update(orientation: anchor, now: 60.05)
            try assertFalse(sTTLExpired.isAligned)
            try assertTrue(sTTLExpired.shouldAutoDismiss)
            try assertFalse(machine.hasActiveGuidance)

            // Scene abandonment (>= 22° turn) auto-clears immediately
            _ = machine.setTarget(.aligned, anchor: anchor, now: 70.0, requiresVisualVerification: false)
            let turnedAway = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 25.0)
            let sAbandonAligned = machine.update(orientation: turnedAway, now: 70.2)
            try assertTrue(sAbandonAligned.shouldAutoDismiss)
            try assertFalse(machine.hasActiveGuidance)

            _ = machine.setTarget(panRight, anchor: anchor, now: 80.0, requiresVisualVerification: true)
            let turnedOpposite = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: -25.0)
            let sAbandonActive = machine.update(orientation: turnedOpposite, now: 80.2)
            try assertTrue(sAbandonActive.shouldAutoDismiss)
            try assertFalse(machine.hasActiveGuidance)
        }

        runner.run("Core.MotionMath.testFrontCameraOrientationAndVerificationAbortGuards") {
            let upright = RotationMatrix3x3.rotationX(degrees: 90.0)

            let tiltBack = RotationMatrix3x3.rotationX(degrees: 102.0)
            let gTiltBack = GravityVector3(x: -tiltBack.m31, y: -tiltBack.m32, z: -tiltBack.m33)
            let rearBack = MotionMath.extractOrientation(rotationMatrix: tiltBack, gravity: gTiltBack, isFrontCamera: false)
            let frontBack = MotionMath.extractOrientation(rotationMatrix: tiltBack, gravity: gTiltBack, isFrontCamera: true)
            try assertEqual(rearBack.pitchDegrees, 12.0, accuracy: 1e-6)
            try assertEqual(frontBack.pitchDegrees, -12.0, accuracy: 1e-6)

            let frontPanRight = RotationMatrix3x3.rotationZ(degrees: 15.0) * upright
            let gPanRight = GravityVector3(x: -frontPanRight.m31, y: -frontPanRight.m32, z: -frontPanRight.m33)
            let oFrontRight = MotionMath.extractOrientation(rotationMatrix: frontPanRight, gravity: gPanRight, isFrontCamera: true)
            try assertEqual(oFrontRight.headingDegrees, 15.0, accuracy: 1e-6)

            // Front selfie keeps physical Earth horizon roll sign (+10° CW)
            let rollCW = upright * RotationMatrix3x3.rotationZ(degrees: -10.0)
            let gRollCW = GravityVector3(x: -rollCW.m31, y: -rollCW.m32, z: -rollCW.m33)
            let oFrontRoll = MotionMath.extractOrientation(rotationMatrix: rollCW, gravity: gRollCW, isFrontCamera: true)
            try assertEqual(oFrontRoll.rollDegrees, 10.0, accuracy: 1e-6)

            var machine = GuidanceStateMachine()
            let anchor = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 0)
            let panRight = SpatialGuidance(direction: .right, amount: .medium, yawDeltaDegrees: 14.0, shortLabel: "往右移", isAligned: false)
            _ = machine.setTarget(panRight, anchor: anchor, now: 0.0, requiresVisualVerification: true)
            let atTarget = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 13.5)
            _ = machine.update(orientation: atTarget, now: 0.1)
            let trig = machine.update(orientation: atTarget, now: 0.36)
            try assertTrue(trig.needsVisualVerification)
            try assertFalse(trig.isAligned)

            machine.cancelVisualVerification()
            try assertTrue(machine.hasActiveGuidance)
            let resumed = machine.update(orientation: anchor, now: 0.45)
            try assertTrue(resumed.hasActiveGuidance)
            try assertFalse(resumed.isAligned)
            try assertFalse(resumed.shouldAutoDismiss)

            _ = machine.update(orientation: atTarget, now: 1.0)
            let trig2 = machine.update(orientation: atTarget, now: 1.26)
            try assertTrue(trig2.needsVisualVerification)
            let abortDrift = machine.update(orientation: anchor, now: 1.35)
            try assertTrue(abortDrift.shouldAutoDismiss)
            try assertFalse(abortDrift.isAligned)
            try assertFalse(machine.hasActiveGuidance)

            _ = machine.setTarget(panRight, anchor: anchor, now: 5.0, requiresVisualVerification: true)
            _ = machine.update(orientation: atTarget, now: 5.1)
            _ = machine.update(orientation: atTarget, now: 5.36)
            let loweredPhone = PortraitCameraOrientation(pitchDegrees: -70, rollDegrees: 0, headingDegrees: 13.5, isUprightForHorizon: false)
            let abortLowered = machine.update(orientation: loweredPhone, now: 5.45)
            try assertTrue(abortLowered.shouldAutoDismiss)
            try assertFalse(abortLowered.isAligned)
            try assertFalse(machine.hasActiveGuidance)

            _ = machine.setTarget(panRight, anchor: anchor, now: 10.0, requiresVisualVerification: true)
            _ = machine.update(orientation: atTarget, now: 10.1)
            _ = machine.update(orientation: atTarget, now: 10.36)
            let stillWaiting = machine.update(orientation: atTarget, now: 15.5)
            try assertFalse(stillWaiting.shouldAutoDismiss)
            try assertFalse(stillWaiting.isAligned)
            let abortTimeout = machine.update(orientation: atTarget, now: 15.90)
            try assertTrue(abortTimeout.shouldAutoDismiss)
            try assertFalse(abortTimeout.isAligned)
            try assertFalse(machine.hasActiveGuidance)
        }

        runner.run("Core.PhysicalOrientationDetector.testHysteresisDwellAndRotationDegrees") {
            try assertEqual(CameraInterfaceOrientation.portrait.uiRotationDegrees, 0.0)
            try assertEqual(CameraInterfaceOrientation.landscapeRight.uiRotationDegrees, 90.0)
            try assertEqual(CameraInterfaceOrientation.landscapeLeft.uiRotationDegrees, -90.0)

            var detector = PhysicalOrientationDetector()
            try assertEqual(detector.currentOrientation, .portrait)

            let gLR = GravityVector3(x: -0.95, y: 0.10, z: 0.0)
            try assertEqual(detector.update(gravity: gLR, now: 1.00), .portrait)
            try assertEqual(detector.update(gravity: gLR, now: 1.20), .portrait)
            try assertEqual(detector.update(gravity: gLR, now: 1.26), .landscapeRight)

            let gFlat = GravityVector3(x: 0.0, y: -0.52, z: -0.85)
            try assertEqual(detector.update(gravity: gFlat, now: 2.00), .landscapeRight)
            try assertEqual(detector.update(gravity: gFlat, now: 3.00), .landscapeRight)

            let gDiag = GravityVector3(x: 0.60, y: -0.60, z: 0.0)
            try assertEqual(detector.update(gravity: gDiag, now: 4.00), .landscapeRight)
            try assertEqual(detector.update(gravity: gDiag, now: 4.50), .landscapeRight)

            let gLL = GravityVector3(x: 0.95, y: 0.05, z: 0.0)
            try assertEqual(detector.update(gravity: gLL, now: 5.00), .landscapeRight)
            try assertEqual(detector.update(gravity: gLL, now: 5.26), .landscapeLeft)

            let gPort = GravityVector3(x: 0.05, y: -0.95, z: 0.0)
            try assertEqual(detector.update(gravity: gPort, now: 6.00), .landscapeLeft)
            try assertEqual(detector.update(gravity: gPort, now: 6.26), .portrait)
        }

        runner.run("Core.SteadyHoldDetector.testMotionCooldownSceneChangeAndPostShot") {
            var detector = SteadyHoldDetector()
            let o0 = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 0)

            try assertFalse(detector.update(orientation: o0, now: 0.0, isBusy: false, isAutoEnabled: true))
            let oMoving = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 5.0)
            try assertFalse(detector.update(orientation: oMoving, now: 0.2, isBusy: false, isAutoEnabled: true))

            try assertFalse(detector.update(orientation: oMoving, now: 0.4, isBusy: false, isAutoEnabled: true))
            try assertFalse(detector.update(orientation: oMoving, now: 0.85, isBusy: false, isAutoEnabled: true))
            try assertTrue(detector.update(orientation: oMoving, now: 0.96, isBusy: false, isAutoEnabled: true))
            detector.markTriggered(at: oMoving, now: 0.96)

            // Stationary spot NEVER auto-spams at 6s or 60s
            try assertFalse(detector.update(orientation: oMoving, now: 1.6, isBusy: false, isAutoEnabled: true))
            try assertFalse(detector.update(orientation: oMoving, now: 7.5, isBusy: false, isAutoEnabled: true))
            try assertFalse(detector.update(orientation: oMoving, now: 65.0, isBusy: false, isAutoEnabled: true))

            detector.markDismissed(at: oMoving, now: 66.0)
            try assertFalse(detector.update(orientation: oMoving, now: 73.0, isBusy: false, isAutoEnabled: true))
            try assertFalse(detector.update(orientation: oMoving, now: 130.0, isBusy: false, isAutoEnabled: true))

            let oNewScene = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 30.0)
            try assertFalse(detector.update(orientation: oNewScene, now: 130.2, isBusy: false, isAutoEnabled: true))
            try assertFalse(detector.update(orientation: oNewScene, now: 130.3, isBusy: false, isAutoEnabled: true))
            try assertTrue(detector.update(orientation: oNewScene, now: 130.86, isBusy: false, isAutoEnabled: true))
            detector.markTriggered(at: oNewScene, now: 130.86)

            // markShotCaptured enforces 1.2s post-shutter settle pause, then arms after 0.55s steady hold
            detector.markShotCaptured(now: 131.0)
            try assertFalse(detector.update(orientation: oNewScene, now: 131.6, isBusy: false, isAutoEnabled: true))
            try assertFalse(detector.update(orientation: oNewScene, now: 132.25, isBusy: false, isAutoEnabled: true))
            try assertTrue(detector.update(orientation: oNewScene, now: 132.81, isBusy: false, isAutoEnabled: true))

            try assertFalse(detector.update(orientation: oNewScene, now: 134.0, isBusy: true, isAutoEnabled: true))
            try assertFalse(detector.update(orientation: oNewScene, now: 134.8, isBusy: false, isAutoEnabled: false))
            let oDown = PortraitCameraOrientation(pitchDegrees: -75, rollDegrees: 0, headingDegrees: 30, isUprightForHorizon: false)
            try assertFalse(detector.update(orientation: oDown, now: 135.6, isBusy: false, isAutoEnabled: true))
        }

        runner.run("Core.GuidanceStateMachine.testAntiFakeGreenInvariantExhaustive") {
            let cleanAligned = DirectorDecision(
                compositionScore: 92,
                guidance: .aligned,
                defects: [],
                reasonShort: "干净了，正好拍"
            )
            try assertTrue(GuidanceStateMachine.shouldAcceptVerificationPass(decision: cleanAligned))

            let flawedClaimed = DirectorDecision(
                compositionScore: 90,
                guidance: .aligned,
                defects: ["左侧有窗框遮挡"],
                reasonShort: "避开窗框"
            )
            try assertFalse(GuidanceStateMachine.shouldAcceptVerificationPass(decision: flawedClaimed))

            let noGuidance = DirectorDecision(compositionScore: 95, guidance: nil, defects: [])
            try assertFalse(GuidanceStateMachine.shouldAcceptVerificationPass(decision: noGuidance))

            let unaligned = DirectorDecision(
                compositionScore: 80,
                guidance: SpatialGuidance(direction: .left, amount: .small, shortLabel: "往左移", isAligned: false),
                defects: []
            )
            try assertFalse(GuidanceStateMachine.shouldAcceptVerificationPass(decision: unaligned))

            let ambiguousAligned = DirectorDecision(
                compositionScore: 95,
                guidance: .aligned,
                defects: [],
                subjectStatus: .ambiguous
            )
            try assertFalse(GuidanceStateMachine.shouldAcceptVerificationPass(decision: ambiguousAligned))

            var machine = GuidanceStateMachine()
            let anchor = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 0)
            let unalignedHoldStill = SpatialGuidance(direction: .holdStill, amount: .none, shortLabel: "稳住", isAligned: false)
            let holdState = machine.setTarget(unalignedHoldStill, anchor: anchor, now: 0.0, requiresVisualVerification: true)
            try assertFalse(holdState.isAligned)

            let targetCue = SpatialGuidance(direction: .left, amount: .medium, yawDeltaDegrees: -12.0, shortLabel: "往左移", isAligned: false)
            let atTarget = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: -12.0)

            let initState = machine.setTarget(targetCue, anchor: anchor, now: 0.0, requiresVisualVerification: true)
            try assertFalse(initState.isAligned)
            for step in 1...100 {
                let st = machine.update(orientation: atTarget, now: Double(step) * 0.1)
                try assertFalse(st.isAligned, "GuidanceStateMachine MUST NEVER set isAligned=true locally when requiresVisualVerification=true")
            }
        }

        runner.run("Core.MotionMath.testLandscapeAndPortraitInterfaceOrientationRollAndHeading") {
            let upright = RotationMatrix3x3.rotationX(degrees: 90.0)

            func sample(
                _ orientation: CameraInterfaceOrientation,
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
                    interfaceOrientation: orientation
                )
            }

            try assertEqual(sample(.portrait, baseZDeg: 0, tiltCWDeg: 0).rollDegrees, 0.0, accuracy: 1e-6)
            try assertEqual(sample(.portrait, baseZDeg: 0, tiltCWDeg: 10).rollDegrees, 10.0, accuracy: 1e-6)
            try assertEqual(sample(.portrait, baseZDeg: 0, tiltCWDeg: -10).rollDegrees, -10.0, accuracy: 1e-6)

            let lrLevel = sample(.landscapeRight, baseZDeg: 90, tiltCWDeg: 0, panRightDeg: 15)
            try assertEqual(lrLevel.rollDegrees, 0.0, accuracy: 1e-6)
            try assertEqual(lrLevel.headingDegrees, 15.0, accuracy: 1e-6)
            try assertEqual(lrLevel.pitchDegrees, 0.0, accuracy: 1e-6)
            try assertTrue(lrLevel.isUprightForHorizon)
            try assertEqual(sample(.landscapeRight, baseZDeg: 90, tiltCWDeg: 10, panRightDeg: 15).rollDegrees, 10.0, accuracy: 1e-6)
            try assertEqual(sample(.landscapeRight, baseZDeg: 90, tiltCWDeg: -10, panRightDeg: 15).rollDegrees, -10.0, accuracy: 1e-6)

            let llLevel = sample(.landscapeLeft, baseZDeg: -90, tiltCWDeg: 0, panRightDeg: -20)
            try assertEqual(llLevel.rollDegrees, 0.0, accuracy: 1e-6)
            try assertEqual(llLevel.headingDegrees, -20.0, accuracy: 1e-6)
            try assertEqual(llLevel.pitchDegrees, 0.0, accuracy: 1e-6)
            try assertTrue(llLevel.isUprightForHorizon)
            try assertEqual(sample(.landscapeLeft, baseZDeg: -90, tiltCWDeg: 10, panRightDeg: -20).rollDegrees, 10.0, accuracy: 1e-6)
            try assertEqual(sample(.landscapeLeft, baseZDeg: -90, tiltCWDeg: -10, panRightDeg: -20).rollDegrees, -10.0, accuracy: 1e-6)
        }

        runner.run("Core.MotionMath.testPortraitToUprightNormalizedCoordinateMappingAllOrientations") {
            let pTL = NormalizedPoint(x: 0.0, y: 0.0)
            let pTR = NormalizedPoint(x: 1.0, y: 0.0)
            let pBR = NormalizedPoint(x: 1.0, y: 1.0)
            let pBL = NormalizedPoint(x: 0.0, y: 1.0)

            try assertEqual(MotionMath.portraitNormalizedPointToUpright(pTL, orientation: .portrait), pTL)
            try assertEqual(MotionMath.portraitNormalizedPointToUpright(pTR, orientation: .portrait), pTR)

            try assertEqual(MotionMath.portraitNormalizedPointToUpright(pTL, orientation: .landscapeRight), NormalizedPoint(x: 0.0, y: 1.0))
            try assertEqual(MotionMath.portraitNormalizedPointToUpright(pTR, orientation: .landscapeRight), NormalizedPoint(x: 0.0, y: 0.0))
            try assertEqual(MotionMath.portraitNormalizedPointToUpright(pBR, orientation: .landscapeRight), NormalizedPoint(x: 1.0, y: 0.0))
            try assertEqual(MotionMath.portraitNormalizedPointToUpright(pBL, orientation: .landscapeRight), NormalizedPoint(x: 1.0, y: 1.0))

            try assertEqual(MotionMath.portraitNormalizedPointToUpright(pTL, orientation: .landscapeLeft), NormalizedPoint(x: 1.0, y: 0.0))
            try assertEqual(MotionMath.portraitNormalizedPointToUpright(pTR, orientation: .landscapeLeft), NormalizedPoint(x: 1.0, y: 1.0))
            try assertEqual(MotionMath.portraitNormalizedPointToUpright(pBR, orientation: .landscapeLeft), NormalizedPoint(x: 0.0, y: 1.0))
            try assertEqual(MotionMath.portraitNormalizedPointToUpright(pBL, orientation: .landscapeLeft), NormalizedPoint(x: 0.0, y: 0.0))

            let samplePoint = NormalizedPoint(x: 0.23, y: 0.71)
            let sampleRect = NormalizedRect(x: 0.15, y: 0.25, w: 0.35, h: 0.45)

            for orientation in CameraInterfaceOrientation.allCases {
                let upPt = MotionMath.portraitNormalizedPointToUpright(samplePoint, orientation: orientation)
                let rtPt = MotionMath.uprightNormalizedPointToPortrait(upPt, orientation: orientation)
                try assertEqual(rtPt.x, samplePoint.x, accuracy: 1e-9)
                try assertEqual(rtPt.y, samplePoint.y, accuracy: 1e-9)

                let upRect = MotionMath.portraitNormalizedRectToUpright(sampleRect, orientation: orientation)
                let rtRect = MotionMath.uprightNormalizedRectToPortrait(upRect, orientation: orientation)
                try assertEqual(rtRect.x, sampleRect.x, accuracy: 1e-9)
                try assertEqual(rtRect.y, sampleRect.y, accuracy: 1e-9)
                try assertEqual(rtRect.w, sampleRect.w, accuracy: 1e-9)
                try assertEqual(rtRect.h, sampleRect.h, accuracy: 1e-9)
            }

            let rightStrip = NormalizedRect(x: 0.85, y: 0.0, w: 0.15, h: 1.0)
            let upRightStrip = MotionMath.portraitNormalizedRectToUpright(rightStrip, orientation: .landscapeRight)
            try assertEqual(upRightStrip.x, 0.0, accuracy: 1e-9)
            try assertEqual(upRightStrip.y, 0.0, accuracy: 1e-9)
            try assertEqual(upRightStrip.w, 1.0, accuracy: 1e-9)
            try assertEqual(upRightStrip.h, 0.15, accuracy: 1e-9)
        }
    }
}
