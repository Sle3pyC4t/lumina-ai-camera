import Combine
import Foundation
import LuminaCore
import SwiftData

// MARK: - Shared JSON Codec Helpers

private enum LuminaEntityCodec {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static let decoder = JSONDecoder()

    static func encode<T: Encodable>(_ value: T) -> Data {
        (try? encoder.encode(value)) ?? Data()
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        guard !data.isEmpty else { return nil }
        return try? decoder.decode(type, from: data)
    }
}

// MARK: - PhotoProjectEntity

/// SwiftData persistent entity backing a non-destructive AI Darkroom editing project.
/// Bridges 1:1 with `LuminaCore.PhotoProjectDTO`.
@Model
public final class PhotoProjectEntity {
    @Attribute(.unique) public var id: UUID
    public var phAssetLocalID: String
    public var createdAt: Date
    public var updatedAt: Date
    public var telemetryJSON: Data?
    public var currentRecipeJSON: Data
    public var recipeHistoryJSON: Data
    public var chatHistoryJSON: Data

    public init(
        id: UUID = UUID(),
        phAssetLocalID: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        telemetryJSON: Data? = nil,
        currentRecipeJSON: Data = Data(),
        recipeHistoryJSON: Data = Data(),
        chatHistoryJSON: Data = Data()
    ) {
        self.id = id
        self.phAssetLocalID = phAssetLocalID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.telemetryJSON = telemetryJSON
        self.currentRecipeJSON = currentRecipeJSON.isEmpty
            ? LuminaEntityCodec.encode(ColorRecipe.identity)
            : currentRecipeJSON
        self.recipeHistoryJSON = recipeHistoryJSON.isEmpty
            ? LuminaEntityCodec.encode([ColorRecipe]())
            : recipeHistoryJSON
        self.chatHistoryJSON = chatHistoryJSON.isEmpty
            ? LuminaEntityCodec.encode([ChatTurnDTO]())
            : chatHistoryJSON
    }

    // MARK: - Typed Accessors

    public var telemetry: CameraTelemetry? {
        get {
            telemetryJSON.flatMap { LuminaEntityCodec.decode(CameraTelemetry.self, from: $0) }
        }
        set {
            telemetryJSON = newValue.map { LuminaEntityCodec.encode($0) }
        }
    }

    public var currentRecipe: ColorRecipe {
        get {
            LuminaEntityCodec.decode(ColorRecipe.self, from: currentRecipeJSON)?.clamped() ?? .identity
        }
        set {
            currentRecipeJSON = LuminaEntityCodec.encode(newValue.clamped())
        }
    }

    public var recipeHistory: [ColorRecipe] {
        get {
            LuminaEntityCodec.decode([ColorRecipe].self, from: recipeHistoryJSON) ?? []
        }
        set {
            recipeHistoryJSON = LuminaEntityCodec.encode(newValue.map { $0.clamped() })
        }
    }

    public var chatHistory: [ChatTurnDTO] {
        get {
            LuminaEntityCodec.decode([ChatTurnDTO].self, from: chatHistoryJSON) ?? []
        }
        set {
            chatHistoryJSON = LuminaEntityCodec.encode(newValue)
        }
    }

    // MARK: - DTO Bridging

    public static func fromDTO(_ dto: PhotoProjectDTO) -> PhotoProjectEntity {
        PhotoProjectEntity(
            id: dto.id,
            phAssetLocalID: dto.phAssetLocalID,
            createdAt: dto.createdAt,
            updatedAt: dto.updatedAt,
            telemetryJSON: dto.telemetry.map { LuminaEntityCodec.encode($0) },
            currentRecipeJSON: LuminaEntityCodec.encode(dto.currentRecipe.clamped()),
            recipeHistoryJSON: LuminaEntityCodec.encode(dto.recipeHistory.map { $0.clamped() }),
            chatHistoryJSON: LuminaEntityCodec.encode(dto.chatHistory)
        )
    }

    public func apply(dto: PhotoProjectDTO) {
        phAssetLocalID = dto.phAssetLocalID
        updatedAt = dto.updatedAt
        telemetry = dto.telemetry
        currentRecipe = dto.currentRecipe
        recipeHistory = dto.recipeHistory
        chatHistory = dto.chatHistory
    }

    public func toDTO() -> PhotoProjectDTO {
        PhotoProjectDTO(
            id: id,
            phAssetLocalID: phAssetLocalID,
            createdAt: createdAt,
            updatedAt: updatedAt,
            telemetry: telemetry,
            currentRecipe: currentRecipe,
            recipeHistory: recipeHistory,
            chatHistory: chatHistory
        )
    }
}

// MARK: - UserPresetEntity

/// SwiftData persistent entity backing a saved film look / AI color recipe preset.
/// Bridges 1:1 with `LuminaCore.UserPresetDTO`.
@Model
public final class UserPresetEntity {
    @Attribute(.unique) public var id: UUID
    public var name: String
    public var recipeJSON: Data
    @Attribute(.externalStorage) public var thumbnailData: Data?
    public var isPinnedToViewfinder: Bool
    public var createdAt: Date
    public var updatedAt: Date
    /// Optional V3.0 Look DNA recipe JSON (`FilmDNARecipe`) — lightweight optional column for seamless SwiftData migration.
    public var filmDNAJSON: Data?

    public init(
        id: UUID = UUID(),
        name: String,
        recipeJSON: Data = Data(),
        thumbnailData: Data? = nil,
        isPinnedToViewfinder: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        filmDNAJSON: Data? = nil
    ) {
        self.id = id
        self.name = name
        self.recipeJSON = recipeJSON.isEmpty
            ? LuminaEntityCodec.encode(ColorRecipe.identity)
            : recipeJSON
        self.thumbnailData = thumbnailData
        self.isPinnedToViewfinder = isPinnedToViewfinder
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.filmDNAJSON = filmDNAJSON
    }

    // MARK: - Typed Accessors

    public var recipe: ColorRecipe {
        get {
            LuminaEntityCodec.decode(ColorRecipe.self, from: recipeJSON)?.clamped() ?? .identity
        }
        set {
            recipeJSON = LuminaEntityCodec.encode(newValue.clamped())
        }
    }

    public var filmDNA: FilmDNARecipe? {
        get {
            filmDNAJSON.flatMap { LuminaEntityCodec.decode(FilmDNARecipe.self, from: $0)?.clamped() }
        }
        set {
            filmDNAJSON = newValue.map { LuminaEntityCodec.encode($0.clamped()) }
        }
    }

    // MARK: - DTO Bridging

    public static func fromDTO(_ dto: UserPresetDTO) -> UserPresetEntity {
        UserPresetEntity(
            id: dto.id,
            name: dto.name,
            recipeJSON: LuminaEntityCodec.encode(dto.recipe.clamped()),
            thumbnailData: dto.thumbnailData,
            isPinnedToViewfinder: dto.isPinnedToViewfinder,
            createdAt: dto.createdAt,
            updatedAt: dto.updatedAt,
            filmDNAJSON: dto.filmDNA.map { LuminaEntityCodec.encode($0.clamped()) }
        )
    }

    public func apply(dto: UserPresetDTO) {
        name = dto.name
        recipe = dto.recipe
        thumbnailData = dto.thumbnailData
        isPinnedToViewfinder = dto.isPinnedToViewfinder
        updatedAt = dto.updatedAt
        filmDNA = dto.filmDNA
    }

    public func toDTO() -> UserPresetDTO {
        UserPresetDTO(
            id: id,
            name: name,
            recipe: recipe,
            thumbnailData: thumbnailData,
            isPinnedToViewfinder: isPinnedToViewfinder,
            createdAt: createdAt,
            updatedAt: updatedAt,
            filmDNA: filmDNA
        )
    }
}

// MARK: - LuminaModelContainer

/// Factory and asynchronous initializer for the Lumina SwiftData stack.
///
/// Supports off-main-thread initialization (`makeContainerAsync`) so app cold start opens directly
/// into the live viewfinder in `< 0.5s` without waiting on SQLite store setup.
public enum LuminaModelContainer {

    public static var schema: Schema {
        Schema([
            PhotoProjectEntity.self,
            UserPresetEntity.self
        ])
    }

    /// Creates a `ModelContainer` synchronously (use `makeContainerAsync` on app launch for non-blocking cold start).
    /// Explicitly disables App Group and CloudKit containers so free Apple ID / Sideloadly builds never probe
    /// paid entitlements.
    public static func makeContainer(inMemory: Bool = false) throws -> ModelContainer {
        let configuration = ModelConfiguration(
            "LuminaCameraStore",
            schema: schema,
            isStoredInMemoryOnly: inMemory,
            allowsSave: true,
            groupContainer: .none,
            cloudKitDatabase: .none
        )
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    /// Creates a resilient `ModelContainer` with automatic in-memory fallback if persistent storage fails.
    public static func makeResilientContainer(inMemory: Bool = false) -> ModelContainer {
        if let container = try? makeContainer(inMemory: inMemory) {
            return container
        }
        if let fallback = try? makeContainer(inMemory: true) {
            return fallback
        }
        fatalError("Failed to initialize Lumina SwiftData ModelContainer.")
    }

    /// Initializes the SwiftData `ModelContainer`, seeds starter built-in presets, and pre-compiles
    /// all persisted Look DNA 3D LUTs off the main thread so frame 0 renders custom film rolls immediately.
    public static func makeContainerAsync(inMemory: Bool = false) async -> ModelContainer {
        await Task.detached(priority: .utility) {
            let container = makeResilientContainer(inMemory: inMemory)
            seedBuiltInPresetsIfNeeded(in: container, inMemory: inMemory)
            rehydratePersistedFilmDNALUTs(in: container)
            return container
        }.value
    }

    /// Compiles and registers every persisted `FilmDNARecipe` 3D LUT in `FilmLUTEngine` off the main thread.
    public static func rehydratePersistedFilmDNALUTs(in container: ModelContainer) {
        let context = ModelContext(container)
        let entities: [UserPresetEntity] = (try? context.fetch(FetchDescriptor<UserPresetEntity>())) ?? []
        for entity in entities {
            guard let dna = entity.filmDNA else { continue }
            if !FilmLUTEngine.isLUTRegistered(id: dna.lutID) {
                _ = FilmLUTEngine.compileAndRegisterFilmDNA(dna)
            }
        }
    }

    private static let builtInSchemaVersionKey = "lumina.presets.builtinSchemaVersion"
    private static let currentBuiltInSchemaVersion = 3
    private static let legacyBuiltInNames: Set<String> = [
        // Legacy V1 names
        "富士 Classic Chrome",
        "日落暖金胶片",
        "雨夜青橙电影",
        // Legacy V2 (pre-3D-LUT) names
        "清透人像",
        "美食增香",
        "温柔日落",
        "复古胶片",
        "高级黑白"
    ]

    /// Seeds `UserPresetDTO.builtInPresets` on first launch and seamlessly migrates legacy V1/V2
    /// built-in presets to V2.2's 6 Pro 3D LUT film presets (`原图`, `富士经典`, `柯达暖调`,
    /// `理光街头`, `港风青橙`, `徕卡黑白`) while strictly preserving all user-created custom presets.
    public static func seedBuiltInPresetsIfNeeded(
        in container: ModelContainer,
        inMemory: Bool = false
    ) {
        let context = ModelContext(container)
        let existing: [UserPresetEntity] = (try? context.fetch(FetchDescriptor<UserPresetEntity>())) ?? []
        var existingByID: [UUID: UserPresetEntity] = [:]
        existingByID.reserveCapacity(existing.count)
        for entity in existing {
            existingByID[entity.id] = entity
        }

        let defaults = UserDefaults.standard
        let storedVersion = defaults.integer(forKey: builtInSchemaVersionKey)
        let builtInIDs = Set(UserPresetDTO.builtInPresets.map(\.id))
        let hasLegacyBuiltIn = existing.contains {
            builtInIDs.contains($0.id) && legacyBuiltInNames.contains($0.name)
        }
        let needsFullReconcile = existing.isEmpty || storedVersion < currentBuiltInSchemaVersion || hasLegacyBuiltIn

        var didMutate = false

        if needsFullReconcile {
            for builtIn in UserPresetDTO.builtInPresets {
                if let entity = existingByID[builtIn.id] {
                    entity.name = builtIn.name
                    entity.recipe = builtIn.recipe
                    // Clear stale V1/V2 cached thumbnails so PresetLibraryView renders fresh 3D LUT previews (#112 P2-1).
                    entity.thumbnailData = nil
                    entity.isPinnedToViewfinder = builtIn.isPinnedToViewfinder
                    entity.createdAt = builtIn.createdAt
                    entity.updatedAt = builtIn.updatedAt
                    didMutate = true
                } else {
                    context.insert(UserPresetEntity.fromDTO(builtIn))
                    didMutate = true
                }
            }
        } else if existingByID[UserPresetDTO.originalPresetID] == nil,
                  let originalPreset = UserPresetDTO.builtInPresets.first(where: { $0.id == UserPresetDTO.originalPresetID }) {
            // Always guarantee the pinned "原图" passthrough preset exists.
            context.insert(UserPresetEntity.fromDTO(originalPreset))
            didMutate = true
        }

        if didMutate {
            do {
                try context.save()
                // Only advance schema version AFTER persistent SQLite save succeeds (#112 P2-1).
                if needsFullReconcile && !inMemory {
                    defaults.set(currentBuiltInSchemaVersion, forKey: builtInSchemaVersionKey)
                }
            } catch {
                // Leave schema version untouched so migration retries cleanly on next launch.
            }
        } else if needsFullReconcile && !inMemory {
            defaults.set(currentBuiltInSchemaVersion, forKey: builtInSchemaVersionKey)
        }
    }
}

// MARK: - LuminaPersistenceStore

/// `@MainActor` observable repository bridging SwiftData entities to Sendable `LuminaCore` DTOs
/// for clean SwiftUI consumption across Viewfinder, Darkroom, and Preset Library screens.
@MainActor
public final class LuminaPersistenceStore: ObservableObject {

    @Published public private(set) var presets: [UserPresetDTO] = UserPresetDTO.builtInPresets
    @Published public private(set) var pinnedPresets: [UserPresetDTO] = UserPresetDTO.builtInPresets
    @Published public private(set) var projects: [PhotoProjectDTO] = []
    @Published public private(set) var isReady: Bool = false

    public private(set) var container: ModelContainer?

    // Queued mutations submitted during cold start before SQLite finishes booting (P2-8 fix).
    private var pendingEarlyPresetUpserts: [UUID: UserPresetDTO] = [:]
    private var pendingEarlyPresetDeletes: Set<UUID> = []
    private var pendingEarlyProjectUpserts: [UUID: PhotoProjectDTO] = [:]
    private var pendingEarlyProjectDeletes: Set<UUID> = []

    public init(container: ModelContainer? = nil) {
        self.container = container
        if container != nil {
            self.isReady = true
            reloadAll()
        }
    }

    /// Asynchronously attaches the persistent SwiftData container without blocking cold-start camera preview,
    /// and flushes any early in-memory saves made before storage finished initializing.
    public func initializeAsync(inMemory: Bool = false) async {
        guard container == nil else {
            reloadAll()
            return
        }
        let created = await LuminaModelContainer.makeContainerAsync(inMemory: inMemory)
        container = created
        isReady = true
        flushPendingEarlyMutations(into: created)
        reloadAll()
    }

    /// Reloads all presets and photo projects from SwiftData into published DTO snapshots
    /// using deterministic sort descriptors (P1-1 fix: `createdAt` + `id` tie-breaker).
    public func reloadAll() {
        guard let container = container else { return }
        let context = container.mainContext

        let presetDescriptor = FetchDescriptor<UserPresetEntity>(
            sortBy: [
                SortDescriptor(\UserPresetEntity.createdAt, order: .forward),
                SortDescriptor(\UserPresetEntity.id, order: .forward)
            ]
        )
        if let entities = try? context.fetch(presetDescriptor) {
            let dtos = entities.map { $0.toDTO() }
            presets = dtos.isEmpty ? UserPresetDTO.builtInPresets : dtos
            let pinned = presets.filter(\.isPinnedToViewfinder)
            pinnedPresets = pinned.isEmpty ? [UserPresetDTO.builtInPresets[0]] : pinned
            rehydrateFilmDNALUTs()
        }

        let projectDescriptor = FetchDescriptor<PhotoProjectEntity>(
            sortBy: [
                SortDescriptor(\PhotoProjectEntity.updatedAt, order: .reverse),
                SortDescriptor(\PhotoProjectEntity.id, order: .forward)
            ]
        )
        if let projectEntities = try? context.fetch(projectDescriptor) {
            projects = projectEntities.map { $0.toDTO() }
        }
    }

    // MARK: - Film DNA Rehydration & 1-Tap Save

    /// Compiles and registers any persisted Look DNA 3D LUTs not yet active in `FilmLUTEngine`
    /// asynchronously off `@MainActor` (`< 9ms` each) so custom film rolls render at 60fps from cold start.
    public func rehydrateFilmDNALUTs() {
        let pendingDNA: [FilmDNARecipe] = presets.compactMap { preset in
            guard let dna = preset.filmDNA else { return nil }
            return FilmLUTEngine.isLUTRegistered(id: dna.lutID) ? nil : dna
        }
        guard !pendingDNA.isEmpty else { return }
        Task.detached(priority: .userInitiated) {
            for dna in pendingDNA {
                if !FilmLUTEngine.isLUTRegistered(id: dna.lutID) {
                    _ = FilmLUTEngine.compileAndRegisterFilmDNA(dna)
                }
            }
        }
    }

    /// Compiles and registers a `FilmDNARecipe` into `FilmLUTEngine`, persists it as a `UserPresetDTO`
    /// in SwiftData with collision-free `lutID` protection, and returns the saved DTO ready for 60fps viewfinder use.
    @discardableResult
    public func saveFilmDNAPreset(
        _ dna: FilmDNARecipe,
        thumbnailData: Data? = nil,
        pinnedToViewfinder: Bool = true
    ) -> UserPresetDTO {
        var sanitized = dna.clamped()
        let parsedID = UUID(uuidString: sanitized.id)
        let collidesWithOtherPreset = presets.contains { existing in
            let existingLUT = existing.filmDNA?.lutID ?? existing.recipe.film.lutID
            return existingLUT == sanitized.lutID && existing.id != parsedID
        }
        let presetID: UUID
        if let parsedID = parsedID, !collidesWithOtherPreset {
            presetID = parsedID
        } else {
            let freshID = UUID()
            presetID = freshID
            sanitized.id = freshID.uuidString
            sanitized.lutID = "dna_\(freshID.uuidString)"
        }
        // Unconditionally compile & register so the saved stock's 33^3 LUT is guaranteed fresh in cache (#220).
        _ = FilmLUTEngine.compileAndRegisterFilmDNA(sanitized)

        let now = Date()
        let dto = UserPresetDTO(
            id: presetID,
            name: sanitized.name,
            recipe: sanitized.toColorRecipe(),
            thumbnailData: thumbnailData,
            isPinnedToViewfinder: pinnedToViewfinder,
            createdAt: now,
            updatedAt: now,
            filmDNA: sanitized
        )
        savePreset(dto)
        return dto
    }

    // MARK: - Preset CRUD

    /// Inserts or updates a `UserPresetDTO` in SwiftData (or queues if store is still booting).
    public func savePreset(_ dto: UserPresetDTO) {
        guard let container = container else {
            pendingEarlyPresetDeletes.remove(dto.id)
            pendingEarlyPresetUpserts[dto.id] = dto
            upsertInMemoryPreset(dto)
            return
        }
        upsertPreset(dto, in: container.mainContext)
        try? container.mainContext.save()
        reloadAll()
    }

    /// Toggles `isPinnedToViewfinder` for a saved preset.
    public func togglePinPreset(id: UUID) {
        guard var preset = presets.first(where: { $0.id == id }) else { return }
        preset.isPinnedToViewfinder.toggle()
        preset.updatedAt = Date()
        savePreset(preset)
    }

    /// Deletes a saved preset by ID (protects the built-in `"原图"` identity preset from accidental deletion).
    public func deletePreset(id: UUID) {
        guard id != UserPresetDTO.originalPresetID else { return }
        guard let container = container else {
            pendingEarlyPresetUpserts.removeValue(forKey: id)
            pendingEarlyPresetDeletes.insert(id)
            presets.removeAll { $0.id == id }
            let pinned = presets.filter(\.isPinnedToViewfinder)
            pinnedPresets = pinned.isEmpty ? [UserPresetDTO.builtInPresets[0]] : pinned
            return
        }
        deletePreset(id: id, in: container.mainContext)
        try? container.mainContext.save()
        reloadAll()
    }

    // MARK: - PhotoProject CRUD

    /// Inserts or updates a `PhotoProjectDTO` in SwiftData (or queues if store is still booting).
    public func saveProject(_ dto: PhotoProjectDTO) {
        guard let container = container else {
            pendingEarlyProjectDeletes.remove(dto.id)
            pendingEarlyProjectUpserts[dto.id] = dto
            if let idx = projects.firstIndex(where: { $0.id == dto.id }) {
                projects[idx] = dto
            } else {
                projects.insert(dto, at: 0)
            }
            return
        }
        upsertProject(dto, in: container.mainContext)
        try? container.mainContext.save()
        reloadAll()
    }

    /// Looks up an existing Darkroom project by its PhotoKit `PHAsset.localIdentifier`.
    public func fetchProject(phAssetLocalID: String) -> PhotoProjectDTO? {
        if let cached = projects.first(where: { $0.phAssetLocalID == phAssetLocalID }) {
            return cached
        }
        guard let container = container else { return nil }
        let context = container.mainContext
        let descriptor = FetchDescriptor<PhotoProjectEntity>(
            predicate: #Predicate<PhotoProjectEntity> { $0.phAssetLocalID == phAssetLocalID }
        )
        return (try? context.fetch(descriptor).first)?.toDTO()
    }

    /// Deletes a `PhotoProjectEntity` by ID.
    public func deleteProject(id: UUID) {
        guard let container = container else {
            pendingEarlyProjectUpserts.removeValue(forKey: id)
            pendingEarlyProjectDeletes.insert(id)
            projects.removeAll { $0.id == id }
            return
        }
        deleteProject(id: id, in: container.mainContext)
        try? container.mainContext.save()
        reloadAll()
    }

    // MARK: - Internal Persistence Helpers

    private func flushPendingEarlyMutations(into container: ModelContainer) {
        guard !pendingEarlyPresetUpserts.isEmpty
            || !pendingEarlyPresetDeletes.isEmpty
            || !pendingEarlyProjectUpserts.isEmpty
            || !pendingEarlyProjectDeletes.isEmpty else {
            return
        }

        let context = container.mainContext
        for id in pendingEarlyPresetDeletes {
            deletePreset(id: id, in: context)
        }
        for dto in pendingEarlyPresetUpserts.values {
            upsertPreset(dto, in: context)
        }
        for id in pendingEarlyProjectDeletes {
            deleteProject(id: id, in: context)
        }
        for dto in pendingEarlyProjectUpserts.values {
            upsertProject(dto, in: context)
        }
        try? context.save()

        pendingEarlyPresetUpserts.removeAll()
        pendingEarlyPresetDeletes.removeAll()
        pendingEarlyProjectUpserts.removeAll()
        pendingEarlyProjectDeletes.removeAll()
    }

    private func upsertPreset(_ dto: UserPresetDTO, in context: ModelContext) {
        let targetID = dto.id
        let descriptor = FetchDescriptor<UserPresetEntity>(
            predicate: #Predicate<UserPresetEntity> { $0.id == targetID }
        )
        if let existing = try? context.fetch(descriptor).first {
            existing.apply(dto: dto)
        } else {
            context.insert(UserPresetEntity.fromDTO(dto))
        }
    }

    private func deletePreset(id: UUID, in context: ModelContext) {
        let targetID = id
        let descriptor = FetchDescriptor<UserPresetEntity>(
            predicate: #Predicate<UserPresetEntity> { $0.id == targetID }
        )
        if let existing = try? context.fetch(descriptor).first {
            context.delete(existing)
        }
    }

    private func upsertProject(_ dto: PhotoProjectDTO, in context: ModelContext) {
        let targetID = dto.id
        let descriptor = FetchDescriptor<PhotoProjectEntity>(
            predicate: #Predicate<PhotoProjectEntity> { $0.id == targetID }
        )
        if let existing = try? context.fetch(descriptor).first {
            existing.apply(dto: dto)
        } else {
            context.insert(PhotoProjectEntity.fromDTO(dto))
        }
    }

    private func deleteProject(id: UUID, in context: ModelContext) {
        let targetID = id
        let descriptor = FetchDescriptor<PhotoProjectEntity>(
            predicate: #Predicate<PhotoProjectEntity> { $0.id == targetID }
        )
        if let existing = try? context.fetch(descriptor).first {
            context.delete(existing)
        }
    }

    private func upsertInMemoryPreset(_ dto: UserPresetDTO) {
        if let idx = presets.firstIndex(where: { $0.id == dto.id }) {
            presets[idx] = dto
        } else {
            presets.append(dto)
        }
        let pinned = presets.filter(\.isPinnedToViewfinder)
        pinnedPresets = pinned.isEmpty ? [UserPresetDTO.builtInPresets[0]] : pinned
    }
}
