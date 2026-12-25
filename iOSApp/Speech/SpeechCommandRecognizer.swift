@preconcurrency import AVFoundation
import Combine
import Foundation
@preconcurrency import Speech

// MARK: - Supporting Types

/// Combined microphone & speech recognition permission state.
public enum SpeechAuthorizationStatus: String, Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
    case restricted
}

/// Supported push-to-talk speech command locales (Chinese & English).
public enum SpeechLocaleOption: String, CaseIterable, Identifiable, Equatable, Sendable {
    case chineseSimplified = "zh-CN"
    case englishUS = "en-US"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .chineseSimplified: return "中文"
        case .englishUS: return "English"
        }
    }

    public var locale: Locale {
        Locale(identifier: rawValue)
    }

    public static var systemDefault: SpeechLocaleOption {
        let preferred = Locale.preferredLanguages.first?.lowercased() ?? "zh"
        return preferred.hasPrefix("en") ? .englishUS : .chineseSimplified
    }
}

/// Errors emitted by `SpeechCommandRecognizer`.
public enum SpeechRecognizerError: Error, LocalizedError, Sendable {
    case unauthorized
    case recognizerUnavailable(String)
    case invalidAudioInputFormat
    case audioEngineStartFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized:
            return "未获得麦克风或语音识别权限，请在“设置”中开启。"
        case .recognizerUnavailable(let localeID):
            return "当前语言 (\(localeID)) 的语音识别服务暂不可用。"
        case .invalidAudioInputFormat:
            return "无法初始化麦克风音频采集格式。"
        case .audioEngineStartFailed(let reason):
            return "语音采集引擎启动失败：\(reason)"
        }
    }
}

// MARK: - SpeechCommandRecognizer

/// Production push-to-talk on-device speech recognizer built on `SFSpeechRecognizer` + `AVAudioEngine`.
///
/// Key production guarantees:
/// - Enables `requiresOnDeviceRecognition = true` automatically whenever the locale supports on-device
///   Apple Neural Engine speech models (sub-100ms latency, works offline, zero cloud audio leakage).
/// - Uses `.playAndRecord` + `.mixWithOthers` audio session coordination (paired with
///   `AVCaptureSession.automaticallyConfiguresApplicationAudioSession = false` in `CameraEngine`)
///   so pressing the voice button NEVER interrupts the 60fps camera video preview!
/// - Supports seamless Chinese (`zh-CN`) and English (`en-US`) switching with photography domain
///   contextual hints.
@MainActor
public final class SpeechCommandRecognizer: ObservableObject {

    // MARK: - Published State

    @Published public private(set) var isListening: Bool = false
    @Published public private(set) var transcript: String = ""
    @Published public private(set) var audioLevel: Float = 0.0
    @Published public private(set) var isUsingOnDeviceRecognition: Bool = false
    @Published public private(set) var selectedLocale: SpeechLocaleOption
    @Published public private(set) var authorizationStatus: SpeechAuthorizationStatus = .notDetermined
    @Published public private(set) var errorMessage: String?

    // MARK: - Private Audio & Speech Engines

    private var speechRecognizer: SFSpeechRecognizer?
    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var isTapInstalled = false
    private var activeSessionToken = UUID()

    /// Photography domain hints boosting on-device recognition accuracy for camera/darkroom commands.
    private static let photographyContextualStrings: [String] = [
        "光圈", "快门", "色温", "曝光", "高光", "暗部", "阴影", "胶片", "富士", "柯达",
        "暖金", "青橙", "复古", "日落", "逆光", "人像", "虚化", "景深", "拉近", "拉远",
        "构图", "裁剪", "拉直", "黑白", "颗粒", "光晕", "ProRAW", "Classic Chrome",
        "aperture", "shutter", "exposure", "highlights", "shadows", "golden hour",
        "bokeh", "film grain", "halation", "cinematic", "warmer", "cooler", "zoom in"
    ]

    // MARK: - Initialization

    public init(locale: SpeechLocaleOption = .systemDefault) {
        self.selectedLocale = locale
        self.speechRecognizer = SFSpeechRecognizer(locale: locale.locale)
        self.isUsingOnDeviceRecognition = speechRecognizer?.supportsOnDeviceRecognition ?? false
        refreshAuthorizationStatus()
    }

    // MARK: - Locale & Permissions

    /// Switches push-to-talk recognition language between Chinese (`zh-CN`) and English (`en-US`).
    public func setLocale(_ option: SpeechLocaleOption) {
        guard option != selectedLocale else { return }
        if isListening {
            cancelListening()
        }
        selectedLocale = option
        speechRecognizer = SFSpeechRecognizer(locale: option.locale)
        isUsingOnDeviceRecognition = speechRecognizer?.supportsOnDeviceRecognition ?? false
    }

    /// Refreshes combined speech & microphone permission status without prompting the user.
    public func refreshAuthorizationStatus() {
        let speechStatus = SFSpeechRecognizer.authorizationStatus()
        let micStatus = AVAudioApplication.shared.recordPermission

        if speechStatus == .authorized && micStatus == .granted {
            authorizationStatus = .authorized
        } else if speechStatus == .restricted {
            authorizationStatus = .restricted
        } else if speechStatus == .denied || micStatus == .denied {
            authorizationStatus = .denied
        } else {
            authorizationStatus = .notDetermined
        }
    }

    /// Requests both Speech Recognition and Microphone permissions cleanly on demand.
    public func requestPermissions() async -> Bool {
        let speechGranted: Bool = await withCheckedContinuation { continuation in
            let current = SFSpeechRecognizer.authorizationStatus()
            if current == .authorized {
                continuation.resume(returning: true)
                return
            }
            if current == .denied || current == .restricted {
                continuation.resume(returning: false)
                return
            }
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }

        let micGranted: Bool
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            micGranted = true
        case .denied:
            micGranted = false
        case .undetermined:
            micGranted = await AVAudioApplication.requestRecordPermission()
        @unknown default:
            micGranted = false
        }

        refreshAuthorizationStatus()
        let granted = speechGranted && micGranted
        if !granted {
            errorMessage = SpeechRecognizerError.unauthorized.localizedDescription
        }
        return granted
    }

    // MARK: - Push-to-Talk Lifecycle

    /// Begins live microphone capture and real-time partial transcription without interrupting camera video.
    public func startListening() async throws {
        errorMessage = nil

        if authorizationStatus != .authorized {
            let granted = await requestPermissions()
            guard granted else {
                throw SpeechRecognizerError.unauthorized
            }
        }

        // Clean up any stale prior recognition session.
        teardownAudioAndTask(deactivateSession: false)

        let recognizer = speechRecognizer ?? SFSpeechRecognizer(locale: selectedLocale.locale)
        speechRecognizer = recognizer
        guard let recognizer = recognizer, recognizer.isAvailable else {
            let err = SpeechRecognizerError.recognizerUnavailable(selectedLocale.rawValue)
            errorMessage = err.localizedDescription
            throw err
        }

        // Configure audio session cooperatively so AVCaptureSession video streaming stays uninterrupted.
        let audioSession = AVAudioSession.sharedInstance()
        do {
            try audioSession.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers]
            )
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            let wrapped = SpeechRecognizerError.audioEngineStartFailed(error.localizedDescription)
            errorMessage = wrapped.localizedDescription
            throw wrapped
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.contextualStrings = Self.photographyContextualStrings
        if #available(iOS 16.0, *) {
            request.addsPunctuation = true
        }
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
            isUsingOnDeviceRecognition = true
        } else {
            isUsingOnDeviceRecognition = false
        }

        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
            let err = SpeechRecognizerError.invalidAudioInputFormat
            errorMessage = err.localizedDescription
            throw err
        }

        let sessionToken = UUID()
        activeSessionToken = sessionToken
        recognitionRequest = request
        transcript = ""
        audioLevel = 0.0

        // Install non-isolated audio tap forwarding PCM buffers directly to SFSpeechRecognizer
        // and computing normalized RMS microphone level for VoiceCommandBar visualization.
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak self] buffer, _ in
            request.append(buffer)
            let rms = Self.computeNormalizedAudioLevel(from: buffer)
            Task { @MainActor [weak self] in
                guard let self = self, self.activeSessionToken == sessionToken, self.isListening else { return }
                self.audioLevel = rms
            }
        }
        isTapInstalled = true

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            teardownAudioAndTask(deactivateSession: true)
            let wrapped = SpeechRecognizerError.audioEngineStartFailed(error.localizedDescription)
            errorMessage = wrapped.localizedDescription
            throw wrapped
        }

        isListening = true

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self = self, self.activeSessionToken == sessionToken else { return }

                if let result = result {
                    self.transcript = result.bestTranscription.formattedString
                    if result.isFinal {
                        self.finishSessionCleanup()
                    }
                }

                if let error = error {
                    // Ignore expected cancellation errors when user stops push-to-talk cleanly.
                    let nsError = error as NSError
                    let isCancellation = nsError.domain == "kAFAssistantErrorDomain" && (nsError.code == 216 || nsError.code == 209)
                    if !isCancellation && self.transcript.isEmpty {
                        self.errorMessage = error.localizedDescription
                    }
                    self.finishSessionCleanup()
                }
            }
        }
    }

    /// Stops microphone capture, allows the on-device model a brief final flush, and returns
    /// the trimmed final transcript ready for DeepSeek Director / Darkroom submission.
    public func stopListening() async -> String {
        guard isListening else {
            return transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        stopAudioInputOnly()
        recognitionRequest?.endAudio()

        // Allow on-device recognizer up to 180ms to finalize trailing syllables after button release.
        let tokenAtStop = activeSessionToken
        try? await Task.sleep(nanoseconds: 180_000_000)

        if activeSessionToken == tokenAtStop {
            finishSessionCleanup()
        }

        return transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Immediately cancels listening and discards active recognition state.
    public func cancelListening() {
        activeSessionToken = UUID()
        teardownAudioAndTask(deactivateSession: true)
        isListening = false
        audioLevel = 0.0
        transcript = ""
    }

    // MARK: - Private Audio Teardown & RMS Helper

    private func stopAudioInputOnly() {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        if isTapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            isTapInstalled = false
        }
        audioLevel = 0.0
    }

    private func finishSessionCleanup() {
        teardownAudioAndTask(deactivateSession: true)
        isListening = false
        audioLevel = 0.0
    }

    private func teardownAudioAndTask(deactivateSession: Bool) {
        stopAudioInputOnly()
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil

        if deactivateSession {
            try? AVAudioSession.sharedInstance().setActive(
                false,
                options: .notifyOthersOnDeactivation
            )
        }
    }

    /// Computes normalized `[0, 1]` perceptual microphone amplitude from a PCM audio buffer.
    private nonisolated static func computeNormalizedAudioLevel(from buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData?[0] else { return 0.0 }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0.0 }

        var sumSquares: Float = 0.0
        var idx = 0
        while idx < frameLength {
            let sample = channelData[idx]
            sumSquares += sample * sample
            idx += 1
        }
        let rms = sqrt(sumSquares / Float(frameLength))
        // Convert linear RMS to perceptual dBFS scale mapped into [0, 1].
        let decibels = 20.0 * log10(max(rms, 1e-5))
        let normalized = (decibels + 50.0) / 45.0
        return min(max(normalized, 0.0), 1.0)
    }
}
