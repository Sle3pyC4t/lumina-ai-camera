import LuminaCore
import SwiftUI

/// Clean, idiot-proof voice overlay bound to `SpeechCommandRecognizer`.
/// Adapts cleanly between Viewfinder hold-to-talk (`isPushToTalk: true`) and Darkroom tap-to-toggle (`isPushToTalk: false`).
@MainActor
public struct VoiceCommandBar: View {
    @ObservedObject public var recognizer: SpeechCommandRecognizer
    public let placeholder: String
    public let isPushToTalk: Bool
    public let onCancel: () -> Void
    public let onSubmit: (String) -> Void

    public init(
        recognizer: SpeechCommandRecognizer,
        placeholder: String = "说说想怎么拍，比如：拉近一点、暖一点",
        isPushToTalk: Bool = true,
        onCancel: @escaping () -> Void,
        onSubmit: @escaping (String) -> Void
    ) {
        self.recognizer = recognizer
        self.placeholder = placeholder
        self.isPushToTalk = isPushToTalk
        self.onCancel = onCancel
        self.onSubmit = onSubmit
    }

    public var body: some View {
        VStack(spacing: 10) {
            // Header row: status + language badge/toggle
            HStack(spacing: 8) {
                Circle()
                    .fill(recognizer.isListening ? Color.red : Color("AccentColor"))
                    .frame(width: 8, height: 8)
                    .scaleEffect(recognizer.isListening ? (1.0 + CGFloat(recognizer.audioLevel) * 0.45) : 1.0)
                    .animation(.easeOut(duration: 0.12), value: recognizer.audioLevel)

                Text(statusPromptText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Spacer()

                if isPushToTalk {
                    // During hold-to-talk the user's thumb is busy holding the button — show calm indicator only.
                    Text(recognizer.selectedLocale.displayName)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.68))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.08), in: Capsule())
                } else {
                    Button {
                        let next: SpeechLocaleOption = recognizer.selectedLocale == .chineseSimplified
                            ? .englishUS
                            : .chineseSimplified
                        recognizer.setLocale(next)
                    } label: {
                        Text(recognizer.selectedLocale.displayName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.88))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.14), in: Capsule())
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("切换语音识别语言")
                }
            }

            // Audio level equalizer bars
            VoiceLevelWaveform(
                level: CGFloat(recognizer.audioLevel),
                isActive: recognizer.isListening
            )
            .frame(height: 22)

            // Live partial transcript
            Text(displayTranscript)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(recognizer.transcript.isEmpty ? .white.opacity(0.58) : .white)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 2)

            if let error = recognizer.errorMessage, !error.isEmpty {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
            }

            // Action row (44pt HIG targets; shown when user can tap buttons cleanly)
            if !isPushToTalk || !recognizer.isListening {
                HStack(spacing: 12) {
                    Button {
                        recognizer.cancelListening()
                        onCancel()
                    } label: {
                        Label("取消", systemImage: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color.white.opacity(0.12), in: Capsule())
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if !recognizer.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            Task {
                                let finalText = await recognizer.stopListening()
                                if !finalText.isEmpty {
                                    onSubmit(finalText)
                                }
                            }
                        } label: {
                            Label("立即执行", systemImage: "paperplane.fill")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(Color("AccentColor"), in: Capsule())
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(
                    recognizer.isListening ? Color("AccentColor").opacity(0.75) : Color.white.opacity(0.18),
                    lineWidth: 1.0
                )
        )
        .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
    }

    private var statusPromptText: String {
        if !recognizer.isListening {
            return "语音指挥"
        }
        return isPushToTalk ? "正在听你说，松手就执行…" : "正在听你说，说完点「立即执行」"
    }

    private var displayTranscript: String {
        let trimmed = recognizer.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? placeholder : "“\(trimmed)”"
    }
}

// MARK: - Equalizer Waveform

private struct VoiceLevelWaveform: View {
    let level: CGFloat
    let isActive: Bool

    private let weights: [CGFloat] = [0.35, 0.55, 0.78, 0.95, 1.0, 0.85, 0.98, 0.72, 0.50, 0.35]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(weights.enumerated()), id: \.offset) { _, weight in
                let heightRatio = isActive ? max(0.18, min(1.0, level * weight * 1.15 + 0.14)) : 0.18
                Capsule()
                    .fill(isActive ? Color("AccentColor") : Color.white.opacity(0.3))
                    .frame(width: 3.5, height: max(4, 22 * heightRatio))
                    .animation(.easeOut(duration: 0.10), value: level)
            }
        }
    }
}

// MARK: - Ergonomic Tap-or-Hold "帮我拍" AI Guidance & Voice Button

/// Single tap triggers 1-shot AI visual guidance + silent Autopilot tuning (`sparkles` icon + `"帮我拍"`).
/// Press-and-hold (0.24s) activates live push-to-talk voice command and submits on release.
///
/// Uses `@GestureState` so system interruptions (iOS Mic permission dialog, Control Center, Home swipe,
/// or screen rotation) can NEVER freeze the button or leave the microphone open.
@MainActor
public struct VoiceDirectorButton: View {
    public let isAnalyzing: Bool
    public let isListening: Bool
    public let audioLevel: Float
    public let onSingleTapDirector: () -> Void
    public let onHoldStartListening: () -> Void
    public let onHoldEndListening: () -> Void
    public let onHoldCancelListening: (() -> Void)?

    @GestureState private var isFingerDown: Bool = false
    @State private var didEnterHoldMode: Bool = false
    @State private var handledNormalEnd: Bool = false
    @State private var holdActivationTask: Task<Void, Never>?

    public init(
        isAnalyzing: Bool,
        isListening: Bool,
        audioLevel: Float,
        onSingleTapDirector: @escaping () -> Void,
        onHoldStartListening: @escaping () -> Void,
        onHoldEndListening: @escaping () -> Void,
        onHoldCancelListening: (() -> Void)? = nil
    ) {
        self.isAnalyzing = isAnalyzing
        self.isListening = isListening
        self.audioLevel = audioLevel
        self.onSingleTapDirector = onSingleTapDirector
        self.onHoldStartListening = onHoldStartListening
        self.onHoldEndListening = onHoldEndListening
        self.onHoldCancelListening = onHoldCancelListening
    }

    public var body: some View {
        ZStack {
            if isListening {
                Circle()
                    .stroke(Color("AccentColor").opacity(0.6), lineWidth: 2.5)
                    .frame(width: 60 + CGFloat(audioLevel) * 14, height: 60 + CGFloat(audioLevel) * 14)
                    .animation(.easeOut(duration: 0.1), value: audioLevel)
            }

            Circle()
                .fill(isListening ? Color("AccentColor") : Color.white.opacity(0.14))
                .frame(width: 56, height: 56)
                .overlay(
                    Circle()
                        .strokeBorder(
                            isListening ? Color.white : Color("AccentColor").opacity(0.75),
                            lineWidth: 1.5
                        )
                )

            if isAnalyzing && !isListening {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(Color("AccentColor"))
            } else {
                VStack(spacing: 1) {
                    Image(systemName: isListening ? "waveform" : "sparkles")
                        .font(.system(size: 16, weight: .semibold))
                    Text(isListening ? "听你说" : "帮我拍")
                        .font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(isListening ? .black : .white)
            }
        }
        .frame(width: 64, height: 64)
        .scaleEffect(isFingerDown ? 0.93 : 1.0)
        .animation(.spring(response: 0.2, dampingFraction: 0.72), value: isFingerDown)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($isFingerDown) { _, state, _ in
                    state = true
                }
                .onEnded { value in
                    handledNormalEnd = true
                    holdActivationTask?.cancel()
                    holdActivationTask = nil
                    let wasHolding = didEnterHoldMode
                    didEnterHoldMode = false

                    if wasHolding {
                        onHoldEndListening()
                    } else {
                        // Ignore accidental release dragged far outside the button bounds
                        let dx = value.location.x - 32.0
                        let dy = value.location.y - 32.0
                        if hypot(dx, dy) <= 48.0 {
                            onSingleTapDirector()
                        }
                    }
                }
        )
        .onChange(of: isFingerDown) { _, isDown in
            if isDown {
                handledNormalEnd = false
                didEnterHoldMode = false
                holdActivationTask?.cancel()
                holdActivationTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 240_000_000)
                    guard !Task.isCancelled, isFingerDown else { return }
                    didEnterHoldMode = true
                    onHoldStartListening()
                }
            } else if !handledNormalEnd {
                // System cancelled the gesture (e.g., iOS Mic permission prompt, rotation, Control Center).
                holdActivationTask?.cancel()
                holdActivationTask = nil
                let wasHolding = didEnterHoldMode
                didEnterHoldMode = false
                if wasHolding {
                    if let onHoldCancelListening {
                        onHoldCancelListening()
                    } else {
                        onHoldEndListening()
                    }
                }
            }
        }
        .onDisappear {
            holdActivationTask?.cancel()
            holdActivationTask = nil
            if didEnterHoldMode {
                didEnterHoldMode = false
                if let onHoldCancelListening {
                    onHoldCancelListening()
                } else {
                    onHoldEndListening()
                }
            }
        }
        .accessibilityLabel("帮我拍：轻点获取构图引导，按住说出语音指令")
    }
}
