import CoreHaptics
import LuminaCore
import SwiftUI

// MARK: - Composition Haptics Controller

/// Subtle CoreHaptics driver that emits a crisp mechanical tick when the AI Director's
/// composition score crosses >= 85 (with cooldown so continuous patrol never buzzes incessantly).
@MainActor
final class CompositionHapticsController: ObservableObject {
    private var engine: CHHapticEngine?
    private var lastTickDate: Date = .distantPast
    private var wasAboveThreshold: Bool = false

    func prepareIfNeeded() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        if engine != nil { return }
        do {
            let hapticEngine = try CHHapticEngine()
            hapticEngine.playsHapticsOnly = true
            hapticEngine.stoppedHandler = { [weak self] _ in
                Task { @MainActor in
                    self?.engine = nil
                }
            }
            hapticEngine.resetHandler = { [weak self] in
                Task { @MainActor in
                    try? self?.engine?.start()
                }
            }
            try hapticEngine.start()
            self.engine = hapticEngine
        } catch {
            self.engine = nil
        }
    }

    func handleScoreUpdate(_ score: Int?, enabled: Bool) {
        guard enabled else {
            wasAboveThreshold = false
            return
        }
        guard let score else {
            wasAboveThreshold = false
            return
        }

        let isHigh = score >= 85
        defer { wasAboveThreshold = isHigh }

        guard isHigh else { return }

        let now = Date()
        let cooldownElapsed = now.timeIntervalSince(lastTickDate) >= 2.0
        guard !wasAboveThreshold || cooldownElapsed else { return }

        lastTickDate = now
        playSubtleLockTick()
    }

    func playSubtleLockTick() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        prepareIfNeeded()
        guard let engine else { return }

        do {
            let sharpness = CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.72)
            let intensity = CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.48)
            let tick = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [intensity, sharpness],
                relativeTime: 0
            )
            let echoIntensity = CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.24)
            let echoSharpness = CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.85)
            let echo = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [echoIntensity, echoSharpness],
                relativeTime: 0.055
            )
            let pattern = try CHHapticPattern(events: [tick, echo], parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try engine.start()
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            // Haptics are strictly non-fatal.
        }
    }
}

// MARK: - DirectorHUDOverlay

/// Restrained, photographer-first viewfinder HUD overlay:
/// - Smoothly damped (EMA + spring) composition guide box with minimalist corner brackets
/// - Concise single-line AI action tip pill with color-coded composition score (haptic tick >= 85)
/// - Clickable live hardware parameter pill (`2x · ƒ/1.8 · 1/250s · -0.7EV · AI ✕`) that resets to Auto
@MainActor
public struct DirectorHUDOverlay: View {
    public let decision: DirectorDecision?
    public let smoothedGuideBox: GuideBox?
    public let telemetry: CameraTelemetry
    public let capabilities: CameraCapabilityProfile
    public let activeHardwarePlan: SolvedHardwarePlan?
    public let isHardwareLockedByAI: Bool
    public let isAnalyzing: Bool
    public let lightingShiftWarning: String?
    public let thermalWarning: String?
    public let enableHaptics: Bool
    public let onResetToAuto: () -> Void
    public let onApplySuggestedPreset: ((String) -> Void)?

    @StateObject private var haptics = CompositionHapticsController()

    public init(
        decision: DirectorDecision?,
        smoothedGuideBox: GuideBox?,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        activeHardwarePlan: SolvedHardwarePlan?,
        isHardwareLockedByAI: Bool,
        isAnalyzing: Bool,
        lightingShiftWarning: String? = nil,
        thermalWarning: String? = nil,
        enableHaptics: Bool = true,
        onResetToAuto: @escaping () -> Void,
        onApplySuggestedPreset: ((String) -> Void)? = nil
    ) {
        self.decision = decision
        self.smoothedGuideBox = smoothedGuideBox
        self.telemetry = telemetry
        self.capabilities = capabilities
        self.activeHardwarePlan = activeHardwarePlan
        self.isHardwareLockedByAI = isHardwareLockedByAI
        self.isAnalyzing = isAnalyzing
        self.lightingShiftWarning = lightingShiftWarning
        self.thermalWarning = thermalWarning
        self.enableHaptics = enableHaptics
        self.onResetToAuto = onResetToAuto
        self.onApplySuggestedPreset = onApplySuggestedPreset
    }

    public var body: some View {
        GeometryReader { proxy in
            ZStack {
                // 1. Restrained Composition Guide Box (non-interactive)
                if let box = smoothedGuideBox, box.w > 0.02, box.h > 0.02 {
                    GuideBoxBracketsView(
                        score: decision?.compositionScore ?? 70
                    )
                    .frame(
                        width: max(44, proxy.size.width * box.w),
                        height: max(44, proxy.size.height * box.h)
                    )
                    .position(
                        x: proxy.size.width * box.midX,
                        y: proxy.size.height * box.midY
                    )
                    .animation(.spring(response: 0.42, dampingFraction: 0.84), value: box)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .allowsHitTesting(false)
                }

                // 2. Bottom HUD stack (warnings, tip pill, hardware parameter pill)
                VStack(spacing: 8) {
                    if let thermalWarning, !thermalWarning.isEmpty {
                        warningBanner(
                            icon: "thermometer.high",
                            text: thermalWarning,
                            tint: .orange,
                            actionLabel: nil,
                            action: nil
                        )
                    }

                    Spacer(minLength: 0)

                    if let lightingShiftWarning, !lightingShiftWarning.isEmpty {
                        warningBanner(
                            icon: "sun.max.trianglebadge.exclamationmark",
                            text: lightingShiftWarning,
                            tint: .yellow,
                            actionLabel: "恢复自动",
                            action: onResetToAuto
                        )
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    if let decision, !decision.tip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        directorTipPill(decision: decision)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else if isAnalyzing {
                        analyzingPill
                            .transition(.opacity)
                    }

                    hardwareParameterPill
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
        .onChange(of: decision?.compositionScore) { _, newScore in
            haptics.handleScoreUpdate(newScore, enabled: enableHaptics)
        }
        .onAppear {
            if enableHaptics {
                haptics.prepareIfNeeded()
            }
        }
    }

    // MARK: - Subviews

    private var analyzingPill: some View {
        HStack(spacing: 8) {
            ProgressView()
                .progressViewStyle(.circular)
                .tint(.white)
                .scaleEffect(0.75)
            Text("AI 导演正在分析光线与构图…")
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.92))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.75)
        )
    }

    private func directorTipPill(decision: DirectorDecision) -> some View {
        let score = decision.compositionScore
        let accentColor = scoreColor(score)

        return VStack(spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: score >= 85 ? "checkmark.seal.fill" : "lightbulb.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accentColor)

                Text(decision.tip)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 4)

                Text("\(score)分")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(score >= 85 ? .black : .white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(accentColor.opacity(score >= 85 ? 0.95 : 0.35), in: Capsule())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(accentColor.opacity(score >= 85 ? 0.65 : 0.25), lineWidth: 0.8)
            )

            if let presetName = decision.suggestedPresetName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !presetName.isEmpty,
               let onApplySuggestedPreset {
                Button {
                    onApplySuggestedPreset(presetName)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "film")
                            .font(.caption2)
                        Text("推荐胶片：\(presetName)")
                            .font(.caption2.weight(.medium))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(Color("AccentColor"))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.55), in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(Color("AccentColor").opacity(0.4), lineWidth: 0.7)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var hardwareParameterPill: some View {
        Button {
            if isHardwareLockedByAI {
                onResetToAuto()
            }
        } label: {
            HStack(spacing: 6) {
                Text(formattedZoom(telemetry.zoomFactor))
                dotSeparator
                Text(formattedAperture)
                dotSeparator
                Text(telemetry.formattedShutterSpeed)
                dotSeparator
                Text(formattedEVOrISO)

                if isHardwareLockedByAI {
                    dotSeparator
                    HStack(spacing: 3) {
                        Text("AI")
                            .fontWeight(.bold)
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color("AccentColor"), in: Capsule())
                } else {
                    dotSeparator
                    Text("AUTO")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.65))
                }
            }
            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
            .foregroundStyle(.white.opacity(0.94))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.black.opacity(0.62), in: Capsule())
            .overlay(
                Capsule().strokeBorder(
                    isHardwareLockedByAI ? Color("AccentColor").opacity(0.7) : .white.opacity(0.18),
                    lineWidth: 0.8
                )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isHardwareLockedByAI ? "AI 锁定参数，轻点恢复自动测光" : "当前实时曝光参数")
    }

    private func warningBanner(
        icon: String,
        text: String,
        tint: Color,
        actionLabel: String?,
        action: (() -> Void)?
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
            Text(text)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white)
                .lineLimit(2)
            Spacer(minLength: 4)
            if let actionLabel, let action {
                Button(actionLabel, action: action)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(tint, in: Capsule())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.black.opacity(0.72), in: Capsule())
        .overlay(
            Capsule().strokeBorder(tint.opacity(0.55), lineWidth: 0.8)
        )
    }

    // MARK: - Formatting Helpers

    private var dotSeparator: some View {
        Text("·")
            .foregroundStyle(.white.opacity(0.45))
    }

    private func formattedZoom(_ zoom: Double) -> String {
        if abs(zoom.rounded() - zoom) < 0.05 {
            return "\(Int(zoom.rounded()))x"
        }
        return String(format: "%.1fx", zoom)
    }

    private var formattedAperture: String {
        if let plan = activeHardwarePlan {
            switch plan.apertureRouting {
            case .physical(let f):
                return formatFStop(f)
            case .virtualBokeh(_, let virtualF, _):
                return "\(formatFStop(virtualF))v"
            case .fixed(let f):
                return formatFStop(f)
            }
        }
        return formatFStop(telemetry.aperture)
    }

    private func formatFStop(_ fNumber: Float) -> String {
        if abs(fNumber - 1.48) < 0.02 {
            return "ƒ/1.48"
        }
        return String(format: "ƒ/%.1f", fNumber)
    }

    private var formattedEVOrISO: String {
        if abs(telemetry.evBias) >= 0.05 {
            return String(format: "%+.1fEV", telemetry.evBias)
        }
        return "ISO \(Int(telemetry.iso.rounded()))"
    }

    private func scoreColor(_ score: Int) -> Color {
        switch score {
        case 85...100:
            return Color(red: 0.30, green: 0.88, blue: 0.56)
        case 65..<85:
            return Color("AccentColor")
        default:
            return .white.opacity(0.85)
        }
    }
}

// MARK: - Minimalist Camera Guide Box Brackets

private struct GuideBoxBracketsView: View {
    let score: Int

    private var strokeColor: Color {
        if score >= 85 {
            return Color(red: 0.30, green: 0.88, blue: 0.56)
        }
        return Color("AccentColor")
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let leg = min(max(min(w, h) * 0.16, 12), 26)

            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(strokeColor.opacity(0.22), style: StrokeStyle(lineWidth: 0.8, dash: [4, 4]))

                Path { path in
                    // Top-left corner
                    path.move(to: CGPoint(x: 0, y: leg))
                    path.addLine(to: CGPoint(x: 0, y: 0))
                    path.addLine(to: CGPoint(x: leg, y: 0))

                    // Top-right corner
                    path.move(to: CGPoint(x: w - leg, y: 0))
                    path.addLine(to: CGPoint(x: w, y: 0))
                    path.addLine(to: CGPoint(x: w, y: leg))

                    // Bottom-right corner
                    path.move(to: CGPoint(x: w, y: h - leg))
                    path.addLine(to: CGPoint(x: w, y: h))
                    path.addLine(to: CGPoint(x: w - leg, y: h))

                    // Bottom-left corner
                    path.move(to: CGPoint(x: leg, y: h))
                    path.addLine(to: CGPoint(x: 0, y: h))
                    path.addLine(to: CGPoint(x: 0, y: h - leg))
                }
                .stroke(strokeColor.opacity(0.95), style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round))

                // Subtle center crosshair
                Path { path in
                    let cx = w * 0.5
                    let cy = h * 0.5
                    let arm: CGFloat = 5
                    path.move(to: CGPoint(x: cx - arm, y: cy))
                    path.addLine(to: CGPoint(x: cx + arm, y: cy))
                    path.move(to: CGPoint(x: cx, y: cy - arm))
                    path.addLine(to: CGPoint(x: cx, y: cy + arm))
                }
                .stroke(strokeColor.opacity(0.5), lineWidth: 1.0)
            }
        }
    }
}
