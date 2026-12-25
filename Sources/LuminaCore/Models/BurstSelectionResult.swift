import Foundation

/// Per-frame ranking entry produced during burst photo evaluation.
public struct BurstShotRanking: Codable, Equatable, Hashable, Sendable {
    public var index: Int
    public var score: Int
    public var note: String

    public init(index: Int, score: Int, note: String = "") {
        self.index = index
        self.score = score
        self.note = note
    }

    private enum CodingKeys: String, CodingKey {
        case index, score, note
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.index = c.decodeLossyInt(forKey: .index) ?? 0
        self.score = min(max(c.decodeLossyInt(forKey: .score) ?? 0, 0), 100)
        self.note = (try? c.decodeIfPresent(String.self, forKey: .note)) ?? ""
    }

    public func clamped(shotCount: Int? = nil) -> BurstShotRanking {
        let clampedIndex: Int
        if let shotCount, shotCount > 0 {
            clampedIndex = min(max(index, 0), shotCount - 1)
        } else {
            clampedIndex = max(index, 0)
        }
        return BurstShotRanking(
            index: clampedIndex,
            score: min(max(score, 0), 100),
            note: note
        )
    }
}

/// AI burst selection result identifying the sharpest, best-composed shot (Protocol C).
public struct BurstSelectionResult: Codable, Equatable, Hashable, Sendable {
    public var bestIndex: Int
    public var summary: String
    public var rankings: [BurstShotRanking]

    public init(
        bestIndex: Int,
        summary: String,
        rankings: [BurstShotRanking]
    ) {
        self.bestIndex = bestIndex
        self.summary = summary
        self.rankings = rankings
    }

    private enum CodingKeys: String, CodingKey {
        case bestIndex, summary, rankings
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedRankings = (try? c.decodeIfPresent([BurstShotRanking].self, forKey: .rankings)) ?? []
        self.rankings = decodedRankings
        if let decodedBest = c.decodeLossyInt(forKey: .bestIndex) {
            self.bestIndex = max(decodedBest, 0)
        } else if let topRanked = decodedRankings.max(by: { $0.score < $1.score }) {
            self.bestIndex = max(topRanked.index, 0)
        } else {
            self.bestIndex = 0
        }
        self.summary = (try? c.decodeIfPresent(String.self, forKey: .summary)) ?? ""
    }

    /// Validates and clamps indices and scores against the actual number of burst frames submitted.
    public func validated(shotCount: Int) -> BurstSelectionResult {
        guard shotCount > 0 else {
            return BurstSelectionResult(bestIndex: 0, summary: summary, rankings: [])
        }
        let validRankings = rankings
            .filter { $0.index >= 0 && $0.index < shotCount }
            .map { $0.clamped(shotCount: shotCount) }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.index < rhs.index
            }
        let clampedBest: Int
        if bestIndex >= 0 && bestIndex < shotCount {
            clampedBest = bestIndex
        } else {
            clampedBest = validRankings.first?.index ?? 0
        }
        return BurstSelectionResult(
            bestIndex: clampedBest,
            summary: summary,
            rankings: validRankings
        )
    }
}
