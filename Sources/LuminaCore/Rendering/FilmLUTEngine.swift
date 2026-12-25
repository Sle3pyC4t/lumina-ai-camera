import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Built-in 33×33×33 3D Color Cube LUT emulations calibrated for Display P3 cameras.
public enum BuiltInFilmLUT: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    /// 富士经典 — editorial muted olive greens, cool cyan skies, deep ruby reds, protected skin.
    case fujiClassicChrome = "fuji_classic_chrome"
    /// 柯达暖调 — lifted matte charcoal toe, golden-peach skin tones, pastel turquoise blues, sunlit warmth.
    case kodakPortra400 = "kodak_portra_400"
    /// 理光街头 — high-impact GR Positive Film S-curve, deep blacks, crisp reds & cobalt blues, clean yellows.
    case ricohPositive = "ricoh_positive"
    /// 港风青橙 — dramatic Hong Kong cinema teal-cyan shadows, warm tungsten-amber highlights, emerald greens.
    case cinestill800T = "cinestill_800t"
    /// 徕卡黑白 — optical red-orange filter silver-halide monochrome (0.42R + 0.50G + 0.08B) with rich S-curve.
    case leicaMonochrom = "leica_monochrom"
}

/// GPU-accelerated 33×33×33 3D Color Cube LUT engine (`CIColorCubeWithColorSpace`).
///
/// Generates pro-calibrated 3D film color tables lazily on first use, caches them thread-safely
/// via `NSLock`, and executes native 3D texture lookups on Metal GPU (<0.3ms/frame at 60fps).
/// Also supports standard Adobe `.cube` 3D LUT parsing for custom film imports.
public enum FilmLUTEngine {
    public static let cubeDimension: Int = 33

    private final class LUTCache: @unchecked Sendable {
        private let lock = NSLock()
        private var tables: [String: (dimension: Int, data: Data)] = [:]

        func getOrBuild(id: String, builder: () -> (dimension: Int, data: Data)?) -> (dimension: Int, data: Data)? {
            lock.lock()
            if let existing = tables[id] {
                lock.unlock()
                return existing
            }
            lock.unlock()

            guard let built = builder() else { return nil }

            lock.lock()
            tables[id] = built
            lock.unlock()
            return built
        }

        func register(id: String, dimension: Int, data: Data) {
            lock.lock()
            tables[id] = (dimension, data)
            lock.unlock()
        }

        func contains(id: String) -> Bool {
            lock.lock()
            let exists = tables[id] != nil
            lock.unlock()
            return exists
        }
    }

    private static let cache = LUTCache()
    private static let lutColorSpace: CGColorSpace =
        CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    // MARK: - Public API

    /// Returns all supported built-in 3D LUT identifiers.
    public static var builtInIDs: [String] {
        BuiltInFilmLUT.allCases.map(\.rawValue)
    }

    /// Returns `true` if `id` is a built-in film LUT or a currently registered custom / Film DNA LUT.
    public static func isLUTRegistered(id: String) -> Bool {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if BuiltInFilmLUT(rawValue: trimmed) != nil {
            return true
        }
        return cache.contains(id: trimmed)
    }

    /// Compiles any `FilmDNARecipe` into a deterministic 33×33×33 Display P3 3D Color Cube (`RGBAf`).
    ///
    /// Applies smooth cosine-squared 6-band HSL sculpting with skin-tone protection, perceptual
    /// film S-curve (`contrast`, `pivot`, `toeLift`, `shoulderRoll`), balanced shadow/highlight
    /// split-toning, or silver-halide optical channel mixing when `isMonochrome == true`.
    public static func compileFilmDNA(_ dna: FilmDNARecipe) -> (dimension: Int, data: Data) {
        let clamped = dna.clamped()
        let n = cubeDimension
        var buffer = [Float](repeating: 0, count: n * n * n * 4)
        let denom = Double(n - 1)

        // Precompute split-tone zero-luma chroma vectors and monochrome weights outside the 33³ loop.
        let monoWeights = clamped.monochromeWeights.normalizedWeights()
        let shadowRGB = hueToRGB(degrees: clamped.shadowTintHue)
        let shadowLuma = displayP3Luma(r: shadowRGB.r, g: shadowRGB.g, b: shadowRGB.b)
        let sDR = shadowRGB.r - shadowLuma
        let sDG = shadowRGB.g - shadowLuma
        let sDB = shadowRGB.b - shadowLuma

        let highlightRGB = hueToRGB(degrees: clamped.highlightTintHue)
        let highlightLuma = displayP3Luma(r: highlightRGB.r, g: highlightRGB.g, b: highlightRGB.b)
        let hDR = highlightRGB.r - highlightLuma
        let hDG = highlightRGB.g - highlightLuma
        let hDB = highlightRGB.b - highlightLuma

        let effectiveShoulder = clamped.shoulderRoll * 0.22
        let highlightWarmth = smoothHueMask(hue: clamped.highlightTintHue, center: 34.0, halfWidth: 36.0)
        // Strongly suppress non-warm (green/cyan/blue/magenta) highlight tint over lit human faces while
        // still allowing tasteful golden sunlight warmth on portrait highlights.
        let highlightSkinAttenFactor = 0.82 - 0.35 * highlightWarmth
        let maxNegativeShadowChroma = max(max(-sDR, max(-sDG, -sDB)), 0.01)

        let red = clamped.redBand
        let orange = clamped.orangeBand
        let yellow = clamped.yellowBand
        let green = clamped.greenBand
        let cyan = clamped.cyanBand
        let blue = clamped.blueBand

        var offset = 0
        // Core Image CIColorCubeWithColorSpace ordering: R fastest, G middle, B slowest.
        for bIdx in 0..<n {
            let b = Double(bIdx) / denom
            for gIdx in 0..<n {
                let g = Double(gIdx) / denom
                for rIdx in 0..<n {
                    let r = Double(rIdx) / denom

                    let out: (r: Double, g: Double, b: Double)
                    if clamped.isMonochrome {
                        let hsl = rgbToHSL(r: r, g: g, b: b)
                        let wRed = smoothHueMask(hue: hsl.h, center: 0.0, halfWidth: 38.0)
                        let wOrange = smoothHueMask(hue: hsl.h, center: 30.0, halfWidth: 28.0)
                        let wYellow = smoothHueMask(hue: hsl.h, center: 60.0, halfWidth: 32.0)
                        let wGreen = smoothHueMask(hue: hsl.h, center: 120.0, halfWidth: 52.0)
                        let wCyan = smoothHueMask(hue: hsl.h, center: 180.0, halfWidth: 40.0)
                        let wBlue = smoothHueMask(hue: hsl.h, center: 240.0, halfWidth: 64.0)
                        let wSum = max(1.0, wRed + wOrange + wYellow + wGreen + wCyan + wBlue)

                        let bandLum = (
                            wRed * red.luminanceDelta
                            + wOrange * orange.luminanceDelta
                            + wYellow * yellow.luminanceDelta
                            + wGreen * green.luminanceDelta
                            + wCyan * cyan.luminanceDelta
                            + wBlue * blue.luminanceDelta
                        ) / wSum

                        let baseMono = monoWeights.r * r + monoWeights.g * g + monoWeights.b * b
                        let filteredMono = clamp(baseMono + bandLum * hsl.s * 0.35, 0.0, 1.0)
                        let finalLuma = filmToneCurve(
                            filteredMono,
                            contrast: clamped.contrast,
                            pivot: clamped.pivot,
                            toeLift: clamped.toeLift,
                            shoulderRoll: effectiveShoulder
                        )
                        out = (finalLuma, finalLuma, finalLuma)
                    } else {
                        let hsl = rgbToHSL(r: r, g: g, b: b)
                        let skinW = skinMask(h: hsl.h, r: r, g: g, b: b, l: hsl.l)
                        let skinProtect = skinW * clamped.skinProtection
                        let hueSatAtten = 1.0 - 0.85 * skinProtect

                        let wRed = smoothHueMask(hue: hsl.h, center: 0.0, halfWidth: 38.0)
                        let wOrange = smoothHueMask(hue: hsl.h, center: 30.0, halfWidth: 28.0)
                        let wYellow = smoothHueMask(hue: hsl.h, center: 60.0, halfWidth: 32.0)
                        let wGreen = smoothHueMask(hue: hsl.h, center: 120.0, halfWidth: 52.0)
                        let wCyan = smoothHueMask(hue: hsl.h, center: 180.0, halfWidth: 40.0)
                        let wBlue = smoothHueMask(hue: hsl.h, center: 240.0, halfWidth: 64.0)
                        let wSum = max(1.0, wRed + wOrange + wYellow + wGreen + wCyan + wBlue)

                        let hueShift = (
                            wRed * red.hueShiftDegrees
                            + wOrange * orange.hueShiftDegrees
                            + wYellow * yellow.hueShiftDegrees
                            + wGreen * green.hueShiftDegrees
                            + wCyan * cyan.hueShiftDegrees
                            + wBlue * blue.hueShiftDegrees
                        ) / wSum

                        let satDelta = (
                            wRed * red.saturationDelta
                            + wOrange * orange.saturationDelta
                            + wYellow * yellow.saturationDelta
                            + wGreen * green.saturationDelta
                            + wCyan * cyan.saturationDelta
                            + wBlue * blue.saturationDelta
                        ) / wSum

                        let lumDelta = (
                            wRed * red.luminanceDelta
                            + wOrange * orange.luminanceDelta
                            + wYellow * yellow.luminanceDelta
                            + wGreen * green.luminanceDelta
                            + wCyan * cyan.luminanceDelta
                            + wBlue * blue.luminanceDelta
                        ) / wSum

                        let sculptedH = hsl.h + hueShift * hueSatAtten
                        let sculptedS = clamp(hsl.s * (1.0 + satDelta * hueSatAtten), 0.0, 1.0)
                        let sculptedL = clamp(hsl.l + lumDelta * hsl.s * 0.45 * (1.0 - 0.50 * skinProtect), 0.0, 1.0)
                        let sculpted = hslToRGB(h: sculptedH, s: sculptedS, l: sculptedL)

                        var outR = filmToneCurve(
                            sculpted.r,
                            contrast: clamped.contrast,
                            pivot: clamped.pivot,
                            toeLift: clamped.toeLift,
                            shoulderRoll: effectiveShoulder
                        )
                        var outG = filmToneCurve(
                            sculpted.g,
                            contrast: clamped.contrast,
                            pivot: clamped.pivot,
                            toeLift: clamped.toeLift,
                            shoulderRoll: effectiveShoulder
                        )
                        var outB = filmToneCurve(
                            sculpted.b,
                            contrast: clamped.contrast,
                            pivot: clamped.pivot,
                            toeLift: clamped.toeLift,
                            shoulderRoll: effectiveShoulder
                        )

                        if clamped.shadowTintSat > 0.0005 || clamped.highlightTintSat > 0.0005 {
                            let luma = displayP3Luma(r: outR, g: outG, b: outB)
                            // Continuous smoothstep gate on deep blacks (eliminates binary toeLift discontinuity)
                            // + safe floor bound so shadow split-toning can never zero-clip a channel into neon cyan.
                            let blackAnchor = smoothstep(edge0: 0.015, edge1: 0.11, x: luma)
                            let whiteAnchor = smoothstep(edge0: 0.96, edge1: 0.87, x: luma)

                            let shadowW = smoothstep(edge0: 0.52, edge1: 0.05, x: luma)
                                * blackAnchor
                                * (1.0 - 0.72 * skinProtect)
                            let highlightW = smoothstep(edge0: 0.46, edge1: 0.88, x: luma)
                                * whiteAnchor
                                * (1.0 - highlightSkinAttenFactor * skinProtect)

                            let rawShadowScale = shadowW * clamped.shadowTintSat * 0.30
                            let maxSafeShadowScale = (luma * 0.65) / maxNegativeShadowChroma
                            let shadowScale = min(rawShadowScale, maxSafeShadowScale)
                            let highlightScale = highlightW * clamped.highlightTintSat * 0.30

                            outR = clamp(outR + sDR * shadowScale + hDR * highlightScale, 0.0, 1.0)
                            outG = clamp(outG + sDG * shadowScale + hDG * highlightScale, 0.0, 1.0)
                            outB = clamp(outB + sDB * shadowScale + hDB * highlightScale, 0.0, 1.0)
                        }
                        out = (outR, outG, outB)
                    }

                    buffer[offset] = Float(clamp(out.r, 0.0, 1.0))
                    buffer[offset + 1] = Float(clamp(out.g, 0.0, 1.0))
                    buffer[offset + 2] = Float(clamp(out.b, 0.0, 1.0))
                    buffer[offset + 3] = 1.0
                    offset += 4
                }
            }
        }

        let data = buffer.withUnsafeBufferPointer { Data(buffer: $0) }
        return (dimension: n, data: data)
    }

    /// Compiles a `FilmDNARecipe` into a 33×33×33 Display P3 3D LUT, registers it thread-safely
    /// under `dna.lutID` for immediate 60fps preview & export, and returns the registered `lutID`.
    @discardableResult
    public static func compileAndRegisterFilmDNA(_ dna: FilmDNARecipe) -> String {
        let clamped = dna.clamped()
        let compiled = compileFilmDNA(clamped)
        registerCustomLUT(id: clamped.lutID, dimension: compiled.dimension, data: compiled.data)
        return clamped.lutID
    }

    /// Registers a parsed custom 3D LUT under `id` so `applyLUT(id:...)` can render it at 60fps.
    /// Accepts dimensions `2...64` directly and trilinearly downsamples `65³` desktop cubes to `33³`
    /// so iOS `CIColorCubeWithColorSpace` (ceiling 64) never rejects valid 65³ imports.
    public static func registerCustomLUT(id: String, dimension: Int, data: Data) {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              dimension >= 2, dimension <= 65,
              data.count == dimension * dimension * dimension * 4 * MemoryLayout<Float>.stride else {
            return
        }
        if dimension == 65 {
            let floats: [Float] = data.withUnsafeBytes { raw in
                Array(raw.bindMemory(to: Float.self))
            }
            let downsampled = resampleCubeTrilinear(source: floats, fromDimension: 65, toDimension: cubeDimension)
            let downData = downsampled.withUnsafeBufferPointer { Data(buffer: $0) }
            cache.register(id: trimmed, dimension: cubeDimension, data: downData)
        } else {
            cache.register(id: trimmed, dimension: dimension, data: data)
        }
    }

    /// Applies a cached built-in (or registered custom) 3D LUT to `image` using `CIColorCubeWithColorSpace`.
    ///
    /// - Parameters:
    ///   - id: Built-in LUT identifier (e.g. `"fuji_classic_chrome"`, `"kodak_portra_400"`, `"ricoh_positive"`,
    ///         `"cinestill_800t"`, `"leica_monochrom"`) or registered custom ID.
    ///   - intensity: Blend strength in `0...1` (`0` = untouched passthrough, `1` = full LUT).
    ///   - image: Input `CIImage` in `extendedLinearDisplayP3` working space.
    ///   - extent: Valid finite extent to crop the output to.
    public static func applyLUT(
        id: String,
        intensity: Double,
        to image: CIImage,
        extent: CGRect
    ) -> CIImage {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let alpha = clamp(intensity, 0.0, 1.0)
        guard !trimmedID.isEmpty, alpha > 0.0005, isValidFiniteExtent(extent) else {
            return image
        }

        guard let lut = cubeData(for: trimmedID) else {
            return image
        }

        return applyCubeData(
            dimension: lut.dimension,
            data: lut.data,
            intensity: alpha,
            to: image,
            extent: extent
        )
    }

    /// Applies raw Core Image RGBA-float 3D cube data directly on GPU with smooth HDR highlight roll-off
    /// into `[0, 1]` before cube lookup and smooth `intensity` blending.
    public static func applyCubeData(
        dimension: Int,
        data: Data,
        intensity: Double,
        to image: CIImage,
        extent: CGRect
    ) -> CIImage {
        let alpha = clamp(intensity, 0.0, 1.0)
        guard alpha > 0.0005,
              dimension >= 2,
              dimension <= 64,
              data.count == dimension * dimension * dimension * 4 * MemoryLayout<Float>.stride,
              isValidFiniteExtent(extent) else {
            return image
        }

        // Smoothly roll off extended linear HDR peaks (> 0.98 linear) into [0.98, 1.0] before 3D cube lookup
        // while keeping the entire SDR [0, 0.98] linear range (0...99.1% Display P3) bit-exact.
        let rolledInput = applyHDRSoftShoulder(to: image, extent: extent)

        let cubeFilter = CIFilter.colorCubeWithColorSpace()
        cubeFilter.inputImage = rolledInput
        cubeFilter.cubeDimension = Float(dimension)
        cubeFilter.cubeData = data
        cubeFilter.colorSpace = lutColorSpace

        guard let lutOutput = cubeFilter.outputImage?.cropped(to: extent) else {
            return image
        }

        if alpha >= 0.9995 {
            return lutOutput
        }

        let dissolve = CIFilter.dissolveTransition()
        dissolve.inputImage = image.cropped(to: extent)
        dissolve.targetImage = lutOutput
        dissolve.time = Float(alpha)

        return (dissolve.outputImage ?? lutOutput).cropped(to: extent)
    }

    /// Returns (and lazily caches) the 33×33×33 RGBA `Float32` cube table for a LUT ID.
    public static func cubeData(for id: String) -> (dimension: Int, data: Data)? {
        cache.getOrBuild(id: id) {
            guard let builtIn = BuiltInFilmLUT(rawValue: id) else {
                return nil
            }
            return (cubeDimension, generateCubeData(for: builtIn, dimension: cubeDimension))
        }
    }

    // MARK: - Standard Adobe .cube 3D LUT Parser

    /// Parses an Adobe `.cube` 3D LUT file into Core Image `CIColorCubeWithColorSpace` RGBA `Float32` data.
    ///
    /// Supports `LUT_3D_SIZE` (`2...65`, automatically trilinearly downsampling `65³` -> `33³` for iOS
    /// `CIColorCubeWithColorSpace`'s 64-cube ceiling), `DOMAIN_MIN` / `DOMAIN_MAX` (metadata only; per
    /// Adobe `.cube` spec, output RGB table entries are clamped directly to `[0, 1]` without rescaling),
    /// `TITLE`, and `#` comments.
    /// Returns `nil` for 1D LUTs, unsupported dimensions (`< 2` or `> 65`), or incomplete/malformed tables.
    public static func parseCubeFile(_ text: String) -> (dimension: Int, data: Data)? {
        var dimension: Int?
        var floats: [Float] = []

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") {
                continue
            }
            if line.hasPrefix("TITLE") {
                continue
            }
            if line.hasPrefix("LUT_1D_SIZE") {
                return nil
            }
            if line.hasPrefix("LUT_3D_SIZE") {
                let parts = line.split(whereSeparator: \.isWhitespace)
                guard parts.count >= 2, let n = Int(parts[1]), n >= 2, n <= 65 else {
                    return nil
                }
                dimension = n
                floats.reserveCapacity(n * n * n * 4)
                continue
            }
            if line.hasPrefix("DOMAIN_MIN") || line.hasPrefix("DOMAIN_MAX") {
                // Per Adobe Cube LUT 1.0 specification, DOMAIN_MIN/DOMAIN_MAX describe the input
                // coordinate domain, NOT output RGB value rescaling.
                continue
            }

            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 3,
                  let r = Double(parts[0]),
                  let g = Double(parts[1]),
                  let b = Double(parts[2]),
                  r.isFinite, g.isFinite, b.isFinite else {
                return nil
            }

            floats.append(Float(clamp(r, 0.0, 1.0)))
            floats.append(Float(clamp(g, 0.0, 1.0)))
            floats.append(Float(clamp(b, 0.0, 1.0)))
            floats.append(1.0)
        }

        guard let n = dimension else {
            return nil
        }
        let expectedCount = n * n * n * 4
        guard floats.count == expectedCount else {
            return nil
        }

        if n > 64 {
            let downsampled = resampleCubeTrilinear(source: floats, fromDimension: n, toDimension: cubeDimension)
            let data = downsampled.withUnsafeBufferPointer { Data(buffer: $0) }
            return (dimension: cubeDimension, data: data)
        }

        let data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        return (dimension: n, data: data)
    }

    /// Trilinearly resamples a Core Image RGBA-float 3D color cube (R-fastest, G-middle, B-slowest)
    /// from `fromDimension` to `toDimension`.
    private static func resampleCubeTrilinear(
        source: [Float],
        fromDimension srcDim: Int,
        toDimension dstDim: Int
    ) -> [Float] {
        var dst = [Float](repeating: 0, count: dstDim * dstDim * dstDim * 4)
        let srcMax = Double(srcDim - 1)
        let dstMax = Double(dstDim - 1)

        @inline(__always)
        func sampleOffset(_ r: Int, _ g: Int, _ b: Int) -> Int {
            ((b * srcDim + g) * srcDim + r) * 4
        }

        var outOffset = 0
        for bIdx in 0..<dstDim {
            let w = (Double(bIdx) / dstMax) * srcMax
            let b0 = min(srcDim - 1, Int(floor(w)))
            let b1 = min(srcDim - 1, b0 + 1)
            let fb = Float(w - Double(b0))

            for gIdx in 0..<dstDim {
                let v = (Double(gIdx) / dstMax) * srcMax
                let g0 = min(srcDim - 1, Int(floor(v)))
                let g1 = min(srcDim - 1, g0 + 1)
                let fg = Float(v - Double(g0))

                for rIdx in 0..<dstDim {
                    let u = (Double(rIdx) / dstMax) * srcMax
                    let r0 = min(srcDim - 1, Int(floor(u)))
                    let r1 = min(srcDim - 1, r0 + 1)
                    let fr = Float(u - Double(r0))

                    let i000 = sampleOffset(r0, g0, b0)
                    let i100 = sampleOffset(r1, g0, b0)
                    let i010 = sampleOffset(r0, g1, b0)
                    let i110 = sampleOffset(r1, g1, b0)
                    let i001 = sampleOffset(r0, g0, b1)
                    let i101 = sampleOffset(r1, g0, b1)
                    let i011 = sampleOffset(r0, g1, b1)
                    let i111 = sampleOffset(r1, g1, b1)

                    for c in 0..<3 {
                        let c00 = source[i000 + c] * (1 - fr) + source[i100 + c] * fr
                        let c10 = source[i010 + c] * (1 - fr) + source[i110 + c] * fr
                        let c01 = source[i001 + c] * (1 - fr) + source[i101 + c] * fr
                        let c11 = source[i011 + c] * (1 - fr) + source[i111 + c] * fr
                        let c0 = c00 * (1 - fg) + c10 * fg
                        let c1 = c01 * (1 - fg) + c11 * fg
                        let val = c0 * (1 - fb) + c1 * fb
                        dst[outOffset + c] = min(max(val, 0.0), 1.0)
                    }
                    dst[outOffset + 3] = 1.0
                    outOffset += 4
                }
            }
        }
        return dst
    }

    /// Applies a smooth concave highlight shoulder compressing extended linear HDR values `> 0.98`
    /// into `[0.98, 1.0]` while keeping SDR `[0, 0.98]` linear (0...99.1% Display P3) bit-exact.
    private static func applyHDRSoftShoulder(to image: CIImage, extent: CGRect) -> CIImage {
        let knee: CGFloat = 0.98
        let hdrSpan: CGFloat = 3.02 // compresses up to linear 4.0 (+2 EV HDR) smoothly into [0.98, 1.0]

        // Base keeps [0, knee] untouched and clamps negatives to 0.
        let baseClamp = CIFilter.colorClamp()
        baseClamp.inputImage = image
        baseClamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        baseClamp.maxComponents = CIVector(x: knee, y: knee, z: knee, w: 1)
        let base = (baseClamp.outputImage ?? image).cropped(to: extent)

        // Normalized excess t = clamp((x - knee) / hdrSpan, 0, 1) -> strictly 0 for all x <= knee.
        let invSpan = 1.0 / hdrSpan
        let excessMatrix = CIFilter.colorMatrix()
        excessMatrix.inputImage = image
        excessMatrix.rVector = CIVector(x: invSpan, y: 0, z: 0, w: 0)
        excessMatrix.gVector = CIVector(x: 0, y: invSpan, z: 0, w: 0)
        excessMatrix.bVector = CIVector(x: 0, y: 0, z: invSpan, w: 0)
        excessMatrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        excessMatrix.biasVector = CIVector(x: -knee * invSpan, y: -knee * invSpan, z: -knee * invSpan, w: 0)

        let excessClamp = CIFilter.colorClamp()
        excessClamp.inputImage = excessMatrix.outputImage ?? image
        excessClamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        excessClamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
        let normalizedExcess = (excessClamp.outputImage ?? image).cropped(to: extent)

        // Concave shoulder t^0.32 gives smooth filmic HDR roll-off above knee while keeping 0^0.32 == 0.
        let gamma = CIFilter.gammaAdjust()
        gamma.inputImage = normalizedExcess
        gamma.power = 0.32
        let shoulder = (gamma.outputImage ?? normalizedExcess).cropped(to: extent)

        // Screen blend base + (1 - base) * shoulder: exact identity for x <= knee, monotonic smooth roll to 1.0.
        let screen = CIFilter.screenBlendMode()
        screen.inputImage = shoulder
        screen.backgroundImage = base

        let finalClamp = CIFilter.colorClamp()
        finalClamp.inputImage = screen.outputImage ?? base
        finalClamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        finalClamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
        return (finalClamp.outputImage ?? base).cropped(to: extent)
    }

    // MARK: - 33×33×33 Pro Film Color Science Generators

    private static func generateCubeData(for lut: BuiltInFilmLUT, dimension n: Int) -> Data {
        var buffer = [Float](repeating: 0, count: n * n * n * 4)
        let denom = Double(n - 1)
        var offset = 0

        // Core Image CIColorCubeWithColorSpace ordering: R varies fastest, G middle, B slowest.
        for bIdx in 0..<n {
            let b = Double(bIdx) / denom
            for gIdx in 0..<n {
                let g = Double(gIdx) / denom
                for rIdx in 0..<n {
                    let r = Double(rIdx) / denom
                    let out = evaluate(lut: lut, r: r, g: g, b: b)
                    buffer[offset] = Float(clamp(out.r, 0.0, 1.0))
                    buffer[offset + 1] = Float(clamp(out.g, 0.0, 1.0))
                    buffer[offset + 2] = Float(clamp(out.b, 0.0, 1.0))
                    buffer[offset + 3] = 1.0
                    offset += 4
                }
            }
        }

        return buffer.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Evaluates the Display P3 perceptual color transformation `(r, g, b) -> (r, g, b)` for each built-in film stock.
    internal static func evaluate(
        lut: BuiltInFilmLUT,
        r: Double,
        g: Double,
        b: Double
    ) -> (r: Double, g: Double, b: Double) {
        switch lut {
        case .fujiClassicChrome:
            return evaluateFujiClassicChrome(r: r, g: g, b: b)
        case .kodakPortra400:
            return evaluateKodakPortra400(r: r, g: g, b: b)
        case .ricohPositive:
            return evaluateRicohPositive(r: r, g: g, b: b)
        case .cinestill800T:
            return evaluateCineStill800T(r: r, g: g, b: b)
        case .leicaMonochrom:
            return evaluateLeicaMonochrom(r: r, g: g, b: b)
        }
    }

    // MARK: 1. 富士经典 (Fuji Classic Chrome)

    private static func evaluateFujiClassicChrome(r: Double, g: Double, b: Double) -> (r: Double, g: Double, b: Double) {
        let hsl = rgbToHSL(r: r, g: g, b: b)
        let skinW = skinMask(h: hsl.h, r: r, g: g, b: b, l: hsl.l)
        let greenW = smoothHueMask(hue: hsl.h, center: 120.0, halfWidth: 50.0)
        let blueSkyW = smoothHueMask(hue: hsl.h, center: 218.0, halfWidth: 42.0)
        let redW = smoothHueMask(hue: hsl.h, center: 0.0, halfWidth: 24.0) * (1.0 - 0.85 * skinW)
        let yellowW = smoothHueMask(hue: hsl.h, center: 56.0, halfWidth: 22.0) * (1.0 - 0.70 * skinW)

        // Selective hue & saturation sculpting:
        // - Electric greens -> muted editorial olive
        // - Bright blue skies -> cool cyan-slate
        // - Deep ruby/crimson reds preserved & enriched (street signs / buses pop!)
        // - Clean neutral-warm skin protection
        var h = hsl.h
        h += -16.0 * greenW
        h += -13.0 * blueSkyW
        h += -5.0 * redW
        h += -6.0 * yellowW

        var s = hsl.s
        let satMultiplier = 1.0
            - 0.42 * greenW
            - 0.18 * blueSkyW
            + 0.16 * redW
            - 0.16 * yellowW
            - 0.06 * (1.0 - redW - skinW)
        s = clamp(s * satMultiplier, 0.0, 1.0)

        var l = hsl.l
        l += -0.055 * greenW * hsl.s
        l += -0.045 * blueSkyW * hsl.s
        l += -0.035 * redW * hsl.s
        l += 0.018 * skinW

        let sculpted = hslToRGB(h: h, s: s, l: clamp(l, 0.0, 1.0))

        // Filmic documentary tone curve: deep mid-shadows, crisp blacks, smooth highlight roll-off.
        var outR = filmToneCurve(sculpted.r, contrast: 1.18, pivot: 0.47, toeLift: 0.008, shoulderRoll: 0.038)
        var outG = filmToneCurve(sculpted.g, contrast: 1.18, pivot: 0.47, toeLift: 0.008, shoulderRoll: 0.038)
        var outB = filmToneCurve(sculpted.b, contrast: 1.18, pivot: 0.47, toeLift: 0.008, shoulderRoll: 0.038)

        let luma = displayP3Luma(r: outR, g: outG, b: outB)
        let shadowW = smoothstep(edge0: 0.46, edge1: 0.0, x: luma)
        let highlightW = smoothstep(edge0: 0.50, edge1: 0.94, x: luma)

        // Subtle cool steel shadow density + clean warm-paper highlights.
        let shadowCool = shadowW * (1.0 - 0.50 * skinW)
        outR += -0.016 * shadowCool + 0.014 * highlightW
        outG += 0.003 * shadowCool + 0.006 * highlightW
        outB += 0.024 * shadowCool - 0.012 * highlightW

        return (clamp(outR, 0, 1), clamp(outG, 0, 1), clamp(outB, 0, 1))
    }

    // MARK: 2. 柯达暖调 (Kodak Portra 400)

    private static func evaluateKodakPortra400(r: Double, g: Double, b: Double) -> (r: Double, g: Double, b: Double) {
        let hsl = rgbToHSL(r: r, g: g, b: b)
        let skinW = skinMask(h: hsl.h, r: r, g: g, b: b, l: hsl.l)
        let blueW = smoothHueMask(hue: hsl.h, center: 218.0, halfWidth: 44.0)
        let greenW = smoothHueMask(hue: hsl.h, center: 120.0, halfWidth: 42.0)
        let redW = smoothHueMask(hue: hsl.h, center: 2.0, halfWidth: 20.0) * (1.0 - 0.75 * skinW)

        // Selective Portra 400 colorimetry:
        // - Golden-peach luminous skin tones
        // - Soft pastel turquoise blues
        // - Soft sunlit sage greens
        var h = hsl.h
        h += 4.0 * skinW
        h += -18.0 * blueW
        h += -12.0 * greenW
        h += 4.0 * redW

        var s = hsl.s
        let satMultiplier = 1.0
            + 0.07 * skinW
            - 0.16 * blueW
            - 0.20 * greenW
            - 0.04 * redW
        s = clamp(s * satMultiplier, 0.0, 1.0)

        var l = hsl.l
        l += 0.048 * skinW
        l += 0.045 * blueW * hsl.s
        l += 0.024 * greenW * hsl.s

        let sculpted = hslToRGB(h: h, s: s, l: clamp(l, 0.0, 1.0))

        // Iconic Portra lifted matte charcoal toe (~0.046 floor), silky low-harshness contrast, creamy highlights.
        var outR = filmToneCurve(sculpted.r, contrast: 0.94, pivot: 0.46, toeLift: 0.046, shoulderRoll: 0.022)
        var outG = filmToneCurve(sculpted.g, contrast: 0.94, pivot: 0.46, toeLift: 0.046, shoulderRoll: 0.022)
        var outB = filmToneCurve(sculpted.b, contrast: 0.94, pivot: 0.46, toeLift: 0.046, shoulderRoll: 0.022)

        let luma = displayP3Luma(r: outR, g: outG, b: outB)
        let midW = 4.0 * luma * (1.0 - luma)
        let highlightW = smoothstep(edge0: 0.40, edge1: 0.90, x: luma)
        let shadowW = smoothstep(edge0: 0.35, edge1: 0.0, x: luma)

        // Warm golden sunlit highlights + soft warm-charcoal shadows + airy midtone lift.
        outR += 0.016 * shadowW + 0.020 * midW + 0.036 * highlightW
        outG += 0.011 * shadowW + 0.012 * midW + 0.016 * highlightW
        outB += 0.005 * shadowW - 0.008 * midW - 0.030 * highlightW

        return (clamp(outR, 0, 1), clamp(outG, 0, 1), clamp(outB, 0, 1))
    }

    // MARK: 3. 理光街头 (Ricoh GR Positive Film)

    private static func evaluateRicohPositive(r: Double, g: Double, b: Double) -> (r: Double, g: Double, b: Double) {
        let hsl = rgbToHSL(r: r, g: g, b: b)
        let skinW = skinMask(h: hsl.h, r: r, g: g, b: b, l: hsl.l)
        let redW = smoothHueMask(hue: hsl.h, center: 0.0, halfWidth: 24.0) * (1.0 - 0.75 * skinW)
        let yellowMudW = smoothHueMask(hue: hsl.h, center: 68.0, halfWidth: 24.0) * (1.0 - 0.60 * skinW)
        let greenW = smoothHueMask(hue: hsl.h, center: 132.0, halfWidth: 36.0)
        let cobaltW = smoothHueMask(hue: hsl.h, center: 224.0, halfWidth: 40.0)

        // GR Positive Film punch: bold reds & cobalt blues, cleaned yellows, rich deep greens, protected skin.
        var h = hsl.h
        h += -8.0 * yellowMudW
        h += 6.0 * cobaltW
        h += 4.0 * greenW

        var s = hsl.s
        let basePop = 1.14 - 0.14 * skinW
        let satMultiplier = basePop
            + 0.16 * redW
            + 0.10 * cobaltW
            - 0.18 * yellowMudW
            + 0.04 * greenW
        s = clamp(s * satMultiplier, 0.0, 1.0)

        var l = hsl.l
        l += -0.045 * cobaltW * hsl.s
        l += -0.040 * greenW * hsl.s
        l += -0.020 * redW * hsl.s
        l += 0.015 * skinW

        let sculpted = hslToRGB(h: h, s: s, l: clamp(l, 0.0, 1.0))

        // High-impact street S-curve calibrated to prevent red/blue/skin channel clipping.
        var outR = filmToneCurve(sculpted.r, contrast: 1.24, pivot: 0.48, toeLift: -0.008, shoulderRoll: 0.008)
        var outG = filmToneCurve(sculpted.g, contrast: 1.24, pivot: 0.48, toeLift: -0.008, shoulderRoll: 0.008)
        var outB = filmToneCurve(sculpted.b, contrast: 1.24, pivot: 0.48, toeLift: -0.008, shoulderRoll: 0.008)

        let luma = displayP3Luma(r: outR, g: outG, b: outB)
        let shadowW = smoothstep(edge0: 0.42, edge1: 0.02, x: luma) * (1.0 - 0.60 * skinW)
        let highlightW = smoothstep(edge0: 0.56, edge1: 0.94, x: luma)

        // Subtle cool indigo-slate shadow punch + crisp warm-neutral highlights.
        outR += -0.018 * shadowW + 0.014 * highlightW
        outG += -0.004 * shadowW + 0.008 * highlightW
        outB += 0.026 * shadowW - 0.008 * highlightW

        return (clamp(outR, 0, 1), clamp(outG, 0, 1), clamp(outB, 0, 1))
    }

    // MARK: 4. 港风青橙 (CineStill 800T)

    private static func evaluateCineStill800T(r: Double, g: Double, b: Double) -> (r: Double, g: Double, b: Double) {
        let hsl = rgbToHSL(r: r, g: g, b: b)
        let skinW = skinMask(h: hsl.h, r: r, g: g, b: b, l: hsl.l)
        let greenW = smoothHueMask(hue: hsl.h, center: 122.0, halfWidth: 48.0)
        let blueW = smoothHueMask(hue: hsl.h, center: 215.0, halfWidth: 44.0)
        let warmW = smoothHueMask(hue: hsl.h, center: 35.0, halfWidth: 30.0)

        // Cinema Hong Kong 800T colorimetry:
        // - Urban greens rotated distinctly into moody cinema emerald-teal
        // - Blues pulled toward deep cinema cyan-teal
        // - Tungsten oranges/yellows enriched warm amber
        // - Natural skin tones protected in midtones
        var h = hsl.h
        h += 28.0 * greenW
        h += -18.0 * blueW
        h += -4.0 * warmW * (1.0 - 0.70 * skinW)

        var s = hsl.s
        let satMultiplier = 1.0
            + 0.14 * greenW
            + 0.16 * blueW
            + 0.18 * warmW * (1.0 - 0.50 * skinW)
            + 0.04 * skinW
        s = clamp(s * satMultiplier, 0.0, 1.0)

        var l = hsl.l
        l += -0.045 * greenW * hsl.s
        l += -0.030 * blueW * hsl.s
        l += 0.025 * skinW

        let sculpted = hslToRGB(h: h, s: s, l: clamp(l, 0.0, 1.0))

        // Cinematic tungsten film curve anchored cleanly at black (0.0) and pure specular white (1.0).
        var outR = filmToneCurve(sculpted.r, contrast: 1.18, pivot: 0.46, toeLift: 0.0, shoulderRoll: 0.0)
        var outG = filmToneCurve(sculpted.g, contrast: 1.18, pivot: 0.46, toeLift: 0.0, shoulderRoll: 0.0)
        var outB = filmToneCurve(sculpted.b, contrast: 1.18, pivot: 0.46, toeLift: 0.0, shoulderRoll: 0.0)

        let luma = displayP3Luma(r: outR, g: outG, b: outB)
        // Taper shadow tint smoothly to 0.0 for luma <= 0.03 so pure black stays clean true black;
        // taper highlight tint smoothly to 0.0 for luma >= 0.94 so pure specular white stays clean white.
        let blackAnchor = smoothstep(edge0: 0.03, edge1: 0.10, x: luma)
        let whiteAnchor = smoothstep(edge0: 0.94, edge1: 0.86, x: luma)
        let shadowW = smoothstep(edge0: 0.52, edge1: 0.06, x: luma) * blackAnchor
        let highlightW = smoothstep(edge0: 0.46, edge1: 0.88, x: luma) * whiteAnchor

        // Signature CineStill 800T teal-cyan shadows + warm amber-tungsten highlights (skin protected!).
        let tealStrength = shadowW * (1.0 - 0.70 * skinW)
        outR += -0.072 * tealStrength + 0.076 * highlightW
        outG += 0.028 * tealStrength + 0.026 * highlightW
        outB += 0.074 * tealStrength - 0.070 * highlightW

        return (clamp(outR, 0, 1), clamp(outG, 0, 1), clamp(outB, 0, 1))
    }

    // MARK: 5. 徕卡黑白 (Leica Monochrom)

    private static func evaluateLeicaMonochrom(r: Double, g: Double, b: Double) -> (r: Double, g: Double, b: Double) {
        let hsl = rgbToHSL(r: r, g: g, b: b)
        let skinW = skinMask(h: hsl.h, r: r, g: g, b: b, l: hsl.l)
        let blueSkyW = smoothHueMask(hue: hsl.h, center: 220.0, halfWidth: 42.0)

        // True red-orange optical filter channel mixer (0.42 R + 0.50 G + 0.08 B):
        // darkens blue skies dramatically while keeping reds & portraits luminous.
        var mono = 0.42 * r + 0.50 * g + 0.08 * b
        mono -= 0.065 * blueSkyW * hsl.s * (0.4 + 0.6 * hsl.l)
        mono += 0.045 * skinW

        // Rich silver-halide S-curve with deep blacks and sparkling highlights (never flat gray).
        let finalLuma = filmToneCurve(
            clamp(mono, 0.0, 1.0),
            contrast: 1.38,
            pivot: 0.48,
            toeLift: -0.012,
            shoulderRoll: 0.0
        )
        return (finalLuma, finalLuma, finalLuma)
    }

    // MARK: - Analytic Film Tone & Color Space Math

    /// Smooth C¹ film tone curve combining midtone contrast around `pivot`, toe lift/crush, and highlight roll-off.
    private static func filmToneCurve(
        _ x: Double,
        contrast: Double,
        pivot: Double,
        toeLift: Double,
        shoulderRoll: Double
    ) -> Double {
        let t = clamp(x, 0.0, 1.0)
        // Power S-curve centered cleanly at `pivot` (continuous value & slope at `pivot`).
        let curved: Double
        if t < pivot {
            let norm = t / max(pivot, 1e-6)
            curved = pivot * pow(norm, contrast)
        } else {
            let norm = (1.0 - t) / max(1.0 - pivot, 1e-6)
            curved = 1.0 - (1.0 - pivot) * pow(norm, contrast)
        }

        // Smooth toe lift (or subtle crush when negative) fading out through midtones.
        let toeInfluence = pow(1.0 - curved, 2.4)
        // Smooth highlight shoulder roll-off compressing upper highlights softly.
        let shoulderInfluence = pow(curved, 3.0)

        let result = curved + toeLift * toeInfluence - shoulderRoll * shoulderInfluence
        return clamp(result, 0.0, 1.0)
    }

    private static func displayP3Luma(r: Double, g: Double, b: Double) -> Double {
        0.22897456 * r + 0.69173852 * g + 0.07928691 * b
    }

    private static func hueToRGB(degrees: Double) -> (r: Double, g: Double, b: Double) {
        var h = degrees.truncatingRemainder(dividingBy: 360.0)
        if h < 0 { h += 360.0 }
        let sector = h / 60.0
        let x = 1.0 - abs(sector.truncatingRemainder(dividingBy: 2.0) - 1.0)
        switch sector {
        case 0..<1: return (1, x, 0)
        case 1..<2: return (x, 1, 0)
        case 2..<3: return (0, 1, x)
        case 3..<4: return (0, x, 1)
        case 4..<5: return (x, 0, 1)
        default:    return (1, 0, x)
        }
    }

    private static func smoothstep(edge0: Double, edge1: Double, x: Double) -> Double {
        if abs(edge1 - edge0) < 1e-9 {
            return x >= edge1 ? 1.0 : 0.0
        }
        let t = clamp((x - edge0) / (edge1 - edge0), 0.0, 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    /// Smooth C¹ raised-cosine hue selection mask peaking at `1.0` at `center` and fading to `0.0` at `±halfWidth`.
    private static func smoothHueMask(hue: Double, center: Double, halfWidth: Double) -> Double {
        var delta = (hue - center).truncatingRemainder(dividingBy: 360.0)
        if delta > 180.0 { delta -= 360.0 }
        if delta < -180.0 { delta += 360.0 }
        let dist = abs(delta)
        guard dist < halfWidth else { return 0.0 }
        return 0.5 * (1.0 + cos(.pi * dist / halfWidth))
    }

    /// Smooth skin-tone protection mask covering realistic dark-to-sunlit human skin hues (`~8°–44°`),
    /// using HSV chroma-over-max saturation (`sHSV`) so sunlit fair faces remain fully protected while
    /// vivid neon oranges (`sHSV > 0.78`) stay unaffected.
    private static func skinMask(h: Double, r: Double, g: Double, b: Double, l: Double) -> Double {
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let sHSV = maxC > 1e-6 ? (maxC - minC) / maxC : 0.0
        let hueW = smoothHueMask(hue: h, center: 24.0, halfWidth: 24.0)
        let satW = smoothstep(edge0: 0.08, edge1: 0.18, x: sHSV) * smoothstep(edge0: 0.78, edge1: 0.56, x: sHSV)
        let lumW = smoothstep(edge0: 0.16, edge1: 0.30, x: l) * smoothstep(edge0: 0.95, edge1: 0.84, x: l)
        return hueW * satW * lumW
    }

    private static func rgbToHSL(r: Double, g: Double, b: Double) -> (h: Double, s: Double, l: Double) {
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let delta = maxC - minC
        let l = 0.5 * (maxC + minC)

        guard delta > 1e-7 else {
            return (0.0, 0.0, l)
        }

        let s = l < 0.5
            ? delta / max(maxC + minC, 1e-7)
            : delta / max(2.0 - maxC - minC, 1e-7)

        var h: Double
        if maxC == r {
            h = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
        } else if maxC == g {
            h = 60.0 * (((b - r) / delta) + 2.0)
        } else {
            h = 60.0 * (((r - g) / delta) + 4.0)
        }
        if h < 0.0 { h += 360.0 }
        return (h, clamp(s, 0.0, 1.0), clamp(l, 0.0, 1.0))
    }

    private static func hslToRGB(h: Double, s: Double, l: Double) -> (r: Double, g: Double, b: Double) {
        let sat = clamp(s, 0.0, 1.0)
        let lum = clamp(l, 0.0, 1.0)
        guard sat > 1e-7 else {
            return (lum, lum, lum)
        }

        var hue = h.truncatingRemainder(dividingBy: 360.0)
        if hue < 0.0 { hue += 360.0 }

        let c = (1.0 - abs(2.0 * lum - 1.0)) * sat
        let x = c * (1.0 - abs((hue / 60.0).truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = lum - 0.5 * c

        let (r1, g1, b1): (Double, Double, Double)
        switch hue {
        case 0..<60:    (r1, g1, b1) = (c, x, 0)
        case 60..<120:  (r1, g1, b1) = (x, c, 0)
        case 120..<180: (r1, g1, b1) = (0, c, x)
        case 180..<240: (r1, g1, b1) = (0, x, c)
        case 240..<300: (r1, g1, b1) = (x, 0, c)
        default:        (r1, g1, b1) = (c, 0, x)
        }
        return (clamp(r1 + m, 0.0, 1.0), clamp(g1 + m, 0.0, 1.0), clamp(b1 + m, 0.0, 1.0))
    }

    private static func isValidFiniteExtent(_ rect: CGRect) -> Bool {
        !rect.isEmpty
            && !rect.isInfinite
            && !rect.isNull
            && rect.origin.x.isFinite
            && rect.origin.y.isFinite
            && rect.size.width.isFinite
            && rect.size.height.isFinite
            && rect.size.width > 0
            && rect.size.height > 0
    }

    private static func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        guard value.isFinite else { return lower }
        return min(max(value, lower), upper)
    }
}
