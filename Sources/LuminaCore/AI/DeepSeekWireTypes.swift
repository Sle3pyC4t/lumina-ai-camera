import Foundation

// MARK: - Thinking Configuration

/// DeepSeek V4.1 Flash reasoning control.
///
/// DeepSeek V4.1 Flash enables `thinking` by default; real-time viewfinder requests MUST
/// explicitly send `{"type": "disabled"}` to achieve sub-second latency, whereas darkroom
/// grading and burst selection can opt into `{"type": "enabled", "reasoning_effort": "low"}`.
public struct DeepSeekThinkingConfig: Codable, Sendable, Equatable {
    public enum ThinkingType: String, Codable, Sendable, Equatable {
        case enabled
        case disabled
    }

    public enum ReasoningEffort: String, Codable, Sendable, Equatable {
        case low
        case medium
        case high
    }

    public let type: ThinkingType
    public let reasoningEffort: ReasoningEffort?

    public init(type: ThinkingType, reasoningEffort: ReasoningEffort? = nil) {
        self.type = type
        self.reasoningEffort = type == .enabled ? reasoningEffort : nil
    }

    public static let disabled = DeepSeekThinkingConfig(type: .disabled, reasoningEffort: nil)

    public static func enabled(effort: ReasoningEffort = .low) -> DeepSeekThinkingConfig {
        DeepSeekThinkingConfig(type: .enabled, reasoningEffort: effort)
    }

    enum CodingKeys: String, CodingKey {
        case type
        case reasoningEffort = "reasoning_effort"
    }
}

// MARK: - Response Format

public struct DeepSeekResponseFormat: Codable, Sendable, Equatable {
    public let type: String

    public init(type: String) {
        self.type = type
    }

    public static let jsonObject = DeepSeekResponseFormat(type: "json_object")
}

// MARK: - Multimodal Message Parts

public enum ImageDetailLevel: String, Codable, Sendable, Equatable {
    case low
    case high
    case auto
}

public struct DeepSeekImageURL: Codable, Sendable, Equatable {
    public let url: String
    public let detail: ImageDetailLevel?

    public init(url: String, detail: ImageDetailLevel? = nil) {
        self.url = url
        self.detail = detail
    }
}

public enum DeepSeekContentPart: Codable, Sendable, Equatable {
    case text(String)
    case imageURL(DeepSeekImageURL)

    private enum CodingKeys: String, CodingKey {
        case type
        case text
        case imageURL = "image_url"
    }

    private enum PartType: String, Codable {
        case text
        case imageURL = "image_url"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let partType = try container.decode(PartType.self, forKey: .type)
        switch partType {
        case .text:
            let text = try container.decode(String.self, forKey: .text)
            self = .text(text)
        case .imageURL:
            let imageURL = try container.decode(DeepSeekImageURL.self, forKey: .imageURL)
            self = .imageURL(imageURL)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let value):
            try container.encode(PartType.text, forKey: .type)
            try container.encode(value, forKey: .text)
        case .imageURL(let imageURL):
            try container.encode(PartType.imageURL, forKey: .type)
            try container.encode(imageURL, forKey: .imageURL)
        }
    }
}

public enum DeepSeekMessageContent: Codable, Sendable, Equatable {
    case text(String)
    case parts([DeepSeekContentPart])

    public init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if let stringValue = try? single.decode(String.self) {
            self = .text(stringValue)
            return
        }
        if let partsValue = try? single.decode([DeepSeekContentPart].self) {
            self = .parts(partsValue)
            return
        }
        throw DecodingError.typeMismatch(
            DeepSeekMessageContent.self,
            DecodingError.Context(
                codingPath: decoder.codingPath,
                debugDescription: "Expected String or [DeepSeekContentPart] for message content."
            )
        )
    }

    public func encode(to encoder: Encoder) throws {
        var single = encoder.singleValueContainer()
        switch self {
        case .text(let value):
            try single.encode(value)
        case .parts(let parts):
            try single.encode(parts)
        }
    }
}

public enum DeepSeekRole: String, Codable, Sendable, Equatable {
    case system
    case user
    case assistant
}

public struct DeepSeekChatMessage: Codable, Sendable, Equatable {
    public let role: DeepSeekRole
    public let content: DeepSeekMessageContent

    public init(role: DeepSeekRole, content: DeepSeekMessageContent) {
        self.role = role
        self.content = content
    }

    public static func system(_ text: String) -> DeepSeekChatMessage {
        DeepSeekChatMessage(role: .system, content: .text(text))
    }

    public static func user(_ text: String) -> DeepSeekChatMessage {
        DeepSeekChatMessage(role: .user, content: .text(text))
    }

    public static func user(parts: [DeepSeekContentPart]) -> DeepSeekChatMessage {
        DeepSeekChatMessage(role: .user, content: .parts(parts))
    }

    public static func assistant(_ text: String) -> DeepSeekChatMessage {
        DeepSeekChatMessage(role: .assistant, content: .text(text))
    }
}

// MARK: - Chat Completions Request

public struct DeepSeekChatRequest: Codable, Sendable, Equatable {
    public let model: String
    public let messages: [DeepSeekChatMessage]
    public let thinking: DeepSeekThinkingConfig
    public let temperature: Double?
    public let maxTokens: Int
    public let responseFormat: DeepSeekResponseFormat
    public let stream: Bool?

    public init(
        model: String = DeepSeekConfiguration.defaultModel,
        messages: [DeepSeekChatMessage],
        thinking: DeepSeekThinkingConfig,
        temperature: Double? = nil,
        maxTokens: Int,
        responseFormat: DeepSeekResponseFormat = .jsonObject,
        stream: Bool? = nil
    ) {
        self.model = model
        self.messages = messages
        self.thinking = thinking
        // Per DeepSeek V4.1 Flash spec, omit temperature when thinking is enabled.
        self.temperature = thinking.type == .enabled ? nil : temperature
        self.maxTokens = maxTokens
        self.responseFormat = responseFormat
        self.stream = stream
    }

    enum CodingKeys: String, CodingKey {
        case model
        case messages
        case thinking
        case temperature
        case maxTokens = "max_tokens"
        case responseFormat = "response_format"
        case stream
    }
}

// MARK: - Chat Completions Response

public struct DeepSeekChatResponse: Codable, Sendable, Equatable {
    public struct Choice: Codable, Sendable, Equatable {
        public let index: Int
        public let message: ResponseMessage
        public let finishReason: String?

        public init(index: Int, message: ResponseMessage, finishReason: String? = nil) {
            self.index = index
            self.message = message
            self.finishReason = finishReason
        }

        enum CodingKeys: String, CodingKey {
            case index
            case message
            case finishReason = "finish_reason"
        }
    }

    public struct ResponseMessage: Codable, Sendable, Equatable {
        public let role: String?
        public let content: String?
        public let reasoningContent: String?

        public init(role: String? = "assistant", content: String?, reasoningContent: String? = nil) {
            self.role = role
            self.content = content
            self.reasoningContent = reasoningContent
        }

        enum CodingKeys: String, CodingKey {
            case role
            case content
            case reasoningContent = "reasoning_content"
        }
    }

    public struct CompletionTokensDetails: Codable, Sendable, Equatable {
        public let reasoningTokens: Int?

        public init(reasoningTokens: Int? = nil) {
            self.reasoningTokens = reasoningTokens
        }

        enum CodingKeys: String, CodingKey {
            case reasoningTokens = "reasoning_tokens"
        }
    }

    public struct Usage: Codable, Sendable, Equatable {
        public let promptTokens: Int?
        public let completionTokens: Int?
        public let totalTokens: Int?
        public let promptCacheHitTokens: Int?
        public let promptCacheMissTokens: Int?
        public let completionTokensDetails: CompletionTokensDetails?

        public init(
            promptTokens: Int? = nil,
            completionTokens: Int? = nil,
            totalTokens: Int? = nil,
            promptCacheHitTokens: Int? = nil,
            promptCacheMissTokens: Int? = nil,
            completionTokensDetails: CompletionTokensDetails? = nil
        ) {
            self.promptTokens = promptTokens
            self.completionTokens = completionTokens
            self.totalTokens = totalTokens
            self.promptCacheHitTokens = promptCacheHitTokens
            self.promptCacheMissTokens = promptCacheMissTokens
            self.completionTokensDetails = completionTokensDetails
        }

        enum CodingKeys: String, CodingKey {
            case promptTokens = "prompt_tokens"
            case completionTokens = "completion_tokens"
            case totalTokens = "total_tokens"
            case promptCacheHitTokens = "prompt_cache_hit_tokens"
            case promptCacheMissTokens = "prompt_cache_miss_tokens"
            case completionTokensDetails = "completion_tokens_details"
        }
    }

    public let id: String?
    public let object: String?
    public let created: Int?
    public let model: String?
    public let choices: [Choice]
    public let usage: Usage?

    public init(
        id: String? = nil,
        object: String? = nil,
        created: Int? = nil,
        model: String? = nil,
        choices: [Choice],
        usage: Usage? = nil
    ) {
        self.id = id
        self.object = object
        self.created = created
        self.model = model
        self.choices = choices
        self.usage = usage
    }
}

// MARK: - API Error Envelope

public struct DeepSeekAPIErrorEnvelope: Codable, Sendable, Equatable {
    public struct APIErrorBody: Codable, Sendable, Equatable {
        public let message: String?
        public let type: String?
        public let code: String?

        public init(message: String? = nil, type: String? = nil, code: String? = nil) {
            self.message = message
            self.type = type
            self.code = code
        }

        enum CodingKeys: String, CodingKey {
            case message
            case type
            case code
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.message = try container.decodeIfPresent(String.self, forKey: .message)
            self.type = try container.decodeIfPresent(String.self, forKey: .type)
            if let strCode = try? container.decodeIfPresent(String.self, forKey: .code) {
                self.code = strCode
            } else if let intCode = try? container.decodeIfPresent(Int.self, forKey: .code) {
                self.code = String(intCode)
            } else {
                self.code = nil
            }
        }
    }

    public let error: APIErrorBody?

    public init(error: APIErrorBody?) {
        self.error = error
    }
}

// MARK: - Client Configuration

public struct DeepSeekConfiguration: Sendable, Equatable {
    public static let defaultBaseURL = URL(string: "https://api.deepseek.com")!
    public static let defaultModel = "deepseek-flash"
    public static let chatCompletionsPath = "chat/completions"

    public var baseURL: URL
    public var model: String
    public var directorTimeout: TimeInterval
    public var darkroomTimeout: TimeInterval
    public var burstTimeout: TimeInterval
    public var connectionTestTimeout: TimeInterval
    public var darkroomReasoningEffort: DeepSeekThinkingConfig.ReasoningEffort

    public init(
        baseURL: URL = DeepSeekConfiguration.defaultBaseURL,
        model: String = DeepSeekConfiguration.defaultModel,
        directorTimeout: TimeInterval = 12.0,
        darkroomTimeout: TimeInterval = 25.0,
        burstTimeout: TimeInterval = 25.0,
        connectionTestTimeout: TimeInterval = 10.0,
        darkroomReasoningEffort: DeepSeekThinkingConfig.ReasoningEffort = .low
    ) {
        self.baseURL = baseURL
        self.model = model
        self.directorTimeout = max(1.0, directorTimeout)
        self.darkroomTimeout = max(1.0, darkroomTimeout)
        self.burstTimeout = max(1.0, burstTimeout)
        self.connectionTestTimeout = max(1.0, connectionTestTimeout)
        self.darkroomReasoningEffort = darkroomReasoningEffort
    }

    /// Resolves the full `/chat/completions` endpoint URL while preserving any version prefix
    /// (e.g., `https://api.deepseek.com` -> `https://api.deepseek.com/chat/completions`,
    /// `https://proxy.example.com/v1/` -> `https://proxy.example.com/v1/chat/completions`).
    public func chatCompletionsURL() throws -> URL {
        guard let scheme = baseURL.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            throw DeepSeekError.invalidBaseURL(baseURL.absoluteString)
        }
        guard baseURL.host != nil else {
            throw DeepSeekError.invalidBaseURL(baseURL.absoluteString)
        }

        let normalizedPath = baseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if normalizedPath == "chat/completions" || normalizedPath.hasSuffix("/chat/completions") {
            return baseURL
        }
        return baseURL.appendingPathComponent("chat").appendingPathComponent("completions")
    }
}

// MARK: - Structured Errors

public enum DeepSeekError: Error, Sendable, Equatable, LocalizedError {
    case missingAPIKey
    case invalidBaseURL(String)
    case invalidRequest(String)
    case imageEncodingFailed(String)
    case cancelled
    case timeout
    case networkError(String)
    case unauthorized(message: String?)
    case forbidden(message: String?)
    case rateLimited(retryAfterSeconds: Double?, message: String?)
    case serverError(statusCode: Int, message: String?)
    case httpError(statusCode: Int, message: String?)
    case emptyResponse
    case invalidJSON(rawContent: String, reason: String)
    case decodingFailed(rawContent: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "DeepSeek API key is missing. Configure an API key in Settings."
        case .invalidBaseURL(let url):
            return "Invalid DeepSeek API base URL: \(url)"
        case .invalidRequest(let reason):
            return "Invalid DeepSeek request: \(reason)"
        case .imageEncodingFailed(let reason):
            return "Failed to encode image for DeepSeek: \(reason)"
        case .cancelled:
            return "DeepSeek request was cancelled."
        case .timeout:
            return "DeepSeek request timed out."
        case .networkError(let reason):
            return "Network error communicating with DeepSeek: \(reason)"
        case .unauthorized(let message):
            return "DeepSeek authentication failed (401)\(message.map { ": \($0)" } ?? "." )"
        case .forbidden(let message):
            return "DeepSeek access forbidden (403)\(message.map { ": \($0)" } ?? "." )"
        case .rateLimited(let retryAfter, let message):
            let retryText = retryAfter.map { " Retry after \(Int($0.rounded()))s." } ?? ""
            let detail = message.map { " \($0)" } ?? ""
            return "DeepSeek rate limit exceeded (429).\(retryText)\(detail)"
        case .serverError(let statusCode, let message):
            return "DeepSeek server error (\(statusCode))\(message.map { ": \($0)" } ?? "." )"
        case .httpError(let statusCode, let message):
            return "DeepSeek HTTP error (\(statusCode))\(message.map { ": \($0)" } ?? "." )"
        case .emptyResponse:
            return "DeepSeek returned an empty response."
        case .invalidJSON(_, let reason):
            return "DeepSeek returned malformed JSON: \(reason)"
        case .decodingFailed(_, let reason):
            return "Failed to decode DeepSeek JSON payload: \(reason)"
        }
    }
}
