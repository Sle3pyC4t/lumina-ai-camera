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

// MARK: - V2.4 Subject Alignment & Disambiguation Models

/// Indicates whether the camera scene has a single clear subject or multiple competing candidates.
public enum SubjectIntentStatus: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case clear
    case ambiguous

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let raw = try? container.decode(String.self) else {
            self = .clear
            return
        }
        if let exact = SubjectIntentStatus(rawValue: raw) {
            self = exact
            return
        }
        switch raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
        case "ambiguous", "unclear", "multiple", "choose", "cluttered", "unknown":
            self = .ambiguous
        default:
            self = .clear
        }
    }
}

/// A visible candidate subject proposed by AI when a cluttered scene has multiple competing focal points.
public struct SubjectCandidate: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    /// Short plain-Chinese object name (2–6 chars, e.g. `"蓝色天桥"`, `"红色巴士"`).
    public var name: String
    /// Bounding box in upright physical-orientation `[0..1]` top-left normalized coordinates.
    public var box: NormalizedRect
    /// Short plain-Chinese shooting idea (`<= 12` chars, e.g. `"切2倍更有港味"`).
    public var hint: String

    public init(
        id: String = "",
        name: String,
        box: NormalizedRect,
        hint: String = ""
    ) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = trimmedID.isEmpty ? Self.deterministicID(name: trimmedName, box: box) : trimmedID
        self.name = trimmedName
        self.box = box
        self.hint = hint.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, box, hint
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawName = (try? c.decodeIfPresent(String.self, forKey: .name))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let decodedBox = (try? c.decodeIfPresent(NormalizedRect.self, forKey: .box)) ?? NormalizedRect(x: 0.25, y: 0.25, w: 0.5, h: 0.5)
        let rawID = (try? c.decodeIfPresent(String.self, forKey: .id))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawHint = (try? c.decodeIfPresent(String.self, forKey: .hint))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        self.id = rawID.isEmpty ? Self.deterministicID(name: rawName, box: decodedBox) : rawID
        self.name = rawName
        self.box = decodedBox
        self.hint = rawHint
    }

    public func clamped() -> SubjectCandidate {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let clampedBox = box.clamped()
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHint = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        return SubjectCandidate(
            id: trimmedID.isEmpty ? Self.deterministicID(name: trimmedName, box: clampedBox) : trimmedID,
            name: trimmedName,
            box: clampedBox,
            hint: trimmedHint
        )
    }

    private static func deterministicID(name: String, box: NormalizedRect) -> String {
        let slug = name.replacingOccurrences(of: " ", with: "_")
        let cx = Int((clampFinite(box.midX, to: 0.0...1.0, fallback: 0.5) * 100.0).rounded())
        let cy = Int((clampFinite(box.midY, to: 0.0...1.0, fallback: 0.5) * 100.0).rounded())
        if !slug.isEmpty {
            return "cand_\(slug)_\(cx)_\(cy)"
        }
        return "cand_\(cx)_\(cy)"
    }
}

/// How the user explicitly selected their intended shooting subject on the viewfinder.
public enum UserSubjectSelectionMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case candidateTap
    case screenTap
    case freehandLasso

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let raw = try? container.decode(String.self) else {
            self = .screenTap
            return
        }
        if let exact = UserSubjectSelectionMode(rawValue: raw) {
            self = exact
            return
        }
        switch raw.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "") {
        case "candidatetap", "candidate", "chip":
            self = .candidateTap
        case "freehandlasso", "lasso", "circle", "draw":
            self = .freehandLasso
        default:
            self = .screenTap
        }
    }
}

/// Explicit user-selected subject target in UPRIGHT physical-orientation `[0..1]` top-left normalized coordinates.
public struct UserSubjectSelection: Codable, Equatable, Hashable, Sendable {
    public var name: String?
    /// Bounding box in UPRIGHT physical-orientation `[0..1]` top-left coordinates.
    public var normalizedBox: NormalizedRect
    /// Focus / center point in UPRIGHT physical-orientation `[0..1]` top-left coordinates.
    public var normalizedPoint: NormalizedPoint
    public var mode: UserSubjectSelectionMode

    public init(
        name: String? = nil,
        normalizedBox: NormalizedRect,
        normalizedPoint: NormalizedPoint? = nil,
        mode: UserSubjectSelectionMode
    ) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = (trimmed?.isEmpty == false) ? trimmed : nil
        self.normalizedBox = normalizedBox
        self.normalizedPoint = normalizedPoint ?? normalizedBox.center
        self.mode = mode
    }

    private enum CodingKeys: String, CodingKey {
        case name, normalizedBox, normalizedPoint, mode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawName = (try? c.decodeIfPresent(String.self, forKey: .name))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let box = (try? c.decodeIfPresent(NormalizedRect.self, forKey: .normalizedBox)) ?? NormalizedRect(x: 0.35, y: 0.35, w: 0.3, h: 0.3)
        let point = (try? c.decodeIfPresent(NormalizedPoint.self, forKey: .normalizedPoint)) ?? box.center
        let mode = (try? c.decodeIfPresent(UserSubjectSelectionMode.self, forKey: .mode)) ?? .screenTap

        self.name = (rawName?.isEmpty == false) ? rawName : nil
        self.normalizedBox = box
        self.normalizedPoint = point
        self.mode = mode
    }

    public func clamped() -> UserSubjectSelection {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let clampedBox = normalizedBox.clamped()
        let clampedPoint = normalizedPoint.clamped(to: 0.0...1.0)
        return UserSubjectSelection(
            name: (trimmed?.isEmpty == false) ? trimmed : nil,
            normalizedBox: clampedBox,
            normalizedPoint: clampedPoint,
            mode: mode
        )
    }
}

// MARK: - SpatialGuidance (V2 Visual Alignment Protocol)

/// Discrete spatial camera movement instruction for idiot-proof visual arrow guidance.
public enum MoveDirection: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case left
    case right
    case up
    case down
    case closer
    case back
    case zoomIn
    case zoomOut
    case tiltUp
    case tiltDown
    case levelLeft
    case levelRight
    case holdStill

    /// Concise everyday plain-Chinese label (2–6 chars, zero photography jargon).
    public var defaultShortLabel: String {
        switch self {
        case .left: return "往左移"
        case .right: return "往右移"
        case .up: return "举高点"
        case .down: return "蹲低点"
        case .closer: return "凑近点"
        case .back: return "退后点"
        case .zoomIn: return "切2倍更干净"
        case .zoomOut: return "换广角"
        case .tiltUp: return "抬高镜头"
        case .tiltDown: return "压低镜头"
        case .levelLeft, .levelRight: return "拿正一点"
        case .holdStill: return "完美"
        }
    }

    /// Formats a context-accurate plain-Chinese cue incorporating actual recommended zoom factor
    /// (e.g. `.zoomIn` + `4.0` -> `"切4倍更干净"`, `.zoomOut` + `0.5` -> `"切0.5倍广角"`, `.zoomOut` + `1.0` -> `"切1倍"`).
    public func formattedShortLabel(recommendedZoomFactor: Double?) -> String {
        guard let zoom = recommendedZoomFactor, zoom.isFinite, zoom > 0 else {
            return defaultShortLabel
        }
        let roundedInt = zoom.rounded()
        let zoomText = abs(zoom - roundedInt) < 0.05
            ? "\(Int(roundedInt))"
            : String(format: "%.1f", zoom)

        switch self {
        case .zoomIn:
            return "切\(zoomText)倍更干净"
        case .zoomOut:
            return zoom < 1.0 ? "切\(zoomText)倍广角" : "切\(zoomText)倍"
        default:
            return defaultShortLabel
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let raw = try? container.decode(String.self) else {
            self = .holdStill
            return
        }
        if let exact = MoveDirection(rawValue: raw) {
            self = exact
            return
        }
        let normalized = raw
            .lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
        switch normalized {
        case "left", "moveleft", "panleft":
            self = .left
        case "right", "moveright", "panright":
            self = .right
        case "up", "moveup", "higher":
            self = .up
        case "down", "movedown", "lower":
            self = .down
        case "closer", "forward", "stepin":
            self = .closer
        case "back", "backward", "stepback", "away":
            self = .back
        case "zoomin", "zoom", "2x", "telephoto", "tighter":
            self = .zoomIn
        case "zoomout", "wide", "ultrawide", "0.5x", "wider":
            self = .zoomOut
        case "tiltup", "pitchup", "lookup":
            self = .tiltUp
        case "tiltdown", "pitchdown", "lookdown":
            self = .tiltDown
        case "levelleft", "rollleft", "tiltleft", "rotateleft":
            self = .levelLeft
        case "levelright", "rollright", "tiltright", "rotateright":
            self = .levelRight
        case "holdstill", "hold", "still", "aligned", "perfect", "none", "ok":
            self = .holdStill
        default:
            self = .holdStill
        }
    }
}

/// Qualitative movement magnitude paired with `MoveDirection`.
public enum MoveAmount: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case none
    case small
    case medium
    case large

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let raw = try? container.decode(String.self) else {
            self = .none
            return
        }
        if let exact = MoveAmount(rawValue: raw) {
            self = exact
            return
        }
        switch raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
        case "none", "zero", "aligned":
            self = .none
        case "small", "slight", "tiny", "little", "subtle":
            self = .small
        case "medium", "moderate", "mid", "normal":
            self = .medium
        case "large", "big", "far", "major":
            self = .large
        default:
            self = .none
        }
    }
}

/// Structured spatial guidance driving 60fps local motion reticle alignment and concise directional arrows.
public struct SpatialGuidance: Codable, Equatable, Hashable, Sendable {
    public var direction: MoveDirection
    public var amount: MoveAmount
    /// Current subject center in normalized `[0, 1]` top-left frame coordinates.
    public var currentSubjectPoint: NormalizedPoint?
    /// Ideal target point in normalized `[0, 1]` top-left frame coordinates.
    public var targetPoint: NormalizedPoint?
    /// Required pitch adjustment in degrees (`-30...30`, `+` tilt up, `-` tilt down).
    public var pitchDeltaDegrees: Double
    /// Required roll adjustment in degrees (`-30...30`, `+` CW, `-` CCW).
    public var rollDeltaDegrees: Double
    /// Required yaw adjustment in degrees (`-30...30`, `+` pan right, `-` pan left).
    public var yawDeltaDegrees: Double
    /// Concise plain-Chinese instruction (2–5 chars), falling back to `direction.defaultShortLabel`.
    public var shortLabel: String
    /// True when framing is already aligned and ready to shoot.
    public var isAligned: Bool
    /// Optional optical zoom factor recommended when `direction` is `.zoomIn` or `.zoomOut` (e.g. `2.0`, `0.5`).
    public var recommendedZoomFactor: Double?

    /// Canonical aligned guidance state (`holdStill` / `none` / `"完美"` / `isAligned: true`).
    public static let aligned = SpatialGuidance(
        direction: .holdStill,
        amount: .none,
        currentSubjectPoint: nil,
        targetPoint: nil,
        pitchDeltaDegrees: 0.0,
        rollDeltaDegrees: 0.0,
        yawDeltaDegrees: 0.0,
        shortLabel: MoveDirection.holdStill.defaultShortLabel,
        isAligned: true,
        recommendedZoomFactor: nil
    )

    public init(
        direction: MoveDirection = .holdStill,
        amount: MoveAmount = .none,
        currentSubjectPoint: NormalizedPoint? = nil,
        targetPoint: NormalizedPoint? = nil,
        pitchDeltaDegrees: Double = 0.0,
        rollDeltaDegrees: Double = 0.0,
        yawDeltaDegrees: Double = 0.0,
        shortLabel: String = "",
        isAligned: Bool = false,
        recommendedZoomFactor: Double? = nil
    ) {
        self.direction = direction
        self.amount = amount
        self.currentSubjectPoint = currentSubjectPoint
        self.targetPoint = targetPoint
        self.pitchDeltaDegrees = pitchDeltaDegrees
        self.rollDeltaDegrees = rollDeltaDegrees
        self.yawDeltaDegrees = yawDeltaDegrees
        let trimmed = shortLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        self.shortLabel = trimmed.isEmpty ? direction.defaultShortLabel : trimmed
        self.isAligned = isAligned
        self.recommendedZoomFactor = recommendedZoomFactor
    }

    private enum CodingKeys: String, CodingKey {
        case direction
        case amount
        case currentSubjectPoint
        case targetPoint
        case pitchDeltaDegrees
        case rollDeltaDegrees
        case yawDeltaDegrees
        case shortLabel
        case isAligned
        case recommendedZoomFactor
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedDirection = (try? c.decodeIfPresent(MoveDirection.self, forKey: .direction)) ?? .holdStill
        let defaultAmount: MoveAmount = (decodedDirection == .holdStill) ? .none : .small
        let decodedAmount = (try? c.decodeIfPresent(MoveAmount.self, forKey: .amount)) ?? defaultAmount
        let decodedSubject = try? c.decodeIfPresent(NormalizedPoint.self, forKey: .currentSubjectPoint)
        let decodedTarget = try? c.decodeIfPresent(NormalizedPoint.self, forKey: .targetPoint)
        let pitch = c.decodeLossyDouble(forKey: .pitchDeltaDegrees) ?? 0.0
        let roll = c.decodeLossyDouble(forKey: .rollDeltaDegrees) ?? 0.0
        let yaw = c.decodeLossyDouble(forKey: .yawDeltaDegrees) ?? 0.0
        let rawLabel = (try? c.decodeIfPresent(String.self, forKey: .shortLabel))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let decodedAligned = (try? c.decodeIfPresent(Bool.self, forKey: .isAligned)) ?? (decodedDirection == .holdStill && decodedAmount == .none)
        let decodedZoom = c.decodeLossyDouble(forKey: .recommendedZoomFactor)

        self.direction = decodedDirection
        self.amount = decodedAmount
        self.currentSubjectPoint = decodedSubject
        self.targetPoint = decodedTarget
        self.pitchDeltaDegrees = pitch
        self.rollDeltaDegrees = roll
        self.yawDeltaDegrees = yaw
        self.shortLabel = rawLabel.isEmpty ? decodedDirection.defaultShortLabel : rawLabel
        self.isAligned = decodedAligned
        self.recommendedZoomFactor = decodedZoom.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
    }

    /// Clamps angular deltas to `-30...30°`, points to `[0, 1]`, zoom to `0.5...10.0`, and guarantees a non-empty plain-Chinese label.
    public func clamped() -> SpatialGuidance {
        let trimmed = shortLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let clampedZoom = recommendedZoomFactor.flatMap { value -> Double? in
            guard value.isFinite, value > 0 else { return nil }
            return clampFinite(value, to: 0.5...10.0, fallback: 1.0)
        }
        return SpatialGuidance(
            direction: direction,
            amount: amount,
            currentSubjectPoint: currentSubjectPoint?.clamped(to: 0.0...1.0),
            targetPoint: targetPoint?.clamped(to: 0.0...1.0),
            pitchDeltaDegrees: clampFinite(pitchDeltaDegrees, to: -30.0...30.0, fallback: 0.0),
            rollDeltaDegrees: clampFinite(rollDeltaDegrees, to: -30.0...30.0, fallback: 0.0),
            yawDeltaDegrees: clampFinite(yawDeltaDegrees, to: -30.0...30.0, fallback: 0.0),
            shortLabel: trimmed.isEmpty ? direction.defaultShortLabel : trimmed,
            isAligned: isAligned,
            recommendedZoomFactor: clampedZoom
        )
    }
}

// MARK: - OpticalIntent, CinemaLookDirective & HiddenFrameSuggestion (V3.0)

/// Physical optical intent driving variable aperture, shutter ceiling, and highlight strategy in `ExposureSolver`.
public enum OpticalIntent: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case bokeh
    case starburst
    case edgeToEdgeSharp
    case freezeMotion

    public var displayLabel: String {
        switch self {
        case .bokeh: return "奶油虚化"
        case .starburst: return "光学星芒"
        case .edgeToEdgeSharp: return "全景清晰"
        case .freezeMotion: return "凝结瞬间"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        if let exact = OpticalIntent(rawValue: raw) {
            self = exact
            return
        }
        let normalized = raw
            .lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
        switch normalized {
        case "bokeh", "shallowdof", "portraitbokeh":
            self = .bokeh
        case "starburst", "sunstar", "diffractionstar":
            self = .starburst
        case "edgetoedgesharp", "deepdof", "sharp", "landscapesharpen":
            self = .edgeToEdgeSharp
        case "freezemotion", "freeze", "action", "fastshutter":
            self = .freezeMotion
        default:
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown OpticalIntent value: \(raw)"
            )
        }
    }
}

/// Real-time cinema look directive emitted by AI Director for silky 0.45s live viewfinder "入戏" development.
public struct CinemaLookDirective: Codable, Equatable, Hashable, Sendable {
    public var lutID: String
    public var lutIntensity: Double
    public var halation: Double
    public var grain: Double
    public var exposureDelta: Double
    public var contrast: Double
    public var highlightsDelta: Double
    public var shadowsDelta: Double
    public var temperatureDelta: Double
    public var tintDelta: Double
    public var vibrance: Double
    public var vignette: Double
    /// Concise poetic plain-Chinese whisper (`<= 16` chars, e.g. `"雨夜青橙 · 压光留霓虹"`).
    public var moodCaption: String

    public init(
        lutID: String = "",
        lutIntensity: Double = 0.78,
        halation: Double = 0.0,
        grain: Double = 0.0,
        exposureDelta: Double = 0.0,
        contrast: Double = 1.0,
        highlightsDelta: Double = 0.0,
        shadowsDelta: Double = 0.0,
        temperatureDelta: Double = 0.0,
        tintDelta: Double = 0.0,
        vibrance: Double = 0.0,
        vignette: Double = 0.0,
        moodCaption: String = ""
    ) {
        self.lutID = lutID
        self.lutIntensity = lutIntensity
        self.halation = halation
        self.grain = grain
        self.exposureDelta = exposureDelta
        self.contrast = contrast
        self.highlightsDelta = highlightsDelta
        self.shadowsDelta = shadowsDelta
        self.temperatureDelta = temperatureDelta
        self.tintDelta = tintDelta
        self.vibrance = vibrance
        self.vignette = vignette
        self.moodCaption = moodCaption
    }

    private enum CodingKeys: String, CodingKey {
        case lutID, lutIntensity, halation, grain
        case exposureDelta, contrast, highlightsDelta, shadowsDelta
        case temperatureDelta, tintDelta, vibrance, vignette, moodCaption
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.lutID = (try? c.decodeIfPresent(String.self, forKey: .lutID))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.lutIntensity = c.decodeLossyDouble(forKey: .lutIntensity) ?? 0.78
        self.halation = c.decodeLossyDouble(forKey: .halation) ?? 0.0
        self.grain = c.decodeLossyDouble(forKey: .grain) ?? 0.0
        self.exposureDelta = c.decodeLossyDouble(forKey: .exposureDelta) ?? 0.0
        self.contrast = c.decodeLossyDouble(forKey: .contrast) ?? 1.0
        self.highlightsDelta = c.decodeLossyDouble(forKey: .highlightsDelta) ?? 0.0
        self.shadowsDelta = c.decodeLossyDouble(forKey: .shadowsDelta) ?? 0.0
        self.temperatureDelta = c.decodeLossyDouble(forKey: .temperatureDelta) ?? 0.0
        self.tintDelta = c.decodeLossyDouble(forKey: .tintDelta) ?? 0.0
        self.vibrance = c.decodeLossyDouble(forKey: .vibrance) ?? 0.0
        self.vignette = c.decodeLossyDouble(forKey: .vignette) ?? 0.0
        self.moodCaption = (try? c.decodeIfPresent(String.self, forKey: .moodCaption))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    public func clamped() -> CinemaLookDirective {
        let trimmedLUT = lutID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCaption = moodCaption.trimmingCharacters(in: .whitespacesAndNewlines)
        return CinemaLookDirective(
            lutID: trimmedLUT,
            lutIntensity: clampFinite(lutIntensity, to: 0.0...1.0, fallback: 0.78),
            halation: clampFinite(halation, to: 0.0...0.65, fallback: 0.0),
            grain: clampFinite(grain, to: 0.0...0.35, fallback: 0.0),
            exposureDelta: clampFinite(exposureDelta, to: -1.2...0.8, fallback: 0.0),
            contrast: clampFinite(contrast, to: 0.85...1.30, fallback: 1.0),
            highlightsDelta: clampFinite(highlightsDelta, to: -0.65...0.35, fallback: 0.0),
            shadowsDelta: clampFinite(shadowsDelta, to: -0.45...0.45, fallback: 0.0),
            temperatureDelta: clampFinite(temperatureDelta, to: -1200.0...1200.0, fallback: 0.0),
            tintDelta: clampFinite(tintDelta, to: -35.0...35.0, fallback: 0.0),
            vibrance: clampFinite(vibrance, to: -0.35...0.35, fallback: 0.0),
            vignette: clampFinite(vignette, to: 0.0...0.45, fallback: 0.0),
            moodCaption: String(trimmedCaption.prefix(16))
        )
    }

    /// Converts this live directive into a Display P3 `ColorRecipe` ready for 60fps viewfinder & photo rendering.
    public func toColorRecipe() -> ColorRecipe {
        let c = clamped()
        let resolvedName = c.moodCaption.isEmpty ? "电影入戏" : c.moodCaption
        let activeLUT: String? = c.lutID.isEmpty ? nil : c.lutID
        return ColorRecipe(
            styleName: resolvedName,
            explanation: c.moodCaption,
            global: GlobalAdjustments(
                exposure: c.exposureDelta,
                contrast: c.contrast,
                highlights: c.highlightsDelta,
                shadows: c.shadowsDelta,
                blacks: 0.0,
                whites: 0.0,
                temperatureDelta: c.temperatureDelta,
                tintDelta: c.tintDelta,
                vibrance: c.vibrance,
                saturation: 0.0
            ),
            splitTone: .identity,
            film: FilmAdjustments(
                grainAmount: c.grain,
                grainSize: 1.05,
                halationAmount: c.halation,
                vignetteIntensity: c.vignette,
                lutID: activeLUT,
                lutIntensity: activeLUT == nil ? 1.0 : c.lutIntensity
            ),
            local: .identity,
            geometry: .identity
        ).clamped()
    }
}

/// Leica-M-style bright-line sub-composition suggestion spotted by AI inside a wider viewfinder frame (`寻景魔镜`).
public struct HiddenFrameSuggestion: Codable, Equatable, Hashable, Sendable {
    /// Sub-frame rectangle in upright `[0..1]` top-left coordinates.
    public var box: NormalizedRect
    /// Recommended optical zoom stop (snapped against `availableZoomFactors`).
    public var recommendedZoom: Double
    /// Recommended cinema/print aspect ratio preset (e.g. `.ratio239x100`, `.ratio16x9`, `.ratio4x5`).
    public var recommendedAspect: AspectRatioPreset
    /// Compact badge tag (`<= 12` chars, e.g. `"4× 电影感"`).
    public var tag: String
    /// Short human reason (`<= 14` chars, e.g. `"夕阳切角更震撼"`).
    public var reasonShort: String

    public init(
        box: NormalizedRect,
        recommendedZoom: Double,
        recommendedAspect: AspectRatioPreset = .original,
        tag: String = "",
        reasonShort: String = ""
    ) {
        self.box = box
        self.recommendedZoom = recommendedZoom
        self.recommendedAspect = recommendedAspect
        self.tag = tag
        self.reasonShort = reasonShort
    }

    private enum CodingKeys: String, CodingKey {
        case box, recommendedZoom, recommendedAspect, tag, reasonShort
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.box = (try? c.decodeIfPresent(NormalizedRect.self, forKey: .box)) ?? NormalizedRect(x: 0.25, y: 0.25, w: 0.5, h: 0.5)
        self.recommendedZoom = c.decodeLossyDouble(forKey: .recommendedZoom) ?? 2.0
        self.recommendedAspect = (try? c.decodeIfPresent(AspectRatioPreset.self, forKey: .recommendedAspect)) ?? .original
        self.tag = (try? c.decodeIfPresent(String.self, forKey: .tag))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.reasonShort = (try? c.decodeIfPresent(String.self, forKey: .reasonShort))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// Basic bounds clamping without device capability filtering.
    public func clamped() -> HiddenFrameSuggestion {
        let clampedBox = box.clamped()
        let clampedZoom = clampFinite(recommendedZoom, to: 0.5...10.0, fallback: 2.0)
        return HiddenFrameSuggestion(
            box: clampedBox,
            recommendedZoom: clampedZoom,
            recommendedAspect: recommendedAspect,
            tag: String(tag.trimmingCharacters(in: .whitespacesAndNewlines).prefix(12)),
            reasonShort: String(reasonShort.trimmingCharacters(in: .whitespacesAndNewlines).prefix(14))
        )
    }

    /// Validates box proportions and snaps `recommendedZoom` to the nearest optical stop in `availableZoomFactors`.
    /// Returns `nil` when `availableZoomFactors` has no positive zoom, when `box` is degenerate (`w < 0.14` or `h < 0.14`),
    /// or when `box` covers essentially the full frame (`w > 0.92 && h > 0.92`).
    public func clamped(availableZoomFactors: [Double]) -> HiddenFrameSuggestion? {
        let validZooms = availableZoomFactors.filter { $0.isFinite && $0 > 0 }.sorted()
        guard !validZooms.isEmpty else { return nil }

        let clampedBox = box.clamped()
        guard clampedBox.w >= 0.14, clampedBox.h >= 0.14 else { return nil }
        guard !(clampedBox.w > 0.92 && clampedBox.h > 0.92) else { return nil }

        let safeRequested = (recommendedZoom.isFinite && recommendedZoom > 0) ? recommendedZoom : (validZooms.first ?? 1.0)
        let targetLog = log2(safeRequested)
        let snappedZoom = validZooms.min { lhs, rhs in
            abs(log2(lhs) - targetLog) < abs(log2(rhs) - targetLog)
        } ?? validZooms[0]

        return HiddenFrameSuggestion(
            box: clampedBox,
            recommendedZoom: snappedZoom,
            recommendedAspect: recommendedAspect,
            tag: String(tag.trimmingCharacters(in: .whitespacesAndNewlines).prefix(12)),
            reasonShort: String(reasonShort.trimmingCharacters(in: .whitespacesAndNewlines).prefix(14))
        )
    }
}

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
    public var opticalIntent: OpticalIntent?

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
        focusLensPosition: Float? = nil,
        opticalIntent: OpticalIntent? = nil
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
        self.opticalIntent = opticalIntent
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
        case opticalIntent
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
        self.opticalIntent = try? c.decodeIfPresent(OpticalIntent.self, forKey: .opticalIntent)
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
            focusLensPosition: focusLensPosition.map { clampFinite($0, to: 0.0...1.0, fallback: 0.5) },
            opticalIntent: opticalIntent
        )
    }
}

// MARK: - DirectorDecision

/// Pre-capture AI director response combining visual spatial guidance and hardware control (Protocol A).
public struct DirectorDecision: Codable, Equatable, Hashable, Sendable {
    public var sceneType: String
    public var compositionScore: Int
    public var tip: String
    public var guideBox: GuideBox?
    public var hardware: HardwareControlCommand
    public var suggestedPresetName: String?
    public var livePreviewRecipe: ColorRecipe?
    public var guidance: SpatialGuidance?
    /// Concrete plain-Chinese visual flaws spotted in the current frame (e.g. `["左侧有窗框遮挡"]`).
    public var defects: [String]
    /// Concise human reason (`<= 10` Chinese chars, e.g. `"避开左侧窗框"`) shown under the directional cue.
    public var reasonShort: String?
    /// Indicates whether the frame has a single clear subject or multiple competing candidates.
    public var subjectStatus: SubjectIntentStatus
    /// Plain-Chinese name of the detected or user-selected subject (2–6 chars, e.g. `"蓝色天桥"`).
    public var detectedSubjectName: String?
    /// Bounding box of the detected/selected subject in upright `[0..1]` top-left coordinates.
    public var detectedSubjectBox: NormalizedRect?
    /// Up to 3 selectable visible subject candidates when `subjectStatus == .ambiguous`.
    public var subjectCandidates: [SubjectCandidate]
    /// Optional real-time cinema look directive for 0.45s live viewfinder optical develop (`一键入戏`).
    public var cinemaLook: CinemaLookDirective?
    /// Optional hidden Leica bright-line sub-composition spotted inside a wider scene (`寻景魔镜`).
    public var hiddenFrame: HiddenFrameSuggestion?

    public init(
        sceneType: String = "general",
        compositionScore: Int = 50,
        tip: String = "",
        guideBox: GuideBox? = nil,
        hardware: HardwareControlCommand = .automatic,
        suggestedPresetName: String? = nil,
        livePreviewRecipe: ColorRecipe? = nil,
        guidance: SpatialGuidance? = nil,
        defects: [String] = [],
        reasonShort: String? = nil,
        subjectStatus: SubjectIntentStatus = .clear,
        detectedSubjectName: String? = nil,
        detectedSubjectBox: NormalizedRect? = nil,
        subjectCandidates: [SubjectCandidate] = [],
        cinemaLook: CinemaLookDirective? = nil,
        hiddenFrame: HiddenFrameSuggestion? = nil
    ) {
        self.sceneType = sceneType
        self.compositionScore = compositionScore
        self.tip = tip
        self.guideBox = guideBox
        self.hardware = hardware
        self.suggestedPresetName = suggestedPresetName
        self.livePreviewRecipe = livePreviewRecipe
        self.guidance = guidance
        self.defects = defects
        self.reasonShort = reasonShort
        self.subjectStatus = subjectStatus
        self.detectedSubjectName = detectedSubjectName
        self.detectedSubjectBox = detectedSubjectBox
        self.subjectCandidates = subjectCandidates
        self.cinemaLook = cinemaLook
        self.hiddenFrame = hiddenFrame
    }

    private enum CodingKeys: String, CodingKey {
        case sceneType
        case compositionScore
        case tip
        case guideBox
        case hardware
        case suggestedPresetName
        case livePreviewRecipe
        case guidance
        case defects
        case reasonShort
        case subjectStatus
        case detectedSubjectName
        case detectedSubjectBox
        case subjectCandidates
        case cinemaLook
        case hiddenFrame
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawScene = (try? c.decodeIfPresent(String.self, forKey: .sceneType))?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sceneType = (rawScene?.isEmpty == false) ? rawScene! : "general"
        let clampedScore = min(max(c.decodeLossyInt(forKey: .compositionScore) ?? 50, 0), 100)
        self.compositionScore = clampedScore
        self.guideBox = try? c.decodeIfPresent(GuideBox.self, forKey: .guideBox)
        self.hardware = (try? c.decodeIfPresent(HardwareControlCommand.self, forKey: .hardware)) ?? .automatic
        self.suggestedPresetName = try? c.decodeIfPresent(String.self, forKey: .suggestedPresetName)
        self.livePreviewRecipe = try? c.decodeIfPresent(ColorRecipe.self, forKey: .livePreviewRecipe)

        let rawDefects = (try? c.decodeIfPresent([String].self, forKey: .defects)) ?? []
        let cleanedDefects = rawDefects
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        self.defects = cleanedDefects

        let rawReason = (try? c.decodeIfPresent(String.self, forKey: .reasonShort))?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.reasonShort = (rawReason?.isEmpty == false) ? rawReason : nil

        let decodedSubjectStatus = (try? c.decodeIfPresent(SubjectIntentStatus.self, forKey: .subjectStatus)) ?? .clear
        self.subjectStatus = decodedSubjectStatus

        let rawDetectedName = (try? c.decodeIfPresent(String.self, forKey: .detectedSubjectName))?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.detectedSubjectName = (rawDetectedName?.isEmpty == false) ? rawDetectedName : nil
        self.detectedSubjectBox = try? c.decodeIfPresent(NormalizedRect.self, forKey: .detectedSubjectBox)

        let rawCandidates = (try? c.decodeIfPresent([SubjectCandidate].self, forKey: .subjectCandidates)) ?? []
        self.subjectCandidates = Array(
            rawCandidates
                .map { $0.clamped() }
                .filter { !$0.name.isEmpty }
                .prefix(3)
        )

        self.cinemaLook = try? c.decodeIfPresent(CinemaLookDirective.self, forKey: .cinemaLook)
        self.hiddenFrame = try? c.decodeIfPresent(HiddenFrameSuggestion.self, forKey: .hiddenFrame)

        let decodedGuidance = try? c.decodeIfPresent(SpatialGuidance.self, forKey: .guidance)
        if let decodedGuidance {
            self.guidance = decodedGuidance
        } else if decodedSubjectStatus == .clear && cleanedDefects.isEmpty && clampedScore >= 88 {
            self.guidance = .aligned
        } else {
            self.guidance = nil
        }

        let rawTip = (try? c.decodeIfPresent(String.self, forKey: .tip)) ?? ""
        if rawTip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let decodedGuidance {
            self.tip = decodedGuidance.shortLabel
        } else {
            self.tip = rawTip
        }
    }

    public func clamped() -> DirectorDecision {
        let cleanedDefects = defects
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let cleanedReason = reasonShort?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedDetectedName = detectedSubjectName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedCandidates = Array(
            subjectCandidates
                .map { $0.clamped() }
                .filter { !$0.name.isEmpty }
                .prefix(3)
        )
        return DirectorDecision(
            sceneType: sceneType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "general" : sceneType,
            compositionScore: min(max(compositionScore, 0), 100),
            tip: tip,
            guideBox: guideBox?.clamped(),
            hardware: hardware.clamped(),
            suggestedPresetName: suggestedPresetName,
            livePreviewRecipe: livePreviewRecipe?.clamped(),
            guidance: guidance?.clamped(),
            defects: cleanedDefects,
            reasonShort: (cleanedReason?.isEmpty == false) ? cleanedReason : nil,
            subjectStatus: subjectStatus,
            detectedSubjectName: (cleanedDetectedName?.isEmpty == false) ? cleanedDetectedName : nil,
            detectedSubjectBox: detectedSubjectBox?.clamped(),
            subjectCandidates: cleanedCandidates,
            cinemaLook: cinemaLook?.clamped(),
            hiddenFrame: hiddenFrame?.clamped()
        )
    }
}
