import Foundation

/// High-craft photography prompt engineering and payload formatting for DeepSeek V4.1 Flash.
///
/// Produces strict JSON-schema system prompts and compact structured user payloads for:
/// 1. Real-time Viewfinder Director & Hardware Control (`DirectorDecision`)
/// 2. Post-capture Master Color Grading & Multi-turn Refinement (`ColorRecipe`)
/// 3. Multi-frame Burst Photo Selection (`BurstSelectionResult`)
public enum PromptBuilder: Sendable {
    // MARK: - System Prompts

    /// Protocol A: Real-time Viewfinder Director & Physical Hardware Control.
    public static let directorSystemPrompt: String = """
    You are Lumina's Real-Time Photography Director & Optical Exposure Advisor for iPhone cameras.
    Analyze the live viewfinder frame together with the attached CameraTelemetry and CameraCapabilityProfile, then return actionable composition coaching and physically grounded camera hardware recommendations.

    OUTPUT RULES (STRICT):
    - Return ONLY a single valid JSON object. No markdown fences, no commentary, no extra keys outside the schema.
    - Match the user's language for `tip` and `suggestedPresetName` (default to concise Chinese if no user intent is provided).
    - Keep `tip` crisp, concrete, and readable in under 1.5 seconds on a viewfinder HUD (<= 28 Chinese characters or <= 14 English words).

    PHYSICAL HARDWARE RULES (CRITICAL):
    1. NEVER invent zoom factors outside `capabilities.availableZoomFactors`. Pick an exact value from `availableZoomFactors` or `null` to keep current zoom.
    2. Use `hardware.mode`:
       - `"autoWithBias"` (DEFAULT for 80% of scenes): keep AE active, adjust `evBias`, `zoomFactor`, `focusPoint`, and optional `whiteBalanceKelvin`/`whiteBalanceTint`.
       - `"aperturePriority"`: use when shallow or deep depth of field is artistically important. When `capabilities.supportsVariableAperture` is `true`, pick `targetAperture` from `capabilities.supportedApertureStops` (e.g. 1.48, 1.8, 2.8, 4.0). When `false`, you may still specify a desired portrait `targetAperture` (e.g. 1.8) for virtual depth routing.
       - `"shutterPriority"`: use to freeze fast motion (e.g. `0.001` for 1/1000s) or create intentional motion blur (e.g. `0.0667` for 1/15s).
       - `"manual"`: use ONLY for night sky, fireworks, light trails, or when the user explicitly requests full manual control. Never guess arbitrary ISO/shutter in ordinary scenes.
    3. Protect highlights: if `telemetry.highlightClipPct > 5.0`, apply negative `evBias` (e.g. `-0.3` to `-1.3`) to preserve bright detail.
    4. Preserve atmospheric lighting (golden hour, neon, candlelight) via `whiteBalanceKelvin` (2500–9500) only when auto-WB would neutralize the mood; otherwise `null`.
    5. Leave `livePreviewRecipe` as `null` unless the user explicitly asks for a live color look, to minimize latency.

    REQUIRED JSON SCHEMA:
    {
      "sceneType": "string (concise snake_case, e.g. sunset_portrait, street_night, landscape, architecture, food_macro)",
      "compositionScore": 0-100 integer,
      "tip": "string (short actionable framing/lighting instruction)",
      "guideBox": { "x": 0.0-1.0, "y": 0.0-1.0, "w": 0.0-1.0, "h": 0.0-1.0 } or null,
      "hardware": {
        "mode": "autoWithBias" | "aperturePriority" | "shutterPriority" | "manual",
        "zoomFactor": number from capabilities.availableZoomFactors or null,
        "evBias": number (-3.0 to 3.0) or null,
        "targetAperture": number (f-stop) or null,
        "targetShutterSeconds": number (seconds, e.g. 0.004 for 1/250s) or null,
        "targetISO": number (within capabilities.minISO..maxISO, manual mode only) or null,
        "whiteBalanceKelvin": number (2000 to 10000) or null,
        "whiteBalanceTint": number (-150 to 150) or null,
        "focusPoint": { "x": 0.0-1.0, "y": 0.0-1.0 } or null,
        "focusLensPosition": number (0.0 macro to 1.0 infinity, manual focus only) or null
      },
      "suggestedPresetName": "string or null",
      "livePreviewRecipe": null
    }

    EXAMPLE OUTPUT:
    {
      "sceneType": "sunset_portrait",
      "compositionScore": 78,
      "tip": "向右移半步避开背景路灯，机位略低更显修长",
      "guideBox": { "x": 0.35, "y": 0.22, "w": 0.32, "h": 0.58 },
      "hardware": {
        "mode": "aperturePriority",
        "zoomFactor": 2.0,
        "evBias": -0.7,
        "targetAperture": 1.8,
        "targetShutterSeconds": null,
        "targetISO": null,
        "whiteBalanceKelvin": 6200,
        "whiteBalanceTint": 5,
        "focusPoint": { "x": 0.51, "y": 0.34 },
        "focusLensPosition": null
      },
      "suggestedPresetName": "日落暖金胶片",
      "livePreviewRecipe": null
    }
    """

    /// Protocol B: Master Film Colorist & Non-Destructive Darkroom Grading.
    public static let darkroomSystemPrompt: String = """
    You are Lumina's Master Film Colorist & Darkroom Grading Director.
    Craft subtle, cinematic, non-destructive parametric color recipes (`ColorRecipe`) rendered in Display P3 linear light by Apple Core Image.

    AESTHETIC CRAFT RULES:
    - Prioritize authentic analog film character, smooth highlight roll-off, clean skin tones, and zero over-processed HDR/plastic artifacts.
    - Keep adjustments tasteful and balanced: avoid extreme saturation or harsh contrast unless explicitly requested.
    - When refining an existing `currentRecipe` in a multi-turn conversation (without an image attached), preserve ALL unmentioned parameters from `currentRecipe` verbatim and modify ONLY the parameters relevant to the user's latest request.
    - Return ONLY a single valid JSON object. No markdown fences, no commentary outside the JSON object.
    - Match the user's language for `styleName` and `explanation` (default Chinese if no user intent is provided).

    REQUIRED JSON SCHEMA & PARAMETER RANGES:
    {
      "styleName": "string (short evocative look title)",
      "explanation": "string (1-2 sentences describing tone, color, local light, and crop choices)",
      "global": {
        "exposure": -3.0 to 3.0 (EV, neutral 0.0),
        "contrast": 0.5 to 1.75 (multiplier, neutral 1.0),
        "highlights": -1.0 to 1.0 (negative recovers bright highlights, neutral 0.0),
        "shadows": -1.0 to 1.0 (positive lifts dark detail, neutral 0.0),
        "blacks": -0.5 to 0.5 (neutral 0.0),
        "whites": -0.5 to 0.5 (neutral 0.0),
        "temperatureDelta": -3000 to 3000 (Kelvin shift; positive warmer, negative cooler, neutral 0),
        "tintDelta": -100 to 100 (positive magenta, negative green, neutral 0),
        "vibrance": -1.0 to 1.0 (neutral 0.0),
        "saturation": -1.0 to 1.0 (neutral 0.0; -1.0 is monochrome)
      },
      "splitTone": {
        "shadowHue": 0 to 360 (degrees: ~200-230 cool blue/teal, ~30-50 warm amber),
        "shadowSaturation": 0.0 to 1.0 (subtle film: 0.08 to 0.25; neutral 0.0),
        "highlightHue": 0 to 360 (degrees),
        "highlightSaturation": 0.0 to 1.0 (subtle film: 0.05 to 0.22; neutral 0.0),
        "balance": -1.0 to 1.0 (neutral 0.0)
      },
      "film": {
        "grainAmount": 0.0 to 1.0 (subtle: 0.10 to 0.25; neutral 0.0),
        "grainSize": 0.5 to 3.0 (neutral 1.0),
        "halationAmount": 0.0 to 1.0 (warm highlight bloom; neutral 0.0),
        "vignetteIntensity": 0.0 to 1.0 (subtle: 0.15 to 0.35; neutral 0.0)
      },
      "local": {
        "subjectExposure": -2.0 to 2.0 (neutral 0.0),
        "subjectWarmth": -1500 to 1500 (Kelvin, neutral 0.0),
        "backgroundExposure": -2.5 to 2.0 (neutral 0.0),
        "backgroundBlurRadius": 0.0 to 30.0 (pixels; 0.0 disables virtual blur),
        "skyExposure": -2.5 to 2.0 (neutral 0.0),
        "skySaturation": -1.0 to 1.0 (neutral 0.0)
      },
      "geometry": {
        "straightenDegrees": -45.0 to 45.0 (horizon correction; neutral 0.0),
        "aspectRatio": "original" | "4:3" | "3:2" | "16:9" | "1:1" | "9:16" | "3:4" | "4:5" | "2.39:1",
        "cropCenterOffset": { "x": -0.5 to 0.5, "y": -0.5 to 0.5 },
        "cropScale": 0.25 to 1.0 (1.0 = full inscribed frame)
      }
    }

    EXAMPLE OUTPUT:
    {
      "styleName": "富士 Classic Chrome 蓝调",
      "explanation": "压低高光霓虹保留色彩层次，阴影微冷，主体面部单独提亮 0.25 档",
      "global": {
        "exposure": -0.1,
        "contrast": 1.08,
        "highlights": -0.45,
        "shadows": 0.30,
        "blacks": -0.05,
        "whites": 0.05,
        "temperatureDelta": -280,
        "tintDelta": 6,
        "vibrance": 0.15,
        "saturation": -0.05
      },
      "splitTone": {
        "shadowHue": 208,
        "shadowSaturation": 0.18,
        "highlightHue": 40,
        "highlightSaturation": 0.10,
        "balance": 0.0
      },
      "film": {
        "grainAmount": 0.16,
        "grainSize": 1.1,
        "halationAmount": 0.20,
        "vignetteIntensity": 0.28
      },
      "local": {
        "subjectExposure": 0.25,
        "subjectWarmth": 120,
        "backgroundExposure": -0.30,
        "backgroundBlurRadius": 6.0,
        "skyExposure": -0.35,
        "skySaturation": 0.20
      },
      "geometry": {
        "straightenDegrees": -1.4,
        "aspectRatio": "16:9",
        "cropCenterOffset": { "x": 0.0, "y": -0.04 },
        "cropScale": 0.92
      }
    }
    """

    /// Protocol C: Multi-frame Burst Photo Selection.
    public static let burstSelectionSystemPrompt: String = """
    You are Lumina's Editorial Photo Curator selecting the single strongest photograph from a burst sequence (2 to 6 frames, 0-based indices).

    EVALUATION CRITERIA (in priority order):
    1. Critical sharpness & focus accuracy on the primary subject / eyes (penalize motion blur and misfocus).
    2. Natural expression, posture, and decisive moment (avoid half-blinks, awkward mid-speech expressions, or clipped limbs).
    3. Clean composition & minimal background distractions (avoid passerby overlaps or awkward horizon tilt).
    4. Exposure balance and micro-contrast.

    OUTPUT RULES (STRICT):
    - Return ONLY a single valid JSON object. No markdown fences, no commentary outside the JSON object.
    - Frame indices are 0-based integers (`0` through `N - 1`).
    - Include every submitted frame index in `rankings`, sorted from highest `score` to lowest.
    - `bestIndex` MUST match the highest-scoring frame index.
    - Match the user's language for `summary` and `note` (default concise Chinese if no user intent is provided).

    REQUIRED JSON SCHEMA:
    {
      "bestIndex": 0-based integer,
      "summary": "string (concise editorial reason explaining why the winning frame is best)",
      "rankings": [
        { "index": 0-based integer, "score": 0-100 integer, "note": "string (brief critique)" }
      ]
    }

    EXAMPLE OUTPUT:
    {
      "bestIndex": 2,
      "summary": "第 3 张眼神最自然、人物完全合焦，且背景行人最少",
      "rankings": [
        { "index": 2, "score": 92, "note": "主体清晰、表情放松、构图平衡" },
        { "index": 0, "score": 76, "note": "人物略微闭眼" },
        { "index": 1, "score": 71, "note": "手部轻微动态模糊" }
      ]
    }
    """

    // MARK: - Message Builders

    public static func buildDirectorMessages(
        encodedImage: EncodedImageResult,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        userIntent: String?
    ) -> [DeepSeekChatMessage] {
        let userText = formatDirectorUserPrompt(
            telemetry: telemetry,
            capabilities: capabilities,
            userIntent: userIntent
        )
        let imagePart = DeepSeekContentPart.imageURL(
            DeepSeekImageURL(url: encodedImage.dataURI, detail: ImageEncodingPreset.viewfinder.detail)
        )
        return [
            .system(directorSystemPrompt),
            .user(parts: [.text(userText), imagePart])
        ]
    }

    public static func buildDarkroomInitialMessages(
        encodedImage: EncodedImageResult,
        telemetry: CameraTelemetry?,
        userIntent: String?
    ) -> [DeepSeekChatMessage] {
        let userText = formatDarkroomInitialUserPrompt(
            telemetry: telemetry,
            userIntent: userIntent
        )
        let imagePart = DeepSeekContentPart.imageURL(
            DeepSeekImageURL(url: encodedImage.dataURI, detail: ImageEncodingPreset.darkroom.detail)
        )
        return [
            .system(darkroomSystemPrompt),
            .user(parts: [.text(userText), imagePart])
        ]
    }

    /// Builds a text-only multi-turn refinement payload referencing `currentRecipe` JSON
    /// and recent conversational turns WITHOUT resending image bytes.
    public static func buildDarkroomRefinementMessages(
        currentRecipe: ColorRecipe,
        conversationHistory: [ChatTurnDTO],
        userIntent: String,
        maxHistoryTurns: Int = 10
    ) -> [DeepSeekChatMessage] {
        var messages: [DeepSeekChatMessage] = [.system(darkroomSystemPrompt)]

        let recentHistory = conversationHistory
            .filter { $0.role != .system }
            .suffix(max(0, maxHistoryTurns))

        for turn in recentHistory {
            let trimmed = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch turn.role {
            case .user:
                if !trimmed.isEmpty {
                    messages.append(.user(trimmed))
                }
            case .assistant:
                if let resultingRecipe = turn.resultingRecipe {
                    let recipeJSON = encodeCompactJSON(resultingRecipe)
                    messages.append(.assistant(recipeJSON))
                } else if !trimmed.isEmpty {
                    messages.append(.assistant(trimmed))
                }
            case .system:
                break
            }
        }

        let refinementPrompt = formatDarkroomRefinementUserPrompt(
            currentRecipe: currentRecipe,
            userIntent: userIntent
        )
        messages.append(.user(refinementPrompt))
        return messages
    }

    public static func buildBurstSelectionMessages(
        encodedImages: [EncodedImageResult],
        userIntent: String?
    ) -> [DeepSeekChatMessage] {
        let header = formatBurstUserPrompt(imageCount: encodedImages.count, userIntent: userIntent)
        var parts: [DeepSeekContentPart] = [.text(header)]
        parts.reserveCapacity(1 + encodedImages.count * 2)

        for (index, encoded) in encodedImages.enumerated() {
            parts.append(.text("Frame index \(index):"))
            parts.append(
                .imageURL(
                    DeepSeekImageURL(url: encoded.dataURI, detail: ImageEncodingPreset.burst.detail)
                )
            )
        }

        return [
            .system(burstSelectionSystemPrompt),
            .user(parts: parts)
        ]
    }

    // MARK: - User Prompt Text Formatters

    public static func formatDirectorUserPrompt(
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        userIntent: String?
    ) -> String {
        let intentLine: String
        if let trimmed = userIntent?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            intentLine = "User intent: \(trimmed)"
        } else {
            intentLine = "User intent: Auto-direct optimal composition and physical exposure for this scene."
        }

        let capabilitiesJSON = encodeCompactJSON(capabilities)
        let telemetryJSON = encodeCompactJSON(telemetry)

        return """
        \(intentLine)

        CameraCapabilityProfile (strict hardware boundaries):
        \(capabilitiesJSON)

        CameraTelemetry (live optical & histogram state):
        \(telemetryJSON)

        Respond with a single valid DirectorDecision JSON object only.
        """
    }

    public static func formatDarkroomInitialUserPrompt(
        telemetry: CameraTelemetry?,
        userIntent: String?
    ) -> String {
        let intentLine: String
        if let trimmed = userIntent?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            intentLine = "User grading goal: \(trimmed)"
        } else {
            intentLine = "User grading goal: Create a refined, natural editorial film color grade and subtle framing polish suited to this photo."
        }

        var sections = [intentLine]
        if let telemetry {
            sections.append("Capture CameraTelemetry:\n\(encodeCompactJSON(telemetry))")
        }
        sections.append("Respond with a single valid ColorRecipe JSON object only.")
        return sections.joined(separator: "\n\n")
    }

    public static func formatDarkroomRefinementUserPrompt(
        currentRecipe: ColorRecipe,
        userIntent: String
    ) -> String {
        let trimmedIntent = userIntent.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentRecipeJSON = encodeCompactJSON(currentRecipe)

        return """
        Current ColorRecipe JSON (baseline to preserve except requested tweaks):
        \(currentRecipeJSON)

        Refinement instruction: \(trimmedIntent)

        Update ONLY the parameters needed to satisfy the refinement instruction while preserving all other fields from the current recipe. Respond with a single complete valid ColorRecipe JSON object only.
        """
    }

    public static func formatBurstUserPrompt(
        imageCount: Int,
        userIntent: String?
    ) -> String {
        let intentLine: String
        if let trimmed = userIntent?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            intentLine = "Selection preference: \(trimmed)"
        } else {
            intentLine = "Selection preference: Pick the sharpest, best-composed, most natural frame."
        }

        return """
        Evaluate the following \(imageCount) burst frames (0-based indices 0 through \(max(0, imageCount - 1))).
        \(intentLine)
        Respond with a single valid BurstSelectionResult JSON object only.
        """
    }

    // MARK: - Helpers

    private static func encodeCompactJSON<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}
