import LuminaCore
import SwiftUI

/// V2.1 Viewfinder HUD Overlay — **"Look Pro, Operate Like a Fool"**:
///
/// 1. **Calm, Synchronized Center Guidance (Single Visual Mode, Zero Flicker/Collision)**:
///    - Reads ONE atomic `GuidanceAlignmentState` snapshot from `MotionGuidanceTracker` so arrow,
///      label, dot, and visual style NEVER contradict each other.
///    - `.reticle` (pan/tilt): thin `72pt` fixed center ring + ONE `14pt` gliding amber dot + ONE
///      directional chevron clearly outside the ring (zero overlapping radial progress ring).
///    - `.levelOnly` (roll): ONLY a sleek horizontal balance bar (no dot fighting a spinning arrow).
///    - `.distance` (`closer`/`back`): clean step-distance icon inside the ring.
///    - `.aligned`: crisp emerald ring + checkmark + **`拍！`** badge.
///    - Subtle tappable **`✕`** inside the cue pill (hit-testing ONLY on the pill, never blocking tap-to-focus).
/// 2. **Guaranteed Single-Line Cinema Autopilot Telemetry Bar**:
///    - `[ ● AI ] 24mm · ƒ/1.6 · 1/250s · ISO 125 · 5600K · 0.0EV`
///    - Every token enforces `.lineLimit(1)` + `.fixedSize(horizontal: true, vertical: false)` inside
///      a compact `.minimumScaleFactor(0.75)` container — guaranteed 1 crisp line on 375pt/393pt iPhones.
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
    public let onDismissGuidance: (() -> Void)?
    public let onTapTelemetryBar: (() -> Void)?

    @State private var arrowPulse: Bool = false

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
        onDismissGuidance: (() -> Void)? = nil,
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
        self.onDismissGuidance = onDismissGuidance
        self.onTapTelemetryBar = onTapTelemetryBar
    }

    public var body: some View {
        let state = motionTracker.alignmentState

        ZStack {
            // 1. Subtle Offline Horizon Level (only when idle & upright within ±12°)
            if !state.hasActiveGuidance && motionTracker.isWithinHorizonIndicatorRange {
                offlineHorizonLevel
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            // 2. Calm Center Visual Guidance (ONE atomic visual mode per activeVisualStyle)
            if state.hasActiveGuidance && state.visualStyle != .none {
                activeGuidanceView(state: state)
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
                    .background(.black.opacity(0.68), in: Capsule())
                    .overlay(Capsule().strokeBorder(.orange.opacity(0.5), lineWidth: 0.7))
                    .allowsHitTesting(false)
                }

                Spacer(minLength: 0)

                if isAnalyzing && !state.hasActiveGuidance {
                    HStack(spacing: 7) {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(Color("AccentColor"))
                            .scaleEffect(0.72)
                        Text("正在看画面…")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7)
                    .background(.black.opacity(0.62), in: Capsule())
                    .background(.ultraThinMaterial, in: Capsule())
                    .transition(.opacity)
                    .allowsHitTesting(false)
                }

                cinemaAutopilotDashboard
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.72).repeatForever(autoreverses: true)) {
                arrowPulse = true
            }
        }
    }

    // MARK: - Subtle Offline Horizon Level

    private var offlineHorizonLevel: some View {
        let levelColor: Color = motionTracker.isHorizonLevel ? emerald : .white.opacity(0.42)
        return ZStack {
            HStack(spacing: 84) {
                Capsule()
                    .fill(levelColor.opacity(0.7))
                    .frame(width: 14, height: 1.5)
                Capsule()
                    .fill(levelColor.opacity(0.7))
                    .frame(width: 14, height: 1.5)
            }

            Capsule()
                .fill(levelColor)
                .frame(width: motionTracker.isHorizonLevel ? 74 : 58, height: motionTracker.isHorizonLevel ? 2.2 : 1.5)
                .rotationEffect(.degrees(motionTracker.horizonRollDegrees))
                .animation(.interactiveSpring(response: 0.14, dampingFraction: 0.85), value: motionTracker.horizonRollDegrees)
        }
    }

    // MARK: - Atomic Center Guidance View (Zero Arrow/Label/Dot Contradiction)

    private func activeGuidanceView(state: GuidanceAlignmentState) -> some View {
        VStack(spacing: 14) {
            // Non-interactive visual indicator so tap-to-focus works seamlessly anywhere on the preview
            guidanceVisualCenter(state: state)
                .frame(width: 240, height: 196)
                .allowsHitTesting(false)

            // Compact cue pill (ONLY this pill accepts tap on `✕` to dismiss)
            guidanceCuePill(state: state)
        }
    }

    @ViewBuilder
    private func guidanceVisualCenter(state: GuidanceAlignmentState) -> some View {
        switch state.visualStyle {
        case .none:
            EmptyView()

        case .reticle:
            reticleGuidanceView(state: state)

        case .levelOnly:
            activeLevelGuidanceView

        case .distance:
            distanceGuidanceView(direction: state.liveDirection)

        case .aligned:
            alignedGuidanceView
        }
    }

    private func reticleGuidanceView(state: GuidanceAlignmentState) -> some View {
        let dotTravel: CGFloat = 34.0
        let dotX = CGFloat(state.dotOffsetX) * dotTravel
        let dotY = CGFloat(state.dotOffsetY) * dotTravel
        let arrow = directionalChevronSpec(for: state.liveDirection)

        return ZStack {
            // Directional chevron clearly outside the ring (never collides with dot!)
            if !arrow.symbolName.isEmpty {
                Image(systemName: arrow.symbolName)
                    .font(.system(size: 40, weight: .bold))
                    .foregroundStyle(Color("AccentColor"))
                    .shadow(color: .black.opacity(0.75), radius: 8, y: 2)
                    .offset(
                        x: arrow.baseOffset.width + arrow.pulseOffset.width,
                        y: arrow.baseOffset.height + arrow.pulseOffset.height
                    )
            }

            // Clean thin fixed center target ring (72pt, no noisy progress arc)
            ZStack {
                Circle()
                    .fill(Color.black.opacity(0.20))
                    .frame(width: 72, height: 72)

                Circle()
                    .strokeBorder(Color.white.opacity(0.45), lineWidth: 1.6)
                    .frame(width: 72, height: 72)

                // Minimalist center crosshair
                Path { path in
                    path.move(to: CGPoint(x: 36 - 6, y: 36))
                    path.addLine(to: CGPoint(x: 36 + 6, y: 36))
                    path.move(to: CGPoint(x: 36, y: 36 - 6))
                    path.addLine(to: CGPoint(x: 36, y: 36 + 6))
                }
                .stroke(Color.white.opacity(0.42), lineWidth: 1.0)
                .frame(width: 72, height: 72)

                // ONE calm gliding amber dot (14pt)
                Circle()
                    .fill(Color("AccentColor"))
                    .frame(width: 14, height: 14)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                    .shadow(color: Color("AccentColor").opacity(0.65), radius: 6)
                    .offset(x: dotX, y: dotY)
            }
        }
    }

    private var activeLevelGuidanceView: some View {
        let isFlat = abs(motionTracker.horizonRollDegrees) <= 2.0
        let barColor: Color = isFlat ? emerald : Color("AccentColor")

        return ZStack {
            // Fixed horizontal reference ticks
            HStack(spacing: 112) {
                Capsule()
                    .fill(Color.white.opacity(0.65))
                    .frame(width: 22, height: 2.2)
                Capsule()
                    .fill(Color.white.opacity(0.65))
                    .frame(width: 22, height: 2.2)
            }

            // Live rotating balance bar (NO dot fighting a spinning arrow!)
            Capsule()
                .fill(barColor)
                .frame(width: 96, height: 3.2)
                .shadow(color: barColor.opacity(0.6), radius: 6)
                .rotationEffect(.degrees(motionTracker.horizonRollDegrees))
                .animation(.interactiveSpring(response: 0.14, dampingFraction: 0.85), value: motionTracker.horizonRollDegrees)
        }
    }

    private func distanceGuidanceView(direction: MoveDirection) -> some View {
        let symbol = (direction == .closer) ? "plus.magnifyingglass" : "minus.magnifyingglass"
        return ZStack {
            Circle()
                .fill(Color.black.opacity(0.24))
                .frame(width: 72, height: 72)
            Circle()
                .strokeBorder(Color("AccentColor").opacity(0.8), lineWidth: 2.0)
                .frame(width: 72, height: 72)
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(Color("AccentColor"))
                .scaleEffect(arrowPulse ? 1.10 : 0.94)
        }
    }

    private var alignedGuidanceView: some View {
        ZStack {
            Circle()
                .fill(emerald.opacity(0.20))
                .frame(width: 76, height: 76)
            Circle()
                .strokeBorder(emerald, lineWidth: 3.0)
                .frame(width: 76, height: 76)
            Image(systemName: "checkmark")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(emerald)
        }
        .shadow(color: emerald.opacity(0.45), radius: 10)
    }

    private func guidanceCuePill(state: GuidanceAlignmentState) -> some View {
        let aligned = state.visualStyle == .aligned || state.isAligned

        return HStack(spacing: 8) {
            if aligned {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16, weight: .bold))
            }

            Text(aligned ? "拍！" : state.liveShortLabel)
                .font(.system(size: aligned ? 18 : 16, weight: .bold, design: .rounded))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            if let onDismissGuidance {
                Button(action: onDismissGuidance) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(aligned ? .black.opacity(0.65) : .white.opacity(0.70))
                        .frame(width: 22, height: 22)
                        .background(
                            (aligned ? Color.black.opacity(0.12) : Color.white.opacity(0.14)),
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭引导")
            }
        }
        .foregroundStyle(aligned ? .black : .white)
        .padding(.leading, aligned ? 16 : 14)
        .padding(.trailing, onDismissGuidance != nil ? 8 : (aligned ? 18 : 14))
        .padding(.vertical, 7)
        .background(
            aligned ? emerald : Color.black.opacity(0.70),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(
                aligned ? Color.white.opacity(0.45) : Color("AccentColor").opacity(0.65),
                lineWidth: 1.1
            )
        )
        .shadow(color: (aligned ? emerald : Color.black).opacity(0.42), radius: 8, y: 3)
    }

    private struct DirectionalChevronSpec {
        let symbolName: String
        let baseOffset: CGSize
        let pulseOffset: CGSize
    }

    private func directionalChevronSpec(for direction: MoveDirection) -> DirectionalChevronSpec {
        let pulse: CGFloat = arrowPulse ? 7 : -1
        switch direction {
        case .left:
            return DirectionalChevronSpec(
                symbolName: "chevron.left",
                baseOffset: CGSize(width: -78, height: 0),
                pulseOffset: CGSize(width: -pulse, height: 0)
            )
        case .right:
            return DirectionalChevronSpec(
                symbolName: "chevron.right",
                baseOffset: CGSize(width: 78, height: 0),
                pulseOffset: CGSize(width: pulse, height: 0)
            )
        case .up, .tiltUp:
            return DirectionalChevronSpec(
                symbolName: "chevron.up",
                baseOffset: CGSize(width: 0, height: -70),
                pulseOffset: CGSize(width: 0, height: -pulse)
            )
        case .down, .tiltDown:
            return DirectionalChevronSpec(
                symbolName: "chevron.down",
                baseOffset: CGSize(width: 0, height: 70),
                pulseOffset: CGSize(width: 0, height: pulse)
            )
        case .levelLeft, .levelRight, .closer, .back, .holdStill:
            return DirectionalChevronSpec(symbolName: "", baseOffset: .zero, pulseOffset: .zero)
        }
    }

    // MARK: - Single-Line Cinema Autopilot Dashboard Telemetry Bar (Zero Wrap on 375pt / 393pt!)

    private var cinemaAutopilotDashboard: some View {
        let barContent = HStack(spacing: 4) {
            HStack(spacing: 3) {
                Circle()
                    .fill(isHardwareLockedByAI || !recentlyAIAdjustedFields.isEmpty ? Color("AccentColor") : emerald)
                    .frame(width: 5, height: 5)
                Text("AI")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.90))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.white.opacity(0.11), in: Capsule())
            .fixedSize(horizontal: true, vertical: false)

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
        .minimumScaleFactor(0.75)
        .padding(.horizontal, 9)
        .padding(.vertical, 5.5)
        .background(.black.opacity(0.56), in: Capsule())
        .overlay(
            Capsule().strokeBorder(
                recentlyAIAdjustedFields.isEmpty ? Color.white.opacity(0.14) : Color("AccentColor").opacity(0.55),
                lineWidth: 0.75
            )
        )
        .animation(.easeOut(duration: 0.25), value: telemetry)
        .animation(.easeInOut(duration: 0.25), value: recentlyAIAdjustedFields)

        return Group {
            if isProMode, let onTapTelemetryBar {
                Button(action: onTapTelemetryBar) {
                    barContent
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
            .fixedSize(horizontal: true, vertical: false)
            .contentTransition(.numericText())
            .foregroundStyle(highlighted ? Color("AccentColor") : .white.opacity(0.80))
            .fontWeight(highlighted ? .bold : .medium)
    }

    private var dot: some View {
        Text("·")
            .foregroundStyle(.white.opacity(0.32))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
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
