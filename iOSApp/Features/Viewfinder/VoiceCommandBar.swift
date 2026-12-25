import LuminaCore
import SwiftUI

/// Hold-to-talk live voice command overlay bound to `SpeechCommandRecognizer`.
/// Displays real-time audio waveform metering, on-device Neural Engine recognition status,
/// Chinese/English locale toggle, live partial transcript, and instant DeepSeek submission.
@MainActor
public struct VoiceCommandBar: View {
    @ObservedObject public var recognizer: SpeechCommandRecognizer
    public let placeholder: String
    public let onCancel: () -> Void
    public let onSubmit: (String) -> Void

    public init(
        recognizer: SpeechCommandRecognizer,
        placeholder: String = "说出拍摄需求，如“把晚霞拍金黄点，拉近到2倍”",
        onCancel: @escaping () -> Void,
        onSubmit: @escaping (String) -> Void
    ) {
        self.recognizer = recognizer
        self.placeholder = placeholder
        self.onCancel = onCancel
        self.onSubmit = onSubmit
    }

    public var body: some View {
        VStack(spacing: 10) {
            // Header row: status, on-device indicator, locale switcher
            HStack(spacing: 8) {
                Circle()
                    .fill(recognizer.isListening ? Color.red : Color("AccentColor"))
                    .frame(width: 8, height: 8)
                    .scaleEffect(recognizer.isListening ? (1.0 + CGFloat(recognizer.audioLevel) * 0.45) : 1.0)
                    .animation(.easeOut(duration: 0.12), value: recognizer.audioLevel)

                Text(recognizer.isListening ? "正在聆听，松手立即执行…" : "语音指令")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)

                if recognizer.isUsingOnDeviceRecognition {
                    Label("端侧离线", systemImage: "cpu")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(red: 0.30, green: 0.88, blue: 0.56))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.08), in: Capsule())
                }

                Spacer()

                Button {
                    let next: SpeechLocaleOption = recognizer.selectedLocale == .chineseSimplified
                        ? .englishUS
                        : .chineseSimplified
                    recognizer.setLocale(next)
                } label: {
                    Text(recognizer.selectedLocale.displayName)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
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
                .foregroundStyle(recognizer.transcript.isEmpty ? .white.opacity(0.55) : .white)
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

            // Action row (cancel / manual send when user taps to keep open)
            HStack(spacing: 12) {
                Button {
                    recognizer.cancelListening()
                    onCancel()
                } label: {
                    Label("取消", systemImage: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.8))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.white.opacity(0.12), in: Capsule())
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
                        Label("立即发送 AI", systemImage: "paperplane.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Color("AccentColor"), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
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

// MARK: - Ergonomic Tap-or-Hold AI Voice & Director Button

/// Single-tap invokes automatic AI Director analysis; press-and-hold engages live push-to-talk
/// speech recognition and submits the spoken intent on finger release.
@MainActor
public struct VoiceDirectorButton: View {
    public let isAnalyzing: Bool
    public let isListening: Bool
    public let audioLevel: Float
    public let onSingleTapDirector: () -> Void
    public let onHoldStartListening: () -> Void
    public let onHoldEndListening: () -> Void

    @State private var isPressing = false
    @State private var didEnterHoldMode = false
    @State private var holdActivationTask: Task<Void, Never>?

    public init(
        isAnalyzing: Bool,
        isListening: Bool,
        audioLevel: Float,
        onSingleTapDirector: @escaping () -> Void,
        onHoldStartListening: @escaping () -> Void,
        onHoldEndListening: @escaping () -> Void
    ) {
        self.isAnalyzing = isAnalyzing
        self.isListening = isListening
        self.audioLevel = audioLevel
        self.onSingleTapDirector = onSingleTapDirector
        self.onHoldStartListening = onHoldStartListening
        self.onHoldEndListening = onHoldEndListening
    }

    public var body: some View {
        ZStack {
            if isListening {
                Circle()
                    .stroke(Color("AccentColor").opacity(0.55), lineWidth: 2)
                    .frame(width: 60 + CGFloat(audioLevel) * 14, height: 60 + CGFloat(audioLevel) * 14)
                    .animation(.easeOut(duration: 0.1), value: audioLevel)
            }

            Circle()
                .fill(isListening ? Color("AccentColor") : Color.white.opacity(0.14))
                .frame(width: 54, height: 54)
                .overlay(
                    Circle()
                        .strokeBorder(
                            isListening ? Color.white : Color("AccentColor").opacity(0.7),
                            lineWidth: 1.5
                        )
                )

            if isAnalyzing && !isListening {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(Color("AccentColor"))
            } else {
                VStack(spacing: 1) {
                    Image(systemName: isListening ? "waveform" : "mic.fill")
                        .font(.system(size: 16, weight: .semibold))
                    Text("AI")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                }
                .foregroundStyle(isListening ? .black : .white)
            }
        }
        .frame(width: 64, height: 64)
        .scaleEffect(isPressing ? 0.94 : 1.0)
        .animation(.spring(response: 0.2, dampingFraction: 0.7), value: isPressing)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !isPressing else { return }
                    isPressing = true
                    didEnterHoldMode = false
                    holdActivationTask?.cancel()
                    holdActivationTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 240_000_000)
                        guard !Task.isCancelled, isPressing else { return }
                        didEnterHoldMode = true
                        onHoldStartListening()
                    }
                }
                .onEnded { _ in
                    holdActivationTask?.cancel()
                    holdActivationTask = nil
                    let wasHolding = didEnterHoldMode
                    isPressing = false
                    didEnterHoldMode = false

                    if wasHolding {
                        onHoldEndListening()
                    } else {
                        onSingleTapDirector()
                    }
                }
        )
        .onDisappear {
            holdActivationTask?.cancel()
            holdActivationTask = nil
        }
        .accessibilityLabel("AI 摄影总监：轻点自动控光，按住说出语音指令")
    }
}
