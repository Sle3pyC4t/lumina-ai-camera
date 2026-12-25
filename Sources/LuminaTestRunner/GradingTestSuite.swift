import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import LuminaCore

/// Native executable test suite covering `GradingEngine`, `FilmEffects`, `HistogramAnalyzer`,
/// `VisionMaskEngine`, and `GuideBoxSmoother` on Metal GPU + Core Image + Accelerate + Vision.
public enum GradingTestSuite {
    public static func runAll(_ runner: inout TestRunner) async {
        let engine = GradingEngine()
        let histogramAnalyzer = HistogramAnalyzer(ciContext: engine.context)

        // 1. Identity Passthrough
        runner.run("GradingEngineTests.testIdentityRecipePassthrough") {
            let cg = makeSolidCGImage(width: 128, height: 96, r: 120, g: 160, b: 200)
            let input = CIImage(cgImage: cg)
            let output = engine.renderPreview(ciImage: input, recipe: .identity)

            try assertEqual(output.extent, input.extent)

            let inStats = sampleRegionStats(engine: engine, of: input)
            let outStats = sampleRegionStats(engine: engine, of: output)

            try assertEqual(outStats.meanR, inStats.meanR, accuracy: 0.002)
            try assertEqual(outStats.meanG, inStats.meanG, accuracy: 0.002)
            try assertEqual(outStats.meanB, inStats.meanB, accuracy: 0.002)
        }

        // 2. Global Exposure Brightening & Darkening
        runner.run("GradingEngineTests.testExposureBrighteningAndDarkening") {
            let cg = makeSolidCGImage(width: 96, height: 96, r: 128, g: 128, b: 128)
            let input = CIImage(cgImage: cg)
            let baseStats = sampleRegionStats(engine: engine, of: input)

            var brightRecipe = ColorRecipe.identity
            brightRecipe.global.exposure = 1.2
            let brightStats = sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: input, recipe: brightRecipe))

            var darkRecipe = ColorRecipe.identity
            darkRecipe.global.exposure = -1.2
            let darkStats = sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: input, recipe: darkRecipe))

            try assertGreaterThan(brightStats.meanLuma, baseStats.meanLuma + 0.15)
            try assertLessThan(darkStats.meanLuma, baseStats.meanLuma - 0.15)
        }

        // 3. White Balance Warmth & Coolness
        runner.run("GradingEngineTests.testWhiteBalanceWarmthAndCoolness") {
            let cg = makeSolidCGImage(width: 64, height: 64, r: 140, g: 140, b: 140)
            let input = CIImage(cgImage: cg)

            var warmRecipe = ColorRecipe.identity
            warmRecipe.global.temperatureDelta = 1500
            let warmStats = sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: input, recipe: warmRecipe))
            try assertGreaterThan(warmStats.meanR, warmStats.meanB + 0.04, "Positive temperatureDelta should warm image (R > B)")

            var coolRecipe = ColorRecipe.identity
            coolRecipe.global.temperatureDelta = -1500
            let coolStats = sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: input, recipe: coolRecipe))
            try assertGreaterThan(coolStats.meanB, coolStats.meanR + 0.04, "Negative temperatureDelta should cool image (B > R)")
        }

        // 4. Monochrome Saturation
        runner.run("GradingEngineTests.testMonochromeSaturation") {
            let cg = makeSolidCGImage(width: 64, height: 64, r: 220, g: 80, b: 60)
            let input = CIImage(cgImage: cg)

            var monoRecipe = ColorRecipe.identity
            monoRecipe.global.saturation = -1.0
            let stats = sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: input, recipe: monoRecipe))

            try assertEqual(stats.meanR, stats.meanG, accuracy: 0.02)
            try assertEqual(stats.meanG, stats.meanB, accuracy: 0.02)
        }

        // 5. Split Tone Cool Shadow / Warm Highlight Shift
        runner.run("GradingEngineTests.testSplitToneShadowCoolAndHighlightWarmShift") {
            let darkCG = makeSolidCGImage(width: 64, height: 64, r: 52, g: 52, b: 52)
            let brightCG = makeSolidCGImage(width: 64, height: 64, r: 215, g: 215, b: 215)

            var recipe = ColorRecipe.identity
            recipe.splitTone = SplitToneAdjustments(
                shadowHue: 220,
                shadowSaturation: 0.75,
                highlightHue: 40,
                highlightSaturation: 0.75,
                balance: 0.0
            )

            let darkStats = sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: CIImage(cgImage: darkCG), recipe: recipe))
            try assertGreaterThan(darkStats.meanB, darkStats.meanR + 0.03, "Shadows hue 220 should shift toward blue (B > R)")

            let brightStats = sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: CIImage(cgImage: brightCG), recipe: recipe))
            try assertGreaterThan(brightStats.meanR, brightStats.meanB + 0.05, "Highlights hue 40 should shift toward gold (R > B)")
        }

        // 6. Geometry 16:9, 1:1 & Straighten Maximal Inscribed Crop
        runner.run("GradingEngineTests.testGeometryAspectRatio16x9And1x1AndStraighten") {
            let cg = makeSolidCGImage(width: 400, height: 300, r: 200, g: 180, b: 160)
            let input = CIImage(cgImage: cg)

            var recipe16x9 = ColorRecipe.identity
            recipe16x9.geometry.aspectRatio = .ratio16x9
            let out16x9 = engine.renderPreview(ciImage: input, recipe: recipe16x9)
            try assertEqual(out16x9.extent.origin, .zero)
            try assertEqual(Double(out16x9.extent.width / out16x9.extent.height), 16.0 / 9.0, accuracy: 0.02)
            try assertEqual(Double(out16x9.extent.width), 400.0, accuracy: 1.0)
            try assertEqual(Double(out16x9.extent.height), 225.0, accuracy: 1.0)

            var recipe1x1 = ColorRecipe.identity
            recipe1x1.geometry.aspectRatio = .ratio1x1
            let out1x1 = engine.renderPreview(ciImage: input, recipe: recipe1x1)
            try assertEqual(out1x1.extent.origin, .zero)
            try assertEqual(Double(out1x1.extent.width), 300.0, accuracy: 1.0)
            try assertEqual(Double(out1x1.extent.height), 300.0, accuracy: 1.0)

            var straightened = ColorRecipe.identity
            straightened.geometry = GeometryAdjustments(
                straightenDegrees: -8.0,
                aspectRatio: .ratio16x9,
                cropCenterOffset: NormalizedPoint(x: 0.05, y: -0.04),
                cropScale: 0.90
            )
            let outStraight = engine.renderPreview(ciImage: input, recipe: straightened)
            try assertEqual(outStraight.extent.origin, .zero)
            try assertLessThan(Double(outStraight.extent.width), 400.0)
            try assertGreaterThan(Double(outStraight.extent.width), 200.0)
            try assertEqual(Double(outStraight.extent.width / outStraight.extent.height), 16.0 / 9.0, accuracy: 0.03)

            let stats = sampleRegionStats(engine: engine, of: outStraight)
            try assertEqual(stats.minAlpha, 1.0, accuracy: 0.01)
            try assertGreaterThan(stats.meanLuma, 0.55)
        }

        // 7. Film Grain Luminance Variance & Midtone Preservation
        runner.run("GradingEngineTests.testFilmGrainAddsLuminanceVarianceWithoutCrash") {
            let cg = makeSolidCGImage(width: 128, height: 128, r: 128, g: 128, b: 128)
            let input = CIImage(cgImage: cg)
            let baseStats = sampleRegionStats(engine: engine, of: input)
            try assertLessThan(baseStats.lumaStdDev, 0.005)

            var recipe = ColorRecipe.identity
            recipe.film.grainAmount = 0.7
            recipe.film.grainSize = 1.4
            let out = engine.renderPreview(ciImage: input, recipe: recipe)
            let outStats = sampleRegionStats(engine: engine, of: out)

            try assertEqual(out.extent, input.extent)
            try assertGreaterThan(outStats.lumaStdDev, 0.025)
            try assertLessThan(outStats.lumaStdDev, 0.18)
            try assertEqual(outStats.meanLuma, baseStats.meanLuma, accuracy: 0.04)
        }

        // 8. Film Curve Blacks/Whites & Error Handling
        runner.run("GradingEngineTests.testFilmCurveBlacksWhitesAndErrorHandling") {
            let darkCG = makeSolidCGImage(width: 64, height: 64, r: 45, g: 45, b: 45)
            let darkCI = CIImage(cgImage: darkCG)
            let baseDark = sampleRegionStats(engine: engine, of: darkCI)

            var lifted = ColorRecipe.identity
            lifted.global.blacks = 0.4
            let liftedStats = sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: darkCI, recipe: lifted))
            try assertGreaterThan(liftedStats.meanLuma, baseDark.meanLuma + 0.04)

            var crushed = ColorRecipe.identity
            crushed.global.blacks = -0.4
            let crushedStats = sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: darkCI, recipe: crushed))
            try assertLessThan(crushedStats.meanLuma, baseDark.meanLuma - 0.04)

            let bogusData = Data("not-an-image".utf8)
            try assertThrows(try engine.renderPhoto(imageData: bogusData, isRAW: true, recipe: .identity))
            try assertThrows(try engine.renderPhoto(imageData: bogusData, isRAW: false, recipe: .identity))
        }

        // 9. Halation Warm Crimson Bloom
        runner.run("GradingEngineTests.testHalationCreatesWarmRedBloomAroundBrightHighlight") {
            let cg = makeBrightSquareOnDarkCGImage(width: 160, height: 160, squareSize: 40)
            let input = CIImage(cgImage: cg)

            let haloBand = CGRect(x: 102, y: 70, width: 12, height: 20)
            let baseHalo = sampleRegionStats(engine: engine, of: input, rect: haloBand)

            var recipe = ColorRecipe.identity
            recipe.film.halationAmount = 0.85
            let out = engine.renderPreview(ciImage: input, recipe: recipe)
            let halationHalo = sampleRegionStats(engine: engine, of: out, rect: haloBand)

            try assertEqual(out.extent, input.extent)
            try assertGreaterThan(halationHalo.meanR, baseHalo.meanR + 0.04)
            try assertGreaterThan(halationHalo.meanR, halationHalo.meanB + 0.03)

            let farCornerBase = sampleRegionStats(engine: engine, of: input, rect: CGRect(x: 0, y: 0, width: 16, height: 16))
            let farCornerOut = sampleRegionStats(engine: engine, of: out, rect: CGRect(x: 0, y: 0, width: 16, height: 16))
            try assertEqual(farCornerOut.meanLuma, farCornerBase.meanLuma, accuracy: 0.02)
        }

        // 10. Optical Vignette
        runner.run("GradingEngineTests.testVignetteDarkensCornersRelativeToCenter") {
            let cg = makeSolidCGImage(width: 160, height: 160, r: 160, g: 160, b: 160)
            let input = CIImage(cgImage: cg)

            var recipe = ColorRecipe.identity
            recipe.film.vignetteIntensity = 0.85
            let out = engine.renderPreview(ciImage: input, recipe: recipe)

            let centerStats = sampleRegionStats(engine: engine, of: out, rect: CGRect(x: 64, y: 64, width: 32, height: 32))
            let cornerStats = sampleRegionStats(engine: engine, of: out, rect: CGRect(x: 0, y: 0, width: 20, height: 20))
            try assertGreaterThan(centerStats.meanLuma, cornerStats.meanLuma + 0.08)
        }

        // 11. Local Semantic Mask Compositing + Geometry Alignment
        runner.run("GradingEngineTests.testLocalMaskCompositingSubjectBackgroundAndSky") {
            let cg = makeSolidCGImage(width: 160, height: 160, r: 128, g: 128, b: 128)
            let input = CIImage(cgImage: cg)

            let rawSubjectMask = makeLeftWhiteRightBlackMask(width: 160, height: 160)
            let featheredSubject = VisionMaskEngine.featherMask(rawSubjectMask, toExtent: input.extent, radius: 2.0)
            let skyMask = makeTopWhiteBottomBlackMask(width: 160, height: 160)
            let masks = SemanticMasks(subjectMask: featheredSubject, skyMask: skyMask)

            var recipe = ColorRecipe.identity
            recipe.local.subjectExposure = 1.0
            recipe.local.subjectWarmth = 1000
            recipe.local.backgroundExposure = -1.0

            let out = engine.renderPreview(ciImage: input, recipe: recipe, masks: masks)
            let leftSubject = sampleRegionStats(engine: engine, of: out, rect: CGRect(x: 10, y: 40, width: 45, height: 80))
            let rightBackground = sampleRegionStats(engine: engine, of: out, rect: CGRect(x: 105, y: 40, width: 45, height: 80))

            try assertGreaterThan(leftSubject.meanLuma, rightBackground.meanLuma + 0.25)
            try assertGreaterThan(leftSubject.meanR, leftSubject.meanB + 0.02)

            var skyRecipe = ColorRecipe.identity
            skyRecipe.local.skyExposure = -1.2
            let skyOut = engine.renderPreview(ciImage: input, recipe: skyRecipe, masks: masks)
            let topSky = sampleRegionStats(engine: engine, of: skyOut, rect: CGRect(x: 30, y: 110, width: 100, height: 40))
            let bottomGround = sampleRegionStats(engine: engine, of: skyOut, rect: CGRect(x: 30, y: 10, width: 100, height: 40))
            try assertLessThan(topSky.meanLuma, bottomGround.meanLuma - 0.15)

            var croppedLocal = ColorRecipe.identity
            croppedLocal.geometry.aspectRatio = .ratio16x9
            croppedLocal.geometry.straightenDegrees = -3.0
            croppedLocal.local.subjectExposure = 1.0
            croppedLocal.local.backgroundExposure = -1.0
            let croppedOut = engine.renderPreview(ciImage: input, recipe: croppedLocal, masks: masks)
            let w = croppedOut.extent.width
            let h = croppedOut.extent.height
            let croppedLeft = sampleRegionStats(engine: engine, of: croppedOut, rect: CGRect(x: 6, y: h * 0.25, width: w * 0.30, height: h * 0.50))
            let croppedRight = sampleRegionStats(engine: engine, of: croppedOut, rect: CGRect(x: w * 0.65, y: h * 0.25, width: w * 0.30, height: h * 0.50))
            try assertGreaterThan(croppedLeft.meanLuma, croppedRight.meanLuma + 0.20)
        }

        // 12. Virtual Bokeh (CIMaskedVariableBlur)
        runner.run("GradingEngineTests.testVirtualBokehBlursBackgroundWhileKeepingSubjectSharp") {
            let checkerboard = makeCheckerboardCGImage(width: 160, height: 160, tileSize: 4)
            let input = CIImage(cgImage: checkerboard)

            let subjectMask = makeLeftWhiteRightBlackMask(width: 160, height: 160)
            let masks = SemanticMasks(subjectMask: subjectMask)

            var recipe = ColorRecipe.identity
            recipe.local.backgroundBlurRadius = 10.0

            let out = engine.renderPreview(ciImage: input, recipe: recipe, masks: masks)
            let subjectRegion = sampleRegionStats(engine: engine, of: out, rect: CGRect(x: 12, y: 20, width: 48, height: 120))
            let blurredBackground = sampleRegionStats(engine: engine, of: out, rect: CGRect(x: 100, y: 20, width: 48, height: 120))

            try assertGreaterThan(subjectRegion.lumaStdDev, 0.25)
            try assertLessThan(blurredBackground.lumaStdDev, 0.12)
            try assertGreaterThan(subjectRegion.lumaStdDev, blurredBackground.lumaStdDev * 2.5)

            let depthMap = VisionMaskEngine.invertMask(subjectMask, extent: input.extent)
            let virtualBokehRadius = GradingEngine.virtualBlurRadius(forTargetAperture: 1.4, physicalAperture: 2.8)
            try assertGreaterThan(virtualBokehRadius, 4.0)

            let virtualOut = engine.renderPreview(
                ciImage: input,
                recipe: .identity,
                masks: nil,
                depthMap: depthMap,
                virtualApertureBlurRadius: virtualBokehRadius
            )
            let virtualBg = sampleRegionStats(engine: engine, of: virtualOut, rect: CGRect(x: 100, y: 20, width: 48, height: 120))
            try assertLessThan(virtualBg.lumaStdDev, 0.15)
        }

        // 13. Full-Res Photo Render, JPEG/HEIC/PNG Export, Display P3 & EXIF Preservation
        runner.run("GradingEngineTests.testPhotoRenderAndExportPreservesMetadataAndDisplayP3") {
            let cg = makeHorizontalGradientCGImage(width: 160, height: 120)
            let sourceCI = CIImage(cgImage: cg)

            let fakeMetadata: [String: Any] = [
                kCGImagePropertyTIFFDictionary as String: [
                    kCGImagePropertyTIFFMake as String: "Apple",
                    kCGImagePropertyTIFFModel as String: "iPhone 18 Pro",
                ],
                kCGImagePropertyExifDictionary as String: [
                    kCGImagePropertyExifISOSpeedRatings as String: [100],
                    kCGImagePropertyExifFNumber as String: 1.8,
                ],
            ]
            let inputJPEG = try engine.exportData(
                from: sourceCI,
                format: .jpeg,
                compressionQuality: 0.95,
                metadata: fakeMetadata
            )

            var recipe = ColorRecipe.identity
            recipe.global.exposure = 0.25
            recipe.splitTone = SplitToneAdjustments(shadowHue: 210, shadowSaturation: 0.2, highlightHue: 38, highlightSaturation: 0.15)
            recipe.geometry.aspectRatio = .ratio16x9

            let exportedJPEG = try engine.renderAndExport(
                imageData: inputJPEG,
                isRAW: false,
                recipe: recipe,
                format: .jpeg,
                compressionQuality: 0.92,
                preserveMetadata: true
            )
            try assertGreaterThan(exportedJPEG.count, 500)

            let jpegSource = try assertNotNil(CGImageSourceCreateWithData(exportedJPEG as CFData, nil))
            let props = try assertNotNil(CGImageSourceCopyPropertiesAtIndex(jpegSource, 0, nil) as? [String: Any])
            let tiff = try assertNotNil(props[kCGImagePropertyTIFFDictionary as String] as? [String: Any])
            try assertEqual(tiff[kCGImagePropertyTIFFModel as String] as? String, "iPhone 18 Pro")

            let decodedCG = try assertNotNil(CGImageSourceCreateImageAtIndex(jpegSource, 0, nil))
            try assertEqual(decodedCG.width, 160)
            try assertEqual(decodedCG.height, 90)
            try assertEqual(decodedCG.colorSpace?.name as String?, CGColorSpace.displayP3 as String)

            let renderedCI = try engine.renderPhoto(imageData: inputJPEG, isRAW: false, recipe: recipe)
            let exportedPNG = try engine.exportData(from: renderedCI, format: .png)
            try assertGreaterThan(exportedPNG.count, 500)

            let exportedHEIC = try engine.exportData(from: renderedCI, format: .heic, compressionQuality: 0.90)
            try assertGreaterThan(exportedHEIC.count, 200)

            let previewFromData = engine.renderPreview(ciImage: CIImage(data: inputJPEG)!, recipe: recipe)
            let previewStats = sampleRegionStats(engine: engine, of: previewFromData)
            let photoStats = sampleRegionStats(engine: engine, of: renderedCI)
            try assertEqual(previewStats.meanLuma, photoStats.meanLuma, accuracy: 0.01)
        }

        // 14. HistogramAnalyzer (Dark / Bright / Mid / Gradient / CVPixelBuffer)
        runner.run("GradingEngineTests.testHistogramAnalyzerOnDarkBrightMidAndGradient") {
            let darkCG = makeSolidCGImage(width: 256, height: 192, r: 2, g: 2, b: 2)
            let darkStats = histogramAnalyzer.analyze(cgImage: darkCG)
            try assertGreaterThan(darkStats.shadowClipPct, 99.0)
            try assertEqual(darkStats.highlightClipPct, 0.0, accuracy: 0.01)
            try assertLessThan(darkStats.meanLuma, 0.02)
            try assertLessThanOrEqual(darkStats.sampledPixelCount, 128 * 128)

            let brightCG = makeSolidCGImage(width: 256, height: 192, r: 254, g: 254, b: 254)
            let brightStats = histogramAnalyzer.analyze(cgImage: brightCG)
            try assertGreaterThan(brightStats.highlightClipPct, 99.0)
            try assertEqual(brightStats.shadowClipPct, 0.0, accuracy: 0.01)
            try assertGreaterThan(brightStats.meanLuma, 0.98)

            let midCG = makeSolidCGImage(width: 200, height: 200, r: 128, g: 128, b: 128)
            let midStats = histogramAnalyzer.analyze(cgImage: midCG)
            try assertEqual(midStats.highlightClipPct, 0.0, accuracy: 0.01)
            try assertEqual(midStats.shadowClipPct, 0.0, accuracy: 0.01)
            try assertEqual(midStats.meanLuma, 0.502, accuracy: 0.02)

            let gradCG = makeHorizontalGradientCGImage(width: 300, height: 100)
            let gradStats = histogramAnalyzer.analyze(cgImage: gradCG)
            try assertEqual(gradStats.meanLuma, 0.50, accuracy: 0.03)
            try assertGreaterThan(gradStats.highlightClipPct, 0.5)
            try assertLessThan(gradStats.highlightClipPct, 5.0)
            try assertGreaterThan(gradStats.shadowClipPct, 0.5)
            try assertLessThan(gradStats.shadowClipPct, 5.0)
            try assertEqual(gradStats.lumaBins.count, HistogramAnalyzer.defaultBinCount)
            let binSum = gradStats.lumaBins.reduce(0, +)
            try assertEqual(binSum, 1.0, accuracy: 0.001)

            let pixelBuffer = try makePixelBuffer(width: 192, height: 108, r: 255, g: 255, b: 255)
            let pbStats = histogramAnalyzer.analyze(pixelBuffer: pixelBuffer)
            try assertGreaterThan(pbStats.highlightClipPct, 99.0)
            try assertGreaterThan(pbStats.meanLuma, 0.98)
        }

        // 15. GuideBoxSmoother EMA Convergence, Deadzone & Snap
        runner.run("GradingEngineTests.testGuideBoxSmootherEMAConvergenceAndJitterDeadzone") {
            var smoother = GuideBoxSmoother(
                configuration: GuideBoxSmoother.Configuration(
                    alpha: 0.30,
                    jitterDeadzone: 0.01,
                    snapThreshold: 0.40,
                    acquireFrameCount: 1,
                    lossCooldownSeconds: 0.5,
                    reappearCooldownSeconds: 0.2
                )
            )

            let initial = CGRect(x: 0.20, y: 0.20, width: 0.30, height: 0.40)
            let first = smoother.update(target: initial, timestamp: 1.0)
            try assertEqual(first, initial)
            try assertEqual(smoother.state, .visible)

            let tinyJitter = CGRect(x: 0.205, y: 0.204, width: 0.304, height: 0.396)
            let afterJitter = smoother.update(target: tinyJitter, timestamp: 1.1)
            try assertEqual(afterJitter, initial)

            let target = CGRect(x: 0.35, y: 0.25, width: 0.32, height: 0.42)
            var prevDist = abs(Double(initial.origin.x - target.origin.x))
            var latest = initial
            for step in 1...15 {
                latest = try assertNotNil(smoother.update(target: target, timestamp: 1.2 + Double(step) * 0.1))
                let dist = abs(Double(latest.origin.x - target.origin.x))
                try assertLessThanOrEqual(dist, prevDist + 1e-6)
                prevDist = dist
            }
            try assertEqual(Double(latest.origin.x), Double(target.origin.x), accuracy: 0.015)
            try assertEqual(Double(latest.origin.y), Double(target.origin.y), accuracy: 0.015)

            let farTarget = CGRect(x: 0.80, y: 0.10, width: 0.15, height: 0.20)
            let snapped = try assertNotNil(smoother.update(target: farTarget, timestamp: 5.0))
            try assertEqual(Double(snapped.origin.x), 0.80, accuracy: 1e-6)
        }

        // 16. GuideBoxSmoother Hysteresis & Cooldown State Machine
        runner.run("GradingEngineTests.testGuideBoxSmootherHysteresisAndCooldownStateMachine") {
            var smoother = GuideBoxSmoother(
                configuration: GuideBoxSmoother.Configuration(
                    alpha: 0.5,
                    jitterDeadzone: 0.005,
                    snapThreshold: 0.4,
                    acquireFrameCount: 2,
                    lossCooldownSeconds: 0.6,
                    reappearCooldownSeconds: 0.3
                )
            )

            let box = GuideBox(x: 0.3, y: 0.2, w: 0.3, h: 0.5)

            try assertNil(smoother.update(guideBox: box, timestamp: 10.0))
            try assertEqual(smoother.state, .acquiring(frames: 1))
            try assertFalse(smoother.isVisible)

            try assertNotNil(smoother.update(guideBox: box, timestamp: 10.1))
            try assertEqual(smoother.state, .visible)
            try assertTrue(smoother.isVisible)

            try assertNotNil(smoother.update(guideBox: nil, timestamp: 10.2))
            try assertEqual(smoother.state, .holding(lostAt: 10.2))
            try assertNotNil(smoother.update(guideBox: nil, timestamp: 10.5))
            try assertTrue(smoother.isVisible)

            try assertNil(smoother.update(guideBox: nil, timestamp: 10.85))
            try assertEqual(smoother.state, .hidden)
            try assertFalse(smoother.isVisible)

            try assertNil(smoother.update(guideBox: box, timestamp: 11.0))
            try assertEqual(smoother.state, .hidden)

            try assertNil(smoother.update(guideBox: box, timestamp: 11.2))
            try assertEqual(smoother.state, .acquiring(frames: 1))
            try assertNotNil(smoother.update(guideBox: box, timestamp: 11.3))
            try assertEqual(smoother.state, .visible)
        }

        // 17. VisionMaskEngine Feathering, Inversion & Safe Execution
        runner.run("GradingEngineTests.testVisionMaskEngineFeatheringInversionAndSafeExecution") {
            let mask = makeLeftWhiteRightBlackMask(width: 80, height: 60)
            let targetExtent = CGRect(x: 0, y: 0, width: 160, height: 120)

            let feathered = VisionMaskEngine.featherMask(mask, toExtent: targetExtent, radius: 4.0)
            try assertEqual(feathered.extent, targetExtent)

            let seam = sampleRegionStats(engine: engine, of: feathered, rect: CGRect(x: 78, y: 40, width: 4, height: 40))
            try assertGreaterThan(seam.meanLuma, 0.20)
            try assertLessThan(seam.meanLuma, 0.80)

            let inverted = VisionMaskEngine.invertMask(feathered, extent: targetExtent)
            let leftInv = sampleRegionStats(engine: engine, of: inverted, rect: CGRect(x: 5, y: 20, width: 30, height: 80))
            let rightInv = sampleRegionStats(engine: engine, of: inverted, rect: CGRect(x: 125, y: 20, width: 30, height: 80))
            try assertLessThan(leftInv.meanLuma, 0.05)
            try assertGreaterThan(rightInv.meanLuma, 0.95)

            let visionEngine = VisionMaskEngine(ciContext: engine.context)
            let blank = CIImage(cgImage: makeSolidCGImage(width: 128, height: 128, r: 100, g: 100, b: 100))
            let masks = visionEngine.extractMasks(from: blank)
            if let subject = masks.subjectMask {
                try assertEqual(subject.extent, blank.extent)
            }
        }

        // 18. All 6 Built-In Presets on CIImage & Portrait 1080x1440 CVPixelBuffer at strengths 0.0 / 0.5 / 1.0
        runner.run("GradingEngineTests.testAllBuiltInPresetsOnCIImageAndPortraitPixelBufferAtMultipleStrengths") {
            let presets = UserPresetDTO.builtInPresets
            try assertEqual(presets.count, 6)

            let ciInput = CIImage(cgImage: makeSolidCGImage(width: 160, height: 213, r: 210, g: 140, b: 95))
            let portraitBuffer = try makePortraitScenePixelBuffer(width: 1080, height: 1440)
            let strengths: [Double] = [0.0, 0.5, 1.0]

            for (index, preset) in presets.enumerated() {
                for strength in strengths {
                    let interpolated = preset.recipe.interpolated(strength: strength)

                    let ciOut = engine.renderPreview(
                        ciImage: ciInput,
                        recipe: interpolated,
                        applyGeometry: false,
                        frameSeed: index + 1
                    )
                    try assertFalse(ciOut.extent.isEmpty)
                    try assertFalse(ciOut.extent.isInfinite)
                    try assertEqual(Double(ciOut.extent.width), 160.0, accuracy: 0.5)
                    try assertEqual(Double(ciOut.extent.height), 213.0, accuracy: 0.5)

                    let ciCG = try engine.createCGImage(from: ciOut)
                    try assertEqual(ciCG.width, 160)
                    try assertEqual(ciCG.height, 213)
                    try assertEqual(ciCG.colorSpace?.name as String?, CGColorSpace.displayP3 as String)

                    let pbOut = engine.renderPreview(
                        pixelBuffer: portraitBuffer,
                        recipe: interpolated,
                        applyGeometry: false,
                        frameSeed: index * 7 + Int(strength * 10)
                    )
                    try assertFalse(pbOut.extent.isEmpty)
                    try assertFalse(pbOut.extent.isInfinite)
                    try assertEqual(Double(pbOut.extent.width), 1080.0, accuracy: 0.5)
                    try assertEqual(Double(pbOut.extent.height), 1440.0, accuracy: 0.5)

                    if strength == 1.0 || strength == 0.0 {
                        let pbCG = try engine.createCGImage(from: pbOut)
                        try assertEqual(pbCG.width, 1080)
                        try assertEqual(pbCG.height, 1440)
                        try assertEqual(pbCG.colorSpace?.name as String?, CGColorSpace.displayP3 as String)
                    }

                    if preset.name == "徕卡黑白" {
                        let stats = sampleRegionStats(engine: engine, of: ciOut)
                        if strength == 1.0 {
                            try assertEqual(stats.meanR, stats.meanB, accuracy: 0.025)
                        } else if strength == 0.0 {
                            try assertGreaterThan(stats.meanR, stats.meanB + 0.20)
                        }
                    }
                }
            }
        }

        // 19. applyGeometry: false preserves 1080x1440 portrait viewfinder framing even for 16:9 cropped presets
        runner.run("GradingEngineTests.testRenderPreviewApplyGeometryFalsePreservesPortraitDimensions") {
            let portraitBuffer = try makePortraitScenePixelBuffer(width: 1080, height: 1440)
            var croppedPreset = ColorRecipe.identity
            croppedPreset.global.contrast = 1.12
            croppedPreset.geometry = GeometryAdjustments(
                straightenDegrees: -7.5,
                aspectRatio: .ratio16x9,
                cropCenterOffset: NormalizedPoint(x: 0.05, y: -0.05),
                cropScale: 0.80
            )

            let liveOut = engine.renderPreview(
                pixelBuffer: portraitBuffer,
                recipe: croppedPreset,
                applyGeometry: false
            )
            try assertEqual(Double(liveOut.extent.width), 1080.0, accuracy: 0.5)
            try assertEqual(Double(liveOut.extent.height), 1440.0, accuracy: 0.5)

            let liveCG = try engine.createCGImage(from: liveOut)
            try assertEqual(liveCG.width, 1080)
            try assertEqual(liveCG.height, 1440)

            let croppedOut = engine.renderPreview(
                pixelBuffer: portraitBuffer,
                recipe: croppedPreset,
                applyGeometry: true
            )
            try assertGreaterThan(Double(croppedOut.extent.width), Double(croppedOut.extent.height))
            try assertEqual(Double(croppedOut.extent.width / croppedOut.extent.height), 16.0 / 9.0, accuracy: 0.03)
        }

        // 20. Animated frameSeed varies grain pattern per frame deterministically
        runner.run("GradingEngineTests.testAnimatedFrameSeedVariesGrainPixelsPerFrame") {
            let cg = makeSolidCGImage(width: 128, height: 128, r: 128, g: 128, b: 128)
            let input = CIImage(cgImage: cg)

            var grainyRecipe = ColorRecipe.identity
            grainyRecipe.film.grainAmount = 0.65
            grainyRecipe.film.grainSize = 1.1

            let frame1 = engine.renderPreview(ciImage: input, recipe: grainyRecipe, frameSeed: 1)
            let frame2 = engine.renderPreview(ciImage: input, recipe: grainyRecipe, frameSeed: 2)
            let frame1Repeat = engine.renderPreview(ciImage: input, recipe: grainyRecipe, frameSeed: 1)
            let frameNeg = engine.renderPreview(ciImage: input, recipe: grainyRecipe, frameSeed: -42)

            let buf1 = renderFloatBuffer(engine: engine, of: frame1, rect: input.extent)
            let buf2 = renderFloatBuffer(engine: engine, of: frame2, rect: input.extent)
            let buf1Repeat = renderFloatBuffer(engine: engine, of: frame1Repeat, rect: input.extent)
            let bufNeg = renderFloatBuffer(engine: engine, of: frameNeg, rect: input.extent)

            var sqDiff12: Double = 0
            var sqDiff11: Double = 0
            var sqDiff1Neg: Double = 0
            let pixelCount = 128 * 128
            for i in 0..<pixelCount {
                let d12 = Double(buf1[i * 4] - buf2[i * 4])
                let d11 = Double(buf1[i * 4] - buf1Repeat[i * 4])
                let d1n = Double(buf1[i * 4] - bufNeg[i * 4])
                sqDiff12 += d12 * d12
                sqDiff11 += d11 * d11
                sqDiff1Neg += d1n * d1n
            }
            let rms12 = sqrt(sqDiff12 / Double(pixelCount))
            let rms11 = sqrt(sqDiff11 / Double(pixelCount))
            let rms1Neg = sqrt(sqDiff1Neg / Double(pixelCount))

            try assertGreaterThan(rms12, 0.025, "Different frameSeed values must produce animated per-frame grain")
            try assertGreaterThan(rms1Neg, 0.025, "Negative frameSeed must produce distinct valid grain without overflow")
            try assertLessThan(rms11, 0.0005, "Identical frameSeed must remain deterministic")
        }

        // 21. Concurrent multi-task GPU rendering safety across all 6 built-in presets
        await runner.runAsync("GradingEngineTests.testConcurrentMultiTaskRenderingSafety") {
            let presets = UserPresetDTO.builtInPresets
            let sharedEngine = GradingEngine()
            let baseCG = makeSolidCGImage(width: 240, height: 320, r: 190, g: 150, b: 120)

            try await withThrowingTaskGroup(of: (Int, Int, String?).self) { group in
                for idx in 0..<(presets.count * 2) {
                    let preset = presets[idx % presets.count]
                    let strength = (idx < presets.count) ? 1.0 : 0.5
                    let seed = idx + 100
                    group.addTask {
                        let recipe = preset.recipe.interpolated(strength: strength)
                        let ciOut = sharedEngine.renderPreview(
                            ciImage: CIImage(cgImage: baseCG),
                            recipe: recipe,
                            applyGeometry: false,
                            frameSeed: seed
                        )
                        let cg = try sharedEngine.createCGImage(from: ciOut)
                        return (cg.width, cg.height, cg.colorSpace?.name as String?)
                    }
                }

                var completed = 0
                for try await (w, h, colorSpaceName) in group {
                    try assertEqual(w, 240)
                    try assertEqual(h, 320)
                    try assertEqual(colorSpaceName, CGColorSpace.displayP3 as String)
                    completed += 1
                }
                try assertEqual(completed, presets.count * 2)
            }
        }

        // 22. Quarter-res halation tiny extent fallback & non-finite parameter safety
        runner.run("GradingEngineTests.testQuarterResHalationTinyExtentAndNonFiniteParameterSafety") {
            let tinyCG = makeBrightSquareOnDarkCGImage(width: 12, height: 12, squareSize: 4)
            let offsetTiny = CIImage(cgImage: tinyCG).transformed(by: CGAffineTransform(translationX: 30, y: 15))
            let tinyOut = FilmEffects.applyHalation(offsetTiny, amount: 0.8)
            try assertEqual(tinyOut.extent, offsetTiny.extent)
            let tinyExport = try engine.createCGImage(from: tinyOut)
            try assertEqual(tinyExport.width, 12)
            try assertEqual(tinyExport.height, 12)

            let base = CIImage(cgImage: makeSolidCGImage(width: 64, height: 64, r: 140, g: 140, b: 140))
            let mask = makeLeftWhiteRightBlackMask(width: 64, height: 64)
            let nanOut = engine.renderPreview(
                ciImage: base,
                recipe: UserPresetDTO.builtInPresets[3].recipe,
                masks: SemanticMasks(subjectMask: mask),
                virtualApertureBlurRadius: .nan
            )
            try assertFalse(nanOut.extent.isEmpty)
            try assertFalse(nanOut.extent.isInfinite)
            try assertEqual(nanOut.extent, base.extent)
        }

        // 23. All 5 Pro 33×33×33 3D Film LUTs Distinct Colorimetry on 8-Patch Macbeth Chart
        runner.run("GradingEngineTests.testAllFive3DLUTsDistinctColorimetryOnMacbethChart") {
            let chart = CIImage(cgImage: makeMacbethChartCGImage())
            let origPatches = (0..<8).map { sampleRegionStats(engine: engine, of: chart, rect: macbethPatchRect(index: $0)) }

            var zeroRecipe = ColorRecipe.identity
            zeroRecipe.film.lutID = BuiltInFilmLUT.cinestill800T.rawValue
            zeroRecipe.film.lutIntensity = 0.0
            let zeroOut = engine.renderPreview(ciImage: chart, recipe: zeroRecipe)
            for idx in 0..<8 {
                let p = sampleRegionStats(engine: engine, of: zeroOut, rect: macbethPatchRect(index: idx))
                try assertEqual(p.meanR, origPatches[idx].meanR, accuracy: 0.003)
                try assertEqual(p.meanG, origPatches[idx].meanG, accuracy: 0.003)
                try assertEqual(p.meanB, origPatches[idx].meanB, accuracy: 0.003)
            }

            var lutVectors: [BuiltInFilmLUT: [(r: Float, g: Float, b: Float, luma: Float)]] = [:]
            for lut in BuiltInFilmLUT.allCases {
                var recipe = ColorRecipe.identity
                recipe.film.lutID = lut.rawValue
                recipe.film.lutIntensity = 1.0
                let rendered = engine.renderPreview(ciImage: chart, recipe: recipe)
                try assertEqual(rendered.extent, chart.extent)

                let patches = (0..<8).map { idx -> (r: Float, g: Float, b: Float, luma: Float) in
                    let s = sampleRegionStats(engine: engine, of: rendered, rect: macbethPatchRect(index: idx))
                    return (s.meanR, s.meanG, s.meanB, s.meanLuma)
                }
                lutVectors[lut] = patches
            }

            let allLUTs = BuiltInFilmLUT.allCases
            for i in 0..<allLUTs.count {
                for j in (i + 1)..<allLUTs.count {
                    let a = lutVectors[allLUTs[i]]!
                    let b = lutVectors[allLUTs[j]]!
                    var distSum: Double = 0
                    for k in 0..<8 {
                        let dr = Double(a[k].r - b[k].r)
                        let dg = Double(a[k].g - b[k].g)
                        let db = Double(a[k].b - b[k].b)
                        distSum += sqrt(dr * dr + dg * dg + db * db)
                    }
                    let meanRGBDist = distSum / 8.0
                    try assertGreaterThan(
                        meanRGBDist,
                        0.05,
                        "\(allLUTs[i].rawValue) and \(allLUTs[j].rawValue) must be clearly distinct on Macbeth chart"
                    )
                }
            }

            // leica_monochrom: neutral monochrome + red-orange filter (red >> blue)
            let leica = lutVectors[.leicaMonochrom]!
            for k in 0..<8 {
                try assertEqual(leica[k].r, leica[k].g, accuracy: 0.015)
                try assertEqual(leica[k].g, leica[k].b, accuracy: 0.015)
            }
            try assertGreaterThan(leica[4].luma, leica[5].luma + 0.15)

            // cinestill_800t: teal shadows + warm tungsten highlights
            let cine = lutVectors[.cinestill800T]!
            try assertGreaterThan(cine[1].b, cine[1].r + 0.06)
            try assertGreaterThan(cine[2].r, cine[2].b + 0.06)

            // kodak_portra_400: lifted matte charcoal blacks + warm highlights
            let portra = lutVectors[.kodakPortra400]!
            try assertGreaterThan(portra[0].luma, 0.04)
            try assertLessThan(portra[0].luma, 0.14)
            try assertGreaterThan(portra[2].r, portra[2].b + 0.02)

            // fuji_classic_chrome: tames bright green while preserving vivid ruby red
            let fuji = lutVectors[.fujiClassicChrome]!
            let origGreenChroma = origPatches[3].meanG - max(origPatches[3].meanR, origPatches[3].meanB)
            let fujiGreenChroma = fuji[3].g - max(fuji[3].r, fuji[3].b)
            try assertLessThan(fujiGreenChroma, origGreenChroma - 0.12)
            let fujiRedChroma = fuji[4].r - max(fuji[4].g, fuji[4].b)
            try assertGreaterThan(fujiRedChroma, 0.55)

            // ricoh_positive: bold contrast punch expanding shadow-to-highlight spread
            let ricoh = lutVectors[.ricohPositive]!
            let origSpread = origPatches[2].meanLuma - origPatches[1].meanLuma
            let ricohSpread = ricoh[2].luma - ricoh[1].luma
            try assertGreaterThan(ricohSpread, origSpread + 0.05)
        }

        // 24. Adobe .cube 3D LUT Parser & Custom LUT Registration
        runner.run("GradingEngineTests.testParseCubeFileAndCustomLUTApplication") {
            let cubeText = """
            # Custom Test LUT
            TITLE "SwapRB"
            DOMAIN_MIN 0.0 0.0 0.0
            DOMAIN_MAX 1.0 1.0 1.0
            LUT_3D_SIZE 2

            0.0 0.0 0.0
            0.0 0.0 1.0
            0.0 1.0 0.0
            0.0 1.0 1.0
            1.0 0.0 0.0
            1.0 0.0 1.0
            1.0 1.0 0.0
            1.0 1.0 1.0
            """

            let parsed = try assertNotNil(FilmLUTEngine.parseCubeFile(cubeText))
            try assertEqual(parsed.dimension, 2)
            try assertEqual(parsed.data.count, 2 * 2 * 2 * 4 * MemoryLayout<Float>.stride)

            let customID = "test_swap_rb_cube"
            FilmLUTEngine.registerCustomLUT(id: customID, dimension: parsed.dimension, data: parsed.data)

            let redCI = CIImage(cgImage: makeSolidCGImage(width: 64, height: 64, r: 225, g: 30, b: 30))
            var recipe = ColorRecipe.identity
            recipe.film.lutID = customID
            recipe.film.lutIntensity = 1.0

            let swapped = engine.renderPreview(ciImage: redCI, recipe: recipe)
            let stats = sampleRegionStats(engine: engine, of: swapped)
            try assertGreaterThan(stats.meanB, stats.meanR + 0.50)

            try assertNil(FilmLUTEngine.parseCubeFile("LUT_1D_SIZE 16\n0 0 0"))
            try assertNil(FilmLUTEngine.parseCubeFile("LUT_3D_SIZE 2\n0 0 0\n1 1 1"))
            try assertNil(FilmLUTEngine.parseCubeFile("not a cube file"))
        }

        // 25. Perceptual Contrast Preserves Shadows & Pure Black
        runner.run("GradingEngineTests.testPerceptualContrastPreservesShadowsAndPureBlack") {
            let gray20 = CIImage(cgImage: makeSolidCGImage(width: 64, height: 64, r: 51, g: 51, b: 51))
            let pureBlack = CIImage(cgImage: makeSolidCGImage(width: 64, height: 64, r: 0, g: 0, b: 0))
            let gray75 = CIImage(cgImage: makeSolidCGImage(width: 64, height: 64, r: 191, g: 191, b: 191))

            var highContrast = ColorRecipe.identity
            highContrast.global.contrast = 1.15
            let hcShadow = sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: gray20, recipe: highContrast))
            let hcHighlight = sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: gray75, recipe: highContrast))
            try assertGreaterThan(hcShadow.meanLuma, 0.10)
            try assertGreaterThan(hcHighlight.meanLuma - hcShadow.meanLuma, 0.56)

            var lowContrast = ColorRecipe.identity
            lowContrast.global.contrast = 0.95
            let lcBlack = sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: pureBlack, recipe: lowContrast))
            try assertLessThan(lcBlack.meanLuma, 0.02)
        }

        // 26. Perceptual Zero-Mean Film Grain Preserves Gray50 & Avoids Harsh Static
        runner.run("GradingEngineTests.testPerceptualFilmGrainPreservesMidtoneAndAvoidsHarshStatic") {
            let midGray = CIImage(cgImage: makeSolidCGImage(width: 128, height: 128, r: 128, g: 128, b: 128))
            let baseStats = sampleRegionStats(engine: engine, of: midGray)

            var recipe = ColorRecipe.identity
            recipe.film.grainAmount = 0.20
            recipe.film.grainSize = 1.0
            let out = engine.renderPreview(ciImage: midGray, recipe: recipe)
            let outStats = sampleRegionStats(engine: engine, of: out)

            try assertEqual(outStats.meanLuma, baseStats.meanLuma, accuracy: 0.008)
            try assertGreaterThan(outStats.lumaStdDev, 0.004)
            try assertLessThan(outStats.lumaStdDev, 0.032)
        }

        // 27. Specular-Only Halation Ignores Beige Wall & Glows on Specular Lights
        runner.run("GradingEngineTests.testHalationIgnoresBeigeWallAndGlowsOnSpecularLights") {
            let width = 160
            let height = 160
            let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    let idx = (y * width + x) * 4
                    if x < width / 2 {
                        pixels[idx] = 224; pixels[idx + 1] = 214; pixels[idx + 2] = 194; pixels[idx + 3] = 255
                    } else {
                        pixels[idx] = 13; pixels[idx + 1] = 13; pixels[idx + 2] = 13; pixels[idx + 3] = 255
                    }
                }
            }
            let provider = CGDataProvider(data: Data(pixels) as CFData)!
            let wallDoorCG = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )!
            let wallDoorCI = CIImage(cgImage: wallDoorCG)
            let doorwayEdge = CGRect(x: 82, y: 40, width: 14, height: 80)
            let baseDoorway = sampleRegionStats(engine: engine, of: wallDoorCI, rect: doorwayEdge)

            var halationRecipe = ColorRecipe.identity
            halationRecipe.film.halationAmount = 0.30
            let outWallDoor = engine.renderPreview(ciImage: wallDoorCI, recipe: halationRecipe)
            let gradedDoorway = sampleRegionStats(engine: engine, of: outWallDoor, rect: doorwayEdge)
            try assertLessThan(gradedDoorway.meanR - baseDoorway.meanR, 0.01)

            let specularCI = CIImage(cgImage: makeBrightSquareOnDarkCGImage(width: 160, height: 160, squareSize: 40))
            let tightHalo = CGRect(x: 101, y: 70, width: 8, height: 20)
            let baseSpecHalo = sampleRegionStats(engine: engine, of: specularCI, rect: tightHalo)
            let outSpec = engine.renderPreview(ciImage: specularCI, recipe: halationRecipe)
            let gradedSpecHalo = sampleRegionStats(engine: engine, of: outSpec, rect: tightHalo)
            try assertGreaterThan(gradedSpecHalo.meanR, baseSpecHalo.meanR + 0.02)
            try assertGreaterThan(gradedSpecHalo.meanR, gradedSpecHalo.meanB + 0.015)
        }

        // 28. .cube DOMAIN Non-Rescaling, 65³ -> 33³ Trilinear Downsample & CineStill Clean Black/White Anchors
        runner.run("GradingEngineTests.testCubeDomainNonRescalingAnd65DownsampleAndCleanAnchors") {
            let domainCube = """
            TITLE "DomainIdentity"
            DOMAIN_MIN -0.1 -0.1 -0.1
            DOMAIN_MAX 1.5 1.5 1.5
            LUT_3D_SIZE 2

            0.0 0.0 0.0
            1.0 0.0 0.0
            0.0 1.0 0.0
            1.0 1.0 0.0
            0.0 0.0 1.0
            1.0 0.0 1.0
            0.0 1.0 1.0
            1.0 1.0 1.0
            """
            let parsedDomain = try assertNotNil(FilmLUTEngine.parseCubeFile(domainCube))
            try assertEqual(parsedDomain.dimension, 2)
            let domainFloats: [Float] = parsedDomain.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            try assertEqual(domainFloats[0], 0.0, accuracy: 0.001)
            try assertEqual(domainFloats[1], 0.0, accuracy: 0.001)
            try assertEqual(domainFloats[2], 0.0, accuracy: 0.001)
            let last = 7 * 4
            try assertEqual(domainFloats[last], 1.0, accuracy: 0.001)
            try assertEqual(domainFloats[last + 1], 1.0, accuracy: 0.001)
            try assertEqual(domainFloats[last + 2], 1.0, accuracy: 0.001)

            var lines: [String] = ["LUT_3D_SIZE 65"]
            lines.reserveCapacity(65 * 65 * 65 + 1)
            for b in 0..<65 {
                let bf = Double(b) / 64.0
                for g in 0..<65 {
                    let gf = Double(g) / 64.0
                    for r in 0..<65 {
                        let rf = Double(r) / 64.0
                        lines.append("\(bf) \(gf) \(rf)")
                    }
                }
            }
            let parsed65 = try assertNotNil(FilmLUTEngine.parseCubeFile(lines.joined(separator: "\n")))
            try assertEqual(parsed65.dimension, 33)
            try assertEqual(parsed65.data.count, 33 * 33 * 33 * 4 * MemoryLayout<Float>.stride)

            let redCI = CIImage(cgImage: makeSolidCGImage(width: 32, height: 32, r: 220, g: 30, b: 30))
            let swapped = FilmLUTEngine.applyCubeData(
                dimension: parsed65.dimension,
                data: parsed65.data,
                intensity: 1.0,
                to: redCI,
                extent: redCI.extent
            )
            let swappedStats = sampleRegionStats(engine: engine, of: swapped)
            try assertGreaterThan(swappedStats.meanB, swappedStats.meanR + 0.50)

            var cineRecipe = ColorRecipe.identity
            cineRecipe.film.lutID = BuiltInFilmLUT.cinestill800T.rawValue
            cineRecipe.film.lutIntensity = 1.0
            let pureBlack = CIImage(cgImage: makeSolidCGImage(width: 32, height: 32, r: 0, g: 0, b: 0))
            let pureWhite = CIImage(cgImage: makeSolidCGImage(width: 32, height: 32, r: 255, g: 255, b: 255))
            let cineBlack = sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: pureBlack, recipe: cineRecipe))
            let cineWhite = sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: pureWhite, recipe: cineRecipe))
            try assertLessThan(cineBlack.meanLuma, 0.01)
            try assertGreaterThan(cineWhite.meanLuma, 0.96)
            try assertEqual(cineWhite.meanR, cineWhite.meanB, accuracy: 0.02)
        }

        // 29. Pixel-Verified Portrait-Lock-Immune Upright AI Rotation
        runner.run("GradingEngineTests.testOrientPortraitFrameForAIPixelVerified") {
            let width = 120
            let height = 160
            let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    let idx = (y * width + x) * 4
                    if y < 20 && x < 100 {
                        pixels[idx] = 20; pixels[idx + 1] = 40; pixels[idx + 2] = 240; pixels[idx + 3] = 255
                    } else if x >= 100 && y >= 20 {
                        pixels[idx] = 240; pixels[idx + 1] = 20; pixels[idx + 2] = 20; pixels[idx + 3] = 255
                    } else {
                        pixels[idx] = 128; pixels[idx + 1] = 128; pixels[idx + 2] = 128; pixels[idx + 3] = 255
                    }
                }
            }
            let provider = CGDataProvider(data: Data(pixels) as CFData)!
            let cg = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )!
            let portraitCI = CIImage(cgImage: cg)

            let outPortrait = GradingEngine.orientPortraitFrameForAI(portraitCI, physicalOrientation: .portrait)
            try assertEqual(outPortrait.extent, CGRect(x: 0, y: 0, width: 120, height: 160))

            let outLR = GradingEngine.orientPortraitFrameForAI(portraitCI, physicalOrientation: .landscapeRight)
            try assertEqual(outLR.extent, CGRect(x: 0, y: 0, width: 160, height: 120))
            let lrTop = sampleRegionStats(engine: engine, of: outLR, rect: CGRect(x: 30, y: 104, width: 100, height: 12))
            let lrLeft = sampleRegionStats(engine: engine, of: outLR, rect: CGRect(x: 4, y: 20, width: 12, height: 70))
            try assertGreaterThan(lrTop.meanR, 0.80, "LandscapeRight must put portrait right (RED) at visual TOP")
            try assertLessThan(lrTop.meanB, 0.20)
            try assertGreaterThan(lrLeft.meanB, 0.80, "LandscapeRight must put portrait top (BLUE) at visual LEFT")
            try assertLessThan(lrLeft.meanR, 0.20)

            let outLL = GradingEngine.orientPortraitFrameForAI(portraitCI, physicalOrientation: .landscapeLeft)
            try assertEqual(outLL.extent, CGRect(x: 0, y: 0, width: 160, height: 120))
            let llRight = sampleRegionStats(engine: engine, of: outLL, rect: CGRect(x: 144, y: 20, width: 12, height: 70))
            let llBottom = sampleRegionStats(engine: engine, of: outLL, rect: CGRect(x: 30, y: 4, width: 100, height: 12))
            try assertGreaterThan(llRight.meanB, 0.80, "LandscapeLeft must put portrait top (BLUE) at visual RIGHT")
            try assertLessThan(llRight.meanR, 0.20)
            try assertGreaterThan(llBottom.meanR, 0.80, "LandscapeLeft must put portrait right (RED) at visual BOTTOM")
            try assertLessThan(llBottom.meanB, 0.20)
        }

        // 30. Prewarm Built-In LUTs & Pre-Baked Tiled Grain 100-Frame Stability
        runner.run("GradingEngineTests.testPrewarmBuiltInLUTsAndTiledGrain100FrameStability") {
            engine.prewarmBuiltInLUTs()
            for lut in BuiltInFilmLUT.allCases {
                _ = try assertNotNil(FilmLUTEngine.cubeData(for: lut.rawValue))
            }

            let fujiRecipe = UserPresetDTO.builtInPresets[1].recipe
            let frameCI = CIImage(cgImage: makeSolidCGImage(width: 240, height: 320, r: 128, g: 128, b: 128))
            for frame in 0..<100 {
                let out = engine.renderPreview(
                    ciImage: frameCI,
                    recipe: fujiRecipe,
                    applyGeometry: false,
                    frameSeed: frame
                )
                try assertEqual(out.extent, frameCI.extent)
                if frame == 0 || frame == 99 {
                    let cg = try engine.createCGImage(from: out)
                    try assertEqual(cg.width, 240)
                    try assertEqual(cg.height, 320)
                }
            }
        }

        // 31. Visual Subject Annotation (Portrait 384×512, Landscape 512×384 & .landscapeRight End-to-End)
        runner.run("GradingEngineTests.testAnnotateSubjectSelectionPortraitLandscapeAndLandscapeRightEndToEnd") {
            let portraitBase = CIImage(cgImage: makeSolidCGImage(width: 384, height: 512, r: 90, g: 110, b: 140))
            let portraitBox = NormalizedRect(x: 0.20, y: 0.15, w: 0.40, h: 0.30)
            let portraitSelection = UserSubjectSelection(
                name: "测试主角",
                normalizedBox: portraitBox,
                mode: .candidateTap
            )
            let annotatedPortrait = GradingEngine.annotateSubjectSelection(on: portraitBase, selection: portraitSelection)
            try assertEqual(annotatedPortrait.extent, portraitBase.extent)

            let pTopBorder = sampleRegionStats(engine: engine, of: annotatedPortrait, rect: CGRect(x: 100, y: 434, width: 100, height: 3))
            try assertGreaterThan(pTopBorder.meanR, 0.85)
            try assertGreaterThan(pTopBorder.meanG, 0.62)
            try assertLessThan(pTopBorder.meanB, 0.28)

            let pBottomBorder = sampleRegionStats(engine: engine, of: annotatedPortrait, rect: CGRect(x: 100, y: 280, width: 100, height: 3))
            try assertGreaterThan(pBottomBorder.meanR, 0.85)
            try assertGreaterThan(pBottomBorder.meanG, 0.62)
            try assertLessThan(pBottomBorder.meanB, 0.28)

            let pCorner = sampleRegionStats(engine: engine, of: annotatedPortrait, rect: CGRect(x: 10, y: 10, width: 32, height: 32))
            try assertGreaterThan(pCorner.meanB, pCorner.meanR + 0.12)

            let landscapeBase = CIImage(cgImage: makeSolidCGImage(width: 512, height: 384, r: 80, g: 120, b: 100))
            let landscapeBox = NormalizedRect(x: 0.50, y: 0.55, w: 0.35, h: 0.30)
            let annotatedLandscape = GradingEngine.annotateSubjectSelection(
                on: landscapeBase,
                selection: UserSubjectSelection(name: "右侧主角", normalizedBox: landscapeBox, mode: .screenTap)
            )
            try assertEqual(annotatedLandscape.extent, landscapeBase.extent)
            let lTopBorder = sampleRegionStats(engine: engine, of: annotatedLandscape, rect: CGRect(x: 280, y: 171, width: 120, height: 3))
            try assertGreaterThan(lTopBorder.meanR, 0.85)
            try assertGreaterThan(lTopBorder.meanG, 0.62)
            try assertLessThan(lTopBorder.meanB, 0.28)

            let pW = 384, pH = 512
            let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
            var pixels = [UInt8](repeating: 0, count: pW * pH * 4)
            for y in 0..<pH {
                let normY = Double(y) / Double(pH)
                for x in 0..<pW {
                    let normX = Double(x) / Double(pW)
                    let idx = (y * pW + x) * 4
                    if normX >= 0.80 && normX <= 0.96 && normY >= 0.20 && normY <= 0.80 {
                        pixels[idx] = 235; pixels[idx + 1] = 30; pixels[idx + 2] = 30; pixels[idx + 3] = 255
                    } else {
                        pixels[idx] = 96; pixels[idx + 1] = 104; pixels[idx + 2] = 112; pixels[idx + 3] = 255
                    }
                }
            }
            let provider = CGDataProvider(data: Data(pixels) as CFData)!
            let stripPortraitCG = CGImage(
                width: pW,
                height: pH,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: pW * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )!
            let stripPortraitCI = CIImage(cgImage: stripPortraitCG)

            let portraitStripBox = NormalizedRect(x: 0.80, y: 0.20, w: 0.16, h: 0.60)
            let uprightStripBox = MotionMath.portraitNormalizedRectToUpright(portraitStripBox, orientation: .landscapeRight)
            let uprightLR = GradingEngine.orientPortraitFrameForAI(stripPortraitCI, physicalOrientation: .landscapeRight)
            try assertEqual(uprightLR.extent, CGRect(x: 0, y: 0, width: 512, height: 384))

            let annotatedLR = GradingEngine.annotateSubjectSelection(
                on: uprightLR,
                selection: UserSubjectSelection(name: "红色横条", normalizedBox: uprightStripBox, mode: .freehandLasso)
            )
            try assertEqual(annotatedLR.extent, uprightLR.extent)

            let lrTopGold = sampleRegionStats(engine: engine, of: annotatedLR, rect: CGRect(x: 140, y: 367, width: 220, height: 3))
            let lrBottomGold = sampleRegionStats(engine: engine, of: annotatedLR, rect: CGRect(x: 140, y: 306, width: 220, height: 3))
            let lrRedInterior = sampleRegionStats(engine: engine, of: annotatedLR, rect: CGRect(x: 140, y: 322, width: 80, height: 30))
            try assertGreaterThan(lrTopGold.meanR, 0.85)
            try assertGreaterThan(lrTopGold.meanG, 0.62)
            try assertLessThan(lrTopGold.meanB, 0.28)
            try assertGreaterThan(lrBottomGold.meanR, 0.85)
            try assertGreaterThan(lrBottomGold.meanG, 0.62)
            try assertLessThan(lrBottomGold.meanB, 0.28)
            try assertGreaterThan(lrRedInterior.meanR, 0.80)
            try assertLessThan(lrRedInterior.meanG, 0.22)
            try assertLessThan(lrRedInterior.meanB, 0.22)
        }

        // 32. V3.0 Look DNA 33×33×33 3D LUT Compiler (HK Neon, Warm Portrait + Skin Protection, High-Contrast Mono)
        runner.run("GradingEngineTests.testFilmDNACompilerThreeDistinctStocksSkinProtectionMonochromeAndDeterminism") {
            let chart = CIImage(cgImage: makeMacbethChartCGImage())
            let origPatches = (0..<8).map { sampleRegionStats(engine: engine, of: chart, rect: macbethPatchRect(index: $0)) }

            let hkDNA = FilmDNARecipe(
                id: "test_hk_neon_800t",
                name: "深宵便利店 800T",
                usageNote: "雨夜街拍与霓虹灯牌",
                redBand: FilmDNAColorBand(hueShiftDegrees: -6, saturationDelta: 0.15, luminanceDelta: 0.0),
                orangeBand: FilmDNAColorBand(hueShiftDegrees: 4, saturationDelta: 0.18, luminanceDelta: 0.04),
                yellowBand: FilmDNAColorBand(hueShiftDegrees: -8, saturationDelta: 0.10, luminanceDelta: 0.0),
                greenBand: FilmDNAColorBand(hueShiftDegrees: 28, saturationDelta: 0.12, luminanceDelta: -0.06),
                cyanBand: FilmDNAColorBand(hueShiftDegrees: -6, saturationDelta: 0.20, luminanceDelta: -0.04),
                blueBand: FilmDNAColorBand(hueShiftDegrees: -18, saturationDelta: 0.16, luminanceDelta: -0.06),
                skinProtection: 0.78,
                contrast: 1.18,
                pivot: 0.45,
                toeLift: 0.012,
                shoulderRoll: 0.12,
                isMonochrome: false,
                shadowTintHue: 195,
                shadowTintSat: 0.36,
                highlightTintHue: 36,
                highlightTintSat: 0.34,
                halation: 0.0,
                grain: 0.0,
                vignette: 0.0
            )

            let portraitDNA = FilmDNARecipe(
                id: "test_warm_portrait_dna",
                name: "午后奶油人像",
                usageNote: "自然光人像与柔焦皮肤",
                orangeBand: FilmDNAColorBand(hueShiftDegrees: 30, saturationDelta: 0.55, luminanceDelta: 0.0),
                greenBand: FilmDNAColorBand(hueShiftDegrees: -28, saturationDelta: -0.50, luminanceDelta: -0.08),
                cyanBand: FilmDNAColorBand(hueShiftDegrees: -20, saturationDelta: -0.30, luminanceDelta: 0.05),
                blueBand: FilmDNAColorBand(hueShiftDegrees: -25, saturationDelta: -0.40, luminanceDelta: 0.06),
                skinProtection: 0.85,
                contrast: 0.96,
                pivot: 0.44,
                toeLift: 0.045,
                shoulderRoll: 0.15,
                isMonochrome: false,
                shadowTintHue: 205,
                shadowTintSat: 0.12,
                highlightTintHue: 40,
                highlightTintSat: 0.18,
                halation: 0.0,
                grain: 0.0,
                vignette: 0.0
            )
            var unprotectedPortraitDNA = portraitDNA
            unprotectedPortraitDNA.id = "test_unprotected_portrait_dna"
            unprotectedPortraitDNA.lutID = "dna_test_unprotected_portrait_dna"
            unprotectedPortraitDNA.skinProtection = 0.0

            let monoDNA = FilmDNARecipe(
                id: "test_silver_mono_dna",
                name: "暗房银盐黑白",
                usageNote: "强烈明暗与建筑几何",
                blueBand: FilmDNAColorBand(hueShiftDegrees: 0, saturationDelta: 0, luminanceDelta: -0.25),
                skinProtection: 0.5,
                contrast: 1.36,
                pivot: 0.46,
                toeLift: 0.0,
                shoulderRoll: 0.05,
                isMonochrome: true,
                monochromeWeights: FilmDNASwatch(r: 0.45, g: 0.47, b: 0.08),
                shadowTintHue: 210,
                shadowTintSat: 0.30,
                highlightTintHue: 40,
                highlightTintSat: 0.30,
                halation: 0.25,
                grain: 0.0,
                vignette: 0.0
            )

            try assertFalse(FilmLUTEngine.isLUTRegistered(id: "dna_never_registered_\(UUID().uuidString)"))
            try assertTrue(FilmLUTEngine.isLUTRegistered(id: BuiltInFilmLUT.fujiClassicChrome.rawValue))

            let t0 = CFAbsoluteTimeGetCurrent()
            let firstCompile = FilmLUTEngine.compileFilmDNA(hkDNA)
            let compileMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            let secondCompile = FilmLUTEngine.compileFilmDNA(hkDNA)
            try assertEqual(firstCompile.dimension, 33)
            try assertEqual(firstCompile.data.count, 33 * 33 * 33 * 4 * MemoryLayout<Float>.stride)
            try assertEqual(firstCompile.data, secondCompile.data)
            try assertLessThan(compileMs, 250.0)

            let hkID = FilmLUTEngine.compileAndRegisterFilmDNA(hkDNA)
            let portraitID = FilmLUTEngine.compileAndRegisterFilmDNA(portraitDNA)
            let unprotectedID = FilmLUTEngine.compileAndRegisterFilmDNA(unprotectedPortraitDNA)
            let monoID = FilmLUTEngine.compileAndRegisterFilmDNA(monoDNA)
            try assertTrue(FilmLUTEngine.isLUTRegistered(id: hkID))
            try assertTrue(FilmLUTEngine.isLUTRegistered(id: portraitID))
            try assertTrue(FilmLUTEngine.isLUTRegistered(id: unprotectedID))
            try assertTrue(FilmLUTEngine.isLUTRegistered(id: monoID))

            func renderDNA(_ dna: FilmDNARecipe, useDirectToColorRecipe: Bool = false) throws -> [(r: Float, g: Float, b: Float, luma: Float)] {
                var recipe = dna.toColorRecipe()
                if !useDirectToColorRecipe {
                    recipe.film.lutIntensity = 1.0
                }
                let out = engine.renderPreview(ciImage: chart, recipe: recipe)
                try assertEqual(out.extent, chart.extent)
                let cg = try engine.createCGImage(from: out)
                try assertEqual(cg.width, Int(chart.extent.width))
                return (0..<8).map { idx in
                    let s = sampleRegionStats(engine: engine, of: out, rect: macbethPatchRect(index: idx))
                    return (s.meanR, s.meanG, s.meanB, s.meanLuma)
                }
            }

            let hkPatches = try renderDNA(hkDNA)
            let portraitPatches = try renderDNA(portraitDNA)
            let unprotectedPatches = try renderDNA(unprotectedPortraitDNA)
            let monoPatches = try renderDNA(monoDNA, useDirectToColorRecipe: true)

            // (a) HK Neon DNA: cyan shadows + warm amber highlights + non-crushed 0.20 gray
            try assertGreaterThan(hkPatches[1].b, hkPatches[1].r + 0.04)
            try assertGreaterThan(hkPatches[2].r, hkPatches[2].b + 0.04)
            let gray20 = CIImage(cgImage: makeSolidCGImage(width: 48, height: 48, r: 51, g: 51, b: 51))
            var hkRecipe = hkDNA.toColorRecipe()
            hkRecipe.film.lutIntensity = 1.0
            let hkGray20 = sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: gray20, recipe: hkRecipe))
            try assertGreaterThan(hkGray20.meanLuma, 0.10)

            // (b) Warm Portrait DNA: lifted matte toe + green shift + skinProtection preserves natural skin
            try assertGreaterThan(portraitPatches[0].luma, 0.035)
            let origGreenChroma = origPatches[3].meanG - max(origPatches[3].meanR, origPatches[3].meanB)
            let portGreenChroma = portraitPatches[3].g - max(portraitPatches[3].r, portraitPatches[3].b)
            try assertLessThan(portGreenChroma, origGreenChroma - 0.15)

            let skinDriftProtected = hypot(
                Double(portraitPatches[6].r - origPatches[6].meanR),
                hypot(Double(portraitPatches[6].g - origPatches[6].meanG), Double(portraitPatches[6].b - origPatches[6].meanB))
            )
            let skinDriftUnprotected = hypot(
                Double(unprotectedPatches[6].r - origPatches[6].meanR),
                hypot(Double(unprotectedPatches[6].g - origPatches[6].meanG), Double(unprotectedPatches[6].b - origPatches[6].meanB))
            )
            try assertLessThan(skinDriftProtected, skinDriftUnprotected - 0.03)

            // (c) High-Contrast Monochrome DNA: |R-G| < 0.01 && |G-B| < 0.01 across ALL 8 patches + rich contrast
            for k in 0..<8 {
                try assertEqual(monoPatches[k].r, monoPatches[k].g, accuracy: 0.01)
                try assertEqual(monoPatches[k].g, monoPatches[k].b, accuracy: 0.01)
            }
            let origSpread = origPatches[2].meanLuma - origPatches[1].meanLuma
            let monoSpread = monoPatches[2].luma - monoPatches[1].luma
            try assertGreaterThan(monoSpread, origSpread + 0.05)
            try assertGreaterThan(monoPatches[4].luma, monoPatches[5].luma + 0.15)

            // All 3 compiled DNA looks must be radically distinct from each other
            let triples = [hkPatches, portraitPatches, monoPatches]
            for i in 0..<triples.count {
                for j in (i + 1)..<triples.count {
                    var distSum: Double = 0
                    for k in 0..<8 {
                        let dr = Double(triples[i][k].r - triples[j][k].r)
                        let dg = Double(triples[i][k].g - triples[j][k].g)
                        let db = Double(triples[i][k].b - triples[j][k].b)
                        distSum += sqrt(dr * dr + dg * dg + db * db)
                    }
                    try assertGreaterThan(distSum / 8.0, 0.08)
                }
            }

            // (d) QA Regression #211 #2: Non-warm (green) highlight split-tone respects skinProtection on lit faces
            let matrixGreenProtected = FilmDNARecipe(
                id: "test_matrix_green_protected",
                name: "黑客帝国绿调",
                skinProtection: 0.95,
                contrast: 1.08,
                pivot: 0.45,
                toeLift: 0.015,
                shoulderRoll: 0.10,
                isMonochrome: false,
                shadowTintHue: 155,
                shadowTintSat: 0.32,
                highlightTintHue: 140,
                highlightTintSat: 0.38,
                halation: 0.0,
                grain: 0.0,
                vignette: 0.0
            )
            var matrixGreenUnprotected = matrixGreenProtected
            matrixGreenUnprotected.id = "test_matrix_green_unprotected"
            matrixGreenUnprotected.lutID = "dna_test_matrix_green_unprotected"
            matrixGreenUnprotected.skinProtection = 0.0

            FilmLUTEngine.compileAndRegisterFilmDNA(matrixGreenProtected)
            FilmLUTEngine.compileAndRegisterFilmDNA(matrixGreenUnprotected)
            let litSkin = CIImage(cgImage: makeSolidCGImage(width: 48, height: 48, r: 238, g: 192, b: 161))
            var mpRec = matrixGreenProtected.toColorRecipe(); mpRec.film.lutIntensity = 1.0
            var muRec = matrixGreenUnprotected.toColorRecipe(); muRec.film.lutIntensity = 1.0
            let protSkinStats = sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: litSkin, recipe: mpRec))
            let unprotSkinStats = sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: litSkin, recipe: muRec))
            try assertGreaterThan(protSkinStats.meanR - protSkinStats.meanG, (unprotSkinStats.meanR - unprotSkinStats.meanG) + 0.035)

            // (e) QA Regression #211 #3: Smooth toeLift across 0.014 -> 0.016 -> 0.020 without binary jump or zero-clipping
            let pureBlack = CIImage(cgImage: makeSolidCGImage(width: 32, height: 32, r: 0, g: 0, b: 0))
            func blackUnderToe(_ toe: Double, suffix: String) -> (r: Float, g: Float, b: Float) {
                var d = hkDNA
                d.id = "test_toe_\(suffix)"
                d.lutID = "dna_test_toe_\(suffix)"
                d.toeLift = toe
                FilmLUTEngine.compileAndRegisterFilmDNA(d)
                var rec = d.toColorRecipe(); rec.film.lutIntensity = 1.0
                let s = sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: pureBlack, recipe: rec))
                return (s.meanR, s.meanG, s.meanB)
            }
            let b014 = blackUnderToe(0.014, suffix: "014")
            let b016 = blackUnderToe(0.016, suffix: "016")
            let b020 = blackUnderToe(0.020, suffix: "020")
            try assertLessThan(abs((b016.b - b016.r) - (b014.b - b014.r)), 0.015)
            try assertGreaterThan(b020.r, 0.012)
            try assertLessThan(b020.b - b020.r, 0.015)
        }
    }

    // MARK: - Synthetic Fixture Helpers

    private static func makeSolidCGImage(
        width: Int,
        height: Int,
        r: UInt8,
        g: UInt8,
        b: UInt8,
        a: UInt8 = 255
    ) -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = r
            pixels[i + 1] = g
            pixels[i + 2] = b
            pixels[i + 3] = a
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )!
    }

    private static func makeHorizontalGradientCGImage(width: Int, height: Int) -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let v = UInt8(min(255, max(0, Int((Double(x) / Double(max(1, width - 1)) * 255.0).rounded()))))
                let idx = (y * width + x) * 4
                pixels[idx] = v
                pixels[idx + 1] = v
                pixels[idx + 2] = v
                pixels[idx + 3] = 255
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )!
    }

    private static func makeCheckerboardCGImage(width: Int, height: Int, tileSize: Int = 4) -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let isLight = ((x / tileSize) + (y / tileSize)) % 2 == 0
                let v: UInt8 = isLight ? 235 : 20
                let idx = (y * width + x) * 4
                pixels[idx] = v
                pixels[idx + 1] = v
                pixels[idx + 2] = v
                pixels[idx + 3] = 255
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )!
    }

    private static func makeBrightSquareOnDarkCGImage(width: Int, height: Int, squareSize: Int) -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let minX = (width - squareSize) / 2
        let maxX = minX + squareSize
        let minY = (height - squareSize) / 2
        let maxY = minY + squareSize

        for y in 0..<height {
            for x in 0..<width {
                let inside = x >= minX && x < maxX && y >= minY && y < maxY
                let v: UInt8 = inside ? 255 : 12
                let idx = (y * width + x) * 4
                pixels[idx] = v
                pixels[idx + 1] = v
                pixels[idx + 2] = v
                pixels[idx + 3] = 255
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )!
    }

    private static func makeLeftWhiteRightBlackMask(width: Int, height: Int) -> CIImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let midX = width / 2
        for y in 0..<height {
            for x in 0..<width {
                let v: UInt8 = x < midX ? 255 : 0
                let idx = (y * width + x) * 4
                pixels[idx] = v
                pixels[idx + 1] = v
                pixels[idx + 2] = v
                pixels[idx + 3] = 255
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let cg = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )!
        return CIImage(cgImage: cg)
    }

    private static func makeTopWhiteBottomBlackMask(width: Int, height: Int) -> CIImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let midY = height / 2
        for y in 0..<height {
            for x in 0..<width {
                let v: UInt8 = y < midY ? 255 : 0
                let idx = (y * width + x) * 4
                pixels[idx] = v
                pixels[idx + 1] = v
                pixels[idx + 2] = v
                pixels[idx + 3] = 255
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let cg = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )!
        return CIImage(cgImage: cg)
    }

    private static func makePixelBuffer(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            nil,
            &buffer
        )
        try assertEqual(status, kCVReturnSuccess)
        let pixelBuffer = try assertNotNil(buffer)
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        let base = CVPixelBufferGetBaseAddress(pixelBuffer)!.assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        for y in 0..<height {
            let row = base.advanced(by: y * bytesPerRow)
            for x in 0..<width {
                let p = row.advanced(by: x * 4)
                p[0] = b
                p[1] = g
                p[2] = r
                p[3] = 255
            }
        }
        return pixelBuffer
    }

    private static func makePortraitScenePixelBuffer(width: Int = 1080, height: Int = 1440) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            nil,
            &buffer
        )
        try assertEqual(status, kCVReturnSuccess)
        let pixelBuffer = try assertNotNil(buffer)
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        let base = CVPixelBufferGetBaseAddress(pixelBuffer)!.assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        for y in 0..<height {
            let row = base.advanced(by: y * bytesPerRow)
            let isBrightBand = y < height / 6
            let isDarkBand = y > (height * 5) / 6
            for x in 0..<width {
                let p = row.advanced(by: x * 4)
                if isBrightBand {
                    p[0] = 248; p[1] = 250; p[2] = 255; p[3] = 255
                } else if isDarkBand {
                    p[0] = 28; p[1] = 24; p[2] = 22; p[3] = 255
                } else {
                    p[0] = 95; p[1] = 140; p[2] = 210; p[3] = 255
                }
            }
        }
        return pixelBuffer
    }

    private static func renderFloatBuffer(engine: GradingEngine, of image: CIImage, rect: CGRect) -> [Float] {
        let bounds = rect.integral
        let w = max(1, Int(bounds.width))
        let h = max(1, Int(bounds.height))
        var rgba = [Float](repeating: 0, count: w * h * 4)
        rgba.withUnsafeMutableBytes { raw in
            engine.context.render(
                image,
                toBitmap: raw.baseAddress!,
                rowBytes: w * 4 * MemoryLayout<Float>.stride,
                bounds: bounds,
                format: .RGBAf,
                colorSpace: engine.outputColorSpace
            )
        }
        return rgba
    }

    private static func makeMacbethChartCGImage() -> CGImage {
        let patchW = 80
        let patchH = 80
        let width = patchW * 4
        let height = patchH * 2
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

        let topRowPatches: [(UInt8, UInt8, UInt8)] = [
            (0, 0, 0),
            (46, 46, 46),
            (218, 218, 218),
            (38, 216, 52),
        ]
        let bottomRowPatches: [(UInt8, UInt8, UInt8)] = [
            (224, 38, 38),
            (38, 92, 228),
            (210, 158, 128),
            (230, 198, 52),
        ]

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let rowPatches = (y < patchH) ? topRowPatches : bottomRowPatches
            for x in 0..<width {
                let col = min(3, x / patchW)
                let (r, g, b) = rowPatches[col]
                let idx = (y * width + x) * 4
                pixels[idx] = r
                pixels[idx + 1] = g
                pixels[idx + 2] = b
                pixels[idx + 3] = 255
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )!
    }

    private static func macbethPatchRect(index: Int) -> CGRect {
        let col = index % 4
        let ciRowY = index < 4 ? 80 : 0
        return CGRect(x: col * 80 + 16, y: ciRowY + 16, width: 48, height: 48)
    }

    private static func sampleRegionStats(
        engine: GradingEngine,
        of image: CIImage,
        rect: CGRect? = nil
    ) -> (meanR: Float, meanG: Float, meanB: Float, meanLuma: Float, lumaStdDev: Float, minAlpha: Float) {
        let bounds = (rect ?? image.extent).integral
        let w = max(1, Int(bounds.width))
        let h = max(1, Int(bounds.height))
        var rgba = [Float](repeating: 0, count: w * h * 4)
        rgba.withUnsafeMutableBytes { raw in
            engine.context.render(
                image,
                toBitmap: raw.baseAddress!,
                rowBytes: w * 4 * MemoryLayout<Float>.stride,
                bounds: bounds,
                format: .RGBAf,
                colorSpace: engine.outputColorSpace
            )
        }

        let count = w * h
        var sumR: Double = 0
        var sumG: Double = 0
        var sumB: Double = 0
        var sumL: Double = 0
        var lumas = [Double](repeating: 0, count: count)
        var minA: Float = 1.0

        for i in 0..<count {
            let r = Double(rgba[i * 4])
            let g = Double(rgba[i * 4 + 1])
            let b = Double(rgba[i * 4 + 2])
            let a = rgba[i * 4 + 3]
            let l = 0.22897456 * r + 0.69173852 * g + 0.07928691 * b
            sumR += r
            sumG += g
            sumB += b
            sumL += l
            lumas[i] = l
            if a < minA { minA = a }
        }

        let n = Double(count)
        let meanL = sumL / n
        var sqDiffSum: Double = 0
        for l in lumas {
            let d = l - meanL
            sqDiffSum += d * d
        }
        let stdDev = sqrt(sqDiffSum / n)

        return (
            meanR: Float(sumR / n),
            meanG: Float(sumG / n),
            meanB: Float(sumB / n),
            meanLuma: Float(meanL),
            lumaStdDev: Float(stdDev),
            minAlpha: minA
        )
    }
}
