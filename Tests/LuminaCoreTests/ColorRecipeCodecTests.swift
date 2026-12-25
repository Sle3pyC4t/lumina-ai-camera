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

    // MARK: - V3.0 Cinema Look, Hidden Frame, Master Print, Film DNA & Recipe-to-Recipe Morph

    func testOpticalIntentResilientDecodingAndLabels() throws {
        struct Wrapper: Codable {
            var intent: OpticalIntent?
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                self.intent = try? c.decodeIfPresent(OpticalIntent.self, forKey: .intent)
            }
            enum CodingKeys: String, CodingKey { case intent }
        }

        XCTAssertEqual(OpticalIntent.bokeh.displayLabel, "奶油虚化")
        XCTAssertEqual(OpticalIntent.starburst.displayLabel, "光学星芒")
        XCTAssertEqual(OpticalIntent.edgeToEdgeSharp.displayLabel, "全景清晰")
        XCTAssertEqual(OpticalIntent.freezeMotion.displayLabel, "凝结瞬间")

        let cases: [(String, OpticalIntent?)] = [
            (#"{"intent":"bokeh"}"#, .bokeh),
            (#"{"intent":"STARBURST"}"#, .starburst),
            (#"{"intent":"edge_to_edge_sharp"}"#, .edgeToEdgeSharp),
            (#"{"intent":"freeze-motion"}"#, .freezeMotion),
            (#"{"intent":"unknown_optical_mode"}"#, nil),
            (#"{"intent":null}"#, nil)
        ]
        for (json, expected) in cases {
            let decoded = try decoder.decode(Wrapper.self, from: Data(json.utf8))
            XCTAssertEqual(decoded.intent, expected)
        }

        let cmd = try decoder.decode(
            HardwareControlCommand.self,
            from: Data(#"{"mode":"autoWithBias","opticalIntent":"edge_to_edge_sharp"}"#.utf8)
        )
        XCTAssertEqual(cmd.opticalIntent, .edgeToEdgeSharp)

        let unknownCmd = try decoder.decode(
            HardwareControlCommand.self,
            from: Data(#"{"mode":"autoWithBias","opticalIntent":"laser_beam"}"#.utf8)
        )
        XCTAssertNil(unknownCmd.opticalIntent)
    }

    func testCinemaLookDirectiveCodecClampingAndToColorRecipe() throws {
        let json = """
        {
          "lutID": "cinestill_800t",
          "lutIntensity": 1.4,
          "halation": 0.9,
          "grain": 0.8,
          "exposureDelta": -2.5,
          "contrast": 1.9,
          "highlightsDelta": -0.95,
          "shadowsDelta": 0.8,
          "temperatureDelta": 3000,
          "tintDelta": -90,
          "vibrance": 0.9,
          "vignette": 0.8,
          "moodCaption": "这是一个超过十六个字的超长电影感氛围描述文案测试"
        }
        """
        let clamped = try decoder.decode(CinemaLookDirective.self, from: Data(json.utf8)).clamped()
        XCTAssertEqual(clamped.lutID, "cinestill_800t")
        XCTAssertEqual(clamped.lutIntensity, 1.0, accuracy: 1e-6)
        XCTAssertEqual(clamped.halation, 0.65, accuracy: 1e-6)
        XCTAssertEqual(clamped.grain, 0.35, accuracy: 1e-6)
        XCTAssertEqual(clamped.exposureDelta, -1.2, accuracy: 1e-6)
        XCTAssertEqual(clamped.contrast, 1.30, accuracy: 1e-6)
        XCTAssertEqual(clamped.highlightsDelta, -0.65, accuracy: 1e-6)
        XCTAssertEqual(clamped.shadowsDelta, 0.45, accuracy: 1e-6)
        XCTAssertEqual(clamped.temperatureDelta, 1200.0, accuracy: 1e-6)
        XCTAssertEqual(clamped.tintDelta, -35.0, accuracy: 1e-6)
        XCTAssertEqual(clamped.vibrance, 0.35, accuracy: 1e-6)
        XCTAssertEqual(clamped.vignette, 0.45, accuracy: 1e-6)
        XCTAssertEqual(clamped.moodCaption.count, 16)

        let recipe = clamped.toColorRecipe()
        XCTAssertEqual(recipe.styleName, clamped.moodCaption)
        XCTAssertEqual(recipe.film.lutID, "cinestill_800t")
        XCTAssertEqual(recipe.film.lutIntensity, 1.0, accuracy: 1e-6)
        XCTAssertEqual(recipe.film.halationAmount, 0.65, accuracy: 1e-6)
        XCTAssertEqual(recipe.film.grainAmount, 0.35, accuracy: 1e-6)
        XCTAssertEqual(recipe.film.vignetteIntensity, 0.45, accuracy: 1e-6)
        XCTAssertEqual(recipe.global.exposure, -1.2, accuracy: 1e-6)
        XCTAssertEqual(recipe.global.contrast, 1.30, accuracy: 1e-6)

        // Empty lutID maps to nil in ColorRecipe
        let noLUT = CinemaLookDirective(lutID: "  ", lutIntensity: 0.7, moodCaption: "素净日光").toColorRecipe()
        XCTAssertNil(noLUT.film.lutID)
        XCTAssertEqual(noLUT.styleName, "素净日光")
    }

    func testHiddenFrameSuggestionZoomSnapAndRejection() throws {
        let zooms = [0.5, 1.0, 2.0, 4.0, 8.0]

        // Valid cinema sub-frame snaps recommendedZoom in log2 space (3.2x -> 4.0x) and caps strings
        let validJSON = """
        {
          "box": { "x": 0.20, "y": 0.30, "w": 0.55, "h": 0.25 },
          "recommendedZoom": 3.2,
          "recommendedAspect": "2.39:1",
          "tag": "四倍超长电影画幅标签超限",
          "reasonShort": "夕阳斜照在窗框上形成超长电影构图说明"
        }
        """
        let decoded = try decoder.decode(HiddenFrameSuggestion.self, from: Data(validJSON.utf8))
        let snapped = try XCTUnwrap(decoded.clamped(availableZoomFactors: zooms))
        XCTAssertEqual(snapped.recommendedZoom, 4.0, accuracy: 1e-6)
        XCTAssertEqual(snapped.recommendedAspect, .ratio239x100)
        XCTAssertEqual(snapped.tag.count, 12)
        XCTAssertEqual(snapped.reasonShort.count, 14)

        // Wide 2.39:1 ribbon (w = 0.95, h = 0.40) is NOT full-frame -> accepted!
        let wideCinema = HiddenFrameSuggestion(
            box: NormalizedRect(x: 0.02, y: 0.30, w: 0.95, h: 0.40),
            recommendedZoom: 1.0,
            recommendedAspect: .ratio239x100,
            tag: "2.39电影宽银幕",
            reasonShort: "裁掉杂乱天与地"
        )
        XCTAssertNotNil(wideCinema.clamped(availableZoomFactors: zooms))

        // Reject degenerate narrow/short box (< 0.14)
        let tinyBox = HiddenFrameSuggestion(
            box: NormalizedRect(x: 0.4, y: 0.4, w: 0.12, h: 0.30),
            recommendedZoom: 4.0
        )
        XCTAssertNil(tinyBox.clamped(availableZoomFactors: zooms))

        let flatBox = HiddenFrameSuggestion(
            box: NormalizedRect(x: 0.2, y: 0.4, w: 0.50, h: 0.10),
            recommendedZoom: 2.0
        )
        XCTAssertNil(flatBox.clamped(availableZoomFactors: zooms))

        // Reject essentially full-frame box (w > 0.92 && h > 0.92)
        let fullBox = HiddenFrameSuggestion(
            box: NormalizedRect(x: 0.02, y: 0.02, w: 0.95, h: 0.95),
            recommendedZoom: 1.0
        )
        XCTAssertNil(fullBox.clamped(availableZoomFactors: zooms))

        // Reject empty availableZoomFactors
        XCTAssertNil(decoded.clamped(availableZoomFactors: []))

        // DirectorDecision decodes & clamps cinemaLook + hiddenFrame while staying backward-compatible
        let v3DecisionJSON = """
        {
          "sceneType": "night_street",
          "compositionScore": 84,
          "hardware": { "mode": "autoWithBias", "opticalIntent": "starburst" },
          "cinemaLook": { "lutID": "cinestill_800t", "lutIntensity": 0.85, "halation": 0.32, "moodCaption": "雨夜青橙 · 压光留霓虹" },
          "hiddenFrame": { "box": { "x": 0.3, "y": 0.25, "w": 0.4, "h": 0.35 }, "recommendedZoom": 2.0, "recommendedAspect": "16:9", "tag": "2× 霓虹切片", "reasonShort": "避开地面积水杂光" }
        }
        """
        let v3Decision = try decoder.decode(DirectorDecision.self, from: Data(v3DecisionJSON.utf8)).clamped()
        XCTAssertEqual(v3Decision.hardware.opticalIntent, .starburst)
        XCTAssertEqual(v3Decision.cinemaLook?.lutID, "cinestill_800t")
        XCTAssertEqual(v3Decision.cinemaLook?.moodCaption, "雨夜青橙 · 压光留霓虹")
        XCTAssertEqual(v3Decision.hiddenFrame?.recommendedAspect, .ratio16x9)
        XCTAssertEqual(v3Decision.hiddenFrame?.recommendedZoom, 2.0)
    }

    func testMasterContactSheetFilmDNAAndPresetDNARoundTrip() throws {
        // 1. MasterPrintVariant & MasterContactSheetResult
        let sheetJSON = """
        {
          "curatorNote": "三版分别呈现日光纪实、电影宽银幕与银盐黑白",
          "variants": [
            {
              "id": "v1",
              "title": "境一 · 午后胶片",
              "subtitle": "柔和暖光留白",
              "aspectBadge": "",
              "recipe": {
                "styleName": "午后胶片",
                "film": { "lutID": "kodak_portra_400", "lutIntensity": 0.9 },
                "geometry": { "aspectRatio": "3:2" }
              }
            },
            {
              "title": "",
              "subtitle": "雨夜霓虹",
              "aspectBadge": "2.39:1",
              "recipe": {
                "styleName": "夜色青橙",
                "global": { "exposure": 99.0 },
                "geometry": { "aspectRatio": "2.39:1" }
              }
            }
          ]
        }
        """
        let sheet = try decoder.decode(MasterContactSheetResult.self, from: Data(sheetJSON.utf8)).clamped()
        XCTAssertEqual(sheet.variants.count, 2)
        XCTAssertEqual(sheet.variants[0].id, "v1")
        XCTAssertEqual(sheet.variants[0].aspectBadge, "3:2")
        XCTAssertEqual(sheet.variants[1].title, "夜色青橙")
        XCTAssertEqual(sheet.variants[1].recipe.global.exposure, 3.0, accuracy: 1e-6)
        XCTAssertFalse(sheet.variants[1].id.isEmpty)

        // 2. FilmDNARecipe clamping, default lutID, 3-swatch normalization, monochrome weights & toColorRecipe()
        let dnaJSON = """
        {
          "id": "conv800",
          "name": "深宵便利店800T超过十四个字会被截断",
          "usageNote": "适合夜晚霓虹街景与雨后反光路面超过二十四个字截断测试",
          "swatches": [{ "r": 1.5, "g": -0.2, "b": 0.4 }],
          "redBand": { "hueShiftDegrees": 80, "saturationDelta": 2.0, "luminanceDelta": -1.0 },
          "skinProtection": 1.8,
          "contrast": 2.5,
          "pivot": 0.1,
          "toeLift": 0.5,
          "shoulderRoll": 0.9,
          "isMonochrome": true,
          "monochromeWeights": { "r": 0.6, "g": 0.6, "b": 0.0 },
          "shadowTintHue": 420,
          "shadowTintSat": 0.9,
          "highlightTintHue": -30,
          "highlightTintSat": 0.8,
          "halation": 0.95,
          "grain": 0.7,
          "vignette": 0.9,
          "preferredEVBias": -2.5,
          "preferredOpticalIntent": "starburst"
        }
        """
        let dna = try decoder.decode(FilmDNARecipe.self, from: Data(dnaJSON.utf8)).clamped()
        XCTAssertEqual(dna.id, "conv800")
        XCTAssertEqual(dna.lutID, "dna_conv800")
        XCTAssertEqual(dna.name.count, 14)
        XCTAssertEqual(dna.usageNote.count, 24)
        XCTAssertEqual(dna.swatches.count, 3)
        XCTAssertEqual(dna.swatches[0], FilmDNASwatch(r: 1.0, g: 0.0, b: 0.4))
        XCTAssertEqual(dna.redBand.hueShiftDegrees, 35.0, accuracy: 1e-6)
        XCTAssertEqual(dna.redBand.saturationDelta, 0.65, accuracy: 1e-6)
        XCTAssertEqual(dna.redBand.luminanceDelta, -0.35, accuracy: 1e-6)
        XCTAssertEqual(dna.skinProtection, 1.0, accuracy: 1e-6)
        XCTAssertEqual(dna.contrast, 1.45, accuracy: 1e-6)
        XCTAssertEqual(dna.pivot, 0.25, accuracy: 1e-6)
        XCTAssertEqual(dna.toeLift, 0.10, accuracy: 1e-6)
        XCTAssertEqual(dna.shoulderRoll, 0.35, accuracy: 1e-6)
        XCTAssertTrue(dna.isMonochrome)
        let weightSum = dna.monochromeWeights.r + dna.monochromeWeights.g + dna.monochromeWeights.b
        XCTAssertEqual(weightSum, 1.0, accuracy: 1e-6)
        XCTAssertEqual(dna.monochromeWeights.r, 0.5, accuracy: 1e-6)
        XCTAssertEqual(dna.monochromeWeights.g, 0.5, accuracy: 1e-6)
        XCTAssertEqual(dna.shadowTintHue, 360.0, accuracy: 1e-6)
        XCTAssertEqual(dna.shadowTintSat, 0.45, accuracy: 1e-6)
        XCTAssertEqual(dna.highlightTintHue, 0.0, accuracy: 1e-6)
        XCTAssertEqual(dna.highlightTintSat, 0.45, accuracy: 1e-6)
        XCTAssertEqual(dna.halation, 0.60, accuracy: 1e-6)
        XCTAssertEqual(dna.grain, 0.35, accuracy: 1e-6)
        XCTAssertEqual(dna.vignette, 0.40, accuracy: 1e-6)
        XCTAssertEqual(dna.preferredEVBias, -1.2, accuracy: 1e-6)
        XCTAssertEqual(dna.preferredOpticalIntent, .starburst)

        // Zero monochrome weights fallback to defaultMonochromeWeights
        XCTAssertEqual(FilmDNASwatch(r: 0, g: 0, b: 0).normalizedWeights(), .defaultMonochromeWeights)

        // Monochrome DNA MUST enforce lutIntensity == 1.0 and halationAmount == 0.0 (zero color/red-halation leak)
        let monoRecipe = dna.toColorRecipe()
        XCTAssertEqual(monoRecipe.film.lutID, "dna_conv800")
        XCTAssertEqual(monoRecipe.film.lutIntensity, 1.0, accuracy: 1e-6)
        XCTAssertEqual(monoRecipe.film.halationAmount, 0.0, accuracy: 1e-6)
        XCTAssertEqual(monoRecipe.film.grainAmount, 0.35, accuracy: 1e-6)
        XCTAssertEqual(monoRecipe.film.vignetteIntensity, 0.40, accuracy: 1e-6)
        XCTAssertEqual(monoRecipe.global, .identity)

        // Color DNA preserves lutIntensity == 0.92 and clamped halationAmount
        var colorDNA = dna
        colorDNA.isMonochrome = false
        let colorRecipe = colorDNA.toColorRecipe()
        XCTAssertEqual(colorRecipe.film.lutID, "dna_conv800")
        XCTAssertEqual(colorRecipe.film.lutIntensity, 0.92, accuracy: 1e-6)
        XCTAssertEqual(colorRecipe.film.halationAmount, 0.60, accuracy: 1e-6)
        XCTAssertEqual(colorRecipe.film.grainAmount, 0.35, accuracy: 1e-6)
        XCTAssertEqual(colorRecipe.film.vignetteIntensity, 0.40, accuracy: 1e-6)
        XCTAssertEqual(colorRecipe.global, .identity)

        // 3. UserPresetDTO.filmDNA round-trip + backward compatibility when filmDNA is absent
        let dnaPreset = UserPresetDTO(name: dna.name, recipe: monoRecipe, isPinnedToViewfinder: true, filmDNA: dna)
        let encodedPreset = try encoder.encode(dnaPreset)
        let decodedPreset = try decoder.decode(UserPresetDTO.self, from: encodedPreset)
        XCTAssertEqual(decodedPreset.filmDNA, dna)
        XCTAssertEqual(decodedPreset.recipe.film.lutID, "dna_conv800")
    }

    func testColorRecipeInterpolatedToOtherSmoothLUTTransitions() {
        let recipeA = ColorRecipe(
            styleName: "日落暖金",
            global: GlobalAdjustments(exposure: 0.4, contrast: 1.20, temperatureDelta: 400),
            splitTone: SplitToneAdjustments(shadowHue: 350, shadowSaturation: 0.20, highlightHue: 30, highlightSaturation: 0.10, balance: -0.2),
            film: FilmAdjustments(grainAmount: 0.20, grainSize: 1.20, halationAmount: 0.40, vignetteIntensity: 0.30, lutID: "kodak_portra_400", lutIntensity: 0.80)
        )
        let recipeB = ColorRecipe(
            styleName: "夜色青橙",
            global: GlobalAdjustments(exposure: -0.4, contrast: 1.00, temperatureDelta: -400),
            splitTone: SplitToneAdjustments(shadowHue: 10, shadowSaturation: 0.40, highlightHue: 210, highlightSaturation: 0.20, balance: 0.4),
            film: FilmAdjustments(grainAmount: 0.10, grainSize: 1.00, halationAmount: 0.10, vignetteIntensity: 0.10, lutID: "cinestill_800t", lutIntensity: 1.00)
        )

        // 1. Neutral -> LUT: continuous ramp across full 0...1 retaining target lutID
        let n0 = ColorRecipe.identity.interpolated(to: recipeA, t: 0.0)
        let n25 = ColorRecipe.identity.interpolated(to: recipeA, t: 0.25)
        let n50 = ColorRecipe.identity.interpolated(to: recipeA, t: 0.50)
        let n75 = ColorRecipe.identity.interpolated(to: recipeA, t: 0.75)
        let n100 = ColorRecipe.identity.interpolated(to: recipeA, t: 1.0)

        XCTAssertEqual(n0, .identity)
        XCTAssertEqual(n25.film.lutID, "kodak_portra_400")
        XCTAssertEqual(n25.film.lutIntensity, 0.20, accuracy: 1e-6)
        XCTAssertEqual(n50.film.lutID, "kodak_portra_400")
        XCTAssertEqual(n50.film.lutIntensity, 0.40, accuracy: 1e-6)
        XCTAssertEqual(n75.film.lutID, "kodak_portra_400")
        XCTAssertEqual(n75.film.lutIntensity, 0.60, accuracy: 1e-6)
        XCTAssertEqual(n100, recipeA)
        XCTAssertEqual(n50.global.exposure, 0.20, accuracy: 1e-6)
        XCTAssertEqual(n50.global.contrast, 1.10, accuracy: 1e-6)
        XCTAssertEqual(n50.splitTone.shadowHue, 350.0, accuracy: 1e-6) // zero-sat start adopts target hue cleanly

        // 2. LUT -> Neutral: continuous fade down across 0...1
        let back25 = recipeA.interpolated(to: .identity, t: 0.25)
        let back75 = recipeA.interpolated(to: .identity, t: 0.75)
        XCTAssertEqual(back25.film.lutID, "kodak_portra_400")
        XCTAssertEqual(back25.film.lutIntensity, 0.60, accuracy: 1e-6)
        XCTAssertEqual(back75.film.lutID, "kodak_portra_400")
        XCTAssertEqual(back75.film.lutIntensity, 0.20, accuracy: 1e-6)

        // 3. Distinct LUT A -> LUT B: fades A to 0 at t=0.5, develops B over 0.5...1.0
        let ab25 = recipeA.interpolated(to: recipeB, t: 0.25)
        let ab50 = recipeA.interpolated(to: recipeB, t: 0.50)
        let ab75 = recipeA.interpolated(to: recipeB, t: 0.75)
        XCTAssertEqual(ab25.film.lutID, "kodak_portra_400")
        XCTAssertEqual(ab25.film.lutIntensity, 0.40, accuracy: 1e-6)
        XCTAssertEqual(ab50.film.lutID, "cinestill_800t")
        XCTAssertEqual(ab50.film.lutIntensity, 0.0, accuracy: 1e-6)
        XCTAssertEqual(ab75.film.lutID, "cinestill_800t")
        XCTAssertEqual(ab75.film.lutIntensity, 0.50, accuracy: 1e-6)
        // Shortest-arc hue lerp: 350° -> 10° at t=0.5 passes through 0° (NOT 180°!)
        XCTAssertEqual(ab50.splitTone.shadowHue, 0.0, accuracy: 1e-6)
        XCTAssertEqual(ab50.global.exposure, 0.0, accuracy: 1e-6)
        XCTAssertEqual(ab50.global.temperatureDelta, 0.0, accuracy: 1e-6)

        // 4. Same LUT: linear lutIntensity ramp
        var recipeAStrong = recipeA
        recipeAStrong.film.lutIntensity = 1.0
        let sameMid = recipeA.interpolated(to: recipeAStrong, t: 0.5)
        XCTAssertEqual(sameMid.film.lutID, "kodak_portra_400")
        XCTAssertEqual(sameMid.film.lutIntensity, 0.90, accuracy: 1e-6)
    }
}
