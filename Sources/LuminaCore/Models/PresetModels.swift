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

    /// Curated starter presets for offline viewfinder live preview and unit testing.
    public static var builtInPresets: [UserPresetDTO] {
        let epoch = Date(timeIntervalSince1970: 1_735_084_800)
        return [
            UserPresetDTO(
                id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!,
                name: "原图",
                recipe: .identity,
                isPinnedToViewfinder: true,
                createdAt: epoch,
                updatedAt: epoch
            ),
            UserPresetDTO(
                id: UUID(uuidString: "00000000-0000-4000-8000-000000000002")!,
                name: "富士 Classic Chrome",
                recipe: ColorRecipe(
                    styleName: "富士 Classic Chrome",
                    explanation: "克制饱和度、压低高光、阴影带微妙冷蓝调的纪实胶片感",
                    global: GlobalAdjustments(
                        exposure: -0.05,
                        contrast: 1.08,
                        highlights: -0.35,
                        shadows: 0.20,
                        blacks: -0.04,
                        whites: 0.04,
                        temperatureDelta: -180,
                        tintDelta: 4,
                        vibrance: 0.10,
                        saturation: -0.12
                    ),
                    splitTone: SplitToneAdjustments(
                        shadowHue: 210,
                        shadowSaturation: 0.14,
                        highlightHue: 42,
                        highlightSaturation: 0.08,
                        balance: 0.0
                    ),
                    film: FilmAdjustments(
                        grainAmount: 0.14,
                        grainSize: 1.05,
                        halationAmount: 0.12,
                        vignetteIntensity: 0.22
                    )
                ),
                isPinnedToViewfinder: true,
                createdAt: epoch,
                updatedAt: epoch
            ),
            UserPresetDTO(
                id: UUID(uuidString: "00000000-0000-4000-8000-000000000003")!,
                name: "日落暖金胶片",
                recipe: ColorRecipe(
                    styleName: "日落暖金胶片",
                    explanation: "保留落日金色高光与黑柔光晕，暗部柔和不死黑",
                    global: GlobalAdjustments(
                        exposure: -0.10,
                        contrast: 1.06,
                        highlights: -0.40,
                        shadows: 0.25,
                        blacks: -0.02,
                        whites: 0.05,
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
                        grainAmount: 0.16,
                        grainSize: 1.15,
                        halationAmount: 0.28,
                        vignetteIntensity: 0.25
                    )
                ),
                isPinnedToViewfinder: true,
                createdAt: epoch,
                updatedAt: epoch
            ),
            UserPresetDTO(
                id: UUID(uuidString: "00000000-0000-4000-8000-000000000004")!,
                name: "雨夜青橙电影",
                recipe: ColorRecipe(
                    styleName: "雨夜青橙电影",
                    explanation: "高光霓虹保留色彩与红色光晕，暗部青蓝电影色调",
                    global: GlobalAdjustments(
                        exposure: -0.15,
                        contrast: 1.14,
                        highlights: -0.50,
                        shadows: 0.30,
                        blacks: -0.06,
                        whites: 0.06,
                        temperatureDelta: -320,
                        tintDelta: 10,
                        vibrance: 0.22,
                        saturation: -0.04
                    ),
                    splitTone: SplitToneAdjustments(
                        shadowHue: 196,
                        shadowSaturation: 0.24,
                        highlightHue: 34,
                        highlightSaturation: 0.18,
                        balance: -0.10
                    ),
                    film: FilmAdjustments(
                        grainAmount: 0.20,
                        grainSize: 1.2,
                        halationAmount: 0.32,
                        vignetteIntensity: 0.32
                    )
                ),
                isPinnedToViewfinder: true,
                createdAt: epoch,
                updatedAt: epoch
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
