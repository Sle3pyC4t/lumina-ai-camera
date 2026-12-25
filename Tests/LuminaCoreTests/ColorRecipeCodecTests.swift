import Foundation
import XCTest
@testable import LuminaCore

final class ColorRecipeCodecTests: XCTestCase {

    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    // MARK: - Protocol B: ColorRecipe Full & Tolerant Decoding

    func testDecodeSpecColorRecipeProtocolBAndRoundTrip() throws {
        let json = """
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

        let recipe = try decoder.decode(ColorRecipe.self, from: Data(json.utf8))
        XCTAssertEqual(recipe.styleName, "富士 Classic Chrome 蓝调")
        XCTAssertEqual(recipe.global.exposure, -0.1, accuracy: 1e-6)
        XCTAssertEqual(recipe.global.contrast, 1.08, accuracy: 1e-6)
        XCTAssertEqual(recipe.global.temperatureDelta, -280, accuracy: 1e-6)
        XCTAssertEqual(recipe.splitTone.shadowHue, 208, accuracy: 1e-6)
        XCTAssertEqual(recipe.film.halationAmount, 0.20, accuracy: 1e-6)
        XCTAssertEqual(recipe.local.backgroundBlurRadius, 6.0, accuracy: 1e-6)
        XCTAssertEqual(recipe.geometry.straightenDegrees, -1.4, accuracy: 1e-6)
        XCTAssertEqual(recipe.geometry.aspectRatio, .ratio16x9)
        XCTAssertEqual(recipe.geometry.cropCenterOffset, NormalizedPoint(x: 0.0, y: -0.04))
        XCTAssertEqual(recipe.geometry.cropScale, 0.92, accuracy: 1e-6)
        XCTAssertFalse(recipe.isIdentity)

        // Round-trip encode/decode fidelity
        let encoded = try encoder.encode(recipe)
        let roundTripped = try decoder.decode(ColorRecipe.self, from: encoded)
        XCTAssertEqual(roundTripped, recipe)
    }

    func testTolerantDecodingOfEmptyAndPartialColorRecipeJSON() throws {
        // Completely empty JSON object -> .identity
        let emptyRecipe = try decoder.decode(ColorRecipe.self, from: Data("{}".utf8))
        XCTAssertEqual(emptyRecipe, .identity)
        XCTAssertTrue(emptyRecipe.isIdentity)

        // Partial nested JSON with explicit nulls, string numbers, and unknown aspect ratio
        let partialJSON = """
        {
          "styleName": "Soft Film",
          "global": {
            "exposure": "-0.35",
            "contrast": null,
            "shadows": 0.25
          },
          "splitTone": null,
          "film": {
            "grainAmount": 0.22
          },
          "geometry": {
            "aspectRatio": "unknown_ratio",
            "cropScale": null
          }
        }
        """

        let partial = try decoder.decode(ColorRecipe.self, from: Data(partialJSON.utf8))
        XCTAssertEqual(partial.styleName, "Soft Film")
        XCTAssertEqual(partial.explanation, "")
        XCTAssertEqual(partial.global.exposure, -0.35, accuracy: 1e-6)
        XCTAssertEqual(partial.global.contrast, 1.0, accuracy: 1e-6)
        XCTAssertEqual(partial.global.shadows, 0.25, accuracy: 1e-6)
        XCTAssertEqual(partial.global.highlights, 0.0, accuracy: 1e-6)
        XCTAssertEqual(partial.splitTone, .identity)
        XCTAssertEqual(partial.film.grainAmount, 0.22, accuracy: 1e-6)
        XCTAssertEqual(partial.film.grainSize, 1.0, accuracy: 1e-6)
        XCTAssertEqual(partial.local, .identity)
        XCTAssertEqual(partial.geometry.aspectRatio, .original)
        XCTAssertEqual(partial.geometry.cropScale, 1.0, accuracy: 1e-6)

        // Aspect ratio alias tolerance
        let aliasJSON = #"{"geometry": {"aspectRatio": "16 x 9"}}"#
        let aliasRecipe = try decoder.decode(ColorRecipe.self, from: Data(aliasJSON.utf8))
        XCTAssertEqual(aliasRecipe.geometry.aspectRatio, .ratio16x9)
        XCTAssertEqual(aliasRecipe.geometry.aspectRatio.numericRatio ?? 0, 16.0 / 9.0, accuracy: 1e-6)
    }

    func testInvalidRootJSONThrowsDecodingError() {
        XCTAssertThrowsError(try decoder.decode(ColorRecipe.self, from: Data("not-json".utf8)))
        XCTAssertThrowsError(try decoder.decode(ColorRecipe.self, from: Data("[1, 2, 3]".utf8)))
    }

    func testExtremeAndNonFiniteColorRecipeValuesAreClamped() {
        let extreme = ColorRecipe(
            styleName: "   ",
            explanation: "Extreme test",
            global: GlobalAdjustments(
                exposure: 99.0,
                contrast: -5.0,
                highlights: -10.0,
                shadows: 10.0,
                blacks: -9.0,
                whites: 9.0,
                temperatureDelta: 50_000.0,
                tintDelta: -999.0,
                vibrance: .nan,
                saturation: .infinity
            ),
            splitTone: SplitToneAdjustments(
                shadowHue: -45.0,
                shadowSaturation: 5.0,
                highlightHue: 720.0,
                highlightSaturation: -2.0,
                balance: 4.0
            ),
            film: FilmAdjustments(
                grainAmount: 3.0,
                grainSize: 0.01,
                halationAmount: -1.0,
                vignetteIntensity: 8.0
            ),
            local: LocalAdjustments(
                subjectExposure: 12.0,
                subjectWarmth: -9000.0,
                backgroundExposure: -20.0,
                backgroundBlurRadius: 500.0,
                skyExposure: 15.0,
                skySaturation: -5.0
            ),
            geometry: GeometryAdjustments(
                straightenDegrees: 180.0,
                aspectRatio: .ratio1x1,
                cropCenterOffset: NormalizedPoint(x: 2.5, y: -3.0),
                cropScale: 0.02
            )
        )

        let clamped = extreme.clamped()
        XCTAssertEqual(clamped.styleName, "Original")
        XCTAssertEqual(clamped.global.exposure, 3.0)
        XCTAssertEqual(clamped.global.contrast, 0.5)
        XCTAssertEqual(clamped.global.highlights, -1.0)
        XCTAssertEqual(clamped.global.shadows, 1.0)
        XCTAssertEqual(clamped.global.blacks, -0.5)
        XCTAssertEqual(clamped.global.whites, 0.5)
        XCTAssertEqual(clamped.global.temperatureDelta, 3000.0)
        XCTAssertEqual(clamped.global.tintDelta, -100.0)
        XCTAssertEqual(clamped.global.vibrance, 0.0) // NaN -> safe fallback
        XCTAssertEqual(clamped.global.saturation, 0.0) // Inf -> safe fallback

        XCTAssertEqual(clamped.splitTone.shadowHue, 0.0)
        XCTAssertEqual(clamped.splitTone.shadowSaturation, 1.0)
        XCTAssertEqual(clamped.splitTone.highlightHue, 360.0)
        XCTAssertEqual(clamped.splitTone.highlightSaturation, 0.0)
        XCTAssertEqual(clamped.splitTone.balance, 1.0)

        XCTAssertEqual(clamped.film.grainAmount, 1.0)
        XCTAssertEqual(clamped.film.grainSize, 0.5)
        XCTAssertEqual(clamped.film.halationAmount, 0.0)
        XCTAssertEqual(clamped.film.vignetteIntensity, 1.0)

        XCTAssertEqual(clamped.local.subjectExposure, 2.0)
        XCTAssertEqual(clamped.local.subjectWarmth, -1500.0)
        XCTAssertEqual(clamped.local.backgroundExposure, -2.5)
        XCTAssertEqual(clamped.local.backgroundBlurRadius, 30.0)
        XCTAssertEqual(clamped.local.skyExposure, 2.0)
        XCTAssertEqual(clamped.local.skySaturation, -1.0)

        XCTAssertEqual(clamped.geometry.straightenDegrees, 45.0)
        XCTAssertEqual(clamped.geometry.aspectRatio, .ratio1x1)
        XCTAssertEqual(clamped.geometry.cropCenterOffset, NormalizedPoint(x: 0.5, y: -0.5))
        XCTAssertEqual(clamped.geometry.cropScale, 0.25)
    }

    // MARK: - Protocol A: DirectorDecision Decoding & Clamping

    func testDecodeSpecDirectorDecisionProtocolA() throws {
        let json = """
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

        let decision = try decoder.decode(DirectorDecision.self, from: Data(json.utf8))
        XCTAssertEqual(decision.sceneType, "sunset_portrait")
        XCTAssertEqual(decision.compositionScore, 78)
        XCTAssertEqual(decision.guideBox, GuideBox(x: 0.35, y: 0.22, w: 0.32, h: 0.58))
        XCTAssertEqual(decision.hardware.mode, .aperturePriority)
        XCTAssertEqual(decision.hardware.zoomFactor, 2.0)
        XCTAssertEqual(decision.hardware.evBias, -0.7)
        XCTAssertEqual(decision.hardware.targetAperture, 1.8)
        XCTAssertNil(decision.hardware.targetShutterSeconds)
        XCTAssertNil(decision.hardware.targetISO)
        XCTAssertEqual(decision.hardware.whiteBalanceKelvin, 6200)
        XCTAssertEqual(decision.hardware.whiteBalanceTint, 5)
        XCTAssertEqual(decision.hardware.focusPoint, NormalizedPoint(x: 0.51, y: 0.34))
        XCTAssertEqual(decision.suggestedPresetName, "日落暖金胶片")
        XCTAssertNil(decision.livePreviewRecipe)
    }

    func testTolerantDirectorDecisionDecodingAndClamping() throws {
        let partialJSON = """
        {
          "compositionScore": 142.6,
          "guideBox": { "x": 0.8, "y": 0.9, "width": 0.5, "height": 0.5 },
          "hardware": {
            "mode": "bogus_mode",
            "evBias": 15.0
          }
        }
        """
        let decoded = try decoder.decode(DirectorDecision.self, from: Data(partialJSON.utf8)).clamped()
        XCTAssertEqual(decoded.sceneType, "general")
        XCTAssertEqual(decoded.compositionScore, 100)
        XCTAssertEqual(decoded.hardware.mode, .autoWithBias)
        XCTAssertEqual(decoded.hardware.evBias, 8.0)
        XCTAssertEqual(decoded.guideBox?.x ?? -1, 0.8, accuracy: 1e-6)
        XCTAssertEqual(decoded.guideBox?.w ?? -1, 0.2, accuracy: 1e-6)
        XCTAssertEqual(decoded.guideBox?.y ?? -1, 0.9, accuracy: 1e-6)
        XCTAssertEqual(decoded.guideBox?.h ?? -1, 0.1, accuracy: 1e-6)
    }

    // MARK: - Protocol C: BurstSelectionResult Decoding & Validation

    func testDecodeAndValidateBurstSelectionResultProtocolC() throws {
        let json = """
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

        let result = try decoder.decode(BurstSelectionResult.self, from: Data(json.utf8))
        XCTAssertEqual(result.bestIndex, 2)
        XCTAssertEqual(result.rankings.count, 3)
        XCTAssertEqual(result.rankings[0].score, 92)

        // Validation filters invalid shot indices and clamps out-of-range bestIndex
        let dirtyJSON = """
        {
          "bestIndex": 99,
          "summary": "Burst summary",
          "rankings": [
            { "index": 1, "score": 88, "note": "Sharp" },
            { "index": 0, "score": 120, "note": "Top" },
            { "index": 5, "score": 95, "note": "Ghost frame" }
          ]
        }
        """
        let validated = try decoder.decode(BurstSelectionResult.self, from: Data(dirtyJSON.utf8)).validated(shotCount: 3)
        XCTAssertEqual(validated.rankings.count, 2)
        XCTAssertEqual(validated.rankings[0].index, 0)
        XCTAssertEqual(validated.rankings[0].score, 100)
        XCTAssertEqual(validated.bestIndex, 0)
    }

    // MARK: - PresetModels & CapabilityProfile Round-Trip

    func testPresetModelsAndCapabilitiesRoundTrip() throws {
        let presets = UserPresetDTO.builtInPresets
        XCTAssertGreaterThanOrEqual(presets.count, 4)

        let project = PhotoProjectDTO(
            phAssetLocalID: "ASSET-LOCAL-ID-1234",
            telemetry: .neutral,
            currentRecipe: presets[1].recipe,
            recipeHistory: [.identity, presets[1].recipe],
            chatHistory: [
                ChatTurnDTO(role: .user, text: "暗部再亮一点，颗粒减半"),
                ChatTurnDTO(role: .assistant, text: "已为你微调暗部和颗粒", resultingRecipe: presets[1].recipe)
            ]
        )

        let encoded = try encoder.encode(project)
        let decoded = try decoder.decode(PhotoProjectDTO.self, from: encoded)
        XCTAssertEqual(decoded.phAssetLocalID, "ASSET-LOCAL-ID-1234")
        XCTAssertEqual(decoded.chatHistory.count, 2)
        XCTAssertEqual(decoded.currentRecipe, presets[1].recipe)

        // Minimal spec JSON for CameraCapabilityProfile decodes with safe defaults
        let minimalCapJSON = """
        {
          "deviceClass": "iPhone 18 Pro",
          "availableZoomFactors": [0.5, 1.0, 2.0, 4.0, 8.0],
          "minISO": 25,
          "maxISO": 6400,
          "minShutterSeconds": 0.0000125,
          "maxShutterSeconds": 1.0,
          "supportsVariableAperture": true,
          "supportedApertureStops": [1.48, 1.8, 2.8, 4.0],
          "fixedAperture": 1.48,
          "supportsProRAW": true
        }
        """
        let cap = try decoder.decode(CameraCapabilityProfile.self, from: Data(minimalCapJSON.utf8))
        XCTAssertTrue(cap.supportsVariableAperture)
        XCTAssertEqual(cap.supportedApertureStops, [1.48, 1.8, 2.8, 4.0])
        XCTAssertEqual(cap.minExposureTargetBias, -8.0)
        XCTAssertEqual(cap.maxWhiteBalanceGain, 4.0)
    }

    // MARK: - V2 SpatialGuidance, Recipe Interpolation & Deterministic Presets

    func testSpatialGuidanceDecodingClampingAndLegacyFallback() throws {
        // Full V2 guidance payload with omitted tip (mirrors shortLabel)
        let v2JSON = """
        {
          "sceneType": "portrait",
          "compositionScore": 64,
          "hardware": { "mode": "autoWithBias", "evBias": -0.3 },
          "guidance": {
            "direction": "left",
            "amount": "medium",
            "currentSubjectPoint": { "x": 0.62, "y": 0.48 },
            "targetPoint": { "x": 0.50, "y": 0.45 },
            "pitchDeltaDegrees": 3.5,
            "rollDeltaDegrees": -1.2,
            "yawDeltaDegrees": -6.0,
            "shortLabel": "往左移",
            "isAligned": false
          }
        }
        """
        let decision = try decoder.decode(DirectorDecision.self, from: Data(v2JSON.utf8))
        let guidance = try XCTUnwrap(decision.guidance)
        XCTAssertEqual(guidance.direction, .left)
        XCTAssertEqual(guidance.amount, .medium)
        XCTAssertEqual(guidance.currentSubjectPoint, NormalizedPoint(x: 0.62, y: 0.48))
        XCTAssertEqual(guidance.targetPoint, NormalizedPoint(x: 0.50, y: 0.45))
        XCTAssertEqual(guidance.pitchDeltaDegrees, 3.5, accuracy: 1e-6)
        XCTAssertEqual(guidance.rollDeltaDegrees, -1.2, accuracy: 1e-6)
        XCTAssertEqual(guidance.yawDeltaDegrees, -6.0, accuracy: 1e-6)
        XCTAssertEqual(guidance.shortLabel, "往左移")
        XCTAssertFalse(guidance.isAligned)
        XCTAssertEqual(decision.tip, "往左移")

        // Clamping extreme angles, out-of-bounds points, NaN, and blank label fallback
        let extremeGuidance = SpatialGuidance(
            direction: .tiltUp,
            amount: .large,
            currentSubjectPoint: NormalizedPoint(x: -0.5, y: 1.8),
            targetPoint: NormalizedPoint(x: 2.0, y: -1.0),
            pitchDeltaDegrees: 75.0,
            rollDeltaDegrees: -90.0,
            yawDeltaDegrees: .nan,
            shortLabel: "   ",
            isAligned: false
        ).clamped()
        XCTAssertEqual(extremeGuidance.currentSubjectPoint, NormalizedPoint(x: 0.0, y: 1.0))
        XCTAssertEqual(extremeGuidance.targetPoint, NormalizedPoint(x: 1.0, y: 0.0))
        XCTAssertEqual(extremeGuidance.pitchDeltaDegrees, 30.0, accuracy: 1e-6)
        XCTAssertEqual(extremeGuidance.rollDeltaDegrees, -30.0, accuracy: 1e-6)
        XCTAssertEqual(extremeGuidance.yawDeltaDegrees, 0.0, accuracy: 1e-6)
        XCTAssertEqual(extremeGuidance.shortLabel, "抬高镜头")

        // Every MoveDirection has a concise 2-6 char plain-Chinese default label
        for dir in MoveDirection.allCases {
            XCTAssertFalse(dir.defaultShortLabel.isEmpty)
            XCTAssertLessThanOrEqual(dir.defaultShortLabel.count, 6)
        }
        XCTAssertEqual(MoveDirection.zoomIn.defaultShortLabel, "切2倍更干净")
        XCTAssertEqual(MoveDirection.zoomOut.defaultShortLabel, "换广角")
        XCTAssertEqual(MoveDirection.zoomIn.formattedShortLabel(recommendedZoomFactor: 4.0), "切4倍更干净")
        XCTAssertEqual(MoveDirection.zoomIn.formattedShortLabel(recommendedZoomFactor: 2.0), "切2倍更干净")
        XCTAssertEqual(MoveDirection.zoomIn.formattedShortLabel(recommendedZoomFactor: nil), "切2倍更干净")
        XCTAssertEqual(MoveDirection.zoomOut.formattedShortLabel(recommendedZoomFactor: 0.5), "切0.5倍广角")
        XCTAssertEqual(MoveDirection.zoomOut.formattedShortLabel(recommendedZoomFactor: 1.0), "切1倍")
        XCTAssertEqual(MoveDirection.zoomOut.formattedShortLabel(recommendedZoomFactor: nil), "换广角")
        XCTAssertEqual(MoveDirection.left.formattedShortLabel(recommendedZoomFactor: 2.0), "往左移")

        // Legacy JSON without `guidance`: score >= 88 & empty defects synthesizes `.aligned`; < 88 or with defects stays nil
        let legacyAligned = try decoder.decode(
            DirectorDecision.self,
            from: Data(#"{"sceneType":"street","compositionScore":88,"tip":"不错"}"#.utf8)
        )
        XCTAssertEqual(legacyAligned.guidance, .aligned)
        XCTAssertEqual(legacyAligned.guidance?.isAligned, true)
        XCTAssertEqual(legacyAligned.guidance?.shortLabel, "完美")

        let legacyBelowThreshold = try decoder.decode(
            DirectorDecision.self,
            from: Data(#"{"sceneType":"street","compositionScore":87,"tip":"不错"}"#.utf8)
        )
        XCTAssertNil(legacyBelowThreshold.guidance)

        let legacyWithDefects = try decoder.decode(
            DirectorDecision.self,
            from: Data(#"{"sceneType":"street","compositionScore":95,"defects":["左侧有窗框遮挡"],"reasonShort":"避开左侧窗框"}"#.utf8)
        )
        XCTAssertEqual(legacyWithDefects.defects, ["左侧有窗框遮挡"])
        XCTAssertEqual(legacyWithDefects.reasonShort, "避开左侧窗框")
        XCTAssertNil(legacyWithDefects.guidance)

        // Smart zoom guidance decoding & recommendedZoomFactor clamping
        let zoomJSON = """
        {
          "defects": ["边缘有窗框杂物"],
          "reasonShort": "切2倍画面更干净",
          "compositionScore": 62,
          "guidance": {
            "direction": "zoomIn",
            "amount": "medium",
            "recommendedZoomFactor": 2.0,
            "shortLabel": "切2倍更干净",
            "isAligned": false
          }
        }
        """
        let zoomDecision = try decoder.decode(DirectorDecision.self, from: Data(zoomJSON.utf8)).clamped()
        XCTAssertEqual(zoomDecision.defects, ["边缘有窗框杂物"])
        XCTAssertEqual(zoomDecision.reasonShort, "切2倍画面更干净")
        XCTAssertEqual(zoomDecision.guidance?.direction, .zoomIn)
        XCTAssertEqual(zoomDecision.guidance?.recommendedZoomFactor, 2.0)

        let clampedZoom = SpatialGuidance(direction: .zoomIn, recommendedZoomFactor: 50.0).clamped()
        XCTAssertEqual(clampedZoom.recommendedZoomFactor, 10.0)
    }

    func testColorRecipeInterpolatedAndIgnoringGeometry() {
        let styled = ColorRecipe(
            styleName: "复古胶片",
            explanation: "测试配方",
            global: GlobalAdjustments(
                exposure: -0.4,
                contrast: 1.20,
                highlights: -0.50,
                shadows: 0.40,
                blacks: -0.10,
                whites: 0.10,
                temperatureDelta: 400,
                tintDelta: 10,
                vibrance: 0.20,
                saturation: -0.20
            ),
            splitTone: SplitToneAdjustments(
                shadowHue: 208,
                shadowSaturation: 0.20,
                highlightHue: 40,
                highlightSaturation: 0.10,
                balance: 0.20
            ),
            film: FilmAdjustments(
                grainAmount: 0.20,
                grainSize: 1.40,
                halationAmount: 0.30,
                vignetteIntensity: 0.40,
                lutID: "cinestill_800t",
                lutIntensity: 0.90
            ),
            local: LocalAdjustments(
                subjectExposure: 0.40,
                subjectWarmth: 200,
                backgroundExposure: -0.40,
                backgroundBlurRadius: 10.0,
                skyExposure: -0.50,
                skySaturation: 0.30
            ),
            geometry: GeometryAdjustments(
                straightenDegrees: -2.0,
                aspectRatio: .ratio16x9,
                cropCenterOffset: NormalizedPoint(x: 0.05, y: -0.05),
                cropScale: 0.90
            )
        )

        // 0.0 (and negative / NaN) -> exact .identity
        XCTAssertEqual(styled.interpolated(strength: 0.0), .identity)
        XCTAssertEqual(styled.interpolated(strength: -0.5), .identity)
        XCTAssertEqual(styled.interpolated(strength: .nan), .identity)

        // 1.0 (and > 1.0) -> exact self
        XCTAssertEqual(styled.interpolated(strength: 1.0), styled)
        XCTAssertEqual(styled.interpolated(strength: 2.5), styled)

        // 0.5 -> exact midpoint; contrast/grainSize blend from 1.0; split-tone hues stay fixed; geometry preserved
        let half = styled.interpolated(strength: 0.5)
        XCTAssertEqual(half.styleName, "复古胶片")
        XCTAssertEqual(half.global.exposure, -0.2, accuracy: 1e-9)
        XCTAssertEqual(half.global.contrast, 1.10, accuracy: 1e-9)
        XCTAssertEqual(half.global.temperatureDelta, 200, accuracy: 1e-9)
        XCTAssertEqual(half.global.saturation, -0.10, accuracy: 1e-9)
        XCTAssertEqual(half.splitTone.shadowHue, 208, accuracy: 1e-9)
        XCTAssertEqual(half.splitTone.shadowSaturation, 0.10, accuracy: 1e-9)
        XCTAssertEqual(half.splitTone.highlightHue, 40, accuracy: 1e-9)
        XCTAssertEqual(half.splitTone.highlightSaturation, 0.05, accuracy: 1e-9)
        XCTAssertEqual(half.splitTone.balance, 0.10, accuracy: 1e-9)
        XCTAssertEqual(half.film.grainAmount, 0.10, accuracy: 1e-9)
        XCTAssertEqual(half.film.grainSize, 1.20, accuracy: 1e-9)
        XCTAssertEqual(half.film.halationAmount, 0.15, accuracy: 1e-9)
        XCTAssertEqual(half.film.vignetteIntensity, 0.20, accuracy: 1e-9)
        XCTAssertEqual(half.film.lutID, "cinestill_800t")
        XCTAssertEqual(half.film.lutIntensity, 0.45, accuracy: 1e-9)
        XCTAssertEqual(half.local.subjectExposure, 0.20, accuracy: 1e-9)
        XCTAssertEqual(half.local.backgroundBlurRadius, 5.0, accuracy: 1e-9)
        XCTAssertEqual(half.geometry, styled.geometry)

        // Zero-intensity LUT counts as identity; strength <= 0 clears lutID
        let zeroLUTRecipe = ColorRecipe(film: FilmAdjustments(lutID: "fuji_classic_chrome", lutIntensity: 0.0))
        XCTAssertTrue(zeroLUTRecipe.film.isIdentity)
        XCTAssertTrue(zeroLUTRecipe.isIdentity)
        XCTAssertNil(styled.interpolated(strength: 0.0).film.lutID)

        // ignoringGeometry strips crop/rotation while retaining color grading
        let noGeo = styled.ignoringGeometry()
        XCTAssertEqual(noGeo.geometry, .identity)
        XCTAssertEqual(noGeo.global, styled.global)
        XCTAssertEqual(noGeo.splitTone, styled.splitTone)
        XCTAssertEqual(noGeo.film, styled.film)
        XCTAssertEqual(noGeo.local, styled.local)
        XCTAssertEqual(noGeo.styleName, styled.styleName)
    }

    func testBuiltInPresetsOrderingTimestampsAndSafety() {
        let presets = UserPresetDTO.builtInPresets
        XCTAssertEqual(presets.count, 6)
        XCTAssertEqual(
            presets.map(\.name),
            ["原图", "富士经典", "柯达暖调", "理光街头", "港风青橙", "徕卡黑白"]
        )
        XCTAssertEqual(
            presets.map { $0.recipe.film.lutID },
            [nil, "fuji_classic_chrome", "kodak_portra_400", "ricoh_positive", "cinestill_800t", "leica_monochrom"]
        )
        XCTAssertEqual(presets[0].id, UserPresetDTO.originalPresetID)
        XCTAssertEqual(presets[0].recipe, .identity)
        XCTAssertTrue(presets[0].recipe.isIdentity)
        XCTAssertEqual(presets[2].recipe.film.halationAmount, 0.10, accuracy: 1e-6)
        XCTAssertEqual(presets[4].recipe.film.halationAmount, 0.24, accuracy: 1e-6)
        XCTAssertEqual(presets[5].recipe.film.lutIntensity, 1.0, accuracy: 1e-6)

        // All 5 LUT-driven presets keep Stage-2 global tone neutral so the 3D LUT owns color/contrast cleanly
        for lutPreset in presets.dropFirst() {
            XCTAssertEqual(lutPreset.recipe.global.contrast, 1.0, accuracy: 1e-6)
            XCTAssertEqual(lutPreset.recipe.global.blacks, 0.0, accuracy: 1e-6)
            XCTAssertEqual(lutPreset.recipe.global.whites, 0.0, accuracy: 1e-6)
            XCTAssertTrue((-0.06...0.0).contains(lutPreset.recipe.global.highlights))
            XCTAssertLessThanOrEqual(lutPreset.recipe.film.vignetteIntensity, 0.14)
            XCTAssertTrue((0.08...0.16).contains(lutPreset.recipe.film.grainAmount))
        }

        // Strictly monotonic createdAt timestamps + unique deterministic UUIDs
        XCTAssertEqual(Set(presets.map(\.id)).count, 6)
        for i in 1..<presets.count {
            XCTAssertLessThan(presets[i - 1].createdAt, presets[i].createdAt)
        }
        // Sorted by createdAt preserves exact canonical order with 原图 pinned at slot 0
        let sortedByDate = presets.sorted { $0.createdAt < $1.createdAt }
        XCTAssertEqual(sortedByDate.map(\.id), presets.map(\.id))

        for preset in presets {
            XCTAssertTrue(preset.isPinnedToViewfinder)
            XCTAssertEqual(preset.recipe.geometry, .identity)
            XCTAssertEqual(preset.recipe, preset.recipe.clamped())
        }
    }

    // MARK: - V2.4 Subject Alignment & Disambiguation Models

    func testSubjectCandidatesUserSelectionAndAmbiguousDecisionCodec() throws {
        // 1. Ambiguous cluttered scene with 4 raw candidates -> clamped to max 3, never synthesizes aligned!
        let ambiguousJSON = """
        {
          "sceneType": "cluttered_street",
          "subjectStatus": "ambiguous",
          "detectedSubjectName": null,
          "detectedSubjectBox": null,
          "subjectCandidates": [
            { "id": "bridge", "name": "蓝色天桥", "box": { "x": 0.1, "y": 0.2, "w": 0.7, "h": 0.25 }, "hint": "横跨画面更大气" },
            { "name": "红色巴士", "box": { "x": 0.6, "y": 0.55, "w": 0.6, "h": 0.5 }, "hint": "切2倍更有港味" },
            { "id": "empty_skip", "name": "   ", "box": { "x": 0.0, "y": 0.0, "w": 0.1, "h": 0.1 }, "hint": "ignored" },
            { "id": "sign", "name": "街角招牌", "box": { "x": 0.05, "y": 0.1, "w": 0.2, "h": 0.3 }, "hint": "拍局部细节" },
            { "id": "fourth", "name": "第四个候选", "box": { "x": 0.4, "y": 0.4, "w": 0.2, "h": 0.2 }, "hint": "应被截断" }
          ],
          "defects": [],
          "compositionScore": 92,
          "reasonShort": "请点选你想拍的主角"
        }
        """
        let decision = try decoder.decode(DirectorDecision.self, from: Data(ambiguousJSON.utf8)).clamped()
        XCTAssertEqual(decision.subjectStatus, .ambiguous)
        XCTAssertNil(decision.detectedSubjectName)
        XCTAssertNil(decision.detectedSubjectBox)
        XCTAssertNil(decision.guidance) // NEVER synthesizes aligned when ambiguous even at score 92!
        XCTAssertEqual(decision.subjectCandidates.count, 3)
        XCTAssertEqual(decision.subjectCandidates.map(\.name), ["蓝色天桥", "红色巴士", "街角招牌"])
        XCTAssertFalse(decision.subjectCandidates[1].id.isEmpty) // deterministic fallback id generated
        XCTAssertEqual(decision.subjectCandidates[1].box.w, 0.4, accuracy: 1e-6) // clamped 0.6+0.6 -> 1.0
        XCTAssertEqual(decision.subjectCandidates[1].box.h, 0.45, accuracy: 1e-6) // clamped 0.55+0.5 -> 1.0

        // 2. Clear decision with detectedSubjectName & detectedSubjectBox round-trips cleanly
        let clearJSON = """
        {
          "sceneType": "cafe",
          "subjectStatus": "clear",
          "detectedSubjectName": "桌角咖啡",
          "detectedSubjectBox": { "x": 0.3, "y": 0.4, "w": 0.25, "h": 0.3 },
          "subjectCandidates": [],
          "compositionScore": 90,
          "defects": [],
          "reasonShort": "杯口干净，正好拍"
        }
        """
        let clearDecision = try decoder.decode(DirectorDecision.self, from: Data(clearJSON.utf8))
        XCTAssertEqual(clearDecision.subjectStatus, .clear)
        XCTAssertEqual(clearDecision.detectedSubjectName, "桌角咖啡")
        XCTAssertEqual(clearDecision.detectedSubjectBox, NormalizedRect(x: 0.3, y: 0.4, w: 0.25, h: 0.3))
        XCTAssertEqual(clearDecision.guidance, .aligned)

        // 3. UserSubjectSelection Codable + clamping + center fallback
        let selection = UserSubjectSelection(
            name: "  蓝色天桥  ",
            normalizedBox: NormalizedRect(x: -0.2, y: 0.8, w: 0.5, h: 0.5),
            normalizedPoint: NormalizedPoint(x: 1.5, y: -0.1),
            mode: .freehandLasso
        ).clamped()
        XCTAssertEqual(selection.name, "蓝色天桥")
        XCTAssertEqual(selection.normalizedBox.x, 0.0, accuracy: 1e-9)
        XCTAssertEqual(selection.normalizedBox.y, 0.8, accuracy: 1e-9)
        XCTAssertEqual(selection.normalizedBox.w, 0.5, accuracy: 1e-9)
        XCTAssertEqual(selection.normalizedBox.h, 0.2, accuracy: 1e-9)
        XCTAssertEqual(selection.normalizedPoint, NormalizedPoint(x: 1.0, y: 0.0))
        XCTAssertEqual(selection.mode, .freehandLasso)

        let encodedSelection = try encoder.encode(selection)
        let decodedSelection = try decoder.decode(UserSubjectSelection.self, from: encodedSelection)
        XCTAssertEqual(decodedSelection, selection)
    }
}
