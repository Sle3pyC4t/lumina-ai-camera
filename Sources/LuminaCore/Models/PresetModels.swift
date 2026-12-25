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
    /// Optional Look DNA recipe backing custom synthesized 33³ Display P3 3D LUT film rolls (`偷光偷色`).
    public var filmDNA: FilmDNARecipe?

    public init(
        id: UUID = UUID(),
        name: String,
        recipe: ColorRecipe,
        thumbnailData: Data? = nil,
        isPinnedToViewfinder: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        filmDNA: FilmDNARecipe? = nil
    ) {
        self.id = id
        self.name = name
        self.recipe = recipe
        self.thumbnailData = thumbnailData
        self.isPinnedToViewfinder = isPinnedToViewfinder
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.filmDNA = filmDNA
    }

    /// Deterministic UUID for the built-in pinned "原图" (Original) passthrough preset.
    public static let originalPresetID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!

    /// 6 pro-calibrated 3D LUT Film Presets with deterministic UUIDs (`...0001..0006`) and strictly
    /// monotonic `createdAt` timestamps (`epoch + 0...5`) keeping `原图` pinned at slot 0.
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
                name: "富士经典",
                recipe: ColorRecipe(
                    styleName: "富士经典",
                    explanation: "经典纪实胶片质感，绿调克制、红调深邃、层次干净",
                    global: GlobalAdjustments(
                        exposure: 0.0,
                        contrast: 1.0,
                        highlights: -0.04,
                        shadows: 0.04,
                        blacks: 0.0,
                        whites: 0.0,
                        temperatureDelta: 0.0,
                        tintDelta: 0.0,
                        vibrance: 0.0,
                        saturation: 0.0
                    ),
                    splitTone: .identity,
                    film: FilmAdjustments(
                        grainAmount: 0.09,
                        grainSize: 1.0,
                        halationAmount: 0.0,
                        vignetteIntensity: 0.08,
                        lutID: "fuji_classic_chrome",
                        lutIntensity: 0.92
                    )
                ),
                isPinnedToViewfinder: true,
                createdAt: t1,
                updatedAt: t1
            ),
            UserPresetDTO(
                id: UUID(uuidString: "00000000-0000-4000-8000-000000000003")!,
                name: "柯达暖调",
                recipe: ColorRecipe(
                    styleName: "柯达暖调",
                    explanation: "柔和奶油暖调人像与日光感，肤色通透带复古柔光",
                    global: GlobalAdjustments(
                        exposure: 0.04,
                        contrast: 1.0,
                        highlights: -0.05,
                        shadows: 0.06,
                        blacks: 0.0,
                        whites: 0.0,
                        temperatureDelta: 60.0,
                        tintDelta: 2.0,
                        vibrance: 0.0,
                        saturation: 0.0
                    ),
                    splitTone: .identity,
                    film: FilmAdjustments(
                        grainAmount: 0.10,
                        grainSize: 1.0,
                        halationAmount: 0.10,
                        vignetteIntensity: 0.08,
                        lutID: "kodak_portra_400",
                        lutIntensity: 0.90
                    )
                ),
                isPinnedToViewfinder: true,
                createdAt: t2,
                updatedAt: t2
            ),
            UserPresetDTO(
                id: UUID(uuidString: "00000000-0000-4000-8000-000000000004")!,
                name: "理光街头",
                recipe: ColorRecipe(
                    styleName: "理光街头",
                    explanation: "浓郁高反差正片风格，街头与美食色彩饱满利落",
                    global: GlobalAdjustments(
                        exposure: 0.0,
                        contrast: 1.0,
                        highlights: -0.04,
                        shadows: 0.0,
                        blacks: 0.0,
                        whites: 0.0,
                        temperatureDelta: 0.0,
                        tintDelta: 0.0,
                        vibrance: 0.0,
                        saturation: 0.0
                    ),
                    splitTone: .identity,
                    film: FilmAdjustments(
                        grainAmount: 0.08,
                        grainSize: 1.0,
                        halationAmount: 0.0,
                        vignetteIntensity: 0.12,
                        lutID: "ricoh_positive",
                        lutIntensity: 0.92
                    )
                ),
                isPinnedToViewfinder: true,
                createdAt: t3,
                updatedAt: t3
            ),
            UserPresetDTO(
                id: UUID(uuidString: "00000000-0000-4000-8000-000000000005")!,
                name: "港风青橙",
                recipe: ColorRecipe(
                    styleName: "港风青橙",
                    explanation: "经典霓虹电影青橙色调，夜色与灯光自带红晕氛围",
                    global: GlobalAdjustments(
                        exposure: -0.04,
                        contrast: 1.0,
                        highlights: -0.06,
                        shadows: 0.05,
                        blacks: 0.0,
                        whites: 0.0,
                        temperatureDelta: 0.0,
                        tintDelta: 0.0,
                        vibrance: 0.0,
                        saturation: 0.0
                    ),
                    splitTone: .identity,
                    film: FilmAdjustments(
                        grainAmount: 0.15,
                        grainSize: 1.1,
                        halationAmount: 0.24,
                        vignetteIntensity: 0.14,
                        lutID: "cinestill_800t",
                        lutIntensity: 0.95
                    )
                ),
                isPinnedToViewfinder: true,
                createdAt: t4,
                updatedAt: t4
            ),
            UserPresetDTO(
                id: UUID(uuidString: "00000000-0000-4000-8000-000000000006")!,
                name: "徕卡黑白",
                recipe: ColorRecipe(
                    styleName: "徕卡黑白",
                    explanation: "红橙滤镜银盐黑白质感，暗部深沉、亮部通透有层次",
                    global: GlobalAdjustments(
                        exposure: 0.0,
                        contrast: 1.0,
                        highlights: -0.03,
                        shadows: 0.0,
                        blacks: 0.0,
                        whites: 0.0,
                        temperatureDelta: 0.0,
                        tintDelta: 0.0,
                        vibrance: 0.0,
                        saturation: 0.0
                    ),
                    splitTone: .identity,
                    film: FilmAdjustments(
                        grainAmount: 0.16,
                        grainSize: 1.05,
                        halationAmount: 0.0,
                        vignetteIntensity: 0.14,
                        lutID: "leica_monochrom",
                        lutIntensity: 1.0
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
