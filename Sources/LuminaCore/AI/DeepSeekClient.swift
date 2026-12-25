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
        isVerificationPass: Bool,
        selectedSubject: UserSubjectSelection?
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

    func generateMasterContactSheet(
        imageData: Data,
        telemetry: CameraTelemetry,
        masks: [String],
        baseRecipe: ColorRecipe
    ) async throws -> MasterContactSheetResult

    func extractFilmDNA(referenceImageData: Data) async throws -> FilmDNARecipe

    func testConnection() async throws -> Bool
}

public extension DeepSeekClientProtocol {
    func generateMasterContactSheet(
        imageData: Data,
        telemetry: CameraTelemetry = .neutral,
        masks: [String] = [],
        baseRecipe: ColorRecipe = .identity
    ) async throws -> MasterContactSheetResult {
        try await generateMasterContactSheet(
            imageData: imageData,
            telemetry: telemetry,
            masks: masks,
            baseRecipe: baseRecipe
        )
    }
    func analyzeViewfinder(
        imageData: Data,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        userIntent: String? = nil,
        sessionContext: DirectorSessionSnapshot? = nil,
        isVerificationPass: Bool = false
    ) async throws -> DirectorDecision {
        try await analyzeViewfinder(
            imageData: imageData,
            telemetry: telemetry,
            capabilities: capabilities,
            userIntent: userIntent,
            sessionContext: sessionContext,
            isVerificationPass: isVerificationPass,
            selectedSubject: nil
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
        isVerificationPass: Bool = false,
        selectedSubject: UserSubjectSelection? = nil
    ) async throws -> DirectorDecision {
        try checkCancellation()

        let encoded = try encodeImage(imageData, preset: .viewfinder, allowJPEGPassthrough: true)
        let messages = PromptBuilder.buildDirectorMessages(
            encodedImage: encoded,
            telemetry: telemetry,
            capabilities: capabilities,
            userIntent: userIntent,
            sessionContext: sessionContext,
            isVerificationPass: isVerificationPass,
            selectedSubject: selectedSubject
        )

        // CRITICAL: DeepSeek V4.1 Flash has thinking enabled by default;
        // real-time viewfinder MUST explicitly disable thinking for sub-second latency.
        let requestPayload = DeepSeekChatRequest(
            model: configuration.model,
            messages: messages,
            thinking: .disabled,
            temperature: 0.1,
            maxTokens: 650,
            responseFormat: .jsonObject
        )

        let rawContent = try await executeChatCompletion(
            requestPayload,
            timeout: configuration.directorTimeout
        )
        let decoded: DirectorDecision = try decodeSanitizedJSON(DirectorDecision.self, from: rawContent)
        return normalizeDirectorDecision(
            decoded,
            telemetry: telemetry,
            capabilities: capabilities,
            selectedSubject: selectedSubject,
            sessionContext: sessionContext,
            isVerificationPass: isVerificationPass
        )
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

    // MARK: - Protocol B-ContactSheet (V3.0): Master 3-Variant Contact Sheet (`一拍三境`)

    public func generateMasterContactSheet(
        imageData: Data,
        telemetry: CameraTelemetry = .neutral,
        masks: [String] = [],
        baseRecipe: ColorRecipe = .identity
    ) async throws -> MasterContactSheetResult {
        try checkCancellation()

        let encoded = try encodeImage(imageData, preset: .darkroom)
        let messages = PromptBuilder.buildContactSheetMessages(
            encodedImage: encoded,
            telemetry: telemetry,
            masks: masks,
            baseRecipe: baseRecipe
        )

        let requestPayload = DeepSeekChatRequest(
            model: configuration.model,
            messages: messages,
            thinking: .enabled(effort: configuration.darkroomReasoningEffort),
            temperature: nil,
            maxTokens: 2800,
            responseFormat: .jsonObject
        )

        let rawContent = try await executeChatCompletion(
            requestPayload,
            timeout: configuration.darkroomTimeout
        )
        let decoded: MasterContactSheetResult = try decodeSanitizedJSON(
            MasterContactSheetResult.self,
            from: rawContent
        )
        return normalizeMasterContactSheet(decoded, baseRecipe: baseRecipe)
    }

    // MARK: - Protocol D (V3.0): Look DNA Compiler (`偷光偷色`)

    public func extractFilmDNA(referenceImageData: Data) async throws -> FilmDNARecipe {
        try checkCancellation()

        let encoded = try encodeImage(referenceImageData, preset: .darkroom)
        let messages = PromptBuilder.buildFilmDNAMessages(encodedImage: encoded)

        let requestPayload = DeepSeekChatRequest(
            model: configuration.model,
            messages: messages,
            thinking: .enabled(effort: configuration.darkroomReasoningEffort),
            temperature: nil,
            maxTokens: 1600,
            responseFormat: .jsonObject
        )

        let rawContent = try await executeChatCompletion(
            requestPayload,
            timeout: configuration.darkroomTimeout
        )
        let decoded: FilmDNARecipe = try decodeSanitizedJSON(FilmDNARecipe.self, from: rawContent)
        return normalizeFilmDNA(decoded)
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
        preset: ImageEncodingPreset,
        allowJPEGPassthrough: Bool = false
    ) throws -> EncodedImageResult {
        do {
            if allowJPEGPassthrough {
                return try ImageEncoder.encodeOrPassthroughJPEG(imageData: imageData, preset: preset)
            }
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
        capabilities: CameraCapabilityProfile,
        selectedSubject: UserSubjectSelection? = nil,
        sessionContext: DirectorSessionSnapshot? = nil,
        isVerificationPass: Bool = false
    ) -> DirectorDecision {
        var decision = rawDecision.clamped()
        let trackedSubjectName = Self.sanitizeSubjectLabel(
            sessionContext?.recentTurns.reversed().compactMap(\.subjectName).first,
            maxChars: 6
        )

        // 1. Sanitize `detectedSubjectName`, `subjectCandidates`, `cinemaLook`, and `hiddenFrame`.
        decision.detectedSubjectName = Self.sanitizeSubjectLabel(decision.detectedSubjectName, maxChars: 6)
        decision.subjectCandidates = Array(
            decision.subjectCandidates.compactMap { candidate -> SubjectCandidate? in
                guard let cleanName = Self.sanitizeSubjectLabel(candidate.name, maxChars: 6) else {
                    return nil
                }
                let cleanHint = Self.sanitizeSubjectHint(candidate.hint, maxChars: 12)
                return SubjectCandidate(
                    id: candidate.id,
                    name: cleanName,
                    box: candidate.box.clamped(),
                    hint: cleanHint
                )
            }.prefix(3)
        )
        if let rawLook = decision.cinemaLook {
            decision.cinemaLook = Self.normalizeCinemaLook(rawLook)
        }
        if isVerificationPass {
            decision.hiddenFrame = nil
        } else if let rawHidden = decision.hiddenFrame {
            decision.hiddenFrame = Self.normalizeHiddenFrame(
                rawHidden,
                telemetry: telemetry,
                capabilities: capabilities
            )
        }

        // 2. Enforce V2.4 Subject Alignment invariants:
        if let selection = selectedSubject?.clamped() {
            // Case A: User explicitly tapped/circled a target -> strictly `.clear`, zero candidates.
            decision.subjectStatus = .clear
            decision.subjectCandidates = []
            if decision.detectedSubjectBox == nil {
                decision.detectedSubjectBox = selection.normalizedBox
            }
            if decision.detectedSubjectName == nil {
                decision.detectedSubjectName = Self.sanitizeSubjectLabel(selection.name, maxChars: 6) ?? "选中主角"
            }
            if decision.hardware.focusPoint == nil {
                decision.hardware.focusPoint = selection.normalizedPoint
            }
        } else if isVerificationPass {
            // Case A2: Verify-on-Align pass — preserve locked/tracked subject continuity and NEVER
            // bounce back into `.ambiguous` chooser (while strictly blocking fake green if model
            // accidentally returned `.ambiguous`!).
            let bouncedAmbiguous = (decision.subjectStatus == .ambiguous)
            decision.subjectStatus = .clear
            decision.subjectCandidates = []
            if decision.detectedSubjectName == nil {
                decision.detectedSubjectName = trackedSubjectName
            }
            if bouncedAmbiguous {
                decision.compositionScore = min(decision.compositionScore, 60)
                decision.guidance = nil
                decision.tip = ""
                decision.hardware.zoomFactor = nil
                if decision.defects.isEmpty {
                    decision.defects = ["画面主角不明确"]
                }
                return decision
            }
        } else if decision.subjectStatus == .ambiguous {
            if !decision.subjectCandidates.isEmpty {
                // Case B: Cluttered/ambiguous scene with valid candidates -> NO arrows, NO zoom jump, NO hiddenFrame, score <= 60.
                decision.detectedSubjectName = nil
                decision.detectedSubjectBox = nil
                decision.guidance = nil
                decision.hiddenFrame = nil
                decision.tip = ""
                decision.compositionScore = min(decision.compositionScore, 60)
                decision.hardware.zoomFactor = nil
                if let rawReason = decision.reasonShort?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !rawReason.isEmpty,
                   !PromptBuilder.containsBannedJargon(rawReason),
                   !Self.isSycophanticReason(rawReason) {
                    decision.reasonShort = rawReason.count > 12 ? String(rawReason.prefix(12)) : rawReason
                } else {
                    decision.reasonShort = "请点选你想拍的主角"
                }
                return decision
            } else {
                // Case C: Ambiguous with empty/stripped candidates -> fall back to `.clear` so UI
                // never displays an empty chooser, AND strictly cap score + clear guidance so an
                // AI-declared `.ambiguous` frame can NEVER become fake green "拍！"!
                decision.subjectStatus = .clear
                decision.subjectCandidates = []
                decision.detectedSubjectName = nil
                decision.detectedSubjectBox = nil
                decision.hiddenFrame = nil
                decision.compositionScore = min(decision.compositionScore, 60)
                decision.guidance = nil
                decision.tip = ""
                decision.hardware.zoomFactor = nil
                return decision
            }
        } else {
            // `.clear` status must not carry stale disambiguation candidates; preserve tracked
            // subject name on same-scene continuous follow-up (e.g. post-Smart-Zoom) if omitted.
            decision.subjectCandidates = []
            if decision.detectedSubjectName == nil,
               let trackedSubjectName,
               let lastTurn = sessionContext?.recentTurns.last,
               lastTurn.sceneType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                == decision.sceneType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                decision.detectedSubjectName = trackedSubjectName
            }
        }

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
            } else if decision.compositionScore >= 88
                || ((guidance.direction == .holdStill || guidance.isAligned) && decision.compositionScore >= 82) {
                guidance.direction = .holdStill
                guidance.amount = .none
                guidance.isAligned = true
                guidance.recommendedZoomFactor = nil
                guidance.shortLabel = MoveDirection.holdStill.defaultShortLabel
            } else {
                // Score < 88 with non-aligned cue (or contradictory low-score < 82 "holdStill/isAligned"):
                // NEVER fake green!
                guidance.isAligned = false
                if guidance.direction == .holdStill {
                    guidance.direction = .closer
                    if guidance.amount == .none {
                        guidance.amount = .small
                    }
                    guidance.shortLabel = MoveDirection.closer.defaultShortLabel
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

        // 4. V3.0.1 Off-Center Zoom-Crop Safety Guard (runs AFTER `validateAndFormatSmartZoom` so
        // it inspects the FINAL snapped optical `targetZoom`, closing both nil-zoom auto-fill and
        // 1.5x -> 2.0x snap bypasses!).
        Self.applyOffCenterZoomCropGuard(
            decision: &decision,
            telemetry: telemetry,
            selectedSubject: selectedSubject
        )

        // 5. V3.0.1 Deterministic Camera-vs-Subject Spatial Sign Physics Safety Guard:
        // NEVER trust the VLM alone on camera-vs-subject direction sign! If a cue would push
        // an already-crowded/clipped subject further OFF the nearest screen border, deterministically
        // flip the suicidal direction (while keeping healthy off-center thirds 100% untouched).
        Self.applySpatialDirectionPhysicsGuard(
            decision: &decision,
            selectedSubject: selectedSubject
        )

        return decision
    }

    private static func applyOffCenterZoomCropGuard(
        decision: inout DirectorDecision,
        telemetry: CameraTelemetry,
        selectedSubject: UserSubjectSelection?
    ) {
        guard decision.subjectStatus == .clear else { return }
        guard let subjectBox = (selectedSubject?.clamped().normalizedBox ?? decision.detectedSubjectBox)?.clamped(),
              subjectBox.w > 0.05, subjectBox.h > 0.05 else {
            return
        }

        let requestedZoom = decision.hardware.zoomFactor
            ?? (decision.guidance?.direction == .zoomIn ? decision.guidance?.recommendedZoomFactor : nil)
        guard let targetZoom = requestedZoom, targetZoom.isFinite else {
            return
        }

        let currentZoom = max(telemetry.zoomFactor, 0.5)
        guard targetZoom > currentZoom * 1.15 else {
            return
        }

        let halfSpan = 0.5 * (currentZoom / targetZoom)
        let minSafe = 0.5 - halfSpan + 0.03
        let maxSafe = 0.5 + halfSpan - 0.03

        let wouldClip = (minSafe >= maxSafe)
            || subjectBox.minX < minSafe
            || subjectBox.maxX > maxSafe
            || subjectBox.minY < minSafe
            || subjectBox.maxY > maxSafe

        guard wouldClip else { return }

        // Suppress unsafe auto-zoom that would chop the user's subject off-screen.
        decision.hardware.zoomFactor = nil
        if decision.guidance?.direction == .zoomIn {
            decision.guidance?.recommendedZoomFactor = nil
        }

        let needsCenteringCue: Bool
        if let g = decision.guidance {
            needsCenteringCue = g.isAligned || g.direction == .holdStill || g.direction == .zoomIn
        } else {
            needsCenteringCue = true
        }

        if needsCenteringCue {
            let dx = subjectBox.midX - 0.5
            let dy = subjectBox.midY - 0.5
            let direction: MoveDirection
            var yawDelta = 0.0
            var pitchDelta = 0.0

            if abs(dx) >= abs(dy) {
                if dx >= 0 {
                    direction = .right
                    yawDelta = min(24.0, max(10.0, abs(dx) * 45.0))
                } else {
                    direction = .left
                    yawDelta = -min(24.0, max(10.0, abs(dx) * 45.0))
                }
            } else {
                if dy < 0 {
                    direction = .tiltUp
                    pitchDelta = min(24.0, max(10.0, abs(dy) * 45.0))
                } else {
                    direction = .tiltDown
                    pitchDelta = -min(24.0, max(10.0, abs(dy) * 45.0))
                }
            }

            let amount: MoveAmount = max(abs(dx), abs(dy)) > 0.20 ? .medium : .small
            let label = direction.defaultShortLabel
            decision.guidance = SpatialGuidance(
                direction: direction,
                amount: amount,
                currentSubjectPoint: subjectBox.center,
                targetPoint: .center,
                pitchDeltaDegrees: pitchDelta,
                rollDeltaDegrees: 0.0,
                yawDeltaDegrees: yawDelta,
                shortLabel: label,
                isAligned: false,
                recommendedZoomFactor: nil
            ).clamped()
            decision.tip = label
            decision.reasonShort = Self.subjectBringIntoFrameReason(subjectName: decision.detectedSubjectName)
            if decision.defects.isEmpty {
                decision.defects = ["主角靠边，拉近会被裁切"]
            }
            decision.compositionScore = min(decision.compositionScore, 72)
        }
    }

    private static func applySpatialDirectionPhysicsGuard(
        decision: inout DirectorDecision,
        selectedSubject: UserSubjectSelection?
    ) {
        guard decision.subjectStatus == .clear,
              var guidance = decision.guidance,
              !guidance.isAligned else {
            return
        }

        guard let subjectBox = (decision.detectedSubjectBox ?? selectedSubject?.clamped().normalizedBox)?.clamped(),
              subjectBox.w > 0.05, subjectBox.h > 0.05 else {
            return
        }

        // Composition-Respecting Optical Physics Guard:
        // NEVER interfere with healthy off-center Rule-of-Thirds placement (`minX >= 0.12 && maxX <= 0.88`,
        // `minY >= 0.12 && maxY <= 0.88`)! ONLY intervene when the AI's direction is physically suicidal
        // against an ALREADY-CROWDED / CLIPPED frame border (`<= 0.10` or `>= 0.90`).
        let correctedDirection: MoveDirection?
        let rescueReason: String
        let rescueTarget: NormalizedPoint

        switch guidance.direction {
        case .left where subjectBox.maxX >= 0.90:
            // Panning phone LEFT shifts image RIGHT — would chop an already right-clipped subject off-screen!
            correctedDirection = .right
            rescueReason = "右侧快切到了，往回带一点"
            rescueTarget = NormalizedPoint(x: 0.67, y: subjectBox.midY)
        case .right where subjectBox.minX <= 0.10:
            // Panning phone RIGHT shifts image LEFT — would chop an already left-clipped subject off-screen!
            correctedDirection = .left
            rescueReason = "左侧快切到了，往回带一点"
            rescueTarget = NormalizedPoint(x: 0.33, y: subjectBox.midY)
        case .tiltDown where subjectBox.minY <= 0.10,
             .down where subjectBox.minY <= 0.10:
            // Tilting/moving phone DOWN shifts image UP — would chop an already top-clipped subject off-screen!
            correctedDirection = .tiltUp
            rescueReason = "顶部快切到了，往上带一点"
            rescueTarget = NormalizedPoint(x: subjectBox.midX, y: 0.36)
        case .tiltUp where subjectBox.maxY >= 0.90,
             .up where subjectBox.maxY >= 0.90:
            // Tilting/moving phone UP shifts image DOWN — would chop an already bottom-clipped subject off-screen!
            correctedDirection = .tiltDown
            rescueReason = "底部快切到了，往下带一点"
            rescueTarget = NormalizedPoint(x: subjectBox.midX, y: 0.64)
        default:
            correctedDirection = nil
            rescueReason = ""
            rescueTarget = .center
        }

        guard let correctedDirection else {
            return
        }

        guidance.direction = correctedDirection
        guidance.isAligned = false
        guidance.recommendedZoomFactor = nil
        if guidance.amount == .none {
            guidance.amount = .medium
        }
        switch correctedDirection {
        case .right:
            guidance.yawDeltaDegrees = max(10.0, abs(guidance.yawDeltaDegrees))
        case .left:
            guidance.yawDeltaDegrees = -max(10.0, abs(guidance.yawDeltaDegrees))
        case .tiltUp:
            guidance.pitchDeltaDegrees = max(10.0, abs(guidance.pitchDeltaDegrees))
        case .tiltDown:
            guidance.pitchDeltaDegrees = -max(10.0, abs(guidance.pitchDeltaDegrees))
        default:
            break
        }
        guidance.currentSubjectPoint = subjectBox.center
        guidance.targetPoint = rescueTarget
        guidance.shortLabel = correctedDirection.defaultShortLabel

        let clampedGuidance = guidance.clamped()
        decision.guidance = clampedGuidance
        decision.tip = clampedGuidance.shortLabel
        decision.reasonShort = rescueReason
        if decision.defects.isEmpty {
            decision.defects = ["主角边缘快被切到了"]
        }
        decision.compositionScore = min(decision.compositionScore, 72)
    }

    private static func subjectBringIntoFrameReason(subjectName: String?) -> String {
        if let name = subjectName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty,
           !PromptBuilder.containsBannedJargon(name) {
            let quoted = "先把「\(name)」带进画面里"
            if quoted.count <= 12 { return quoted }
            let compact = "先把\(name)带进画面里"
            if compact.count <= 12 { return compact }
        }
        return "先把主角带进画面里"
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

    private static func sanitizeSubjectLabel(_ raw: String?, maxChars: Int) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !PromptBuilder.containsBannedJargon(trimmed) else {
            return nil
        }
        return trimmed.count > maxChars ? String(trimmed.prefix(maxChars)) : trimmed
    }

    private static func sanitizeSubjectHint(_ raw: String, maxChars: Int) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !PromptBuilder.containsBannedJargon(trimmed) else {
            return ""
        }
        return trimmed.count > maxChars ? String(trimmed.prefix(maxChars)) : trimmed
    }

    private static func sanitizeLUTID(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        if PromptBuilder.builtInLUTIDs.contains(trimmed)
            || (trimmed.hasPrefix("dna_") && trimmed.count > 4) {
            return trimmed
        }
        return nil
    }

    private static func normalizeCinemaLook(_ raw: CinemaLookDirective) -> CinemaLookDirective {
        var look = raw.clamped()
        look.lutID = sanitizeLUTID(look.lutID) ?? ""
        let trimmedCaption = look.moodCaption.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedCaption.isEmpty || PromptBuilder.containsBannedJargon(trimmedCaption) {
            look.moodCaption = Self.defaultCaption(forLUTID: look.lutID)
        } else {
            look.moodCaption = String(trimmedCaption.prefix(16))
        }
        return look.clamped()
    }

    private static func defaultCaption(forLUTID lutID: String) -> String {
        switch lutID {
        case "cinestill_800t": return "夜色青橙 · 霓虹微晕"
        case "kodak_portra_400": return "柔暖日光 · 胶片质感"
        case "fuji_classic_chrome": return "纪实胶片 · 层次干净"
        case "ricoh_positive": return "浓郁街头 · 色彩利落"
        case "leica_monochrom": return "银盐黑白 · 纯粹明暗"
        default: return "电影光影 · 实时入戏"
        }
    }

    private static func normalizeHiddenFrame(
        _ raw: HiddenFrameSuggestion,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile
    ) -> HiddenFrameSuggestion? {
        guard var valid = raw.clamped(availableZoomFactors: capabilities.availableZoomFactors) else {
            return nil
        }

        // Reject no-op hidden frames that neither tighten zoom nor offer a distinct cinema/print aspect ratio.
        let changesZoom = abs(valid.recommendedZoom - telemetry.zoomFactor) > 0.15
        let changesAspect = valid.recommendedAspect != .original
        guard changesZoom || changesAspect else {
            return nil
        }

        let trimmedTag = valid.tag.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedTag.isEmpty || PromptBuilder.containsBannedJargon(trimmedTag) {
            let zoomInt = valid.recommendedZoom.rounded()
            let zoomText = abs(valid.recommendedZoom - zoomInt) < 0.05
                ? "\(Int(zoomInt))"
                : String(format: "%.1f", valid.recommendedZoom)
            valid.tag = changesZoom ? "\(zoomText)× 电影感" : "\(valid.recommendedAspect.rawValue) 电影感"
        } else {
            valid.tag = String(trimmedTag.prefix(12))
        }

        let trimmedReason = valid.reasonShort.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedReason.isEmpty || PromptBuilder.containsBannedJargon(trimmedReason) {
            valid.reasonShort = "隐藏大片视角"
        } else {
            valid.reasonShort = String(trimmedReason.prefix(14))
        }
        return valid
    }

    private func normalizeMasterContactSheet(
        _ raw: MasterContactSheetResult,
        baseRecipe: ColorRecipe
    ) -> MasterContactSheetResult {
        let clamped = raw.clamped()
        var cleanVariants: [MasterPrintVariant] = []
        var usedIDs: Set<String> = []

        for (index, variant) in clamped.variants.prefix(3).enumerated() {
            var recipe = variant.recipe.clamped()
            recipe.film.lutID = Self.sanitizeLUTID(recipe.film.lutID)
            if PromptBuilder.containsBannedJargon(recipe.styleName) {
                recipe.styleName = "大师成片 \(index + 1)"
            }
            if PromptBuilder.containsBannedJargon(recipe.explanation) {
                recipe.explanation = ""
            }

            var resolvedID = variant.id.trimmingCharacters(in: .whitespacesAndNewlines)
            if resolvedID.isEmpty || usedIDs.contains(resolvedID) {
                resolvedID = "variant_\(index + 1)"
            }
            usedIDs.insert(resolvedID)

            let cleanTitle: String
            if variant.title.isEmpty || PromptBuilder.containsBannedJargon(variant.title) {
                cleanTitle = ["境一 · 叙事胶片", "境二 · 银幕宽画", "境三 · 银盐黑白"][min(index, 2)]
            } else {
                cleanTitle = String(variant.title.prefix(14))
            }

            let cleanSubtitle: String
            if variant.subtitle.isEmpty || PromptBuilder.containsBannedJargon(variant.subtitle) {
                cleanSubtitle = ["自然耐看，留住此刻呼吸感", "宽画幅拉开故事光影张力", "抽离杂色，只剩纯粹明暗"][min(index, 2)]
            } else {
                cleanSubtitle = String(variant.subtitle.prefix(24))
            }

            let aspectBadge = (variant.aspectBadge.isEmpty || PromptBuilder.containsBannedJargon(variant.aspectBadge))
                ? (recipe.geometry.aspectRatio == .original ? "原画幅" : recipe.geometry.aspectRatio.rawValue)
                : String(variant.aspectBadge.prefix(10))

            cleanVariants.append(
                MasterPrintVariant(
                    id: resolvedID,
                    title: cleanTitle,
                    subtitle: cleanSubtitle,
                    aspectBadge: aspectBadge,
                    recipe: recipe
                ).clamped()
            )
        }

        // Guarantee exactly 3 distinct master variants so the Darkroom Lightbox never breaks.
        if cleanVariants.count < 3 {
            let existingLUTs = Set(cleanVariants.compactMap(\.recipe.film.lutID))
            let fallbacks = Self.defaultContactSheetFallbacks(baseRecipe: baseRecipe)
            var usedFallbackIDs: Set<String> = []
            for fallback in fallbacks where cleanVariants.count < 3 {
                if let lut = fallback.recipe.film.lutID, existingLUTs.contains(lut) {
                    continue
                }
                usedFallbackIDs.insert(fallback.id)
                var unique = fallback
                if usedIDs.contains(unique.id) {
                    unique.id = "fallback_\(cleanVariants.count + 1)"
                }
                usedIDs.insert(unique.id)
                cleanVariants.append(unique)
            }
            for fallback in fallbacks where cleanVariants.count < 3 && !usedFallbackIDs.contains(fallback.id) {
                usedFallbackIDs.insert(fallback.id)
                var unique = fallback
                var candidateID = "fallback_\(cleanVariants.count + 1)"
                while usedIDs.contains(candidateID) {
                    candidateID += "_alt"
                }
                unique.id = candidateID
                usedIDs.insert(unique.id)
                cleanVariants.append(unique)
            }
        }

        let cleanCuratorNote: String
        if clamped.curatorNote.isEmpty || PromptBuilder.containsBannedJargon(clamped.curatorNote) {
            cleanCuratorNote = "同一瞬间洗出三种大师胶片味道"
        } else {
            cleanCuratorNote = String(clamped.curatorNote.prefix(32))
        }

        return MasterContactSheetResult(
            variants: Array(cleanVariants.prefix(3)),
            curatorNote: cleanCuratorNote
        ).clamped()
    }

    private static func defaultContactSheetFallbacks(baseRecipe: ColorRecipe) -> [MasterPrintVariant] {
        let baseStraighten = baseRecipe.clamped().geometry.straightenDegrees
        return [
            MasterPrintVariant(
                id: "v1_narrative",
                title: "境一 · 纪实胶片",
                subtitle: "克制干净，留住日常里的电影呼吸感",
                aspectBadge: "3:2",
                recipe: ColorRecipe(
                    styleName: "纪实胶片",
                    explanation: "绿调克制，色彩柔和耐看",
                    global: GlobalAdjustments(exposure: 0.0, contrast: 1.03, highlights: -0.10, shadows: 0.12),
                    film: FilmAdjustments(grainAmount: 0.11, grainSize: 1.02, halationAmount: 0.06, vignetteIntensity: 0.10, lutID: "fuji_classic_chrome", lutIntensity: 0.90),
                    geometry: GeometryAdjustments(straightenDegrees: baseStraighten, aspectRatio: .ratio3x2, cropCenterOffset: .zero, cropScale: 0.96)
                ).clamped()
            ),
            MasterPrintVariant(
                id: "v2_cinema",
                title: "境二 · 银幕宽画",
                subtitle: "宽银幕裁切，青橙光影拉开故事张力",
                aspectBadge: "2.39:1",
                recipe: ColorRecipe(
                    styleName: "银幕宽画",
                    explanation: "冷暖碰撞搭配柔光晕，氛围拉满",
                    global: GlobalAdjustments(exposure: -0.08, contrast: 1.05, highlights: -0.16, shadows: 0.08, temperatureDelta: -90),
                    film: FilmAdjustments(grainAmount: 0.15, grainSize: 1.08, halationAmount: 0.24, vignetteIntensity: 0.16, lutID: "cinestill_800t", lutIntensity: 0.92),
                    geometry: GeometryAdjustments(straightenDegrees: baseStraighten, aspectRatio: .ratio239x100, cropCenterOffset: .zero, cropScale: 0.90)
                ).clamped()
            ),
            MasterPrintVariant(
                id: "v3_gallery",
                title: "境三 · 银盐黑白",
                subtitle: "抽离杂色，只剩纯粹明暗与细腻颗粒",
                aspectBadge: "4:5",
                recipe: ColorRecipe(
                    styleName: "银盐黑白",
                    explanation: "经典黑白层次，隽永高级",
                    global: GlobalAdjustments(exposure: 0.02, contrast: 1.08, highlights: -0.08, shadows: 0.06),
                    film: FilmAdjustments(grainAmount: 0.18, grainSize: 1.05, halationAmount: 0.0, vignetteIntensity: 0.16, lutID: "leica_monochrom", lutIntensity: 1.0),
                    geometry: GeometryAdjustments(straightenDegrees: baseStraighten, aspectRatio: .ratio4x5, cropCenterOffset: .zero, cropScale: 0.88)
                ).clamped()
            )
        ]
    }

    private func normalizeFilmDNA(_ raw: FilmDNARecipe) -> FilmDNARecipe {
        var dna = raw.clamped()
        // Always mint a fresh UUID so repeated/similar AI extractions never collide on `id`
        // or overwrite another saved Film DNA stock in `FilmLUTEngine`'s global 3D LUT cache.
        let freshID = UUID().uuidString
        dna.id = freshID
        dna.lutID = "dna_\(freshID)"
        let trimmedName = dna.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty || PromptBuilder.containsBannedJargon(trimmedName) {
            dna.name = "私人电影卷"
        } else {
            dna.name = String(trimmedName.prefix(12))
        }

        let trimmedNote = dna.usageNote.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedNote.isEmpty || PromptBuilder.containsBannedJargon(trimmedNote) {
            dna.usageNote = "适合日常光影与人像"
        } else {
            dna.usageNote = String(trimmedNote.prefix(20))
        }
        return dna.clamped()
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
        userIntent: String? = nil,
        selectedSubject: UserSubjectSelection? = nil
    ) async throws -> DirectorDecision {
        try await runAnalysis(
            imageData: imageData,
            telemetry: telemetry,
            capabilities: capabilities,
            userIntent: userIntent,
            isVerificationPass: false,
            verificationRound: 0,
            selectedSubject: selectedSubject
        )
    }

    /// Executes a Verify-on-Align visual check after the user moves into the motion reticle
    /// sweet spot, verifying whether prior defects are truly resolved before locking in `"完美"`.
    public func verifyAlignment(
        imageData: Data,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        verificationRound: Int = 1,
        selectedSubject: UserSubjectSelection? = nil
    ) async throws -> DirectorDecision {
        try await runAnalysis(
            imageData: imageData,
            telemetry: telemetry,
            capabilities: capabilities,
            userIntent: nil,
            isVerificationPass: true,
            verificationRound: max(1, verificationRound),
            selectedSubject: selectedSubject
        )
    }

    private func runAnalysis(
        imageData: Data,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        userIntent: String?,
        isVerificationPass: Bool,
        verificationRound: Int,
        selectedSubject: UserSubjectSelection?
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
                isVerificationPass: isVerificationPass,
                selectedSubject: selectedSubject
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
