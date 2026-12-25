import Foundation

// MARK: - Session Turn & Snapshot

/// Compact text-only record of a completed viewfinder director decision (never stores image bytes).
public struct DirectorSessionTurn: Codable, Equatable, Hashable, Sendable {
    public let timestamp: Date
    public let sceneType: String
    public let direction: MoveDirection
    public let amount: MoveAmount
    public let shortLabel: String
    public let compositionScore: Int
    public let isAligned: Bool
    public let userIntent: String?
    public let evBias: Float?
    public let kelvin: Float?
    public let defects: [String]
    public let zoomFactor: Double?
    public let subjectName: String?
    public let subjectBox: NormalizedRect?

    public init(
        timestamp: Date = Date(),
        sceneType: String,
        direction: MoveDirection,
        amount: MoveAmount,
        shortLabel: String,
        compositionScore: Int,
        isAligned: Bool,
        userIntent: String? = nil,
        evBias: Float? = nil,
        kelvin: Float? = nil,
        defects: [String] = [],
        zoomFactor: Double? = nil,
        subjectName: String? = nil,
        subjectBox: NormalizedRect? = nil
    ) {
        self.timestamp = timestamp
        self.sceneType = sceneType
        self.direction = direction
        self.amount = amount
        self.shortLabel = shortLabel
        self.compositionScore = min(max(compositionScore, 0), 100)
        self.isAligned = isAligned
        self.userIntent = userIntent
        self.evBias = evBias
        self.kelvin = kelvin
        self.defects = defects
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        self.zoomFactor = zoomFactor.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        let trimmedSubject = subjectName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.subjectName = (trimmedSubject?.isEmpty == false) ? trimmedSubject : nil
        self.subjectBox = subjectBox?.clamped()
    }
}

/// Lightweight, serializable short-term session snapshot passed to `PromptBuilder` (zero image data).
public struct DirectorSessionSnapshot: Codable, Equatable, Hashable, Sendable {
    public let activeUserPreference: String?
    public let recentTurns: [DirectorSessionTurn]
    public let capturedAt: Date

    public init(
        activeUserPreference: String? = nil,
        recentTurns: [DirectorSessionTurn] = [],
        capturedAt: Date = Date()
    ) {
        let trimmedPref = activeUserPreference?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.activeUserPreference = (trimmedPref?.isEmpty == false) ? trimmedPref : nil
        self.recentTurns = recentTurns
        self.capturedAt = capturedAt
    }

    public var isEmpty: Bool {
        activeUserPreference == nil && recentTurns.isEmpty
    }

    /// Formats a compact, token-efficient text summary for injection into the user prompt.
    public func formattedPromptSummary(referenceDate: Date? = nil) -> String? {
        guard !isEmpty else { return nil }
        let refDate = referenceDate ?? capturedAt

        var lines: [String] = []
        if let activeUserPreference {
            lines.append("activeUserPreference: \"\(activeUserPreference)\"")
        }

        if !recentTurns.isEmpty {
            lines.append("recentTurns (oldest to newest):")
            for turn in recentTurns {
                let elapsedSeconds = max(0, Int(refDate.timeIntervalSince(turn.timestamp).rounded()))
                var parts: [String] = [
                    "\(elapsedSeconds)s ago",
                    "scene=\(turn.sceneType)",
                    "direction=\(turn.direction.rawValue)",
                    "amount=\(turn.amount.rawValue)",
                    "label=\"\(turn.shortLabel)\"",
                    "score=\(turn.compositionScore)",
                    "aligned=\(turn.isAligned)"
                ]
                if let subjectName = turn.subjectName, !subjectName.isEmpty {
                    parts.append("subject=\"\(subjectName)\"")
                }
                if let box = turn.subjectBox, box.w > 0.05, box.h > 0.05 {
                    parts.append(String(format: "subjectBox=(x=%.2f..%.2f,y=%.2f..%.2f)", box.minX, box.maxX, box.minY, box.maxY))
                }
                if !turn.defects.isEmpty {
                    let quotedDefects = turn.defects.map { "\"\($0)\"" }.joined(separator: ", ")
                    parts.append("defects=[\(quotedDefects)]")
                }
                if let zoom = turn.zoomFactor {
                    parts.append(String(format: "zoom=%.1fx", zoom))
                }
                if let evBias = turn.evBias {
                    parts.append(String(format: "evBias=%.2f", evBias))
                }
                if let kelvin = turn.kelvin {
                    parts.append("kelvin=\(Int(kelvin.rounded()))")
                }
                if let intent = turn.userIntent, !intent.isEmpty {
                    parts.append("intent=\"\(intent)\"")
                }
                lines.append("- " + parts.joined(separator: ", "))
            }

            if recentTurns.count >= 2,
               let prevBox = recentTurns[recentTurns.count - 2].subjectBox,
               let currBox = recentTurns[recentTurns.count - 1].subjectBox,
               prevBox.w > 0.05, currBox.w > 0.05 {
                let prevEdgeMargin = min(prevBox.minX, 1.0 - prevBox.maxX, prevBox.minY, 1.0 - prevBox.maxY)
                let currEdgeMargin = min(currBox.minX, 1.0 - currBox.maxX, currBox.minY, 1.0 - currBox.maxY)
                if currEdgeMargin < prevEdgeMargin - 0.04 && currEdgeMargin < 0.16 {
                    lines.append("WARNING: The last camera movement pushed the subject CLOSER to a screen edge! Do NOT repeat that failed direction — reverse camera direction to bring the subject back toward center!")
                }
            }
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - DirectorSessionMemory

/// Sliding-window short-term session memory and deterministic anti-flip-flop dampener
/// for the real-time viewfinder AI director.
///
/// Stores up to `maxTurns` text-only turns (zero images, including spotted `defects` and `zoomFactor`)
/// with automatic TTL expiration (`90s` for framing turns, `180s` for active spoken/text preferences):
/// - Enforces a dedicated `12s` opposite-zoom cooldown (`.zoomIn <-> .zoomOut`) regardless of `defects`
///   to prevent mechanical lens ping-ponging (quietly suppressing zoom via `guidance = nil` when
///   `defects.isEmpty`, or converting to non-zooming `.closer`/`.back` when `!defects.isEmpty`).
/// - Dampens `< 10s` same-scene opposite-direction oscillations (when `defects.isEmpty`) by quietly
///   suppressing the oscillating nag (`guidance = nil`, `tip = ""`) — NEVER forging `isAligned = true`
///   or `"完美"` when DeepSeek returned `isAligned == false`.
public struct DirectorSessionMemory: Sendable, Equatable {
    public let maxTurns: Int
    public let turnExpirationSeconds: TimeInterval
    public let preferenceExpirationSeconds: TimeInterval
    public let flipFlopWindowSeconds: TimeInterval
    public let zoomCooldownSeconds: TimeInterval
    public let flipFlopLockScoreThreshold: Int

    private var turns: [DirectorSessionTurn] = []
    private var activePreference: String?
    private var activePreferenceTimestamp: Date?

    public init(
        maxTurns: Int = 4,
        turnExpirationSeconds: TimeInterval = 90.0,
        preferenceExpirationSeconds: TimeInterval = 180.0,
        flipFlopWindowSeconds: TimeInterval = 10.0,
        zoomCooldownSeconds: TimeInterval = 12.0,
        flipFlopLockScoreThreshold: Int = 76
    ) {
        self.maxTurns = max(1, maxTurns)
        self.turnExpirationSeconds = max(1.0, turnExpirationSeconds)
        self.preferenceExpirationSeconds = max(1.0, preferenceExpirationSeconds)
        self.flipFlopWindowSeconds = max(0.0, flipFlopWindowSeconds)
        self.zoomCooldownSeconds = max(0.0, zoomCooldownSeconds)
        self.flipFlopLockScoreThreshold = min(max(flipFlopLockScoreThreshold, 0), 100)
    }

    // MARK: - Snapshot & Lifecycle

    /// Returns a non-mutating snapshot of non-expired turns and active user preference at `now`.
    public func snapshot(now: Date = Date()) -> DirectorSessionSnapshot {
        let validTurns = turns
            .filter { now.timeIntervalSince($0.timestamp) <= turnExpirationSeconds }
            .suffix(maxTurns)

        let validPreference: String?
        if let pref = activePreference,
           let prefTime = activePreferenceTimestamp,
           now.timeIntervalSince(prefTime) <= preferenceExpirationSeconds {
            validPreference = pref
        } else {
            validPreference = nil
        }

        return DirectorSessionSnapshot(
            activeUserPreference: validPreference,
            recentTurns: Array(validTurns),
            capturedAt: now
        )
    }

    /// Prunes expired entries in-place and returns the fresh snapshot.
    public mutating func pruneAndSnapshot(now: Date = Date()) -> DirectorSessionSnapshot {
        pruneExpired(now: now)
        return snapshot(now: now)
    }

    /// Records a completed director decision (including spotted defects & zoom factor) and optional user intent.
    public mutating func record(
        decision: DirectorDecision,
        userIntent: String? = nil,
        now: Date = Date()
    ) {
        pruneExpired(now: now)

        let trimmedIntent = userIntent?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedIntent = (trimmedIntent?.isEmpty == false) ? trimmedIntent : nil
        if let normalizedIntent {
            activePreference = normalizedIntent
            activePreferenceTimestamp = now
        }

        let clamped = decision.clamped()
        // Do not record ambiguous disambiguation prompts as framing turns (no arrow was issued).
        guard clamped.subjectStatus == .clear else {
            return
        }

        let guidance = clamped.guidance
        let direction = guidance?.direction ?? .holdStill
        let amount = guidance?.amount ?? .none
        let isAligned = guidance?.isAligned ?? (clamped.defects.isEmpty && clamped.compositionScore >= 88)
        let shortLabel: String
        if let guidanceLabel = guidance?.shortLabel, !guidanceLabel.isEmpty {
            shortLabel = guidanceLabel
        } else if !clamped.tip.isEmpty {
            shortLabel = clamped.tip
        } else if isAligned {
            shortLabel = MoveDirection.holdStill.defaultShortLabel
        } else {
            shortLabel = ""
        }

        let recordedZoom = guidance?.recommendedZoomFactor ?? clamped.hardware.zoomFactor

        let turn = DirectorSessionTurn(
            timestamp: now,
            sceneType: clamped.sceneType,
            direction: direction,
            amount: amount,
            shortLabel: shortLabel,
            compositionScore: clamped.compositionScore,
            isAligned: isAligned,
            userIntent: normalizedIntent,
            evBias: clamped.hardware.evBias,
            kelvin: clamped.hardware.whiteBalanceKelvin,
            defects: clamped.defects,
            zoomFactor: recordedZoom,
            subjectName: clamped.detectedSubjectName,
            subjectBox: clamped.detectedSubjectBox
        )

        turns.append(turn)
        if turns.count > maxTurns {
            turns.removeFirst(turns.count - maxTurns)
        }
    }

    /// Clears framing turn history after a photo is captured so the next shot starts fresh,
    /// while preserving any active spoken/text style preference.
    public mutating func recordShutterCaptured() {
        turns.removeAll()
    }

    /// Resets session framing turns and optionally clears the active spoken/text preference.
    public mutating func reset(preserveUserPreference: Bool = false) {
        turns.removeAll()
        if !preserveUserPreference {
            activePreference = nil
            activePreferenceTimestamp = nil
        }
    }

    // MARK: - Anti-Contradiction / Flip-Flop & Zoom Ping-Pong Dampener

    /// Deterministically prevents mechanical lens ping-pong (`12s` opposite-zoom cooldown regardless
    /// of defects) and same-scene rapid opposite-direction oscillations (`< 10s`).
    ///
    /// **Ironclad Zero-Fake-Green Invariant**: This method NEVER manufactures `isAligned = true`
    /// or `"完美"` when DeepSeek returned `isAligned == false`. Flip-flops and blocked zoom
    /// oscillations are quietly suppressed (`guidance = nil`, `tip = ""`) or converted to
    /// non-zooming step cues (`.closer`/`.back` with `isAligned = false`).
    public func stabilize(
        decision: DirectorDecision,
        now: Date = Date(),
        verificationRound: Int = 0
    ) -> DirectorDecision {
        _ = verificationRound
        let normalized = decision.clamped()
        guard normalized.subjectStatus == .clear,
              var guidance = normalized.guidance,
              !guidance.isAligned,
              guidance.direction != .holdStill else {
            return normalized
        }

        // 1. Dedicated 12-second opposite-zoom cooldown (applies REGARDLESS of `defects` & scene tag
        //    to prevent infinite 1x -> 2x -> 0.5x mechanical lens ping-pong!).
        if guidance.direction == .zoomIn || guidance.direction == .zoomOut {
            if let recentZoomTurn = turns.reversed().first(where: { $0.direction == .zoomIn || $0.direction == .zoomOut }) {
                let zoomElapsed = now.timeIntervalSince(recentZoomTurn.timestamp)
                if zoomElapsed >= 0,
                   zoomElapsed <= turnExpirationSeconds,
                   zoomElapsed < zoomCooldownSeconds,
                   Self.areOppositeZoomDirections(recentZoomTurn.direction, guidance.direction) {
                    var stabilized = normalized
                    stabilized.hardware.zoomFactor = nil
                    guidance.recommendedZoomFactor = nil

                    if normalized.defects.isEmpty {
                        // Quietly suppress oscillating zoom cue without forging fake green "完美".
                        return makeSuppressedCue(from: stabilized)
                    } else {
                        // Convert blocked zoom ping-pong into a clean non-zooming step cue (NEVER fake "完美").
                        let nonZoomDirection: MoveDirection = (guidance.direction == .zoomIn) ? .closer : .back
                        guidance.direction = nonZoomDirection
                        guidance.isAligned = false
                        guidance.shortLabel = nonZoomDirection.defaultShortLabel
                        stabilized.guidance = guidance.clamped()
                        stabilized.tip = nonZoomDirection.defaultShortLabel
                        return stabilized
                    }
                }
            }
        }

        // 2. Ironclad V2.3 Anti-Fake-Green Invariant: NEVER suppress active defects on ANY round,
        //    and NEVER suppress an edge-rescue reversal when the subject is dangerously near a screen edge!
        guard normalized.defects.isEmpty else {
            return normalized
        }
        if let box = normalized.detectedSubjectBox,
           box.w > 0.05, box.h > 0.05,
           (box.minX <= 0.10 || box.maxX >= 0.90 || box.minY <= 0.10 || box.maxY >= 0.90) {
            return normalized
        }

        guard let lastTurn = turns.last else {
            return normalized
        }

        // 3. Scene-Change Guard: never suppress a cue on a brand-new scene.
        guard Self.sameScene(lastTurn.sceneType, normalized.sceneType) else {
            return normalized
        }

        let elapsed = now.timeIntervalSince(lastTurn.timestamp)
        guard elapsed >= 0,
              elapsed <= turnExpirationSeconds,
              elapsed < flipFlopWindowSeconds else {
            return normalized
        }

        guard Self.areOppositeDirections(lastTurn.direction, guidance.direction) else {
            return normalized
        }

        // Preserve gross overshoot corrections (.large); quietly suppress small/decent-score flip-flops
        // without EVER forging `isAligned = true` / "完美".
        guard guidance.amount != .large,
              guidance.amount == .small || normalized.compositionScore >= flipFlopLockScoreThreshold else {
            return normalized
        }

        return makeSuppressedCue(from: normalized)
    }

    /// Returns `true` when `lhs` and `rhs` are exact opposite movement directions along the same axis.
    public static func areOppositeDirections(_ lhs: MoveDirection, _ rhs: MoveDirection) -> Bool {
        switch (lhs, rhs) {
        case (.left, .right), (.right, .left):
            return true
        case (.up, .down), (.down, .up),
             (.tiltUp, .tiltDown), (.tiltDown, .tiltUp),
             (.up, .tiltDown), (.tiltDown, .up),
             (.tiltUp, .down), (.down, .tiltUp):
            return true
        case (.levelLeft, .levelRight), (.levelRight, .levelLeft):
            return true
        case (.closer, .back), (.back, .closer):
            return true
        case (.zoomIn, .zoomOut), (.zoomOut, .zoomIn):
            return true
        default:
            return false
        }
    }

    // MARK: - Internals

    private static func areOppositeZoomDirections(_ lhs: MoveDirection, _ rhs: MoveDirection) -> Bool {
        (lhs == .zoomIn && rhs == .zoomOut) || (lhs == .zoomOut && rhs == .zoomIn)
    }

    private static func sameScene(_ lhs: String, _ rhs: String) -> Bool {
        lhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            == rhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Quietly suppresses an oscillating nag cue (`guidance = nil`, `tip = ""`) without
    /// EVER manufacturing `isAligned = true` / `"完美"`.
    private func makeSuppressedCue(from base: DirectorDecision) -> DirectorDecision {
        var stabilized = base
        stabilized.hardware.zoomFactor = nil
        stabilized.guidance = nil
        stabilized.tip = ""
        return stabilized
    }

    private mutating func pruneExpired(now: Date) {
        let turnTTL = turnExpirationSeconds
        turns.removeAll { now.timeIntervalSince($0.timestamp) > turnTTL }
        if let prefTime = activePreferenceTimestamp,
           now.timeIntervalSince(prefTime) > preferenceExpirationSeconds {
            activePreference = nil
            activePreferenceTimestamp = nil
        }
    }
}
