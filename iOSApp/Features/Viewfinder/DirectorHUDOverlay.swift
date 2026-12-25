import LuminaCore
import SwiftUI

/// V2.2 Final Viewfinder HUD Overlay — **"Look Pro, Operate Like a Fool"**:
///
/// 1. **High-Contrast Outdoor-Grade Visual Guidance**:
///    - Directional arrows (`28pt` bold) inside high-contrast `.black.opacity(0.74)` circular halos
///      (`~4.5:1` contrast even over pure white sky/concrete!).
///    - Smart Zoom cue (`.zoomIn` / `.zoomOut`): bold `2×` / `4×` / `0.5×` amber badge + zoom icon.
///    - Verify-on-Align (`motionTracker.isAwaitingVerification`): pulsing amber ring + `复检画面…`.
///    - True counter-rotating horizon level (`-motionTracker.horizonRollDegrees`) matching real-world horizon.
///    - Unobstructed Lock-In: emerald ring flashes for `0.60s` then fades cleanly to `0.14` opacity
///      (`.onChange(of: state.isAligned, initial: true)`).
///    - Compact Landscape mode (`isCompactLandscape: true`) preventing overlap with top banners or bottom telemetry bar,
///      and `hideCenterGuidance: true` while floating filter drawer / voice bar is open.
/// 2. **Crisp Single-Line Cinema Autopilot Telemetry Bar**:
///    - Zero `.fixedSize` clipping on 393pt width, zero `.numericText()` continuous-animation jitter at 4Hz.
@MainActor
public struct DirectorHUDOverlay: View {
    @ObservedObject public var motionTracker: MotionGuidanceTracker
    public let telemetry: CameraTelemetry
    public let activeHardwarePlan: SolvedHardwarePlan?
    public let recentlyAIAdjustedFields: Set<TelemetryHighlightField>
    public let isHardwareLockedByAI: Bool
    public let isAnalyzing: Bool
    public let thermalWarning: String?
    public let isProMode: Bool
    public let isCompactLandscape: Bool
    public let hideCenterGuidance: Bool
    public let onDismissGuidance: (() -> Void)?
    public let onCancelAnalyzing: (() -> Void)?
    public let onTapTelemetryBar: (() -> Void)?

    @State private var arrowPulse: Bool = false
    @State private var alignedCenterDimmed: Bool = false
    @State private var alignFadeTask: Task<Void, Never>?

    private let emerald = Color(red: 0.28, green: 0.90, blue: 0.56)

    public init(
        motionTracker: MotionGuidanceTracker,
        telemetry: CameraTelemetry,
        activeHardwarePlan: SolvedHardwarePlan?,
        recentlyAIAdjustedFields: Set<TelemetryHighlightField> = [],
        isHardwareLockedByAI: Bool,
        isAnalyzing: Bool,
        thermalWarning: String? = nil,
        isProMode: Bool = false,
        isCompactLandscape: Bool = false,
        hideCenterGuidance: Bool = false,
        onDismissGuidance: (() -> Void)? = nil,
        onCancelAnalyzing: (() -> Void)? = nil,
        onTapTelemetryBar: (() -> Void)? = nil
    ) {
        self.motionTracker = motionTracker
        self.telemetry = telemetry
        self.activeHardwarePlan = activeHardwarePlan
        self.recentlyAIAdjustedFields = recentlyAIAdjustedFields
        self.isHardwareLockedByAI = isHardwareLockedByAI
        self.isAnalyzing = isAnalyzing
        self.thermalWarning = thermalWarning
        self.isProMode = isProMode
        self.isCompactLandscape = isCompactLandscape
        self.hideCenterGuidance = hideCenterGuidance
        self.onDismissGuidance = onDismissGuidance
        self.onCancelAnalyzing = onCancelAnalyzing
        self.onTapTelemetryBar = onTapTelemetryBar
    }

    public var body: some View {
        let state = motionTracker.alignmentState
        let isVerifying = motionTracker.isAwaitingVerification

        ZStack {
            // 1. Subtle Offline Horizon Level (only when idle, unobstructed, & upright within ±12°)
            if !hideCenterGuidance && !state.hasActiveGuidance && !isVerifying && motionTracker.isWithinHorizonIndicatorRange {
                offlineHorizonLevel
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            // 2. Calm Center Visual Guidance (hidden while floating filter bar or voice overlay is visible)
            if !hideCenterGuidance && ((state.hasActiveGuidance && state.visualStyle != .none) || isVerifying) {
                activeGuidanceView(state: state, isVerifying: isVerifying)
                    .padding(.bottom, isCompactLandscape ? 22 : 28)
                    .transition(.opacity)
            }

            // 3. Top thermal notice & Bottom Single-Line Cinema Autopilot Dashboard
            VStack(spacing: 8) {
                if let thermalWarning, !thermalWarning.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "thermometer.high")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                        Text(thermalWarning)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.74), in: Capsule())
                    .overlay(Capsule().strokeBorder(.orange.opacity(0.55), lineWidth: 0.7))
                    .allowsHitTesting(false)
                }

                Spacer(minLength: 0)

                if isAnalyzing && !state.hasActiveGuidance && !isVerifying && !hideCenterGuidance {
                    HStack(spacing: 8) {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(Color("AccentColor"))
                            .scaleEffect(0.72)
                        Text("正在看画面…")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.94))
                            .lineLimit(1)
                        if let onCancelAnalyzing {
                            Button(action: onCancelAnalyzing) {
                                Text("取消")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.white.opacity(0.85))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(Color.white.opacity(0.16), in: Capsule())
                                    .frame(minHeight: 36)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("取消画面分析")
                        }
                    }
                    .padding(.leading, 13)
                    .padding(.trailing, onCancelAnalyzing != nil ? 6 : 13)
                    .padding(.vertical, onCancelAnalyzing != nil ? 2 : 7)
                    .background(.black.opacity(0.72), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.7))
                    .transition(.opacity)
                }

                cinemaAutopilotDashboard
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.72).repeatForever(autoreverses: true)) {
                arrowPulse = true
            }
        }
        .onDisappear {
            alignFadeTask?.cancel()
            alignFadeTask = nil
        }
        .onChange(of: state.isAligned, initial: true) { _, isNowAligned in
            alignFadeTask?.cancel()
            alignFadeTask = nil
            if isNowAligned {
                alignedCenterDimmed = false
                alignFadeTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 0.35)) {
                        alignedCenterDimmed = true
                    }
                }
            } else {
                alignedCenterDimmed = false
            }
        }
    }

    // MARK: - Subtle Offline Horizon Level (Counter-Rotates to Match Real-World Horizon!)

    private var offlineHorizonLevel: some View {
        let levelColor: Color = motionTracker.isHorizonLevel ? emerald : .white.opacity(0.72)
        return ZStack {
            HStack(spacing: 84) {
                Capsule()
                    .fill(levelColor.opacity(0.82))
                    .frame(width: 14, height: 1.8)
                Capsule()
                    .fill(levelColor.opacity(0.82))
                    .frame(width: 14, height: 1.8)
            }

            Capsule()
                .fill(levelColor)
                .frame(width: motionTracker.isHorizonLevel ? 74 : 58, height: motionTracker.isHorizonLevel ? 2.4 : 1.8)
                // Negate rollDegrees so clockwise phone tilt rotates horizon line counter-clockwise (true real-world level!)
                .rotationEffect(.degrees(-motionTracker.horizonRollDegrees))
                .animation(.interactiveSpring(response: 0.14, dampingFraction: 0.85), value: motionTracker.horizonRollDegrees)
        }
        .shadow(color: .black.opacity(0.82), radius: 2.5)
    }

    // MARK: - Atomic Center Guidance View

    private func activeGuidanceView(state: GuidanceAlignmentState, isVerifying: Bool) -> some View {
        VStack(spacing: isCompactLandscape ? 8 : 12) {
            // Non-interactive center reticle so tap-to-focus works seamlessly anywhere on the viewfinder
            guidanceVisualCenter(state: state, isVerifying: isVerifying)
                .frame(
                    width: isCompactLandscape ? 210 : 256,
                    height: isCompactLandscape ? 158 : 204
                )
                .allowsHitTesting(false)

            // Compact cue pill with action + concise reason + 44×44 tappable `✕`
            guidanceCuePill(state: state, isVerifying: isVerifying)
        }
    }

    @ViewBuilder
    private func guidanceVisualCenter(state: GuidanceAlignmentState, isVerifying: Bool) -> some View {
        if isVerifying {
            verifyingGuidanceView
        } else {
            switch state.visualStyle {
            case .none:
                EmptyView()

            case .reticle:
                reticleGuidanceView(state: state)

            case .levelOnly:
                activeLevelGuidanceView

            case .distance:
                distanceOrZoomGuidanceView(direction: state.liveDirection)

            case .aligned:
                alignedGuidanceView
            }
        }
    }

    private func reticleGuidanceView(state: GuidanceAlignmentState) -> some View {
        let dotTravel: CGFloat = isCompactLandscape ? 28.0 : 34.0
        let ringSize: CGFloat = isCompactLandscape ? 64.0 : 72.0
        let dotX = CGFloat(state.dotOffsetX) * dotTravel
        let dotY = CGFloat(state.dotOffsetY) * dotTravel
        let arrow = directionalArrowSpec(for: state.liveDirection)

        return ZStack {
            // High-contrast 28pt bold arrow inside .black.opacity(0.74) frosted circular halo (~4.5:1 over bright sky!)
            if !arrow.symbolName.isEmpty {
                ZStack {
                    Circle()
                        .fill(Color.black.opacity(0.74))
                        .frame(width: 52, height: 52)
                        .overlay(
                            Circle()
                                .strokeBorder(Color("AccentColor").opacity(0.88), lineWidth: 1.6)
                        )
                    Image(systemName: arrow.symbolName)
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(Color("AccentColor"))
                }
                .shadow(color: .black.opacity(0.72), radius: 8, y: 2)
                .offset(
                    x: arrow.baseOffset.width + arrow.pulseOffset.width,
                    y: arrow.baseOffset.height + arrow.pulseOffset.height
                )
            }

            // Clean thin fixed center target ring
            ZStack {
                Circle()
                    .fill(Color.black.opacity(0.30))
                    .frame(width: ringSize, height: ringSize)

                Circle()
                    .strokeBorder(Color.white.opacity(0.82), lineWidth: 1.6)
                    .frame(width: ringSize, height: ringSize)
                    .shadow(color: .black.opacity(0.72), radius: 3)

                Path { path in
                    let half = ringSize / 2.0
                    path.move(to: CGPoint(x: half - 6, y: half))
                    path.addLine(to: CGPoint(x: half + 6, y: half))
                    path.move(to: CGPoint(x: half, y: half - 6))
                    path.addLine(to: CGPoint(x: half, y: half + 6))
                }
                .stroke(Color.white.opacity(0.72), lineWidth: 1.1)
                .frame(width: ringSize, height: ringSize)
                .shadow(color: .black.opacity(0.72), radius: 2)

                // ONE calm gliding amber dot (14pt)
                Circle()
                    .fill(Color("AccentColor"))
                    .frame(width: 14, height: 14)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                    .shadow(color: .black.opacity(0.65), radius: 4)
                    .offset(x: dotX, y: dotY)
            }
        }
    }

    private var activeLevelGuidanceView: some View {
        let isFlat = abs(motionTracker.horizonRollDegrees) <= 2.0
        let barColor: Color = isFlat ? emerald : Color("AccentColor")

        return ZStack {
            HStack(spacing: 112) {
                Capsule()
                    .fill(Color.white.opacity(0.88))
                    .frame(width: 22, height: 2.6)
                Capsule()
                    .fill(Color.white.opacity(0.88))
                    .frame(width: 22, height: 2.6)
            }
            .shadow(color: .black.opacity(0.80), radius: 3)

            Capsule()
                .fill(barColor)
                .frame(width: 96, height: 3.6)
                .shadow(color: .black.opacity(0.72), radius: 4)
                // Counter-rotate to match true horizon!
                .rotationEffect(.degrees(-motionTracker.horizonRollDegrees))
                .animation(.interactiveSpring(response: 0.14, dampingFraction: 0.85), value: motionTracker.horizonRollDegrees)
        }
    }

    private func distanceOrZoomGuidanceView(direction: MoveDirection) -> some View {
        let isZoom = (direction == .zoomIn || direction == .zoomOut)
        let symbol: String = {
            switch direction {
            case .zoomIn, .closer: return "plus.magnifyingglass"
            case .zoomOut, .back: return "minus.magnifyingglass"
            default: return "plus.magnifyingglass"
            }
        }()

        return ZStack {
            Circle()
                .fill(Color.black.opacity(0.72))
                .frame(width: 76, height: 76)
            Circle()
                .strokeBorder(Color("AccentColor").opacity(0.90), lineWidth: 2.0)
                .frame(width: 76, height: 76)

            if isZoom {
                VStack(spacing: 2) {
                    Image(systemName: symbol)
                        .font(.system(size: 18, weight: .bold))
                    Text(formattedRecommendedZoom(for: direction))
                        .font(.system(size: 18, weight: .heavy, design: .rounded))
                }
                .foregroundStyle(Color("AccentColor"))
                .scaleEffect(arrowPulse ? 1.07 : 0.96)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(Color("AccentColor"))
                    .scaleEffect(arrowPulse ? 1.09 : 0.95)
            }
        }
        .shadow(color: .black.opacity(0.70), radius: 8, y: 2)
    }

    private var verifyingGuidanceView: some View {
        ZStack {
            Circle()
                .fill(Color.black.opacity(0.56))
                .frame(width: 72, height: 72)
            Circle()
                .strokeBorder(Color("AccentColor").opacity(arrowPulse ? 0.95 : 0.45), lineWidth: 2.4)
                .frame(width: 72, height: 72)
                .scaleEffect(arrowPulse ? 1.05 : 0.98)
            ProgressView()
                .progressViewStyle(.circular)
                .tint(Color("AccentColor"))
                .scaleEffect(0.95)
        }
    }

    private var alignedGuidanceView: some View {
        // Celebratory bright emerald flash for 0.60s, then fades cleanly to 0.14 opacity so subject is unobstructed!
        ZStack {
            Circle()
                .fill(emerald.opacity(0.24))
                .frame(width: 74, height: 74)
            Circle()
                .strokeBorder(emerald, lineWidth: 3.0)
                .frame(width: 74, height: 74)
            Image(systemName: "checkmark")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(emerald)
        }
        .shadow(color: .black.opacity(0.50), radius: 8)
        .scaleEffect(alignedCenterDimmed ? 0.92 : 1.0)
        .opacity(alignedCenterDimmed ? 0.14 : 1.0)
    }

    private func guidanceCuePill(state: GuidanceAlignmentState, isVerifying: Bool) -> some View {
        let aligned = !isVerifying && (state.visualStyle == .aligned || state.isAligned)
        let reasonText = motionTracker.liveReasonShort?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasReason = !isVerifying && (reasonText?.isEmpty == false)

        return HStack(spacing: 8) {
            if isVerifying {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(Color("AccentColor"))
                    .scaleEffect(0.68)
            } else if aligned {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16, weight: .bold))
            }

            VStack(alignment: .leading, spacing: 1.5) {
                Text(isVerifying ? "复检画面…" : (aligned ? "拍！" : state.liveShortLabel))
                    .font(.system(size: aligned ? 17 : 15.5, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                if hasReason, let reason = reasonText {
                    Text(reason)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(aligned ? .black.opacity(0.75) : .white.opacity(0.82))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            if let onDismissGuidance {
                Button(action: onDismissGuidance) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(aligned ? .black.opacity(0.70) : .white.opacity(0.82))
                        .frame(width: 24, height: 24)
                        .background(
                            (aligned ? Color.black.opacity(0.14) : Color.white.opacity(0.18)),
                            in: Circle()
                        )
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭引导")
            }
        }
        .foregroundStyle(aligned ? .black : .white)
        .padding(.leading, aligned ? 15 : 14)
        .padding(.trailing, onDismissGuidance != nil ? 2 : 15)
        .padding(.vertical, onDismissGuidance != nil ? 1 : (hasReason ? 7 : 8))
        .frame(maxWidth: 280)
        .background(
            aligned ? emerald : Color.black.opacity(0.80),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(
                aligned ? Color.white.opacity(0.45) : Color("AccentColor").opacity(0.75),
                lineWidth: 1.1
            )
        )
        .shadow(color: (aligned ? emerald : Color.black).opacity(0.50), radius: 8, y: 3)
    }

    private struct DirectionalArrowSpec {
        let symbolName: String
        let baseOffset: CGSize
        let pulseOffset: CGSize
    }

    private func directionalArrowSpec(for direction: MoveDirection) -> DirectionalArrowSpec {
        let pulse: CGFloat = arrowPulse ? 6 : -1
        let horizOffset: CGFloat = isCompactLandscape ? 66 : 82
        let vertOffset: CGFloat = isCompactLandscape ? 54 : 72
        switch direction {
        case .left:
            return DirectionalArrowSpec(
                symbolName: "arrow.left",
                baseOffset: CGSize(width: -horizOffset, height: 0),
                pulseOffset: CGSize(width: -pulse, height: 0)
            )
        case .right:
            return DirectionalArrowSpec(
                symbolName: "arrow.right",
                baseOffset: CGSize(width: horizOffset, height: 0),
                pulseOffset: CGSize(width: pulse, height: 0)
            )
        case .up, .tiltUp:
            return DirectionalArrowSpec(
                symbolName: "arrow.up",
                baseOffset: CGSize(width: 0, height: -vertOffset),
                pulseOffset: CGSize(width: 0, height: -pulse)
            )
        case .down, .tiltDown:
            return DirectionalArrowSpec(
                symbolName: "arrow.down",
                baseOffset: CGSize(width: 0, height: vertOffset),
                pulseOffset: CGSize(width: 0, height: pulse)
            )
        case .levelLeft, .levelRight, .closer, .back, .zoomIn, .zoomOut, .holdStill:
            return DirectionalArrowSpec(symbolName: "", baseOffset: .zero, pulseOffset: .zero)
        }
    }

    private func formattedRecommendedZoom(for direction: MoveDirection) -> String {
        let target = motionTracker.recommendedZoomFactor ?? (direction == .zoomIn ? 2.0 : 0.5)
        if abs(target.rounded() - target) < 0.05 {
            return "\(Int(target.rounded()))×"
        }
        return String(format: "%.1f×", target)
    }

    // MARK: - Single-Line Cinema Autopilot Dashboard Telemetry Bar (Zero Clipping & Zero Jitter on 393pt!)

    private var cinemaAutopilotDashboard: some View {
        let barContent = HStack(spacing: 4) {
            HStack(spacing: 3) {
                Circle()
                    .fill(isHardwareLockedByAI || !recentlyAIAdjustedFields.isEmpty ? Color("AccentColor") : emerald)
                    .frame(width: 5, height: 5)
                Text("AI")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
            }
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .background(Color.white.opacity(0.12), in: Capsule())

            telemetrySegment("\(telemetry.equivalentFocalLengthMM)mm", highlighted: recentlyAIAdjustedFields.contains(.zoom))
            dot
            telemetrySegment(formattedAperture, highlighted: recentlyAIAdjustedFields.contains(.aperture))
            dot
            telemetrySegment(telemetry.formattedShutterSpeed, highlighted: recentlyAIAdjustedFields.contains(.shutter))
            dot
            telemetrySegment("ISO \(Int(telemetry.iso.rounded()))", highlighted: recentlyAIAdjustedFields.contains(.iso))
            dot
            telemetrySegment("\(Int((telemetry.kelvin / 50.0).rounded() * 50))K", highlighted: recentlyAIAdjustedFields.contains(.kelvin))
            dot
            telemetrySegment(formattedEV, highlighted: recentlyAIAdjustedFields.contains(.evBias))
        }
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.70)
        .padding(.horizontal, 9)
        .padding(.vertical, 5.5)
        .background(.black.opacity(0.68), in: Capsule())
        .overlay(
            Capsule().strokeBorder(
                recentlyAIAdjustedFields.isEmpty ? Color.white.opacity(0.16) : Color("AccentColor").opacity(0.60),
                lineWidth: 0.75
            )
        )
        .animation(.easeInOut(duration: 0.22), value: recentlyAIAdjustedFields)

        return Group {
            if isProMode, let onTapTelemetryBar {
                Button(action: onTapTelemetryBar) {
                    barContent
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                barContent
                    .allowsHitTesting(false)
            }
        }
    }

    private func telemetrySegment(_ text: String, highlighted: Bool) -> some View {
        Text(text)
            .lineLimit(1)
            .minimumScaleFactor(0.70)
            .foregroundStyle(highlighted ? Color("AccentColor") : .white.opacity(0.84))
            .fontWeight(highlighted ? .bold : .medium)
    }

    private var dot: some View {
        Text("·")
            .foregroundStyle(.white.opacity(0.35))
            .lineLimit(1)
    }

    private var formattedAperture: String {
        if let plan = activeHardwarePlan {
            switch plan.apertureRouting {
            case .physical(let f):
                return formatFStop(f)
            case .virtualBokeh(_, let virtualF, _):
                return formatFStop(virtualF)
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

    private var formattedEV: String {
        if abs(telemetry.evBias) < 0.05 {
            return "0.0EV"
        }
        return String(format: "%+.1fEV", telemetry.evBias)
    }
}
