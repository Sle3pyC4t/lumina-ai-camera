import Foundation

// MARK: - Master Print Contact Sheet Models (`一拍三境`)

/// One curated master print interpretation in a 3-variant contact sheet.
public struct MasterPrintVariant: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    /// Short poetic Chinese title (e.g. `"境一 · 午后胶片"`).
    public var title: String
    /// Concise 1-line description of light & framing mood.
    public var subtitle: String
    /// Aspect ratio badge label displayed on the lightbox card (e.g. `"3:2"`, `"2.39:1"`, `"4:5"`).
    public var aspectBadge: String
    /// Complete non-destructive `ColorRecipe` (including crop/straighten, local masks, and 3D LUT).
    public var recipe: ColorRecipe

    public init(
        id: String = UUID().uuidString,
        title: String,
        subtitle: String = "",
        aspectBadge: String = "4:3",
        recipe: ColorRecipe
    ) {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = trimmedID.isEmpty ? UUID().uuidString : trimmedID
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.subtitle = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        self.aspectBadge = aspectBadge.trimmingCharacters(in: .whitespacesAndNewlines)
        self.recipe = recipe
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, subtitle, aspectBadge, recipe
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = (try? c.decodeIfPresent(String.self, forKey: .id))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawTitle = (try? c.decodeIfPresent(String.self, forKey: .title))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawSubtitle = (try? c.decodeIfPresent(String.self, forKey: .subtitle))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let decodedRecipe = (try? c.decodeIfPresent(ColorRecipe.self, forKey: .recipe)) ?? .identity
        let rawBadge = (try? c.decodeIfPresent(String.self, forKey: .aspectBadge))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        self.id = rawID.isEmpty ? UUID().uuidString : rawID
        self.title = rawTitle.isEmpty ? decodedRecipe.styleName : rawTitle
        self.subtitle = rawSubtitle
        self.aspectBadge = rawBadge.isEmpty
            ? (decodedRecipe.geometry.aspectRatio == .original ? "原画幅" : decodedRecipe.geometry.aspectRatio.rawValue)
            : rawBadge
        self.recipe = decodedRecipe
    }

    public func clamped() -> MasterPrintVariant {
        let clampedRecipe = recipe.clamped()
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBadge = aspectBadge.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBadge: String
        if !trimmedBadge.isEmpty {
            resolvedBadge = trimmedBadge
        } else if clampedRecipe.geometry.aspectRatio == .original {
            resolvedBadge = "原画幅"
        } else {
            resolvedBadge = clampedRecipe.geometry.aspectRatio.rawValue
        }
        return MasterPrintVariant(
            id: id,
            title: trimmedTitle.isEmpty ? clampedRecipe.styleName : trimmedTitle,
            subtitle: subtitle.trimmingCharacters(in: .whitespacesAndNewlines),
            aspectBadge: resolvedBadge,
            recipe: clampedRecipe
        )
    }
}

/// Complete 3-variant master print contact sheet generated in Darkroom (`一拍三境`).
public struct MasterContactSheetResult: Codable, Equatable, Hashable, Sendable {
    public var variants: [MasterPrintVariant]
    public var curatorNote: String

    public init(variants: [MasterPrintVariant], curatorNote: String = "") {
        self.variants = variants
        self.curatorNote = curatorNote.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private enum CodingKeys: String, CodingKey {
        case variants, curatorNote
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.variants = (try? c.decodeIfPresent([MasterPrintVariant].self, forKey: .variants)) ?? []
        self.curatorNote = (try? c.decodeIfPresent(String.self, forKey: .curatorNote))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    public func clamped() -> MasterContactSheetResult {
        MasterContactSheetResult(
            variants: variants.map { $0.clamped() },
            curatorNote: curatorNote.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}

// MARK: - Look DNA Compiler Models (`偷光偷色`)

/// Selective HSL adjustment for a single color band inside a synthesized 33³ 3D Film DNA LUT.
public struct FilmDNAColorBand: Codable, Equatable, Hashable, Sendable {
    /// Hue rotation in degrees (`-35.0 ... +35.0`, neutral `0.0`).
    public var hueShiftDegrees: Double
    /// Saturation shift (`-0.75 ... +0.65`, neutral `0.0`).
    public var saturationDelta: Double
    /// Luminance shift (`-0.35 ... +0.35`, neutral `0.0`).
    public var luminanceDelta: Double

    public static let identity = FilmDNAColorBand()

    public init(
        hueShiftDegrees: Double = 0.0,
        saturationDelta: Double = 0.0,
        luminanceDelta: Double = 0.0
    ) {
        self.hueShiftDegrees = hueShiftDegrees
        self.saturationDelta = saturationDelta
        self.luminanceDelta = luminanceDelta
    }

    private enum CodingKeys: String, CodingKey {
        case hueShiftDegrees, saturationDelta, luminanceDelta
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.hueShiftDegrees = c.decodeLossyDouble(forKey: .hueShiftDegrees) ?? 0.0
        self.saturationDelta = c.decodeLossyDouble(forKey: .saturationDelta) ?? 0.0
        self.luminanceDelta = c.decodeLossyDouble(forKey: .luminanceDelta) ?? 0.0
    }

    public func clamped() -> FilmDNAColorBand {
        FilmDNAColorBand(
            hueShiftDegrees: clampFinite(hueShiftDegrees, to: -35.0...35.0, fallback: 0.0),
            saturationDelta: clampFinite(saturationDelta, to: -0.75...0.65, fallback: 0.0),
            luminanceDelta: clampFinite(luminanceDelta, to: -0.35...0.35, fallback: 0.0)
        )
    }
}

/// Normalized Display P3 / sRGB color swatch triplet (`0.0 ... 1.0`) used for DNA palette display & monochrome weights.
public struct FilmDNASwatch: Codable, Equatable, Hashable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double

    public static let defaultMonochromeWeights = FilmDNASwatch(r: 0.36, g: 0.52, b: 0.12)

    public init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    private enum CodingKeys: String, CodingKey {
        case r, g, b
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.r = c.decodeLossyDouble(forKey: .r) ?? 0.5
        self.g = c.decodeLossyDouble(forKey: .g) ?? 0.5
        self.b = c.decodeLossyDouble(forKey: .b) ?? 0.5
    }

    public func clamped() -> FilmDNASwatch {
        FilmDNASwatch(
            r: clampFinite(r, to: 0.0...1.0, fallback: 0.5),
            g: clampFinite(g, to: 0.0...1.0, fallback: 0.5),
            b: clampFinite(b, to: 0.0...1.0, fallback: 0.5)
        )
    }

    /// Returns positive weights normalized so `r + g + b == 1.0` (falling back to `.defaultMonochromeWeights`).
    public func normalizedWeights() -> FilmDNASwatch {
        let cr = clampFinite(r, to: 0.0...1.0, fallback: 0.0)
        let cg = clampFinite(g, to: 0.0...1.0, fallback: 0.0)
        let cb = clampFinite(b, to: 0.0...1.0, fallback: 0.0)
        let sum = cr + cg + cb
        guard sum > 1e-4 else { return .defaultMonochromeWeights }
        return FilmDNASwatch(r: cr / sum, g: cg / sum, b: cb / sum)
    }
}

/// Complete film stock colorimetry DNA deconstructed from a reference still and compiled into a 33³ Display P3 3D LUT.
public struct FilmDNARecipe: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var lutID: String
    /// Evocative Chinese film stock name (`<= 14` chars, e.g. `"深宵便利店 800T"`).
    public var name: String
    /// Short plain-Chinese usage note (`<= 24` chars).
    public var usageNote: String
    /// Exactly 3 representative shadow / midtone / highlight swatches.
    public var swatches: [FilmDNASwatch]
    public var redBand: FilmDNAColorBand
    public var orangeBand: FilmDNAColorBand
    public var yellowBand: FilmDNAColorBand
    public var greenBand: FilmDNAColorBand
    public var cyanBand: FilmDNAColorBand
    public var blueBand: FilmDNAColorBand
    /// Human skin-tone hue/saturation protection strength (`0.0 ... 1.0`, default `0.78`).
    public var skinProtection: Double
    /// Perceptual S-curve contrast (`0.75 ... 1.45`, default `1.06`).
    public var contrast: Double
    /// Perceptual S-curve pivot (`0.25 ... 0.65`, default `0.42`).
    public var pivot: Double
    /// Matte black toe lift (`0.0 ... 0.10`, default `0.02`).
    public var toeLift: Double
    /// Soft highlight shoulder rolloff (`0.0 ... 0.35`, default `0.15`).
    public var shoulderRoll: Double
    /// True when the extracted look is monochrome silver-halide film.
    public var isMonochrome: Bool
    /// Normalized R/G/B filter weights used when `isMonochrome == true`.
    public var monochromeWeights: FilmDNASwatch
    /// Shadow split-tone hue (`0 ... 360`).
    public var shadowTintHue: Double
    /// Shadow split-tone saturation (`0 ... 0.45`).
    public var shadowTintSat: Double
    /// Highlight split-tone hue (`0 ... 360`).
    public var highlightTintHue: Double
    /// Highlight split-tone saturation (`0 ... 0.45`).
    public var highlightTintSat: Double
    /// Warm halation bloom amount (`0 ... 0.60`).
    public var halation: Double
    /// Organic film grain amount (`0 ... 0.35`).
    public var grain: Double
    /// Optical corner vignette (`0 ... 0.40`).
    public var vignette: Double
    /// Preferred pre-capture exposure bias (`-1.2 ... +0.8` EV).
    public var preferredEVBias: Double
    /// Optional preferred optical intent paired with this film stock.
    public var preferredOpticalIntent: OpticalIntent?

    public static let defaultSwatches: [FilmDNASwatch] = [
        FilmDNASwatch(r: 0.14, g: 0.22, b: 0.28),
        FilmDNASwatch(r: 0.56, g: 0.48, b: 0.42),
        FilmDNASwatch(r: 0.92, g: 0.80, b: 0.64)
    ]

    public init(
        id: String = UUID().uuidString,
        lutID: String? = nil,
        name: String = "私人胶片",
        usageNote: String = "",
        swatches: [FilmDNASwatch] = FilmDNARecipe.defaultSwatches,
        redBand: FilmDNAColorBand = .identity,
        orangeBand: FilmDNAColorBand = .identity,
        yellowBand: FilmDNAColorBand = .identity,
        greenBand: FilmDNAColorBand = .identity,
        cyanBand: FilmDNAColorBand = .identity,
        blueBand: FilmDNAColorBand = .identity,
        skinProtection: Double = 0.78,
        contrast: Double = 1.06,
        pivot: Double = 0.42,
        toeLift: Double = 0.02,
        shoulderRoll: Double = 0.15,
        isMonochrome: Bool = false,
        monochromeWeights: FilmDNASwatch = .defaultMonochromeWeights,
        shadowTintHue: Double = 210.0,
        shadowTintSat: Double = 0.0,
        highlightTintHue: Double = 40.0,
        highlightTintSat: Double = 0.0,
        halation: Double = 0.0,
        grain: Double = 0.10,
        vignette: Double = 0.10,
        preferredEVBias: Double = 0.0,
        preferredOpticalIntent: OpticalIntent? = nil
    ) {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedID = trimmedID.isEmpty ? UUID().uuidString : trimmedID
        let trimmedLUT = lutID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        self.id = resolvedID
        self.lutID = trimmedLUT.isEmpty ? "dna_\(resolvedID)" : trimmedLUT
        self.name = name
        self.usageNote = usageNote
        self.swatches = swatches
        self.redBand = redBand
        self.orangeBand = orangeBand
        self.yellowBand = yellowBand
        self.greenBand = greenBand
        self.cyanBand = cyanBand
        self.blueBand = blueBand
        self.skinProtection = skinProtection
        self.contrast = contrast
        self.pivot = pivot
        self.toeLift = toeLift
        self.shoulderRoll = shoulderRoll
        self.isMonochrome = isMonochrome
        self.monochromeWeights = monochromeWeights
        self.shadowTintHue = shadowTintHue
        self.shadowTintSat = shadowTintSat
        self.highlightTintHue = highlightTintHue
        self.highlightTintSat = highlightTintSat
        self.halation = halation
        self.grain = grain
        self.vignette = vignette
        self.preferredEVBias = preferredEVBias
        self.preferredOpticalIntent = preferredOpticalIntent
    }

    private enum CodingKeys: String, CodingKey {
        case id, lutID, name, usageNote, swatches
        case redBand, orangeBand, yellowBand, greenBand, cyanBand, blueBand
        case skinProtection, contrast, pivot, toeLift, shoulderRoll
        case isMonochrome, monochromeWeights
        case shadowTintHue, shadowTintSat, highlightTintHue, highlightTintSat
        case halation, grain, vignette, preferredEVBias, preferredOpticalIntent
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = (try? c.decodeIfPresent(String.self, forKey: .id))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedID = rawID.isEmpty ? UUID().uuidString : rawID
        let rawLUT = (try? c.decodeIfPresent(String.self, forKey: .lutID))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        self.id = resolvedID
        self.lutID = rawLUT.isEmpty ? "dna_\(resolvedID)" : rawLUT
        self.name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "私人胶片"
        self.usageNote = (try? c.decodeIfPresent(String.self, forKey: .usageNote)) ?? ""
        self.swatches = (try? c.decodeIfPresent([FilmDNASwatch].self, forKey: .swatches)) ?? Self.defaultSwatches
        self.redBand = (try? c.decodeIfPresent(FilmDNAColorBand.self, forKey: .redBand)) ?? .identity
        self.orangeBand = (try? c.decodeIfPresent(FilmDNAColorBand.self, forKey: .orangeBand)) ?? .identity
        self.yellowBand = (try? c.decodeIfPresent(FilmDNAColorBand.self, forKey: .yellowBand)) ?? .identity
        self.greenBand = (try? c.decodeIfPresent(FilmDNAColorBand.self, forKey: .greenBand)) ?? .identity
        self.cyanBand = (try? c.decodeIfPresent(FilmDNAColorBand.self, forKey: .cyanBand)) ?? .identity
        self.blueBand = (try? c.decodeIfPresent(FilmDNAColorBand.self, forKey: .blueBand)) ?? .identity
        self.skinProtection = c.decodeLossyDouble(forKey: .skinProtection) ?? 0.78
        self.contrast = c.decodeLossyDouble(forKey: .contrast) ?? 1.06
        self.pivot = c.decodeLossyDouble(forKey: .pivot) ?? 0.42
        self.toeLift = c.decodeLossyDouble(forKey: .toeLift) ?? 0.02
        self.shoulderRoll = c.decodeLossyDouble(forKey: .shoulderRoll) ?? 0.15
        self.isMonochrome = (try? c.decodeIfPresent(Bool.self, forKey: .isMonochrome)) ?? false
        self.monochromeWeights = (try? c.decodeIfPresent(FilmDNASwatch.self, forKey: .monochromeWeights)) ?? .defaultMonochromeWeights
        self.shadowTintHue = c.decodeLossyDouble(forKey: .shadowTintHue) ?? 210.0
        self.shadowTintSat = c.decodeLossyDouble(forKey: .shadowTintSat) ?? 0.0
        self.highlightTintHue = c.decodeLossyDouble(forKey: .highlightTintHue) ?? 40.0
        self.highlightTintSat = c.decodeLossyDouble(forKey: .highlightTintSat) ?? 0.0
        self.halation = c.decodeLossyDouble(forKey: .halation) ?? 0.0
        self.grain = c.decodeLossyDouble(forKey: .grain) ?? 0.10
        self.vignette = c.decodeLossyDouble(forKey: .vignette) ?? 0.10
        self.preferredEVBias = c.decodeLossyDouble(forKey: .preferredEVBias) ?? 0.0
        self.preferredOpticalIntent = try? c.decodeIfPresent(OpticalIntent.self, forKey: .preferredOpticalIntent)
    }

    public func clamped() -> FilmDNARecipe {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeID = trimmedID.isEmpty ? UUID().uuidString : trimmedID
        let trimmedLUT = lutID.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeLUT = trimmedLUT.isEmpty ? "dna_\(safeID)" : trimmedLUT

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeName = trimmedName.isEmpty ? "私人胶片" : String(trimmedName.prefix(14))
        let safeNote = String(usageNote.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))

        var normalizedSwatches = swatches.map { $0.clamped() }
        if normalizedSwatches.count > 3 {
            normalizedSwatches = Array(normalizedSwatches.prefix(3))
        } else if normalizedSwatches.count < 3 {
            for idx in normalizedSwatches.count..<3 {
                normalizedSwatches.append(Self.defaultSwatches[idx])
            }
        }

        return FilmDNARecipe(
            id: safeID,
            lutID: safeLUT,
            name: safeName,
            usageNote: safeNote,
            swatches: normalizedSwatches,
            redBand: redBand.clamped(),
            orangeBand: orangeBand.clamped(),
            yellowBand: yellowBand.clamped(),
            greenBand: greenBand.clamped(),
            cyanBand: cyanBand.clamped(),
            blueBand: blueBand.clamped(),
            skinProtection: clampFinite(skinProtection, to: 0.0...1.0, fallback: 0.78),
            contrast: clampFinite(contrast, to: 0.75...1.45, fallback: 1.06),
            pivot: clampFinite(pivot, to: 0.25...0.65, fallback: 0.42),
            toeLift: clampFinite(toeLift, to: 0.0...0.10, fallback: 0.02),
            shoulderRoll: clampFinite(shoulderRoll, to: 0.0...0.35, fallback: 0.15),
            isMonochrome: isMonochrome,
            monochromeWeights: monochromeWeights.normalizedWeights(),
            shadowTintHue: clampFinite(shadowTintHue, to: 0.0...360.0, fallback: 210.0),
            shadowTintSat: clampFinite(shadowTintSat, to: 0.0...0.45, fallback: 0.0),
            highlightTintHue: clampFinite(highlightTintHue, to: 0.0...360.0, fallback: 40.0),
            highlightTintSat: clampFinite(highlightTintSat, to: 0.0...0.45, fallback: 0.0),
            halation: clampFinite(halation, to: 0.0...0.60, fallback: 0.0),
            grain: clampFinite(grain, to: 0.0...0.35, fallback: 0.10),
            vignette: clampFinite(vignette, to: 0.0...0.40, fallback: 0.10),
            preferredEVBias: clampFinite(preferredEVBias, to: -1.2...0.8, fallback: 0.0),
            preferredOpticalIntent: preferredOpticalIntent
        )
    }

    /// Converts this Film DNA into a Display P3 `ColorRecipe` referencing its compiled 33³ 3D LUT (`lutID`).
    /// Monochrome stocks force `lutIntensity = 1.0` and `halationAmount = 0.0` so zero original color or red-orange halation leaks into B&W prints.
    public func toColorRecipe() -> ColorRecipe {
        let c = clamped()
        return ColorRecipe(
            styleName: c.name,
            explanation: c.usageNote,
            global: .identity,
            splitTone: .identity,
            film: FilmAdjustments(
                grainAmount: c.grain,
                grainSize: 1.05,
                halationAmount: c.isMonochrome ? 0.0 : c.halation,
                vignetteIntensity: c.vignette,
                lutID: c.lutID,
                lutIntensity: c.isMonochrome ? 1.0 : 0.92
            ),
            local: .identity,
            geometry: .identity
        ).clamped()
    }
}
