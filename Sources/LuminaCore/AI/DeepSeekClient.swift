@preconcurrency import Foundation

// MARK: - Protocol

/// Production client contract for DeepSeek V4.1 Flash (`deepseek-flash`) vision & darkroom operations.
public protocol DeepSeekClientProtocol: Sendable {
    func analyzeViewfinder(
        imageData: Data,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        userIntent: String?,
        sessionContext: DirectorSessionSnapshot?
    ) async throws -> DirectorDecision

    func generateColorRecipe(
        imageData: Data,
        telemetry: CameraTelemetry?,
        userIntent: String?,
        enableThinking: Bool
    ) async throws -> ColorRecipe

    func refineColorRecipe(
        currentRecipe: ColorRecipe,
        conversationHistory: [ChatTurnDTO],
        userIntent: String,
        enableThinking: Bool
    ) async throws -> ColorRecipe

    func selectBestBurstShot(
        images: [Data],
        userIntent: String?
    ) async throws -> BurstSelectionResult

    func testConnection() async throws -> Bool
}

public extension DeepSeekClientProtocol {
    func analyzeViewfinder(
        imageData: Data,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        userIntent: String? = nil
    ) async throws -> DirectorDecision {
        try await analyzeViewfinder(
            imageData: imageData,
            telemetry: telemetry,
            capabilities: capabilities,
            userIntent: userIntent,
            sessionContext: nil
        )
    }

    func generateColorRecipe(
        imageData: Data,
        telemetry: CameraTelemetry? = nil,
        userIntent: String? = nil,
        enableThinking: Bool = true
    ) async throws -> ColorRecipe {
        try await generateColorRecipe(
            imageData: imageData,
            telemetry: telemetry,
            userIntent: userIntent,
            enableThinking: enableThinking
        )
    }

    func refineColorRecipe(
        currentRecipe: ColorRecipe,
        conversationHistory: [ChatTurnDTO] = [],
        userIntent: String,
        enableThinking: Bool = true
    ) async throws -> ColorRecipe {
        try await refineColorRecipe(
            currentRecipe: currentRecipe,
            conversationHistory: conversationHistory,
            userIntent: userIntent,
            enableThinking: enableThinking
        )
    }

    func selectBestBurstShot(images: [Data]) async throws -> BurstSelectionResult {
        try await selectBestBurstShot(images: images, userIntent: nil)
    }
}

// MARK: - Actor-Based DeepSeek Client

/// Direct client to DeepSeek V4.1 Flash (`/chat/completions`) with per-mode thinking control,
/// aspect-preserving image downscaling, resilient JSON recovery, and injectable `URLSession`.
public actor DeepSeekClient: DeepSeekClientProtocol {
    private let session: URLSession
    private var configuration: DeepSeekConfiguration
    private var staticAPIKey: String?
    private let apiKeyProvider: (@Sendable () async -> String?)?

    /// Token usage from the most recent completed response (for diagnostics/telemetry).
    public private(set) var lastUsage: DeepSeekChatResponse.Usage?
    /// Optional reasoning chain returned by the model when `thinking` was enabled.
    public private(set) var lastReasoningContent: String?

    public init(
        apiKey: String?,
        configuration: DeepSeekConfiguration = DeepSeekConfiguration(),
        session: URLSession = .shared
    ) {
        self.staticAPIKey = apiKey
        self.apiKeyProvider = nil
        self.configuration = configuration
        self.session = session
    }

    public init(
        secretStore: any SecretStoreProtocol,
        configuration: DeepSeekConfiguration = DeepSeekConfiguration(),
        session: URLSession = .shared
    ) {
        self.staticAPIKey = nil
        self.apiKeyProvider = {
            try? secretStore.readDeepSeekAPIKey()
        }
        self.configuration = configuration
        self.session = session
    }

    public init(
        apiKeyProvider: @escaping @Sendable () async -> String?,
        configuration: DeepSeekConfiguration = DeepSeekConfiguration(),
        session: URLSession = .shared
    ) {
        self.staticAPIKey = nil
        self.apiKeyProvider = apiKeyProvider
        self.configuration = configuration
        self.session = session
    }

    public func currentConfiguration() -> DeepSeekConfiguration {
        configuration
    }

    public func updateConfiguration(_ newConfiguration: DeepSeekConfiguration) {
        self.configuration = newConfiguration
    }

    public func updateAPIKey(_ newAPIKey: String?) {
        self.staticAPIKey = newAPIKey
    }

    // MARK: - Protocol A: Viewfinder Director

    public func analyzeViewfinder(
        imageData: Data,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        userIntent: String? = nil,
        sessionContext: DirectorSessionSnapshot? = nil
    ) async throws -> DirectorDecision {
        try checkCancellation()

        let encoded = try encodeImage(imageData, preset: .viewfinder)
        let messages = PromptBuilder.buildDirectorMessages(
            encodedImage: encoded,
            telemetry: telemetry,
            capabilities: capabilities,
            userIntent: userIntent,
            sessionContext: sessionContext
        )

        // CRITICAL: DeepSeek V4.1 Flash has thinking enabled by default;
        // real-time viewfinder MUST explicitly disable thinking for sub-second latency.
        let requestPayload = DeepSeekChatRequest(
            model: configuration.model,
            messages: messages,
            thinking: .disabled,
            temperature: 0.1,
            maxTokens: 450,
            responseFormat: .jsonObject
        )

        let rawContent = try await executeChatCompletion(
            requestPayload,
            timeout: configuration.directorTimeout
        )
        let decoded: DirectorDecision = try decodeSanitizedJSON(DirectorDecision.self, from: rawContent)
        return normalizeDirectorDecision(decoded)
    }

    // MARK: - Protocol B (Initial): Darkroom Color Grading

    public func generateColorRecipe(
        imageData: Data,
        telemetry: CameraTelemetry? = nil,
        userIntent: String? = nil,
        enableThinking: Bool = true
    ) async throws -> ColorRecipe {
        try checkCancellation()

        let encoded = try encodeImage(imageData, preset: .darkroom)
        let messages = PromptBuilder.buildDarkroomInitialMessages(
            encodedImage: encoded,
            telemetry: telemetry,
            userIntent: userIntent
        )

        let thinking: DeepSeekThinkingConfig = enableThinking
            ? .enabled(effort: configuration.darkroomReasoningEffort)
            : .disabled
        let temperature: Double? = enableThinking ? nil : 0.2

        let requestPayload = DeepSeekChatRequest(
            model: configuration.model,
            messages: messages,
            thinking: thinking,
            temperature: temperature,
            maxTokens: 1200,
            responseFormat: .jsonObject
        )

        let rawContent = try await executeChatCompletion(
            requestPayload,
            timeout: configuration.darkroomTimeout
        )
        let decoded: ColorRecipe = try decodeSanitizedJSON(ColorRecipe.self, from: rawContent)
        return decoded.clamped()
    }

    // MARK: - Protocol B (Multi-turn): Darkroom Refinement (No Image Re-upload)

    public func refineColorRecipe(
        currentRecipe: ColorRecipe,
        conversationHistory: [ChatTurnDTO] = [],
        userIntent: String,
        enableThinking: Bool = true
    ) async throws -> ColorRecipe {
        try checkCancellation()

        let trimmedIntent = userIntent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedIntent.isEmpty else {
            throw DeepSeekError.invalidRequest("Refinement instruction must not be empty.")
        }

        let messages = PromptBuilder.buildDarkroomRefinementMessages(
            currentRecipe: currentRecipe.clamped(),
            conversationHistory: conversationHistory,
            userIntent: trimmedIntent
        )

        let thinking: DeepSeekThinkingConfig = enableThinking
            ? .enabled(effort: configuration.darkroomReasoningEffort)
            : .disabled
        let temperature: Double? = enableThinking ? nil : 0.2

        let requestPayload = DeepSeekChatRequest(
            model: configuration.model,
            messages: messages,
            thinking: thinking,
            temperature: temperature,
            maxTokens: 1200,
            responseFormat: .jsonObject
        )

        let rawContent = try await executeChatCompletion(
            requestPayload,
            timeout: configuration.darkroomTimeout
        )
        let decoded: ColorRecipe = try decodeSanitizedJSON(ColorRecipe.self, from: rawContent)
        return decoded.clamped()
    }

    // MARK: - Protocol C: Burst Photo Selection

    public func selectBestBurstShot(
        images: [Data],
        userIntent: String? = nil
    ) async throws -> BurstSelectionResult {
        try checkCancellation()

        guard (2...6).contains(images.count) else {
            throw DeepSeekError.invalidRequest(
                "Burst selection requires between 2 and 6 images (received \(images.count))."
            )
        }

        var encodedImages: [EncodedImageResult] = []
        encodedImages.reserveCapacity(images.count)
        for imageData in images {
            try checkCancellation()
            encodedImages.append(try encodeImage(imageData, preset: .burst))
        }

        let messages = PromptBuilder.buildBurstSelectionMessages(
            encodedImages: encodedImages,
            userIntent: userIntent
        )

        let requestPayload = DeepSeekChatRequest(
            model: configuration.model,
            messages: messages,
            thinking: .enabled(effort: configuration.darkroomReasoningEffort),
            temperature: nil,
            maxTokens: 800,
            responseFormat: .jsonObject
        )

        let rawContent = try await executeChatCompletion(
            requestPayload,
            timeout: configuration.burstTimeout
        )
        let decoded: BurstSelectionResult = try decodeSanitizedJSON(
            BurstSelectionResult.self,
            from: rawContent
        )
        return decoded.validated(shotCount: images.count)
    }

    // MARK: - Connectivity Check

    public func testConnection() async throws -> Bool {
        try checkCancellation()

        let requestPayload = DeepSeekChatRequest(
            model: configuration.model,
            messages: [
                .system("Return only the JSON object {\"ok\": true}."),
                .user("ping")
            ],
            thinking: .disabled,
            temperature: 0.0,
            maxTokens: 32,
            responseFormat: .jsonObject
        )

        let rawContent = try await executeChatCompletion(
            requestPayload,
            timeout: configuration.connectionTestTimeout
        )
        _ = try JSONSanitizer.extractJSONObjectData(from: rawContent)
        return true
    }

    // MARK: - Network Transport & Decoding Helpers

    private func resolveAPIKey() async throws -> String {
        let candidate: String?
        if let staticAPIKey, !staticAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            candidate = staticAPIKey
        } else if let apiKeyProvider {
            candidate = await apiKeyProvider()
        } else {
            candidate = staticAPIKey
        }

        guard let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            throw DeepSeekError.missingAPIKey
        }
        return trimmed
    }

    private func encodeImage(
        _ imageData: Data,
        preset: ImageEncodingPreset
    ) throws -> EncodedImageResult {
        do {
            return try ImageEncoder.encode(imageData: imageData, preset: preset)
        } catch {
            throw DeepSeekError.imageEncodingFailed(error.localizedDescription)
        }
    }

    private func executeChatCompletion(
        _ payload: DeepSeekChatRequest,
        timeout: TimeInterval
    ) async throws -> String {
        let apiKey = try await resolveAPIKey()
        let endpointURL = try configuration.chatCompletionsURL()

        var urlRequest = URLRequest(url: endpointURL)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = timeout
        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            urlRequest.httpBody = try JSONEncoder().encode(payload)
        } catch {
            throw DeepSeekError.invalidRequest("Failed to encode chat request: \(error.localizedDescription)")
        }

        let data: Data
        let response: URLResponse
        do {
            try checkCancellation()
            (data, response) = try await session.data(for: urlRequest)
            try checkCancellation()
        } catch let error as DeepSeekError {
            throw error
        } catch is CancellationError {
            throw DeepSeekError.cancelled
        } catch let urlError as URLError {
            switch urlError.code {
            case .cancelled:
                throw DeepSeekError.cancelled
            case .timedOut:
                throw DeepSeekError.timeout
            default:
                throw DeepSeekError.networkError(urlError.localizedDescription)
            }
        } catch {
            throw DeepSeekError.networkError(error.localizedDescription)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw DeepSeekError.networkError("Received non-HTTP response.")
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            throw mapHTTPError(statusCode: httpResponse.statusCode, headers: httpResponse.allHeaderFields, body: data)
        }

        let chatResponse: DeepSeekChatResponse
        do {
            chatResponse = try JSONDecoder().decode(DeepSeekChatResponse.self, from: data)
        } catch {
            let rawText = String(data: data, encoding: .utf8) ?? "<binary>"
            throw DeepSeekError.decodingFailed(
                rawContent: rawText,
                reason: "Invalid chat completion envelope: \(error.localizedDescription)"
            )
        }

        self.lastUsage = chatResponse.usage
        self.lastReasoningContent = chatResponse.choices.first?.message.reasoningContent

        guard let content = chatResponse.choices.first?.message.content,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DeepSeekError.emptyResponse
        }
        return content
    }

    private func mapHTTPError(
        statusCode: Int,
        headers: [AnyHashable: Any],
        body: Data
    ) -> DeepSeekError {
        let envelopeMessage: String? = {
            if let envelope = try? JSONDecoder().decode(DeepSeekAPIErrorEnvelope.self, from: body),
               let message = envelope.error?.message?.trimmingCharacters(in: .whitespacesAndNewlines),
               !message.isEmpty {
                return message
            }
            if let raw = String(data: body, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty {
                return String(raw.prefix(240))
            }
            return nil
        }()

        switch statusCode {
        case 401:
            return .unauthorized(message: envelopeMessage)
        case 403:
            return .forbidden(message: envelopeMessage)
        case 429:
            let retryAfter = extractRetryAfter(from: headers)
            return .rateLimited(retryAfterSeconds: retryAfter, message: envelopeMessage)
        case 500...599:
            return .serverError(statusCode: statusCode, message: envelopeMessage)
        default:
            return .httpError(statusCode: statusCode, message: envelopeMessage)
        }
    }

    private func extractRetryAfter(from headers: [AnyHashable: Any]) -> Double? {
        for (key, value) in headers {
            if let keyString = key as? String, keyString.lowercased() == "retry-after" {
                if let strVal = value as? String,
                   let seconds = Double(strVal.trimmingCharacters(in: .whitespacesAndNewlines)),
                   seconds >= 0 {
                    return seconds
                }
                if let numVal = value as? NSNumber {
                    return max(0, numVal.doubleValue)
                }
            }
        }
        return nil
    }

    private func normalizeDirectorDecision(_ rawDecision: DirectorDecision) -> DirectorDecision {
        var decision = rawDecision.clamped()

        if var guidance = decision.guidance {
            let tinyAngles = abs(guidance.pitchDeltaDegrees) < 2.5
                && abs(guidance.rollDeltaDegrees) < 2.0
                && abs(guidance.yawDeltaDegrees) < 3.0
            let hasSpatialOffset: Bool = {
                guard let current = guidance.currentSubjectPoint,
                      let target = guidance.targetPoint else {
                    return false
                }
                let dx = abs(target.x - current.x)
                let dy = abs(target.y - current.y)
                return max(dx, dy) >= 0.04
            }()

            if guidance.direction == .holdStill
                || guidance.isAligned
                || decision.compositionScore >= 82
                || (tinyAngles && !hasSpatialOffset && guidance.direction != .closer && guidance.direction != .back && guidance.direction != .up && guidance.direction != .down) {
                guidance.direction = .holdStill
                guidance.amount = .none
                guidance.isAligned = true
                guidance.shortLabel = MoveDirection.holdStill.defaultShortLabel
            } else {
                let label = guidance.shortLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                if label.isEmpty
                    || label.count > 6
                    || PromptBuilder.containsBannedJargon(label) {
                    guidance.shortLabel = guidance.direction.defaultShortLabel
                }
            }

            let clampedGuidance = guidance.clamped()
            decision.guidance = clampedGuidance
            decision.tip = clampedGuidance.shortLabel
        } else if decision.compositionScore >= 82 {
            decision.guidance = .aligned
            decision.tip = MoveDirection.holdStill.defaultShortLabel
        } else if PromptBuilder.containsBannedJargon(decision.tip) {
            decision.tip = ""
        }

        return decision
    }

    private func decodeSanitizedJSON<T: Decodable>(_ type: T.Type, from rawContent: String) throws -> T {
        let sanitizedData: Data
        do {
            sanitizedData = try JSONSanitizer.extractJSONObjectData(from: rawContent)
        } catch {
            throw DeepSeekError.invalidJSON(rawContent: rawContent, reason: error.localizedDescription)
        }

        do {
            return try JSONDecoder().decode(T.self, from: sanitizedData)
        } catch {
            throw DeepSeekError.decodingFailed(rawContent: rawContent, reason: error.localizedDescription)
        }
    }

    private func checkCancellation() throws {
        if Task.isCancelled {
            throw DeepSeekError.cancelled
        }
    }
}

// MARK: - Viewfinder Request Preemption Coordinator

/// Coordinates live viewfinder director calls so that a newer request automatically cancels
/// any superseded in-flight request, maintains text-only short-term session memory, and applies
/// deterministic anti-flip-flop stabilization between consecutive cues.
public actor DirectorRequestCoordinator {
    private let client: any DeepSeekClientProtocol
    private var sessionMemory: DirectorSessionMemory
    private let nowProvider: @Sendable () -> Date
    private var currentTask: Task<DirectorDecision, Error>?
    private var latestGeneration: UInt64 = 0

    public init(
        client: any DeepSeekClientProtocol,
        sessionMemory: DirectorSessionMemory = DirectorSessionMemory(),
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.client = client
        self.sessionMemory = sessionMemory
        self.nowProvider = nowProvider
    }

    /// Starts a new viewfinder director request, injects non-expired text-only session memory,
    /// cancels any previous in-flight request, stabilizes opposite-direction flip-flops, and
    /// records the completed decision into short-term session memory.
    /// If preempted by an even newer call before returning, throws `DeepSeekError.cancelled`.
    public func requestAnalysis(
        imageData: Data,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        userIntent: String? = nil
    ) async throws -> DirectorDecision {
        latestGeneration &+= 1
        let generation = latestGeneration

        currentTask?.cancel()

        let requestTime = nowProvider()
        let snapshot = sessionMemory.pruneAndSnapshot(now: requestTime)
        let contextToSend: DirectorSessionSnapshot? = snapshot.isEmpty ? nil : snapshot

        let client = self.client
        let task = Task<DirectorDecision, Error> {
            try Task.checkCancellation()
            return try await client.analyzeViewfinder(
                imageData: imageData,
                telemetry: telemetry,
                capabilities: capabilities,
                userIntent: userIntent,
                sessionContext: contextToSend
            )
        }
        currentTask = task

        do {
            let rawDecision = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }

            guard generation == latestGeneration else {
                throw DeepSeekError.cancelled
            }
            let completionTime = nowProvider()
            let stabilized = sessionMemory.stabilize(decision: rawDecision, now: completionTime)
            sessionMemory.record(decision: stabilized, userIntent: userIntent, now: completionTime)
            clearTaskIfMatching(generation: generation)
            return stabilized
        } catch is CancellationError {
            clearTaskIfMatching(generation: generation)
            throw DeepSeekError.cancelled
        } catch {
            clearTaskIfMatching(generation: generation)
            throw error
        }
    }

    /// Clears framing turn history after a photo is captured while retaining any active
    /// spoken/text style preference for consecutive shots.
    public func recordShutterCaptured() {
        sessionMemory.recordShutterCaptured()
    }

    /// Resets session framing history (and clears active user preference unless `preserveUserPreference` is true).
    public func resetSession(preserveUserPreference: Bool = false) {
        sessionMemory.reset(preserveUserPreference: preserveUserPreference)
    }

    /// Returns a snapshot of current non-expired short-term session state.
    public func currentSessionSnapshot() -> DirectorSessionSnapshot {
        sessionMemory.snapshot(now: nowProvider())
    }

    /// Cancels any currently running viewfinder analysis request.
    public func cancelCurrent() {
        latestGeneration &+= 1
        currentTask?.cancel()
        currentTask = nil
    }

    public var hasInFlightRequest: Bool {
        currentTask != nil
    }

    private func clearTaskIfMatching(generation: UInt64) {
        if latestGeneration == generation {
            currentTask = nil
        }
    }
}
