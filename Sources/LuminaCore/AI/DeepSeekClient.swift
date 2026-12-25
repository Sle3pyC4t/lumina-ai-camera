@preconcurrency import Foundation

// MARK: - Protocol

/// Production client contract for DeepSeek V4.1 Flash (`deepseek-flash`) vision & darkroom operations.
public protocol DeepSeekClientProtocol: Sendable {
    func analyzeViewfinder(
        imageData: Data,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        userIntent: String?,
        sessionContext: DirectorSessionSnapshot?,
        isVerificationPass: Bool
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
        userIntent: String? = nil,
        sessionContext: DirectorSessionSnapshot? = nil
    ) async throws -> DirectorDecision {
        try await analyzeViewfinder(
            imageData: imageData,
            telemetry: telemetry,
            capabilities: capabilities,
            userIntent: userIntent,
            sessionContext: sessionContext,
            isVerificationPass: false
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
        sessionContext: DirectorSessionSnapshot? = nil,
        isVerificationPass: Bool = false
    ) async throws -> DirectorDecision {
        try checkCancellation()

        let encoded = try encodeImage(imageData, preset: .viewfinder)
        let messages = PromptBuilder.buildDirectorMessages(
            encodedImage: encoded,
            telemetry: telemetry,
            capabilities: capabilities,
            userIntent: userIntent,
            sessionContext: sessionContext,
            isVerificationPass: isVerificationPass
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
        return normalizeDirectorDecision(decoded, telemetry: telemetry, capabilities: capabilities)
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

    private func normalizeDirectorDecision(
        _ rawDecision: DirectorDecision,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile
    ) -> DirectorDecision {
        var decision = rawDecision.clamped()
        let hasDefects = !decision.defects.isEmpty

        // Sanitize `reasonShort`: strip banned photography jargon, replace sycophantic reasons when
        // defects remain, and cap at 12 Chinese chars.
        if let rawReason = decision.reasonShort?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawReason.isEmpty {
            if PromptBuilder.containsBannedJargon(rawReason) {
                decision.reasonShort = nil
            } else if hasDefects && Self.isSycophanticReason(rawReason) {
                decision.reasonShort = Self.firstCleanDefectSnippet(from: decision.defects, maxChars: 10)
            } else if rawReason.count > 12 {
                decision.reasonShort = String(rawReason.prefix(12))
            } else {
                decision.reasonShort = rawReason
            }
        } else {
            decision.reasonShort = nil
        }

        if hasDefects {
            // V2.2 Anti-Sycophant Hard Guard: flawed frames MUST be capped <= 79 and NEVER aligned.
            decision.compositionScore = min(decision.compositionScore, 79)
        }

        // If active defects remain and AI omitted `guidance` completely, synthesize a sensible
        // defect-derived fallback guidance so the HUD never silently drops guidance.
        if hasDefects && decision.guidance == nil {
            let fallbackDirection = Self.inferFallbackDirection(from: decision.defects)
            decision.guidance = SpatialGuidance(
                direction: fallbackDirection,
                amount: .small,
                shortLabel: fallbackDirection.defaultShortLabel,
                isAligned: false
            )
            if decision.reasonShort == nil {
                decision.reasonShort = Self.firstCleanDefectSnippet(from: decision.defects, maxChars: 10)
            }
        }

        if var guidance = decision.guidance {
            // Validate `.zoomIn` / `.zoomOut` against current `telemetry.zoomFactor` & `capabilities.availableZoomFactors`.
            if guidance.direction == .zoomIn || guidance.direction == .zoomOut {
                Self.validateAndFormatSmartZoom(
                    guidance: &guidance,
                    hardware: &decision.hardware,
                    telemetry: telemetry,
                    capabilities: capabilities
                )
            }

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
            let isNonRotationalMove = guidance.direction == .closer
                || guidance.direction == .back
                || guidance.direction == .up
                || guidance.direction == .down
                || guidance.direction == .zoomIn
                || guidance.direction == .zoomOut

            if hasDefects {
                // NEVER allow aligned / "完美" when concrete visual defects remain!
                guidance.isAligned = false
                if guidance.direction == .holdStill {
                    let fallbackDirection = Self.inferFallbackDirection(from: decision.defects)
                    guidance.direction = fallbackDirection
                    guidance.recommendedZoomFactor = nil
                    if guidance.amount == .none {
                        guidance.amount = .small
                    }
                    guidance.shortLabel = fallbackDirection.defaultShortLabel
                } else if guidance.direction == .zoomIn || guidance.direction == .zoomOut {
                    guidance.shortLabel = guidance.direction.formattedShortLabel(
                        recommendedZoomFactor: guidance.recommendedZoomFactor
                    )
                } else {
                    let label = guidance.shortLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                    if label.isEmpty
                        || label.count > 6
                        || label == MoveDirection.holdStill.defaultShortLabel
                        || PromptBuilder.containsBannedJargon(label) {
                        guidance.shortLabel = guidance.direction.defaultShortLabel
                    }
                }
            } else if guidance.direction == .holdStill
                || guidance.isAligned
                || decision.compositionScore >= 88
                || (tinyAngles && !hasSpatialOffset && !isNonRotationalMove) {
                guidance.direction = .holdStill
                guidance.amount = .none
                guidance.isAligned = true
                guidance.recommendedZoomFactor = nil
                guidance.shortLabel = MoveDirection.holdStill.defaultShortLabel
            } else if guidance.direction == .zoomIn || guidance.direction == .zoomOut {
                guidance.shortLabel = guidance.direction.formattedShortLabel(
                    recommendedZoomFactor: guidance.recommendedZoomFactor
                )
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
        } else if !hasDefects && decision.compositionScore >= 88 {
            decision.guidance = .aligned
            decision.tip = MoveDirection.holdStill.defaultShortLabel
        } else if PromptBuilder.containsBannedJargon(decision.tip) {
            decision.tip = ""
        }

        return decision
    }

    private static func validateAndFormatSmartZoom(
        guidance: inout SpatialGuidance,
        hardware: inout HardwareControlCommand,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile
    ) {
        let currentZoom = telemetry.zoomFactor
        let requestedZoom = guidance.recommendedZoomFactor ?? hardware.zoomFactor

        switch guidance.direction {
        case .zoomIn:
            let higherStops = capabilities.availableZoomFactors.filter { $0 > currentZoom + 0.15 }
            guard !higherStops.isEmpty else {
                // Impossible/no-op zoomIn (e.g. front camera [1.0] or already at max stop) -> convert to `.closer`.
                guidance.direction = .closer
                guidance.recommendedZoomFactor = nil
                hardware.zoomFactor = nil
                guidance.shortLabel = MoveDirection.closer.defaultShortLabel
                return
            }
            let resolvedStop: Double
            if let requestedZoom, requestedZoom > currentZoom + 0.15 {
                resolvedStop = higherStops.min(by: { abs($0 - requestedZoom) < abs($1 - requestedZoom) }) ?? higherStops[0]
            } else {
                resolvedStop = higherStops[0]
            }
            guidance.recommendedZoomFactor = resolvedStop
            hardware.zoomFactor = resolvedStop
            guidance.shortLabel = MoveDirection.zoomIn.formattedShortLabel(recommendedZoomFactor: resolvedStop)

        case .zoomOut:
            let lowerStops = capabilities.availableZoomFactors.filter { $0 < currentZoom - 0.15 }
            guard !lowerStops.isEmpty else {
                // Impossible/no-op zoomOut (e.g. front camera [1.0] or already at widest stop) -> convert to `.back`.
                guidance.direction = .back
                guidance.recommendedZoomFactor = nil
                hardware.zoomFactor = nil
                guidance.shortLabel = MoveDirection.back.defaultShortLabel
                return
            }
            let resolvedStop: Double
            if let requestedZoom, requestedZoom < currentZoom - 0.15 {
                resolvedStop = lowerStops.min(by: { abs($0 - requestedZoom) < abs($1 - requestedZoom) }) ?? lowerStops.last!
            } else {
                resolvedStop = lowerStops.last!
            }
            guidance.recommendedZoomFactor = resolvedStop
            hardware.zoomFactor = resolvedStop
            guidance.shortLabel = MoveDirection.zoomOut.formattedShortLabel(recommendedZoomFactor: resolvedStop)

        default:
            break
        }
    }

    private static func inferFallbackDirection(from defects: [String]) -> MoveDirection {
        let combined = defects.joined(separator: " ").lowercased()
        if combined.contains("歪") || combined.contains("斜") || combined.contains("倾")
            || combined.contains("tilt") || combined.contains("crooked") {
            return .levelRight
        }
        if combined.contains("窗") || combined.contains("边缘") || combined.contains("遮挡")
            || combined.contains("太远") || combined.contains("太小")
            || combined.contains("window") || combined.contains("edge") {
            return .closer
        }
        if combined.contains("太近") || combined.contains("太挤") || combined.contains("裁")
            || combined.contains("切掉") || combined.contains("cramped") {
            return .back
        }
        if combined.contains("暗") || combined.contains("乱") || combined.contains("背光")
            || combined.contains("dark") || combined.contains("clutter") {
            return .right
        }
        return .right
    }

    private static func isSycophanticReason(_ reason: String) -> Bool {
        let lower = reason.lowercased()
        let sycophanticTerms = ["干净了", "完美", "正好拍", "可以拍", "已避开", "很棒", "很好", "perfect", "aligned"]
        return sycophanticTerms.contains { lower.contains($0) }
    }

    private static func firstCleanDefectSnippet(from defects: [String], maxChars: Int) -> String? {
        for defect in defects {
            let trimmed = defect.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !PromptBuilder.containsBannedJargon(trimmed) {
                return trimmed.count > maxChars ? String(trimmed.prefix(maxChars)) : trimmed
            }
        }
        return nil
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
        try await runAnalysis(
            imageData: imageData,
            telemetry: telemetry,
            capabilities: capabilities,
            userIntent: userIntent,
            isVerificationPass: false,
            verificationRound: 0
        )
    }

    /// Executes a Verify-on-Align visual check after the user moves into the motion reticle
    /// sweet spot, verifying whether prior defects are truly resolved before locking in `"完美"`.
    public func verifyAlignment(
        imageData: Data,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        verificationRound: Int = 1
    ) async throws -> DirectorDecision {
        try await runAnalysis(
            imageData: imageData,
            telemetry: telemetry,
            capabilities: capabilities,
            userIntent: nil,
            isVerificationPass: true,
            verificationRound: max(1, verificationRound)
        )
    }

    private func runAnalysis(
        imageData: Data,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        userIntent: String?,
        isVerificationPass: Bool,
        verificationRound: Int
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
                sessionContext: contextToSend,
                isVerificationPass: isVerificationPass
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
            let stabilized = sessionMemory.stabilize(
                decision: rawDecision,
                now: completionTime,
                verificationRound: verificationRound
            )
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

    /// Cancels any in-flight director task and clears framing turn history after a photo is captured
    /// while retaining any active spoken/text style preference for consecutive shots.
    public func recordShutterCaptured() {
        cancelCurrent()
        sessionMemory.recordShutterCaptured()
    }

    /// Cancels any in-flight director task and resets session framing history
    /// (also clearing active user preference unless `preserveUserPreference` is true).
    public func resetSession(preserveUserPreference: Bool = false) {
        cancelCurrent()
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
