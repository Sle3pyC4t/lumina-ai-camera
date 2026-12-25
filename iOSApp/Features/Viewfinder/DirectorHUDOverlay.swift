import LuminaCore
import SwiftUI

/// V2 Viewfinder HUD Overlay — **"Look Pro, Operate Like a Fool (看着极度专业，用起来完全傻瓜)"**:
///
/// 1. **Center Active Guidance (Zero Text Wall)**:
///    - Driven at 60Hz by `MotionGuidanceTracker` (`CMMotionManager` sensor fusion).
///    - Large unmistakable animated directional arrows (`48–60pt`), glowing Target Ring + live 60fps
///      floating Alignment Dot, and an ultra-short bold 2–4 Chinese char cue (`往左移`, `蹲低点`, `凑近点`).
///    - Instant magnetic emerald snap + **`✓ 拍！`** badge (paired with `MotionGuidanceTracker`'s
///      `CoreHaptics` double-detent tick) the moment the user hits the sweet spot.
///    - Subtle offline horizon level bar when upright within `±12°` (snaps crisp within `±1.5°`).
/// 2. **Bottom Cinema "Autopilot Dashboard" Telemetry Bar**:
///    - Sleek read-only single-line monospaced readout:
///      `[ ● AI AUTO ]  24mm · ƒ/1.6 · 1/250s · ISO 125 · 5600K · -0.3EV`
///    - Smooth `.contentTransition(.numericText())` ticking + 1.2s warm Leica amber pulse on any field
///      in `recentlyAIAdjustedFields` so the camera visibly pilots itself like a cinema rig.
///    - Zero anxiety banners (no `AI ✕`, no orange `高光溢出`, no yellow `环境光已变化`).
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
        self.onTapTelemetryBar = onTapTelemetryBar
    }

    public var body: some View {
        ZStack {
            // 1. Subtle Offline Horizon Level (non-intrusive hairline when upright within ±12°)
            if !motionTracker.hasActiveGuidance && motionTracker.isWithinHorizonIndicatorRange {
                offlineHorizonLevel
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            // 2. Center 60fps Visual Arrow + Target Ring + Alignment Dot + Instant Lock-In
            if motionTracker.hasActiveGuidance {
                activeSpatialReticle
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }

            // 3. Top thermal notice & Bottom Cinema Autopilot Dashboard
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

                if isAnalyzing && !motionTracker.hasActiveGuidance {
                    HStack(spacing: 7) {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(Color("AccentColor"))
                            .scaleEffect(0.72)
                        Text("正在看画面…")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.92))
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
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.65).repeatForever(autoreverses: true)) {
                arrowPulse = true
            }
        }
    }

    // MARK: - Subtle Offline Horizon Level

    private var offlineHorizonLevel: some View {
        let levelColor: Color = motionTracker.isHorizonLevel ? emerald : .white.opacity(0.42)
        return ZStack {
            // Fixed left/right reference ticks
            HStack(spacing: 84) {
                Capsule()
                    .fill(levelColor.opacity(0.7))
                    .frame(width: 14, height: 1.5)
                Capsule()
                    .fill(levelColor.opacity(0.7))
                    .frame(width: 14, height: 1.5)
            }

            // Live rotating center balance bar
            Capsule()
                .fill(levelColor)
                .frame(width: motionTracker.isHorizonLevel ? 74 : 58, height: motionTracker.isHorizonLevel ? 2.2 : 1.5)
                .rotationEffect(.degrees(motionTracker.horizonRollDegrees))
                .animation(.interactiveSpring(response: 0.14, dampingFraction: 0.85), value: motionTracker.horizonRollDegrees)
                .animation(.snappy(duration: 0.18), value: motionTracker.isHorizonLevel)
        }
    }

    // MARK: - 60fps Visual Arrow + Target Ring + Floating Alignment Dot

    private var activeSpatialReticle: some View {
        let aligned = motionTracker.isAligned
        let direction = motionTracker.liveDirection
        let ringColor: Color = aligned ? emerald : Color("AccentColor")
        let dotTravel: CGFloat = 56.0
        let dotX = CGFloat(motionTracker.dotOffsetX) * dotTravel
        let dotY = CGFloat(motionTracker.dotOffsetY) * dotTravel

        return VStack(spacing: 14) {
            ZStack {
                // Big directional arrow positioned cleanly along the move direction
                if !aligned {
                    directionalArrowView(for: direction)
                        .offset(arrowPlacementOffset(for: direction))
                }

                // Target Ring + Radial Alignment Progress Arc
                ZStack {
                    Circle()
                        .fill(aligned ? emerald.opacity(0.18) : Color.black.opacity(0.24))
                        .frame(width: 82, height: 82)

                    Circle()
                        .strokeBorder(
                            aligned ? emerald : Color.white.opacity(0.32),
                            lineWidth: aligned ? 3.2 : 1.8
                        )
                        .frame(width: 82, height: 82)

                    if !aligned {
                        Circle()
                            .trim(from: 0, to: CGFloat(max(0.06, motionTracker.alignmentProgress)))
                            .stroke(
                                ringColor,
                                style: StrokeStyle(lineWidth: 3.0, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                            .frame(width: 82, height: 82)
                            .animation(.linear(duration: 0.08), value: motionTracker.alignmentProgress)
                    }

                    // Subtle center crosshair inside target ring
                    if !aligned {
                        Path { path in
                            path.move(to: CGPoint(x: 41 - 7, y: 41))
                            path.addLine(to: CGPoint(x: 41 + 7, y: 41))
                            path.move(to: CGPoint(x: 41, y: 41 - 7))
                            path.addLine(to: CGPoint(x: 41, y: 41 + 7))
                        }
                        .stroke(Color.white.opacity(0.45), lineWidth: 1.2)
                        .frame(width: 82, height: 82)
                    }

                    // Live 60fps Alignment Dot (glides into center and snaps emerald!)
                    if aligned {
                        VStack(spacing: 1) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 26, weight: .bold))
                                .foregroundStyle(emerald)
                        }
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                    } else if direction != .closer && direction != .back {
                        Circle()
                            .fill(Color("AccentColor"))
                            .frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                            .shadow(color: Color("AccentColor").opacity(0.7), radius: 8)
                            .offset(x: dotX, y: dotY)
                            .animation(.interactiveSpring(response: 0.12, dampingFraction: 0.82), value: dotX)
                            .animation(.interactiveSpring(response: 0.12, dampingFraction: 0.82), value: dotY)
                    } else {
                        // Step-distance icon inside ring when closer/back
                        Image(systemName: direction == .closer ? "plus.magnifyingglass" : "minus.magnifyingglass")
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(Color("AccentColor"))
                            .scaleEffect(arrowPulse ? 1.12 : 0.94)
                    }
                }
                .scaleEffect(aligned ? 1.08 : 1.0)
                .animation(.spring(response: 0.28, dampingFraction: 0.65), value: aligned)
            }
            .frame(width: 240, height: 210)

            // Crisp 2–4 Chinese char cue pill (NEVER long sentences, NEVER scores/jargon!)
            HStack(spacing: 6) {
                if aligned {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16, weight: .bold))
                }
                Text(aligned ? "拍！" : motionTracker.liveShortLabel)
                    .font(.system(size: aligned ? 19 : 17, weight: .bold, design: .rounded))
            }
            .foregroundStyle(aligned ? .black : .white)
            .padding(.horizontal, aligned ? 20 : 16)
            .padding(.vertical, 8)
            .background(
                aligned ? emerald : Color.black.opacity(0.68),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    aligned ? Color.white.opacity(0.45) : Color("AccentColor").opacity(0.7),
                    lineWidth: 1.2
                )
            )
            .shadow(color: (aligned ? emerald : Color.black).opacity(0.45), radius: 10, y: 4)
            .animation(.spring(response: 0.26, dampingFraction: 0.72), value: aligned)
            .animation(.snappy(duration: 0.18), value: motionTracker.liveShortLabel)
        }
    }

    @ViewBuilder
    private func directionalArrowView(for direction: MoveDirection) -> some View {
        let spec = arrowSpec(for: direction)
        if !spec.symbolName.isEmpty {
            Image(systemName: spec.symbolName)
                .font(.system(size: 50, weight: .bold))
                .foregroundStyle(Color("AccentColor"))
                .shadow(color: .black.opacity(0.75), radius: 8, y: 2)
                .offset(spec.shift)
        }
    }

    private func arrowSpec(for direction: MoveDirection) -> (symbolName: String, shift: CGSize) {
        let pulseShift: CGFloat = arrowPulse ? 10 : -2
        switch direction {
        case .left:
            return ("arrow.left", CGSize(width: -pulseShift, height: 0))
        case .right:
            return ("arrow.right", CGSize(width: pulseShift, height: 0))
        case .up, .tiltUp:
            return ("arrow.up", CGSize(width: 0, height: -pulseShift))
        case .down, .tiltDown:
            return ("arrow.down", CGSize(width: 0, height: pulseShift))
        case .levelLeft:
            return ("arrow.counterclockwise", CGSize(width: 0, height: -pulseShift * 0.4))
        case .levelRight:
            return ("arrow.clockwise", CGSize(width: 0, height: -pulseShift * 0.4))
        case .closer:
            return ("chevron.up.2", CGSize(width: 0, height: -pulseShift))
        case .back:
            return ("chevron.down.2", CGSize(width: 0, height: pulseShift))
        case .holdStill:
            return ("", .zero)
        }
    }

    private func arrowPlacementOffset(for direction: MoveDirection) -> CGSize {
        switch direction {
        case .left: return CGSize(width: -84, height: 0)
        case .right: return CGSize(width: 84, height: 0)
        case .up, .tiltUp, .closer, .levelLeft, .levelRight: return CGSize(width: 0, height: -76)
        case .down, .tiltDown, .back: return CGSize(width: 0, height: 76)
        case .holdStill: return .zero
        }
    }

    // MARK: - Read-Only Cinema Autopilot Dashboard Telemetry Bar

    private var cinemaAutopilotDashboard: some View {
        let barContent = HStack(spacing: 5) {
            // Live Cinema Autopilot breathing indicator
            HStack(spacing: 4) {
                Circle()
                    .fill(isHardwareLockedByAI || !recentlyAIAdjustedFields.isEmpty ? Color("AccentColor") : emerald)
                    .frame(width: 5.5, height: 5.5)
                Text("AI AUTO")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.85))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.white.opacity(0.10), in: Capsule())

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
        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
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
            .contentTransition(.numericText())
            .foregroundStyle(highlighted ? Color("AccentColor") : .white.opacity(0.78))
            .fontWeight(highlighted ? .bold : .medium)
            .scaleEffect(highlighted ? 1.06 : 1.0)
    }

    private var dot: some View {
        Text("·")
            .foregroundStyle(.white.opacity(0.32))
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
