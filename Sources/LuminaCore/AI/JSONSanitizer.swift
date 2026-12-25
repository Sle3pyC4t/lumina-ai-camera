import Foundation

public enum JSONSanitizerError: Error, Sendable, Equatable, LocalizedError {
    case emptyInput
    case noJSONObjectFound
    case unbalancedBraces
    case invalidUTF8
    case invalidJSONObject(String)

    public var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "Input text is empty."
        case .noJSONObjectFound:
            return "No JSON object found in model output."
        case .unbalancedBraces:
            return "JSON object has unbalanced braces."
        case .invalidUTF8:
            return "Extracted JSON object is not valid UTF-8."
        case .invalidJSONObject(let detail):
            return "Extracted text is not a valid JSON object: \(detail)"
        }
    }
}

/// Resilient JSON object extractor designed for LLM outputs.
///
/// Strips UTF-8 BOM, accidental `<think>...</think>` blocks, markdown code fences
/// (```` ```json ... ``` ````), and surrounding commentary, then validates balanced
/// JSON object bounds while honoring JSON string literals and escape sequences.
public enum JSONSanitizer: Sendable {
    /// Extracts a validated top-level JSON object string (`{...}`) from raw model output.
    public static func extractJSONObjectString(from raw: String) throws -> String {
        let cleaned = stripThinkBlocks(from: stripBOMAndTrim(raw))
        guard !cleaned.isEmpty else {
            throw JSONSanitizerError.emptyInput
        }

        // First try fenced code block bodies if present (prefer ```json blocks).
        let fencedCandidates = extractFencedBlocks(from: cleaned)
        for block in fencedCandidates {
            if let valid = try? findFirstValidJSONObject(in: block) {
                return valid
            }
        }

        // Fall back to scanning the full cleaned output.
        return try findFirstValidJSONObject(in: cleaned)
    }

    /// Extracts validated UTF-8 JSON object `Data` from raw model output.
    public static func extractJSONObjectData(from raw: String) throws -> Data {
        let jsonString = try extractJSONObjectString(from: raw)
        guard let data = jsonString.data(using: .utf8) else {
            throw JSONSanitizerError.invalidUTF8
        }
        return data
    }

    /// Extracts and decodes a JSON object into the requested `Decodable` type.
    public static func decode<T: Decodable>(
        _ type: T.Type,
        from raw: String,
        decoder: JSONDecoder = JSONDecoder()
    ) throws -> T {
        let data = try extractJSONObjectData(from: raw)
        return try decoder.decode(T.self, from: data)
    }

    // MARK: - Internals

    private static func stripBOMAndTrim(_ input: String) -> String {
        var text = input
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripThinkBlocks(from input: String) -> String {
        // Removes any accidental <think>...</think> segments emitted into content.
        guard let regex = try? NSRegularExpression(
            pattern: "<think>[\\s\\S]*?</think>",
            options: [.caseInsensitive]
        ) else {
            return input
        }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        let stripped = regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: "")
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractFencedBlocks(from input: String) -> [String] {
        // Matches ```json ... ``` or ``` ... ``` blocks.
        guard let regex = try? NSRegularExpression(
            pattern: "```(?:[a-zA-Z0-9_-]+)?[ \\t]*\\r?\\n([\\s\\S]*?)```",
            options: []
        ) else {
            return []
        }

        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        let matches = regex.matches(in: input, options: [], range: range)
        var blocks: [String] = []
        blocks.reserveCapacity(matches.count)

        for match in matches where match.numberOfRanges >= 2 {
            if let bodyRange = Range(match.range(at: 1), in: input) {
                let body = String(input[bodyRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty {
                    blocks.append(body)
                }
            }
        }
        return blocks
    }

    private static func findFirstValidJSONObject(in text: String) throws -> String {
        // Fast path: the entire trimmed text is already a valid JSON object.
        if text.first == "{", text.last == "}", isValidJSONObject(text) {
            return text
        }

        var sawOpeningBrace = false
        var sawUnbalanced = false
        var lastParseError: String?

        var searchIndex = text.startIndex
        while searchIndex < text.endIndex {
            guard let openIndex = text[searchIndex...].firstIndex(of: "{") else {
                break
            }
            sawOpeningBrace = true

            if let closeIndex = matchingClosingBraceIndex(in: text, from: openIndex) {
                let candidate = String(text[openIndex...closeIndex])
                switch validateJSONObject(candidate) {
                case .success:
                    return candidate
                case .failure(let reason):
                    lastParseError = reason
                }
                searchIndex = text.index(after: openIndex)
            } else {
                sawUnbalanced = true
                searchIndex = text.index(after: openIndex)
            }
        }

        if let lastParseError {
            throw JSONSanitizerError.invalidJSONObject(lastParseError)
        }
        if sawUnbalanced {
            throw JSONSanitizerError.unbalancedBraces
        }
        if !sawOpeningBrace {
            throw JSONSanitizerError.noJSONObjectFound
        }
        throw JSONSanitizerError.noJSONObjectFound
    }

    private static func matchingClosingBraceIndex(
        in text: String,
        from openIndex: String.Index
    ) -> String.Index? {
        var depth = 0
        var inString = false
        var escaped = false

        var index = openIndex
        while index < text.endIndex {
            let char = text[index]
            if inString {
                if escaped {
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else if char == "\"" {
                    inString = false
                }
            } else {
                if char == "\"" {
                    inString = true
                } else if char == "{" {
                    depth += 1
                } else if char == "}" {
                    depth -= 1
                    if depth == 0 {
                        return index
                    }
                }
            }
            index = text.index(after: index)
        }
        return nil
    }

    private enum ValidationResult {
        case success
        case failure(String)
    }

    private static func isValidJSONObject(_ candidate: String) -> Bool {
        if case .success = validateJSONObject(candidate) {
            return true
        }
        return false
    }

    private static func validateJSONObject(_ candidate: String) -> ValidationResult {
        guard let data = candidate.data(using: .utf8) else {
            return .failure("Not valid UTF-8")
        }
        do {
            let parsed = try JSONSerialization.jsonObject(with: data, options: [])
            if parsed is [String: Any] {
                return .success
            }
            return .failure("Top-level JSON value is not an object")
        } catch {
            return .failure(error.localizedDescription)
        }
    }
}
