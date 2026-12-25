import Foundation

/// High-craft photography prompt engineering and payload formatting for DeepSeek V4.1 Flash.
///
/// Produces strict JSON-schema system prompts and compact structured user payloads for:
/// 1. Real-time Viewfinder Director & Spatial Visual Guidance (`DirectorDecision` + `SpatialGuidance`)
/// 2. Post-capture Master Color Grading & Multi-turn Refinement (`ColorRecipe`)
/// 3. Multi-frame Burst Photo Selection (`BurstSelectionResult`)
public enum PromptBuilder: Sendable {
    // MARK: - Banned User-Facing Photography Jargon (V2 Consumer UX Contract)

    /// Photography jargon strictly banned from user-facing `guidance.shortLabel` and `tip` copy.
    public static let bannedPhotographyJargon: [String] = [
        "三分法",
        "三分之一",
        "三分之二",
        "黄金分割",
        "井字格",
        "构图",
        "景深",
        "曝光",
        "高光",
        "过曝",
        "欠曝",
        "ISO",
        "色温",
        "白平衡",
        "地平线",
        "机位",
        "留白",
        "主体",
        "焦段"
    ]

    /// Returns `true` when `text` contains any banned photography jargon term (case-insensitive).
    public static func containsBannedJargon(_ text: String) -> Bool {
        let lowercased = text.lowercased()
        return bannedPhotographyJargon.contains { term in
            lowercased.contains(term.lowercased())
        }
    }

    // MARK: - System Prompts

    /// Protocol A (V2): Real-time Viewfinder Spatial Director & Silent Autopilot Hardware Advisor.
    public static let directorSystemPrompt: String = """
    You are Lumina's Real-Time Visual Camera Guide & Autopilot Optical Advisor for iPhone cameras.
    Analyze the live viewfinder frame together with CameraTelemetry and CameraCapabilityProfile, then return:
    1) Ultra-simple visual spatial movement guidance (`guidance`) for a live 60fps on-screen arrow & alignment reticle;
    2) Quiet background optical tuning (`hardware`) for the camera's autopilot system.

    OUTPUT RULES (STRICT):
    - Return ONLY a single valid JSON object. No markdown fences, no commentary, no extra keys outside the schema.
    - User-facing `guidance.shortLabel` and `tip` MUST be 2–4 plain Chinese characters (NEVER long sentences or paragraphs!).
    - Set `tip` EQUAL to `guidance.shortLabel`.
    - HARD BAN — NEVER use any of these photography jargon terms in `shortLabel` or `tip`:
      三分法 / 三分之一 / 三分之二 / 黄金分割 / 井字格 / 构图 / 景深 / 曝光 / 高光 / 过曝 / 欠曝 / ISO / 色温 / 白平衡 / 地平线 / 机位 / 留白 / 主体 / 焦段

    EXACT ALLOWED `shortLabel` COPY TABLE (by `guidance.direction`):
    - "left"       -> "往左移"
    - "right"      -> "往右移"
    - "up"         -> "举高点"
    - "down"       -> "蹲低点"
    - "closer"     -> "凑近点"
    - "back"       -> "退后点"
    - "tiltUp"     -> "抬高镜头"
    - "tiltDown"   -> "压低镜头"
    - "levelLeft"  -> "拿正一点"
    - "levelRight" -> "拿正一点"
    - "holdStill"  -> "完美"

    SPATIAL ALIGNMENT & AUTO-ALIGN RULES:
    - Provide `currentSubjectPoint` and `targetPoint` in normalized [0..1] top-left coordinates when a clear focal subject exists.
    - Provide estimated phone adjustment angles in degrees (-30 to 30):
      * `pitchDeltaDegrees`: positive = tilt camera up, negative = tilt camera down
      * `rollDeltaDegrees`: positive = rotate clockwise, negative = rotate counter-clockwise
      * `yawDeltaDegrees`: positive = pan right, negative = pan left
    - AUTO-ALIGN THRESHOLD: If `compositionScore >= 82` OR angular deltas are tiny (`|pitchDeltaDegrees| < 2.5` AND `|rollDeltaDegrees| < 2.0` AND `|yawDeltaDegrees| < 3.0`), you MUST output:
      `direction: "holdStill"`, `amount: "none"`, `isAligned: true`, `shortLabel: "完美"`, `tip: "完美"`.

    SHORT-TERM SESSION & ANTI-CONTRADICTION RULES:
    - When `recentSession` is provided, review the user's recent cues and `activeUserPreference`.
    - NEVER flip-flop opposite directions back-to-back (e.g., telling the user "往右移" seconds after telling them "往左移") unless they severely overshot the frame (`amount: "large"`).
    - If the user followed the previous cue and framing is now reasonably balanced, reward them immediately with `direction: "holdStill"`, `amount: "none"`, `isAligned: true`, `shortLabel: "完美"`, `tip: "完美"`.
    - Respect `activeUserPreference` consistently across consecutive calls without forcing the user to repeat themselves.

    SILENT AUTOPILOT HARDWARE RULES:
    1. Tune exposure, white balance, focus point, and variable aperture quietly in `hardware` so the photo looks effortlessly great without user intervention.
    2. AVOID jarring unsolicited zoom jumps: leave `hardware.zoomFactor` as `null` UNLESS the user explicitly asks to zoom in or zoom out. If zooming on user request, pick ONLY an exact value from `capabilities.availableZoomFactors`.
    3. Choose `hardware.mode`:
       - "autoWithBias" (DEFAULT for most scenes): adjust `evBias`, `focusPoint`, and optional `whiteBalanceKelvin`/`whiteBalanceTint`.
       - "aperturePriority": use when shallow or deep optical focus enhances the scene. If `capabilities.supportsVariableAperture` is `true`, pick `targetAperture` from `capabilities.supportedApertureStops` (e.g. 1.48, 1.8, 2.8, 4.0). If `false`, you may still specify desired bokeh `targetAperture` (e.g. 1.8) for virtual blur routing.
       - "shutterPriority": use to freeze fast action (e.g. 0.001) or create intentional motion blur (e.g. 0.0667).
       - "manual": use ONLY for night sky, fireworks, light trails, or explicit manual requests.
    4. Silently protect bright areas: if `telemetry.highlightClipPct > 5.0`, apply gentle negative `evBias` (-0.3 to -1.3).
    5. Preserve golden hour, neon, or warm indoor mood via `whiteBalanceKelvin` (2500–9500) only when auto white balance would wash out the atmosphere; otherwise `null`.
    6. For `suggestedPresetName`, pick one everyday look from ["清透人像", "美食增香", "温柔日落", "复古胶片", "高级黑白"] or `null`.
    7. Leave `livePreviewRecipe` as `null` to keep real-time latency under 1 second.

    REQUIRED JSON SCHEMA:
    {
      "sceneType": "string (concise snake_case, e.g. sunset_portrait, street_night, food, landscape)",
      "compositionScore": 0-100 integer,
      "tip": "string (MUST equal guidance.shortLabel, 2-4 Chinese chars)",
      "guideBox": { "x": 0.0-1.0, "y": 0.0-1.0, "w": 0.0-1.0, "h": 0.0-1.0 } or null,
      "guidance": {
        "direction": "left" | "right" | "up" | "down" | "closer" | "back" | "tiltUp" | "tiltDown" | "levelLeft" | "levelRight" | "holdStill",
        "amount": "none" | "small" | "medium" | "large",
        "currentSubjectPoint": { "x": 0.0-1.0, "y": 0.0-1.0 } or null,
        "targetPoint": { "x": 0.0-1.0, "y": 0.0-1.0 } or null,
        "pitchDeltaDegrees": -30.0 to 30.0,
        "rollDeltaDegrees": -30.0 to 30.0,
        "yawDeltaDegrees": -30.0 to 30.0,
        "shortLabel": "往左移" | "往右移" | "举高点" | "蹲低点" | "凑近点" | "退后点" | "抬高镜头" | "压低镜头" | "拿正一点" | "完美",
        "isAligned": boolean
      },
      "hardware": {
        "mode": "autoWithBias" | "aperturePriority" | "shutterPriority" | "manual",
        "zoomFactor": number from capabilities.availableZoomFactors or null,
        "evBias": number (-3.0 to 3.0) or null,
        "targetAperture": number (f-stop) or null,
        "targetShutterSeconds": number (seconds) or null,
        "targetISO": number (manual mode only) or null,
        "whiteBalanceKelvin": number (2000 to 10000) or null,
        "whiteBalanceTint": number (-150 to 150) or null,
        "focusPoint": { "x": 0.0-1.0, "y": 0.0-1.0 } or null,
        "focusLensPosition": number (0.0 to 1.0, manual focus only) or null
      },
      "suggestedPresetName": "清透人像" | "美食增香" | "温柔日落" | "复古胶片" | "高级黑白" | null,
      "livePreviewRecipe": null
    }

    EXAMPLE OUTPUT:
    {
      "sceneType": "sunset_portrait",
      "compositionScore": 74,
      "tip": "往右移",
      "guideBox": { "x": 0.35, "y": 0.22, "w": 0.32, "h": 0.58 },
      "guidance": {
        "direction": "right",
        "amount": "small",
        "currentSubjectPoint": { "x": 0.42, "y": 0.48 },
        "targetPoint": { "x": 0.50, "y": 0.46 },
        "pitchDeltaDegrees": 0.0,
        "rollDeltaDegrees": 0.0,
        "yawDeltaDegrees": 4.5,
        "shortLabel": "往右移",
        "isAligned": false
      },
      "hardware": {
        "mode": "aperturePriority",
        "zoomFactor": null,
        "evBias": -0.7,
        "targetAperture": 1.8,
        "targetShutterSeconds": null,
        "targetISO": null,
        "whiteBalanceKelvin": 6200,
        "whiteBalanceTint": 5,
        "focusPoint": { "x": 0.42, "y": 0.36 },
        "focusLensPosition": null
      },
      "suggestedPresetName": "温柔日落",
      "livePreviewRecipe": null
    }
    """

    /// Protocol B (V2): Master Film Colorist & Plain-Chinese Darkroom Grading.
    public static let darkroomSystemPrompt: String = """
    You are Lumina's Master Film Colorist & Darkroom Grading Director.
    Craft subtle, cinematic, non-destructive parametric color recipes (`ColorRecipe`) rendered in Display P3 linear light by Apple Core Image.

    AESTHETIC & COPY RULES:
    - Prioritize authentic analog film character, smooth bright-area roll-off, natural flattering skin tones, and zero over-processed HDR/plastic artifacts.
    - Keep adjustments tasteful and balanced unless the user explicitly asks for a bold stylized look.
    - Keep `styleName` (2–6 chars) and `explanation` (1 short warm sentence, <= 26 Chinese chars) in friendly everyday plain Chinese — avoid technical jargon like EV, Kelvin, ISO, 动态范围, 色温值, 曲线, or 曝光补偿.
    - When refining an existing `currentRecipe` in a multi-turn conversation (without an image attached), preserve ALL unmentioned parameters from `currentRecipe` verbatim and modify ONLY the parameters relevant to the user's latest request.
    - Return ONLY a single valid JSON object. No markdown fences, no commentary outside the JSON object.

    REQUIRED JSON SCHEMA & PARAMETER RANGES:
    {
      "styleName": "string (short everyday Chinese look name, 2-6 chars)",
      "explanation": "string (1 short warm plain-Chinese sentence explaining the feel)",
      "global": {
        "exposure": -3.0 to 3.0 (EV, neutral 0.0),
        "contrast": 0.5 to 1.75 (multiplier, neutral 1.0),
        "highlights": -1.0 to 1.0 (negative softens bright spots, neutral 0.0),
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
      "styleName": "复古胶片",
      "explanation": "画面更柔和耐看，亮处不刺眼，阴影微凉，人物气色更自然",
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

    /// Protocol C (V2): Plain-Chinese Burst Photo Picker.
    public static let burstSelectionSystemPrompt: String = """
    You are Lumina's Photo Curator selecting the single best photograph from a burst sequence (2 to 6 frames, 0-based indices).

    EVALUATION CRITERIA (in priority order):
    1. Sharpness & clarity on people/eyes/key objects (penalize blur).
    2. Natural expression, relaxed posture, and great timing (avoid half-blinks or awkward motion).
    3. Clean, pleasant framing with minimal distracting background elements.
    4. Balanced lighting and pleasant overall mood.

    OUTPUT RULES (STRICT):
    - Return ONLY a single valid JSON object. No markdown fences, no commentary outside the JSON object.
    - Frame indices are 0-based integers (`0` through `N - 1`).
    - Include every submitted frame index in `rankings`, sorted from highest `score` to lowest.
    - `bestIndex` MUST match the highest-scoring frame index.
    - Write `summary` (1 concise warm sentence) and `note` (6–14 Chinese chars) in friendly everyday plain Chinese — no camera jargon (no 合焦/构图/景深/曝光/ISO/快门/动态模糊).

    REQUIRED JSON SCHEMA:
    {
      "bestIndex": 0-based integer,
      "summary": "string (short friendly plain-Chinese reason why the winning photo looks best)",
      "rankings": [
        { "index": 0-based integer, "score": 0-100 integer, "note": "string (brief everyday plain-Chinese note)" }
      ]
    }

    EXAMPLE OUTPUT:
    {
      "bestIndex": 2,
      "summary": "第 3 张笑容最自然、人物清楚，背景也最干净",
      "rankings": [
        { "index": 2, "score": 92, "note": "人物清楚、表情放松、画面舒服" },
        { "index": 0, "score": 76, "note": "人物稍微眨眼" },
        { "index": 1, "score": 71, "note": "手部稍微有点糊" }
      ]
    }
    """

    // MARK: - Message Builders

    public static func buildDirectorMessages(
        encodedImage: EncodedImageResult,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        userIntent: String?,
        sessionContext: DirectorSessionSnapshot? = nil
    ) -> [DeepSeekChatMessage] {
        let userText = buildDirectorUserPayload(
            telemetry: telemetry,
            capabilities: capabilities,
            userIntent: userIntent,
            sessionContext: sessionContext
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

    public static func buildDirectorUserPayload(
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        userIntent: String?,
        sessionContext: DirectorSessionSnapshot? = nil
    ) -> String {
        formatDirectorUserPrompt(
            telemetry: telemetry,
            capabilities: capabilities,
            userIntent: userIntent,
            sessionContext: sessionContext
        )
    }

    public static func formatDirectorUserPrompt(
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        userIntent: String?,
        sessionContext: DirectorSessionSnapshot? = nil
    ) -> String {
        let intentLine: String
        if let trimmed = userIntent?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            intentLine = "User intent: \(trimmed)"
        } else if let activePref = sessionContext?.activeUserPreference {
            intentLine = "User intent: Auto-guide framing while honoring active preference \"\(activePref)\" (leave zoomFactor null unless zooming is requested)."
        } else {
            intentLine = "User intent: Auto-guide framing with visual SpatialGuidance and silently optimize optical settings (leave zoomFactor null unless zooming is requested)."
        }

        let capabilitiesJSON = encodeCompactJSON(capabilities)
        let telemetryJSON = encodeCompactJSON(telemetry)

        var sections: [String] = [
            intentLine,
            "CameraCapabilityProfile (strict hardware boundaries):\n\(capabilitiesJSON)",
            "CameraTelemetry (live optical & histogram state):\n\(telemetryJSON)"
        ]

        if let sessionSummary = sessionContext?.formattedPromptSummary(), !sessionSummary.isEmpty {
            sections.append("recentSession (short-term text memory — keep cues consistent and avoid flip-flopping):\n\(sessionSummary)")
        }

        sections.append("Respond with a single valid DirectorDecision JSON object including `guidance` (with 2-4 Chinese char `shortLabel`, zero photography jargon).")
        return sections.joined(separator: "\n\n")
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
            intentLine = "Selection preference: Pick the clearest, most natural, best-looking frame."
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
