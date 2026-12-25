import Foundation

// MARK: - Internal Numeric & Resilient Decoding Helpers

internal func clampFinite(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
    guard value.isFinite else { return fallback }
    return min(max(value, range.lowerBound), range.upperBound)
}

internal func clampFinite(_ value: Float, to range: ClosedRange<Float>, fallback: Float) -> Float {
    guard value.isFinite else { return fallback }
    return min(max(value, range.lowerBound), range.upperBound)
}

internal extension KeyedDecodingContainer {
    func decodeLossyDouble(forKey key: Key) -> Double? {
        if let value = try? decodeIfPresent(Double.self, forKey: key) {
            return value.isFinite ? value : nil
        }
        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return Double(value)
        }
        if let raw = try? decodeIfPresent(String.self, forKey: key),
           let parsed = Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
           parsed.isFinite {
            return parsed
        }
        return nil
    }

    func decodeLossyFloat(forKey key: Key) -> Float? {
        guard let value = decodeLossyDouble(forKey: key) else { return nil }
        return Float(value)
    }

    func decodeLossyInt(forKey key: Key) -> Int? {
        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return value
        }
        if let value = try? decodeIfPresent(Double.self, forKey: key), value.isFinite {
            return Int(value.rounded())
        }
        if let raw = try? decodeIfPresent(String.self, forKey: key),
           let parsed = Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
           parsed.isFinite {
            return Int(parsed.rounded())
        }
        return nil
    }
}

// MARK: - AspectRatioPreset

/// Supported crop aspect ratio presets for non-destructive framing.
public enum AspectRatioPreset: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case original = "original"
    case ratio4x3 = "4:3"
    case ratio3x2 = "3:2"
    case ratio16x9 = "16:9"
    case ratio1x1 = "1:1"
    case ratio9x16 = "9:16"
    case ratio3x4 = "3:4"
    case ratio4x5 = "4:5"
    case ratio239x100 = "2.39:1"

    /// Width-to-height ratio, or `nil` when preserving the original image aspect ratio.
    public var numericRatio: Double? {
        switch self {
        case .original: return nil
        case .ratio4x3: return 4.0 / 3.0
        case .ratio3x2: return 3.0 / 2.0
        case .ratio16x9: return 16.0 / 9.0
        case .ratio1x1: return 1.0
        case .ratio9x16: return 9.0 / 16.0
        case .ratio3x4: return 3.0 / 4.0
        case .ratio4x5: return 4.0 / 5.0
        case .ratio239x100: return 2.39
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let raw = try? container.decode(String.self) else {
            self = .original
            return
        }
        let normalized = raw
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "×", with: ":")
            .replacingOccurrences(of: "x", with: ":")
        if let exact = AspectRatioPreset(rawValue: normalized) {
            self = exact
            return
        }
        switch normalized {
        case "square": self = .ratio1x1
        case "cinema", "cinemascope", "anamorphic", "2.35:1", "2.4:1", "2.40:1": self = .ratio239x100
        case "free", "none", "auto", "native", "default", "": self = .original
        default: self = .original
        }
    }
}

// MARK: - GlobalAdjustments

/// Global exposure, tone, white-balance, and color saturation adjustments.
public struct GlobalAdjustments: Codable, Equatable, Hashable, Sendable {
    /// Exposure shift in EV (`-3.0 ... +3.0`, neutral `0.0`).
    public var exposure: Double
    /// Contrast multiplier (`0.5 ... 1.75`, neutral `1.0`).
    public var contrast: Double
    /// Highlights recovery/boost (`-1.0 ... +1.0`, neutral `0.0`).
    public var highlights: Double
    /// Shadows lift/deepen (`-1.0 ... +1.0`, neutral `0.0`).
    public var shadows: Double
    /// Black point shift (`-0.5 ... +0.5`, neutral `0.0`).
    public var blacks: Double
    /// White point shift (`-0.5 ... +0.5`, neutral `0.0`).
    public var whites: Double
    /// Color temperature shift in Kelvin (`-3000 ... +3000`, neutral `0.0`).
    public var temperatureDelta: Double
    /// Green-magenta tint shift (`-100 ... +100`, neutral `0.0`).
    public var tintDelta: Double
    /// Vibrance boost (`-1.0 ... +1.0`, neutral `0.0`).
    public var vibrance: Double
    /// Saturation delta (`-1.0 ... +1.0`, where `0.0` is neutral and `-1.0` is monochrome).
    public var saturation: Double

    public static let identity = GlobalAdjustments()

    public init(
        exposure: Double = 0.0,
        contrast: Double = 1.0,
        highlights: Double = 0.0,
        shadows: Double = 0.0,
        blacks: Double = 0.0,
        whites: Double = 0.0,
        temperatureDelta: Double = 0.0,
        tintDelta: Double = 0.0,
        vibrance: Double = 0.0,
        saturation: Double = 0.0
    ) {
        self.exposure = exposure
        self.contrast = contrast
        self.highlights = highlights
        self.shadows = shadows
        self.blacks = blacks
        self.whites = whites
        self.temperatureDelta = temperatureDelta
        self.tintDelta = tintDelta
        self.vibrance = vibrance
        self.saturation = saturation
    }

    private enum CodingKeys: String, CodingKey {
        case exposure, contrast, highlights, shadows, blacks, whites
        case temperatureDelta, tintDelta, vibrance, saturation
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.exposure = c.decodeLossyDouble(forKey: .exposure) ?? 0.0
        self.contrast = c.decodeLossyDouble(forKey: .contrast) ?? 1.0
        self.highlights = c.decodeLossyDouble(forKey: .highlights) ?? 0.0
        self.shadows = c.decodeLossyDouble(forKey: .shadows) ?? 0.0
        self.blacks = c.decodeLossyDouble(forKey: .blacks) ?? 0.0
        self.whites = c.decodeLossyDouble(forKey: .whites) ?? 0.0
        self.temperatureDelta = c.decodeLossyDouble(forKey: .temperatureDelta) ?? 0.0
        self.tintDelta = c.decodeLossyDouble(forKey: .tintDelta) ?? 0.0
        self.vibrance = c.decodeLossyDouble(forKey: .vibrance) ?? 0.0
        self.saturation = c.decodeLossyDouble(forKey: .saturation) ?? 0.0
    }

    public func clamped() -> GlobalAdjustments {
        GlobalAdjustments(
            exposure: clampFinite(exposure, to: -3.0...3.0, fallback: 0.0),
            contrast: clampFinite(contrast, to: 0.5...1.75, fallback: 1.0),
            highlights: clampFinite(highlights, to: -1.0...1.0, fallback: 0.0),
            shadows: clampFinite(shadows, to: -1.0...1.0, fallback: 0.0),
            blacks: clampFinite(blacks, to: -0.5...0.5, fallback: 0.0),
            whites: clampFinite(whites, to: -0.5...0.5, fallback: 0.0),
            temperatureDelta: clampFinite(temperatureDelta, to: -3000.0...3000.0, fallback: 0.0),
            tintDelta: clampFinite(tintDelta, to: -100.0...100.0, fallback: 0.0),
            vibrance: clampFinite(vibrance, to: -1.0...1.0, fallback: 0.0),
            saturation: clampFinite(saturation, to: -1.0...1.0, fallback: 0.0)
        )
    }

    /// Linearly blends between `.identity` (`strength = 0`) and `self` (`strength = 1`).
    public func interpolated(strength: Double) -> GlobalAdjustments {
        let t = clampFinite(strength, to: 0.0...1.0, fallback: 0.0)
        if t <= 0.0 { return .identity }
        if t >= 1.0 { return self }
        return GlobalAdjustments(
            exposure: exposure * t,
            contrast: 1.0 + (contrast - 1.0) * t,
            highlights: highlights * t,
            shadows: shadows * t,
            blacks: blacks * t,
            whites: whites * t,
            temperatureDelta: temperatureDelta * t,
            tintDelta: tintDelta * t,
            vibrance: vibrance * t,
            saturation: saturation * t
        )
    }
}

// MARK: - SplitToneAdjustments

/// Highlight and shadow split-toning parameters.
public struct SplitToneAdjustments: Codable, Equatable, Hashable, Sendable {
    /// Shadow tint hue in degrees (`0.0 ... 360.0`).
    public var shadowHue: Double
    /// Shadow tint saturation (`0.0 ... 1.0`, neutral `0.0`).
    public var shadowSaturation: Double
    /// Highlight tint hue in degrees (`0.0 ... 360.0`).
    public var highlightHue: Double
    /// Highlight tint saturation (`0.0 ... 1.0`, neutral `0.0`).
    public var highlightSaturation: Double
    /// Shadow/highlight split balance (`-1.0 ... +1.0`, neutral `0.0`).
    public var balance: Double

    public static let identity = SplitToneAdjustments()

    public init(
        shadowHue: Double = 0.0,
        shadowSaturation: Double = 0.0,
        highlightHue: Double = 0.0,
        highlightSaturation: Double = 0.0,
        balance: Double = 0.0
    ) {
        self.shadowHue = shadowHue
        self.shadowSaturation = shadowSaturation
        self.highlightHue = highlightHue
        self.highlightSaturation = highlightSaturation
        self.balance = balance
    }

    private enum CodingKeys: String, CodingKey {
        case shadowHue, shadowSaturation, highlightHue, highlightSaturation, balance
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.shadowHue = c.decodeLossyDouble(forKey: .shadowHue) ?? 0.0
        self.shadowSaturation = c.decodeLossyDouble(forKey: .shadowSaturation) ?? 0.0
        self.highlightHue = c.decodeLossyDouble(forKey: .highlightHue) ?? 0.0
        self.highlightSaturation = c.decodeLossyDouble(forKey: .highlightSaturation) ?? 0.0
        self.balance = c.decodeLossyDouble(forKey: .balance) ?? 0.0
    }

    public func clamped() -> SplitToneAdjustments {
        SplitToneAdjustments(
            shadowHue: clampFinite(shadowHue, to: 0.0...360.0, fallback: 0.0),
            shadowSaturation: clampFinite(shadowSaturation, to: 0.0...1.0, fallback: 0.0),
            highlightHue: clampFinite(highlightHue, to: 0.0...360.0, fallback: 0.0),
            highlightSaturation: clampFinite(highlightSaturation, to: 0.0...1.0, fallback: 0.0),
            balance: clampFinite(balance, to: -1.0...1.0, fallback: 0.0)
        )
    }

    /// Scales split-tone saturations and balance linearly while preserving target hues to prevent hue drift.
    public func interpolated(strength: Double) -> SplitToneAdjustments {
        let t = clampFinite(strength, to: 0.0...1.0, fallback: 0.0)
        if t <= 0.0 { return .identity }
        if t >= 1.0 { return self }
        return SplitToneAdjustments(
            shadowHue: shadowHue,
            shadowSaturation: shadowSaturation * t,
            highlightHue: highlightHue,
            highlightSaturation: highlightSaturation * t,
            balance: balance * t
        )
    }
}

// MARK: - FilmAdjustments

/// Analog film grain, halation bloom, optical vignette, and 3D Color LUT emulation parameters.
public struct FilmAdjustments: Codable, Equatable, Hashable, Sendable {
    /// Film grain intensity (`0.0 ... 1.0`, neutral `0.0`).
    public var grainAmount: Double
    /// Film grain particle scale (`0.5 ... 3.0`, neutral `1.0`).
    public var grainSize: Double
    /// Warm highlight halation bloom amount (`0.0 ... 1.0`, neutral `0.0`).
    public var halationAmount: Double
    /// Optical corner darkening intensity (`0.0 ... 1.0`, neutral `0.0`).
    public var vignetteIntensity: Double
    /// Optional 3D film color LUT identifier (e.g. `"fuji_classic_chrome"`, `"kodak_portra_400"`, `"ricoh_positive"`, `"cinestill_800t"`, `"leica_monochrom"`).
    public var lutID: String?
    /// Blend intensity for the active 3D LUT (`0.0 ... 1.0`, default `1.0`).
    public var lutIntensity: Double

    public static let identity = FilmAdjustments()

    public init(
        grainAmount: Double = 0.0,
        grainSize: Double = 1.0,
        halationAmount: Double = 0.0,
        vignetteIntensity: Double = 0.0,
        lutID: String? = nil,
        lutIntensity: Double = 1.0
    ) {
        self.grainAmount = grainAmount
        self.grainSize = grainSize
        self.halationAmount = halationAmount
        self.vignetteIntensity = vignetteIntensity
        let trimmed = lutID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.lutID = (trimmed?.isEmpty == false) ? trimmed : nil
        self.lutIntensity = lutIntensity
    }

    private enum CodingKeys: String, CodingKey {
        case grainAmount, grainSize, halationAmount, vignetteIntensity, lutID, lutIntensity
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.grainAmount = c.decodeLossyDouble(forKey: .grainAmount) ?? 0.0
        self.grainSize = c.decodeLossyDouble(forKey: .grainSize) ?? 1.0
        self.halationAmount = c.decodeLossyDouble(forKey: .halationAmount) ?? 0.0
        self.vignetteIntensity = c.decodeLossyDouble(forKey: .vignetteIntensity) ?? 0.0
        let rawLutID = (try? c.decodeIfPresent(String.self, forKey: .lutID))?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.lutID = (rawLutID?.isEmpty == false) ? rawLutID : nil
        self.lutIntensity = c.decodeLossyDouble(forKey: .lutIntensity) ?? 1.0
    }

    /// True when no grain, halation, vignette, or active 3D LUT modifies the image.
    public var isIdentity: Bool {
        grainAmount == 0.0
            && grainSize == 1.0
            && halationAmount == 0.0
            && vignetteIntensity == 0.0
            && (lutID == nil || lutIntensity == 0.0)
    }

    public func clamped() -> FilmAdjustments {
        let trimmed = lutID?.trimmingCharacters(in: .whitespacesAndNewlines)
        return FilmAdjustments(
            grainAmount: clampFinite(grainAmount, to: 0.0...1.0, fallback: 0.0),
            grainSize: clampFinite(grainSize, to: 0.5...3.0, fallback: 1.0),
            halationAmount: clampFinite(halationAmount, to: 0.0...1.0, fallback: 0.0),
            vignetteIntensity: clampFinite(vignetteIntensity, to: 0.0...1.0, fallback: 0.0),
            lutID: (trimmed?.isEmpty == false) ? trimmed : nil,
            lutIntensity: clampFinite(lutIntensity, to: 0.0...1.0, fallback: 1.0)
        )
    }

    /// Linearly blends film grain, halation, vignette, and 3D LUT intensity from `.identity` (`0`) to `self` (`1`).
    /// Keeps `lutID` intact for `strength > 0` and clears `lutID = nil` when `strength <= 0`.
    public func interpolated(strength: Double) -> FilmAdjustments {
        let t = clampFinite(strength, to: 0.0...1.0, fallback: 0.0)
        if t <= 0.0 { return .identity }
        if t >= 1.0 { return self }
        let scaledLUTIntensity = (lutID == nil)
            ? 1.0
            : clampFinite(lutIntensity, to: 0.0...1.0, fallback: 1.0) * t
        return FilmAdjustments(
            grainAmount: grainAmount * t,
            grainSize: 1.0 + (grainSize - 1.0) * t,
            halationAmount: halationAmount * t,
            vignetteIntensity: vignetteIntensity * t,
            lutID: lutID,
            lutIntensity: scaledLUTIntensity
        )
    }
}

// MARK: - LocalAdjustments

/// Mask-driven semantic local lighting and virtual bokeh adjustments.
public struct LocalAdjustments: Codable, Equatable, Hashable, Sendable {
    /// Subject/foreground exposure offset in EV (`-2.0 ... +2.0`, neutral `0.0`).
    public var subjectExposure: Double
    /// Subject/skin warmth shift in Kelvin (`-1500 ... +1500`, neutral `0.0`).
    public var subjectWarmth: Double
    /// Background exposure offset in EV (`-2.5 ... +2.0`, neutral `0.0`).
    public var backgroundExposure: Double
    /// Virtual bokeh / depth-masked background blur radius in pixels (`0.0 ... 30.0`, neutral `0.0`).
    public var backgroundBlurRadius: Double
    /// Sky region exposure offset in EV (`-2.5 ... +2.0`, neutral `0.0`).
    public var skyExposure: Double
    /// Sky region saturation delta (`-1.0 ... +1.0`, neutral `0.0`).
    public var skySaturation: Double

    public static let identity = LocalAdjustments()

    public init(
        subjectExposure: Double = 0.0,
        subjectWarmth: Double = 0.0,
        backgroundExposure: Double = 0.0,
        backgroundBlurRadius: Double = 0.0,
        skyExposure: Double = 0.0,
        skySaturation: Double = 0.0
    ) {
        self.subjectExposure = subjectExposure
        self.subjectWarmth = subjectWarmth
        self.backgroundExposure = backgroundExposure
        self.backgroundBlurRadius = backgroundBlurRadius
        self.skyExposure = skyExposure
        self.skySaturation = skySaturation
    }

    private enum CodingKeys: String, CodingKey {
        case subjectExposure, subjectWarmth, backgroundExposure
        case backgroundBlurRadius, skyExposure, skySaturation
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.subjectExposure = c.decodeLossyDouble(forKey: .subjectExposure) ?? 0.0
        self.subjectWarmth = c.decodeLossyDouble(forKey: .subjectWarmth) ?? 0.0
        self.backgroundExposure = c.decodeLossyDouble(forKey: .backgroundExposure) ?? 0.0
        self.backgroundBlurRadius = c.decodeLossyDouble(forKey: .backgroundBlurRadius) ?? 0.0
        self.skyExposure = c.decodeLossyDouble(forKey: .skyExposure) ?? 0.0
        self.skySaturation = c.decodeLossyDouble(forKey: .skySaturation) ?? 0.0
    }

    public func clamped() -> LocalAdjustments {
        LocalAdjustments(
            subjectExposure: clampFinite(subjectExposure, to: -2.0...2.0, fallback: 0.0),
            subjectWarmth: clampFinite(subjectWarmth, to: -1500.0...1500.0, fallback: 0.0),
            backgroundExposure: clampFinite(backgroundExposure, to: -2.5...2.0, fallback: 0.0),
            backgroundBlurRadius: clampFinite(backgroundBlurRadius, to: 0.0...30.0, fallback: 0.0),
            skyExposure: clampFinite(skyExposure, to: -2.5...2.0, fallback: 0.0),
            skySaturation: clampFinite(skySaturation, to: -1.0...1.0, fallback: 0.0)
        )
    }

    /// Linearly scales all local adjustments from `.identity` (`0`) to `self` (`1`).
    public func interpolated(strength: Double) -> LocalAdjustments {
        let t = clampFinite(strength, to: 0.0...1.0, fallback: 0.0)
        if t <= 0.0 { return .identity }
        if t >= 1.0 { return self }
        return LocalAdjustments(
            subjectExposure: subjectExposure * t,
            subjectWarmth: subjectWarmth * t,
            backgroundExposure: backgroundExposure * t,
            backgroundBlurRadius: backgroundBlurRadius * t,
            skyExposure: skyExposure * t,
            skySaturation: skySaturation * t
        )
    }
}

// MARK: - GeometryAdjustments

/// Non-destructive horizon straightening and crop parameters.
public struct GeometryAdjustments: Codable, Equatable, Hashable, Sendable {
    /// Horizon rotation in degrees (`-45.0 ... +45.0`, neutral `0.0`).
    public var straightenDegrees: Double
    /// Target aspect ratio preset (`"original"`, `"16:9"`, `"1:1"`, etc.).
    public var aspectRatio: AspectRatioPreset
    /// Normalized crop center offset relative to image center (`-0.5 ... +0.5` on each axis).
    public var cropCenterOffset: NormalizedPoint
    /// Crop zoom scale (`0.25 ... 1.0`, where `1.0` uses the maximal inscribed frame).
    public var cropScale: Double

    public static let identity = GeometryAdjustments()

    public init(
        straightenDegrees: Double = 0.0,
        aspectRatio: AspectRatioPreset = .original,
        cropCenterOffset: NormalizedPoint = .zero,
        cropScale: Double = 1.0
    ) {
        self.straightenDegrees = straightenDegrees
        self.aspectRatio = aspectRatio
        self.cropCenterOffset = cropCenterOffset
        self.cropScale = cropScale
    }

    private enum CodingKeys: String, CodingKey {
        case straightenDegrees, aspectRatio, cropCenterOffset, cropScale
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.straightenDegrees = c.decodeLossyDouble(forKey: .straightenDegrees) ?? 0.0
        self.aspectRatio = (try? c.decodeIfPresent(AspectRatioPreset.self, forKey: .aspectRatio)) ?? .original
        self.cropCenterOffset = (try? c.decodeIfPresent(NormalizedPoint.self, forKey: .cropCenterOffset)) ?? .zero
        self.cropScale = c.decodeLossyDouble(forKey: .cropScale) ?? 1.0
    }

    public func clamped() -> GeometryAdjustments {
        GeometryAdjustments(
            straightenDegrees: clampFinite(straightenDegrees, to: -45.0...45.0, fallback: 0.0),
            aspectRatio: aspectRatio,
            cropCenterOffset: cropCenterOffset.clamped(to: -0.5...0.5),
            cropScale: clampFinite(cropScale, to: 0.25...1.0, fallback: 1.0)
        )
    }
}

// MARK: - ColorRecipe

/// Complete parametric, non-destructive color grading and framing specification (Protocol B).
/// Shared identically between 60fps viewfinder preview and full-resolution ProRAW/HEIF export.
public struct ColorRecipe: Codable, Equatable, Hashable, Sendable {
    public var styleName: String
    public var explanation: String
    public var global: GlobalAdjustments
    public var splitTone: SplitToneAdjustments
    public var film: FilmAdjustments
    public var local: LocalAdjustments
    public var geometry: GeometryAdjustments

    /// Neutral passthrough recipe that leaves pixels untouched.
    public static let identity = ColorRecipe()

    public init(
        styleName: String = "Original",
        explanation: String = "",
        global: GlobalAdjustments = .identity,
        splitTone: SplitToneAdjustments = .identity,
        film: FilmAdjustments = .identity,
        local: LocalAdjustments = .identity,
        geometry: GeometryAdjustments = .identity
    ) {
        self.styleName = styleName
        self.explanation = explanation
        self.global = global
        self.splitTone = splitTone
        self.film = film
        self.local = local
        self.geometry = geometry
    }

    private enum CodingKeys: String, CodingKey {
        case styleName, explanation, global, splitTone, film, local, geometry
    }

    /// Tolerant JSON initializer that cleanly fills missing or null nested keys with `.identity` defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedName = (try? c.decodeIfPresent(String.self, forKey: .styleName))?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.styleName = (decodedName?.isEmpty == false) ? decodedName! : "Original"
        self.explanation = (try? c.decodeIfPresent(String.self, forKey: .explanation)) ?? ""
        self.global = (try? c.decodeIfPresent(GlobalAdjustments.self, forKey: .global)) ?? .identity
        self.splitTone = (try? c.decodeIfPresent(SplitToneAdjustments.self, forKey: .splitTone)) ?? .identity
        self.film = (try? c.decodeIfPresent(FilmAdjustments.self, forKey: .film)) ?? .identity
        self.local = (try? c.decodeIfPresent(LocalAdjustments.self, forKey: .local)) ?? .identity
        self.geometry = (try? c.decodeIfPresent(GeometryAdjustments.self, forKey: .geometry)) ?? .identity
    }

    /// Returns a sanitized copy with every numeric parameter clamped into safe photographic bounds.
    public func clamped() -> ColorRecipe {
        ColorRecipe(
            styleName: styleName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Original" : styleName,
            explanation: explanation,
            global: global.clamped(),
            splitTone: splitTone.clamped(),
            film: film.clamped(),
            local: local.clamped(),
            geometry: geometry.clamped()
        )
    }

    /// True when all grading and geometry parameters match `.identity` (ignoring metadata strings).
    public var isIdentity: Bool {
        global == .identity
            && splitTone == .identity
            && film.isIdentity
            && local == .identity
            && geometry == .identity
    }

    /// Blends this recipe smoothly against `.identity` using `strength` clamped to `0.0 ... 1.0`.
    /// - `0.0` returns `.identity`.
    /// - `1.0` returns `self`.
    /// - Intermediate values linearly blend `global`, `splitTone`, `film`, and `local`, preserving `geometry`.
    public func interpolated(strength: Double) -> ColorRecipe {
        let t = clampFinite(strength, to: 0.0...1.0, fallback: 0.0)
        if t <= 0.0 {
            return .identity
        }
        if t >= 1.0 {
            return self
        }
        return ColorRecipe(
            styleName: styleName,
            explanation: explanation,
            global: global.interpolated(strength: t),
            splitTone: splitTone.interpolated(strength: t),
            film: film.interpolated(strength: t),
            local: local.interpolated(strength: t),
            geometry: geometry
        )
    }

    /// Returns a copy with `geometry` reset to `.identity` so non-native aspect-ratio presets
    /// never distort or crop a live portrait viewfinder preview.
    public func ignoringGeometry() -> ColorRecipe {
        ColorRecipe(
            styleName: styleName,
            explanation: explanation,
            global: global,
            splitTone: splitTone,
            film: film,
            local: local,
            geometry: .identity
        )
    }

    /// Smoothly interpolates between `self` (`t = 0`) and `other` (`t = 1`) for silky 0.45s live GPU morphs.
    ///
    /// 3D LUT transitions never snap abruptly:
    /// - Same `lutID`: linearly ramps `lutIntensity`.
    /// - Neutral (`nil`/`""`) <-> LUT: retains the active `lutID` and ramps `lutIntensity` continuously across the full `0...1` curve.
    /// - Different non-empty LUTs (`A -> B`): fades `A` to `0` at `t = 0.5`, then develops `B` from `0 -> B.lutIntensity` over `0.5...1.0`.
    public func interpolated(to other: ColorRecipe, t rawT: Double) -> ColorRecipe {
        let t = clampFinite(rawT, to: 0.0...1.0, fallback: 0.0)
        if t <= 0.0 { return self }
        if t >= 1.0 { return other }

        func lerp(_ a: Double, _ b: Double) -> Double {
            a + (b - a) * t
        }

        func lerpHue(from a: Double, satA: Double, to b: Double, satB: Double) -> Double {
            if satA <= 1e-4 { return b }
            if satB <= 1e-4 { return a }
            var delta = (b - a).truncatingRemainder(dividingBy: 360.0)
            if delta > 180.0 { delta -= 360.0 }
            if delta < -180.0 { delta += 360.0 }
            var result = (a + delta * t).truncatingRemainder(dividingBy: 360.0)
            if result < 0.0 { result += 360.0 }
            return result
        }

        let blendedGlobal = GlobalAdjustments(
            exposure: lerp(global.exposure, other.global.exposure),
            contrast: lerp(global.contrast, other.global.contrast),
            highlights: lerp(global.highlights, other.global.highlights),
            shadows: lerp(global.shadows, other.global.shadows),
            blacks: lerp(global.blacks, other.global.blacks),
            whites: lerp(global.whites, other.global.whites),
            temperatureDelta: lerp(global.temperatureDelta, other.global.temperatureDelta),
            tintDelta: lerp(global.tintDelta, other.global.tintDelta),
            vibrance: lerp(global.vibrance, other.global.vibrance),
            saturation: lerp(global.saturation, other.global.saturation)
        )

        let blendedSplitTone = SplitToneAdjustments(
            shadowHue: lerpHue(
                from: splitTone.shadowHue,
                satA: splitTone.shadowSaturation,
                to: other.splitTone.shadowHue,
                satB: other.splitTone.shadowSaturation
            ),
            shadowSaturation: lerp(splitTone.shadowSaturation, other.splitTone.shadowSaturation),
            highlightHue: lerpHue(
                from: splitTone.highlightHue,
                satA: splitTone.highlightSaturation,
                to: other.splitTone.highlightHue,
                satB: other.splitTone.highlightSaturation
            ),
            highlightSaturation: lerp(splitTone.highlightSaturation, other.splitTone.highlightSaturation),
            balance: lerp(splitTone.balance, other.splitTone.balance)
        )

        // Smooth 3D LUT transition without abrupt snapping
        let rawLhsID = film.lutID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let lhsID = (rawLhsID?.isEmpty == false) ? rawLhsID : nil
        let rawRhsID = other.film.lutID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rhsID = (rawRhsID?.isEmpty == false) ? rawRhsID : nil

        let lhsInt = lhsID == nil ? 0.0 : clampFinite(film.lutIntensity, to: 0.0...1.0, fallback: 1.0)
        let rhsInt = rhsID == nil ? 0.0 : clampFinite(other.film.lutIntensity, to: 0.0...1.0, fallback: 1.0)

        let resolvedLUTID: String?
        let resolvedLUTIntensity: Double
        if lhsID == rhsID {
            resolvedLUTID = lhsID
            resolvedLUTIntensity = lhsID == nil ? 1.0 : lerp(lhsInt, rhsInt)
        } else if lhsID == nil, let targetID = rhsID {
            // Neutral -> LUT: full continuous optical develop over 0...1
            resolvedLUTID = targetID
            resolvedLUTIntensity = rhsInt * t
        } else if let startID = lhsID, rhsID == nil {
            // LUT -> Neutral: full continuous fade over 0...1
            resolvedLUTID = startID
            resolvedLUTIntensity = lhsInt * (1.0 - t)
        } else {
            // Distinct LUT A -> LUT B: fade A through 0 at t = 0.5, then develop B
            if t < 0.5 {
                resolvedLUTID = lhsID
                resolvedLUTIntensity = lhsInt * (1.0 - 2.0 * t)
            } else {
                resolvedLUTID = rhsID
                resolvedLUTIntensity = rhsInt * (2.0 * t - 1.0)
            }
        }

        let blendedFilm = FilmAdjustments(
            grainAmount: lerp(film.grainAmount, other.film.grainAmount),
            grainSize: lerp(film.grainSize, other.film.grainSize),
            halationAmount: lerp(film.halationAmount, other.film.halationAmount),
            vignetteIntensity: lerp(film.vignetteIntensity, other.film.vignetteIntensity),
            lutID: resolvedLUTID,
            lutIntensity: clampFinite(resolvedLUTIntensity, to: 0.0...1.0, fallback: 0.0)
        )

        let blendedLocal = LocalAdjustments(
            subjectExposure: lerp(local.subjectExposure, other.local.subjectExposure),
            subjectWarmth: lerp(local.subjectWarmth, other.local.subjectWarmth),
            backgroundExposure: lerp(local.backgroundExposure, other.local.backgroundExposure),
            backgroundBlurRadius: lerp(local.backgroundBlurRadius, other.local.backgroundBlurRadius),
            skyExposure: lerp(local.skyExposure, other.local.skyExposure),
            skySaturation: lerp(local.skySaturation, other.local.skySaturation)
        )

        let blendedGeometry = GeometryAdjustments(
            straightenDegrees: lerp(geometry.straightenDegrees, other.geometry.straightenDegrees),
            aspectRatio: t < 0.5 ? geometry.aspectRatio : other.geometry.aspectRatio,
            cropCenterOffset: NormalizedPoint(
                x: lerp(geometry.cropCenterOffset.x, other.geometry.cropCenterOffset.x),
                y: lerp(geometry.cropCenterOffset.y, other.geometry.cropCenterOffset.y)
            ),
            cropScale: lerp(geometry.cropScale, other.geometry.cropScale)
        )

        return ColorRecipe(
            styleName: t < 0.5 ? styleName : other.styleName,
            explanation: t < 0.5 ? explanation : other.explanation,
            global: blendedGlobal,
            splitTone: blendedSplitTone,
            film: blendedFilm,
            local: blendedLocal,
            geometry: blendedGeometry
        )
    }
}
