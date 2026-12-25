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
                try assertLessThanOrEqual(dir.defaultShortLabel.count, 4)
            }

            let legacyAligned = try decoder.decode(
                DirectorDecision.self,
                from: Data(#"{"sceneType":"street","compositionScore":88,"tip":"不错"}"#.utf8)
            )
            try assertEqual(legacyAligned.guidance, .aligned)
            try assertEqual(legacyAligned.guidance?.isAligned, true)
            try assertEqual(legacyAligned.guidance?.shortLabel, "完美")

            let legacyUnaligned = try decoder.decode(
                DirectorDecision.self,
                from: Data(#"{"sceneType":"street","compositionScore":72,"tip":"调整一下"}"#.utf8)
            )
            try assertNil(legacyUnaligned.guidance)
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
                    vignetteIntensity: 0.40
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
            try assertEqual(half.local.subjectExposure, 0.20, accuracy: 1e-9)
            try assertEqual(half.local.backgroundBlurRadius, 5.0, accuracy: 1e-9)
            try assertEqual(half.geometry, styled.geometry)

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
                ["原图", "清透人像", "美食增香", "温柔日落", "复古胶片", "高级黑白"]
            )
            try assertEqual(presets[0].id, UserPresetDTO.originalPresetID)
            try assertEqual(presets[0].recipe, .identity)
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
            let s4 = machine.update(orientation: movedAway, now: 10.60)
            try assertFalse(s4.isAligned)
            try assertEqual(s4.liveDirection, .right)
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
    }
}
