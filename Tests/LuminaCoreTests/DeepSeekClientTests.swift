import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import LuminaCore

// MARK: - Mock URLProtocol

private final class MockHandlerRegistry: @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest, Data) async throws -> (HTTPURLResponse, Data)

    static let shared = MockHandlerRegistry()

    private let lock = NSLock()
    private var handlers: [String: Handler] = [:]

    func register(host: String, handler: @escaping Handler) {
        lock.lock()
        handlers[host] = handler
        lock.unlock()
    }

    func unregister(host: String) {
        lock.lock()
        handlers.removeValue(forKey: host)
        lock.unlock()
    }

    func handler(for host: String?) -> Handler? {
        guard let host else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return handlers[host]
    }
}

private final class MockDeepSeekURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = MockHandlerRegistry.Handler

    static func registerHandler(for host: String, handler: @escaping Handler) {
        MockHandlerRegistry.shared.register(host: host, handler: handler)
    }

    static func unregisterHandler(for host: String) {
        MockHandlerRegistry.shared.unregister(host: host)
    }

    private let taskLock = NSLock()
    private var activeTask: Task<Void, Never>?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let capturedRequest = request
        let bodyData = Self.extractBodyData(from: capturedRequest)
        guard let handler = MockHandlerRegistry.shared.handler(for: capturedRequest.url?.host) else {
            client?.urlProtocol(
                self,
                didFailWithError: URLError(.cannotFindHost)
            )
            return
        }

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let (response, data) = try await handler(capturedRequest, bodyData)
                if Task.isCancelled {
                    self.client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
                    return
                }
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: data)
                self.client?.urlProtocolDidFinishLoading(self)
            } catch is CancellationError {
                self.client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
            } catch {
                self.client?.urlProtocol(self, didFailWithError: error)
            }
        }
        taskLock.lock()
        activeTask = task
        taskLock.unlock()
    }

    override func stopLoading() {
        taskLock.lock()
        let task = activeTask
        activeTask = nil
        taskLock.unlock()
        task?.cancel()
    }

    private static func extractBodyData(from request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return Data()
        }
        stream.open()
        defer { stream.close() }

        var data = Data()
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }

        while stream.hasBytesAvailable {
            let readCount = stream.read(buffer, maxLength: bufferSize)
            if readCount > 0 {
                data.append(buffer, count: readCount)
            } else {
                break
            }
        }
        return data
    }
}

// MARK: - Captured Request Box

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initial: Value) {
        self.storage = initial
    }

    func set(_ value: Value) {
        lock.lock()
        storage = value
        lock.unlock()
    }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

// MARK: - DeepSeekClientTests

final class DeepSeekClientTests: XCTestCase {
    private var registeredHosts: [String] = []

    override func tearDown() {
        for host in registeredHosts {
            MockDeepSeekURLProtocol.unregisterHandler(for: host)
        }
        registeredHosts.removeAll()
        super.tearDown()
    }

    // MARK: - Helpers

    private func makeMockClient(
        apiKey: String? = "sk-test-lumina-key",
        pathPrefix: String = "",
        handler: @escaping MockDeepSeekURLProtocol.Handler
    ) -> (DeepSeekClient, URL) {
        let host = "mock-\(UUID().uuidString.lowercased()).deepseek.test"
        registeredHosts.append(host)
        MockDeepSeekURLProtocol.registerHandler(for: host, handler: handler)

        let baseURL = URL(string: "https://\(host)\(pathPrefix)")!
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [MockDeepSeekURLProtocol.self]
        let session = URLSession(configuration: sessionConfig)

        let config = DeepSeekConfiguration(
            baseURL: baseURL,
            model: DeepSeekConfiguration.defaultModel
        )
        let client = DeepSeekClient(
            apiKey: apiKey,
            configuration: config,
            session: session
        )
        return (client, baseURL)
    }

    private static func makeChatCompletionResponse(
        content: String,
        reasoningContent: String? = nil,
        statusCode: Int = 200,
        url: URL
    ) throws -> (HTTPURLResponse, Data) {
        let chatResponse = DeepSeekChatResponse(
            id: "chatcmpl-test-1",
            object: "chat.completion",
            created: 1_735_084_800,
            model: "deepseek-flash",
            choices: [
                .init(
                    index: 0,
                    message: .init(
                        role: "assistant",
                        content: content,
                        reasoningContent: reasoningContent
                    ),
                    finishReason: "stop"
                )
            ],
            usage: .init(
                promptTokens: 320,
                completionTokens: 140,
                totalTokens: 460
            )
        )
        let data = try JSONEncoder().encode(chatResponse)
        let http = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (http, data)
    }

    private func makeSyntheticPNGData(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw ImageEncoderError.resizeFailed
        }

        context.setFillColor(red: 0.85, green: 0.45, blue: 0.20, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 0.15, green: 0.35, blue: 0.75, alpha: 1.0)
        context.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))

        guard let cgImage = context.makeImage() else {
            throw ImageEncoderError.resizeFailed
        }

        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            output as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw ImageEncoderError.jpegEncodingFailed
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw ImageEncoderError.jpegEncodingFailed
        }
        return output as Data
    }

    private func imageDimensions(fromJPEGDataURI uri: String) -> (Int, Int)? {
        let prefix = "data:image/jpeg;base64,"
        guard uri.hasPrefix(prefix) else { return nil }
        let base64 = String(uri.dropFirst(prefix.count))
        guard let data = Data(base64Encoded: base64),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return (image.width, image.height)
    }

    // MARK: - 1. Viewfinder Director Payload & Parsing Tests

    func testAnalyzeViewfinderSendsExactDeepSeekFlashPayloadAndClampsDecision() async throws {
        let capturedRequest = LockedBox<URLRequest?>(nil)
        let capturedBody = LockedBox<Data?>(nil)

        let rawModelJSON = """
        {
          "sceneType": "sunset_portrait",
          "compositionScore": 74,
          "tip": "往右移",
          "guideBox": { "x": 0.80, "y": -0.20, "w": 0.50, "h": 0.60 },
          "guidance": {
            "direction": "right",
            "amount": "small",
            "currentSubjectPoint": { "x": 0.42, "y": 0.48 },
            "targetPoint": { "x": 0.52, "y": 0.46 },
            "pitchDeltaDegrees": 0.5,
            "rollDeltaDegrees": 0.0,
            "yawDeltaDegrees": 4.5,
            "shortLabel": "往右移",
            "isAligned": false
          },
          "hardware": {
            "mode": "aperturePriority",
            "zoomFactor": 2.0,
            "evBias": -0.7,
            "targetAperture": 1.8,
            "targetShutterSeconds": null,
            "targetISO": null,
            "whiteBalanceKelvin": 6200,
            "whiteBalanceTint": 5,
            "focusPoint": { "x": 0.51, "y": 1.25 },
            "focusLensPosition": null
          },
          "suggestedPresetName": "温柔日落",
          "livePreviewRecipe": null
        }
        """

        let (client, _) = makeMockClient { request, body in
            capturedRequest.set(request)
            capturedBody.set(body)
            return try Self.makeChatCompletionResponse(
                content: rawModelJSON,
                url: request.url!
            )
        }

        let inputImage = try makeSyntheticPNGData(width: 2000, height: 1000)
        let telemetry = CameraTelemetry(
            iso: 125,
            shutterSeconds: 1.0 / 250.0,
            aperture: 1.48,
            evBias: 0.0,
            exposureTargetOffset: 0.1,
            zoomFactor: 1.0,
            equivalentFocalLengthMM: 24,
            kelvin: 5400,
            tint: 0,
            focusLensPosition: 0.65,
            highlightClipPct: 12.5,
            shadowClipPct: 1.2,
            meanLuma: 0.58
        )

        let decision = try await client.analyzeViewfinder(
            imageData: inputImage,
            telemetry: telemetry,
            capabilities: .iPhone18ProMain,
            userIntent: "把晚霞拍金黄一点"
        )

        // Verify HTTP headers & path
        let req = try XCTUnwrap(capturedRequest.get())
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertTrue(req.url?.path.hasSuffix("/chat/completions") == true)
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test-lumina-key")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/json")

        // Verify exact JSON wire payload
        let bodyData = try XCTUnwrap(capturedBody.get())
        let jsonObj = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(jsonObj["model"] as? String, "deepseek-flash")
        XCTAssertEqual(jsonObj["max_tokens"] as? Int, 650)
        XCTAssertEqual(try XCTUnwrap(jsonObj["temperature"] as? Double), 0.1, accuracy: 0.0001)

        let thinking = try XCTUnwrap(jsonObj["thinking"] as? [String: Any])
        XCTAssertEqual(thinking["type"] as? String, "disabled")
        XCTAssertNil(thinking["reasoning_effort"])

        let responseFormat = try XCTUnwrap(jsonObj["response_format"] as? [String: Any])
        XCTAssertEqual(responseFormat["type"] as? String, "json_object")

        // Verify decoded request messages & image spec (512px max edge, detail: "low")
        let decodedReq = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodyData)
        XCTAssertEqual(decodedReq.messages.count, 2)
        XCTAssertEqual(decodedReq.messages[0].role, .system)
        XCTAssertEqual(decodedReq.messages[1].role, .user)

        guard case .parts(let parts) = decodedReq.messages[1].content else {
            return XCTFail("Expected multimodal parts for viewfinder user message")
        }
        XCTAssertEqual(parts.count, 2)
        if case .text(let promptText) = parts[0] {
            XCTAssertTrue(promptText.contains("把晚霞拍金黄一点"))
            XCTAssertTrue(promptText.contains("1.48"))
            XCTAssertTrue(promptText.contains("12.5"))
        } else {
            XCTFail("Expected text part first")
        }

        if case .imageURL(let imageURL) = parts[1] {
            XCTAssertEqual(imageURL.detail, .low)
            XCTAssertTrue(imageURL.url.hasPrefix("data:image/jpeg;base64,"))
            let dims = try XCTUnwrap(imageDimensions(fromJPEGDataURI: imageURL.url))
            XCTAssertEqual(dims.0, 512)
            XCTAssertEqual(dims.1, 256)
        } else {
            XCTFail("Expected image_url part second")
        }

        // Verify parsed & clamped DirectorDecision + SpatialGuidance
        XCTAssertEqual(decision.sceneType, "sunset_portrait")
        XCTAssertEqual(decision.compositionScore, 74)
        XCTAssertEqual(decision.tip, "往右移")
        let guidance = try XCTUnwrap(decision.guidance)
        XCTAssertEqual(guidance.direction, .right)
        XCTAssertEqual(guidance.amount, .small)
        XCTAssertEqual(guidance.shortLabel, "往右移")
        XCTAssertFalse(guidance.isAligned)
        XCTAssertEqual(guidance.yawDeltaDegrees, 4.5, accuracy: 0.0001)
        XCTAssertEqual(decision.hardware.mode, .aperturePriority)
        XCTAssertEqual(decision.hardware.zoomFactor, 2.0)
        XCTAssertEqual(decision.hardware.evBias, -0.7)
        XCTAssertEqual(decision.hardware.targetAperture, 1.8)
        XCTAssertEqual(decision.hardware.whiteBalanceKelvin, 6200)
        XCTAssertEqual(decision.hardware.focusPoint, NormalizedPoint(x: 0.51, y: 1.0)) // y clamped from 1.25
        let guideBox = try XCTUnwrap(decision.guideBox)
        XCTAssertEqual(guideBox.x, 0.80, accuracy: 0.0001)
        XCTAssertEqual(guideBox.y, 0.0, accuracy: 0.0001) // clamped from -0.20
        XCTAssertEqual(guideBox.w, 0.20, accuracy: 0.0001) // clamped to 1.0 - 0.80
        XCTAssertEqual(decision.suggestedPresetName, "温柔日落")

        let usage = await client.lastUsage
        XCTAssertEqual(usage?.totalTokens, 460)
    }

    // MARK: - 2. Darkroom Grading (Thinking Enabled vs Disabled)

    func testGenerateColorRecipeWithThinkingEnabledOmitsTemperatureAndUses1024pxAutoDetail() async throws {
        let capturedBody = LockedBox<Data?>(nil)

        let recipeJSON = """
        {
          "styleName": "富士 Classic Chrome 蓝调",
          "explanation": "压低高光霓虹保留色彩层次，阴影微冷，主体面部单独提亮",
          "global": {
            "exposure": 9.5,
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
            "cropScale": 0.05
          }
        }
        """

        let (client, _) = makeMockClient(pathPrefix: "/v1") { request, body in
            capturedBody.set(body)
            XCTAssertEqual(request.url?.path, "/v1/chat/completions")
            return try Self.makeChatCompletionResponse(
                content: recipeJSON,
                reasoningContent: "Checking highlight clipping and neon saturation...",
                url: request.url!
            )
        }

        let inputImage = try makeSyntheticPNGData(width: 1500, height: 3000)
        let recipe = try await client.generateColorRecipe(
            imageData: inputImage,
            telemetry: .neutral,
            userIntent: "电影感胶片色调",
            enableThinking: true
        )

        let bodyData = try XCTUnwrap(capturedBody.get())
        let jsonObj = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(jsonObj["model"] as? String, "deepseek-flash")
        XCTAssertEqual(jsonObj["max_tokens"] as? Int, 1200)
        XCTAssertNil(jsonObj["temperature"], "temperature must be omitted when thinking is enabled")

        let thinking = try XCTUnwrap(jsonObj["thinking"] as? [String: Any])
        XCTAssertEqual(thinking["type"] as? String, "enabled")
        XCTAssertEqual(thinking["reasoning_effort"] as? String, "low")

        let responseFormat = try XCTUnwrap(jsonObj["response_format"] as? [String: Any])
        XCTAssertEqual(responseFormat["type"] as? String, "json_object")

        // Verify 1024px portrait downscaling and detail: "auto"
        let decodedReq = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodyData)
        guard case .parts(let parts) = decodedReq.messages[1].content,
              case .imageURL(let imageURL) = parts[1] else {
            return XCTFail("Expected multimodal image part")
        }
        XCTAssertEqual(imageURL.detail, .auto)
        let dims = try XCTUnwrap(imageDimensions(fromJPEGDataURI: imageURL.url))
        XCTAssertEqual(dims.0, 512)
        XCTAssertEqual(dims.1, 1024)

        // Verify clamping and reasoning capture
        XCTAssertEqual(recipe.styleName, "富士 Classic Chrome 蓝调")
        XCTAssertEqual(recipe.global.exposure, 3.0, accuracy: 0.0001) // clamped from 9.5
        XCTAssertEqual(recipe.global.temperatureDelta, -280, accuracy: 0.0001)
        XCTAssertEqual(recipe.geometry.aspectRatio, .ratio16x9)
        XCTAssertEqual(recipe.geometry.cropScale, 0.25, accuracy: 0.0001) // clamped from 0.05

        let reasoning = await client.lastReasoningContent
        XCTAssertEqual(reasoning, "Checking highlight clipping and neon saturation...")
    }

    func testGenerateColorRecipeWithThinkingDisabledSetsFastModeAndTemperature() async throws {
        let capturedBody = LockedBox<Data?>(nil)
        let (client, _) = makeMockClient { request, body in
            capturedBody.set(body)
            return try Self.makeChatCompletionResponse(
                content: #"{"styleName":"Fast Clean","global":{"contrast":1.05}}"#,
                url: request.url!
            )
        }

        let inputImage = try makeSyntheticPNGData(width: 600, height: 400)
        let recipe = try await client.generateColorRecipe(
            imageData: inputImage,
            telemetry: nil,
            userIntent: nil,
            enableThinking: false
        )

        let bodyData = try XCTUnwrap(capturedBody.get())
        let jsonObj = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let thinking = try XCTUnwrap(jsonObj["thinking"] as? [String: Any])
        XCTAssertEqual(thinking["type"] as? String, "disabled")
        XCTAssertNil(thinking["reasoning_effort"])
        XCTAssertEqual(try XCTUnwrap(jsonObj["temperature"] as? Double), 0.2, accuracy: 0.0001)

        XCTAssertEqual(recipe.styleName, "Fast Clean")
        XCTAssertEqual(recipe.global.contrast, 1.05, accuracy: 0.0001)
        XCTAssertEqual(recipe.splitTone, .identity)
    }

    // MARK: - 3. Multi-turn Refinement Without Image Duplication

    func testRefineColorRecipeDoesNotResendImageAndPreservesConversationHistory() async throws {
        let capturedBody = LockedBox<Data?>(nil)

        let baseline = ColorRecipe(
            styleName: "日落暖金",
            explanation: "暖金高光",
            global: GlobalAdjustments(exposure: -0.1, contrast: 1.08, shadows: 0.20),
            film: FilmAdjustments(grainAmount: 0.24, grainSize: 1.1, halationAmount: 0.20, vignetteIntensity: 0.25)
        )

        let refinedJSON = """
        {
          "styleName": "日落暖金（微调）",
          "explanation": "暗部提亮且颗粒减半",
          "global": {
            "exposure": -0.1,
            "contrast": 1.08,
            "shadows": 0.45
          },
          "film": {
            "grainAmount": 0.12,
            "grainSize": 1.1,
            "halationAmount": 0.20,
            "vignetteIntensity": 0.25
          }
        }
        """

        let (client, _) = makeMockClient { request, body in
            capturedBody.set(body)
            return try Self.makeChatCompletionResponse(content: refinedJSON, url: request.url!)
        }

        let history: [ChatTurnDTO] = [
            ChatTurnDTO(role: .user, text: "调成温暖电影感"),
            ChatTurnDTO(role: .assistant, text: "已生成日落暖金配方", resultingRecipe: baseline)
        ]

        let refined = try await client.refineColorRecipe(
            currentRecipe: baseline,
            conversationHistory: history,
            userIntent: "暗部再亮一点，颗粒减半",
            enableThinking: true
        )

        let bodyData = try XCTUnwrap(capturedBody.get())
        let bodyString = try XCTUnwrap(String(data: bodyData, encoding: .utf8))

        // Critical invariant: ZERO image_url or base64 image data resent in follow-up turn
        XCTAssertFalse(bodyString.contains("image_url"))
        XCTAssertFalse(bodyString.contains("data:image/jpeg;base64"))

        let decodedReq = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodyData)
        XCTAssertEqual(decodedReq.thinking, .enabled(effort: .low))
        XCTAssertNil(decodedReq.temperature)
        XCTAssertEqual(decodedReq.maxTokens, 1200)
        XCTAssertEqual(decodedReq.responseFormat, .jsonObject)
        // system + 2 history turns + final refinement user turn = 4 messages
        XCTAssertEqual(decodedReq.messages.count, 4)
        for msg in decodedReq.messages {
            if case .parts = msg.content {
                XCTFail("Multi-turn refinement must use text-only messages without image parts")
            }
        }
        if case .text(let lastUserPrompt) = decodedReq.messages.last?.content {
            XCTAssertTrue(lastUserPrompt.contains("暗部再亮一点，颗粒减半"))
            XCTAssertTrue(lastUserPrompt.contains("0.24"))
        } else {
            XCTFail("Expected text content for refinement user message")
        }

        XCTAssertEqual(refined.global.shadows, 0.45, accuracy: 0.0001)
        XCTAssertEqual(refined.film.grainAmount, 0.12, accuracy: 0.0001)
    }

    // MARK: - 4. Burst Selection Protocol & Validation

    func testSelectBestBurstShotSendsAllFramesAndValidatesBounds() async throws {
        let capturedBody = LockedBox<Data?>(nil)

        // Deliberately return an out-of-range bestIndex (99) and an invalid ranking index (5)
        // to verify `validated(shotCount: 3)` clamps cleanly.
        let burstJSON = """
        {
          "bestIndex": 99,
          "summary": "第 3 张最清晰自然",
          "rankings": [
            { "index": 2, "score": 94, "note": "眼神自然、焦点锐利" },
            { "index": 0, "score": 78, "note": "略微闭眼" },
            { "index": 1, "score": 71, "note": "手部动态模糊" },
            { "index": 5, "score": 99, "note": "幻觉索引应被过滤" }
          ]
        }
        """

        let (client, _) = makeMockClient { request, body in
            capturedBody.set(body)
            return try Self.makeChatCompletionResponse(content: burstJSON, url: request.url!)
        }

        let img1 = try makeSyntheticPNGData(width: 1200, height: 800)
        let img2 = try makeSyntheticPNGData(width: 1200, height: 800)
        let img3 = try makeSyntheticPNGData(width: 1200, height: 800)

        let result = try await client.selectBestBurstShot(
            images: [img1, img2, img3],
            userIntent: "选表情最自然的一张"
        )

        let bodyData = try XCTUnwrap(capturedBody.get())
        let jsonObj = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(jsonObj["max_tokens"] as? Int, 800)
        XCTAssertNil(jsonObj["temperature"])
        let thinking = try XCTUnwrap(jsonObj["thinking"] as? [String: Any])
        XCTAssertEqual(thinking["type"] as? String, "enabled")
        XCTAssertEqual(thinking["reasoning_effort"] as? String, "low")

        let decodedReq = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodyData)
        guard case .parts(let parts) = decodedReq.messages[1].content else {
            return XCTFail("Expected multimodal parts for burst selection")
        }
        let imageParts = parts.compactMap { part -> DeepSeekImageURL? in
            if case .imageURL(let url) = part { return url }
            return nil
        }
        XCTAssertEqual(imageParts.count, 3)
        for imagePart in imageParts {
            XCTAssertEqual(imagePart.detail, .low)
            let dims = try XCTUnwrap(imageDimensions(fromJPEGDataURI: imagePart.url))
            XCTAssertEqual(max(dims.0, dims.1), 512)
        }

        XCTAssertEqual(result.bestIndex, 2) // fell back to top valid ranking index
        XCTAssertEqual(result.rankings.count, 3) // hallucinated index 5 filtered out
        XCTAssertEqual(result.rankings.first?.index, 2)
        XCTAssertEqual(result.rankings.first?.score, 94)
    }

    func testSelectBestBurstShotRejectsInvalidImageCount() async throws {
        let (client, _) = makeMockClient { _, _ in
            XCTFail("Network should not be invoked for invalid burst count")
            throw URLError(.unknown)
        }

        let img = try makeSyntheticPNGData(width: 200, height: 200)

        do {
            _ = try await client.selectBestBurstShot(images: [img], userIntent: nil)
            XCTFail("Expected invalidRequest for 1 image")
        } catch let error as DeepSeekError {
            guard case .invalidRequest = error else {
                return XCTFail("Expected invalidRequest, got \(error)")
            }
        }

        do {
            _ = try await client.selectBestBurstShot(images: Array(repeating: img, count: 7), userIntent: nil)
            XCTFail("Expected invalidRequest for 7 images")
        } catch let error as DeepSeekError {
            guard case .invalidRequest = error else {
                return XCTFail("Expected invalidRequest, got \(error)")
            }
        }
    }

    // MARK: - 5. Markdown-Wrapped JSON & Sanitizer Recovery

    func testMarkdownWrappedAndThinkPrefixedJSONRecovery() async throws {
        let messyResponse = """
        <think>Evaluating sunset lighting and framing...</think>
        Here is your photography direction:
        ```json
        {
          "sceneType": "golden_hour",
          "compositionScore": 72,
          "tip": "保留 {金色} \\"暖光\\" 剪影",
          "hardware": {
            "mode": "autoWithBias",
            "evBias": -0.3
          }
        }
        ```
        Hope this helps!
        """

        let (client, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: messyResponse, url: request.url!)
        }

        let img = try makeSyntheticPNGData(width: 400, height: 300)
        let decision = try await client.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone16Main,
            userIntent: nil
        )

        XCTAssertEqual(decision.sceneType, "golden_hour")
        XCTAssertEqual(decision.compositionScore, 72)
        XCTAssertEqual(decision.tip, #"保留 {金色} "暖光" 剪影"#)
        XCTAssertEqual(decision.hardware.evBias, -0.3)
    }

    func testJSONSanitizerRejectsMalformedAndEmptyStrings() {
        XCTAssertThrowsError(try JSONSanitizer.extractJSONObjectString(from: "   \n  ")) { error in
            XCTAssertEqual(error as? JSONSanitizerError, .emptyInput)
        }
        XCTAssertThrowsError(try JSONSanitizer.extractJSONObjectString(from: "No JSON here at all")) { error in
            XCTAssertEqual(error as? JSONSanitizerError, .noJSONObjectFound)
        }
        XCTAssertThrowsError(try JSONSanitizer.extractJSONObjectString(from: #"{"unclosed": true"#)) { error in
            XCTAssertEqual(error as? JSONSanitizerError, .unbalancedBraces)
        }
    }

    // MARK: - 6. HTTP Error Mapping (401, 429, 500) & Missing API Key & testConnection

    func testHTTPErrorMappingFor401And429And500() async throws {
        let img = try makeSyntheticPNGData(width: 300, height: 200)

        // 401 Unauthorized
        let (client401, _) = makeMockClient { request, _ in
            let body = #"{"error":{"message":"Invalid API key","type":"authentication_error","code":"invalid_api_key"}}"#.data(using: .utf8)!
            let http = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (http, body)
        }
        do {
            _ = try await client401.testConnection()
            XCTFail("Expected unauthorized error")
        } catch let error as DeepSeekError {
            XCTAssertEqual(error, .unauthorized(message: "Invalid API key"))
        }

        // 429 Rate Limited with Retry-After header
        let (client429, _) = makeMockClient { request, _ in
            let body = #"{"error":{"message":"Rate limit reached","code":429}}"#.data(using: .utf8)!
            let http = HTTPURLResponse(
                url: request.url!,
                statusCode: 429,
                httpVersion: nil,
                headerFields: ["Retry-After": "15"]
            )!
            return (http, body)
        }
        do {
            _ = try await client429.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            XCTFail("Expected rateLimited error")
        } catch let error as DeepSeekError {
            XCTAssertEqual(error, .rateLimited(retryAfterSeconds: 15, message: "Rate limit reached"))
        }

        // 500 Server Error
        let (client500, _) = makeMockClient { request, _ in
            let body = #"{"error":{"message":"Upstream inference overloaded"}}"#.data(using: .utf8)!
            let http = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
            return (http, body)
        }
        do {
            _ = try await client500.generateColorRecipe(
                imageData: img,
                telemetry: nil,
                userIntent: nil,
                enableThinking: false
            )
            XCTFail("Expected serverError")
        } catch let error as DeepSeekError {
            XCTAssertEqual(error, .serverError(statusCode: 500, message: "Upstream inference overloaded"))
        }
    }

    func testMissingAPIKeyThrowsImmediatelyAndSecretStoreWorks() async throws {
        let (emptyClient, _) = makeMockClient(apiKey: "   ") { _, _ in
            XCTFail("Network should not be called when API key is missing")
            throw URLError(.unknown)
        }

        do {
            _ = try await emptyClient.testConnection()
            XCTFail("Expected missingAPIKey")
        } catch let error as DeepSeekError {
            XCTAssertEqual(error, .missingAPIKey)
        }

        // Test SecretStoreProtocol injection + testConnection success
        let host = "mock-\(UUID().uuidString.lowercased()).deepseek.test"
        registeredHosts.append(host)
        MockDeepSeekURLProtocol.registerHandler(for: host) { request, _ in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-from-keychain")
            return try Self.makeChatCompletionResponse(content: #"{"ok": true}"#, url: request.url!)
        }

        let store = InMemorySecretStore()
        try store.saveDeepSeekAPIKey("sk-from-keychain")

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [MockDeepSeekURLProtocol.self]
        let session = URLSession(configuration: sessionConfig)
        let client = DeepSeekClient(
            secretStore: store,
            configuration: DeepSeekConfiguration(baseURL: URL(string: "https://\(host)")!),
            session: session
        )

        let ok = try await client.testConnection()
        XCTAssertTrue(ok)
    }

    // MARK: - 7. ImageEncoder Resizing & No-Upscale Tests

    func testImageEncoderResizingDimensionsAndNoUpscaling() throws {
        // Landscape 2000x1000 -> maxEdge 512 => 512x256
        let landscapePNG = try makeSyntheticPNGData(width: 2000, height: 1000)
        let landscapeResult = try ImageEncoder.encode(imageData: landscapePNG, preset: .viewfinder)
        XCTAssertEqual(landscapeResult.width, 512)
        XCTAssertEqual(landscapeResult.height, 256)
        XCTAssertTrue(landscapeResult.dataURI.hasPrefix("data:image/jpeg;base64,"))
        XCTAssertFalse(landscapeResult.jpegData.isEmpty)

        // Portrait 1500x3000 -> maxEdge 1024 => 512x1024
        let portraitPNG = try makeSyntheticPNGData(width: 1500, height: 3000)
        let portraitResult = try ImageEncoder.encode(imageData: portraitPNG, preset: .darkroom)
        XCTAssertEqual(portraitResult.width, 512)
        XCTAssertEqual(portraitResult.height, 1024)

        // Smaller than maxEdge (320x240) -> stays 320x240 (never upscales)
        let smallPNG = try makeSyntheticPNGData(width: 320, height: 240)
        let smallResult = try ImageEncoder.encode(imageData: smallPNG, preset: .viewfinder)
        XCTAssertEqual(smallResult.width, 320)
        XCTAssertEqual(smallResult.height, 240)

        // Invalid data throws ImageEncoderError.invalidImageData
        XCTAssertThrowsError(try ImageEncoder.encode(imageData: Data("not-an-image".utf8), preset: .viewfinder)) { error in
            XCTAssertEqual(error as? ImageEncoderError, .invalidImageData)
        }
    }

    // MARK: - 8. DirectorRequestCoordinator Preemption

    func testDirectorRequestCoordinatorCancelsSupersededInFlightRequest() async throws {
        let requestCount = LockedBox<Int>(0)

        let (client, _) = makeMockClient { request, body in
            let current = requestCount.get() + 1
            requestCount.set(current)
            let bodyText = String(data: body, encoding: .utf8) ?? ""

            if bodyText.contains("FIRST_FRAME") {
                // Slow first request that should be cancelled when second request arrives
                try await Task.sleep(nanoseconds: 2_000_000_000)
                return try Self.makeChatCompletionResponse(
                    content: #"{"sceneType":"stale_first","compositionScore":10,"tip":"old"}"#,
                    url: request.url!
                )
            } else {
                // Fast second request
                try await Task.sleep(nanoseconds: 20_000_000)
                return try Self.makeChatCompletionResponse(
                    content: #"{"sceneType":"fresh_second","compositionScore":95,"tip":"new"}"#,
                    url: request.url!
                )
            }
        }

        let coordinator = DirectorRequestCoordinator(client: client)
        let img = try makeSyntheticPNGData(width: 320, height: 240)

        let firstTask = Task<DirectorDecision, Error> {
            try await coordinator.requestAnalysis(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                userIntent: "FIRST_FRAME"
            )
        }

        // Give the first request a moment to enter flight
        try await Task.sleep(nanoseconds: 50_000_000)

        let secondDecision = try await coordinator.requestAnalysis(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone18ProMain,
            userIntent: "SECOND_FRAME"
        )

        XCTAssertEqual(secondDecision.sceneType, "fresh_second")
        XCTAssertEqual(secondDecision.compositionScore, 95)

        do {
            _ = try await firstTask.value
            XCTFail("Expected first superseded viewfinder request to be cancelled")
        } catch let error as DeepSeekError {
            XCTAssertEqual(error, .cancelled)
        } catch is CancellationError {
            // Also acceptable if Swift Task cancellation surfaces directly
        }
    }

    // MARK: - 9. Additional Production Edge Cases

    func testConfigurationURLResolutionAndValidation() throws {
        let defaultURL = try DeepSeekConfiguration().chatCompletionsURL()
        XCTAssertEqual(defaultURL.absoluteString, "https://api.deepseek.com/chat/completions")

        let trailingSlash = try DeepSeekConfiguration(
            baseURL: URL(string: "https://api.deepseek.com/")!
        ).chatCompletionsURL()
        XCTAssertEqual(trailingSlash.absoluteString, "https://api.deepseek.com/chat/completions")

        let v1Proxy = try DeepSeekConfiguration(
            baseURL: URL(string: "https://proxy.example.com/v1/")!
        ).chatCompletionsURL()
        XCTAssertEqual(v1Proxy.absoluteString, "https://proxy.example.com/v1/chat/completions")

        let alreadyFull = try DeepSeekConfiguration(
            baseURL: URL(string: "https://api.deepseek.com/chat/completions")!
        ).chatCompletionsURL()
        XCTAssertEqual(alreadyFull.absoluteString, "https://api.deepseek.com/chat/completions")

        let invalidScheme = DeepSeekConfiguration(baseURL: URL(string: "ftp://api.deepseek.com")!)
        XCTAssertThrowsError(try invalidScheme.chatCompletionsURL()) { error in
            guard case DeepSeekError.invalidBaseURL = error else {
                return XCTFail("Expected invalidBaseURL, got \(error)")
            }
        }
    }

    func testJSONSanitizerHandlesBOMProseBracesAndEscapedBackslashes() throws {
        let input = "\u{FEFF}Note {draft}: {\"tip\": \"end slash \\\\\", \"nested\": {\"ok\": true}} trailing"
        let extracted = try JSONSanitizer.extractJSONObjectString(from: input)
        XCTAssertEqual(extracted, #"{"tip": "end slash \\", "nested": {"ok": true}}"#)

        let data = try JSONSanitizer.extractJSONObjectData(from: input)
        let dict = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(dict["tip"] as? String, #"end slash \"#)
    }

    func testTimeoutEmptyResponseMalformedPayloadAndEmptyRefinementErrors() async throws {
        let img = try makeSyntheticPNGData(width: 240, height: 180)

        // Timeout mapping
        let (timeoutClient, _) = makeMockClient { _, _ in
            throw URLError(.timedOut)
        }
        do {
            _ = try await timeoutClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            XCTFail("Expected timeout error")
        } catch let error as DeepSeekError {
            XCTAssertEqual(error, .timeout)
        }

        // Empty response content
        let (emptyContentClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: "   ", url: request.url!)
        }
        do {
            _ = try await emptyContentClient.generateColorRecipe(
                imageData: img,
                telemetry: nil,
                userIntent: nil,
                enableThinking: false
            )
            XCTFail("Expected emptyResponse error")
        } catch let error as DeepSeekError {
            XCTAssertEqual(error, .emptyResponse)
        }

        // Non-JSON payload from model
        let (garbageClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: "Sorry, cannot help.", url: request.url!)
        }
        do {
            _ = try await garbageClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            XCTFail("Expected invalidJSON error")
        } catch let error as DeepSeekError {
            guard case .invalidJSON = error else {
                return XCTFail("Expected invalidJSON, got \(error)")
            }
        }

        // Empty refinement instruction
        do {
            _ = try await garbageClient.refineColorRecipe(
                currentRecipe: .identity,
                conversationHistory: [],
                userIntent: "   \n  ",
                enableThinking: true
            )
            XCTFail("Expected invalidRequest for empty refinement intent")
        } catch let error as DeepSeekError {
            guard case .invalidRequest = error else {
                return XCTFail("Expected invalidRequest, got \(error)")
            }
        }
    }

    func testImageEncoderAppliesEXIFOrientation() throws {
        // Create 1600x800 image tagged with EXIF Orientation 6 (90° CW -> oriented 800x1600 portrait)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: 1600,
            height: 800,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ))
        context.setFillColor(red: 0.2, green: 0.6, blue: 0.8, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: 1600, height: 800))
        let cgImage = try XCTUnwrap(context.makeImage())

        let orientedJPEG = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(
            orientedJPEG as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ))
        let props: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImageDestinationLossyCompressionQuality: 0.9
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let encoded = try ImageEncoder.encode(imageData: orientedJPEG as Data, preset: .viewfinder)
        XCTAssertEqual(encoded.width, 256)
        XCTAssertEqual(encoded.height, 512)
    }

    func testRuntimeConfigurationAndAPIKeyUpdate() async throws {
        let capturedAuth = LockedBox<String?>(nil)
        let capturedModel = LockedBox<String?>(nil)

        let (client, baseURL) = makeMockClient(apiKey: "sk-initial") { request, body in
            capturedAuth.set(request.value(forHTTPHeaderField: "Authorization"))
            if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                capturedModel.set(obj["model"] as? String)
            }
            return try Self.makeChatCompletionResponse(content: #"{"ok":true}"#, url: request.url!)
        }

        await client.updateAPIKey("sk-updated-live")
        await client.updateConfiguration(DeepSeekConfiguration(baseURL: baseURL, model: "deepseek-flash-custom"))

        let ok = try await client.testConnection()
        XCTAssertTrue(ok)
        XCTAssertEqual(capturedAuth.get(), "Bearer sk-updated-live")
        XCTAssertEqual(capturedModel.get(), "deepseek-flash-custom")
    }

    // MARK: - 10. V2 SpatialGuidance, Jargon Sanitization & Localized Chinese Errors

    func testSpatialGuidanceParsingClampingAutoAlignAndJargonSanitization() async throws {
        let img = try makeSyntheticPNGData(width: 400, height: 300)

        // 1) Extreme angles/points clamped AND jargon-laden shortLabel/tip sanitized to exact 2-4 char Chinese label
        let jargonJSON = """
        {
          "sceneType": "street_portrait",
          "compositionScore": 65,
          "tip": "按三分法黄金分割调整构图和高光曝光",
          "guidance": {
            "direction": "left",
            "amount": "medium",
            "currentSubjectPoint": { "x": 1.4, "y": -0.2 },
            "targetPoint": { "x": -0.3, "y": 1.5 },
            "pitchDeltaDegrees": 65.0,
            "rollDeltaDegrees": -90.0,
            "yawDeltaDegrees": -42.0,
            "shortLabel": "三分法构图",
            "isAligned": false
          },
          "hardware": { "mode": "autoWithBias", "evBias": -0.3 }
        }
        """
        let (jargonClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: jargonJSON, url: request.url!)
        }
        let sanitized = try await jargonClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone16Main,
            userIntent: nil
        )
        let g1 = try XCTUnwrap(sanitized.guidance)
        XCTAssertEqual(g1.direction, .left)
        XCTAssertEqual(g1.amount, .medium)
        XCTAssertEqual(g1.shortLabel, "往左移")
        XCTAssertEqual(sanitized.tip, "往左移")
        XCTAssertFalse(PromptBuilder.containsBannedJargon(g1.shortLabel))
        XCTAssertFalse(PromptBuilder.containsBannedJargon(sanitized.tip))
        XCTAssertEqual(g1.pitchDeltaDegrees, 30.0, accuracy: 0.0001)
        XCTAssertEqual(g1.rollDeltaDegrees, -30.0, accuracy: 0.0001)
        XCTAssertEqual(g1.yawDeltaDegrees, -30.0, accuracy: 0.0001)
        XCTAssertEqual(g1.currentSubjectPoint, NormalizedPoint(x: 1.0, y: 0.0))
        XCTAssertEqual(g1.targetPoint, NormalizedPoint(x: 0.0, y: 1.0))

        // 2) Auto-align threshold (score >= 82 clamps score to 100 & forces holdStill / "完美")
        let alignedJSON = """
        {
          "sceneType": "portrait",
          "compositionScore": 142,
          "tip": "往右移一点",
          "guidance": {
            "direction": "right",
            "amount": "small",
            "pitchDeltaDegrees": 4.0,
            "rollDeltaDegrees": 0.0,
            "yawDeltaDegrees": 5.0,
            "shortLabel": "往右移",
            "isAligned": false
          },
          "hardware": { "mode": "autoWithBias" }
        }
        """
        let (alignedClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: alignedJSON, url: request.url!)
        }
        let aligned = try await alignedClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone18ProMain,
            userIntent: nil
        )
        XCTAssertEqual(aligned.compositionScore, 100)
        let g2 = try XCTUnwrap(aligned.guidance)
        XCTAssertEqual(g2.direction, .holdStill)
        XCTAssertEqual(g2.amount, .none)
        XCTAssertTrue(g2.isAligned)
        XCTAssertEqual(g2.shortLabel, "完美")
        XCTAssertEqual(aligned.tip, "完美")
    }

    func testPromptsEnforceV2SpatialGuidanceAndBanPhotographyJargon() throws {
        let directorPrompt = PromptBuilder.directorSystemPrompt

        // Must declare structured Defect-First + SpatialGuidance + Smart Zoom fields & >= 88 threshold
        for requiredToken in [
            "defects", "reasonShort", "recommendedZoomFactor",
            "zoomIn", "zoomOut",
            "guidance", "shortLabel", "isAligned",
            "currentSubjectPoint", "targetPoint",
            "pitchDeltaDegrees", "rollDeltaDegrees", "yawDeltaDegrees",
            "compositionScore >= 88", "12–18°"
        ] {
            XCTAssertTrue(
                directorPrompt.contains(requiredToken),
                "directorSystemPrompt missing token: \(requiredToken)"
            )
        }
        // Tiny 4.5° anchor must be eliminated
        XCTAssertFalse(
            directorPrompt.contains("4.5"),
            "directorSystemPrompt must not anchor the model to tiny 4.5° shifts"
        )
        // `defects` MUST come before `compositionScore` and `guidance` in the schema
        let schemaMarker = try XCTUnwrap(directorPrompt.range(of: "REQUIRED JSON SCHEMA"))
        let schemaSection = String(directorPrompt[schemaMarker.upperBound...])
        let defectsIdx = try XCTUnwrap(schemaSection.range(of: "\"defects\"")).lowerBound
        let scoreIdx = try XCTUnwrap(schemaSection.range(of: "\"compositionScore\"")).lowerBound
        let guidanceIdx = try XCTUnwrap(schemaSection.range(of: "\"guidance\"")).lowerBound
        XCTAssertTrue(defectsIdx < scoreIdx && scoreIdx < guidanceIdx)

        // Darkroom prompt must expose the 5 pro 3D LUT IDs
        for lutID in ["fuji_classic_chrome", "kodak_portra_400", "ricoh_positive", "cinestill_800t", "leica_monochrom"] {
            XCTAssertTrue(
                PromptBuilder.darkroomSystemPrompt.contains(lutID),
                "darkroomSystemPrompt missing 3D LUT id: \(lutID)"
            )
        }

        // Must explicitly ban every required photography jargon term
        for jargon in PromptBuilder.bannedPhotographyJargon {
            XCTAssertTrue(
                directorPrompt.contains(jargon),
                "directorSystemPrompt must explicitly ban jargon term: \(jargon)"
            )
        }

        // Must list every plain-Chinese label from the allowed copy table
        for direction in MoveDirection.allCases {
            XCTAssertTrue(
                directorPrompt.contains(direction.defaultShortLabel),
                "directorSystemPrompt missing label \(direction.defaultShortLabel)"
            )
        }

        // Validate EXAMPLE OUTPUT JSON in all 3 prompts decodes cleanly and has zero banned jargon
        let directorExampleMarker = try XCTUnwrap(directorPrompt.range(of: "EXAMPLE OUTPUT:"))
        let directorExample = try JSONSanitizer.decode(
            DirectorDecision.self,
            from: String(directorPrompt[directorExampleMarker.upperBound...])
        )
        let exampleGuidance = try XCTUnwrap(directorExample.guidance)
        XCTAssertEqual(directorExample.tip, exampleGuidance.shortLabel)
        XCTAssertFalse(directorExample.defects.isEmpty)
        XCTAssertFalse(exampleGuidance.isAligned)
        XCTAssertTrue(abs(exampleGuidance.yawDeltaDegrees) >= 10.0)
        XCTAssertFalse(PromptBuilder.containsBannedJargon(exampleGuidance.shortLabel))
        XCTAssertFalse(PromptBuilder.containsBannedJargon(directorExample.tip))
        if let reason = directorExample.reasonShort {
            XCTAssertFalse(PromptBuilder.containsBannedJargon(reason))
            XCTAssertLessThanOrEqual(reason.count, 10)
        }
        XCTAssertNil(directorExample.hardware.zoomFactor)

        let darkroomExampleMarker = try XCTUnwrap(PromptBuilder.darkroomSystemPrompt.range(of: "EXAMPLE OUTPUT:"))
        let darkroomExample = try JSONSanitizer.decode(
            ColorRecipe.self,
            from: String(PromptBuilder.darkroomSystemPrompt[darkroomExampleMarker.upperBound...])
        )
        XCTAssertEqual(darkroomExample.film.lutID, "fuji_classic_chrome")
        XCTAssertFalse(PromptBuilder.containsBannedJargon(darkroomExample.styleName))
        XCTAssertFalse(PromptBuilder.containsBannedJargon(darkroomExample.explanation))

        let burstExampleMarker = try XCTUnwrap(PromptBuilder.burstSelectionSystemPrompt.range(of: "EXAMPLE OUTPUT:"))
        let burstExample = try JSONSanitizer.decode(
            BurstSelectionResult.self,
            from: String(PromptBuilder.burstSelectionSystemPrompt[burstExampleMarker.upperBound...])
        )
        XCTAssertFalse(PromptBuilder.containsBannedJargon(burstExample.summary))
        for rank in burstExample.rankings {
            XCTAssertFalse(PromptBuilder.containsBannedJargon(rank.note))
        }
    }

    func testDeepSeekErrorDescriptionsAreFriendlyPlainChinese() {
        XCTAssertEqual(DeepSeekError.missingAPIKey.errorDescription, "请先在设置中填写 AI 密钥")
        XCTAssertEqual(DeepSeekError.unauthorized(message: "Invalid key").errorDescription, "AI 密钥无效，请在设置中检查")
        XCTAssertEqual(DeepSeekError.networkError("offline").errorDescription, "当前无网络，滤镜和拍照仍可正常使用")
        XCTAssertEqual(DeepSeekError.timeout.errorDescription, "AI 响应超时，再点一下试试")
        XCTAssertEqual(
            DeepSeekError.rateLimited(retryAfterSeconds: nil, message: nil).errorDescription,
            "请求太频繁了，稍等几秒再试"
        )
        XCTAssertEqual(
            DeepSeekError.rateLimited(retryAfterSeconds: 15, message: "Too many").errorDescription,
            "请求太频繁了，请 15 秒后再试"
        )
        XCTAssertEqual(DeepSeekError.emptyResponse.errorDescription, "AI 这次没看清画面，再试一次")
        XCTAssertEqual(DeepSeekError.invalidJSON(rawContent: "{", reason: "bad").errorDescription, "AI 这次没看清画面，再试一次")
        XCTAssertEqual(DeepSeekError.decodingFailed(rawContent: "{}", reason: "type").errorDescription, "AI 这次没看清画面，再试一次")

        let allErrors: [DeepSeekError] = [
            .missingAPIKey,
            .invalidBaseURL("bad://url"),
            .invalidRequest("empty"),
            .imageEncodingFailed("bad image"),
            .cancelled,
            .timeout,
            .networkError("NSURLErrorNotConnectedToInternet"),
            .unauthorized(message: "401 invalid_api_key"),
            .forbidden(message: "403 forbidden"),
            .rateLimited(retryAfterSeconds: 10, message: "429"),
            .serverError(statusCode: 500, message: "Internal Server Error"),
            .httpError(statusCode: 400, message: "Bad Request"),
            .emptyResponse,
            .invalidJSON(rawContent: "", reason: "Unexpected EOF"),
            .decodingFailed(rawContent: "", reason: "Key not found")
        ]

        let bannedRawTerms = ["DeepSeek", "HTTP", "JSON", "API key", "401", "429", "500", "timeout", "NSURLError"]
        for err in allErrors {
            let text = err.errorDescription ?? ""
            XCTAssertFalse(text.isEmpty)
            for raw in bannedRawTerms {
                XCTAssertFalse(
                    text.localizedCaseInsensitiveContains(raw),
                    "DeepSeekError.\(err) leaked raw technical term '\(raw)': \(text)"
                )
            }
        }
    }

    // MARK: - 11. V2.1 DirectorSessionMemory & Anti-Flip-Flop Dampener

    func testDirectorSessionContextInjectedWithoutDuplicateImages() async throws {
        let capturedBodies = LockedBox<[Data]>([])
        let callIndex = LockedBox<Int>(0)

        let turn1JSON = """
        {
          "sceneType": "sunset_portrait",
          "compositionScore": 72,
          "tip": "往左移",
          "guidance": {
            "direction": "left",
            "amount": "small",
            "yawDeltaDegrees": -4.0,
            "shortLabel": "往左移",
            "isAligned": false
          },
          "hardware": { "mode": "autoWithBias", "evBias": -0.5, "whiteBalanceKelvin": 6100 }
        }
        """

        let turn2JSON = """
        {
          "sceneType": "sunset_portrait",
          "compositionScore": 75,
          "tip": "举高点",
          "guidance": {
            "direction": "up",
            "amount": "small",
            "pitchDeltaDegrees": 3.5,
            "shortLabel": "举高点",
            "isAligned": false
          },
          "hardware": { "mode": "autoWithBias", "evBias": -0.5, "whiteBalanceKelvin": 6100 }
        }
        """

        let (client, _) = makeMockClient { request, body in
            var bodies = capturedBodies.get()
            bodies.append(body)
            capturedBodies.set(bodies)

            let idx = callIndex.get()
            callIndex.set(idx + 1)
            return try Self.makeChatCompletionResponse(
                content: idx == 0 ? turn1JSON : turn2JSON,
                url: request.url!
            )
        }

        let clock = LockedBox<Date>(Date(timeIntervalSince1970: 1_735_100_000))
        let coordinator = DirectorRequestCoordinator(
            client: client,
            nowProvider: { clock.get() }
        )

        let img = try makeSyntheticPNGData(width: 400, height: 300)
        let first = try await coordinator.requestAnalysis(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone18ProMain,
            userIntent: "拍暖一点，显腿长"
        )
        XCTAssertEqual(first.guidance?.direction, .left)

        // Advance clock by 3 seconds and submit follow-up without repeating voice intent
        clock.set(clock.get().addingTimeInterval(3.0))
        let second = try await coordinator.requestAnalysis(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone18ProMain,
            userIntent: nil
        )
        XCTAssertEqual(second.guidance?.direction, .up)

        let bodies = capturedBodies.get()
        XCTAssertEqual(bodies.count, 2)

        // Turn 2 payload must include text-only recentSession + activeUserPreference and ONLY 1 image_url
        let decodedTurn2 = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodies[1])
        XCTAssertEqual(decodedTurn2.messages.count, 2)
        guard case .parts(let parts) = decodedTurn2.messages[1].content else {
            return XCTFail("Expected multimodal parts for turn 2")
        }
        let imageParts = parts.filter {
            if case .imageURL = $0 { return true }
            return false
        }
        XCTAssertEqual(imageParts.count, 1, "Session memory must NEVER duplicate prior images")

        if case .text(let promptText) = parts[0] {
            XCTAssertTrue(promptText.contains("recentSession"))
            XCTAssertTrue(promptText.contains("拍暖一点，显腿长"))
            XCTAssertTrue(promptText.contains("direction=left"))
            XCTAssertTrue(promptText.contains("3s ago"))
        } else {
            XCTFail("Expected text part first in turn 2")
        }

        XCTAssertTrue(PromptBuilder.directorSystemPrompt.contains("recentSession"))
        XCTAssertTrue(PromptBuilder.directorSystemPrompt.contains("NEVER flip-flop"))
    }

    func testDirectorSessionMemoryExpirationAndSlidingWindow() {
        var memory = DirectorSessionMemory()
        let t0 = Date(timeIntervalSince1970: 1_735_200_000)

        // Record 6 turns -> sliding window caps to latest 4
        for idx in 0..<6 {
            let decision = DirectorDecision(
                sceneType: "scene_\(idx)",
                compositionScore: 70 + idx,
                tip: "往左移",
                guidance: SpatialGuidance(direction: .left, amount: .small, yawDeltaDegrees: -4.0, shortLabel: "往左移", isAligned: false)
            )
            memory.record(
                decision: decision,
                userIntent: idx == 0 ? "暖色胶片" : nil,
                now: t0.addingTimeInterval(Double(idx) * 2.0)
            )
        }

        let snapAt12s = memory.snapshot(now: t0.addingTimeInterval(12.0))
        XCTAssertEqual(snapAt12s.recentTurns.count, 4)
        XCTAssertEqual(snapAt12s.recentTurns.first?.sceneType, "scene_2")
        XCTAssertEqual(snapAt12s.recentTurns.last?.sceneType, "scene_5")
        XCTAssertEqual(snapAt12s.activeUserPreference, "暖色胶片")

        // At t0 + 95s: turns from t0+4s (91s old) expired, while t0+10s (85s old) remains; preference (95s < 180s) remains
        let snapAt95s = memory.snapshot(now: t0.addingTimeInterval(95.0))
        XCTAssertEqual(snapAt95s.recentTurns.map(\.sceneType), ["scene_3", "scene_4", "scene_5"])
        XCTAssertEqual(snapAt95s.activeUserPreference, "暖色胶片")

        // At t0 + 101s: all turns expired (>90s since t0+10s), preference still alive (101s < 180s)
        let snapAt101s = memory.snapshot(now: t0.addingTimeInterval(101.0))
        XCTAssertTrue(snapAt101s.recentTurns.isEmpty)
        XCTAssertEqual(snapAt101s.activeUserPreference, "暖色胶片")

        // At t0 + 181s: spoken preference also expired (>180s since t0)
        let snapAt181s = memory.snapshot(now: t0.addingTimeInterval(181.0))
        XCTAssertTrue(snapAt181s.isEmpty)
    }

    func testDirectorSessionFlipFlopDampenerAndGrossOvershootPassthrough() async throws {
        var memory = DirectorSessionMemory()
        let t0 = Date(timeIntervalSince1970: 1_735_300_000)

        let leftDecision = DirectorDecision(
            sceneType: "portrait",
            compositionScore: 72,
            tip: "往左移",
            guidance: SpatialGuidance(direction: .left, amount: .small, yawDeltaDegrees: -4.0, shortLabel: "往左移", isAligned: false)
        )
        memory.record(decision: leftDecision, userIntent: nil, now: t0)

        // 1) 2s later: opposite `.small` (even low score 45 or 71) -> quietly suppressed (`guidance == nil`, NEVER fake green "完美"!)
        let rightSmallLowScore = DirectorDecision(
            sceneType: "portrait",
            compositionScore: 45,
            tip: "往右移",
            guidance: SpatialGuidance(direction: .right, amount: .small, yawDeltaDegrees: 3.5, shortLabel: "往右移", isAligned: false)
        )
        let dampenedLowScore = memory.stabilize(decision: rightSmallLowScore, now: t0.addingTimeInterval(2.0))
        XCTAssertNil(dampenedLowScore.guidance, "Flip-flop must suppress nag instead of forging fake green isAligned=true")
        XCTAssertEqual(dampenedLowScore.tip, "")
        XCTAssertNotEqual(dampenedLowScore.guidance?.isAligned, true)

        let rightSmall = DirectorDecision(
            sceneType: "portrait",
            compositionScore: 71,
            tip: "往右移",
            guidance: SpatialGuidance(direction: .right, amount: .small, yawDeltaDegrees: 3.5, shortLabel: "往右移", isAligned: false)
        )
        let dampenedSmall = memory.stabilize(decision: rightSmall, now: t0.addingTimeInterval(2.0))
        XCTAssertNil(dampenedSmall.guidance)
        XCTAssertEqual(dampenedSmall.tip, "")
        XCTAssertNotEqual(dampenedSmall.tip, "完美")

        // 2) 3s later: opposite `.medium` with score 78 -> quietly suppressed (`guidance == nil`, NEVER fake green "完美"!)
        let rightMediumDecent = DirectorDecision(
            sceneType: "portrait",
            compositionScore: 78,
            tip: "往右移",
            guidance: SpatialGuidance(direction: .right, amount: .medium, yawDeltaDegrees: 6.0, shortLabel: "往右移", isAligned: false)
        )
        let dampenedMedium = memory.stabilize(decision: rightMediumDecent, now: t0.addingTimeInterval(3.0))
        XCTAssertNil(dampenedMedium.guidance)
        XCTAssertEqual(dampenedMedium.tip, "")

        // 3) 2s later: opposite `.large` gross overshoot -> NOT dampened (still corrects)
        let rightLarge = DirectorDecision(
            sceneType: "portrait",
            compositionScore: 52,
            tip: "往右移",
            guidance: SpatialGuidance(direction: .right, amount: .large, yawDeltaDegrees: 14.0, shortLabel: "往右移", isAligned: false)
        )
        let notDampenedLarge = memory.stabilize(decision: rightLarge, now: t0.addingTimeInterval(2.0))
        XCTAssertEqual(notDampenedLarge.guidance?.direction, .right)
        XCTAssertEqual(notDampenedLarge.guidance?.amount, .large)
        XCTAssertEqual(notDampenedLarge.guidance?.isAligned, false)

        // 4) 11s later (>= 10s window): opposite `.small` -> NOT dampened
        let afterWindow = memory.stabilize(decision: rightSmall, now: t0.addingTimeInterval(11.0))
        XCTAssertEqual(afterWindow.guidance?.direction, .right)
        XCTAssertEqual(afterWindow.guidance?.isAligned, false)

        // 5) Opposite pairs on vertical, roll, and distance axes
        XCTAssertTrue(DirectorSessionMemory.areOppositeDirections(.up, .down))
        XCTAssertTrue(DirectorSessionMemory.areOppositeDirections(.up, .tiltDown))
        XCTAssertTrue(DirectorSessionMemory.areOppositeDirections(.tiltUp, .down))
        XCTAssertTrue(DirectorSessionMemory.areOppositeDirections(.levelLeft, .levelRight))
        XCTAssertTrue(DirectorSessionMemory.areOppositeDirections(.closer, .back))
        XCTAssertFalse(DirectorSessionMemory.areOppositeDirections(.left, .up))

        // 6) End-to-end inside DirectorRequestCoordinator: left -> 2s later right(.small, isAligned: false) =>
        //    quietly suppressed (`guidance == nil`, `tip == ""`) — NEVER forged into fake green "完美"!
        let turnCounter = LockedBox<Int>(0)
        let (client, _) = makeMockClient { request, _ in
            let idx = turnCounter.get()
            turnCounter.set(idx + 1)
            let payload: String
            if idx == 0 {
                payload = #"{"sceneType":"street","compositionScore":72,"tip":"往左移","guidance":{"direction":"left","amount":"small","yawDeltaDegrees":-4.0,"shortLabel":"往左移","isAligned":false},"hardware":{"mode":"autoWithBias"}}"#
            } else {
                payload = #"{"sceneType":"street","compositionScore":73,"tip":"往右移","guidance":{"direction":"right","amount":"small","yawDeltaDegrees":3.8,"shortLabel":"往右移","isAligned":false},"hardware":{"mode":"autoWithBias"}}"#
            }
            return try Self.makeChatCompletionResponse(content: payload, url: request.url!)
        }

        let clock = LockedBox<Date>(t0)
        let coordinator = DirectorRequestCoordinator(client: client, nowProvider: { clock.get() })
        let img = try makeSyntheticPNGData(width: 320, height: 240)

        let d1 = try await coordinator.requestAnalysis(imageData: img, telemetry: .neutral, capabilities: .iPhone16Main)
        XCTAssertEqual(d1.guidance?.direction, .left)

        clock.set(t0.addingTimeInterval(2.0))
        let d2 = try await coordinator.requestAnalysis(imageData: img, telemetry: .neutral, capabilities: .iPhone16Main)
        XCTAssertNil(d2.guidance)
        XCTAssertEqual(d2.tip, "")
        XCTAssertNotEqual(d2.guidance?.isAligned, true)
    }

    func testDirectorSessionShutterCapturedAndResetLifecycle() async throws {
        let clock = LockedBox<Date>(Date(timeIntervalSince1970: 1_735_400_000))
        let (client, _) = makeMockClient { request, _ in
            let payload = #"{"sceneType":"cafe","compositionScore":70,"tip":"往左移","guidance":{"direction":"left","amount":"small","yawDeltaDegrees":-4.0,"shortLabel":"往左移","isAligned":false},"hardware":{"mode":"autoWithBias"}}"#
            return try Self.makeChatCompletionResponse(content: payload, url: request.url!)
        }

        let coordinator = DirectorRequestCoordinator(client: client, nowProvider: { clock.get() })
        let img = try makeSyntheticPNGData(width: 320, height: 240)

        _ = try await coordinator.requestAnalysis(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone16Main,
            userIntent: "复古暖色调"
        )

        let beforeShutter = await coordinator.currentSessionSnapshot()
        XCTAssertEqual(beforeShutter.recentTurns.count, 1)
        XCTAssertEqual(beforeShutter.activeUserPreference, "复古暖色调")

        // Shutter captured: clears framing turns, retains spoken preference
        await coordinator.recordShutterCaptured()
        let afterShutter = await coordinator.currentSessionSnapshot()
        XCTAssertTrue(afterShutter.recentTurns.isEmpty)
        XCTAssertEqual(afterShutter.activeUserPreference, "复古暖色调")

        // resetSession(preserveUserPreference: true) keeps preference
        await coordinator.resetSession(preserveUserPreference: true)
        let afterSoftReset = await coordinator.currentSessionSnapshot()
        XCTAssertEqual(afterSoftReset.activeUserPreference, "复古暖色调")

        // resetSession() clears everything
        await coordinator.resetSession()
        let afterFullReset = await coordinator.currentSessionSnapshot()
        XCTAssertTrue(afterFullReset.isEmpty)
        XCTAssertNil(afterFullReset.activeUserPreference)
    }

    // MARK: - 12. V2.2 Defect-First Guard, Smart Zoom & Verify-on-Align

    func testDefectFirstAntiSycophantGuardNeverMarksFlawedFrameAligned() async throws {
        let img = try makeSyntheticPNGData(width: 400, height: 300)

        // Sycophant model lists a concrete defect yet tries to rubber-stamp score 91 + holdStill + "完美"
        let sycophantJSON = """
        {
          "defects": ["左侧有窗框遮挡"],
          "compositionScore": 91,
          "reasonShort": "三分法构图曝光不错",
          "sceneType": "window_street",
          "tip": "完美",
          "guidance": {
            "direction": "holdStill",
            "amount": "none",
            "shortLabel": "完美",
            "isAligned": true
          },
          "hardware": { "mode": "autoWithBias" }
        }
        """

        let (client, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: sycophantJSON, url: request.url!)
        }

        let decision = try await client.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone16Main,
            userIntent: nil
        )

        XCTAssertEqual(decision.defects, ["左侧有窗框遮挡"])
        XCTAssertLessThanOrEqual(decision.compositionScore, 79)
        let guidance = try XCTUnwrap(decision.guidance)
        XCTAssertFalse(guidance.isAligned, "Flawed frame with active defects must NEVER be aligned")
        XCTAssertNotEqual(guidance.direction, .holdStill)
        XCTAssertNotEqual(guidance.shortLabel, "完美")
        XCTAssertNotEqual(decision.tip, "完美")
        XCTAssertNil(decision.reasonShort, "Jargon-containing reasonShort must be stripped")

        // Verify overly long plain-Chinese reasonShort is cleanly capped at 12 chars
        let longReasonJSON = """
        {
          "defects": ["边缘有路灯杆"],
          "compositionScore": 68,
          "reasonShort": "把右边杂乱的路灯杆完全移出画面之外",
          "sceneType": "street",
          "tip": "往左移",
          "guidance": {
            "direction": "left",
            "amount": "medium",
            "yawDeltaDegrees": -14.0,
            "shortLabel": "往左移",
            "isAligned": false
          },
          "hardware": { "mode": "autoWithBias" }
        }
        """
        let (longReasonClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: longReasonJSON, url: request.url!)
        }
        let capped = try await longReasonClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone16Main,
            userIntent: nil
        )
        let reason = try XCTUnwrap(capped.reasonShort)
        XCTAssertEqual(reason.count, 12)

        // Verify DirectorSessionMemory.stabilize NEVER rubber-stamps active defects on ANY round (0, 1, 2, 3)!
        var memory = DirectorSessionMemory()
        let t0 = Date(timeIntervalSince1970: 1_735_500_000)
        memory.record(
            decision: DirectorDecision(
                sceneType: "window_street",
                compositionScore: 65,
                tip: "往左移",
                guidance: SpatialGuidance(direction: .left, amount: .small, yawDeltaDegrees: -8.0, shortLabel: "往左移", isAligned: false),
                defects: ["左侧有窗框遮挡"]
            ),
            now: t0
        )

        let oppositeWithDefect = DirectorDecision(
            sceneType: "window_street",
            compositionScore: 70,
            tip: "往右移",
            guidance: SpatialGuidance(direction: .right, amount: .small, yawDeltaDegrees: 8.0, shortLabel: "往右移", isAligned: false),
            defects: ["右侧还有窗框"]
        )
        for round in [0, 1, 2, 3] {
            let stabilized = memory.stabilize(
                decision: oppositeWithDefect,
                now: t0.addingTimeInterval(2.0),
                verificationRound: round
            )
            XCTAssertEqual(stabilized.guidance?.direction, .right, "Round \(round) must NOT fake-align active defects")
            XCTAssertEqual(stabilized.guidance?.isAligned, false, "Round \(round) must NOT fake-align active defects")
            XCTAssertNotEqual(stabilized.guidance?.shortLabel, "完美")
        }
    }

    func testSmartZoomRecommendationSyncsGuidanceAndHardware() async throws {
        let img = try makeSyntheticPNGData(width: 400, height: 300)
        let zoomJSON = """
        {
          "defects": ["边缘有杂乱窗框", "远处人物太小"],
          "compositionScore": 62,
          "reasonShort": "去掉杂乱边缘",
          "sceneType": "street_bus",
          "tip": "切2倍更干净",
          "guidance": {
            "direction": "zoomIn",
            "amount": "medium",
            "shortLabel": "切2倍更干净",
            "isAligned": false,
            "recommendedZoomFactor": 2.0
          },
          "hardware": {
            "mode": "autoWithBias",
            "zoomFactor": null,
            "evBias": -0.3
          },
          "suggestedPresetName": "理光街头"
        }
        """

        let (client, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: zoomJSON, url: request.url!)
        }

        let decision = try await client.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone18ProMain,
            userIntent: nil
        )

        let guidance = try XCTUnwrap(decision.guidance)
        XCTAssertEqual(guidance.direction, .zoomIn)
        XCTAssertEqual(guidance.shortLabel, "切2倍更干净")
        XCTAssertEqual(guidance.recommendedZoomFactor, 2.0)
        XCTAssertEqual(decision.hardware.zoomFactor, 2.0, "hardware.zoomFactor should auto-sync from recommendedZoomFactor")
        XCTAssertEqual(decision.reasonShort, "去掉杂乱边缘")
        XCTAssertEqual(decision.tip, "切2倍更干净")
        XCTAssertFalse(guidance.isAligned)
    }

    func testVerifyOnAlignPassInjectsPriorDefectsAndConfirmsCleanFrame() async throws {
        let capturedBodies = LockedBox<[Data]>([])
        let callIndex = LockedBox<Int>(0)

        let initialJSON = """
        {
          "defects": ["左侧有窗框遮挡"],
          "compositionScore": 64,
          "reasonShort": "避开左侧窗框",
          "sceneType": "window_street",
          "tip": "往右移",
          "guidance": {
            "direction": "right",
            "amount": "medium",
            "yawDeltaDegrees": 14.0,
            "shortLabel": "往右移",
            "isAligned": false
          },
          "hardware": { "mode": "autoWithBias", "evBias": -0.3 }
        }
        """

        let verifiedJSON = """
        {
          "defects": [],
          "compositionScore": 91,
          "reasonShort": "干净了，正好拍",
          "sceneType": "window_street",
          "tip": "完美",
          "guidance": {
            "direction": "holdStill",
            "amount": "none",
            "pitchDeltaDegrees": 0.0,
            "rollDeltaDegrees": 0.0,
            "yawDeltaDegrees": 0.0,
            "shortLabel": "完美",
            "isAligned": true
          },
          "hardware": { "mode": "autoWithBias", "evBias": -0.3 }
        }
        """

        let (client, _) = makeMockClient { request, body in
            var list = capturedBodies.get()
            list.append(body)
            capturedBodies.set(list)
            let idx = callIndex.get()
            callIndex.set(idx + 1)
            return try Self.makeChatCompletionResponse(
                content: idx == 0 ? initialJSON : verifiedJSON,
                url: request.url!
            )
        }

        let clock = LockedBox<Date>(Date(timeIntervalSince1970: 1_735_600_000))
        let coordinator = DirectorRequestCoordinator(client: client, nowProvider: { clock.get() })
        let img = try makeSyntheticPNGData(width: 400, height: 300)

        let initial = try await coordinator.requestAnalysis(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone18ProMain
        )
        XCTAssertEqual(initial.defects, ["左侧有窗框遮挡"])
        XCTAssertEqual(initial.guidance?.direction, .right)

        clock.set(clock.get().addingTimeInterval(2.5))
        let verified = try await coordinator.verifyAlignment(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone18ProMain,
            verificationRound: 1
        )
        XCTAssertTrue(verified.defects.isEmpty)
        XCTAssertEqual(verified.compositionScore, 91)
        XCTAssertEqual(verified.guidance?.direction, .holdStill)
        XCTAssertEqual(verified.guidance?.isAligned, true)
        XCTAssertEqual(verified.guidance?.shortLabel, "完美")
        XCTAssertEqual(verified.reasonShort, "干净了，正好拍")

        let bodies = capturedBodies.get()
        XCTAssertEqual(bodies.count, 2)
        let verifyReq = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodies[1])
        guard case .parts(let parts) = verifyReq.messages[1].content,
              case .text(let promptText) = parts[0] else {
            return XCTFail("Expected multimodal parts for verification pass")
        }
        XCTAssertTrue(promptText.contains("VERIFY-ON-ALIGN"))
        XCTAssertTrue(promptText.contains("左侧有窗框遮挡"))
        let imageCount = parts.filter {
            if case .imageURL = $0 { return true }
            return false
        }.count
        XCTAssertEqual(imageCount, 1)
    }

    // MARK: - 13. V2.2 Final QA Regression Tests (#111/#115)

    func testOppositeZoom12SecondCooldownBlocksPingPongRegardlessOfDefects() {
        var memory = DirectorSessionMemory()
        let t0 = Date(timeIntervalSince1970: 1_735_700_000)

        let zoomInDecision = DirectorDecision(
            sceneType: "window_street",
            compositionScore: 64,
            tip: "切2倍更干净",
            hardware: HardwareControlCommand(mode: .autoWithBias, zoomFactor: 2.0),
            guidance: SpatialGuidance(
                direction: .zoomIn,
                amount: .medium,
                shortLabel: "切2倍更干净",
                isAligned: false,
                recommendedZoomFactor: 2.0
            ),
            defects: ["左侧有窗框遮挡"],
            reasonShort: "去掉杂乱边缘"
        )
        memory.record(decision: zoomInDecision, now: t0)
        XCTAssertEqual(memory.snapshot(now: t0).recentTurns.last?.zoomFactor, 2.0)

        // 3s later with active defect AND slightly shifted sceneType -> blocked from mechanical zoomOut ping-pong!
        let zoomOutWithDefect = DirectorDecision(
            sceneType: "street_bus",
            compositionScore: 66,
            tip: "切0.5倍广角",
            hardware: HardwareControlCommand(mode: .autoWithBias, zoomFactor: 0.5),
            guidance: SpatialGuidance(
                direction: .zoomOut,
                amount: .medium,
                shortLabel: "切0.5倍广角",
                isAligned: false,
                recommendedZoomFactor: 0.5
            ),
            defects: ["画面太挤"],
            reasonShort: "装下完整画面"
        )
        let blockedWithDefect = memory.stabilize(decision: zoomOutWithDefect, now: t0.addingTimeInterval(3.0))
        XCTAssertEqual(blockedWithDefect.guidance?.direction, .back)
        XCTAssertEqual(blockedWithDefect.guidance?.shortLabel, "退后点")
        XCTAssertNil(blockedWithDefect.guidance?.recommendedZoomFactor)
        XCTAssertNil(blockedWithDefect.hardware.zoomFactor)

        // 3s later with NO defects & score 76 -> quietly suppressed (`guidance == nil`, `zoomFactor == nil`, NEVER fake green "完美"!)
        let zoomOutClean = DirectorDecision(
            sceneType: "street_bus",
            compositionScore: 76,
            tip: "换广角",
            hardware: HardwareControlCommand(mode: .autoWithBias, zoomFactor: 0.5),
            guidance: SpatialGuidance(
                direction: .zoomOut,
                amount: .small,
                shortLabel: "换广角",
                isAligned: false,
                recommendedZoomFactor: 0.5
            ),
            defects: []
        )
        let blockedClean = memory.stabilize(decision: zoomOutClean, now: t0.addingTimeInterval(3.0))
        XCTAssertNil(blockedClean.guidance, "Opposite-zoom cooldown must suppress zoom without forging fake green isAligned=true")
        XCTAssertEqual(blockedClean.tip, "")
        XCTAssertNil(blockedClean.hardware.zoomFactor)
        XCTAssertNotEqual(blockedClean.guidance?.isAligned, true)

        // 13s later (past 12s cooldown) -> zoomOut allowed again
        let afterCooldown = memory.stabilize(decision: zoomOutWithDefect, now: t0.addingTimeInterval(13.0))
        XCTAssertEqual(afterCooldown.guidance?.direction, .zoomOut)
        XCTAssertEqual(afterCooldown.hardware.zoomFactor, 0.5)
    }

    func testImpossibleZoomRejectedAndDynamicZoomLabelsFormatted() async throws {
        let img = try makeSyntheticPNGData(width: 400, height: 300)

        // 1) Front camera ([1.0]) cannot zoomIn -> converts to `.closer` with nil zoom
        let frontCamProfile = CameraCapabilityProfile(
            deviceClass: "Front Camera",
            availableZoomFactors: [1.0],
            minISO: 34,
            maxISO: 1600,
            minShutterSeconds: 1.0 / 20_000.0,
            maxShutterSeconds: 1.0,
            supportsVariableAperture: false,
            supportedApertureStops: [],
            fixedAperture: 1.9,
            supportsProRAW: false
        )
        let zoomIn2xJSON = """
        {
          "defects": ["人物太远"],
          "compositionScore": 65,
          "reasonShort": "离近一点更清楚",
          "sceneType": "selfie",
          "tip": "切2倍更干净",
          "guidance": {
            "direction": "zoomIn",
            "amount": "medium",
            "shortLabel": "切2倍更干净",
            "isAligned": false,
            "recommendedZoomFactor": 2.0
          },
          "hardware": { "mode": "autoWithBias", "zoomFactor": 2.0 }
        }
        """
        let (frontClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: zoomIn2xJSON, url: request.url!)
        }
        let frontDecision = try await frontClient.analyzeViewfinder(
            imageData: img,
            telemetry: CameraTelemetry(zoomFactor: 1.0),
            capabilities: frontCamProfile,
            userIntent: nil
        )
        XCTAssertEqual(frontDecision.guidance?.direction, .closer)
        XCTAssertEqual(frontDecision.guidance?.shortLabel, "凑近点")
        XCTAssertNil(frontDecision.guidance?.recommendedZoomFactor)
        XCTAssertNil(frontDecision.hardware.zoomFactor)

        // 2) Already at max zoom (2.0x on iPhone 16) -> zoomIn rejected to `.closer`
        let alreadyMax = try await frontClient.analyzeViewfinder(
            imageData: img,
            telemetry: CameraTelemetry(zoomFactor: 2.0),
            capabilities: .iPhone16Main,
            userIntent: nil
        )
        XCTAssertEqual(alreadyMax.guidance?.direction, .closer)
        XCTAssertNil(alreadyMax.hardware.zoomFactor)

        // 3) iPhone 18 Pro recommending 4.0x with stale "切2倍更干净" -> dynamically formatted to "切4倍更干净"
        let zoom4xJSON = """
        {
          "defects": ["远处建筑太小"],
          "compositionScore": 64,
          "reasonShort": "拉近拍建筑细节",
          "sceneType": "architecture",
          "tip": "切2倍更干净",
          "guidance": {
            "direction": "zoomIn",
            "amount": "medium",
            "shortLabel": "切2倍更干净",
            "isAligned": false,
            "recommendedZoomFactor": 4.0
          },
          "hardware": { "mode": "autoWithBias", "zoomFactor": null }
        }
        """
        let (proClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: zoom4xJSON, url: request.url!)
        }
        let proDecision = try await proClient.analyzeViewfinder(
            imageData: img,
            telemetry: CameraTelemetry(zoomFactor: 1.0),
            capabilities: .iPhone18ProMain,
            userIntent: nil
        )
        XCTAssertEqual(proDecision.guidance?.direction, .zoomIn)
        XCTAssertEqual(proDecision.guidance?.recommendedZoomFactor, 4.0)
        XCTAssertEqual(proDecision.hardware.zoomFactor, 4.0)
        XCTAssertEqual(proDecision.guidance?.shortLabel, "切4倍更干净")
        XCTAssertEqual(proDecision.tip, "切4倍更干净")
    }

    func testSceneChangeGuardRound2CleanupDefectFallbacksAndExpandedJargon() async throws {
        // 1) Scene change within 2s must NOT falsely lock in "完美"
        var memory = DirectorSessionMemory()
        let t0 = Date(timeIntervalSince1970: 1_735_800_000)
        memory.record(
            decision: DirectorDecision(
                sceneType: "portrait",
                compositionScore: 72,
                tip: "往左移",
                guidance: SpatialGuidance(direction: .left, amount: .small, yawDeltaDegrees: -8.0, shortLabel: "往左移", isAligned: false)
            ),
            now: t0
        )
        let newSceneOpposite = DirectorDecision(
            sceneType: "cafe_food",
            compositionScore: 73,
            tip: "往右移",
            guidance: SpatialGuidance(direction: .right, amount: .small, yawDeltaDegrees: 8.0, shortLabel: "往右移", isAligned: false)
        )
        let afterSceneSwitch = memory.stabilize(decision: newSceneOpposite, now: t0.addingTimeInterval(2.0))
        XCTAssertEqual(afterSceneSwitch.guidance?.direction, .right)
        XCTAssertEqual(afterSceneSwitch.guidance?.isAligned, false)

        // 2) Same scene with ZERO defects -> flip-flop quietly suppressed (`guidance == nil`, NEVER fake green "完美"!);
        //    with active defects -> NEVER suppressed or fake-aligned even on Round 2/3!
        let sameSceneClean = DirectorDecision(
            sceneType: "portrait",
            compositionScore: 78,
            tip: "往右移",
            guidance: SpatialGuidance(direction: .right, amount: .small, yawDeltaDegrees: 8.0, shortLabel: "往右移", isAligned: false),
            defects: [],
            reasonShort: "稍微右移一点"
        )
        let dampenedClean = memory.stabilize(decision: sameSceneClean, now: t0.addingTimeInterval(2.0), verificationRound: 2)
        XCTAssertNil(dampenedClean.guidance)
        XCTAssertEqual(dampenedClean.tip, "")
        XCTAssertNotEqual(dampenedClean.guidance?.isAligned, true)
        XCTAssertTrue(dampenedClean.defects.isEmpty)

        let sameSceneDefect = DirectorDecision(
            sceneType: "portrait",
            compositionScore: 73,
            tip: "往右移",
            guidance: SpatialGuidance(direction: .right, amount: .small, yawDeltaDegrees: 8.0, shortLabel: "往右移", isAligned: false),
            defects: ["右侧还有窗框"],
            reasonShort: "避开右侧窗框"
        )
        let round2StillFlawed = memory.stabilize(decision: sameSceneDefect, now: t0.addingTimeInterval(2.0), verificationRound: 2)
        XCTAssertEqual(round2StillFlawed.guidance?.direction, .right)
        XCTAssertEqual(round2StillFlawed.guidance?.isAligned, false)
        XCTAssertEqual(round2StillFlawed.defects, ["右侧还有窗框"])

        // 3) Defect-derived fallback direction + sycophantic reason replacement (when guidance == nil or holdStill)
        let img = try makeSyntheticPNGData(width: 400, height: 300)
        let tiltedNilGuidanceJSON = """
        {
          "defects": ["画面明显歪了"],
          "compositionScore": 85,
          "reasonShort": "干净了，正好拍",
          "sceneType": "seaside",
          "tip": "完美",
          "guidance": null,
          "hardware": { "mode": "autoWithBias" }
        }
        """
        let (tiltClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: tiltedNilGuidanceJSON, url: request.url!)
        }
        let tilted = try await tiltClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone16Main,
            userIntent: nil
        )
        XCTAssertEqual(tilted.guidance?.direction, .levelRight)
        XCTAssertEqual(tilted.guidance?.shortLabel, "拿正一点")
        XCTAssertEqual(tilted.guidance?.isAligned, false)
        XCTAssertEqual(tilted.reasonShort, "画面明显歪了")
        XCTAssertLessThanOrEqual(tilted.compositionScore, 79)

        // 4) Expanded banned jargon list catches all newly added synonyms
        for term in ["水平线", "焦距", "光圈", "快门", "测光", "对焦", "合焦", "EV", "K值", "畸变"] {
            XCTAssertTrue(PromptBuilder.containsBannedJargon("调整\(term)一下"), "Missing banned jargon: \(term)")
        }
    }

    func testShutterCapturedAndResetSessionCancelInFlightRequests() async throws {
        let (client, _) = makeMockClient { request, _ in
            try await Task.sleep(nanoseconds: 2_000_000_000)
            return try Self.makeChatCompletionResponse(
                content: #"{"defects":[],"compositionScore":90,"sceneType":"street","tip":"完美","guidance":{"direction":"holdStill","amount":"none","shortLabel":"完美","isAligned":true},"hardware":{"mode":"autoWithBias"}}"#,
                url: request.url!
            )
        }

        let coordinator = DirectorRequestCoordinator(client: client)
        let img = try makeSyntheticPNGData(width: 320, height: 240)

        // 1) recordShutterCaptured() cancels in-flight request & prevents zombie memory pollution
        let inFlightBeforeShutter = Task<DirectorDecision, Error> {
            try await coordinator.requestAnalysis(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: "暖色调"
            )
        }
        try await Task.sleep(nanoseconds: 40_000_000)
        await coordinator.recordShutterCaptured()

        do {
            _ = try await inFlightBeforeShutter.value
            XCTFail("Expected in-flight request to be cancelled by recordShutterCaptured()")
        } catch let error as DeepSeekError {
            XCTAssertEqual(error, .cancelled)
        } catch is CancellationError {
            // Acceptable
        }
        let afterShutter = await coordinator.currentSessionSnapshot()
        XCTAssertTrue(afterShutter.recentTurns.isEmpty)

        // 2) resetSession() cancels in-flight request & wipes everything
        let inFlightBeforeReset = Task<DirectorDecision, Error> {
            try await coordinator.requestAnalysis(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: "黑白"
            )
        }
        try await Task.sleep(nanoseconds: 40_000_000)
        await coordinator.resetSession()

        do {
            _ = try await inFlightBeforeReset.value
            XCTFail("Expected in-flight request to be cancelled by resetSession()")
        } catch let error as DeepSeekError {
            XCTAssertEqual(error, .cancelled)
        } catch is CancellationError {
            // Acceptable
        }
        let afterReset = await coordinator.currentSessionSnapshot()
        XCTAssertTrue(afterReset.isEmpty)
    }

    // MARK: - 14. V2.3 Ironclad Anti-Fake-Green & Pre-Sized JPEG Fast Path (#140)

    func testAntiFakeGreenInvariantAcrossAllVerificationRoundsAndCoordinator() async throws {
        // End-to-end DirectorRequestCoordinator: even across Round 1, Round 2, and Round 3 with
        // opposite-direction flip-flops AND zoom ping-pong, active defects NEVER turn green "完美"!
        let callIndex = LockedBox<Int>(0)
        let responses = [
            // Initial: left + defect
            #"{"defects":["左侧有窗框遮挡"],"compositionScore":64,"reasonShort":"避开左侧窗框","sceneType":"window_street","tip":"往左移","guidance":{"direction":"left","amount":"small","yawDeltaDegrees":-8.0,"shortLabel":"往左移","isAligned":false},"hardware":{"mode":"autoWithBias"}}"#,
            // Round 1: opposite right + defect
            #"{"defects":["右侧还有窗框"],"compositionScore":68,"reasonShort":"避开右侧窗框","sceneType":"window_street","tip":"往右移","guidance":{"direction":"right","amount":"small","yawDeltaDegrees":8.0,"shortLabel":"往右移","isAligned":false},"hardware":{"mode":"autoWithBias"}}"#,
            // Round 2: opposite left + defect (old V2.2 bug would have forced "完美" here!)
            #"{"defects":["左侧窗框还在"],"compositionScore":70,"reasonShort":"避开左侧窗框","sceneType":"window_street","tip":"往左移","guidance":{"direction":"left","amount":"small","yawDeltaDegrees":-8.0,"shortLabel":"往左移","isAligned":false},"hardware":{"mode":"autoWithBias"}}"#,
            // Round 3: opposite right + defect + zoomOut ping-pong
            #"{"defects":["边缘太乱"],"compositionScore":72,"reasonShort":"避开边缘杂物","sceneType":"window_street","tip":"往右移","guidance":{"direction":"right","amount":"small","yawDeltaDegrees":8.0,"shortLabel":"往右移","isAligned":false},"hardware":{"mode":"autoWithBias"}}"#
        ]

        let (client, _) = makeMockClient { request, _ in
            let idx = min(callIndex.get(), responses.count - 1)
            callIndex.set(idx + 1)
            return try Self.makeChatCompletionResponse(content: responses[idx], url: request.url!)
        }

        let t0 = Date(timeIntervalSince1970: 1_735_900_000)
        let clock = LockedBox<Date>(t0)
        let coordinator = DirectorRequestCoordinator(client: client, nowProvider: { clock.get() })
        let img = try makeSyntheticPNGData(width: 320, height: 240)

        let d0 = try await coordinator.requestAnalysis(imageData: img, telemetry: .neutral, capabilities: .iPhone18ProMain)
        XCTAssertEqual(d0.guidance?.isAligned, false)

        for round in 1...3 {
            clock.set(t0.addingTimeInterval(Double(round) * 1.5))
            let verified = try await coordinator.verifyAlignment(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                verificationRound: round
            )
            XCTAssertFalse(verified.defects.isEmpty, "Round \(round) should keep reported defects")
            XCTAssertEqual(verified.guidance?.isAligned, false, "Round \(round) MUST NEVER fake-align a flawed frame")
            XCTAssertNotEqual(verified.guidance?.direction, .holdStill)
            XCTAssertNotEqual(verified.guidance?.shortLabel, "完美")
            XCTAssertNotEqual(verified.tip, "完美")
        }

        // Also prove opposite-zoom cooldown on Round 2/3 with active defects NEVER coerces to "完美"
        var mem = DirectorSessionMemory()
        mem.record(
            decision: DirectorDecision(
                sceneType: "street",
                compositionScore: 65,
                tip: "切2倍更干净",
                hardware: HardwareControlCommand(mode: .autoWithBias, zoomFactor: 2.0),
                guidance: SpatialGuidance(direction: .zoomIn, amount: .medium, shortLabel: "切2倍更干净", isAligned: false, recommendedZoomFactor: 2.0),
                defects: ["边缘杂物"]
            ),
            now: t0
        )
        let zoomOutFlawed = DirectorDecision(
            sceneType: "street",
            compositionScore: 68,
            tip: "换广角",
            hardware: HardwareControlCommand(mode: .autoWithBias, zoomFactor: 0.5),
            guidance: SpatialGuidance(direction: .zoomOut, amount: .small, shortLabel: "换广角", isAligned: false, recommendedZoomFactor: 0.5),
            defects: ["太挤了"]
        )
        for round in [1, 2, 3] {
            let res = mem.stabilize(decision: zoomOutFlawed, now: t0.addingTimeInterval(2.0), verificationRound: round)
            XCTAssertNil(res.hardware.zoomFactor)
            XCTAssertEqual(res.guidance?.direction, .back)
            XCTAssertEqual(res.guidance?.isAligned, false)
            XCTAssertNotEqual(res.guidance?.shortLabel, "完美")
        }
    }

    func testPreSizedJPEGPassthroughSkipsRedundantReencodingAndDefaultDirectorTimeout() async throws {
        // 1) Default directorTimeout must be 6.5s for fast LTE fail-fast
        XCTAssertEqual(DeepSeekConfiguration().directorTimeout, 6.5, accuracy: 0.0001)

        // 2) Pre-encoded upright <=512px JPEG passes through byte-for-byte without re-encoding
        let png = try makeSyntheticPNGData(width: 800, height: 400)
        let preEncoded = try ImageEncoder.encode(imageData: png, preset: .viewfinder)
        XCTAssertEqual(preEncoded.width, 512)
        XCTAssertEqual(preEncoded.height, 256)

        let passthrough = try ImageEncoder.encodeOrPassthroughJPEG(imageData: preEncoded.jpegData, preset: .viewfinder)
        XCTAssertEqual(passthrough.jpegData, preEncoded.jpegData, "Pre-sized upright JPEG should pass through byte-for-byte")
        XCTAssertEqual(passthrough.width, 512)
        XCTAssertEqual(passthrough.height, 256)
        XCTAssertEqual(passthrough.dataURI, preEncoded.dataURI)

        // Verify DeepSeekClient.analyzeViewfinder transmits the exact passthrough JPEG bytes
        let capturedImageURI = LockedBox<String?>(nil)
        let (client, _) = makeMockClient { request, body in
            if let decoded = try? JSONDecoder().decode(DeepSeekChatRequest.self, from: body),
               case .parts(let parts) = decoded.messages.last?.content {
                for part in parts {
                    if case .imageURL(let imgURL) = part {
                        capturedImageURI.set(imgURL.url)
                    }
                }
            }
            return try Self.makeChatCompletionResponse(
                content: #"{"defects":[],"compositionScore":90,"reasonShort":"干净了，正好拍","sceneType":"landscape","tip":"完美","guidance":{"direction":"holdStill","amount":"none","shortLabel":"完美","isAligned":true},"hardware":{"mode":"autoWithBias"}}"#,
                url: request.url!
            )
        }
        _ = try await client.analyzeViewfinder(
            imageData: preEncoded.jpegData,
            telemetry: .neutral,
            capabilities: .iPhone16Main,
            userIntent: nil
        )
        XCTAssertEqual(capturedImageURI.get(), preEncoded.dataURI)

        // 3) Oversized JPEG (>512px) MUST still be downscaled (NOT passed through blindly!)
        let largeJPEG = try ImageEncoder.encode(imageData: try makeSyntheticPNGData(width: 1200, height: 600), maxEdge: 1200, jpegQuality: 0.75)
        XCTAssertEqual(largeJPEG.width, 1200)
        let resized = try ImageEncoder.encodeOrPassthroughJPEG(imageData: largeJPEG.jpegData, preset: .viewfinder)
        XCTAssertEqual(resized.width, 512)
        XCTAssertEqual(resized.height, 256)
        XCTAssertNotEqual(resized.jpegData, largeJPEG.jpegData)
    }

    // MARK: - 15. V2.4 Subject Alignment & Disambiguation Protocol (#172)

    func testAmbiguousClutteredSceneReturnsCandidatesWithNoGuidanceAndNoZoomJump() async throws {
        let img = try makeSyntheticPNGData(width: 400, height: 300)

        // Cluttered street returns ambiguous status even with rogue guidance, high score, and zoomFactor
        let ambiguousJSON = """
        {
          "defects": ["画面主角不明确"],
          "subjectStatus": "ambiguous",
          "detectedSubjectName": "街道",
          "detectedSubjectBox": { "x": 0.1, "y": 0.1, "w": 0.8, "h": 0.8 },
          "subjectCandidates": [
            { "id": "bridge", "name": "蓝色天桥", "box": { "x": 0.10, "y": 0.25, "w": 0.70, "h": 0.22 }, "hint": "横跨画面更大气" },
            { "id": "bus", "name": "红色巴士", "box": { "x": 0.55, "y": 0.55, "w": 0.30, "h": 0.28 }, "hint": "切2倍更有港味" },
            { "id": "sign", "name": "街角招牌", "box": { "x": 0.08, "y": 0.12, "w": 0.24, "h": 0.35 }, "hint": "抬头拍更出片" },
            { "id": "extra", "name": "多余候选项", "box": { "x": 0.2, "y": 0.2, "w": 0.1, "h": 0.1 }, "hint": "应被裁掉" }
          ],
          "compositionScore": 84,
          "reasonShort": "请点选你想拍的主角",
          "sceneType": "cluttered_street",
          "tip": "往左移",
          "guidance": {
            "direction": "left",
            "amount": "small",
            "yawDeltaDegrees": -8.0,
            "shortLabel": "往左移",
            "isAligned": false
          },
          "hardware": { "mode": "autoWithBias", "zoomFactor": 2.0, "evBias": -0.3 }
        }
        """

        let (client, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: ambiguousJSON, url: request.url!)
        }

        let coordinator = DirectorRequestCoordinator(client: client)
        let decision = try await coordinator.requestAnalysis(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone18ProMain
        )

        XCTAssertEqual(decision.subjectStatus, .ambiguous)
        XCTAssertEqual(decision.subjectCandidates.count, 3)
        XCTAssertEqual(decision.subjectCandidates[0].name, "蓝色天桥")
        XCTAssertEqual(decision.subjectCandidates[1].name, "红色巴士")
        XCTAssertEqual(decision.subjectCandidates[2].name, "街角招牌")
        XCTAssertNil(decision.guidance, "Ambiguous scene must NEVER emit directional arrows")
        XCTAssertEqual(decision.tip, "")
        XCTAssertLessThanOrEqual(decision.compositionScore, 60)
        XCTAssertNil(decision.hardware.zoomFactor, "Ambiguous scene must NEVER jump zoom")
        XCTAssertNil(decision.detectedSubjectName)
        XCTAssertNil(decision.detectedSubjectBox)
        XCTAssertEqual(decision.reasonShort, "请点选你想拍的主角")
        XCTAssertFalse(GuidanceStateMachine.shouldAcceptVerificationPass(decision: decision))

        // Ambiguous prompt should not pollute framing session turns
        let snap = await coordinator.currentSessionSnapshot()
        XCTAssertTrue(snap.recentTurns.isEmpty)
    }

    func testSelectedSubjectForcesClearStatusInjectsPayloadAndPersistsAcrossVerification() async throws {
        let capturedBodies = LockedBox<[Data]>([])
        let callIndex = LockedBox<Int>(0)

        // Turn 1: model mistakenly emits ambiguous + candidates despite selectedSubject,
        // and omits detectedSubjectName/Box/focusPoint.
        let turn1JSON = """
        {
          "defects": ["右侧有杂乱路灯"],
          "subjectStatus": "ambiguous",
          "detectedSubjectName": null,
          "detectedSubjectBox": null,
          "subjectCandidates": [
            { "id": "other", "name": "远处大楼", "box": { "x": 0.1, "y": 0.1, "w": 0.3, "h": 0.4 }, "hint": "忽略" }
          ],
          "compositionScore": 66,
          "reasonShort": "避开右侧路灯",
          "sceneType": "street_bridge",
          "tip": "往左移",
          "guidance": {
            "direction": "left",
            "amount": "medium",
            "yawDeltaDegrees": -14.0,
            "shortLabel": "往左移",
            "isAligned": false
          },
          "hardware": { "mode": "autoWithBias", "focusPoint": null }
        }
        """

        // Turn 2 (Verify-on-Align): clean confirmation anchored on "蓝色天桥"
        let turn2JSON = """
        {
          "defects": [],
          "subjectStatus": "clear",
          "detectedSubjectName": "蓝色天桥",
          "detectedSubjectBox": { "x": 0.18, "y": 0.30, "w": 0.64, "h": 0.24 },
          "subjectCandidates": [],
          "compositionScore": 92,
          "reasonShort": "天桥很舒展，正好拍",
          "sceneType": "street_bridge",
          "tip": "完美",
          "guidance": {
            "direction": "holdStill",
            "amount": "none",
            "shortLabel": "完美",
            "isAligned": true
          },
          "hardware": { "mode": "autoWithBias" }
        }
        """

        let (client, _) = makeMockClient { request, body in
            var bodies = capturedBodies.get()
            bodies.append(body)
            capturedBodies.set(bodies)
            let idx = callIndex.get()
            callIndex.set(idx + 1)
            return try Self.makeChatCompletionResponse(
                content: idx == 0 ? turn1JSON : turn2JSON,
                url: request.url!
            )
        }

        let clock = LockedBox<Date>(Date(timeIntervalSince1970: 1_736_000_000))
        let coordinator = DirectorRequestCoordinator(client: client, nowProvider: { clock.get() })
        let img = try makeSyntheticPNGData(width: 400, height: 300)

        let lassoSelection = UserSubjectSelection(
            name: nil,
            normalizedBox: NormalizedRect(x: 0.20, y: 0.30, w: 0.50, h: 0.25),
            mode: .freehandLasso
        )

        let first = try await coordinator.requestAnalysis(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone18ProMain,
            selectedSubject: lassoSelection
        )
        XCTAssertEqual(first.subjectStatus, .clear)
        XCTAssertTrue(first.subjectCandidates.isEmpty)
        XCTAssertEqual(first.detectedSubjectName, "选中主角")
        XCTAssertEqual(first.detectedSubjectBox, lassoSelection.normalizedBox)
        XCTAssertEqual(first.hardware.focusPoint, lassoSelection.normalizedPoint)
        XCTAssertEqual(first.guidance?.direction, .left)

        // Verify Turn 2 passes both prior subject in recentSession and new selectedSubject + VERIFY-ON-ALIGN
        clock.set(clock.get().addingTimeInterval(2.5))
        let namedSelection = UserSubjectSelection(
            name: "蓝色天桥",
            normalizedBox: NormalizedRect(x: 0.18, y: 0.30, w: 0.64, h: 0.24),
            mode: .candidateTap
        )
        let verified = try await coordinator.verifyAlignment(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone18ProMain,
            verificationRound: 1,
            selectedSubject: namedSelection
        )
        XCTAssertEqual(verified.subjectStatus, .clear)
        XCTAssertEqual(verified.detectedSubjectName, "蓝色天桥")
        XCTAssertTrue(GuidanceStateMachine.shouldAcceptVerificationPass(decision: verified))

        let bodies = capturedBodies.get()
        XCTAssertEqual(bodies.count, 2)

        let req1 = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodies[0])
        guard case .parts(let parts1) = req1.messages[1].content,
              case .text(let text1) = parts1[0] else {
            return XCTFail("Expected multimodal parts in turn 1")
        }
        XCTAssertTrue(text1.contains("selectedSubject"))
        XCTAssertTrue(text1.contains("golden highlight box"))
        XCTAssertTrue(text1.contains("freehandLasso"))

        let req2 = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodies[1])
        guard case .parts(let parts2) = req2.messages[1].content,
              case .text(let text2) = parts2[0] else {
            return XCTFail("Expected multimodal parts in turn 2")
        }
        XCTAssertTrue(text2.contains("VERIFY-ON-ALIGN"))
        XCTAssertTrue(text2.contains("subject=\"选中主角\""))
        XCTAssertTrue(text2.contains("蓝色天桥"))
        let imageCount2 = parts2.filter {
            if case .imageURL = $0 { return true }
            return false
        }.count
        XCTAssertEqual(imageCount2, 1)
    }

    func testAmbiguousEmptyCandidatesFallbackAndJargonSanitization() async throws {
        let img = try makeSyntheticPNGData(width: 400, height: 300)

        // 1) Ambiguous with empty/all-jargon candidates AND rogue score=95 / isAligned=true
        //    must fall back to `.clear` AND block fake green (score <= 60, guidance == nil, tip == "")!
        let emptyCandJSON = """
        {
          "defects": [],
          "subjectStatus": "ambiguous",
          "detectedSubjectName": "三分法主体",
          "subjectCandidates": [
            { "id": "bad", "name": "三分法构图", "box": { "x": 0.2, "y": 0.2, "w": 0.3, "h": 0.3 }, "hint": "调高ISO曝光" }
          ],
          "compositionScore": 95,
          "reasonShort": "完美",
          "sceneType": "desk",
          "tip": "完美",
          "guidance": {
            "direction": "holdStill",
            "amount": "none",
            "shortLabel": "完美",
            "isAligned": true
          },
          "hardware": { "mode": "autoWithBias", "zoomFactor": 2.0 }
        }
        """
        let (emptyClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: emptyCandJSON, url: request.url!)
        }
        let fallback = try await emptyClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone16Main,
            userIntent: nil
        )
        XCTAssertEqual(fallback.subjectStatus, .clear, "Empty/stripped candidates must fall back to .clear")
        XCTAssertTrue(fallback.subjectCandidates.isEmpty)
        XCTAssertNil(fallback.detectedSubjectName, "Jargon detectedSubjectName must be stripped")
        XCTAssertLessThanOrEqual(fallback.compositionScore, 60, "Case C fallback must NEVER allow fake-green score >= 88")
        XCTAssertNil(fallback.guidance, "Case C fallback must clear guidance to prevent fake green")
        XCTAssertEqual(fallback.tip, "")
        XCTAssertNil(fallback.hardware.zoomFactor)
        XCTAssertFalse(GuidanceStateMachine.shouldAcceptVerificationPass(decision: fallback))

        // 2) Candidate with clean name but jargon hint keeps clean name and strips jargon hint
        let mixedCandJSON = """
        {
          "defects": ["画面主角不明确"],
          "subjectStatus": "ambiguous",
          "subjectCandidates": [
            { "id": "cat", "name": "窗台黑猫", "box": { "x": 0.2, "y": 0.2, "w": 0.3, "h": 0.3 }, "hint": "大光圈浅景深更美" },
            { "id": "cup", "name": "桌角咖啡", "box": { "x": 0.6, "y": 0.6, "w": 0.2, "h": 0.2 }, "hint": "凑近拍更有氛围" }
          ],
          "compositionScore": 55,
          "reasonShort": "请点选你想拍的主角",
          "sceneType": "cafe",
          "tip": "",
          "guidance": null,
          "hardware": { "mode": "autoWithBias" }
        }
        """
        let (mixedClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: mixedCandJSON, url: request.url!)
        }
        let mixed = try await mixedClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone16Main,
            userIntent: nil
        )
        XCTAssertEqual(mixed.subjectStatus, .ambiguous)
        XCTAssertEqual(mixed.subjectCandidates.count, 2)
        XCTAssertEqual(mixed.subjectCandidates[0].name, "窗台黑猫")
        XCTAssertEqual(mixed.subjectCandidates[0].hint, "")
        XCTAssertEqual(mixed.subjectCandidates[1].name, "桌角咖啡")
        XCTAssertEqual(mixed.subjectCandidates[1].hint, "凑近拍更有氛围")

        // 3) Prompt includes all V2.4 Subject Alignment schema fields
        for token in ["subjectStatus", "detectedSubjectName", "detectedSubjectBox", "subjectCandidates", "selectedSubject", "ambiguous"] {
            XCTAssertTrue(PromptBuilder.directorSystemPrompt.contains(token), "directorSystemPrompt missing V2.4 token: \(token)")
        }
    }

    func testVerifyOnAlignWithNilSelectedSubjectPreservesTrackedSubjectAndBlocksAmbiguousBounce() async throws {
        let capturedBodies = LockedBox<[Data]>([])
        let callIndex = LockedBox<Int>(0)

        // Turn 0: User locks "红色巴士" -> returns clear + defect + right arrow
        let turn0JSON = """
        {
          "defects": ["左侧有窗框遮挡"],
          "subjectStatus": "clear",
          "detectedSubjectName": "红色巴士",
          "detectedSubjectBox": { "x": 0.40, "y": 0.45, "w": 0.32, "h": 0.30 },
          "subjectCandidates": [],
          "compositionScore": 64,
          "reasonShort": "避开左侧窗框",
          "sceneType": "cluttered_street",
          "tip": "往右移",
          "guidance": {
            "direction": "right",
            "amount": "medium",
            "yawDeltaDegrees": 14.0,
            "shortLabel": "往右移",
            "isAligned": false
          },
          "hardware": { "mode": "autoWithBias" }
        }
        """

        // Turn 1 (Verify-on-Align with selectedSubject: nil): rogue model tries to bounce back to "ambiguous"
        let turn1AmbiguousBounceJSON = """
        {
          "defects": ["画面主角不明确"],
          "subjectStatus": "ambiguous",
          "detectedSubjectName": null,
          "subjectCandidates": [
            { "id": "b1", "name": "蓝色天桥", "box": { "x": 0.1, "y": 0.2, "w": 0.7, "h": 0.2 }, "hint": "大气" }
          ],
          "compositionScore": 55,
          "reasonShort": "请点选你想拍的主角",
          "sceneType": "cluttered_street",
          "tip": "",
          "guidance": null,
          "hardware": { "mode": "autoWithBias", "zoomFactor": 2.0 }
        }
        """

        // Turn 2 (Verify-on-Align with selectedSubject: nil): clean pass omitting detectedSubjectName
        let turn2CleanJSON = """
        {
          "defects": [],
          "subjectStatus": "clear",
          "detectedSubjectName": null,
          "subjectCandidates": [],
          "compositionScore": 91,
          "reasonShort": "干净了，正好拍",
          "sceneType": "cluttered_street",
          "tip": "完美",
          "guidance": {
            "direction": "holdStill",
            "amount": "none",
            "shortLabel": "完美",
            "isAligned": true
          },
          "hardware": { "mode": "autoWithBias" }
        }
        """

        let (client, _) = makeMockClient { request, body in
            var bodies = capturedBodies.get()
            bodies.append(body)
            capturedBodies.set(bodies)
            let idx = callIndex.get()
            callIndex.set(idx + 1)
            let content = idx == 0 ? turn0JSON : (idx == 1 ? turn1AmbiguousBounceJSON : turn2CleanJSON)
            return try Self.makeChatCompletionResponse(content: content, url: request.url!)
        }

        let clock = LockedBox<Date>(Date(timeIntervalSince1970: 1_736_100_000))
        let coordinator = DirectorRequestCoordinator(client: client, nowProvider: { clock.get() })
        let img = try makeSyntheticPNGData(width: 400, height: 300)

        let busSelection = UserSubjectSelection(
            name: "红色巴士",
            normalizedBox: NormalizedRect(x: 0.40, y: 0.45, w: 0.32, h: 0.30),
            mode: .candidateTap
        )
        let d0 = try await coordinator.requestAnalysis(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone18ProMain,
            selectedSubject: busSelection
        )
        XCTAssertEqual(d0.detectedSubjectName, "红色巴士")

        // Round 1 Verify-on-Align (selectedSubject: nil — no stale pixel box on moved frame):
        // Must NEVER bounce back to `.ambiguous` or wipe `detectedSubjectName`, AND must NEVER fake green!
        clock.set(clock.get().addingTimeInterval(2.0))
        let v1 = try await coordinator.verifyAlignment(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone18ProMain,
            verificationRound: 1,
            selectedSubject: nil
        )
        XCTAssertEqual(v1.subjectStatus, .clear)
        XCTAssertTrue(v1.subjectCandidates.isEmpty)
        XCTAssertEqual(v1.detectedSubjectName, "红色巴士")
        XCTAssertNil(v1.guidance)
        XCTAssertLessThanOrEqual(v1.compositionScore, 60)
        XCTAssertFalse(GuidanceStateMachine.shouldAcceptVerificationPass(decision: v1))

        // Verify prompt on verification pass told model to stay locked on "红色巴士" and NEVER revert to ambiguous
        let bodies = capturedBodies.get()
        let v1Req = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodies[1])
        guard case .parts(let v1Parts) = v1Req.messages[1].content,
              case .text(let v1Prompt) = v1Parts[0] else {
            return XCTFail("Expected multimodal parts for verification pass")
        }
        XCTAssertTrue(v1Prompt.contains("VERIFY-ON-ALIGN"))
        XCTAssertTrue(v1Prompt.contains("红色巴士"))
        XCTAssertTrue(v1Prompt.contains("NEVER revert to \"ambiguous\""))
        XCTAssertFalse(v1Prompt.contains("return subjectStatus=\"ambiguous\""))

        // Round 2 Verify-on-Align (selectedSubject: nil): clean pass preserves tracked "红色巴士"
        clock.set(clock.get().addingTimeInterval(2.0))
        let v2 = try await coordinator.verifyAlignment(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone18ProMain,
            verificationRound: 2,
            selectedSubject: nil
        )
        XCTAssertEqual(v2.subjectStatus, .clear)
        XCTAssertEqual(v2.detectedSubjectName, "红色巴士")
        XCTAssertTrue(GuidanceStateMachine.shouldAcceptVerificationPass(decision: v2))
    }

    // MARK: - 14. V3.0 Protocol A (CinemaLook + HiddenFrame + OpticalIntent), Protocol B-ContactSheet, Protocol D (Film DNA)

    func testV30ProtocolACinemaLookHiddenFrameAndOpticalIntent() async throws {
        let img = try makeSyntheticPNGData(width: 480, height: 360)

        // 1) Valid cinemaLook + hiddenFrame zoom snapping (3.8 -> 4.0 on iPhone 18 Pro, 4.0 -> 2.0 on iPhone 16) + opticalIntent
        let richJSON = """
        {
          "defects": [],
          "subjectStatus": "clear",
          "detectedSubjectName": "霓虹招牌",
          "detectedSubjectBox": { "x": 0.30, "y": 0.25, "w": 0.40, "h": 0.45 },
          "subjectCandidates": [],
          "compositionScore": 91,
          "reasonShort": "夜色氛围正好",
          "sceneType": "night_neon",
          "tip": "完美",
          "guidance": {
            "direction": "holdStill",
            "amount": "none",
            "shortLabel": "完美",
            "isAligned": true
          },
          "cinemaLook": {
            "lutID": "cinestill_800t",
            "lutIntensity": 0.92,
            "halation": 0.34,
            "grain": 0.16,
            "exposureDelta": -0.35,
            "contrast": 1.08,
            "highlightsDelta": -0.30,
            "shadowsDelta": 0.12,
            "temperatureDelta": -240,
            "tintDelta": 6,
            "vibrance": 0.10,
            "vignette": 0.20,
            "moodCaption": "雨夜青橙 · 压光留霓虹"
          },
          "hiddenFrame": {
            "box": { "x": 0.32, "y": 0.24, "w": 0.36, "h": 0.42 },
            "recommendedZoom": 3.8,
            "recommendedAspect": "2.39:1",
            "tag": "4× 电影感",
            "reasonShort": "切掉路人更有电影味"
          },
          "hardware": {
            "mode": "aperturePriority",
            "evBias": -0.4,
            "opticalIntent": "starburst"
          },
          "suggestedPresetName": "港风青橙"
        }
        """
        let (richClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: richJSON, url: request.url!)
        }

        let proDecision = try await richClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone18ProMain,
            userIntent: nil
        )
        let look = try XCTUnwrap(proDecision.cinemaLook)
        XCTAssertEqual(look.lutID, "cinestill_800t")
        XCTAssertEqual(look.halation, 0.34, accuracy: 0.0001)
        XCTAssertEqual(look.moodCaption, "雨夜青橙 · 压光留霓虹")
        let lookRecipe = look.toColorRecipe()
        XCTAssertEqual(lookRecipe.film.lutID, "cinestill_800t")
        XCTAssertEqual(lookRecipe.film.halationAmount, 0.34, accuracy: 0.0001)
        XCTAssertEqual(proDecision.hardware.opticalIntent, .starburst)

        let proHidden = try XCTUnwrap(proDecision.hiddenFrame)
        XCTAssertEqual(proHidden.recommendedZoom, 4.0, accuracy: 0.0001, "3.8x must snap to 4.0x on iPhone 18 Pro")
        XCTAssertEqual(proHidden.recommendedAspect, .ratio239x100)
        XCTAssertEqual(proHidden.tag, "4× 电影感")
        XCTAssertEqual(proHidden.reasonShort, "切掉路人更有电影味")

        // Same response on iPhone 16 ([0.5, 1.0, 2.0]) snaps 3.8x down to 2.0x
        let baseDecision = try await richClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone16Main,
            userIntent: nil
        )
        let baseHidden = try XCTUnwrap(baseDecision.hiddenFrame)
        XCTAssertEqual(baseHidden.recommendedZoom, 2.0, accuracy: 0.0001, "3.8x must clamp/snap to 2.0x on iPhone 16")

        // On Verify-on-Align pass, hiddenFrame MUST always be nil!
        let verifyDecision = try await richClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone18ProMain,
            userIntent: nil,
            sessionContext: nil,
            isVerificationPass: true,
            selectedSubject: nil
        )
        XCTAssertNil(verifyDecision.hiddenFrame, "hiddenFrame must NEVER be emitted on Verify-on-Align pass")
        _ = try XCTUnwrap(verifyDecision.cinemaLook)

        // 2) Extreme cinemaLook clamping, hallucinated LUT stripping, jargon sanitization, degenerate/no-op hiddenFrame rejection
        let noisyJSON = """
        {
          "defects": [],
          "subjectStatus": "clear",
          "detectedSubjectName": "白咖啡杯",
          "compositionScore": 90,
          "reasonShort": "正好拍",
          "sceneType": "cafe",
          "tip": "完美",
          "guidance": { "direction": "holdStill", "amount": "none", "shortLabel": "完美", "isAligned": true },
          "cinemaLook": {
            "lutID": "hallucinated_vintage_lut",
            "lutIntensity": 2.5,
            "halation": 3.0,
            "grain": 1.8,
            "exposureDelta": -4.0,
            "contrast": 3.5,
            "highlightsDelta": -2.0,
            "shadowsDelta": 2.0,
            "temperatureDelta": 5000,
            "tintDelta": -99,
            "vibrance": 2.0,
            "vignette": 1.5,
            "moodCaption": "高光过曝三分法构图"
          },
          "hiddenFrame": {
            "box": { "x": 0.45, "y": 0.45, "w": 0.08, "h": 0.08 },
            "recommendedZoom": 2.0,
            "recommendedAspect": "16:9",
            "tag": "焦段景深",
            "reasonShort": "三分法构图"
          },
          "hardware": { "mode": "autoWithBias", "opticalIntent": "bokeh" }
        }
        """
        let (noisyClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: noisyJSON, url: request.url!)
        }
        let noisy = try await noisyClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone18ProMain,
            userIntent: nil
        )
        let clampedLook = try XCTUnwrap(noisy.cinemaLook)
        XCTAssertEqual(clampedLook.lutID, "", "Unknown LUT ID must be cleared")
        XCTAssertEqual(clampedLook.lutIntensity, 1.0, accuracy: 0.0001)
        XCTAssertEqual(clampedLook.halation, 0.65, accuracy: 0.0001)
        XCTAssertEqual(clampedLook.grain, 0.35, accuracy: 0.0001)
        XCTAssertEqual(clampedLook.exposureDelta, -1.2, accuracy: 0.0001)
        XCTAssertEqual(clampedLook.contrast, 1.30, accuracy: 0.0001)
        XCTAssertFalse(PromptBuilder.containsBannedJargon(clampedLook.moodCaption))
        XCTAssertNil(noisy.hiddenFrame, "Degenerate < 0.14 box must be dropped")
        XCTAssertEqual(noisy.hardware.opticalIntent, .bokeh)

        // 3) No-op hiddenFrame (zoom 1.0 on [1.0] front cam + .original aspect) must be dropped,
        //    and ambiguous subjectStatus must ALWAYS drop hiddenFrame even with valid box/zoom!
        let noopHiddenJSON = """
        {
          "defects": [],
          "subjectStatus": "clear",
          "detectedSubjectName": "人物",
          "compositionScore": 89,
          "sceneType": "selfie",
          "tip": "完美",
          "guidance": { "direction": "holdStill", "amount": "none", "shortLabel": "完美", "isAligned": true },
          "cinemaLook": { "lutID": "dna_custom_film_01", "lutIntensity": 0.85, "moodCaption": "私人暖胶片" },
          "hiddenFrame": {
            "box": { "x": 0.20, "y": 0.20, "w": 0.60, "h": 0.60 },
            "recommendedZoom": 1.0,
            "recommendedAspect": "original",
            "tag": "1× 原画",
            "reasonShort": "维持原样"
          },
          "hardware": { "mode": "autoWithBias", "opticalIntent": "edgeToEdgeSharp" }
        }
        """
        let frontCaps = CameraCapabilityProfile(
            deviceClass: "FrontCamera",
            availableZoomFactors: [1.0],
            minISO: 50,
            maxISO: 3200,
            minShutterSeconds: 1.0 / 4000.0,
            maxShutterSeconds: 1.0 / 15.0,
            supportsVariableAperture: false,
            supportedApertureStops: [],
            fixedAperture: 1.9,
            supportsProRAW: false
        )
        let (noopClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: noopHiddenJSON, url: request.url!)
        }
        let frontDecision = try await noopClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: frontCaps,
            userIntent: nil
        )
        XCTAssertEqual(frontDecision.cinemaLook?.lutID, "dna_custom_film_01", "Custom dna_ LUT prefix must be preserved")
        XCTAssertNil(frontDecision.hiddenFrame, "No-op hiddenFrame changing neither zoom nor aspect must be dropped")
        XCTAssertEqual(frontDecision.hardware.opticalIntent, .edgeToEdgeSharp)

        let ambiguousWithHiddenJSON = """
        {
          "defects": ["画面主角不明确"],
          "subjectStatus": "ambiguous",
          "subjectCandidates": [
            { "id": "a", "name": "红色巴士", "box": { "x": 0.2, "y": 0.2, "w": 0.3, "h": 0.3 }, "hint": "切2倍突出" }
          ],
          "compositionScore": 55,
          "sceneType": "street",
          "tip": "",
          "guidance": null,
          "hiddenFrame": {
            "box": { "x": 0.20, "y": 0.20, "w": 0.50, "h": 0.50 },
            "recommendedZoom": 2.0,
            "recommendedAspect": "16:9",
            "tag": "2× 电影感",
            "reasonShort": "更紧凑"
          },
          "hardware": { "mode": "autoWithBias" }
        }
        """
        let (ambigClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: ambiguousWithHiddenJSON, url: request.url!)
        }
        let ambigDecision = try await ambigClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone18ProMain,
            userIntent: nil
        )
        XCTAssertEqual(ambigDecision.subjectStatus, .ambiguous)
        XCTAssertNil(ambigDecision.hiddenFrame, "hiddenFrame must ALWAYS be nil on ambiguous scenes")

        // 4) Validate V3.0 EXAMPLE OUTPUT JSON across all 3 upgraded/new prompts has zero banned jargon
        let directorMarker = try XCTUnwrap(PromptBuilder.directorSystemPrompt.range(of: "EXAMPLE OUTPUT:"))
        let directorEx = try JSONSanitizer.decode(
            DirectorDecision.self,
            from: String(PromptBuilder.directorSystemPrompt[directorMarker.upperBound...])
        )
        let exLook = try XCTUnwrap(directorEx.cinemaLook)
        XCTAssertFalse(PromptBuilder.containsBannedJargon(exLook.moodCaption))
        let exHidden = try XCTUnwrap(directorEx.hiddenFrame)
        XCTAssertFalse(PromptBuilder.containsBannedJargon(exHidden.tag))
        XCTAssertFalse(PromptBuilder.containsBannedJargon(exHidden.reasonShort))
        XCTAssertEqual(directorEx.hardware.opticalIntent, .freezeMotion)

        let contactMarker = try XCTUnwrap(PromptBuilder.contactSheetSystemPrompt.range(of: "EXAMPLE OUTPUT:"))
        let contactEx = try JSONSanitizer.decode(
            MasterContactSheetResult.self,
            from: String(PromptBuilder.contactSheetSystemPrompt[contactMarker.upperBound...])
        )
        XCTAssertEqual(contactEx.variants.count, 3)
        XCTAssertFalse(PromptBuilder.containsBannedJargon(contactEx.curatorNote))
        for variant in contactEx.variants {
            XCTAssertFalse(PromptBuilder.containsBannedJargon(variant.title))
            XCTAssertFalse(PromptBuilder.containsBannedJargon(variant.subtitle))
            XCTAssertFalse(PromptBuilder.containsBannedJargon(variant.recipe.styleName))
            XCTAssertFalse(PromptBuilder.containsBannedJargon(variant.recipe.explanation))
        }

        let dnaMarker = try XCTUnwrap(PromptBuilder.filmDNASystemPrompt.range(of: "EXAMPLE OUTPUT:"))
        let dnaEx = try JSONSanitizer.decode(
            FilmDNARecipe.self,
            from: String(PromptBuilder.filmDNASystemPrompt[dnaMarker.upperBound...])
        )
        XCTAssertEqual(dnaEx.swatches.count, 3)
        XCTAssertFalse(PromptBuilder.containsBannedJargon(dnaEx.name))
        XCTAssertFalse(PromptBuilder.containsBannedJargon(dnaEx.usageNote))
        XCTAssertEqual(dnaEx.preferredOpticalIntent, .starburst)
    }

    func testV30ProtocolBContactSheetWirePayloadAndFallbackGuarantee() async throws {
        let capturedBody = LockedBox<Data?>(nil)
        let contactSheetJSON = """
        {
          "curatorNote": "同一瞬间洗出三种胶片味道",
          "variants": [
            {
              "id": "v1_narrative",
              "title": "境一 · 午后胶片",
              "subtitle": "温暖通透，留住轻松呼吸感",
              "aspectBadge": "3:2",
              "recipe": {
                "styleName": "午后胶片",
                "explanation": "暖润柔和自然",
                "global": { "exposure": 0.1, "contrast": 1.04, "highlights": -0.15, "shadows": 0.15 },
                "film": { "grainAmount": 0.12, "halationAmount": 0.10, "lutID": "kodak_portra_400", "lutIntensity": 0.9 },
                "local": { "subjectExposure": 0.25, "backgroundExposure": -0.15, "skyExposure": -0.20 },
                "geometry": { "straightenDegrees": -1.5, "aspectRatio": "3:2", "cropScale": 0.94 }
              }
            },
            {
              "id": "v2_cinema",
              "title": "境二 · 银幕宽画",
              "subtitle": "宽银幕青橙光影",
              "aspectBadge": "2.39:1",
              "recipe": {
                "styleName": "银幕宽画",
                "explanation": "压暗四周更有故事感",
                "global": { "exposure": -0.15, "contrast": 1.08, "temperatureDelta": -180 },
                "film": { "grainAmount": 0.16, "halationAmount": 0.26, "lutID": "cinestill_800t", "lutIntensity": 0.92 },
                "geometry": { "straightenDegrees": 0.0, "aspectRatio": "2.39:1", "cropScale": 0.86 }
              }
            },
            {
              "id": "v3_gallery",
              "title": "三分法构图高光",
              "subtitle": "调低ISO曝光和色温",
              "aspectBadge": "构图",
              "recipe": {
                "styleName": "黑白胶片",
                "explanation": "明暗纯粹",
                "global": { "exposure": 9.9, "contrast": 1.12 },
                "film": { "grainAmount": 0.20, "lutID": "fake_hallucinated_lut", "lutIntensity": 1.5 },
                "geometry": { "straightenDegrees": 0.0, "aspectRatio": "4:5", "cropScale": 0.88 }
              }
            }
          ]
        }
        """

        let (client, _) = makeMockClient { request, body in
            capturedBody.set(body)
            return try Self.makeChatCompletionResponse(
                content: contactSheetJSON,
                reasoningContent: "Composing 3 radically distinct darkroom interpretations.",
                url: request.url!
            )
        }

        // Exercise through existential `any DeepSeekClientProtocol` as well to verify non-recursive witness dispatch!
        let protoClient: any DeepSeekClientProtocol = client
        let inputImage = try makeSyntheticPNGData(width: 2400, height: 1600)
        let baseRecipe = ColorRecipe(
            styleName: "基础调色",
            geometry: GeometryAdjustments(straightenDegrees: -1.8)
        )
        let result = try await protoClient.generateMasterContactSheet(
            imageData: inputImage,
            telemetry: .neutral,
            masks: ["subject", "sky", "background"],
            baseRecipe: baseRecipe
        )

        // Verify exact wire payload (`thinking: enabled + low`, temperature omitted, 1024px, detail: auto)
        let bodyData = try XCTUnwrap(capturedBody.get())
        let jsonObj = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(jsonObj["model"] as? String, "deepseek-flash")
        XCTAssertNil(jsonObj["temperature"], "temperature MUST be omitted when thinking is enabled")
        XCTAssertEqual(jsonObj["max_tokens"] as? Int, 2800)
        let thinking = try XCTUnwrap(jsonObj["thinking"] as? [String: Any])
        XCTAssertEqual(thinking["type"] as? String, "enabled")
        XCTAssertEqual(thinking["reasoning_effort"] as? String, "low")
        let responseFormat = try XCTUnwrap(jsonObj["response_format"] as? [String: Any])
        XCTAssertEqual(responseFormat["type"] as? String, "json_object")

        let decodedReq = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodyData)
        guard case .parts(let parts) = decodedReq.messages[1].content,
              case .text(let userText) = parts[0],
              case .imageURL(let imageURL) = parts[1] else {
            return XCTFail("Expected multimodal parts for Contact Sheet")
        }
        XCTAssertEqual(imageURL.detail, .auto)
        let dims = try XCTUnwrap(imageDimensions(fromJPEGDataURI: imageURL.url))
        XCTAssertEqual(max(dims.0, dims.1), 1024)
        XCTAssertTrue(userText.contains("subject"))
        XCTAssertTrue(userText.contains("sky"))
        XCTAssertTrue(userText.contains("Current base ColorRecipe"))
        XCTAssertTrue(userText.contains("基础调色"))

        // Verify parsed + clamped + sanitized 3 variants
        XCTAssertEqual(result.variants.count, 3)
        XCTAssertEqual(result.variants[0].recipe.film.lutID, "kodak_portra_400")
        XCTAssertEqual(result.variants[1].recipe.geometry.aspectRatio, .ratio239x100)
        XCTAssertEqual(result.variants[2].recipe.global.exposure, 3.0, accuracy: 0.0001)
        XCTAssertNil(result.variants[2].recipe.film.lutID, "Hallucinated LUT ID must be stripped")
        XCTAssertEqual(result.variants[2].aspectBadge, "4:5", "Jargon aspectBadge must fall back to aspectRatio rawValue")
        XCTAssertFalse(PromptBuilder.containsBannedJargon(result.variants[2].title))
        XCTAssertFalse(PromptBuilder.containsBannedJargon(result.variants[2].subtitle))

        // Verify fallback synthesis guarantees exactly 3 distinct variants when model returns only 1!
        let partialJSON = """
        {
          "curatorNote": "曝光和三分法构图不错",
          "variants": [
            {
              "id": "v1_narrative",
              "title": "境一 · 街头纪实",
              "subtitle": "克制真实",
              "aspectBadge": "3:2",
              "recipe": {
                "styleName": "街头纪实",
                "film": { "lutID": "fuji_classic_chrome", "lutIntensity": 0.9 },
                "geometry": { "aspectRatio": "3:2", "cropScale": 0.95 }
              }
            }
          ]
        }
        """
        let (partialClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: partialJSON, url: request.url!)
        }
        let filled = try await partialClient.generateMasterContactSheet(
            imageData: inputImage,
            telemetry: .neutral,
            masks: [],
            baseRecipe: baseRecipe
        )
        XCTAssertEqual(filled.variants.count, 3, "Must guarantee 3 master variants even if model returns 1")
        XCTAssertEqual(Set(filled.variants.map(\.id)).count, 3, "All 3 variant IDs must be unique")
        XCTAssertEqual(Set(filled.variants.compactMap(\.recipe.film.lutID)).count, 3, "All 3 variants should carry distinct film LUTs")
        XCTAssertEqual(filled.variants[1].recipe.geometry.straightenDegrees, -1.8, accuracy: 0.0001)
        XCTAssertFalse(PromptBuilder.containsBannedJargon(filled.curatorNote))
    }

    func testV30ProtocolDFilmDNAWirePayloadNormalizationAndConversion() async throws {
        let capturedBody = LockedBox<Data?>(nil)
        let rawDNAJSON = """
        {
          "id": "hongkong_midnight",
          "lutID": "bad_prefix_800t",
          "name": "三分法高光ISO胶片卷超级无敌长名字",
          "usageNote": "调高快门和色温适合雨夜",
          "swatches": [
            { "r": 0.08, "g": 0.24, "b": 0.28 }
          ],
          "redBand":    { "hueShiftDegrees": 120, "saturationDelta": 2.0, "luminanceDelta": -1.5 },
          "orangeBand": { "hueShiftDegrees": -4, "saturationDelta": 0.14, "luminanceDelta": 0.05 },
          "yellowBand": { "hueShiftDegrees": -12, "saturationDelta": -0.10, "luminanceDelta": 0.02 },
          "greenBand":  { "hueShiftDegrees": 20, "saturationDelta": -0.20, "luminanceDelta": -0.05 },
          "cyanBand":   { "hueShiftDegrees": -8, "saturationDelta": 0.24, "luminanceDelta": 0.04 },
          "blueBand":   { "hueShiftDegrees": -14, "saturationDelta": 0.12, "luminanceDelta": -0.06 },
          "skinProtection": 1.8,
          "contrast": 4.5,
          "pivot": 0.44,
          "toeLift": 0.50,
          "shoulderRoll": 0.80,
          "isMonochrome": false,
          "monochromeWeights": { "r": 0.4, "g": 0.6, "b": 0.0 },
          "shadowTintHue": 195,
          "shadowTintSat": 0.90,
          "highlightTintHue": 36,
          "highlightTintSat": 0.18,
          "halation": 3.0,
          "grain": 1.2,
          "vignette": 0.9,
          "preferredEVBias": -4.0,
          "preferredOpticalIntent": "starburst"
        }
        """

        let (client, _) = makeMockClient { request, body in
            capturedBody.set(body)
            return try Self.makeChatCompletionResponse(
                content: rawDNAJSON,
                reasoningContent: "Deconstructing cyan shadow split-tone and amber tungsten highlights.",
                url: request.url!
            )
        }

        let inputImage = try makeSyntheticPNGData(width: 2048, height: 1536)
        let dna = try await client.extractFilmDNA(referenceImageData: inputImage)

        // Verify exact wire payload (`thinking: enabled + low`, temperature omitted, 1024px, detail: auto)
        let bodyData = try XCTUnwrap(capturedBody.get())
        let jsonObj = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(jsonObj["model"] as? String, "deepseek-flash")
        XCTAssertNil(jsonObj["temperature"], "temperature MUST be omitted when thinking is enabled")
        XCTAssertEqual(jsonObj["max_tokens"] as? Int, 1600)
        let thinking = try XCTUnwrap(jsonObj["thinking"] as? [String: Any])
        XCTAssertEqual(thinking["type"] as? String, "enabled")
        XCTAssertEqual(thinking["reasoning_effort"] as? String, "low")
        let responseFormat = try XCTUnwrap(jsonObj["response_format"] as? [String: Any])
        XCTAssertEqual(responseFormat["type"] as? String, "json_object")

        let decodedReq = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodyData)
        guard case .parts(let parts) = decodedReq.messages[1].content,
              case .imageURL(let imageURL) = parts[1] else {
            return XCTFail("Expected multimodal parts for Film DNA extraction")
        }
        XCTAssertEqual(imageURL.detail, .auto)
        let dims = try XCTUnwrap(imageDimensions(fromJPEGDataURI: imageURL.url))
        XCTAssertEqual(max(dims.0, dims.1), 1024)

        // Verify strict clamping, dna_ prefix, 3-swatch padding, jargon sanitization, and LUT compiler handoff!
        XCTAssertTrue(dna.lutID.hasPrefix("dna_") && dna.lutID.count > 4)
        XCTAssertEqual(dna.swatches.count, 3, "Missing swatches must pad to exactly 3")
        XCTAssertFalse(PromptBuilder.containsBannedJargon(dna.name))
        XCTAssertLessThanOrEqual(dna.name.count, 12)
        XCTAssertFalse(PromptBuilder.containsBannedJargon(dna.usageNote))
        XCTAssertLessThanOrEqual(dna.usageNote.count, 20)
        XCTAssertEqual(dna.redBand.hueShiftDegrees, 35.0, accuracy: 0.0001)
        XCTAssertEqual(dna.redBand.saturationDelta, 0.65, accuracy: 0.0001)
        XCTAssertEqual(dna.redBand.luminanceDelta, -0.35, accuracy: 0.0001)
        XCTAssertEqual(dna.skinProtection, 1.0, accuracy: 0.0001)
        XCTAssertEqual(dna.contrast, 1.45, accuracy: 0.0001)
        XCTAssertEqual(dna.toeLift, 0.10, accuracy: 0.0001)
        XCTAssertEqual(dna.shoulderRoll, 0.35, accuracy: 0.0001)
        XCTAssertEqual(dna.shadowTintSat, 0.45, accuracy: 0.0001)
        XCTAssertEqual(dna.halation, 0.60, accuracy: 0.0001)
        XCTAssertEqual(dna.grain, 0.35, accuracy: 0.0001)
        XCTAssertEqual(dna.vignette, 0.40, accuracy: 0.0001)
        XCTAssertEqual(dna.preferredEVBias, -1.2, accuracy: 0.0001)
        XCTAssertEqual(dna.preferredOpticalIntent, .starburst)
        XCTAssertEqual(dna.monochromeWeights.r + dna.monochromeWeights.g + dna.monochromeWeights.b, 1.0, accuracy: 0.0001)

        let recipe = dna.toColorRecipe()
        XCTAssertEqual(recipe.film.lutID, dna.lutID)
        let registeredID = FilmLUTEngine.compileAndRegisterFilmDNA(dna)
        XCTAssertEqual(registeredID, dna.lutID)
        XCTAssertTrue(FilmLUTEngine.isLUTRegistered(id: dna.lutID))

        // Red-Team P1 regression: two extractions returning identical AI `id` & `dna_*` `lutID`
        // MUST mint distinct UUIDs so they never overwrite each other in `FilmLUTEngine`'s global cache.
        let collidingJSON = rawDNAJSON.replacingOccurrences(of: "bad_prefix_800t", with: "dna_neon_800t")
        let (collidingClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: collidingJSON, url: request.url!)
        }
        let stockA = try await collidingClient.extractFilmDNA(referenceImageData: inputImage)
        let stockB = try await collidingClient.extractFilmDNA(referenceImageData: inputImage)
        XCTAssertNotEqual(stockA.id, stockB.id)
        XCTAssertNotEqual(stockA.lutID, stockB.lutID)
        XCTAssertNotEqual(stockA.lutID, "dna_neon_800t")
        XCTAssertNotEqual(stockB.lutID, "dna_neon_800t")
        XCTAssertTrue(stockA.lutID.hasPrefix("dna_") && stockB.lutID.hasPrefix("dna_"))
    }

    // MARK: - 15. V3.0.1 Real-Device Spatial Sign Physics Guard, Off-Center Zoom-Crop Guard & Jargon Guard

    func testV301SpatialDirectionPhysicsGuardFlipsAndBlocksEdgeSuicides() async throws {
        let img = try makeSyntheticPNGData(width: 400, height: 300)

        // 1) Right-edge clipped subject ("白色空调", x: 0.72, w: 0.26 -> maxX=0.98, midX=0.85) + AI emits "left"
        //    -> Physics Guard MUST FLIP to `.right` (yawDeltaDegrees > 0, "往右移", rescue reason)!
        let rightEdgeSuicideJSON = """
        {
          "defects": ["右侧有杂物遮挡"],
          "subjectStatus": "clear",
          "detectedSubjectName": "白色空调",
          "detectedSubjectBox": { "x": 0.72, "y": 0.25, "w": 0.26, "h": 0.20 },
          "subjectCandidates": [],
          "compositionScore": 64,
          "reasonShort": "避开右侧杂物",
          "sceneType": "indoor_room",
          "tip": "往左移",
          "guidance": {
            "direction": "left",
            "amount": "medium",
            "yawDeltaDegrees": -14.0,
            "shortLabel": "往左移",
            "isAligned": false
          },
          "hardware": { "mode": "autoWithBias" }
        }
        """
        let (rightClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: rightEdgeSuicideJSON, url: request.url!)
        }
        let rightFixed = try await rightClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone16Main,
            userIntent: nil
        )
        let rg = try XCTUnwrap(rightFixed.guidance)
        XCTAssertEqual(rg.direction, .right, "Right-edge subject + AI 'left' must FLIP to .right")
        XCTAssertTrue(rg.yawDeltaDegrees > 0.0)
        XCTAssertEqual(rg.shortLabel, "往右移")
        XCTAssertEqual(rightFixed.tip, "往右移")
        XCTAssertFalse(rg.isAligned)
        XCTAssertEqual(rightFixed.reasonShort, "右侧快切到了，往回带一点")

        // 2) Healthy off-center Rule-of-Thirds placement (x: 0.56, w: 0.24 -> midX=0.68, maxX=0.80 <= 0.88)
        //    MUST be preserved untouched (NEVER falsely forced back to dead-center)!
        let healthyThirdsJSON = """
        {
          "defects": ["左侧空间不够舒展"],
          "subjectStatus": "clear",
          "detectedSubjectName": "窗边人像",
          "detectedSubjectBox": { "x": 0.56, "y": 0.30, "w": 0.24, "h": 0.35 },
          "subjectCandidates": [],
          "compositionScore": 72,
          "reasonShort": "留出左侧空间更舒展",
          "sceneType": "portrait",
          "tip": "往左移",
          "guidance": {
            "direction": "left",
            "amount": "small",
            "yawDeltaDegrees": -8.0,
            "shortLabel": "往左移",
            "isAligned": false
          },
          "hardware": { "mode": "autoWithBias" }
        }
        """
        let (thirdsClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: healthyThirdsJSON, url: request.url!)
        }
        let thirdsPreserved = try await thirdsClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone16Main,
            userIntent: nil
        )
        let tgPreserved = try XCTUnwrap(thirdsPreserved.guidance)
        XCTAssertEqual(tgPreserved.direction, .left, "Healthy right-third placement (maxX=0.80) MUST NOT be overridden")
        XCTAssertEqual(tgPreserved.shortLabel, "往左移")
        XCTAssertEqual(thirdsPreserved.reasonShort, "留出左侧空间更舒展")

        // 3) Symmetric Left-edge flip (`minX = 0.02` + AI "right" -> FLIP to `.left`, yaw < 0)
        let leftEdgeJSON = """
        {
          "defects": ["左侧有窗框"],
          "subjectStatus": "clear",
          "detectedSubjectName": "黑猫",
          "detectedSubjectBox": { "x": 0.02, "y": 0.35, "w": 0.24, "h": 0.25 },
          "compositionScore": 65,
          "sceneType": "indoor_room",
          "tip": "往右移",
          "guidance": { "direction": "right", "amount": "medium", "yawDeltaDegrees": 15.0, "shortLabel": "往右移", "isAligned": false },
          "hardware": { "mode": "autoWithBias" }
        }
        """
        let (leftClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: leftEdgeJSON, url: request.url!)
        }
        let leftFixed = try await leftClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone16Main,
            userIntent: nil
        )
        let lg = try XCTUnwrap(leftFixed.guidance)
        XCTAssertEqual(lg.direction, .left)
        XCTAssertTrue(lg.yawDeltaDegrees < 0.0)
        XCTAssertEqual(lg.shortLabel, "往左移")
        XCTAssertEqual(leftFixed.reasonShort, "左侧快切到了，往回带一点")

        // 4) Symmetric Top-edge flip (`minY = 0.03` + AI "tiltDown" -> FLIP to `.tiltUp`, pitch > 0)
        let topEdgeJSON = """
        {
          "defects": ["顶部太挤"],
          "subjectStatus": "clear",
          "detectedSubjectName": "吊灯",
          "detectedSubjectBox": { "x": 0.35, "y": 0.03, "w": 0.30, "h": 0.20 },
          "compositionScore": 66,
          "sceneType": "indoor_room",
          "tip": "压低镜头",
          "guidance": { "direction": "tiltDown", "amount": "medium", "pitchDeltaDegrees": -12.0, "shortLabel": "压低镜头", "isAligned": false },
          "hardware": { "mode": "autoWithBias" }
        }
        """
        let (topClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: topEdgeJSON, url: request.url!)
        }
        let topFixed = try await topClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone16Main,
            userIntent: nil
        )
        let tg = try XCTUnwrap(topFixed.guidance)
        XCTAssertEqual(tg.direction, .tiltUp)
        XCTAssertTrue(tg.pitchDeltaDegrees > 0.0)
        XCTAssertEqual(tg.shortLabel, "抬高镜头")
        XCTAssertEqual(topFixed.reasonShort, "顶部快切到了，往上带一点")

        // 5) Symmetric Bottom-edge flip (`maxY = 0.98` + AI "tiltUp" -> FLIP to `.tiltDown`, pitch < 0)
        let bottomEdgeJSON = """
        {
          "defects": ["底部快切掉了"],
          "subjectStatus": "clear",
          "detectedSubjectName": "咖啡杯",
          "detectedSubjectBox": { "x": 0.35, "y": 0.74, "w": 0.30, "h": 0.24 },
          "compositionScore": 66,
          "sceneType": "cafe",
          "tip": "抬高镜头",
          "guidance": { "direction": "tiltUp", "amount": "medium", "pitchDeltaDegrees": 13.0, "shortLabel": "抬高镜头", "isAligned": false },
          "hardware": { "mode": "autoWithBias" }
        }
        """
        let (bottomClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: bottomEdgeJSON, url: request.url!)
        }
        let bottomFixed = try await bottomClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone16Main,
            userIntent: nil
        )
        let bg = try XCTUnwrap(bottomFixed.guidance)
        XCTAssertEqual(bg.direction, .tiltDown)
        XCTAssertTrue(bg.pitchDeltaDegrees < 0.0)
        XCTAssertEqual(bg.shortLabel, "压低镜头")
        XCTAssertEqual(bottomFixed.reasonShort, "底部快切到了，往下带一点")

        // 5b) `.down` on top-edge subject & `.up` on bottom-edge subject also flip identically!
        let downOnTopJSON = topEdgeJSON.replacingOccurrences(of: "\"tiltDown\"", with: "\"down\"")
        let (downTopClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: downOnTopJSON, url: request.url!)
        }
        let downTopFixed = try await downTopClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone16Main,
            userIntent: nil
        )
        XCTAssertEqual(downTopFixed.guidance?.direction, .tiltUp)
        XCTAssertTrue((downTopFixed.guidance?.pitchDeltaDegrees ?? 0) > 0.0)

        let upOnBottomJSON = bottomEdgeJSON.replacingOccurrences(of: "\"tiltUp\"", with: "\"up\"")
        let (upBottomClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: upOnBottomJSON, url: request.url!)
        }
        let upBottomFixed = try await upBottomClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone16Main,
            userIntent: nil
        )
        XCTAssertEqual(upBottomFixed.guidance?.direction, .tiltDown)
        XCTAssertTrue((upBottomFixed.guidance?.pitchDeltaDegrees ?? 0) < 0.0)

        // 6) DirectorSessionMemory MUST NOT suppress an edge-rescue reversal even within 2 seconds!
        var memory = DirectorSessionMemory()
        let t0 = Date(timeIntervalSince1970: 1_736_500_000)
        memory.record(
            decision: DirectorDecision(
                sceneType: "indoor_room",
                compositionScore: 68,
                tip: "往左移",
                guidance: SpatialGuidance(direction: .left, amount: .small, yawDeltaDegrees: -10, shortLabel: "往左移", isAligned: false),
                detectedSubjectName: "白色空调",
                detectedSubjectBox: NormalizedRect(x: 0.58, y: 0.25, w: 0.26, h: 0.20)
            ),
            now: t0
        )
        let rescueStabilized = memory.stabilize(decision: rightFixed, now: t0.addingTimeInterval(2.0))
        XCTAssertEqual(rescueStabilized.guidance?.direction, .right)
    }

    func testV301OffCenterZoomCropSafetyGuardSuppressesUnsafeZoomAndAllowsCenteredZoom() async throws {
        let img = try makeSyntheticPNGData(width: 400, height: 300)

        // 1) Off-center circled subject at 0.6x (x: 0.62, y: 0.18, w: 0.24, h: 0.14) + AI emits zoomFactor 2.0
        //    -> MUST suppress `hardware.zoomFactor = nil` and guide camera `.right` / `.tiltUp` toward subject!
        let offCenterZoomJSON = """
        {
          "defects": [],
          "subjectStatus": "clear",
          "detectedSubjectName": "白色空调",
          "detectedSubjectBox": { "x": 0.62, "y": 0.18, "w": 0.24, "h": 0.14 },
          "compositionScore": 84,
          "reasonShort": "切2倍拍空调",
          "sceneType": "indoor_room",
          "tip": "切2倍更干净",
          "guidance": {
            "direction": "zoomIn",
            "amount": "medium",
            "shortLabel": "切2倍更干净",
            "isAligned": false,
            "recommendedZoomFactor": 2.0
          },
          "hardware": { "mode": "autoWithBias", "zoomFactor": 2.0 }
        }
        """
        let (offCenterClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: offCenterZoomJSON, url: request.url!)
        }
        let wideTelemetry = CameraTelemetry(
            iso: 100,
            shutterSeconds: 1.0 / 120.0,
            aperture: 1.6,
            evBias: 0.0,
            exposureTargetOffset: 0.0,
            zoomFactor: 0.6,
            equivalentFocalLengthMM: 16,
            kelvin: 5200,
            tint: 0,
            focusLensPosition: 0.5,
            highlightClipPct: 1.0,
            shadowClipPct: 1.0,
            meanLuma: 0.5
        )
        let selection = UserSubjectSelection(
            name: "白色空调",
            normalizedBox: NormalizedRect(x: 0.62, y: 0.18, w: 0.24, h: 0.14),
            mode: .freehandLasso
        )
        let guarded = try await offCenterClient.analyzeViewfinder(
            imageData: img,
            telemetry: wideTelemetry,
            capabilities: .iPhone16Main,
            userIntent: nil,
            sessionContext: nil,
            isVerificationPass: false,
            selectedSubject: selection
        )
        XCTAssertNil(guarded.hardware.zoomFactor, "Unsafe off-center 0.6x -> 2.0x zoom MUST be suppressed")
        let gg = try XCTUnwrap(guarded.guidance)
        XCTAssertTrue(gg.direction == .right || gg.direction == .tiltUp, "Must guide camera toward upper-right subject")
        XCTAssertNil(gg.recommendedZoomFactor)
        XCTAssertFalse(gg.isAligned)
        XCTAssertEqual(guarded.reasonShort, "先把白色空调带进画面里")

        // 2) Centered subject at 1.0x (x: 0.40, y: 0.40, w: 0.20, h: 0.20) + AI emits zoomFactor 2.0
        //    -> Fits cleanly inside safe [0.28, 0.72] center crop -> zoomFactor = 2.0 is PRESERVED!
        let centeredZoomJSON = """
        {
          "defects": ["四周边缘太乱"],
          "subjectStatus": "clear",
          "detectedSubjectName": "白色空调",
          "detectedSubjectBox": { "x": 0.40, "y": 0.40, "w": 0.20, "h": 0.20 },
          "compositionScore": 68,
          "reasonShort": "去掉边缘杂物",
          "sceneType": "indoor_room",
          "tip": "切2倍更干净",
          "guidance": {
            "direction": "zoomIn",
            "amount": "medium",
            "shortLabel": "切2倍更干净",
            "isAligned": false,
            "recommendedZoomFactor": 2.0
          },
          "hardware": { "mode": "autoWithBias", "zoomFactor": 2.0 }
        }
        """
        let (centeredClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: centeredZoomJSON, url: request.url!)
        }
        let preserved = try await centeredClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone16Main,
            userIntent: nil
        )
        XCTAssertEqual(preserved.hardware.zoomFactor, 2.0, "Centered subject fitting in 2x crop must preserve zoomFactor = 2.0")
        XCTAssertEqual(preserved.guidance?.direction, .zoomIn)
        XCTAssertEqual(preserved.guidance?.recommendedZoomFactor, 2.0)

        // 3) Red-Team P1 regression — Nil-Zoom Bypass:
        //    `direction: "zoomIn"` with nil `recommendedZoomFactor` AND nil `hardware.zoomFactor` on
        //    far-right subject (x: 0.72..0.94) at 1.0x -> `validateAndFormatSmartZoom` auto-fills 2.0x ->
        //    post-snap zoom-crop guard MUST still catch & suppress it!
        let nilZoomBypassJSON = """
        {
          "defects": ["边缘太乱"],
          "subjectStatus": "clear",
          "detectedSubjectName": "白色空调",
          "detectedSubjectBox": { "x": 0.72, "y": 0.35, "w": 0.22, "h": 0.25 },
          "compositionScore": 65,
          "reasonShort": "拉近更干净",
          "sceneType": "indoor_room",
          "tip": "切2倍更干净",
          "guidance": {
            "direction": "zoomIn",
            "amount": "medium",
            "shortLabel": "切2倍更干净",
            "isAligned": false,
            "recommendedZoomFactor": null
          },
          "hardware": { "mode": "autoWithBias", "zoomFactor": null }
        }
        """
        let (nilZoomClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: nilZoomBypassJSON, url: request.url!)
        }
        let nilZoomGuarded = try await nilZoomClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone16Main,
            userIntent: nil
        )
        XCTAssertNil(nilZoomGuarded.hardware.zoomFactor, "Nil-zoom auto-filled 2.0x must still be caught by post-snap guard")
        XCTAssertEqual(nilZoomGuarded.guidance?.direction, .right)
        XCTAssertNil(nilZoomGuarded.guidance?.recommendedZoomFactor)

        // 4) Red-Team P1 regression — Optical-Stop Snap Bypass:
        //    At 1.0x ([0.5, 1.0, 2.0]) with subjectBox(x: 0.24..0.49), 1.5x passes (minSafe=0.197 <= 0.24),
        //    but snapping 1.5x -> 2.0x makes minSafe=0.28 > 0.24 -> post-snap guard MUST catch & suppress!
        let snapBypassJSON = """
        {
          "defects": ["边缘有杂物"],
          "subjectStatus": "clear",
          "detectedSubjectName": "桌角咖啡",
          "detectedSubjectBox": { "x": 0.24, "y": 0.35, "w": 0.25, "h": 0.30 },
          "compositionScore": 66,
          "reasonShort": "切焦段更干净",
          "sceneType": "cafe",
          "tip": "切2倍更干净",
          "guidance": {
            "direction": "zoomIn",
            "amount": "medium",
            "shortLabel": "切2倍更干净",
            "isAligned": false,
            "recommendedZoomFactor": 1.5
          },
          "hardware": { "mode": "autoWithBias", "zoomFactor": 1.5 }
        }
        """
        let (snapClient, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: snapBypassJSON, url: request.url!)
        }
        let snapGuarded = try await snapClient.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone16Main,
            userIntent: nil
        )
        XCTAssertNil(snapGuarded.hardware.zoomFactor, "1.5x -> 2.0x snap clipping minX=0.24 MUST be caught post-snap")
        XCTAssertEqual(snapGuarded.guidance?.direction, .left)
        XCTAssertNil(snapGuarded.guidance?.recommendedZoomFactor)
    }

    func testV301CandidateHintJargonSanitizationAndCameraSignPromptRules() async throws {
        let img = try makeSyntheticPNGData(width: 400, height: 300)
        let jargonCandJSON = """
        {
          "defects": ["画面主角不明确"],
          "subjectStatus": "ambiguous",
          "subjectCandidates": [
            { "id": "chair", "name": "白椅", "box": { "x": 0.15, "y": 0.50, "w": 0.30, "h": 0.40 }, "hint": "居中构图更利落" },
            { "id": "desk",  "name": "木桌", "box": { "x": 0.45, "y": 0.55, "w": 0.30, "h": 0.35 }, "hint": "重心抬高更稳重" },
            { "id": "ac",    "name": "白色空调", "box": { "x": 0.62, "y": 0.18, "w": 0.24, "h": 0.14 }, "hint": "凑近拍更干净" }
          ],
          "compositionScore": 55,
          "reasonShort": "请点选你想拍的主角",
          "sceneType": "indoor_room",
          "tip": "",
          "guidance": null,
          "hardware": { "mode": "autoWithBias" }
        }
        """
        let (client, _) = makeMockClient { request, _ in
            return try Self.makeChatCompletionResponse(content: jargonCandJSON, url: request.url!)
        }
        let result = try await client.analyzeViewfinder(
            imageData: img,
            telemetry: .neutral,
            capabilities: .iPhone16Main,
            userIntent: nil
        )
        XCTAssertEqual(result.subjectCandidates.count, 3)
        XCTAssertEqual(result.subjectCandidates[0].name, "白椅")
        XCTAssertFalse(result.subjectCandidates[0].hint.contains("构图"))
        XCTAssertEqual(result.subjectCandidates[0].hint, "")
        XCTAssertEqual(result.subjectCandidates[1].name, "木桌")
        XCTAssertFalse(result.subjectCandidates[1].hint.contains("重心"))
        XCTAssertEqual(result.subjectCandidates[1].hint, "")
        XCTAssertEqual(result.subjectCandidates[2].name, "白色空调")
        XCTAssertEqual(result.subjectCandidates[2].hint, "凑近拍更干净")

        XCTAssertTrue(PromptBuilder.directorSystemPrompt.contains("镜头移动方向正负铁律"))
        XCTAssertTrue(PromptBuilder.directorSystemPrompt.contains("INTERNAL COMPOSITION GRAMMAR"))
        XCTAssertTrue(PromptBuilder.directorSystemPrompt.contains("x ≈ 0.33"))
        XCTAssertTrue(PromptBuilder.directorSystemPrompt.contains("x ≈ 0.67"))
        XCTAssertTrue(PromptBuilder.containsBannedJargon("居中构图更利落"))
        XCTAssertTrue(PromptBuilder.containsBannedJargon("重心抬高更稳重"))
        XCTAssertTrue(PromptBuilder.containsBannedJargon("三分线更稳"))
    }
}
