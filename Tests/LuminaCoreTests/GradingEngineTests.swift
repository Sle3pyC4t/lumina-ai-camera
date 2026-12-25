import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import XCTest
@testable import LuminaCore

final class GradingEngineTests: XCTestCase {
    private var engine: GradingEngine!
    private var histogramAnalyzer: HistogramAnalyzer!

    override func setUp() {
        super.setUp()
        engine = GradingEngine()
        histogramAnalyzer = HistogramAnalyzer(ciContext: engine.context)
    }

    override func tearDown() {
        engine = nil
        histogramAnalyzer = nil
        super.tearDown()
    }

    // MARK: - Synthetic Fixture Helpers

    /// Creates a solid Display P3 `CGImage` with RGBA8 pixels.
    private func makeSolidCGImage(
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
        let data = Data(pixels)
        let provider = CGDataProvider(data: data as CFData)!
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

    /// Creates a horizontal 0...255 Display P3 grayscale gradient `CGImage`.
    private func makeHorizontalGradientCGImage(width: Int, height: Int) -> CGImage {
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

    /// Creates a checkerboard pattern (high spatial frequency) for blur/bokeh verification.
    private func makeCheckerboardCGImage(width: Int, height: Int, tileSize: Int = 4) -> CGImage {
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

    /// Creates a dark frame with a bright white square in the center (for halation glow testing).
    private func makeBrightSquareOnDarkCGImage(width: Int, height: Int, squareSize: Int) -> CGImage {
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

    /// Creates a vertical-split mask (left = 255 white, right = 0 black).
    private func makeLeftWhiteRightBlackMask(width: Int, height: Int) -> CIImage {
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

    /// Creates a horizontal-split mask (top half in Core Image coordinates = white, bottom = black).
    private func makeTopWhiteBottomBlackMask(width: Int, height: Int) -> CIImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let midY = height / 2
        // CGImage row 0 is top of image -> high Y in Core Image.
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

    private func makePixelBuffer(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            nil,
            &buffer
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let pixelBuffer = buffer!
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

    /// Renders a region of `CIImage` into Display P3 RGBAf floats and returns `(r, g, b, luma, variance)`.
    private func sampleRegionStats(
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

    // MARK: - 1. Identity Passthrough

    func testIdentityRecipePassthrough() {
        let cg = makeSolidCGImage(width: 128, height: 96, r: 120, g: 160, b: 200)
        let input = CIImage(cgImage: cg)
        let output = engine.renderPreview(ciImage: input, recipe: .identity)

        XCTAssertEqual(output.extent, input.extent)

        let inStats = sampleRegionStats(of: input)
        let outStats = sampleRegionStats(of: output)

        XCTAssertEqual(outStats.meanR, inStats.meanR, accuracy: 0.002)
        XCTAssertEqual(outStats.meanG, inStats.meanG, accuracy: 0.002)
        XCTAssertEqual(outStats.meanB, inStats.meanB, accuracy: 0.002)
    }

    // MARK: - 2. Global Exposure, White Balance & Saturation

    func testExposureBrighteningAndDarkening() {
        let cg = makeSolidCGImage(width: 96, height: 96, r: 128, g: 128, b: 128)
        let input = CIImage(cgImage: cg)
        let baseStats = sampleRegionStats(of: input)

        var brightRecipe = ColorRecipe.identity
        brightRecipe.global.exposure = 1.2
        let brightOut = engine.renderPreview(ciImage: input, recipe: brightRecipe)
        let brightStats = sampleRegionStats(of: brightOut)

        var darkRecipe = ColorRecipe.identity
        darkRecipe.global.exposure = -1.2
        let darkOut = engine.renderPreview(ciImage: input, recipe: darkRecipe)
        let darkStats = sampleRegionStats(of: darkOut)

        XCTAssertGreaterThan(brightStats.meanLuma, baseStats.meanLuma + 0.15)
        XCTAssertLessThan(darkStats.meanLuma, baseStats.meanLuma - 0.15)
    }

    func testWhiteBalanceWarmthAndCoolness() {
        let cg = makeSolidCGImage(width: 64, height: 64, r: 140, g: 140, b: 140)
        let input = CIImage(cgImage: cg)

        var warmRecipe = ColorRecipe.identity
        warmRecipe.global.temperatureDelta = 1500
        let warmStats = sampleRegionStats(of: engine.renderPreview(ciImage: input, recipe: warmRecipe))
        XCTAssertGreaterThan(warmStats.meanR, warmStats.meanB + 0.04, "Positive temperatureDelta should warm image (R > B)")

        var coolRecipe = ColorRecipe.identity
        coolRecipe.global.temperatureDelta = -1500
        let coolStats = sampleRegionStats(of: engine.renderPreview(ciImage: input, recipe: coolRecipe))
        XCTAssertGreaterThan(coolStats.meanB, coolStats.meanR + 0.04, "Negative temperatureDelta should cool image (B > R)")
    }

    func testMonochromeSaturation() {
        let cg = makeSolidCGImage(width: 64, height: 64, r: 220, g: 80, b: 60)
        let input = CIImage(cgImage: cg)

        var monoRecipe = ColorRecipe.identity
        monoRecipe.global.saturation = -1.0
        let stats = sampleRegionStats(of: engine.renderPreview(ciImage: input, recipe: monoRecipe))

        XCTAssertEqual(stats.meanR, stats.meanG, accuracy: 0.02)
        XCTAssertEqual(stats.meanG, stats.meanB, accuracy: 0.02)
    }

    // MARK: - 3. Split Tone Color Shift

    func testSplitToneShadowCoolAndHighlightWarmShift() {
        let darkCG = makeSolidCGImage(width: 64, height: 64, r: 52, g: 52, b: 52)
        let brightCG = makeSolidCGImage(width: 64, height: 64, r: 215, g: 215, b: 215)

        var recipe = ColorRecipe.identity
        recipe.splitTone = SplitToneAdjustments(
            shadowHue: 220,         // Cool cobalt blue shadows
            shadowSaturation: 0.75,
            highlightHue: 40,       // Warm golden amber highlights
            highlightSaturation: 0.75,
            balance: 0.0
        )

        let darkOut = engine.renderPreview(ciImage: CIImage(cgImage: darkCG), recipe: recipe)
        let darkStats = sampleRegionStats(of: darkOut)
        XCTAssertGreaterThan(
            darkStats.meanB,
            darkStats.meanR + 0.03,
            "Shadows with hue 220 should shift significantly toward blue (B > R)"
        )

        let brightOut = engine.renderPreview(ciImage: CIImage(cgImage: brightCG), recipe: recipe)
        let brightStats = sampleRegionStats(of: brightOut)
        XCTAssertGreaterThan(
            brightStats.meanR,
            brightStats.meanB + 0.05,
            "Highlights with hue 40 should shift significantly toward warm gold (R > B)"
        )
    }

    // MARK: - 4. Geometry: 16:9, 1:1, Straighten & Maximal Inscribed Crop

    func testGeometryAspectRatio16x9And1x1AndStraighten() {
        let cg = makeSolidCGImage(width: 400, height: 300, r: 200, g: 180, b: 160)
        let input = CIImage(cgImage: cg)

        // 16:9 crop without rotation -> 400 x 225
        var recipe16x9 = ColorRecipe.identity
        recipe16x9.geometry.aspectRatio = .ratio16x9
        let out16x9 = engine.renderPreview(ciImage: input, recipe: recipe16x9)
        XCTAssertEqual(out16x9.extent.origin, .zero)
        XCTAssertEqual(Double(out16x9.extent.width / out16x9.extent.height), 16.0 / 9.0, accuracy: 0.02)
        XCTAssertEqual(out16x9.extent.width, 400, accuracy: 1.0)
        XCTAssertEqual(out16x9.extent.height, 225, accuracy: 1.0)

        // 1:1 crop without rotation -> 300 x 300
        var recipe1x1 = ColorRecipe.identity
        recipe1x1.geometry.aspectRatio = .ratio1x1
        let out1x1 = engine.renderPreview(ciImage: input, recipe: recipe1x1)
        XCTAssertEqual(out1x1.extent.origin, .zero)
        XCTAssertEqual(out1x1.extent.width, 300, accuracy: 1.0)
        XCTAssertEqual(out1x1.extent.height, 300, accuracy: 1.0)

        // Straighten by -8 degrees + 16:9 + cropScale 0.90 + offset: must inscribe strictly with zero black corners
        var straightened = ColorRecipe.identity
        straightened.geometry = GeometryAdjustments(
            straightenDegrees: -8.0,
            aspectRatio: .ratio16x9,
            cropCenterOffset: NormalizedPoint(x: 0.05, y: -0.04),
            cropScale: 0.90
        )
        let outStraight = engine.renderPreview(ciImage: input, recipe: straightened)
        XCTAssertEqual(outStraight.extent.origin, .zero)
        XCTAssertLessThan(outStraight.extent.width, 400)
        XCTAssertGreaterThan(outStraight.extent.width, 200)
        XCTAssertEqual(Double(outStraight.extent.width / outStraight.extent.height), 16.0 / 9.0, accuracy: 0.03)

        // Verify all 4 corners have full opacity and zero black border triangles!
        let stats = sampleRegionStats(of: outStraight)
        XCTAssertEqual(stats.minAlpha, 1.0, accuracy: 0.01)
        XCTAssertGreaterThan(stats.meanLuma, 0.55)
    }

    // MARK: - 5. Film Grain, Halation & Vignette

    func testFilmGrainAddsLuminanceVarianceWithoutCrash() {
        let cg = makeSolidCGImage(width: 128, height: 128, r: 128, g: 128, b: 128)
        let input = CIImage(cgImage: cg)
        let baseStats = sampleRegionStats(of: input)
        XCTAssertLessThan(baseStats.lumaStdDev, 0.005)

        var recipe = ColorRecipe.identity
        recipe.film.grainAmount = 0.7
        recipe.film.grainSize = 1.4
        let out = engine.renderPreview(ciImage: input, recipe: recipe)
        let outStats = sampleRegionStats(of: out)

        XCTAssertEqual(out.extent, input.extent)
        XCTAssertGreaterThan(outStats.lumaStdDev, 0.025, "Film grain must introduce visible per-pixel variation")
        XCTAssertLessThan(outStats.lumaStdDev, 0.18, "Film grain should stay organic without clipping wildly")
        XCTAssertEqual(outStats.meanLuma, baseStats.meanLuma, accuracy: 0.04, "Film grain should preserve midtone exposure")
    }

    func testFilmCurveBlacksWhitesAndErrorHandling() {
        let darkCG = makeSolidCGImage(width: 64, height: 64, r: 45, g: 45, b: 45)
        let darkCI = CIImage(cgImage: darkCG)
        let baseDark = sampleRegionStats(of: darkCI)

        var lifted = ColorRecipe.identity
        lifted.global.blacks = 0.4
        let liftedStats = sampleRegionStats(of: engine.renderPreview(ciImage: darkCI, recipe: lifted))
        XCTAssertGreaterThan(liftedStats.meanLuma, baseDark.meanLuma + 0.04)

        var crushed = ColorRecipe.identity
        crushed.global.blacks = -0.4
        let crushedStats = sampleRegionStats(of: engine.renderPreview(ciImage: darkCI, recipe: crushed))
        XCTAssertLessThan(crushedStats.meanLuma, baseDark.meanLuma - 0.04)

        // Corrupted data should throw GradingError.failedToDecodeImage for both RAW and HEIF paths
        let bogusData = Data("not-an-image".utf8)
        XCTAssertThrowsError(try engine.renderPhoto(imageData: bogusData, isRAW: true, recipe: .identity))
        XCTAssertThrowsError(try engine.renderPhoto(imageData: bogusData, isRAW: false, recipe: .identity))
    }

    func testHalationCreatesWarmRedBloomAroundBrightHighlight() {
        let cg = makeBrightSquareOnDarkCGImage(width: 160, height: 160, squareSize: 40)
        let input = CIImage(cgImage: cg)

        // Sample the dark halo band immediately outside the white square (square is x: 60..<100, y: 60..<100).
        let haloBand = CGRect(x: 102, y: 70, width: 12, height: 20)
        let baseHalo = sampleRegionStats(of: input, rect: haloBand)

        var recipe = ColorRecipe.identity
        recipe.film.halationAmount = 0.85
        let out = engine.renderPreview(ciImage: input, recipe: recipe)
        let halationHalo = sampleRegionStats(of: out, rect: haloBand)

        XCTAssertEqual(out.extent, input.extent)
        XCTAssertGreaterThan(
            halationHalo.meanR,
            baseHalo.meanR + 0.04,
            "Halation should bloom red light outside bright highlight boundary"
        )
        XCTAssertGreaterThan(
            halationHalo.meanR,
            halationHalo.meanB + 0.03,
            "Halation glow must be warm crimson/orange (R > B)"
        )

        // Far dark corner should stay virtually unaffected by halation
        let farCornerBase = sampleRegionStats(of: input, rect: CGRect(x: 0, y: 0, width: 16, height: 16))
        let farCornerOut = sampleRegionStats(of: out, rect: CGRect(x: 0, y: 0, width: 16, height: 16))
        XCTAssertEqual(farCornerOut.meanLuma, farCornerBase.meanLuma, accuracy: 0.02)
    }

    func testVignetteDarkensCornersRelativeToCenter() {
        let cg = makeSolidCGImage(width: 160, height: 160, r: 160, g: 160, b: 160)
        let input = CIImage(cgImage: cg)

        var recipe = ColorRecipe.identity
        recipe.film.vignetteIntensity = 0.85
        let out = engine.renderPreview(ciImage: input, recipe: recipe)

        let centerStats = sampleRegionStats(of: out, rect: CGRect(x: 64, y: 64, width: 32, height: 32))
        let cornerStats = sampleRegionStats(of: out, rect: CGRect(x: 0, y: 0, width: 20, height: 20))

        XCTAssertGreaterThan(centerStats.meanLuma, cornerStats.meanLuma + 0.08)
    }

    // MARK: - 6. Local Mask Compositing (Subject / Background / Sky)

    func testLocalMaskCompositingSubjectBackgroundAndSky() {
        let cg = makeSolidCGImage(width: 160, height: 160, r: 128, g: 128, b: 128)
        let input = CIImage(cgImage: cg)

        // Left half = subject (white), Right half = background (black)
        let rawSubjectMask = makeLeftWhiteRightBlackMask(width: 160, height: 160)
        let featheredSubject = VisionMaskEngine.featherMask(rawSubjectMask, toExtent: input.extent, radius: 2.0)
        let skyMask = makeTopWhiteBottomBlackMask(width: 160, height: 160)
        let masks = SemanticMasks(subjectMask: featheredSubject, skyMask: skyMask)

        var recipe = ColorRecipe.identity
        recipe.local.subjectExposure = 1.0
        recipe.local.subjectWarmth = 1000
        recipe.local.backgroundExposure = -1.0

        let out = engine.renderPreview(ciImage: input, recipe: recipe, masks: masks)

        let leftSubject = sampleRegionStats(of: out, rect: CGRect(x: 10, y: 40, width: 45, height: 80))
        let rightBackground = sampleRegionStats(of: out, rect: CGRect(x: 105, y: 40, width: 45, height: 80))

        XCTAssertGreaterThan(
            leftSubject.meanLuma,
            rightBackground.meanLuma + 0.25,
            "Subject side must be substantially brighter than darkened background side"
        )
        XCTAssertGreaterThan(
            leftSubject.meanR,
            leftSubject.meanB + 0.02,
            "Subject warmth should warm only the subject region"
        )

        // Verify Sky mask independently darkens top half while leaving bottom half unchanged.
        var skyRecipe = ColorRecipe.identity
        skyRecipe.local.skyExposure = -1.2
        let skyOut = engine.renderPreview(ciImage: input, recipe: skyRecipe, masks: masks)
        let topSky = sampleRegionStats(of: skyOut, rect: CGRect(x: 30, y: 110, width: 100, height: 40))
        let bottomGround = sampleRegionStats(of: skyOut, rect: CGRect(x: 30, y: 10, width: 100, height: 40))

        XCTAssertLessThan(topSky.meanLuma, bottomGround.meanLuma - 0.15)

        // Verify local masks stay aligned when combined with geometry crop + straighten
        var croppedLocal = ColorRecipe.identity
        croppedLocal.geometry.aspectRatio = .ratio16x9
        croppedLocal.geometry.straightenDegrees = -3.0
        croppedLocal.local.subjectExposure = 1.0
        croppedLocal.local.backgroundExposure = -1.0
        let croppedOut = engine.renderPreview(ciImage: input, recipe: croppedLocal, masks: masks)
        let w = croppedOut.extent.width
        let h = croppedOut.extent.height
        let croppedLeft = sampleRegionStats(of: croppedOut, rect: CGRect(x: 6, y: h * 0.25, width: w * 0.30, height: h * 0.50))
        let croppedRight = sampleRegionStats(of: croppedOut, rect: CGRect(x: w * 0.65, y: h * 0.25, width: w * 0.30, height: h * 0.50))
        XCTAssertGreaterThan(croppedLeft.meanLuma, croppedRight.meanLuma + 0.20, "Aligned subject mask must remain on left after straighten + 16:9 crop")
    }

    // MARK: - 7. Virtual Bokeh (`CIMaskedVariableBlur`)

    func testVirtualBokehBlursBackgroundWhileKeepingSubjectSharp() {
        let checkerboard = makeCheckerboardCGImage(width: 160, height: 160, tileSize: 4)
        let input = CIImage(cgImage: checkerboard)

        // Subject on left (white -> backgroundMask is black = 0 blur), Background on right (black -> backgroundMask is white = full blur)
        let subjectMask = makeLeftWhiteRightBlackMask(width: 160, height: 160)
        let masks = SemanticMasks(subjectMask: subjectMask)

        var recipe = ColorRecipe.identity
        recipe.local.backgroundBlurRadius = 10.0

        let out = engine.renderPreview(ciImage: input, recipe: recipe, masks: masks)

        let subjectRegion = sampleRegionStats(of: out, rect: CGRect(x: 12, y: 20, width: 48, height: 120))
        let blurredBackground = sampleRegionStats(of: out, rect: CGRect(x: 100, y: 20, width: 48, height: 120))

        // Sharp checkerboard has very high stdDev (~0.40); heavily blurred checkerboard collapses toward mid-gray!
        XCTAssertGreaterThan(subjectRegion.lumaStdDev, 0.25, "Subject should retain crisp edge contrast")
        XCTAssertLessThan(blurredBackground.lumaStdDev, 0.12, "Background should be strongly smoothed by CIMaskedVariableBlur")
        XCTAssertGreaterThan(subjectRegion.lumaStdDev, blurredBackground.lumaStdDev * 2.5)

        // Also verify virtualApertureBlurRadius drives depthMap bokeh even with identity recipe.
        let depthMap = VisionMaskEngine.invertMask(subjectMask, extent: input.extent)
        let virtualBokehRadius = GradingEngine.virtualBlurRadius(forTargetAperture: 1.4, physicalAperture: 2.8)
        XCTAssertGreaterThan(virtualBokehRadius, 4.0)

        let virtualOut = engine.renderPreview(
            ciImage: input,
            recipe: .identity,
            masks: nil,
            depthMap: depthMap,
            virtualApertureBlurRadius: virtualBokehRadius
        )
        let virtualBg = sampleRegionStats(of: virtualOut, rect: CGRect(x: 100, y: 20, width: 48, height: 120))
        XCTAssertLessThan(virtualBg.lumaStdDev, 0.15)
    }

    // MARK: - 8. Full-Resolution Photo Decode, Export Formats, Display P3 & Metadata Preservation

    func testPhotoRenderAndExportPreservesMetadataAndDisplayP3() throws {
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

        // Verify JPEG, PNG, and HEIC export paths
        let exportedJPEG = try engine.renderAndExport(
            imageData: inputJPEG,
            isRAW: false,
            recipe: recipe,
            format: .jpeg,
            compressionQuality: 0.92,
            preserveMetadata: true
        )
        XCTAssertGreaterThan(exportedJPEG.count, 500)

        let jpegSource = try XCTUnwrap(CGImageSourceCreateWithData(exportedJPEG as CFData, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(jpegSource, 0, nil) as? [String: Any])
        let tiff = try XCTUnwrap(props[kCGImagePropertyTIFFDictionary as String] as? [String: Any])
        XCTAssertEqual(tiff[kCGImagePropertyTIFFModel as String] as? String, "iPhone 18 Pro")

        let decodedCG = try XCTUnwrap(CGImageSourceCreateImageAtIndex(jpegSource, 0, nil))
        XCTAssertEqual(decodedCG.width, 160)
        XCTAssertEqual(decodedCG.height, 90)
        XCTAssertEqual(decodedCG.colorSpace?.name as String?, CGColorSpace.displayP3 as String)

        // PNG export
        let renderedCI = try engine.renderPhoto(imageData: inputJPEG, isRAW: false, recipe: recipe)
        let exportedPNG = try engine.exportData(from: renderedCI, format: .png)
        XCTAssertGreaterThan(exportedPNG.count, 500)

        // HEIC export
        let exportedHEIC = try engine.exportData(from: renderedCI, format: .heic, compressionQuality: 0.90)
        XCTAssertGreaterThan(exportedHEIC.count, 200)

        // Verify preview and photo render produce matching color stats on the same input
        let previewFromData = engine.renderPreview(ciImage: CIImage(data: inputJPEG)!, recipe: recipe)
        let previewStats = sampleRegionStats(of: previewFromData)
        let photoStats = sampleRegionStats(of: renderedCI)
        XCTAssertEqual(previewStats.meanLuma, photoStats.meanLuma, accuracy: 0.01)
    }

    // MARK: - 9. HistogramAnalyzer (Dark / Bright / Mid / Gradient / PixelBuffer)

    func testHistogramAnalyzerOnDarkBrightMidAndGradient() {
        // Dark clipped image (< 0.02)
        let darkCG = makeSolidCGImage(width: 256, height: 192, r: 2, g: 2, b: 2)
        let darkStats = histogramAnalyzer.analyze(cgImage: darkCG)
        XCTAssertGreaterThan(darkStats.shadowClipPct, 99.0)
        XCTAssertEqual(darkStats.highlightClipPct, 0.0, accuracy: 0.01)
        XCTAssertLessThan(darkStats.meanLuma, 0.02)
        XCTAssertLessThanOrEqual(darkStats.sampledPixelCount, 128 * 128)

        // Bright clipped image (> 0.98)
        let brightCG = makeSolidCGImage(width: 256, height: 192, r: 254, g: 254, b: 254)
        let brightStats = histogramAnalyzer.analyze(cgImage: brightCG)
        XCTAssertGreaterThan(brightStats.highlightClipPct, 99.0)
        XCTAssertEqual(brightStats.shadowClipPct, 0.0, accuracy: 0.01)
        XCTAssertGreaterThan(brightStats.meanLuma, 0.98)

        // Neutral mid-gray image (~0.50)
        let midCG = makeSolidCGImage(width: 200, height: 200, r: 128, g: 128, b: 128)
        let midStats = histogramAnalyzer.analyze(cgImage: midCG)
        XCTAssertEqual(midStats.highlightClipPct, 0.0, accuracy: 0.01)
        XCTAssertEqual(midStats.shadowClipPct, 0.0, accuracy: 0.01)
        XCTAssertEqual(midStats.meanLuma, 0.502, accuracy: 0.02)

        // Linear 0...1 horizontal gradient
        let gradCG = makeHorizontalGradientCGImage(width: 300, height: 100)
        let gradStats = histogramAnalyzer.analyze(cgImage: gradCG)
        XCTAssertEqual(gradStats.meanLuma, 0.50, accuracy: 0.03)
        XCTAssertGreaterThan(gradStats.highlightClipPct, 0.5)
        XCTAssertLessThan(gradStats.highlightClipPct, 5.0)
        XCTAssertGreaterThan(gradStats.shadowClipPct, 0.5)
        XCTAssertLessThan(gradStats.shadowClipPct, 5.0)
        XCTAssertEqual(gradStats.lumaBins.count, HistogramAnalyzer.defaultBinCount)
        let binSum = gradStats.lumaBins.reduce(0, +)
        XCTAssertEqual(binSum, 1.0, accuracy: 0.001)

        // CVPixelBuffer zero-copy path
        let pixelBuffer = makePixelBuffer(width: 192, height: 108, r: 255, g: 255, b: 255)
        let pbStats = histogramAnalyzer.analyze(pixelBuffer: pixelBuffer)
        XCTAssertGreaterThan(pbStats.highlightClipPct, 99.0)
        XCTAssertGreaterThan(pbStats.meanLuma, 0.98)
    }

    // MARK: - 10. GuideBoxSmoother EMA Convergence, Deadzone & Cooldown

    func testGuideBoxSmootherEMAConvergenceAndJitterDeadzone() {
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
        XCTAssertEqual(first, initial)
        XCTAssertEqual(smoother.state, .visible)

        // Sub-deadzone micro-jitter should be completely absorbed
        let tinyJitter = CGRect(x: 0.205, y: 0.204, width: 0.304, height: 0.396)
        let afterJitter = smoother.update(target: tinyJitter, timestamp: 1.1)
        XCTAssertEqual(afterJitter, initial, "Micro-jitter inside deadzone must not move HUD box")

        // Real movement within EMA range should converge monotonically toward target
        let target = CGRect(x: 0.35, y: 0.25, width: 0.32, height: 0.42)
        var prevDist = abs(Double(initial.origin.x - target.origin.x))
        var latest = initial
        for step in 1...15 {
            latest = smoother.update(target: target, timestamp: 1.2 + Double(step) * 0.1)!
            let dist = abs(Double(latest.origin.x - target.origin.x))
            XCTAssertLessThanOrEqual(dist, prevDist + 1e-6)
            prevDist = dist
        }
        // Converges inside deadzone of target
        XCTAssertEqual(Double(latest.origin.x), Double(target.origin.x), accuracy: 0.015)
        XCTAssertEqual(Double(latest.origin.y), Double(target.origin.y), accuracy: 0.015)

        // Large teleport beyond snapThreshold snaps immediately
        let farTarget = CGRect(x: 0.80, y: 0.10, width: 0.15, height: 0.20)
        let snapped = smoother.update(target: farTarget, timestamp: 5.0)!
        XCTAssertEqual(Double(snapped.origin.x), 0.80, accuracy: 1e-6)
    }

    func testGuideBoxSmootherHysteresisAndCooldownStateMachine() {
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

        // Frame 1: acquiring (not yet visible -> prevents 1-frame false-positive flicker)
        XCTAssertNil(smoother.update(guideBox: box, timestamp: 10.0))
        XCTAssertEqual(smoother.state, .acquiring(frames: 1))
        XCTAssertFalse(smoother.isVisible)

        // Frame 2: becomes visible
        let visibleBox = smoother.update(guideBox: box, timestamp: 10.1)
        XCTAssertNotNil(visibleBox)
        XCTAssertEqual(smoother.state, .visible)
        XCTAssertTrue(smoother.isVisible)

        // Brief dropout (t = 10.2, 10.5): holds last box during lossCooldownSeconds (0.6s)
        XCTAssertNotNil(smoother.update(guideBox: nil, timestamp: 10.2))
        XCTAssertEqual(smoother.state, .holding(lostAt: 10.2))
        XCTAssertNotNil(smoother.update(guideBox: nil, timestamp: 10.5))
        XCTAssertTrue(smoother.isVisible)

        // Cooldown expired (t = 10.85 -> elapsed 0.65s >= 0.6s): transitions to hidden
        XCTAssertNil(smoother.update(guideBox: nil, timestamp: 10.85))
        XCTAssertEqual(smoother.state, .hidden)
        XCTAssertFalse(smoother.isVisible)

        // Reappear cooldown (0.3s after 10.85 -> until 11.15): suppresses immediate blinking
        XCTAssertNil(smoother.update(guideBox: box, timestamp: 11.0))
        XCTAssertEqual(smoother.state, .hidden)

        // After reappear cooldown expires, re-acquisition begins cleanly
        XCTAssertNil(smoother.update(guideBox: box, timestamp: 11.2))
        XCTAssertEqual(smoother.state, .acquiring(frames: 1))
        XCTAssertNotNil(smoother.update(guideBox: box, timestamp: 11.3))
        XCTAssertEqual(smoother.state, .visible)
    }

    // MARK: - 11. VisionMaskEngine Feathering & Extraction Safety

    func testVisionMaskEngineFeatheringInversionAndSafeExecution() {
        let mask = makeLeftWhiteRightBlackMask(width: 80, height: 60)
        let targetExtent = CGRect(x: 0, y: 0, width: 160, height: 120)

        let feathered = VisionMaskEngine.featherMask(mask, toExtent: targetExtent, radius: 4.0)
        XCTAssertEqual(feathered.extent, targetExtent)

        // Seam along x = 80 should have intermediate gray values due to Gaussian feathering
        let seam = sampleRegionStats(of: feathered, rect: CGRect(x: 78, y: 40, width: 4, height: 40))
        XCTAssertGreaterThan(seam.meanLuma, 0.20)
        XCTAssertLessThan(seam.meanLuma, 0.80)

        let inverted = VisionMaskEngine.invertMask(feathered, extent: targetExtent)
        let leftInv = sampleRegionStats(of: inverted, rect: CGRect(x: 5, y: 20, width: 30, height: 80))
        let rightInv = sampleRegionStats(of: inverted, rect: CGRect(x: 125, y: 20, width: 30, height: 80))
        XCTAssertLessThan(leftInv.meanLuma, 0.05)
        XCTAssertGreaterThan(rightInv.meanLuma, 0.95)

        // Running VisionMaskEngine on a blank synthetic image should never crash (returns nil or valid mask)
        let visionEngine = VisionMaskEngine(ciContext: engine.context)
        let blank = CIImage(cgImage: makeSolidCGImage(width: 128, height: 128, r: 100, g: 100, b: 100))
        let masks = visionEngine.extractMasks(from: blank)
        if let subject = masks.subjectMask {
            XCTAssertEqual(subject.extent, blank.extent)
        }
    }

    // MARK: - 12. V2 Built-In Presets, Portrait 1080x1440 CVPixelBuffer, applyGeometry, frameSeed & Concurrency

    private func makePortraitScenePixelBuffer(width: Int = 1080, height: Int = 1440) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            nil,
            &buffer
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let pixelBuffer = buffer!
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
                    p[0] = 248; p[1] = 250; p[2] = 255; p[3] = 255 // BGRA bright sky/highlight
                } else if isDarkBand {
                    p[0] = 28; p[1] = 24; p[2] = 22; p[3] = 255    // BGRA deep shadow
                } else {
                    // Warm midtone color gradient (R > G > B) so B&W vs color is cleanly measurable
                    p[0] = 95; p[1] = 140; p[2] = 210; p[3] = 255
                }
            }
        }
        return pixelBuffer
    }

    private func renderFloatBuffer(of image: CIImage, rect: CGRect) -> [Float] {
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

    func testAllBuiltInPresetsOnCIImageAndPortraitPixelBufferAtMultipleStrengths() throws {
        let presets = UserPresetDTO.builtInPresets
        XCTAssertEqual(presets.count, 6)

        let ciInput = CIImage(cgImage: makeSolidCGImage(width: 160, height: 213, r: 210, g: 140, b: 95))
        let portraitBuffer = makePortraitScenePixelBuffer(width: 1080, height: 1440)
        let strengths: [Double] = [0.0, 0.5, 1.0]

        for (index, preset) in presets.enumerated() {
            for strength in strengths {
                let interpolated = preset.recipe.interpolated(strength: strength)

                // 1. CIImage path
                let ciOut = engine.renderPreview(
                    ciImage: ciInput,
                    recipe: interpolated,
                    applyGeometry: false,
                    frameSeed: index + 1
                )
                XCTAssertFalse(ciOut.extent.isEmpty)
                XCTAssertFalse(ciOut.extent.isInfinite)
                XCTAssertEqual(ciOut.extent.width, 160, accuracy: 0.5)
                XCTAssertEqual(ciOut.extent.height, 213, accuracy: 0.5)

                let ciCG = try engine.createCGImage(from: ciOut)
                XCTAssertEqual(ciCG.width, 160)
                XCTAssertEqual(ciCG.height, 213)
                XCTAssertEqual(ciCG.colorSpace?.name as String?, CGColorSpace.displayP3 as String)

                // 2. Portrait 1080x1440 CVPixelBuffer (32BGRA) path
                let pbOut = engine.renderPreview(
                    pixelBuffer: portraitBuffer,
                    recipe: interpolated,
                    applyGeometry: false,
                    frameSeed: index * 7 + Int(strength * 10)
                )
                XCTAssertFalse(pbOut.extent.isEmpty)
                XCTAssertFalse(pbOut.extent.isInfinite)
                XCTAssertEqual(pbOut.extent.width, 1080, accuracy: 0.5)
                XCTAssertEqual(pbOut.extent.height, 1440, accuracy: 0.5)

                // Export full 1080x1440 Display P3 CGImage on full-strength & zero-strength passes
                if strength == 1.0 || strength == 0.0 {
                    let pbCG = try engine.createCGImage(from: pbOut)
                    XCTAssertEqual(pbCG.width, 1080)
                    XCTAssertEqual(pbCG.height, 1440)
                    XCTAssertEqual(pbCG.colorSpace?.name as String?, CGColorSpace.displayP3 as String)
                }

                // Verify 徕卡黑白 transitions cleanly from color (0.0) to monochrome (1.0)
                if preset.name == "徕卡黑白" {
                    let stats = sampleRegionStats(of: ciOut)
                    if strength == 1.0 {
                        XCTAssertEqual(stats.meanR, stats.meanB, accuracy: 0.025)
                    } else if strength == 0.0 {
                        XCTAssertGreaterThan(stats.meanR, stats.meanB + 0.20)
                    }
                }
            }
        }
    }

    func testRenderPreviewApplyGeometryFalsePreservesPortraitDimensions() throws {
        let portraitBuffer = makePortraitScenePixelBuffer(width: 1080, height: 1440)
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
        XCTAssertEqual(liveOut.extent.width, 1080, accuracy: 0.5)
        XCTAssertEqual(liveOut.extent.height, 1440, accuracy: 0.5)

        let liveCG = try engine.createCGImage(from: liveOut)
        XCTAssertEqual(liveCG.width, 1080)
        XCTAssertEqual(liveCG.height, 1440)

        let croppedOut = engine.renderPreview(
            pixelBuffer: portraitBuffer,
            recipe: croppedPreset,
            applyGeometry: true
        )
        XCTAssertGreaterThan(croppedOut.extent.width, croppedOut.extent.height)
        XCTAssertEqual(Double(croppedOut.extent.width / croppedOut.extent.height), 16.0 / 9.0, accuracy: 0.03)
    }

    func testAnimatedFrameSeedVariesGrainPixelsPerFrame() {
        let cg = makeSolidCGImage(width: 128, height: 128, r: 128, g: 128, b: 128)
        let input = CIImage(cgImage: cg)

        var grainyRecipe = ColorRecipe.identity
        grainyRecipe.film.grainAmount = 0.65
        grainyRecipe.film.grainSize = 1.1

        let frame1 = engine.renderPreview(ciImage: input, recipe: grainyRecipe, frameSeed: 1)
        let frame2 = engine.renderPreview(ciImage: input, recipe: grainyRecipe, frameSeed: 2)
        let frame1Repeat = engine.renderPreview(ciImage: input, recipe: grainyRecipe, frameSeed: 1)
        let frameNeg = engine.renderPreview(ciImage: input, recipe: grainyRecipe, frameSeed: -42)

        let buf1 = renderFloatBuffer(of: frame1, rect: input.extent)
        let buf2 = renderFloatBuffer(of: frame2, rect: input.extent)
        let buf1Repeat = renderFloatBuffer(of: frame1Repeat, rect: input.extent)
        let bufNeg = renderFloatBuffer(of: frameNeg, rect: input.extent)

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

        XCTAssertGreaterThan(rms12, 0.025, "Different frameSeed values must produce animated per-frame grain")
        XCTAssertGreaterThan(rms1Neg, 0.025, "Negative frameSeed must produce distinct valid grain without overflow")
        XCTAssertLessThan(rms11, 0.0005, "Identical frameSeed must remain deterministic")
    }

    func testConcurrentMultiTaskRenderingSafety() async throws {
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
                XCTAssertEqual(w, 240)
                XCTAssertEqual(h, 320)
                XCTAssertEqual(colorSpaceName, CGColorSpace.displayP3 as String)
                completed += 1
            }
            XCTAssertEqual(completed, presets.count * 2)
        }
    }

    func testQuarterResHalationTinyExtentAndNonFiniteParameterSafety() throws {
        // Tiny < 16px extent fallback path + non-zero origin
        let tinyCG = makeBrightSquareOnDarkCGImage(width: 12, height: 12, squareSize: 4)
        let offsetTiny = CIImage(cgImage: tinyCG).transformed(by: CGAffineTransform(translationX: 30, y: 15))
        let tinyOut = FilmEffects.applyHalation(offsetTiny, amount: 0.8)
        XCTAssertEqual(tinyOut.extent, offsetTiny.extent)
        let tinyExport = try engine.createCGImage(from: tinyOut)
        XCTAssertEqual(tinyExport.width, 12)
        XCTAssertEqual(tinyExport.height, 12)

        // Non-finite virtualApertureBlurRadius must never poison extent
        let base = CIImage(cgImage: makeSolidCGImage(width: 64, height: 64, r: 140, g: 140, b: 140))
        let mask = makeLeftWhiteRightBlackMask(width: 64, height: 64)
        let nanOut = engine.renderPreview(
            ciImage: base,
            recipe: UserPresetDTO.builtInPresets[3].recipe,
            masks: SemanticMasks(subjectMask: mask),
            virtualApertureBlurRadius: .nan
        )
        XCTAssertFalse(nanOut.extent.isEmpty)
        XCTAssertFalse(nanOut.extent.isInfinite)
        XCTAssertEqual(nanOut.extent, base.extent)
    }

    // MARK: - 13. V2.2 Pro 33×33×33 3D Film LUT Engine Colorimetry & .cube Parser

    /// Builds an 8-patch Macbeth-style Display P3 chart (320×160, 4 columns × 2 rows of 80×80 patches).
    /// Top row (Core Image y: 80..<160): [0] Black, [1] Dark Shadow Gray, [2] Bright Highlight Gray, [3] Electric Green
    /// Bottom row (Core Image y: 0..<80): [4] Crimson Red, [5] Sky Blue, [6] Natural Skin, [7] Golden Yellow
    private func makeMacbethChartCGImage() -> CGImage {
        let patchW = 80
        let patchH = 80
        let width = patchW * 4
        let height = patchH * 2
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

        // CGImage row 0 is top of image (Core Image y: 80..<160); CGImage row 80 is bottom (Core Image y: 0..<80).
        let topRowPatches: [(UInt8, UInt8, UInt8)] = [
            (0, 0, 0),          // [0] Pure Black
            (46, 46, 46),       // [1] Dark Shadow Gray
            (218, 218, 218),    // [2] Bright Highlight Gray
            (38, 216, 52),      // [3] Electric Smartphone Green
        ]
        let bottomRowPatches: [(UInt8, UInt8, UInt8)] = [
            (224, 38, 38),      // [4] Crimson Red
            (38, 92, 228),      // [5] Bright Sky Blue
            (210, 158, 128),    // [6] Natural Skin Tone
            (230, 198, 52),     // [7] Golden Yellow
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

    private func macbethPatchRect(index: Int) -> CGRect {
        let col = index % 4
        // Core Image Y is bottom-up: indices 0..3 live in y: 80..<160, indices 4..7 live in y: 0..<80.
        let ciRowY = index < 4 ? 80 : 0
        return CGRect(x: col * 80 + 16, y: ciRowY + 16, width: 48, height: 48)
    }

    func testAllFive3DLUTsDistinctColorimetryOnMacbethChart() {
        let chart = CIImage(cgImage: makeMacbethChartCGImage())
        let origPatches = (0..<8).map { sampleRegionStats(of: chart, rect: macbethPatchRect(index: $0)) }

        // Intensity 0.0 must be an exact identity passthrough
        var zeroRecipe = ColorRecipe.identity
        zeroRecipe.film.lutID = BuiltInFilmLUT.cinestill800T.rawValue
        zeroRecipe.film.lutIntensity = 0.0
        let zeroOut = engine.renderPreview(ciImage: chart, recipe: zeroRecipe)
        for idx in 0..<8 {
            let p = sampleRegionStats(of: zeroOut, rect: macbethPatchRect(index: idx))
            XCTAssertEqual(p.meanR, origPatches[idx].meanR, accuracy: 0.003)
            XCTAssertEqual(p.meanG, origPatches[idx].meanG, accuracy: 0.003)
            XCTAssertEqual(p.meanB, origPatches[idx].meanB, accuracy: 0.003)
        }

        // Render all 5 built-in 3D LUTs through GradingEngine
        var lutVectors: [BuiltInFilmLUT: [(r: Float, g: Float, b: Float, luma: Float)]] = [:]
        for lut in BuiltInFilmLUT.allCases {
            var recipe = ColorRecipe.identity
            recipe.film.lutID = lut.rawValue
            recipe.film.lutIntensity = 1.0
            let rendered = engine.renderPreview(ciImage: chart, recipe: recipe)
            XCTAssertEqual(rendered.extent, chart.extent)

            let patches = (0..<8).map { idx -> (r: Float, g: Float, b: Float, luma: Float) in
                let s = sampleRegionStats(of: rendered, rect: macbethPatchRect(index: idx))
                return (s.meanR, s.meanG, s.meanB, s.meanLuma)
            }
            lutVectors[lut] = patches
        }

        // 1. All 5 LUTs must be pairwise strongly distinct across the Macbeth chart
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
                XCTAssertGreaterThan(
                    meanRGBDist,
                    0.05,
                    "\(allLUTs[i].rawValue) and \(allLUTs[j].rawValue) must be clearly distinct on Macbeth chart"
                )
            }
        }

        // 2. leica_monochrom: neutral monochrome (R ≈ G ≈ B) + red-orange filter darkens blue vs bright red
        let leica = lutVectors[.leicaMonochrom]!
        for k in 0..<8 {
            XCTAssertEqual(leica[k].r, leica[k].g, accuracy: 0.015)
            XCTAssertEqual(leica[k].g, leica[k].b, accuracy: 0.015)
        }
        XCTAssertGreaterThan(leica[4].luma, leica[5].luma + 0.15, "Red-orange filter must render red much brighter than blue sky")

        // 3. cinestill_800t: teal-cyan shadows + warm tungsten-amber highlights
        let cine = lutVectors[.cinestill800T]!
        XCTAssertGreaterThan(cine[1].b, cine[1].r + 0.06, "CineStill 800T shadows must shift distinctly teal-cyan")
        XCTAssertGreaterThan(cine[2].r, cine[2].b + 0.06, "CineStill 800T highlights must shift distinctly warm amber")

        // 4. kodak_portra_400: lifted matte charcoal toe + warm sunlit highlights
        let portra = lutVectors[.kodakPortra400]!
        XCTAssertGreaterThan(portra[0].luma, 0.04, "Kodak Portra 400 must lift pure blacks into matte charcoal toe")
        XCTAssertLessThan(portra[0].luma, 0.14)
        XCTAssertGreaterThan(portra[2].r, portra[2].b + 0.02, "Kodak Portra 400 highlights must stay warm sunlit")

        // 5. fuji_classic_chrome: tames electric green while preserving vibrant ruby red
        let fuji = lutVectors[.fujiClassicChrome]!
        let origGreenChroma = origPatches[3].meanG - max(origPatches[3].meanR, origPatches[3].meanB)
        let fujiGreenChroma = fuji[3].g - max(fuji[3].r, fuji[3].b)
        XCTAssertLessThan(fujiGreenChroma, origGreenChroma - 0.12, "Fuji Classic Chrome must visibly tame electric smartphone green")
        let fujiRedChroma = fuji[4].r - max(fuji[4].g, fuji[4].b)
        XCTAssertGreaterThan(fujiRedChroma, 0.55, "Fuji Classic Chrome must preserve deep popping ruby red")

        // 6. ricoh_positive: bold contrast punch expanding shadow-to-highlight spread
        let ricoh = lutVectors[.ricohPositive]!
        let origSpread = origPatches[2].meanLuma - origPatches[1].meanLuma
        let ricohSpread = ricoh[2].luma - ricoh[1].luma
        XCTAssertGreaterThan(ricohSpread, origSpread + 0.05, "Ricoh Positive must significantly boost tonal contrast punch")
    }

    func testParseCubeFileAndCustomLUTApplication() throws {
        // Minimal 2×2×2 .cube LUT swapping Red <-> Blue channels (R fastest, G middle, B slowest)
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

        let parsed = try XCTUnwrap(FilmLUTEngine.parseCubeFile(cubeText))
        XCTAssertEqual(parsed.dimension, 2)
        XCTAssertEqual(parsed.data.count, 2 * 2 * 2 * 4 * MemoryLayout<Float>.stride)

        let customID = "test_swap_rb_cube"
        FilmLUTEngine.registerCustomLUT(id: customID, dimension: parsed.dimension, data: parsed.data)

        let redCI = CIImage(cgImage: makeSolidCGImage(width: 64, height: 64, r: 225, g: 30, b: 30))
        var recipe = ColorRecipe.identity
        recipe.film.lutID = customID
        recipe.film.lutIntensity = 1.0

        let swapped = engine.renderPreview(ciImage: redCI, recipe: recipe)
        let stats = sampleRegionStats(of: swapped)
        XCTAssertGreaterThan(stats.meanB, stats.meanR + 0.50, "Custom SwapRB .cube LUT must swap red to blue")

        // Invalid / 1D / truncated .cube files return nil safely
        XCTAssertNil(FilmLUTEngine.parseCubeFile("LUT_1D_SIZE 16\n0 0 0"))
        XCTAssertNil(FilmLUTEngine.parseCubeFile("LUT_3D_SIZE 2\n0 0 0\n1 1 1"))
        XCTAssertNil(FilmLUTEngine.parseCubeFile("not a cube file"))
    }

    // MARK: - 14. V2.2 QA Color-Science Regressions (Perceptual Contrast, Zero-Mean Grain, Specular Halation, .cube Spec)

    func testPerceptualContrastPreservesShadowsAndPureBlack() {
        let gray20 = CIImage(cgImage: makeSolidCGImage(width: 64, height: 64, r: 51, g: 51, b: 51))
        let pureBlack = CIImage(cgImage: makeSolidCGImage(width: 64, height: 64, r: 0, g: 0, b: 0))
        let gray75 = CIImage(cgImage: makeSolidCGImage(width: 64, height: 64, r: 191, g: 191, b: 191))

        var highContrast = ColorRecipe.identity
        highContrast.global.contrast = 1.15
        let hcShadow = sampleRegionStats(of: engine.renderPreview(ciImage: gray20, recipe: highContrast))
        let hcHighlight = sampleRegionStats(of: engine.renderPreview(ciImage: gray75, recipe: highContrast))
        XCTAssertGreaterThan(hcShadow.meanLuma, 0.10, "Perceptual contrast 1.15 must preserve Gray 0.20 shadows (> 0.10)")
        XCTAssertGreaterThan(hcHighlight.meanLuma - hcShadow.meanLuma, 0.56, "Perceptual contrast 1.15 must boost tonal contrast")

        var lowContrast = ColorRecipe.identity
        lowContrast.global.contrast = 0.95
        let lcBlack = sampleRegionStats(of: engine.renderPreview(ciImage: pureBlack, recipe: lowContrast))
        XCTAssertLessThan(lcBlack.meanLuma, 0.02, "Perceptual contrast 0.95 must keep pure black clean (< 0.02)")
    }

    func testPerceptualFilmGrainPreservesMidtoneAndAvoidsHarshStatic() {
        let midGray = CIImage(cgImage: makeSolidCGImage(width: 128, height: 128, r: 128, g: 128, b: 128))
        let baseStats = sampleRegionStats(of: midGray)

        var recipe = ColorRecipe.identity
        recipe.film.grainAmount = 0.20
        recipe.film.grainSize = 1.0
        let out = engine.renderPreview(ciImage: midGray, recipe: recipe)
        let outStats = sampleRegionStats(of: out)

        XCTAssertEqual(outStats.meanLuma, baseStats.meanLuma, accuracy: 0.008, "Perceptual grain 0.20 must preserve Gray50 within ±0.008")
        XCTAssertGreaterThan(outStats.lumaStdDev, 0.004, "Grain 0.20 must still produce visible organic texture")
        XCTAssertLessThan(outStats.lumaStdDev, 0.032, "Softened grain 0.20 must not produce harsh digital static")
    }

    func testHalationIgnoresBeigeWallAndGlowsOnSpecularLights() {
        // Left half: sunlit beige wall (0.88, 0.84, 0.76); Right half: dark doorway (0.05)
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
        let baseDoorway = sampleRegionStats(of: wallDoorCI, rect: doorwayEdge)

        var halationRecipe = ColorRecipe.identity
        halationRecipe.film.halationAmount = 0.30
        let outWallDoor = engine.renderPreview(ciImage: wallDoorCI, recipe: halationRecipe)
        let gradedDoorway = sampleRegionStats(of: outWallDoor, rect: doorwayEdge)
        XCTAssertLessThan(
            gradedDoorway.meanR - baseDoorway.meanR,
            0.01,
            "Halation 0.30 must cause < 0.01 red bleed from normal beige wall into adjacent doorway"
        )

        // Pure white specular light (1.0, 1.0, 1.0) on dark background must still visibly glow warm crimson
        let specularCI = CIImage(cgImage: makeBrightSquareOnDarkCGImage(width: 160, height: 160, squareSize: 40))
        let tightHalo = CGRect(x: 101, y: 70, width: 8, height: 20)
        let baseSpecHalo = sampleRegionStats(of: specularCI, rect: tightHalo)
        let outSpec = engine.renderPreview(ciImage: specularCI, recipe: halationRecipe)
        let gradedSpecHalo = sampleRegionStats(of: outSpec, rect: tightHalo)
        XCTAssertGreaterThan(gradedSpecHalo.meanR, baseSpecHalo.meanR + 0.02, "Halation 0.30 must glow around true specular light")
        XCTAssertGreaterThan(gradedSpecHalo.meanR, gradedSpecHalo.meanB + 0.015)
    }

    func testCubeDomainNonRescalingAnd65DownsampleAndCleanAnchors() throws {
        // 1. Adobe .cube DOMAIN_MIN / DOMAIN_MAX must NOT rescale output RGB entries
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
        let parsedDomain = try XCTUnwrap(FilmLUTEngine.parseCubeFile(domainCube))
        XCTAssertEqual(parsedDomain.dimension, 2)
        let domainFloats: [Float] = parsedDomain.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        // Vertex (0,0,0) -> (0,0,0)
        XCTAssertEqual(domainFloats[0], 0.0, accuracy: 0.001)
        XCTAssertEqual(domainFloats[1], 0.0, accuracy: 0.001)
        XCTAssertEqual(domainFloats[2], 0.0, accuracy: 0.001)
        // Vertex (1,1,1) -> (1,1,1)
        let last = 7 * 4
        XCTAssertEqual(domainFloats[last], 1.0, accuracy: 0.001)
        XCTAssertEqual(domainFloats[last + 1], 1.0, accuracy: 0.001)
        XCTAssertEqual(domainFloats[last + 2], 1.0, accuracy: 0.001)

        // 2. 65³ desktop .cube must trilinearly downsample cleanly to 33³ (within iOS 64³ limit)
        var lines: [String] = ["LUT_3D_SIZE 65"]
        lines.reserveCapacity(65 * 65 * 65 + 1)
        for b in 0..<65 {
            let bf = Double(b) / 64.0
            for g in 0..<65 {
                let gf = Double(g) / 64.0
                for r in 0..<65 {
                    let rf = Double(r) / 64.0
                    // Swap R <-> B
                    lines.append("\(bf) \(gf) \(rf)")
                }
            }
        }
        let parsed65 = try XCTUnwrap(FilmLUTEngine.parseCubeFile(lines.joined(separator: "\n")))
        XCTAssertEqual(parsed65.dimension, 33)
        XCTAssertEqual(parsed65.data.count, 33 * 33 * 33 * 4 * MemoryLayout<Float>.stride)

        let redCI = CIImage(cgImage: makeSolidCGImage(width: 32, height: 32, r: 220, g: 30, b: 30))
        let swapped = FilmLUTEngine.applyCubeData(
            dimension: parsed65.dimension,
            data: parsed65.data,
            intensity: 1.0,
            to: redCI,
            extent: redCI.extent
        )
        let swappedStats = sampleRegionStats(of: swapped)
        XCTAssertGreaterThan(swappedStats.meanB, swappedStats.meanR + 0.50)

        // 3. cinestill_800t keeps pure black clean true black and pure white clean white
        var cineRecipe = ColorRecipe.identity
        cineRecipe.film.lutID = BuiltInFilmLUT.cinestill800T.rawValue
        cineRecipe.film.lutIntensity = 1.0
        let pureBlack = CIImage(cgImage: makeSolidCGImage(width: 32, height: 32, r: 0, g: 0, b: 0))
        let pureWhite = CIImage(cgImage: makeSolidCGImage(width: 32, height: 32, r: 255, g: 255, b: 255))
        let cineBlack = sampleRegionStats(of: engine.renderPreview(ciImage: pureBlack, recipe: cineRecipe))
        let cineWhite = sampleRegionStats(of: engine.renderPreview(ciImage: pureWhite, recipe: cineRecipe))
        XCTAssertLessThan(cineBlack.meanLuma, 0.01, "CineStill 800T pure black must remain clean true black")
        XCTAssertGreaterThan(cineWhite.meanLuma, 0.96, "CineStill 800T pure white must remain clean white")
        XCTAssertEqual(cineWhite.meanR, cineWhite.meanB, accuracy: 0.02)
    }

    // MARK: - 15. V2.3 Portrait-Lock-Immune Upright AI Rotation & Fast Pre-Baked Tiled Grain

    func testOrientPortraitFrameForAIPixelVerified() {
        // Portrait 120×160 fixture:
        // - Visual TOP strip (CGImage y < 20, CI y: 140..<160) = BLUE (20, 40, 240)
        // - Visual RIGHT strip (x >= 100, excluding top-right overlap) = RED (240, 20, 20)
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

        // 1. Portrait -> unchanged 120×160
        let outPortrait = GradingEngine.orientPortraitFrameForAI(portraitCI, physicalOrientation: .portrait)
        XCTAssertEqual(outPortrait.extent, CGRect(x: 0, y: 0, width: 120, height: 160))

        // 2. LandscapeRight (Dynamic Island left, right edge pointing UP):
        //    Portrait RIGHT (RED) -> Visual TOP (CI y: 102..<118); Portrait TOP (BLUE) -> Visual LEFT (CI x: 2..<18)
        let outLR = GradingEngine.orientPortraitFrameForAI(portraitCI, physicalOrientation: .landscapeRight)
        XCTAssertEqual(outLR.extent, CGRect(x: 0, y: 0, width: 160, height: 120))
        let lrTop = sampleRegionStats(of: outLR, rect: CGRect(x: 30, y: 104, width: 100, height: 12))
        let lrLeft = sampleRegionStats(of: outLR, rect: CGRect(x: 4, y: 20, width: 12, height: 70))
        XCTAssertGreaterThan(lrTop.meanR, 0.80, "LandscapeRight must place portrait right (RED) at visual TOP")
        XCTAssertLessThan(lrTop.meanB, 0.20)
        XCTAssertGreaterThan(lrLeft.meanB, 0.80, "LandscapeRight must place portrait top (BLUE) at visual LEFT")
        XCTAssertLessThan(lrLeft.meanR, 0.20)

        // 3. LandscapeLeft (Dynamic Island right, left edge pointing UP):
        //    Portrait TOP (BLUE) -> Visual RIGHT (CI x: 142..<158); Portrait RIGHT (RED) -> Visual BOTTOM (CI y: 2..<18)
        let outLL = GradingEngine.orientPortraitFrameForAI(portraitCI, physicalOrientation: .landscapeLeft)
        XCTAssertEqual(outLL.extent, CGRect(x: 0, y: 0, width: 160, height: 120))
        let llRight = sampleRegionStats(of: outLL, rect: CGRect(x: 144, y: 20, width: 12, height: 70))
        let llBottom = sampleRegionStats(of: outLL, rect: CGRect(x: 30, y: 4, width: 100, height: 12))
        XCTAssertGreaterThan(llRight.meanB, 0.80, "LandscapeLeft must place portrait top (BLUE) at visual RIGHT")
        XCTAssertLessThan(llRight.meanR, 0.20)
        XCTAssertGreaterThan(llBottom.meanR, 0.80, "LandscapeLeft must place portrait right (RED) at visual BOTTOM")
        XCTAssertLessThan(llBottom.meanB, 0.20)
    }

    func testPrewarmBuiltInLUTsAndTiledGrain100FrameStability() throws {
        engine.prewarmBuiltInLUTs()
        for lut in BuiltInFilmLUT.allCases {
            XCTAssertNotNil(FilmLUTEngine.cubeData(for: lut.rawValue))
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
            XCTAssertEqual(out.extent, frameCI.extent)
            if frame == 0 || frame == 99 {
                let cg = try engine.createCGImage(from: out)
                XCTAssertEqual(cg.width, 240)
                XCTAssertEqual(cg.height, 320)
            }
        }
    }

    // MARK: - 16. V2.4 Visual Subject Annotation (Portrait, Landscape & End-to-End MotionMath Alignment)

    func testAnnotateSubjectSelectionPortraitLandscapeAndLandscapeRightEndToEnd() {
        // 1. Portrait 384×512 image: box in upper-left quadrant (top-left normalized x: 0.20..0.60, y: 0.15..0.45)
        let portraitBase = CIImage(cgImage: makeSolidCGImage(width: 384, height: 512, r: 90, g: 110, b: 140))
        let portraitBox = NormalizedRect(x: 0.20, y: 0.15, w: 0.40, h: 0.30)
        let portraitSelection = UserSubjectSelection(
            name: "测试主角",
            normalizedBox: portraitBox,
            mode: .candidateTap
        )
        let annotatedPortrait = GradingEngine.annotateSubjectSelection(on: portraitBase, selection: portraitSelection)
        XCTAssertEqual(annotatedPortrait.extent, portraitBase.extent)

        // Top border in CI bottom-left coords: y = (1.0 - 0.15) * 512 = 435.2, x = 0.20*384..0.60*384 (76.8..230.4)
        let pTopBorder = sampleRegionStats(of: annotatedPortrait, rect: CGRect(x: 100, y: 434, width: 100, height: 3))
        XCTAssertGreaterThan(pTopBorder.meanR, 0.85, "Portrait top border must be bright amber-gold (high R)")
        XCTAssertGreaterThan(pTopBorder.meanG, 0.62, "Portrait top border must be bright amber-gold (high G)")
        XCTAssertLessThan(pTopBorder.meanB, 0.28, "Portrait top border must be bright amber-gold (low B)")

        // Bottom border in CI bottom-left coords: y = (1.0 - 0.45) * 512 = 281.6
        let pBottomBorder = sampleRegionStats(of: annotatedPortrait, rect: CGRect(x: 100, y: 280, width: 100, height: 3))
        XCTAssertGreaterThan(pBottomBorder.meanR, 0.85)
        XCTAssertGreaterThan(pBottomBorder.meanG, 0.62)
        XCTAssertLessThan(pBottomBorder.meanB, 0.28)

        // Untouched corner far outside the box must keep original slate blue color
        let pCorner = sampleRegionStats(of: annotatedPortrait, rect: CGRect(x: 10, y: 10, width: 32, height: 32))
        XCTAssertGreaterThan(pCorner.meanB, pCorner.meanR + 0.12)

        // 2. Landscape 512×384 direct test: box in lower-right quadrant (x: 0.50..0.85, y: 0.55..0.85)
        let landscapeBase = CIImage(cgImage: makeSolidCGImage(width: 512, height: 384, r: 80, g: 120, b: 100))
        let landscapeBox = NormalizedRect(x: 0.50, y: 0.55, w: 0.35, h: 0.30)
        let annotatedLandscape = GradingEngine.annotateSubjectSelection(
            on: landscapeBase,
            selection: UserSubjectSelection(name: "右侧主角", normalizedBox: landscapeBox, mode: .screenTap)
        )
        XCTAssertEqual(annotatedLandscape.extent, landscapeBase.extent)
        // Top border: y_ci = (1.0 - 0.55) * 384 = 172.8, x = 256..435
        let lTopBorder = sampleRegionStats(of: annotatedLandscape, rect: CGRect(x: 280, y: 171, width: 120, height: 3))
        XCTAssertGreaterThan(lTopBorder.meanR, 0.85)
        XCTAssertGreaterThan(lTopBorder.meanG, 0.62)
        XCTAssertLessThan(lTopBorder.meanB, 0.28)

        // 3. End-to-end Portrait Buffer -> MotionMath.portraitNormalizedRectToUpright + orientPortraitFrameForAI (.landscapeRight):
        //    Paint a RED right-strip in a portrait 384×512 buffer at top-left normalized x: 0.80..0.96, y: 0.20..0.80.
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

        // Map portrait box over the red right-strip into upright .landscapeRight coordinates & rotate image
        let portraitStripBox = NormalizedRect(x: 0.80, y: 0.20, w: 0.16, h: 0.60)
        let uprightStripBox = MotionMath.portraitNormalizedRectToUpright(portraitStripBox, orientation: .landscapeRight)
        let uprightLR = GradingEngine.orientPortraitFrameForAI(stripPortraitCI, physicalOrientation: .landscapeRight)
        XCTAssertEqual(uprightLR.extent, CGRect(x: 0, y: 0, width: 512, height: 384))

        let annotatedLR = GradingEngine.annotateSubjectSelection(
            on: uprightLR,
            selection: UserSubjectSelection(name: "红色横条", normalizedBox: uprightStripBox, mode: .freehandLasso)
        )
        XCTAssertEqual(annotatedLR.extent, uprightLR.extent)

        // In .landscapeRight, the red strip moved to visual TOP: x_ci = 102..410, y_ci = 307..369!
        // Verify golden box borders land right at y_ci ≈ 368 (top) & y_ci ≈ 307 (bottom), framing the red interior!
        let lrTopGold = sampleRegionStats(of: annotatedLR, rect: CGRect(x: 140, y: 367, width: 220, height: 3))
        let lrBottomGold = sampleRegionStats(of: annotatedLR, rect: CGRect(x: 140, y: 306, width: 220, height: 3))
        let lrRedInterior = sampleRegionStats(of: annotatedLR, rect: CGRect(x: 140, y: 322, width: 80, height: 30))
        XCTAssertGreaterThan(lrTopGold.meanR, 0.85, "Golden top edge must land at top of rotated red strip")
        XCTAssertGreaterThan(lrTopGold.meanG, 0.62)
        XCTAssertLessThan(lrTopGold.meanB, 0.28)
        XCTAssertGreaterThan(lrBottomGold.meanR, 0.85, "Golden bottom edge must land at bottom of rotated red strip")
        XCTAssertGreaterThan(lrBottomGold.meanG, 0.62)
        XCTAssertLessThan(lrBottomGold.meanB, 0.28)
        XCTAssertGreaterThan(lrRedInterior.meanR, 0.80, "Interior inside golden box must remain the exact red strip")
        XCTAssertLessThan(lrRedInterior.meanG, 0.22)
        XCTAssertLessThan(lrRedInterior.meanB, 0.22)
    }

    // MARK: - 17. V3.0 Look DNA 33×33×33 3D LUT Compiler

    func testFilmDNACompilerThreeDistinctStocksSkinProtectionMonochromeAndDeterminism() throws {
        let chart = CIImage(cgImage: makeMacbethChartCGImage())
        let origPatches = (0..<8).map { sampleRegionStats(of: chart, rect: macbethPatchRect(index: $0)) }

        // (a) Hong Kong Neon Teal/Orange DNA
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

        // (b) Warm Portrait Film DNA with strong skinProtection (0.85) despite aggressive green/blue/orange shifts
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

        // (c) High-Contrast Monochrome Silver-Halide DNA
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
            halation: 0.25, // Must be stripped to 0.0 by monoDNA.toColorRecipe() (QA #211 #1)
            grain: 0.0,
            vignette: 0.0
        )

        // Verify isLUTRegistered reports false before compile & true after compileAndRegisterFilmDNA
        let freshID = "dna_never_registered_\(UUID().uuidString)"
        XCTAssertFalse(FilmLUTEngine.isLUTRegistered(id: freshID))
        XCTAssertTrue(FilmLUTEngine.isLUTRegistered(id: BuiltInFilmLUT.fujiClassicChrome.rawValue))

        // Verify deterministic byte-for-byte compilation & fast execution
        let t0 = CFAbsoluteTimeGetCurrent()
        let firstCompile = FilmLUTEngine.compileFilmDNA(hkDNA)
        let compileMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        let secondCompile = FilmLUTEngine.compileFilmDNA(hkDNA)
        XCTAssertEqual(firstCompile.dimension, 33)
        XCTAssertEqual(firstCompile.data.count, 33 * 33 * 33 * 4 * MemoryLayout<Float>.stride)
        XCTAssertEqual(firstCompile.data, secondCompile.data, "compileFilmDNA must be 100% deterministic")
        XCTAssertLessThan(compileMs, 250.0, "33³ DNA compilation should complete rapidly")

        let hkID = FilmLUTEngine.compileAndRegisterFilmDNA(hkDNA)
        let portraitID = FilmLUTEngine.compileAndRegisterFilmDNA(portraitDNA)
        let unprotectedID = FilmLUTEngine.compileAndRegisterFilmDNA(unprotectedPortraitDNA)
        let monoID = FilmLUTEngine.compileAndRegisterFilmDNA(monoDNA)
        XCTAssertTrue(FilmLUTEngine.isLUTRegistered(id: hkID))
        XCTAssertTrue(FilmLUTEngine.isLUTRegistered(id: portraitID))
        XCTAssertTrue(FilmLUTEngine.isLUTRegistered(id: monoID))

        func renderDNA(_ dna: FilmDNARecipe, useDirectToColorRecipe: Bool = false) throws -> [(r: Float, g: Float, b: Float, luma: Float)] {
            var recipe = dna.toColorRecipe()
            if !useDirectToColorRecipe {
                recipe.film.lutIntensity = 1.0
            }
            let out = engine.renderPreview(ciImage: chart, recipe: recipe)
            XCTAssertEqual(out.extent, chart.extent)
            let cg = try engine.createCGImage(from: out)
            XCTAssertEqual(cg.width, Int(chart.extent.width))
            return (0..<8).map { idx in
                let s = sampleRegionStats(of: out, rect: macbethPatchRect(index: idx))
                return (s.meanR, s.meanG, s.meanB, s.meanLuma)
            }
        }

        let hkPatches = try renderDNA(hkDNA)
        let portraitPatches = try renderDNA(portraitDNA)
        let unprotectedPatches = try renderDNA(unprotectedPortraitDNA)
        // Render monochrome DNA strictly through unmodified dna.toColorRecipe() to catch any color/halation leak!
        let monoPatches = try renderDNA(monoDNA, useDirectToColorRecipe: true)

        // (a) Verify Hong Kong Neon DNA: cyan shadows, warm amber highlights, non-crushed 0.20 shadow gray!
        XCTAssertGreaterThan(hkPatches[1].b, hkPatches[1].r + 0.04, "HK Neon DNA must push shadows toward cyan/teal")
        XCTAssertGreaterThan(hkPatches[2].r, hkPatches[2].b + 0.04, "HK Neon DNA must push highlights toward warm amber")
        let gray20 = CIImage(cgImage: makeSolidCGImage(width: 48, height: 48, r: 51, g: 51, b: 51))
        var hkRecipe = hkDNA.toColorRecipe()
        hkRecipe.film.lutIntensity = 1.0
        let hkGray20 = sampleRegionStats(of: engine.renderPreview(ciImage: gray20, recipe: hkRecipe))
        XCTAssertGreaterThan(hkGray20.meanLuma, 0.10, "HK Neon DNA must never crush 0.20 gray shadows")

        // (b) Verify Warm Portrait DNA: lifted matte toe + green band strongly muted + skinProtection preserves natural skin!
        XCTAssertGreaterThan(portraitPatches[0].luma, 0.035, "Warm Portrait DNA must lift matte blacks")
        let origGreenChroma = origPatches[3].meanG - max(origPatches[3].meanR, origPatches[3].meanB)
        let portGreenChroma = portraitPatches[3].g - max(portraitPatches[3].r, portraitPatches[3].b)
        XCTAssertLessThan(portGreenChroma, origGreenChroma - 0.15, "Warm Portrait DNA must shift/desaturate green band")

        let skinDriftProtected = hypot(
            Double(portraitPatches[6].r - origPatches[6].meanR),
            hypot(Double(portraitPatches[6].g - origPatches[6].meanG), Double(portraitPatches[6].b - origPatches[6].meanB))
        )
        let skinDriftUnprotected = hypot(
            Double(unprotectedPatches[6].r - origPatches[6].meanR),
            hypot(Double(unprotectedPatches[6].g - origPatches[6].meanG), Double(unprotectedPatches[6].b - origPatches[6].meanB))
        )
        XCTAssertLessThan(
            skinDriftProtected,
            skinDriftUnprotected - 0.03,
            "skinProtection = 0.85 must keep skin patch significantly closer to natural skin than unprotected DNA"
        )
        XCTAssertTrue(FilmLUTEngine.isLUTRegistered(id: unprotectedID))

        // (c) Verify High-Contrast Monochrome DNA: |R-G| < 0.01 && |G-B| < 0.01 across ALL 8 patches + rich contrast!
        for k in 0..<8 {
            XCTAssertEqual(monoPatches[k].r, monoPatches[k].g, accuracy: 0.01, "Monochrome DNA patch \(k) must satisfy |R-G| < 0.01")
            XCTAssertEqual(monoPatches[k].g, monoPatches[k].b, accuracy: 0.01, "Monochrome DNA patch \(k) must satisfy |G-B| < 0.01")
        }
        let origSpread = origPatches[2].meanLuma - origPatches[1].meanLuma
        let monoSpread = monoPatches[2].luma - monoPatches[1].luma
        XCTAssertGreaterThan(monoSpread, origSpread + 0.05, "High-contrast monochrome DNA must expand shadow-to-highlight spread")
        XCTAssertGreaterThan(monoPatches[4].luma, monoPatches[5].luma + 0.15, "Monochrome DNA red-heavy weights + dark blue band must render red >> blue")

        // Verify all 3 compiled DNA looks are radically distinct from each other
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
                XCTAssertGreaterThan(distSum / 8.0, 0.08, "Compiled DNA looks must be radically distinct")
            }
        }

        // (d) QA Regression #211 #2: Non-warm (green) highlight split-tone must respect skinProtection on lit faces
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
        let protSkinStats = sampleRegionStats(of: engine.renderPreview(ciImage: litSkin, recipe: mpRec))
        let unprotSkinStats = sampleRegionStats(of: engine.renderPreview(ciImage: litSkin, recipe: muRec))
        let protRG = protSkinStats.meanR - protSkinStats.meanG
        let unprotRG = unprotSkinStats.meanR - unprotSkinStats.meanG
        XCTAssertGreaterThan(protRG, unprotRG + 0.035, "skinProtection = 0.95 must protect lit skin warmth from green highlight tint")

        // (e) QA Regression #211 #3: Smooth toeLift across 0.014 -> 0.016 -> 0.020 with zero binary jump & zero red zero-clip
        let pureBlack = CIImage(cgImage: makeSolidCGImage(width: 32, height: 32, r: 0, g: 0, b: 0))
        func blackUnderToe(_ toe: Double, suffix: String) -> (r: Float, g: Float, b: Float) {
            var d = hkDNA
            d.id = "test_toe_\(suffix)"
            d.lutID = "dna_test_toe_\(suffix)"
            d.toeLift = toe
            FilmLUTEngine.compileAndRegisterFilmDNA(d)
            var rec = d.toColorRecipe(); rec.film.lutIntensity = 1.0
            let s = sampleRegionStats(of: engine.renderPreview(ciImage: pureBlack, recipe: rec))
            return (s.meanR, s.meanG, s.meanB)
        }
        let b014 = blackUnderToe(0.014, suffix: "014")
        let b016 = blackUnderToe(0.016, suffix: "016")
        let b020 = blackUnderToe(0.020, suffix: "020")
        XCTAssertLessThan(abs((b016.b - b016.r) - (b014.b - b014.r)), 0.015, "No binary toeLift jump across 0.015")
        XCTAssertGreaterThan(b020.r, 0.012, "Default toeLift = 0.020 must never zero-clip red channel on pure black")
        XCTAssertLessThan(b020.b - b020.r, 0.015, "Pure black at toeLift = 0.020 must remain clean charcoal, not neon cyan")
    }
}
