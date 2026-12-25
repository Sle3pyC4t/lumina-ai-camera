import Foundation

// MARK: - ChatRole & ChatTurnDTO

/// Role of a participant in a Darkroom multi-turn AI color grading conversation.
public enum ChatRole: String, Codable, Equatable, Hashable, Sendable {
    case user
    case assistant
    case system

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self))?.lowercased() ?? "user"
        self = ChatRole(rawValue: raw) ?? .user
    }
}

/// Serializable single turn in a multi-turn Darkroom color refinement session.
public struct ChatTurnDTO: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var role: ChatRole
    public var text: String
    public var resultingRecipe: ColorRecipe?
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        role: ChatRole,
        text: String,
        resultingRecipe: ColorRecipe? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.resultingRecipe = resultingRecipe
        self.timestamp = timestamp
    }
}

// MARK: - UserPresetDTO

/// Portable, Sendable DTO representing a saved user color grading preset (maps 1:1 to SwiftData `UserPreset`).
public struct UserPresetDTO: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var recipe: ColorRecipe
    public var thumbnailData: Data?
    public var isPinnedToViewfinder: Bool
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        recipe: ColorRecipe,
        thumbnailData: Data? = nil,
        isPinnedToViewfinder: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.recipe = recipe
        self.thumbnailData = thumbnailData
        self.isPinnedToViewfinder = isPinnedToViewfinder
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// Deterministic UUID for the built-in pinned "原图" (Original) passthrough preset.
    public static let originalPresetID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!

    /// 6 curated everyday plain-Chinese looks with deterministic UUIDs and strictly monotonic `createdAt`
    /// timestamps (`epoch + 0...5`) so SwiftData sorting always keeps `原图` pinned at slot 0.
    public static var builtInPresets: [UserPresetDTO] {
        let epoch = Date(timeIntervalSince1970: 1_735_084_800)
        let t0 = epoch
        let t1 = epoch.addingTimeInterval(1)
        let t2 = epoch.addingTimeInterval(2)
        let t3 = epoch.addingTimeInterval(3)
        let t4 = epoch.addingTimeInterval(4)
        let t5 = epoch.addingTimeInterval(5)

        return [
            UserPresetDTO(
                id: originalPresetID,
                name: "原图",
                recipe: .identity,
                isPinnedToViewfinder: true,
                createdAt: t0,
                updatedAt: t0
            ),
            UserPresetDTO(
                id: UUID(uuidString: "00000000-0000-4000-8000-000000000002")!,
                name: "清透人像",
                recipe: ColorRecipe(
                    styleName: "清透人像",
                    explanation: "肤色干净通透，光线柔和显气色",
                    global: GlobalAdjustments(
                        exposure: 0.12,
                        contrast: 1.03,
                        highlights: -0.25,
                        shadows: 0.25,
                        blacks: 0.0,
                        whites: 0.04,
                        temperatureDelta: 90,
                        tintDelta: 5,
                        vibrance: 0.08,
                        saturation: -0.04
                    ),
                    splitTone: SplitToneAdjustments(
                        shadowHue: 215,
                        shadowSaturation: 0.05,
                        highlightHue: 36,
                        highlightSaturation: 0.06,
                        balance: 0.10
                    ),
                    film: FilmAdjustments(
                        grainAmount: 0.04,
                        grainSize: 0.95,
                        halationAmount: 0.06,
                        vignetteIntensity: 0.0
                    ),
                    local: LocalAdjustments(
                        subjectExposure: 0.12,
                        subjectWarmth: 80,
                        backgroundExposure: 0.0,
                        backgroundBlurRadius: 0.0,
                        skyExposure: 0.0,
                        skySaturation: 0.0
                    )
                ),
                isPinnedToViewfinder: true,
                createdAt: t1,
                updatedAt: t1
            ),
            UserPresetDTO(
                id: UUID(uuidString: "00000000-0000-4000-8000-000000000003")!,
                name: "美食增香",
                recipe: ColorRecipe(
                    styleName: "美食增香",
                    explanation: "暖润饱满更有食欲，细节清晰有光泽",
                    global: GlobalAdjustments(
                        exposure: 0.06,
                        contrast: 1.10,
                        highlights: -0.20,
                        shadows: 0.18,
                        blacks: -0.02,
                        whites: 0.06,
                        temperatureDelta: 260,
                        tintDelta: 4,
                        vibrance: 0.28,
                        saturation: 0.10
                    ),
                    splitTone: SplitToneAdjustments(
                        shadowHue: 30,
                        shadowSaturation: 0.06,
                        highlightHue: 42,
                        highlightSaturation: 0.10,
                        balance: 0.15
                    ),
                    film: FilmAdjustments(
                        grainAmount: 0.03,
                        grainSize: 1.0,
                        halationAmount: 0.05,
                        vignetteIntensity: 0.12
                    )
                ),
                isPinnedToViewfinder: true,
                createdAt: t2,
                updatedAt: t2
            ),
            UserPresetDTO(
                id: UUID(uuidString: "00000000-0000-4000-8000-000000000004")!,
                name: "温柔日落",
                recipe: ColorRecipe(
                    styleName: "温柔日落",
                    explanation: "落日暖金氛围感，亮部柔和、暗部不发黑",
                    global: GlobalAdjustments(
                        exposure: -0.08,
                        contrast: 1.06,
                        highlights: -0.38,
                        shadows: 0.24,
                        blacks: -0.02,
                        whites: 0.04,
                        temperatureDelta: 420,
                        tintDelta: 8,
                        vibrance: 0.18,
                        saturation: 0.04
                    ),
                    splitTone: SplitToneAdjustments(
                        shadowHue: 230,
                        shadowSaturation: 0.10,
                        highlightHue: 38,
                        highlightSaturation: 0.20,
                        balance: 0.15
                    ),
                    film: FilmAdjustments(
                        grainAmount: 0.10,
                        grainSize: 1.10,
                        halationAmount: 0.22,
                        vignetteIntensity: 0.18
                    )
                ),
                isPinnedToViewfinder: true,
                createdAt: t3,
                updatedAt: t3
            ),
            UserPresetDTO(
                id: UUID(uuidString: "00000000-0000-4000-8000-000000000005")!,
                name: "复古胶片",
                recipe: ColorRecipe(
                    styleName: "复古胶片",
                    explanation: "耐看纪实胶片色调，带细腻颗粒与电影暗角",
                    global: GlobalAdjustments(
                        exposure: -0.05,
                        contrast: 1.10,
                        highlights: -0.35,
                        shadows: 0.20,
                        blacks: -0.04,
                        whites: 0.04,
                        temperatureDelta: -140,
                        tintDelta: 4,
                        vibrance: 0.10,
                        saturation: -0.10
                    ),
                    splitTone: SplitToneAdjustments(
                        shadowHue: 205,
                        shadowSaturation: 0.16,
                        highlightHue: 44,
                        highlightSaturation: 0.10,
                        balance: 0.0
                    ),
                    film: FilmAdjustments(
                        grainAmount: 0.18,
                        grainSize: 1.12,
                        halationAmount: 0.18,
                        vignetteIntensity: 0.24
                    )
                ),
                isPinnedToViewfinder: true,
                createdAt: t4,
                updatedAt: t4
            ),
            UserPresetDTO(
                id: UUID(uuidString: "00000000-0000-4000-8000-000000000006")!,
                name: "高级黑白",
                recipe: ColorRecipe(
                    styleName: "高级黑白",
                    explanation: "干净利落的经典黑白层次，质感克制高级",
                    global: GlobalAdjustments(
                        exposure: 0.0,
                        contrast: 1.22,
                        highlights: -0.25,
                        shadows: 0.10,
                        blacks: -0.08,
                        whites: 0.10,
                        temperatureDelta: 0,
                        tintDelta: 0,
                        vibrance: 0.0,
                        saturation: -1.0
                    ),
                    splitTone: .identity,
                    film: FilmAdjustments(
                        grainAmount: 0.16,
                        grainSize: 1.05,
                        halationAmount: 0.0,
                        vignetteIntensity: 0.26
                    )
                ),
                isPinnedToViewfinder: true,
                createdAt: t5,
                updatedAt: t5
            )
        ]
    }
}

// MARK: - PhotoProjectDTO

/// Portable, Sendable DTO representing a non-destructive photo editing project (maps 1:1 to SwiftData `PhotoProject`).
public struct PhotoProjectDTO: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var phAssetLocalID: String
    public let createdAt: Date
    public var updatedAt: Date
    public var telemetry: CameraTelemetry?
    public var currentRecipe: ColorRecipe
    public var recipeHistory: [ColorRecipe]
    public var chatHistory: [ChatTurnDTO]

    public init(
        id: UUID = UUID(),
        phAssetLocalID: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        telemetry: CameraTelemetry? = nil,
        currentRecipe: ColorRecipe = .identity,
        recipeHistory: [ColorRecipe] = [],
        chatHistory: [ChatTurnDTO] = []
    ) {
        self.id = id
        self.phAssetLocalID = phAssetLocalID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.telemetry = telemetry
        self.currentRecipe = currentRecipe
        self.recipeHistory = recipeHistory
        self.chatHistory = chatHistory
    }
}
