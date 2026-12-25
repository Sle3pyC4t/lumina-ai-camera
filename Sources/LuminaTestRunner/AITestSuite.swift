import CoreGraphics
import Foundation
import ImageIO
import LuminaCore
import UniformTypeIdentifiers

// MARK: - Thread-Safe Mock URLProtocol for AITestSuite

private final class AIMockHandlerRegistry: @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest, Data) async throws -> (HTTPURLResponse, Data)

    static let shared = AIMockHandlerRegistry()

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

private final class AIMockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = AIMockHandlerRegistry.Handler

    static func registerHandler(for host: String, handler: @escaping Handler) {
        AIMockHandlerRegistry.shared.register(host: host, handler: handler)
    }

    static func unregisterHandler(for host: String) {
        AIMockHandlerRegistry.shared.unregister(host: host)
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
        guard let handler = AIMockHandlerRegistry.shared.handler(for: capturedRequest.url?.host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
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

private final class AILockedBox<Value>: @unchecked Sendable {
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

// MARK: - AITestSuite

/// Native Swift executable test suite mirroring `Tests/LuminaCoreTests/DeepSeekClientTests.swift`.
public enum AITestSuite {
    public static func runAll(_ runner: inout TestRunner) async {
        print("\n--- DeepSeekClient / AI Engine Tests ---")

        await runner.runAsync("DeepSeekClientTests.analyzeViewfinderSendsExactPayloadAndClampsDecision") {
            let capturedRequest = AILockedBox<URLRequest?>(nil)
            let capturedBody = AILockedBox<Data?>(nil)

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

            let (client, host, _) = makeMockClient { request, body in
                capturedRequest.set(request)
                capturedBody.set(body)
                return try makeChatCompletionResponse(content: rawModelJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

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

            let req = try assertNotNil(capturedRequest.get())
            try assertEqual(req.httpMethod, "POST")
            try assertTrue(req.url?.path.hasSuffix("/chat/completions") == true)
            try assertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test-lumina-key")
            try assertEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/json")

            let bodyData = try assertNotNil(capturedBody.get())
            let jsonObj = try assertNotNil(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            try assertEqual(jsonObj["model"] as? String, "deepseek-flash")
            try assertEqual(jsonObj["max_tokens"] as? Int, 650)
            try assertEqual(try assertNotNil(jsonObj["temperature"] as? Double), 0.1, accuracy: 0.0001)

            let thinking = try assertNotNil(jsonObj["thinking"] as? [String: Any])
            try assertEqual(thinking["type"] as? String, "disabled")
            try assertNil(thinking["reasoning_effort"])

            let responseFormat = try assertNotNil(jsonObj["response_format"] as? [String: Any])
            try assertEqual(responseFormat["type"] as? String, "json_object")

            let decodedReq = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodyData)
            try assertEqual(decodedReq.messages.count, 2)
            guard case .parts(let parts) = decodedReq.messages[1].content else {
                try fail("Expected multimodal parts for viewfinder user message")
            }
            try assertEqual(parts.count, 2)
            if case .text(let promptText) = parts[0] {
                try assertTrue(promptText.contains("把晚霞拍金黄一点"))
                try assertTrue(promptText.contains("1.48"))
                try assertTrue(promptText.contains("12.5"))
            } else {
                try fail("Expected text part first")
            }

            if case .imageURL(let imageURL) = parts[1] {
                try assertEqual(imageURL.detail, .low)
                try assertTrue(imageURL.url.hasPrefix("data:image/jpeg;base64,"))
                let dims = try assertNotNil(imageDimensions(fromJPEGDataURI: imageURL.url))
                try assertEqual(dims.0, 512)
                try assertEqual(dims.1, 256)
            } else {
                try fail("Expected image_url part second")
            }

            try assertEqual(decision.sceneType, "sunset_portrait")
            try assertEqual(decision.compositionScore, 74)
            try assertEqual(decision.tip, "往右移")
            let guidance = try assertNotNil(decision.guidance)
            try assertEqual(guidance.direction, .right)
            try assertEqual(guidance.amount, .small)
            try assertEqual(guidance.shortLabel, "往右移")
            try assertFalse(guidance.isAligned)
            try assertEqual(guidance.yawDeltaDegrees, 4.5, accuracy: 0.0001)
            try assertEqual(decision.hardware.mode, .aperturePriority)
            try assertEqual(decision.hardware.zoomFactor, 2.0)
            try assertEqual(decision.hardware.evBias, -0.7)
            try assertEqual(decision.hardware.targetAperture, 1.8)
            try assertEqual(decision.hardware.whiteBalanceKelvin, 6200)
            try assertEqual(decision.hardware.focusPoint, NormalizedPoint(x: 0.51, y: 1.0))
            let guideBox = try assertNotNil(decision.guideBox)
            try assertEqual(guideBox.x, 0.80, accuracy: 0.0001)
            try assertEqual(guideBox.y, 0.0, accuracy: 0.0001)
            try assertEqual(guideBox.w, 0.20, accuracy: 0.0001)
            let usage = await client.lastUsage
            try assertEqual(usage?.totalTokens, 460)
        }

        await runner.runAsync("DeepSeekClientTests.generateColorRecipeWithThinkingEnabledOmitsTemperatureAndUses1024px") {
            let capturedBody = AILockedBox<Data?>(nil)
            let recipeJSON = """
            {
              "styleName": "富士 Classic Chrome 蓝调",
              "explanation": "压低高光霓虹保留色彩层次",
              "global": {
                "exposure": 9.5,
                "contrast": 1.08,
                "highlights": -0.45,
                "shadows": 0.30,
                "temperatureDelta": -280
              },
              "geometry": {
                "straightenDegrees": -1.4,
                "aspectRatio": "16:9",
                "cropCenterOffset": { "x": 0.0, "y": -0.04 },
                "cropScale": 0.05
              }
            }
            """

            let (client, host, _) = makeMockClient(pathPrefix: "/v1") { request, body in
                capturedBody.set(body)
                try assertEqual(request.url?.path, "/v1/chat/completions")
                return try makeChatCompletionResponse(
                    content: recipeJSON,
                    reasoningContent: "Checking highlight clipping...",
                    url: request.url!
                )
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let inputImage = try makeSyntheticPNGData(width: 1500, height: 3000)
            let recipe = try await client.generateColorRecipe(
                imageData: inputImage,
                telemetry: .neutral,
                userIntent: "电影感胶片色调",
                enableThinking: true
            )

            let bodyData = try assertNotNil(capturedBody.get())
            let jsonObj = try assertNotNil(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            try assertEqual(jsonObj["model"] as? String, "deepseek-flash")
            try assertEqual(jsonObj["max_tokens"] as? Int, 1200)
            try assertNil(jsonObj["temperature"], "temperature must be omitted when thinking is enabled")

            let thinking = try assertNotNil(jsonObj["thinking"] as? [String: Any])
            try assertEqual(thinking["type"] as? String, "enabled")
            try assertEqual(thinking["reasoning_effort"] as? String, "low")

            let decodedReq = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodyData)
            guard case .parts(let parts) = decodedReq.messages[1].content,
                  case .imageURL(let imageURL) = parts[1] else {
                try fail("Expected multimodal image part")
            }
            try assertEqual(imageURL.detail, .auto)
            let dims = try assertNotNil(imageDimensions(fromJPEGDataURI: imageURL.url))
            try assertEqual(dims.0, 512)
            try assertEqual(dims.1, 1024)

            try assertEqual(recipe.global.exposure, 3.0, accuracy: 0.0001)
            try assertEqual(recipe.geometry.aspectRatio, .ratio16x9)
            try assertEqual(recipe.geometry.cropScale, 0.25, accuracy: 0.0001)
            let reasoning = await client.lastReasoningContent
            try assertEqual(reasoning, "Checking highlight clipping...")
        }

        await runner.runAsync("DeepSeekClientTests.generateColorRecipeWithThinkingDisabledSetsFastModeAndTemp") {
            let capturedBody = AILockedBox<Data?>(nil)
            let (client, host, _) = makeMockClient { request, body in
                capturedBody.set(body)
                return try makeChatCompletionResponse(
                    content: #"{"styleName":"Fast Clean","global":{"contrast":1.05}}"#,
                    url: request.url!
                )
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let inputImage = try makeSyntheticPNGData(width: 600, height: 400)
            let recipe = try await client.generateColorRecipe(
                imageData: inputImage,
                telemetry: nil,
                userIntent: nil,
                enableThinking: false
            )

            let bodyData = try assertNotNil(capturedBody.get())
            let jsonObj = try assertNotNil(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            let thinking = try assertNotNil(jsonObj["thinking"] as? [String: Any])
            try assertEqual(thinking["type"] as? String, "disabled")
            try assertNil(thinking["reasoning_effort"])
            try assertEqual(try assertNotNil(jsonObj["temperature"] as? Double), 0.2, accuracy: 0.0001)
            try assertEqual(recipe.global.contrast, 1.05, accuracy: 0.0001)
            try assertEqual(recipe.splitTone, .identity)
        }

        await runner.runAsync("DeepSeekClientTests.refineColorRecipeDoesNotResendImageAndPreservesHistory") {
            let capturedBody = AILockedBox<Data?>(nil)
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
              "global": { "exposure": -0.1, "contrast": 1.08, "shadows": 0.45 },
              "film": { "grainAmount": 0.12, "grainSize": 1.1, "halationAmount": 0.20, "vignetteIntensity": 0.25 }
            }
            """

            let (client, host, _) = makeMockClient { request, body in
                capturedBody.set(body)
                return try makeChatCompletionResponse(content: refinedJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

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

            let bodyData = try assertNotNil(capturedBody.get())
            let bodyString = try assertNotNil(String(data: bodyData, encoding: .utf8))
            try assertFalse(bodyString.contains("image_url"))
            try assertFalse(bodyString.contains("data:image/jpeg;base64"))

            let decodedReq = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodyData)
            try assertEqual(decodedReq.thinking, .enabled(effort: .low))
            try assertNil(decodedReq.temperature)
            try assertEqual(decodedReq.maxTokens, 1200)
            try assertEqual(decodedReq.messages.count, 4)
            for msg in decodedReq.messages {
                if case .parts = msg.content {
                    try fail("Multi-turn refinement must not include multimodal image parts")
                }
            }
            try assertEqual(refined.global.shadows, 0.45, accuracy: 0.0001)
            try assertEqual(refined.film.grainAmount, 0.12, accuracy: 0.0001)
        }

        await runner.runAsync("DeepSeekClientTests.selectBestBurstShotSendsAllFramesAndValidatesBounds") {
            let capturedBody = AILockedBox<Data?>(nil)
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

            let (client, host, _) = makeMockClient { request, body in
                capturedBody.set(body)
                return try makeChatCompletionResponse(content: burstJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let img = try makeSyntheticPNGData(width: 1200, height: 800)
            let result = try await client.selectBestBurstShot(
                images: [img, img, img],
                userIntent: "选表情最自然的一张"
            )

            let bodyData = try assertNotNil(capturedBody.get())
            let jsonObj = try assertNotNil(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            try assertEqual(jsonObj["max_tokens"] as? Int, 800)
            try assertNil(jsonObj["temperature"])

            let decodedReq = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodyData)
            guard case .parts(let parts) = decodedReq.messages[1].content else {
                try fail("Expected multimodal parts for burst selection")
            }
            let imageParts = parts.compactMap { part -> DeepSeekImageURL? in
                if case .imageURL(let url) = part { return url }
                return nil
            }
            try assertEqual(imageParts.count, 3)
            for imagePart in imageParts {
                try assertEqual(imagePart.detail, .low)
                let dims = try assertNotNil(imageDimensions(fromJPEGDataURI: imagePart.url))
                try assertEqual(max(dims.0, dims.1), 512)
            }

            try assertEqual(result.bestIndex, 2)
            try assertEqual(result.rankings.count, 3)
            try assertEqual(result.rankings.first?.index, 2)
            try assertEqual(result.rankings.first?.score, 94)
        }

        await runner.runAsync("DeepSeekClientTests.selectBestBurstShotRejectsInvalidImageCount") {
            let (client, host, _) = makeMockClient { _, _ in
                try fail("Network should not be invoked for invalid burst count")
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let img = try makeSyntheticPNGData(width: 200, height: 200)
            try await assertThrowsAsync {
                _ = try await client.selectBestBurstShot(images: [img], userIntent: nil)
            } errorHandler: { error in
                guard case DeepSeekError.invalidRequest = error else {
                    try fail("Expected invalidRequest, got \(error)")
                }
            }
            try await assertThrowsAsync {
                _ = try await client.selectBestBurstShot(images: Array(repeating: img, count: 7), userIntent: nil)
            } errorHandler: { error in
                guard case DeepSeekError.invalidRequest = error else {
                    try fail("Expected invalidRequest, got \(error)")
                }
            }
        }

        await runner.runAsync("DeepSeekClientTests.markdownWrappedAndThinkPrefixedJSONRecovery") {
            let messyResponse = """
            <think>Evaluating sunset lighting and framing...</think>
            Here is your photography direction:
            ```json
            {
              "sceneType": "golden_hour",
              "compositionScore": 72,
              "tip": "保留 {金色} \\"暖光\\" 剪影",
              "hardware": { "mode": "autoWithBias", "evBias": -0.3 }
            }
            ```
            Hope this helps!
            """

            let (client, host, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: messyResponse, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let img = try makeSyntheticPNGData(width: 400, height: 300)
            let decision = try await client.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )

            try assertEqual(decision.sceneType, "golden_hour")
            try assertEqual(decision.compositionScore, 72)
            try assertEqual(decision.tip, #"保留 {金色} "暖光" 剪影"#)
            try assertEqual(decision.hardware.evBias, -0.3)
        }

        runner.run("DeepSeekClientTests.jsonSanitizerRejectsMalformedAndEmptyStrings") {
            try assertThrows(try JSONSanitizer.extractJSONObjectString(from: "   \n  ")) { error in
                try assertEqual(error as? JSONSanitizerError, .emptyInput)
            }
            try assertThrows(try JSONSanitizer.extractJSONObjectString(from: "No JSON here at all")) { error in
                try assertEqual(error as? JSONSanitizerError, .noJSONObjectFound)
            }
            try assertThrows(try JSONSanitizer.extractJSONObjectString(from: #"{"unclosed": true"#)) { error in
                try assertEqual(error as? JSONSanitizerError, .unbalancedBraces)
            }
        }

        await runner.runAsync("DeepSeekClientTests.httpErrorMapping401And429And500") {
            let img = try makeSyntheticPNGData(width: 300, height: 200)

            let (client401, host401, _) = makeMockClient { request, _ in
                let body = #"{"error":{"message":"Invalid API key","code":"invalid_api_key"}}"#.data(using: .utf8)!
                let http = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
                return (http, body)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host401) }
            try await assertThrowsAsync {
                _ = try await client401.testConnection()
            } errorHandler: { error in
                try assertEqual(error as? DeepSeekError, .unauthorized(message: "Invalid API key"))
            }

            let (client429, host429, _) = makeMockClient { request, _ in
                let body = #"{"error":{"message":"Rate limit reached","code":429}}"#.data(using: .utf8)!
                let http = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 429,
                    httpVersion: nil,
                    headerFields: ["Retry-After": "15"]
                )!
                return (http, body)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host429) }
            try await assertThrowsAsync {
                _ = try await client429.analyzeViewfinder(
                    imageData: img,
                    telemetry: .neutral,
                    capabilities: .iPhone16Main,
                    userIntent: nil
                )
            } errorHandler: { error in
                try assertEqual(error as? DeepSeekError, .rateLimited(retryAfterSeconds: 15, message: "Rate limit reached"))
            }

            let (client500, host500, _) = makeMockClient { request, _ in
                let body = #"{"error":{"message":"Upstream inference overloaded"}}"#.data(using: .utf8)!
                let http = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
                return (http, body)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host500) }
            try await assertThrowsAsync {
                _ = try await client500.generateColorRecipe(
                    imageData: img,
                    telemetry: nil,
                    userIntent: nil,
                    enableThinking: false
                )
            } errorHandler: { error in
                try assertEqual(error as? DeepSeekError, .serverError(statusCode: 500, message: "Upstream inference overloaded"))
            }
        }

        await runner.runAsync("DeepSeekClientTests.missingAPIKeyThrowsAndSecretStoreWorks") {
            let (emptyClient, emptyHost, _) = makeMockClient(apiKey: "   ") { _, _ in
                try fail("Network should not be invoked when API key is missing")
            }
            defer { AIMockURLProtocol.unregisterHandler(for: emptyHost) }

            try await assertThrowsAsync {
                _ = try await emptyClient.testConnection()
            } errorHandler: { error in
                try assertEqual(error as? DeepSeekError, .missingAPIKey)
            }

            let host = "mock-\(UUID().uuidString.lowercased()).deepseek.test"
            AIMockURLProtocol.registerHandler(for: host) { request, _ in
                try assertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-from-keychain")
                return try makeChatCompletionResponse(content: #"{"ok": true}"#, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let store = InMemorySecretStore()
            try store.saveDeepSeekAPIKey("sk-from-keychain")
            let sessionConfig = URLSessionConfiguration.ephemeral
            sessionConfig.protocolClasses = [AIMockURLProtocol.self]
            let client = DeepSeekClient(
                secretStore: store,
                configuration: DeepSeekConfiguration(baseURL: URL(string: "https://\(host)")!),
                session: URLSession(configuration: sessionConfig)
            )
            let ok = try await client.testConnection()
            try assertTrue(ok)
        }

        runner.run("DeepSeekClientTests.imageEncoderResizingDimensionsAndNoUpscaling") {
            let landscapePNG = try makeSyntheticPNGData(width: 2000, height: 1000)
            let landscapeResult = try ImageEncoder.encode(imageData: landscapePNG, preset: .viewfinder)
            try assertEqual(landscapeResult.width, 512)
            try assertEqual(landscapeResult.height, 256)
            try assertTrue(landscapeResult.dataURI.hasPrefix("data:image/jpeg;base64,"))
            try assertFalse(landscapeResult.jpegData.isEmpty)

            let portraitPNG = try makeSyntheticPNGData(width: 1500, height: 3000)
            let portraitResult = try ImageEncoder.encode(imageData: portraitPNG, preset: .darkroom)
            try assertEqual(portraitResult.width, 512)
            try assertEqual(portraitResult.height, 1024)

            let smallPNG = try makeSyntheticPNGData(width: 320, height: 240)
            let smallResult = try ImageEncoder.encode(imageData: smallPNG, preset: .viewfinder)
            try assertEqual(smallResult.width, 320)
            try assertEqual(smallResult.height, 240)

            try assertThrows(try ImageEncoder.encode(imageData: Data("not-an-image".utf8), preset: .viewfinder)) { error in
                try assertEqual(error as? ImageEncoderError, .invalidImageData)
            }
        }

        await runner.runAsync("DeepSeekClientTests.directorRequestCoordinatorCancelsSupersededRequest") {
            let (client, host, _) = makeMockClient { request, body in
                let bodyText = String(data: body, encoding: .utf8) ?? ""
                if bodyText.contains("FIRST_FRAME") {
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    return try makeChatCompletionResponse(
                        content: #"{"sceneType":"stale_first","compositionScore":10,"tip":"old"}"#,
                        url: request.url!
                    )
                } else {
                    try await Task.sleep(nanoseconds: 20_000_000)
                    return try makeChatCompletionResponse(
                        content: #"{"sceneType":"fresh_second","compositionScore":95,"tip":"new"}"#,
                        url: request.url!
                    )
                }
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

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

            try await Task.sleep(nanoseconds: 50_000_000)

            let secondDecision = try await coordinator.requestAnalysis(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                userIntent: "SECOND_FRAME"
            )

            try assertEqual(secondDecision.sceneType, "fresh_second")
            try assertEqual(secondDecision.compositionScore, 95)

            do {
                _ = try await firstTask.value
                try fail("Expected first superseded request to be cancelled")
            } catch let error as DeepSeekError {
                try assertEqual(error, .cancelled)
            } catch is CancellationError {
                // Acceptable
            }
        }

        runner.run("DeepSeekClientTests.configurationURLResolutionAndValidation") {
            try assertEqual(
                try DeepSeekConfiguration().chatCompletionsURL().absoluteString,
                "https://api.deepseek.com/chat/completions"
            )
            try assertEqual(
                try DeepSeekConfiguration(baseURL: URL(string: "https://api.deepseek.com/")!).chatCompletionsURL().absoluteString,
                "https://api.deepseek.com/chat/completions"
            )
            try assertEqual(
                try DeepSeekConfiguration(baseURL: URL(string: "https://proxy.example.com/v1/")!).chatCompletionsURL().absoluteString,
                "https://proxy.example.com/v1/chat/completions"
            )
            try assertEqual(
                try DeepSeekConfiguration(baseURL: URL(string: "https://api.deepseek.com/chat/completions")!).chatCompletionsURL().absoluteString,
                "https://api.deepseek.com/chat/completions"
            )
            let invalidScheme = DeepSeekConfiguration(baseURL: URL(string: "ftp://api.deepseek.com")!)
            try assertThrows(try invalidScheme.chatCompletionsURL()) { error in
                guard case DeepSeekError.invalidBaseURL = error else {
                    try fail("Expected invalidBaseURL, got \(error)")
                }
            }
        }

        runner.run("DeepSeekClientTests.jsonSanitizerHandlesBOMProseBracesAndEscapedBackslashes") {
            let input = "\u{FEFF}Note {draft}: {\"tip\": \"end slash \\\\\", \"nested\": {\"ok\": true}} trailing"
            let extracted = try JSONSanitizer.extractJSONObjectString(from: input)
            try assertEqual(extracted, #"{"tip": "end slash \\", "nested": {"ok": true}}"#)

            let data = try JSONSanitizer.extractJSONObjectData(from: input)
            let dict = try assertNotNil(JSONSerialization.jsonObject(with: data) as? [String: Any])
            try assertEqual(dict["tip"] as? String, #"end slash \"#)
        }

        await runner.runAsync("DeepSeekClientTests.timeoutEmptyResponseMalformedPayloadAndEmptyRefinementErrors") {
            let img = try makeSyntheticPNGData(width: 240, height: 180)

            let (timeoutClient, timeoutHost, _) = makeMockClient { _, _ in
                throw URLError(.timedOut)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: timeoutHost) }
            try await assertThrowsAsync {
                _ = try await timeoutClient.analyzeViewfinder(
                    imageData: img,
                    telemetry: .neutral,
                    capabilities: .iPhone16Main,
                    userIntent: nil
                )
            } errorHandler: { error in
                try assertEqual(error as? DeepSeekError, .timeout)
            }

            let (emptyClient, emptyHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: "   ", url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: emptyHost) }
            try await assertThrowsAsync {
                _ = try await emptyClient.generateColorRecipe(
                    imageData: img,
                    telemetry: nil,
                    userIntent: nil,
                    enableThinking: false
                )
            } errorHandler: { error in
                try assertEqual(error as? DeepSeekError, .emptyResponse)
            }

            let (garbageClient, garbageHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: "Sorry, cannot help.", url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: garbageHost) }
            try await assertThrowsAsync {
                _ = try await garbageClient.analyzeViewfinder(
                    imageData: img,
                    telemetry: .neutral,
                    capabilities: .iPhone16Main,
                    userIntent: nil
                )
            } errorHandler: { error in
                guard case DeepSeekError.invalidJSON = error else {
                    try fail("Expected invalidJSON, got \(error)")
                }
            }

            try await assertThrowsAsync {
                _ = try await garbageClient.refineColorRecipe(
                    currentRecipe: .identity,
                    conversationHistory: [],
                    userIntent: "   \n  ",
                    enableThinking: true
                )
            } errorHandler: { error in
                guard case DeepSeekError.invalidRequest = error else {
                    try fail("Expected invalidRequest, got \(error)")
                }
            }
        }

        runner.run("DeepSeekClientTests.imageEncoderAppliesEXIFOrientation") {
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
            let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
            let context = try assertNotNil(CGContext(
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
            let cgImage = try assertNotNil(context.makeImage())

            let orientedJPEG = NSMutableData()
            let dest = try assertNotNil(CGImageDestinationCreateWithData(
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
            try assertTrue(CGImageDestinationFinalize(dest))

            let encoded = try ImageEncoder.encode(imageData: orientedJPEG as Data, preset: .viewfinder)
            try assertEqual(encoded.width, 256)
            try assertEqual(encoded.height, 512)
        }

        await runner.runAsync("DeepSeekClientTests.runtimeConfigurationAndAPIKeyUpdate") {
            let capturedAuth = AILockedBox<String?>(nil)
            let capturedModel = AILockedBox<String?>(nil)

            let (client, host, baseURL) = makeMockClient(apiKey: "sk-initial") { request, body in
                capturedAuth.set(request.value(forHTTPHeaderField: "Authorization"))
                if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                    capturedModel.set(obj["model"] as? String)
                }
                return try makeChatCompletionResponse(content: #"{"ok":true}"#, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            await client.updateAPIKey("sk-updated-live")
            await client.updateConfiguration(DeepSeekConfiguration(baseURL: baseURL, model: "deepseek-flash-custom"))

            let ok = try await client.testConnection()
            try assertTrue(ok)
            try assertEqual(capturedAuth.get(), "Bearer sk-updated-live")
            try assertEqual(capturedModel.get(), "deepseek-flash-custom")
        }

        await runner.runAsync("DeepSeekClientTests.spatialGuidanceClampingAutoAlignAndJargonSanitization") {
            let img = try makeSyntheticPNGData(width: 400, height: 300)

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
            let (jargonClient, jargonHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: jargonJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: jargonHost) }

            let sanitized = try await jargonClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            let g1 = try assertNotNil(sanitized.guidance)
            try assertEqual(g1.direction, .left)
            try assertEqual(g1.amount, .medium)
            try assertEqual(g1.shortLabel, "往左移")
            try assertEqual(sanitized.tip, "往左移")
            try assertFalse(PromptBuilder.containsBannedJargon(g1.shortLabel))
            try assertFalse(PromptBuilder.containsBannedJargon(sanitized.tip))
            try assertEqual(g1.pitchDeltaDegrees, 30.0, accuracy: 0.0001)
            try assertEqual(g1.rollDeltaDegrees, -30.0, accuracy: 0.0001)
            try assertEqual(g1.yawDeltaDegrees, -30.0, accuracy: 0.0001)
            try assertEqual(g1.currentSubjectPoint, NormalizedPoint(x: 1.0, y: 0.0))
            try assertEqual(g1.targetPoint, NormalizedPoint(x: 0.0, y: 1.0))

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
            let (alignedClient, alignedHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: alignedJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: alignedHost) }

            let aligned = try await alignedClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                userIntent: nil
            )
            try assertEqual(aligned.compositionScore, 100)
            let g2 = try assertNotNil(aligned.guidance)
            try assertEqual(g2.direction, .holdStill)
            try assertEqual(g2.amount, .none)
            try assertTrue(g2.isAligned)
            try assertEqual(g2.shortLabel, "完美")
            try assertEqual(aligned.tip, "完美")
        }

        runner.run("DeepSeekClientTests.promptsEnforceV2SpatialGuidanceAndBanJargon") {
            let directorPrompt = PromptBuilder.directorSystemPrompt
            for requiredToken in [
                "defects", "reasonShort", "recommendedZoomFactor",
                "zoomIn", "zoomOut",
                "guidance", "shortLabel", "isAligned",
                "currentSubjectPoint", "targetPoint",
                "pitchDeltaDegrees", "rollDeltaDegrees", "yawDeltaDegrees",
                "compositionScore >= 88", "12–18°"
            ] {
                try assertTrue(
                    directorPrompt.contains(requiredToken),
                    "directorSystemPrompt missing token: \(requiredToken)"
                )
            }
            try assertFalse(
                directorPrompt.contains("4.5"),
                "directorSystemPrompt must not anchor tiny 4.5° shifts"
            )
            let schemaMarker = try assertNotNil(directorPrompt.range(of: "REQUIRED JSON SCHEMA"))
            let schemaSection = String(directorPrompt[schemaMarker.upperBound...])
            let defectsIdx = try assertNotNil(schemaSection.range(of: "\"defects\"")).lowerBound
            let scoreIdx = try assertNotNil(schemaSection.range(of: "\"compositionScore\"")).lowerBound
            let guidanceIdx = try assertNotNil(schemaSection.range(of: "\"guidance\"")).lowerBound
            try assertTrue(defectsIdx < scoreIdx && scoreIdx < guidanceIdx)

            for lutID in ["fuji_classic_chrome", "kodak_portra_400", "ricoh_positive", "cinestill_800t", "leica_monochrom"] {
                try assertTrue(
                    PromptBuilder.darkroomSystemPrompt.contains(lutID),
                    "darkroomSystemPrompt missing 3D LUT id: \(lutID)"
                )
            }

            for jargon in PromptBuilder.bannedPhotographyJargon {
                try assertTrue(
                    directorPrompt.contains(jargon),
                    "directorSystemPrompt must explicitly ban jargon: \(jargon)"
                )
            }
            for direction in MoveDirection.allCases {
                try assertTrue(
                    directorPrompt.contains(direction.defaultShortLabel),
                    "directorSystemPrompt missing allowed label: \(direction.defaultShortLabel)"
                )
            }

            let directorMarker = try assertNotNil(directorPrompt.range(of: "EXAMPLE OUTPUT:"))
            let directorExample = try JSONSanitizer.decode(
                DirectorDecision.self,
                from: String(directorPrompt[directorMarker.upperBound...])
            )
            let exampleGuidance = try assertNotNil(directorExample.guidance)
            try assertEqual(directorExample.tip, exampleGuidance.shortLabel)
            try assertFalse(directorExample.defects.isEmpty)
            try assertFalse(exampleGuidance.isAligned)
            try assertTrue(abs(exampleGuidance.yawDeltaDegrees) >= 10.0)
            try assertFalse(PromptBuilder.containsBannedJargon(exampleGuidance.shortLabel))
            try assertFalse(PromptBuilder.containsBannedJargon(directorExample.tip))
            if let reason = directorExample.reasonShort {
                try assertFalse(PromptBuilder.containsBannedJargon(reason))
                try assertLessThanOrEqual(reason.count, 10)
            }
            try assertNil(directorExample.hardware.zoomFactor)

            let darkroomMarker = try assertNotNil(PromptBuilder.darkroomSystemPrompt.range(of: "EXAMPLE OUTPUT:"))
            let darkroomExample = try JSONSanitizer.decode(
                ColorRecipe.self,
                from: String(PromptBuilder.darkroomSystemPrompt[darkroomMarker.upperBound...])
            )
            try assertEqual(darkroomExample.film.lutID, "fuji_classic_chrome")
            try assertFalse(PromptBuilder.containsBannedJargon(darkroomExample.styleName))
            try assertFalse(PromptBuilder.containsBannedJargon(darkroomExample.explanation))

            let burstMarker = try assertNotNil(PromptBuilder.burstSelectionSystemPrompt.range(of: "EXAMPLE OUTPUT:"))
            let burstExample = try JSONSanitizer.decode(
                BurstSelectionResult.self,
                from: String(PromptBuilder.burstSelectionSystemPrompt[burstMarker.upperBound...])
            )
            try assertFalse(PromptBuilder.containsBannedJargon(burstExample.summary))
            for rank in burstExample.rankings {
                try assertFalse(PromptBuilder.containsBannedJargon(rank.note))
            }
        }

        runner.run("DeepSeekClientTests.deepSeekErrorDescriptionsArePlainChinese") {
            try assertEqual(DeepSeekError.missingAPIKey.errorDescription, "请先在设置中填写 AI 密钥")
            try assertEqual(DeepSeekError.unauthorized(message: "Invalid").errorDescription, "AI 密钥无效，请在设置中检查")
            try assertEqual(DeepSeekError.networkError("offline").errorDescription, "当前无网络，滤镜和拍照仍可正常使用")
            try assertEqual(DeepSeekError.timeout.errorDescription, "AI 响应超时，再点一下试试")
            try assertEqual(
                DeepSeekError.rateLimited(retryAfterSeconds: nil, message: nil).errorDescription,
                "请求太频繁了，稍等几秒再试"
            )
            try assertEqual(
                DeepSeekError.rateLimited(retryAfterSeconds: 15, message: "429").errorDescription,
                "请求太频繁了，请 15 秒后再试"
            )
            try assertEqual(DeepSeekError.emptyResponse.errorDescription, "AI 这次没看清画面，再试一次")
            try assertEqual(DeepSeekError.invalidJSON(rawContent: "{", reason: "bad").errorDescription, "AI 这次没看清画面，再试一次")
            try assertEqual(DeepSeekError.decodingFailed(rawContent: "{}", reason: "type").errorDescription, "AI 这次没看清画面，再试一次")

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
                try assertFalse(text.isEmpty)
                for raw in bannedRawTerms {
                    try assertFalse(
                        text.localizedCaseInsensitiveContains(raw),
                        "DeepSeekError leaked raw term '\(raw)': \(text)"
                    )
                }
            }
        }

        await runner.runAsync("DeepSeekClientTests.directorSessionContextInjectedWithoutDuplicateImages") {
            let capturedBodies = AILockedBox<[Data]>([])
            let callIndex = AILockedBox<Int>(0)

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

            let (client, host, _) = makeMockClient { request, body in
                var bodies = capturedBodies.get()
                bodies.append(body)
                capturedBodies.set(bodies)

                let idx = callIndex.get()
                callIndex.set(idx + 1)
                return try makeChatCompletionResponse(
                    content: idx == 0 ? turn1JSON : turn2JSON,
                    url: request.url!
                )
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let clock = AILockedBox<Date>(Date(timeIntervalSince1970: 1_735_100_000))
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
            try assertEqual(first.guidance?.direction, .left)

            clock.set(clock.get().addingTimeInterval(3.0))
            let second = try await coordinator.requestAnalysis(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                userIntent: nil
            )
            try assertEqual(second.guidance?.direction, .up)

            let bodies = capturedBodies.get()
            try assertEqual(bodies.count, 2)

            let decodedTurn2 = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodies[1])
            try assertEqual(decodedTurn2.messages.count, 2)
            guard case .parts(let parts) = decodedTurn2.messages[1].content else {
                try fail("Expected multimodal parts for turn 2")
            }
            let imageParts = parts.filter {
                if case .imageURL = $0 { return true }
                return false
            }
            try assertEqual(imageParts.count, 1, "Session memory must NEVER duplicate prior images")

            if case .text(let promptText) = parts[0] {
                try assertTrue(promptText.contains("recentSession"))
                try assertTrue(promptText.contains("拍暖一点，显腿长"))
                try assertTrue(promptText.contains("direction=left"))
                try assertTrue(promptText.contains("3s ago"))
            } else {
                try fail("Expected text part first in turn 2")
            }

            try assertTrue(PromptBuilder.directorSystemPrompt.contains("recentSession"))
            try assertTrue(PromptBuilder.directorSystemPrompt.contains("NEVER flip-flop"))
        }

        runner.run("DeepSeekClientTests.directorSessionMemoryExpirationAndSlidingWindow") {
            var memory = DirectorSessionMemory()
            let t0 = Date(timeIntervalSince1970: 1_735_200_000)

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
            try assertEqual(snapAt12s.recentTurns.count, 4)
            try assertEqual(snapAt12s.recentTurns.first?.sceneType, "scene_2")
            try assertEqual(snapAt12s.recentTurns.last?.sceneType, "scene_5")
            try assertEqual(snapAt12s.activeUserPreference, "暖色胶片")

            let snapAt95s = memory.snapshot(now: t0.addingTimeInterval(95.0))
            try assertEqual(snapAt95s.recentTurns.map(\.sceneType), ["scene_3", "scene_4", "scene_5"])
            try assertEqual(snapAt95s.activeUserPreference, "暖色胶片")

            let snapAt101s = memory.snapshot(now: t0.addingTimeInterval(101.0))
            try assertTrue(snapAt101s.recentTurns.isEmpty)
            try assertEqual(snapAt101s.activeUserPreference, "暖色胶片")

            let snapAt181s = memory.snapshot(now: t0.addingTimeInterval(181.0))
            try assertTrue(snapAt181s.isEmpty)
        }

        await runner.runAsync("DeepSeekClientTests.directorSessionFlipFlopDampenerAndGrossOvershoot") {
            var memory = DirectorSessionMemory()
            let t0 = Date(timeIntervalSince1970: 1_735_300_000)

            let leftDecision = DirectorDecision(
                sceneType: "portrait",
                compositionScore: 72,
                tip: "往左移",
                guidance: SpatialGuidance(direction: .left, amount: .small, yawDeltaDegrees: -4.0, shortLabel: "往左移", isAligned: false)
            )
            memory.record(decision: leftDecision, userIntent: nil, now: t0)

            let rightSmallLowScore = DirectorDecision(
                sceneType: "portrait",
                compositionScore: 45,
                tip: "往右移",
                guidance: SpatialGuidance(direction: .right, amount: .small, yawDeltaDegrees: 3.5, shortLabel: "往右移", isAligned: false)
            )
            let dampenedLowScore = memory.stabilize(decision: rightSmallLowScore, now: t0.addingTimeInterval(2.0))
            try assertNil(dampenedLowScore.guidance)
            try assertEqual(dampenedLowScore.tip, "")

            let rightSmall = DirectorDecision(
                sceneType: "portrait",
                compositionScore: 71,
                tip: "往右移",
                guidance: SpatialGuidance(direction: .right, amount: .small, yawDeltaDegrees: 3.5, shortLabel: "往右移", isAligned: false)
            )
            let dampenedSmall = memory.stabilize(decision: rightSmall, now: t0.addingTimeInterval(2.0))
            try assertNil(dampenedSmall.guidance)
            try assertEqual(dampenedSmall.tip, "")

            let rightMediumDecent = DirectorDecision(
                sceneType: "portrait",
                compositionScore: 78,
                tip: "往右移",
                guidance: SpatialGuidance(direction: .right, amount: .medium, yawDeltaDegrees: 6.0, shortLabel: "往右移", isAligned: false)
            )
            let dampenedMedium = memory.stabilize(decision: rightMediumDecent, now: t0.addingTimeInterval(3.0))
            try assertNil(dampenedMedium.guidance)
            try assertEqual(dampenedMedium.tip, "")

            let rightLarge = DirectorDecision(
                sceneType: "portrait",
                compositionScore: 52,
                tip: "往右移",
                guidance: SpatialGuidance(direction: .right, amount: .large, yawDeltaDegrees: 14.0, shortLabel: "往右移", isAligned: false)
            )
            let notDampenedLarge = memory.stabilize(decision: rightLarge, now: t0.addingTimeInterval(2.0))
            try assertEqual(notDampenedLarge.guidance?.direction, .right)
            try assertEqual(notDampenedLarge.guidance?.amount, .large)
            try assertEqual(notDampenedLarge.guidance?.isAligned, false)

            let afterWindow = memory.stabilize(decision: rightSmall, now: t0.addingTimeInterval(11.0))
            try assertEqual(afterWindow.guidance?.direction, .right)
            try assertEqual(afterWindow.guidance?.isAligned, false)

            try assertTrue(DirectorSessionMemory.areOppositeDirections(.up, .down))
            try assertTrue(DirectorSessionMemory.areOppositeDirections(.up, .tiltDown))
            try assertTrue(DirectorSessionMemory.areOppositeDirections(.tiltUp, .down))
            try assertTrue(DirectorSessionMemory.areOppositeDirections(.levelLeft, .levelRight))
            try assertTrue(DirectorSessionMemory.areOppositeDirections(.closer, .back))
            try assertFalse(DirectorSessionMemory.areOppositeDirections(.left, .up))

            let turnCounter = AILockedBox<Int>(0)
            let (client, host, _) = makeMockClient { request, _ in
                let idx = turnCounter.get()
                turnCounter.set(idx + 1)
                let payload: String
                if idx == 0 {
                    payload = #"{"sceneType":"street","compositionScore":72,"tip":"往左移","guidance":{"direction":"left","amount":"small","yawDeltaDegrees":-4.0,"shortLabel":"往左移","isAligned":false},"hardware":{"mode":"autoWithBias"}}"#
                } else {
                    payload = #"{"sceneType":"street","compositionScore":73,"tip":"往右移","guidance":{"direction":"right","amount":"small","yawDeltaDegrees":3.8,"shortLabel":"往右移","isAligned":false},"hardware":{"mode":"autoWithBias"}}"#
                }
                return try makeChatCompletionResponse(content: payload, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let clock = AILockedBox<Date>(t0)
            let coordinator = DirectorRequestCoordinator(client: client, nowProvider: { clock.get() })
            let img = try makeSyntheticPNGData(width: 320, height: 240)

            let d1 = try await coordinator.requestAnalysis(imageData: img, telemetry: .neutral, capabilities: .iPhone16Main)
            try assertEqual(d1.guidance?.direction, .left)

            clock.set(t0.addingTimeInterval(2.0))
            let d2 = try await coordinator.requestAnalysis(imageData: img, telemetry: .neutral, capabilities: .iPhone16Main)
            try assertNil(d2.guidance)
            try assertEqual(d2.tip, "")
        }

        await runner.runAsync("DeepSeekClientTests.directorSessionShutterCapturedAndResetLifecycle") {
            let clock = AILockedBox<Date>(Date(timeIntervalSince1970: 1_735_400_000))
            let (client, host, _) = makeMockClient { request, _ in
                let payload = #"{"sceneType":"cafe","compositionScore":70,"tip":"往左移","guidance":{"direction":"left","amount":"small","yawDeltaDegrees":-4.0,"shortLabel":"往左移","isAligned":false},"hardware":{"mode":"autoWithBias"}}"#
                return try makeChatCompletionResponse(content: payload, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let coordinator = DirectorRequestCoordinator(client: client, nowProvider: { clock.get() })
            let img = try makeSyntheticPNGData(width: 320, height: 240)

            _ = try await coordinator.requestAnalysis(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: "复古暖色调"
            )

            let beforeShutter = await coordinator.currentSessionSnapshot()
            try assertEqual(beforeShutter.recentTurns.count, 1)
            try assertEqual(beforeShutter.activeUserPreference, "复古暖色调")

            await coordinator.recordShutterCaptured()
            let afterShutter = await coordinator.currentSessionSnapshot()
            try assertTrue(afterShutter.recentTurns.isEmpty)
            try assertEqual(afterShutter.activeUserPreference, "复古暖色调")

            await coordinator.resetSession(preserveUserPreference: true)
            let afterSoftReset = await coordinator.currentSessionSnapshot()
            try assertEqual(afterSoftReset.activeUserPreference, "复古暖色调")

            await coordinator.resetSession()
            let afterFullReset = await coordinator.currentSessionSnapshot()
            try assertTrue(afterFullReset.isEmpty)
            try assertNil(afterFullReset.activeUserPreference)
        }

        await runner.runAsync("DeepSeekClientTests.defectFirstAntiSycophantGuardNeverMarksFlawedFrameAligned") {
            let img = try makeSyntheticPNGData(width: 400, height: 300)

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
            let (client, host, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: sycophantJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let decision = try await client.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertEqual(decision.defects, ["左侧有窗框遮挡"])
            try assertLessThanOrEqual(decision.compositionScore, 79)
            let guidance = try assertNotNil(decision.guidance)
            try assertFalse(guidance.isAligned, "Flawed frame with active defects must NEVER be aligned")
            try assertNotEqual(guidance.direction, .holdStill)
            try assertNotEqual(guidance.shortLabel, "完美")
            try assertNotEqual(decision.tip, "完美")
            try assertNil(decision.reasonShort)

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
            let (longClient, longHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: longReasonJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: longHost) }

            let capped = try await longClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            let reason = try assertNotNil(capped.reasonShort)
            try assertEqual(reason.count, 12)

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
                try assertEqual(stabilized.guidance?.direction, .right)
                try assertEqual(stabilized.guidance?.isAligned, false)
                try assertNotEqual(stabilized.guidance?.shortLabel, "完美")
            }
        }

        await runner.runAsync("DeepSeekClientTests.smartZoomRecommendationSyncsGuidanceAndHardware") {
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
            let (client, host, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: zoomJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let decision = try await client.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                userIntent: nil
            )
            let guidance = try assertNotNil(decision.guidance)
            try assertEqual(guidance.direction, .zoomIn)
            try assertEqual(guidance.shortLabel, "切2倍更干净")
            try assertEqual(guidance.recommendedZoomFactor, 2.0)
            try assertEqual(decision.hardware.zoomFactor, 2.0)
            try assertEqual(decision.reasonShort, "去掉杂乱边缘")
            try assertEqual(decision.tip, "切2倍更干净")
            try assertFalse(guidance.isAligned)
        }

        await runner.runAsync("DeepSeekClientTests.verifyOnAlignPassInjectsPriorDefectsAndConfirmsCleanFrame") {
            let capturedBodies = AILockedBox<[Data]>([])
            let callIndex = AILockedBox<Int>(0)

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

            let (client, host, _) = makeMockClient { request, body in
                var list = capturedBodies.get()
                list.append(body)
                capturedBodies.set(list)
                let idx = callIndex.get()
                callIndex.set(idx + 1)
                return try makeChatCompletionResponse(
                    content: idx == 0 ? initialJSON : verifiedJSON,
                    url: request.url!
                )
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let clock = AILockedBox<Date>(Date(timeIntervalSince1970: 1_735_600_000))
            let coordinator = DirectorRequestCoordinator(client: client, nowProvider: { clock.get() })
            let img = try makeSyntheticPNGData(width: 400, height: 300)

            let initial = try await coordinator.requestAnalysis(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain
            )
            try assertEqual(initial.defects, ["左侧有窗框遮挡"])
            try assertEqual(initial.guidance?.direction, .right)

            clock.set(clock.get().addingTimeInterval(2.5))
            let verified = try await coordinator.verifyAlignment(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                verificationRound: 1
            )
            try assertTrue(verified.defects.isEmpty)
            try assertEqual(verified.compositionScore, 91)
            try assertEqual(verified.guidance?.direction, .holdStill)
            try assertEqual(verified.guidance?.isAligned, true)
            try assertEqual(verified.guidance?.shortLabel, "完美")
            try assertEqual(verified.reasonShort, "干净了，正好拍")

            let bodies = capturedBodies.get()
            try assertEqual(bodies.count, 2)
            let verifyReq = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodies[1])
            guard case .parts(let parts) = verifyReq.messages[1].content,
                  case .text(let promptText) = parts[0] else {
                try fail("Expected multimodal parts for verification pass")
            }
            try assertTrue(promptText.contains("VERIFY-ON-ALIGN"))
            try assertTrue(promptText.contains("左侧有窗框遮挡"))
            let imageCount = parts.filter {
                if case .imageURL = $0 { return true }
                return false
            }.count
            try assertEqual(imageCount, 1)
        }

        runner.run("DeepSeekClientTests.oppositeZoom12SecondCooldownBlocksPingPongRegardlessOfDefects") {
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
            try assertEqual(memory.snapshot(now: t0).recentTurns.last?.zoomFactor, 2.0)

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
            try assertEqual(blockedWithDefect.guidance?.direction, .back)
            try assertEqual(blockedWithDefect.guidance?.shortLabel, "退后点")
            try assertNil(blockedWithDefect.guidance?.recommendedZoomFactor)
            try assertNil(blockedWithDefect.hardware.zoomFactor)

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
            try assertNil(blockedClean.guidance)
            try assertEqual(blockedClean.tip, "")
            try assertNil(blockedClean.hardware.zoomFactor)

            let afterCooldown = memory.stabilize(decision: zoomOutWithDefect, now: t0.addingTimeInterval(13.0))
            try assertEqual(afterCooldown.guidance?.direction, .zoomOut)
            try assertEqual(afterCooldown.hardware.zoomFactor, 0.5)
        }

        await runner.runAsync("DeepSeekClientTests.impossibleZoomRejectedAndDynamicZoomLabelsFormatted") {
            let img = try makeSyntheticPNGData(width: 400, height: 300)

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
            let (frontClient, frontHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: zoomIn2xJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: frontHost) }

            let frontDecision = try await frontClient.analyzeViewfinder(
                imageData: img,
                telemetry: CameraTelemetry(zoomFactor: 1.0),
                capabilities: frontCamProfile,
                userIntent: nil
            )
            try assertEqual(frontDecision.guidance?.direction, .closer)
            try assertEqual(frontDecision.guidance?.shortLabel, "凑近点")
            try assertNil(frontDecision.guidance?.recommendedZoomFactor)
            try assertNil(frontDecision.hardware.zoomFactor)

            let alreadyMax = try await frontClient.analyzeViewfinder(
                imageData: img,
                telemetry: CameraTelemetry(zoomFactor: 2.0),
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertEqual(alreadyMax.guidance?.direction, .closer)
            try assertNil(alreadyMax.hardware.zoomFactor)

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
            let (proClient, proHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: zoom4xJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: proHost) }

            let proDecision = try await proClient.analyzeViewfinder(
                imageData: img,
                telemetry: CameraTelemetry(zoomFactor: 1.0),
                capabilities: .iPhone18ProMain,
                userIntent: nil
            )
            try assertEqual(proDecision.guidance?.direction, .zoomIn)
            try assertEqual(proDecision.guidance?.recommendedZoomFactor, 4.0)
            try assertEqual(proDecision.hardware.zoomFactor, 4.0)
            try assertEqual(proDecision.guidance?.shortLabel, "切4倍更干净")
            try assertEqual(proDecision.tip, "切4倍更干净")
        }

        await runner.runAsync("DeepSeekClientTests.sceneChangeGuardRound2CleanupDefectFallbacksAndJargon") {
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
            try assertEqual(afterSceneSwitch.guidance?.direction, .right)
            try assertEqual(afterSceneSwitch.guidance?.isAligned, false)

            let sameSceneClean = DirectorDecision(
                sceneType: "portrait",
                compositionScore: 78,
                tip: "往右移",
                guidance: SpatialGuidance(direction: .right, amount: .small, yawDeltaDegrees: 8.0, shortLabel: "往右移", isAligned: false),
                defects: [],
                reasonShort: "稍微右移一点"
            )
            let dampenedClean = memory.stabilize(decision: sameSceneClean, now: t0.addingTimeInterval(2.0), verificationRound: 2)
            try assertNil(dampenedClean.guidance)
            try assertEqual(dampenedClean.tip, "")
            try assertTrue(dampenedClean.defects.isEmpty)

            let sameSceneDefect = DirectorDecision(
                sceneType: "portrait",
                compositionScore: 73,
                tip: "往右移",
                guidance: SpatialGuidance(direction: .right, amount: .small, yawDeltaDegrees: 8.0, shortLabel: "往右移", isAligned: false),
                defects: ["右侧还有窗框"],
                reasonShort: "避开右侧窗框"
            )
            let round2StillFlawed = memory.stabilize(decision: sameSceneDefect, now: t0.addingTimeInterval(2.0), verificationRound: 2)
            try assertEqual(round2StillFlawed.guidance?.direction, .right)
            try assertEqual(round2StillFlawed.guidance?.isAligned, false)
            try assertEqual(round2StillFlawed.defects, ["右侧还有窗框"])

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
            let (tiltClient, tiltHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: tiltedNilGuidanceJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: tiltHost) }

            let tilted = try await tiltClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertEqual(tilted.guidance?.direction, .levelRight)
            try assertEqual(tilted.guidance?.shortLabel, "拿正一点")
            try assertEqual(tilted.guidance?.isAligned, false)
            try assertEqual(tilted.reasonShort, "画面明显歪了")
            try assertLessThanOrEqual(tilted.compositionScore, 79)

            for term in ["水平线", "焦距", "光圈", "快门", "测光", "对焦", "合焦", "EV", "K值", "畸变"] {
                try assertTrue(PromptBuilder.containsBannedJargon("调整\(term)一下"), "Missing banned jargon: \(term)")
            }
        }

        await runner.runAsync("DeepSeekClientTests.shutterCapturedAndResetSessionCancelInFlightRequests") {
            let (client, host, _) = makeMockClient { request, _ in
                try await Task.sleep(nanoseconds: 2_000_000_000)
                return try makeChatCompletionResponse(
                    content: #"{"defects":[],"compositionScore":90,"sceneType":"street","tip":"完美","guidance":{"direction":"holdStill","amount":"none","shortLabel":"完美","isAligned":true},"hardware":{"mode":"autoWithBias"}}"#,
                    url: request.url!
                )
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let coordinator = DirectorRequestCoordinator(client: client)
            let img = try makeSyntheticPNGData(width: 320, height: 240)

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
                try fail("Expected in-flight request to be cancelled by recordShutterCaptured()")
            } catch let error as DeepSeekError {
                try assertEqual(error, .cancelled)
            } catch is CancellationError {
                // Acceptable
            }
            let afterShutter = await coordinator.currentSessionSnapshot()
            try assertTrue(afterShutter.recentTurns.isEmpty)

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
                try fail("Expected in-flight request to be cancelled by resetSession()")
            } catch let error as DeepSeekError {
                try assertEqual(error, .cancelled)
            } catch is CancellationError {
                // Acceptable
            }
            let afterReset = await coordinator.currentSessionSnapshot()
            try assertTrue(afterReset.isEmpty)
        }

        await runner.runAsync("DeepSeekClientTests.antiFakeGreenInvariantAcrossAllVerificationRounds") {
            let callIndex = AILockedBox<Int>(0)
            let responses = [
                #"{"defects":["左侧有窗框遮挡"],"compositionScore":64,"reasonShort":"避开左侧窗框","sceneType":"window_street","tip":"往左移","guidance":{"direction":"left","amount":"small","yawDeltaDegrees":-8.0,"shortLabel":"往左移","isAligned":false},"hardware":{"mode":"autoWithBias"}}"#,
                #"{"defects":["右侧还有窗框"],"compositionScore":68,"reasonShort":"避开右侧窗框","sceneType":"window_street","tip":"往右移","guidance":{"direction":"right","amount":"small","yawDeltaDegrees":8.0,"shortLabel":"往右移","isAligned":false},"hardware":{"mode":"autoWithBias"}}"#,
                #"{"defects":["左侧窗框还在"],"compositionScore":70,"reasonShort":"避开左侧窗框","sceneType":"window_street","tip":"往左移","guidance":{"direction":"left","amount":"small","yawDeltaDegrees":-8.0,"shortLabel":"往左移","isAligned":false},"hardware":{"mode":"autoWithBias"}}"#,
                #"{"defects":["边缘太乱"],"compositionScore":72,"reasonShort":"避开边缘杂物","sceneType":"window_street","tip":"往右移","guidance":{"direction":"right","amount":"small","yawDeltaDegrees":8.0,"shortLabel":"往右移","isAligned":false},"hardware":{"mode":"autoWithBias"}}"#
            ]
            let (client, host, _) = makeMockClient { request, _ in
                let idx = min(callIndex.get(), responses.count - 1)
                callIndex.set(idx + 1)
                return try makeChatCompletionResponse(content: responses[idx], url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let t0 = Date(timeIntervalSince1970: 1_735_900_000)
            let clock = AILockedBox<Date>(t0)
            let coordinator = DirectorRequestCoordinator(client: client, nowProvider: { clock.get() })
            let img = try makeSyntheticPNGData(width: 320, height: 240)

            let d0 = try await coordinator.requestAnalysis(imageData: img, telemetry: .neutral, capabilities: .iPhone18ProMain)
            try assertEqual(d0.guidance?.isAligned, false)

            for round in 1...3 {
                clock.set(t0.addingTimeInterval(Double(round) * 1.5))
                let verified = try await coordinator.verifyAlignment(
                    imageData: img,
                    telemetry: .neutral,
                    capabilities: .iPhone18ProMain,
                    verificationRound: round
                )
                try assertFalse(verified.defects.isEmpty)
                try assertEqual(verified.guidance?.isAligned, false)
                try assertNotEqual(verified.guidance?.direction, .holdStill)
                try assertNotEqual(verified.guidance?.shortLabel, "完美")
                try assertNotEqual(verified.tip, "完美")
            }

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
                try assertNil(res.hardware.zoomFactor)
                try assertEqual(res.guidance?.direction, .back)
                try assertEqual(res.guidance?.isAligned, false)
                try assertNotEqual(res.guidance?.shortLabel, "完美")
            }
        }

        await runner.runAsync("DeepSeekClientTests.preSizedJPEGPassthroughAndDefaultDirectorTimeout") {
            try assertEqual(DeepSeekConfiguration().directorTimeout, 6.5, accuracy: 0.0001)

            let png = try makeSyntheticPNGData(width: 800, height: 400)
            let preEncoded = try ImageEncoder.encode(imageData: png, preset: .viewfinder)
            try assertEqual(preEncoded.width, 512)
            try assertEqual(preEncoded.height, 256)

            let passthrough = try ImageEncoder.encodeOrPassthroughJPEG(imageData: preEncoded.jpegData, preset: .viewfinder)
            try assertEqual(passthrough.jpegData, preEncoded.jpegData)
            try assertEqual(passthrough.width, 512)
            try assertEqual(passthrough.height, 256)
            try assertEqual(passthrough.dataURI, preEncoded.dataURI)

            let capturedImageURI = AILockedBox<String?>(nil)
            let (client, host, _) = makeMockClient { request, body in
                if let decoded = try? JSONDecoder().decode(DeepSeekChatRequest.self, from: body),
                   case .parts(let parts) = decoded.messages.last?.content {
                    for part in parts {
                        if case .imageURL(let imgURL) = part {
                            capturedImageURI.set(imgURL.url)
                        }
                    }
                }
                return try makeChatCompletionResponse(
                    content: #"{"defects":[],"compositionScore":90,"reasonShort":"干净了，正好拍","sceneType":"landscape","tip":"完美","guidance":{"direction":"holdStill","amount":"none","shortLabel":"完美","isAligned":true},"hardware":{"mode":"autoWithBias"}}"#,
                    url: request.url!
                )
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            _ = try await client.analyzeViewfinder(
                imageData: preEncoded.jpegData,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertEqual(capturedImageURI.get(), preEncoded.dataURI)

            let largeJPEG = try ImageEncoder.encode(
                imageData: try makeSyntheticPNGData(width: 1200, height: 600),
                maxEdge: 1200,
                jpegQuality: 0.75
            )
            let resized = try ImageEncoder.encodeOrPassthroughJPEG(imageData: largeJPEG.jpegData, preset: .viewfinder)
            try assertEqual(resized.width, 512)
            try assertEqual(resized.height, 256)
            try assertNotEqual(resized.jpegData, largeJPEG.jpegData)
        }

        await runner.runAsync("DeepSeekClientTests.ambiguousClutteredSceneReturnsCandidatesWithNoGuidance") {
            let img = try makeSyntheticPNGData(width: 400, height: 300)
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
            let (client, host, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: ambiguousJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let coordinator = DirectorRequestCoordinator(client: client)
            let decision = try await coordinator.requestAnalysis(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain
            )

            try assertEqual(decision.subjectStatus, .ambiguous)
            try assertEqual(decision.subjectCandidates.count, 3)
            try assertEqual(decision.subjectCandidates[0].name, "蓝色天桥")
            try assertEqual(decision.subjectCandidates[1].name, "红色巴士")
            try assertEqual(decision.subjectCandidates[2].name, "街角招牌")
            try assertNil(decision.guidance)
            try assertEqual(decision.tip, "")
            try assertLessThanOrEqual(decision.compositionScore, 60)
            try assertNil(decision.hardware.zoomFactor)
            try assertNil(decision.detectedSubjectName)
            try assertNil(decision.detectedSubjectBox)
            try assertEqual(decision.reasonShort, "请点选你想拍的主角")
            try assertFalse(GuidanceStateMachine.shouldAcceptVerificationPass(decision: decision))

            let snap = await coordinator.currentSessionSnapshot()
            try assertTrue(snap.recentTurns.isEmpty)
        }

        await runner.runAsync("DeepSeekClientTests.selectedSubjectForcesClearInjectsPayloadAndPersistsVerification") {
            let capturedBodies = AILockedBox<[Data]>([])
            let callIndex = AILockedBox<Int>(0)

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

            let (client, host, _) = makeMockClient { request, body in
                var bodies = capturedBodies.get()
                bodies.append(body)
                capturedBodies.set(bodies)
                let idx = callIndex.get()
                callIndex.set(idx + 1)
                return try makeChatCompletionResponse(
                    content: idx == 0 ? turn1JSON : turn2JSON,
                    url: request.url!
                )
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let clock = AILockedBox<Date>(Date(timeIntervalSince1970: 1_736_000_000))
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
            try assertEqual(first.subjectStatus, .clear)
            try assertTrue(first.subjectCandidates.isEmpty)
            try assertEqual(first.detectedSubjectName, "选中主角")
            try assertEqual(first.detectedSubjectBox, lassoSelection.normalizedBox)
            try assertEqual(first.hardware.focusPoint, lassoSelection.normalizedPoint)
            try assertEqual(first.guidance?.direction, .left)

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
            try assertEqual(verified.subjectStatus, .clear)
            try assertEqual(verified.detectedSubjectName, "蓝色天桥")
            try assertTrue(GuidanceStateMachine.shouldAcceptVerificationPass(decision: verified))

            let bodies = capturedBodies.get()
            try assertEqual(bodies.count, 2)

            let req1 = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodies[0])
            guard case .parts(let parts1) = req1.messages[1].content,
                  case .text(let text1) = parts1[0] else {
                try fail("Expected multimodal parts in turn 1")
            }
            try assertTrue(text1.contains("selectedSubject"))
            try assertTrue(text1.contains("golden highlight box"))
            try assertTrue(text1.contains("freehandLasso"))

            let req2 = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodies[1])
            guard case .parts(let parts2) = req2.messages[1].content,
                  case .text(let text2) = parts2[0] else {
                try fail("Expected multimodal parts in turn 2")
            }
            try assertTrue(text2.contains("VERIFY-ON-ALIGN"))
            try assertTrue(text2.contains("subject=\"选中主角\""))
            try assertTrue(text2.contains("蓝色天桥"))
            let imageCount2 = parts2.filter {
                if case .imageURL = $0 { return true }
                return false
            }.count
            try assertEqual(imageCount2, 1)
        }

        await runner.runAsync("DeepSeekClientTests.ambiguousEmptyCandidatesFallbackAndJargonSanitization") {
            let img = try makeSyntheticPNGData(width: 400, height: 300)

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
            let (emptyClient, emptyHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: emptyCandJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: emptyHost) }

            let fallback = try await emptyClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertEqual(fallback.subjectStatus, .clear)
            try assertTrue(fallback.subjectCandidates.isEmpty)
            try assertNil(fallback.detectedSubjectName)
            try assertLessThanOrEqual(fallback.compositionScore, 60)
            try assertNil(fallback.guidance)
            try assertEqual(fallback.tip, "")
            try assertNil(fallback.hardware.zoomFactor)
            try assertFalse(GuidanceStateMachine.shouldAcceptVerificationPass(decision: fallback))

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
            let (mixedClient, mixedHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: mixedCandJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: mixedHost) }

            let mixed = try await mixedClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertEqual(mixed.subjectStatus, .ambiguous)
            try assertEqual(mixed.subjectCandidates.count, 2)
            try assertEqual(mixed.subjectCandidates[0].name, "窗台黑猫")
            try assertEqual(mixed.subjectCandidates[0].hint, "")
            try assertEqual(mixed.subjectCandidates[1].name, "桌角咖啡")
            try assertEqual(mixed.subjectCandidates[1].hint, "凑近拍更有氛围")

            for token in ["subjectStatus", "detectedSubjectName", "detectedSubjectBox", "subjectCandidates", "selectedSubject", "ambiguous"] {
                try assertTrue(PromptBuilder.directorSystemPrompt.contains(token), "directorSystemPrompt missing V2.4 token: \(token)")
            }
        }

        await runner.runAsync("DeepSeekClientTests.verifyOnAlignPreservesTrackedSubjectAndBlocksAmbiguousBounce") {
            let capturedBodies = AILockedBox<[Data]>([])
            let callIndex = AILockedBox<Int>(0)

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

            let (client, host, _) = makeMockClient { request, body in
                var bodies = capturedBodies.get()
                bodies.append(body)
                capturedBodies.set(bodies)
                let idx = callIndex.get()
                callIndex.set(idx + 1)
                let content = idx == 0 ? turn0JSON : (idx == 1 ? turn1AmbiguousBounceJSON : turn2CleanJSON)
                return try makeChatCompletionResponse(content: content, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let clock = AILockedBox<Date>(Date(timeIntervalSince1970: 1_736_100_000))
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
            try assertEqual(d0.detectedSubjectName, "红色巴士")

            clock.set(clock.get().addingTimeInterval(2.0))
            let v1 = try await coordinator.verifyAlignment(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                verificationRound: 1,
                selectedSubject: nil
            )
            try assertEqual(v1.subjectStatus, .clear)
            try assertTrue(v1.subjectCandidates.isEmpty)
            try assertEqual(v1.detectedSubjectName, "红色巴士")
            try assertNil(v1.guidance)
            try assertLessThanOrEqual(v1.compositionScore, 60)
            try assertFalse(GuidanceStateMachine.shouldAcceptVerificationPass(decision: v1))

            let bodies = capturedBodies.get()
            let v1Req = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodies[1])
            guard case .parts(let v1Parts) = v1Req.messages[1].content,
                  case .text(let v1Prompt) = v1Parts[0] else {
                try fail("Expected multimodal parts for verification pass")
            }
            try assertTrue(v1Prompt.contains("VERIFY-ON-ALIGN"))
            try assertTrue(v1Prompt.contains("红色巴士"))
            try assertTrue(v1Prompt.contains("NEVER revert to \"ambiguous\""))
            try assertFalse(v1Prompt.contains("return subjectStatus=\"ambiguous\""))

            clock.set(clock.get().addingTimeInterval(2.0))
            let v2 = try await coordinator.verifyAlignment(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                verificationRound: 2,
                selectedSubject: nil
            )
            try assertEqual(v2.subjectStatus, .clear)
            try assertEqual(v2.detectedSubjectName, "红色巴士")
            try assertTrue(GuidanceStateMachine.shouldAcceptVerificationPass(decision: v2))
        }

        await runner.runAsync("DeepSeekClientTests.v30ProtocolACinemaLookHiddenFrameAndOpticalIntent") {
            let img = try makeSyntheticPNGData(width: 480, height: 360)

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
            let (richClient, richHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: richJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: richHost) }

            let proDecision = try await richClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                userIntent: nil
            )
            let look = try assertNotNil(proDecision.cinemaLook)
            try assertEqual(look.lutID, "cinestill_800t")
            try assertEqual(look.halation, 0.34, accuracy: 0.0001)
            try assertEqual(look.moodCaption, "雨夜青橙 · 压光留霓虹")
            let lookRecipe = look.toColorRecipe()
            try assertEqual(lookRecipe.film.lutID, "cinestill_800t")
            try assertEqual(lookRecipe.film.halationAmount, 0.34, accuracy: 0.0001)
            try assertEqual(proDecision.hardware.opticalIntent, .starburst)

            let proHidden = try assertNotNil(proDecision.hiddenFrame)
            try assertEqual(proHidden.recommendedZoom, 4.0, accuracy: 0.0001)
            try assertEqual(proHidden.recommendedAspect, .ratio239x100)
            try assertEqual(proHidden.tag, "4× 电影感")
            try assertEqual(proHidden.reasonShort, "切掉路人更有电影味")

            let baseDecision = try await richClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            let baseHidden = try assertNotNil(baseDecision.hiddenFrame)
            try assertEqual(baseHidden.recommendedZoom, 2.0, accuracy: 0.0001)

            let verifyDecision = try await richClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                userIntent: nil,
                sessionContext: nil,
                isVerificationPass: true,
                selectedSubject: nil
            )
            try assertNil(verifyDecision.hiddenFrame)
            try assertNotNil(verifyDecision.cinemaLook)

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
            let (noisyClient, noisyHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: noisyJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: noisyHost) }

            let noisy = try await noisyClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                userIntent: nil
            )
            let clampedLook = try assertNotNil(noisy.cinemaLook)
            try assertEqual(clampedLook.lutID, "")
            try assertEqual(clampedLook.lutIntensity, 1.0, accuracy: 0.0001)
            try assertEqual(clampedLook.halation, 0.65, accuracy: 0.0001)
            try assertEqual(clampedLook.grain, 0.35, accuracy: 0.0001)
            try assertEqual(clampedLook.exposureDelta, -1.2, accuracy: 0.0001)
            try assertEqual(clampedLook.contrast, 1.30, accuracy: 0.0001)
            try assertFalse(PromptBuilder.containsBannedJargon(clampedLook.moodCaption))
            try assertNil(noisy.hiddenFrame)
            try assertEqual(noisy.hardware.opticalIntent, .bokeh)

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
            let (noopClient, noopHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: noopHiddenJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: noopHost) }

            let frontDecision = try await noopClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: frontCaps,
                userIntent: nil
            )
            try assertEqual(frontDecision.cinemaLook?.lutID, "dna_custom_film_01")
            try assertNil(frontDecision.hiddenFrame)
            try assertEqual(frontDecision.hardware.opticalIntent, .edgeToEdgeSharp)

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
            let (ambigClient, ambigHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: ambiguousWithHiddenJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: ambigHost) }

            let ambigDecision = try await ambigClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone18ProMain,
                userIntent: nil
            )
            try assertEqual(ambigDecision.subjectStatus, .ambiguous)
            try assertNil(ambigDecision.hiddenFrame)

            let directorMarker = try assertNotNil(PromptBuilder.directorSystemPrompt.range(of: "EXAMPLE OUTPUT:"))
            let directorEx = try JSONSanitizer.decode(
                DirectorDecision.self,
                from: String(PromptBuilder.directorSystemPrompt[directorMarker.upperBound...])
            )
            let exLook = try assertNotNil(directorEx.cinemaLook)
            try assertFalse(PromptBuilder.containsBannedJargon(exLook.moodCaption))
            let exHidden = try assertNotNil(directorEx.hiddenFrame)
            try assertFalse(PromptBuilder.containsBannedJargon(exHidden.tag))
            try assertFalse(PromptBuilder.containsBannedJargon(exHidden.reasonShort))
            try assertEqual(directorEx.hardware.opticalIntent, .freezeMotion)

            let contactMarker = try assertNotNil(PromptBuilder.contactSheetSystemPrompt.range(of: "EXAMPLE OUTPUT:"))
            let contactEx = try JSONSanitizer.decode(
                MasterContactSheetResult.self,
                from: String(PromptBuilder.contactSheetSystemPrompt[contactMarker.upperBound...])
            )
            try assertEqual(contactEx.variants.count, 3)
            try assertFalse(PromptBuilder.containsBannedJargon(contactEx.curatorNote))
            for variant in contactEx.variants {
                try assertFalse(PromptBuilder.containsBannedJargon(variant.title))
                try assertFalse(PromptBuilder.containsBannedJargon(variant.subtitle))
                try assertFalse(PromptBuilder.containsBannedJargon(variant.recipe.styleName))
                try assertFalse(PromptBuilder.containsBannedJargon(variant.recipe.explanation))
            }

            let dnaMarker = try assertNotNil(PromptBuilder.filmDNASystemPrompt.range(of: "EXAMPLE OUTPUT:"))
            let dnaEx = try JSONSanitizer.decode(
                FilmDNARecipe.self,
                from: String(PromptBuilder.filmDNASystemPrompt[dnaMarker.upperBound...])
            )
            try assertEqual(dnaEx.swatches.count, 3)
            try assertFalse(PromptBuilder.containsBannedJargon(dnaEx.name))
            try assertFalse(PromptBuilder.containsBannedJargon(dnaEx.usageNote))
            try assertEqual(dnaEx.preferredOpticalIntent, .starburst)
        }

        await runner.runAsync("DeepSeekClientTests.v30ProtocolBContactSheetWirePayloadAndFallbackGuarantee") {
            let capturedBody = AILockedBox<Data?>(nil)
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

            let (client, host, _) = makeMockClient { request, body in
                capturedBody.set(body)
                return try makeChatCompletionResponse(
                    content: contactSheetJSON,
                    reasoningContent: "Composing 3 radically distinct darkroom interpretations.",
                    url: request.url!
                )
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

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

            let bodyData = try assertNotNil(capturedBody.get())
            let jsonObj = try assertNotNil(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            try assertEqual(jsonObj["model"] as? String, "deepseek-flash")
            try assertNil(jsonObj["temperature"])
            try assertEqual(jsonObj["max_tokens"] as? Int, 2800)
            let thinking = try assertNotNil(jsonObj["thinking"] as? [String: Any])
            try assertEqual(thinking["type"] as? String, "enabled")
            try assertEqual(thinking["reasoning_effort"] as? String, "low")
            let responseFormat = try assertNotNil(jsonObj["response_format"] as? [String: Any])
            try assertEqual(responseFormat["type"] as? String, "json_object")

            let decodedReq = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodyData)
            guard case .parts(let parts) = decodedReq.messages[1].content,
                  case .text(let userText) = parts[0],
                  case .imageURL(let imageURL) = parts[1] else {
                try fail("Expected multimodal parts for Contact Sheet")
            }
            try assertEqual(imageURL.detail, .auto)
            let dims = try assertNotNil(imageDimensions(fromJPEGDataURI: imageURL.url))
            try assertEqual(max(dims.0, dims.1), 1024)
            try assertTrue(userText.contains("subject"))
            try assertTrue(userText.contains("sky"))
            try assertTrue(userText.contains("Current base ColorRecipe"))
            try assertTrue(userText.contains("基础调色"))

            try assertEqual(result.variants.count, 3)
            try assertEqual(result.variants[0].recipe.film.lutID, "kodak_portra_400")
            try assertEqual(result.variants[1].recipe.geometry.aspectRatio, .ratio239x100)
            try assertEqual(result.variants[2].recipe.global.exposure, 3.0, accuracy: 0.0001)
            try assertNil(result.variants[2].recipe.film.lutID)
            try assertEqual(result.variants[2].aspectBadge, "4:5")
            try assertFalse(PromptBuilder.containsBannedJargon(result.variants[2].title))
            try assertFalse(PromptBuilder.containsBannedJargon(result.variants[2].subtitle))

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
            let (partialClient, partialHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: partialJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: partialHost) }

            let filled = try await partialClient.generateMasterContactSheet(
                imageData: inputImage,
                telemetry: .neutral,
                masks: [],
                baseRecipe: baseRecipe
            )
            try assertEqual(filled.variants.count, 3)
            try assertEqual(Set(filled.variants.map(\.id)).count, 3)
            try assertEqual(Set(filled.variants.compactMap(\.recipe.film.lutID)).count, 3)
            try assertEqual(filled.variants[1].recipe.geometry.straightenDegrees, -1.8, accuracy: 0.0001)
            try assertFalse(PromptBuilder.containsBannedJargon(filled.curatorNote))
        }

        await runner.runAsync("DeepSeekClientTests.v30ProtocolDFilmDNAWirePayloadNormalizationAndConversion") {
            let capturedBody = AILockedBox<Data?>(nil)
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

            let (client, host, _) = makeMockClient { request, body in
                capturedBody.set(body)
                return try makeChatCompletionResponse(
                    content: rawDNAJSON,
                    reasoningContent: "Deconstructing cyan shadow split-tone and amber tungsten highlights.",
                    url: request.url!
                )
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let inputImage = try makeSyntheticPNGData(width: 2048, height: 1536)
            let dna = try await client.extractFilmDNA(referenceImageData: inputImage)

            let bodyData = try assertNotNil(capturedBody.get())
            let jsonObj = try assertNotNil(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            try assertEqual(jsonObj["model"] as? String, "deepseek-flash")
            try assertNil(jsonObj["temperature"])
            try assertEqual(jsonObj["max_tokens"] as? Int, 1600)
            let thinking = try assertNotNil(jsonObj["thinking"] as? [String: Any])
            try assertEqual(thinking["type"] as? String, "enabled")
            try assertEqual(thinking["reasoning_effort"] as? String, "low")
            let responseFormat = try assertNotNil(jsonObj["response_format"] as? [String: Any])
            try assertEqual(responseFormat["type"] as? String, "json_object")

            let decodedReq = try JSONDecoder().decode(DeepSeekChatRequest.self, from: bodyData)
            guard case .parts(let parts) = decodedReq.messages[1].content,
                  case .imageURL(let imageURL) = parts[1] else {
                try fail("Expected multimodal parts for Film DNA extraction")
            }
            try assertEqual(imageURL.detail, .auto)
            let dims = try assertNotNil(imageDimensions(fromJPEGDataURI: imageURL.url))
            try assertEqual(max(dims.0, dims.1), 1024)

            try assertTrue(dna.lutID.hasPrefix("dna_") && dna.lutID.count > 4)
            try assertEqual(dna.swatches.count, 3)
            try assertFalse(PromptBuilder.containsBannedJargon(dna.name))
            try assertLessThanOrEqual(dna.name.count, 12)
            try assertFalse(PromptBuilder.containsBannedJargon(dna.usageNote))
            try assertLessThanOrEqual(dna.usageNote.count, 20)
            try assertEqual(dna.redBand.hueShiftDegrees, 35.0, accuracy: 0.0001)
            try assertEqual(dna.redBand.saturationDelta, 0.65, accuracy: 0.0001)
            try assertEqual(dna.redBand.luminanceDelta, -0.35, accuracy: 0.0001)
            try assertEqual(dna.skinProtection, 1.0, accuracy: 0.0001)
            try assertEqual(dna.contrast, 1.45, accuracy: 0.0001)
            try assertEqual(dna.toeLift, 0.10, accuracy: 0.0001)
            try assertEqual(dna.shoulderRoll, 0.35, accuracy: 0.0001)
            try assertEqual(dna.shadowTintSat, 0.45, accuracy: 0.0001)
            try assertEqual(dna.halation, 0.60, accuracy: 0.0001)
            try assertEqual(dna.grain, 0.35, accuracy: 0.0001)
            try assertEqual(dna.vignette, 0.40, accuracy: 0.0001)
            try assertEqual(dna.preferredEVBias, -1.2, accuracy: 0.0001)
            try assertEqual(dna.preferredOpticalIntent, .starburst)
            try assertEqual(dna.monochromeWeights.r + dna.monochromeWeights.g + dna.monochromeWeights.b, 1.0, accuracy: 0.0001)

            let recipe = dna.toColorRecipe()
            try assertEqual(recipe.film.lutID, dna.lutID)
            let registeredID = FilmLUTEngine.compileAndRegisterFilmDNA(dna)
            try assertEqual(registeredID, dna.lutID)
            try assertTrue(FilmLUTEngine.isLUTRegistered(id: dna.lutID))

            let collidingJSON = rawDNAJSON.replacingOccurrences(of: "bad_prefix_800t", with: "dna_neon_800t")
            let (collidingClient, collidingHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: collidingJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: collidingHost) }

            let stockA = try await collidingClient.extractFilmDNA(referenceImageData: inputImage)
            let stockB = try await collidingClient.extractFilmDNA(referenceImageData: inputImage)
            try assertNotEqual(stockA.id, stockB.id)
            try assertNotEqual(stockA.lutID, stockB.lutID)
            try assertNotEqual(stockA.lutID, "dna_neon_800t")
            try assertNotEqual(stockB.lutID, "dna_neon_800t")
            try assertTrue(stockA.lutID.hasPrefix("dna_") && stockB.lutID.hasPrefix("dna_"))
        }

        await runner.runAsync("DeepSeekClientTests.v301SpatialDirectionPhysicsGuardFlipsAndBlocksEdgeSuicides") {
            let img = try makeSyntheticPNGData(width: 400, height: 300)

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
            let (rightClient, rightHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: rightEdgeSuicideJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: rightHost) }

            let rightFixed = try await rightClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            let rg = try assertNotNil(rightFixed.guidance)
            try assertEqual(rg.direction, .right)
            try assertTrue(rg.yawDeltaDegrees > 0.0)
            try assertEqual(rg.shortLabel, "往右移")
            try assertEqual(rightFixed.tip, "往右移")
            try assertFalse(rg.isAligned)
            try assertEqual(rightFixed.reasonShort, "右侧快切到了，往回带一点")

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
            let (thirdsClient, thirdsHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: healthyThirdsJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: thirdsHost) }

            let thirdsPreserved = try await thirdsClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            let tgPreserved = try assertNotNil(thirdsPreserved.guidance)
            try assertEqual(tgPreserved.direction, .left)
            try assertEqual(tgPreserved.shortLabel, "往左移")
            try assertEqual(thirdsPreserved.reasonShort, "留出左侧空间更舒展")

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
            let (leftClient, leftHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: leftEdgeJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: leftHost) }

            let leftFixed = try await leftClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            let lg = try assertNotNil(leftFixed.guidance)
            try assertEqual(lg.direction, .left)
            try assertTrue(lg.yawDeltaDegrees < 0.0)
            try assertEqual(lg.shortLabel, "往左移")
            try assertEqual(leftFixed.reasonShort, "左侧快切到了，往回带一点")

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
            let (topClient, topHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: topEdgeJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: topHost) }

            let topFixed = try await topClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            let tg = try assertNotNil(topFixed.guidance)
            try assertEqual(tg.direction, .tiltUp)
            try assertTrue(tg.pitchDeltaDegrees > 0.0)
            try assertEqual(tg.shortLabel, "抬高镜头")
            try assertEqual(topFixed.reasonShort, "顶部快切到了，往上带一点")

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
            let (bottomClient, bottomHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: bottomEdgeJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: bottomHost) }

            let bottomFixed = try await bottomClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            let bg = try assertNotNil(bottomFixed.guidance)
            try assertEqual(bg.direction, .tiltDown)
            try assertTrue(bg.pitchDeltaDegrees < 0.0)
            try assertEqual(bg.shortLabel, "压低镜头")
            try assertEqual(bottomFixed.reasonShort, "底部快切到了，往下带一点")

            let downOnTopJSON = topEdgeJSON.replacingOccurrences(of: "\"tiltDown\"", with: "\"down\"")
            let (downTopClient, downTopHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: downOnTopJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: downTopHost) }
            let downTopFixed = try await downTopClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertEqual(downTopFixed.guidance?.direction, .tiltUp)
            try assertTrue((downTopFixed.guidance?.pitchDeltaDegrees ?? 0) > 0.0)

            let upOnBottomJSON = bottomEdgeJSON.replacingOccurrences(of: "\"tiltUp\"", with: "\"up\"")
            let (upBottomClient, upBottomHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: upOnBottomJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: upBottomHost) }
            let upBottomFixed = try await upBottomClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertEqual(upBottomFixed.guidance?.direction, .tiltDown)
            try assertTrue((upBottomFixed.guidance?.pitchDeltaDegrees ?? 0) < 0.0)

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
            try assertEqual(rescueStabilized.guidance?.direction, .right)
        }

        await runner.runAsync("DeepSeekClientTests.v301OffCenterZoomCropSafetyGuardSuppressesUnsafeZoomAndAllowsCenteredZoom") {
            let img = try makeSyntheticPNGData(width: 400, height: 300)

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
            let (offCenterClient, offCenterHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: offCenterZoomJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: offCenterHost) }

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
            try assertNil(guarded.hardware.zoomFactor)
            let gg = try assertNotNil(guarded.guidance)
            try assertTrue(gg.direction == .right || gg.direction == .tiltUp)
            try assertNil(gg.recommendedZoomFactor)
            try assertFalse(gg.isAligned)
            try assertEqual(guarded.reasonShort, "先把白色空调带进画面里")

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
            let (centeredClient, centeredHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: centeredZoomJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: centeredHost) }

            let preserved = try await centeredClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertEqual(preserved.hardware.zoomFactor, 2.0)
            try assertEqual(preserved.guidance?.direction, .zoomIn)
            try assertEqual(preserved.guidance?.recommendedZoomFactor, 2.0)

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
            let (nilZoomClient, nilZoomHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: nilZoomBypassJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: nilZoomHost) }

            let nilZoomGuarded = try await nilZoomClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertNil(nilZoomGuarded.hardware.zoomFactor)
            try assertEqual(nilZoomGuarded.guidance?.direction, .right)
            try assertNil(nilZoomGuarded.guidance?.recommendedZoomFactor)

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
            let (snapClient, snapHost, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: snapBypassJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: snapHost) }

            let snapGuarded = try await snapClient.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertNil(snapGuarded.hardware.zoomFactor)
            try assertEqual(snapGuarded.guidance?.direction, .left)
            try assertNil(snapGuarded.guidance?.recommendedZoomFactor)
        }

        await runner.runAsync("DeepSeekClientTests.v301CandidateHintJargonSanitizationAndCameraSignPromptRules") {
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
            let (client, host, _) = makeMockClient { request, _ in
                return try makeChatCompletionResponse(content: jargonCandJSON, url: request.url!)
            }
            defer { AIMockURLProtocol.unregisterHandler(for: host) }

            let result = try await client.analyzeViewfinder(
                imageData: img,
                telemetry: .neutral,
                capabilities: .iPhone16Main,
                userIntent: nil
            )
            try assertEqual(result.subjectCandidates.count, 3)
            try assertEqual(result.subjectCandidates[0].name, "白椅")
            try assertFalse(result.subjectCandidates[0].hint.contains("构图"))
            try assertEqual(result.subjectCandidates[0].hint, "")
            try assertEqual(result.subjectCandidates[1].name, "木桌")
            try assertFalse(result.subjectCandidates[1].hint.contains("重心"))
            try assertEqual(result.subjectCandidates[1].hint, "")
            try assertEqual(result.subjectCandidates[2].name, "白色空调")
            try assertEqual(result.subjectCandidates[2].hint, "凑近拍更干净")

            try assertTrue(PromptBuilder.directorSystemPrompt.contains("镜头移动方向正负铁律"))
            try assertTrue(PromptBuilder.directorSystemPrompt.contains("INTERNAL COMPOSITION GRAMMAR"))
            try assertTrue(PromptBuilder.directorSystemPrompt.contains("x ≈ 0.33"))
            try assertTrue(PromptBuilder.directorSystemPrompt.contains("x ≈ 0.67"))
            try assertTrue(PromptBuilder.containsBannedJargon("居中构图更利落"))
            try assertTrue(PromptBuilder.containsBannedJargon("重心抬高更稳重"))
            try assertTrue(PromptBuilder.containsBannedJargon("三分线更稳"))
        }
    }

    // MARK: - Helpers

    private static func makeMockClient(
        apiKey: String? = "sk-test-lumina-key",
        pathPrefix: String = "",
        handler: @escaping AIMockURLProtocol.Handler
    ) -> (DeepSeekClient, String, URL) {
        let host = "mock-\(UUID().uuidString.lowercased()).deepseek.test"
        AIMockURLProtocol.registerHandler(for: host, handler: handler)

        let baseURL = URL(string: "https://\(host)\(pathPrefix)")!
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [AIMockURLProtocol.self]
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
        return (client, host, baseURL)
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
            usage: .init(promptTokens: 320, completionTokens: 140, totalTokens: 460)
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

    private static func makeSyntheticPNGData(width: Int, height: Int) throws -> Data {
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

    private static func imageDimensions(fromJPEGDataURI uri: String) -> (Int, Int)? {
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
}
