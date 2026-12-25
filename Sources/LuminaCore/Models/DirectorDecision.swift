import CoreGraphics
import Foundation

// MARK: - Normalized Geometry Primitives

/// Normalized 2D point used for focus/exposure points (`0...1`) and crop center offsets (`-0.5...0.5`).
public struct NormalizedPoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public static let zero = NormalizedPoint(x: 0.0, y: 0.0)
    public static let center = NormalizedPoint(x: 0.5, y: 0.5)

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    private enum CodingKeys: String, CodingKey {
        case x, y
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.x = c.decodeLossyDouble(forKey: .x) ?? 0.0
        self.y = c.decodeLossyDouble(forKey: .y) ?? 0.0
    }

    public var cgPoint: CGPoint {
        CGPoint(x: x, y: y)
    }

    public func clamped(to range: ClosedRange<Double> = 0.0...1.0) -> NormalizedPoint {
        let fallback = (range.lowerBound + range.upperBound) * 0.5
        return NormalizedPoint(
            x: clampFinite(x, to: range, fallback: fallback),
            y: clampFinite(y, to: range, fallback: fallback)
        )
    }
}

/// Normalized rectangle in `[0, 1]` top-left coordinate space (`x`, `y`, `w`, `h`).
public struct NormalizedRect: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    private enum CodingKeys: String, CodingKey {
        case x, y, w, h
        case width, height
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.x = c.decodeLossyDouble(forKey: .x) ?? 0.0
        self.y = c.decodeLossyDouble(forKey: .y) ?? 0.0
        self.w = c.decodeLossyDouble(forKey: .w) ?? c.decodeLossyDouble(forKey: .width) ?? 0.0
        self.h = c.decodeLossyDouble(forKey: .h) ?? c.decodeLossyDouble(forKey: .height) ?? 0.0
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(x, forKey: .x)
        try c.encode(y, forKey: .y)
        try c.encode(w, forKey: .w)
        try c.encode(h, forKey: .h)
    }

    public var width: Double { w }
    public var height: Double { h }
    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + w }
    public var maxY: Double { y + h }
    public var midX: Double { x + w * 0.5 }
    public var midY: Double { y + h * 0.5 }
    public var center: NormalizedPoint { NormalizedPoint(x: midX, y: midY) }

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: w, height: h)
    }

    /// Clamps origin and dimensions cleanly inside `[0, 1] x [0, 1]`.
    public func clamped() -> NormalizedRect {
        let clampedX = clampFinite(x, to: 0.0...1.0, fallback: 0.0)
        let clampedY = clampFinite(y, to: 0.0...1.0, fallback: 0.0)
        let clampedW = clampFinite(w, to: 0.0...(1.0 - clampedX), fallback: 0.0)
        let clampedH = clampFinite(h, to: 0.0...(1.0 - clampedY), fallback: 0.0)
        return NormalizedRect(x: clampedX, y: clampedY, w: clampedW, h: clampedH)
    }
}

/// Composition guide box in normalized viewfinder coordinates (`0...1`).
public typealias GuideBox = NormalizedRect

// MARK: - ExposurePriorityMode

/// Shooting priority modes supported by `ExposureSolver`.
public enum ExposurePriorityMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case autoWithBias
    case aperturePriority
    case shutterPriority
    case manual

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let raw = try? container.decode(String.self) else {
            self = .autoWithBias
            return
        }
        if let exact = ExposurePriorityMode(rawValue: raw) {
            self = exact
            return
        }
        switch raw.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "") {
        case "autowithbias", "auto", "program":
            self = .autoWithBias
        case "aperturepriority", "aperture", "av", "a":
            self = .aperturePriority
        case "shutterpriority", "shutter", "tv", "s":
            self = .shutterPriority
        case "manual", "m":
            self = .manual
        default:
            self = .autoWithBias
        }
    }
}

// MARK: - HardwareControlCommand

/// Hardware parameter recommendations emitted by DeepSeek Director and solved/clamped by `ExposureSolver`.
public struct HardwareControlCommand: Codable, Equatable, Hashable, Sendable {
    public var mode: ExposurePriorityMode
    public var zoomFactor: Double?
    public var evBias: Float?
    public var targetAperture: Float?
    public var targetShutterSeconds: Double?
    public var targetISO: Float?
    public var whiteBalanceKelvin: Float?
    public var whiteBalanceTint: Float?
    public var focusPoint: NormalizedPoint?
    public var focusLensPosition: Float?

    public static let automatic = HardwareControlCommand(mode: .autoWithBias)

    public init(
        mode: ExposurePriorityMode = .autoWithBias,
        zoomFactor: Double? = nil,
        evBias: Float? = nil,
        targetAperture: Float? = nil,
        targetShutterSeconds: Double? = nil,
        targetISO: Float? = nil,
        whiteBalanceKelvin: Float? = nil,
        whiteBalanceTint: Float? = nil,
        focusPoint: NormalizedPoint? = nil,
        focusLensPosition: Float? = nil
    ) {
        self.mode = mode
        self.zoomFactor = zoomFactor
        self.evBias = evBias
        self.targetAperture = targetAperture
        self.targetShutterSeconds = targetShutterSeconds
        self.targetISO = targetISO
        self.whiteBalanceKelvin = whiteBalanceKelvin
        self.whiteBalanceTint = whiteBalanceTint
        self.focusPoint = focusPoint
        self.focusLensPosition = focusLensPosition
    }

    private enum CodingKeys: String, CodingKey {
        case mode
        case zoomFactor
        case evBias
        case targetAperture
        case targetShutterSeconds
        case targetISO
        case whiteBalanceKelvin
        case whiteBalanceTint
        case focusPoint
        case focusLensPosition
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.mode = (try? c.decodeIfPresent(ExposurePriorityMode.self, forKey: .mode)) ?? .autoWithBias
        self.zoomFactor = c.decodeLossyDouble(forKey: .zoomFactor)
        self.evBias = c.decodeLossyFloat(forKey: .evBias)
        self.targetAperture = c.decodeLossyFloat(forKey: .targetAperture)
        self.targetShutterSeconds = c.decodeLossyDouble(forKey: .targetShutterSeconds)
        self.targetISO = c.decodeLossyFloat(forKey: .targetISO)
        self.whiteBalanceKelvin = c.decodeLossyFloat(forKey: .whiteBalanceKelvin)
        self.whiteBalanceTint = c.decodeLossyFloat(forKey: .whiteBalanceTint)
        self.focusPoint = try? c.decodeIfPresent(NormalizedPoint.self, forKey: .focusPoint)
        self.focusLensPosition = c.decodeLossyFloat(forKey: .focusLensPosition)
    }

    /// Clamps command fields into universally valid physical sanity ranges prior to device-specific solving.
    public func clamped() -> HardwareControlCommand {
        HardwareControlCommand(
            mode: mode,
            zoomFactor: zoomFactor.flatMap { $0.isFinite && $0 > 0 ? clampFinite($0, to: 0.5...100.0, fallback: 1.0) : nil },
            evBias: evBias.map { clampFinite($0, to: -8.0...8.0, fallback: 0.0) },
            targetAperture: targetAperture.flatMap { $0.isFinite && $0 > 0 ? clampFinite($0, to: 0.95...22.0, fallback: 1.8) : nil },
            targetShutterSeconds: targetShutterSeconds.flatMap { $0.isFinite && $0 > 0 ? clampFinite($0, to: 1e-6...30.0, fallback: 1.0 / 60.0) : nil },
            targetISO: targetISO.flatMap { $0.isFinite && $0 > 0 ? clampFinite($0, to: 10.0...102_400.0, fallback: 100.0) : nil },
            whiteBalanceKelvin: whiteBalanceKelvin.map { clampFinite($0, to: 2000.0...10_000.0, fallback: 5500.0) },
            whiteBalanceTint: whiteBalanceTint.map { clampFinite($0, to: -150.0...150.0, fallback: 0.0) },
            focusPoint: focusPoint?.clamped(to: 0.0...1.0),
            focusLensPosition: focusLensPosition.map { clampFinite($0, to: 0.0...1.0, fallback: 0.5) }
        )
    }
}

// MARK: - DirectorDecision

/// Pre-capture AI director response combining composition guidance and hardware control (Protocol A).
public struct DirectorDecision: Codable, Equatable, Hashable, Sendable {
    public var sceneType: String
    public var compositionScore: Int
    public var tip: String
    public var guideBox: GuideBox?
    public var hardware: HardwareControlCommand
    public var suggestedPresetName: String?
    public var livePreviewRecipe: ColorRecipe?

    public init(
        sceneType: String = "general",
        compositionScore: Int = 50,
        tip: String = "",
        guideBox: GuideBox? = nil,
        hardware: HardwareControlCommand = .automatic,
        suggestedPresetName: String? = nil,
        livePreviewRecipe: ColorRecipe? = nil
    ) {
        self.sceneType = sceneType
        self.compositionScore = compositionScore
        self.tip = tip
        self.guideBox = guideBox
        self.hardware = hardware
        self.suggestedPresetName = suggestedPresetName
        self.livePreviewRecipe = livePreviewRecipe
    }

    private enum CodingKeys: String, CodingKey {
        case sceneType
        case compositionScore
        case tip
        case guideBox
        case hardware
        case suggestedPresetName
        case livePreviewRecipe
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawScene = (try? c.decodeIfPresent(String.self, forKey: .sceneType))?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sceneType = (rawScene?.isEmpty == false) ? rawScene! : "general"
        self.compositionScore = min(max(c.decodeLossyInt(forKey: .compositionScore) ?? 50, 0), 100)
        self.tip = (try? c.decodeIfPresent(String.self, forKey: .tip)) ?? ""
        self.guideBox = try? c.decodeIfPresent(GuideBox.self, forKey: .guideBox)
        self.hardware = (try? c.decodeIfPresent(HardwareControlCommand.self, forKey: .hardware)) ?? .automatic
        self.suggestedPresetName = try? c.decodeIfPresent(String.self, forKey: .suggestedPresetName)
        self.livePreviewRecipe = try? c.decodeIfPresent(ColorRecipe.self, forKey: .livePreviewRecipe)
    }

    public func clamped() -> DirectorDecision {
        DirectorDecision(
            sceneType: sceneType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "general" : sceneType,
            compositionScore: min(max(compositionScore, 0), 100),
            tip: tip,
            guideBox: guideBox?.clamped(),
            hardware: hardware.clamped(),
            suggestedPresetName: suggestedPresetName,
            livePreviewRecipe: livePreviewRecipe?.clamped()
        )
    }
}
