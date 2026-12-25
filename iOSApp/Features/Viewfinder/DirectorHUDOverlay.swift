import LuminaCore
import SwiftUI

/// V2.4 Visible AI Thinking + Subject Alignment + Zero-Lag Gravity-Rotated HUD Overlay:
///
/// 1. **Zero 60Hz Parent Subscription**:
///    - Holds `motionTracker` as a plain non-observed reference and observes ONLY 0Hz-idle `DeviceOrientationModel`.
///    - All 20–60Hz motion HUD updates live strictly inside `MotionGuidanceCenterLeafView`.
/// 2. **Unmistakable AI Thinking State (Never Looks Frozen!)**:
///    - Top-center high-contrast status pill (`AI 正在看画面…` / `正在围绕「...」分析…` / `网络稍慢，AI 思考中…` + `取消`)
///      AND subtle breathing `2pt` amber glow border around the viewfinder frame while AI is analyzing or verifying!
/// 3. **Subject Lock Badge & Thumb-Friendly Disambiguation Strip**:
///    - Displays calm top badge `🎯 拍：<subject> ✕` when a subject is confirmed/locked.
///    - Displays thumb-friendly bottom `想拍哪个？` candidate strip + `◎ 自己圈` button right above `[ ● AI ]`
///      whenever `pendingCandidates` is non-empty.
/// 4. **Portrait-Lock-Immune Virtual Gravity-Rotated HUD Frame**:
///    - Swaps virtual canvas dimensions (`W×H` <-> `H×W`) and rotates by `orientationModel.rotationAngleDegrees`
///      (`0° / +90° / -90°`) so every pill, arrow, reticle, horizon bar, and telemetry strip stays upright!
@MainActor
public struct DirectorHUDOverlay: View {
    public let motionTracker: MotionGuidanceTracker
    @ObservedObject public var orientationModel: DeviceOrientationModel
    public let telemetry: CameraTelemetry
    public let activeHardwarePlan: SolvedHardwarePlan?
    public let recentlyAIAdjustedFields: Set<TelemetryHighlightField>
    public let isHardwareLockedByAI: Bool
    public let isAnalyzing: Bool
    public let isSlowNetworkAnalyzing: Bool
    public let isAEAFUserLocked: Bool
    public let countdownRemaining: Int?
    public let thermalWarning: String?
    public let isProMode: Bool
    public let hideCenterGuidance: Bool
    public let activeSubjectLabel: String?
    public let hasLockedSubjectSelection: Bool
    public let pendingCandidates: [SubjectCandidate]
    public let isSubjectSelectionMode: Bool
    public let isCinemaLookActive: Bool
    public let cinemaLookCaption: String?
    public let cinemaWhisperText: String?
    public let activeOpticalIntent: OpticalIntent?
    public let onDismissGuidance: (() -> Void)?
    public let onCancelAnalyzing: (() -> Void)?
    public let onUnlockAEAF: (() -> Void)?
    public let onCancelCountdown: (() -> Void)?
    public let onClearLockedSubject: (() -> Void)?
    public let onDismissCandidates: (() -> Void)?
    public let onSelectCandidate: ((SubjectCandidate) -> Void)?
    public let onEnterLassoMode: (() -> Void)?
    public let onResetCinemaLook: (() -> Void)?
    public let onTapTelemetryBar: (() -> Void)?

    @State private var thinkingBorderPulse: Bool = false

    private let emerald = Color(red: 0.28, green: 0.90, blue: 0.56)

    public init(
        motionTracker: MotionGuidanceTracker,
        orientationModel: DeviceOrientationModel? = nil,
        telemetry: CameraTelemetry,
        activeHardwarePlan: SolvedHardwarePlan?,
        recentlyAIAdjustedFields: Set<TelemetryHighlightField> = [],
        isHardwareLockedByAI: Bool,
        isAnalyzing: Bool,
        isSlowNetworkAnalyzing: Bool = false,
        isAEAFUserLocked: Bool = false,
        countdownRemaining: Int? = nil,
        thermalWarning: String? = nil,
        isProMode: Bool = false,
        hideCenterGuidance: Bool = false,
        activeSubjectLabel: String? = nil,
        hasLockedSubjectSelection: Bool = false,
        pendingCandidates: [SubjectCandidate] = [],
        isSubjectSelectionMode: Bool = false,
        isCinemaLookActive: Bool = false,
        cinemaLookCaption: String? = nil,
        cinemaWhisperText: String? = nil,
        activeOpticalIntent: OpticalIntent? = nil,
        onDismissGuidance: (() -> Void)? = nil,
        onCancelAnalyzing: (() -> Void)? = nil,
        onUnlockAEAF: (() -> Void)? = nil,
        onCancelCountdown: (() -> Void)? = nil,
        onClearLockedSubject: (() -> Void)? = nil,
        onDismissCandidates: (() -> Void)? = nil,
        onSelectCandidate: ((SubjectCandidate) -> Void)? = nil,
        onEnterLassoMode: (() -> Void)? = nil,
        onResetCinemaLook: (() -> Void)? = nil,
        onTapTelemetryBar: (() -> Void)? = nil
    ) {
        self.motionTracker = motionTracker
        self.orientationModel = orientationModel ?? motionTracker.orientationModel
        self.telemetry = telemetry
        self.activeHardwarePlan = activeHardwarePlan
        self.recentlyAIAdjustedFields = recentlyAIAdjustedFields
        self.isHardwareLockedByAI = isHardwareLockedByAI
        self.isAnalyzing = isAnalyzing
        self.isSlowNetworkAnalyzing = isSlowNetworkAnalyzing
        self.isAEAFUserLocked = isAEAFUserLocked
        self.countdownRemaining = countdownRemaining
        self.thermalWarning = thermalWarning
        self.isProMode = isProMode
        self.hideCenterGuidance = hideCenterGuidance
        self.activeSubjectLabel = activeSubjectLabel
        self.hasLockedSubjectSelection = hasLockedSubjectSelection
        self.pendingCandidates = pendingCandidates
        self.isSubjectSelectionMode = isSubjectSelectionMode
        self.isCinemaLookActive = isCinemaLookActive
        self.cinemaLookCaption = cinemaLookCaption
        self.cinemaWhisperText = cinemaWhisperText
        self.activeOpticalIntent = activeOpticalIntent
        self.onDismissGuidance = onDismissGuidance
        self.onCancelAnalyzing = onCancelAnalyzing
        self.onUnlockAEAF = onUnlockAEAF
        self.onCancelCountdown = onCancelCountdown
        self.onClearLockedSubject = onClearLockedSubject
        self.onDismissCandidates = onDismissCandidates
        self.onSelectCandidate = onSelectCandidate
        self.onEnterLassoMode = onEnterLassoMode
        self.onResetCinemaLook = onResetCinemaLook
        self.onTapTelemetryBar = onTapTelemetryBar
    }

    public var body: some View {
        GeometryReader { geo in
            let isRotatedLandscape = orientationModel.physicalOrientation != .portrait
            let hudWidth = isRotatedLandscape ? geo.size.height : geo.size.width
            let hudHeight = isRotatedLandscape ? geo.size.width : geo.size.height
            let suppressGuidance = hideCenterGuidance
                || isAnalyzing
                || countdownRemaining != nil
                || isSubjectSelectionMode
                || !pendingCandidates.isEmpty

            ZStack {
                // 0. Breathing 2pt amber glow border while AI is analyzing (unmistakable live thinking cue!)
                if isAnalyzing && !isSubjectSelectionMode {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(
                            Color("AccentColor").opacity(thinkingBorderPulse ? 0.85 : 0.28),
                            lineWidth: 2.2
                        )
                        .shadow(color: Color("AccentColor").opacity(thinkingBorderPulse ? 0.50 : 0.15), radius: 8)
                        .allowsHitTesting(false)
                        .onAppear {
                            thinkingBorderPulse = false
                            withAnimation(.easeInOut(duration: 0.78).repeatForever(autoreverses: true)) {
                                thinkingBorderPulse = true
                            }
                        }
                        .onDisappear {
                            thinkingBorderPulse = false
                        }
                }

                // 1. Isolated 20–60Hz Motion Leaf View (ONLY this leaf observes MotionGuidanceTracker!)
                MotionGuidanceCenterLeafView(
                    motionTracker: motionTracker,
                    isCompactLandscape: isRotatedLandscape,
                    hideCenterGuidance: suppressGuidance,
                    activeSubjectLabel: activeSubjectLabel,
                    onDismissGuidance: onDismissGuidance
                )

                // 2. Rotated Countdown Numeral (upright in Portrait & Landscape!)
                if let remaining = countdownRemaining {
                    VStack(spacing: 12) {
                        Text("\(remaining)")
                            .font(.system(size: 86, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.78), radius: 10)
                        if let onCancelCountdown {
                            Button(action: onCancelCountdown) {
                                Text("点击取消")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(.black.opacity(0.74), in: Capsule())
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
                }

                // 3. Top Status Pills & Bottom Disambiguation / Telemetry Chrome
                VStack(spacing: 8) {
                    // Top-Center Prominent AI Thinking Pill (ALWAYS unmistakable while analyzing!)
                    if isAnalyzing && !isSubjectSelectionMode && countdownRemaining == nil {
                        analyzingTopStatusPill
                            .transition(.move(edge: .top).combined(with: .opacity))
                    } else if !isSubjectSelectionMode,
                              pendingCandidates.isEmpty,
                              let displaySubject = (activeSubjectLabel?.isEmpty == false ? activeSubjectLabel : (hasLockedSubjectSelection ? "已圈选主角" : nil)) {
                        lockedSubjectTopPill(displaySubject)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    if isAEAFUserLocked, let onUnlockAEAF, !isSubjectSelectionMode {
                        Button(action: onUnlockAEAF) {
                            HStack(spacing: 6) {
                                Image(systemName: "lock.fill")
                                    .font(.caption2.weight(.bold))
                                Text("AE/AF 锁定 · 点按解锁")
                                    .font(.caption.weight(.bold))
                            }
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color("AccentColor"), in: Capsule())
                            .frame(minHeight: 40)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    if let thermalWarning, !thermalWarning.isEmpty, !isSubjectSelectionMode {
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

                    // V3.0 Fleeting Poetic Cinema Autopilot + Optical Intent Whisper (auto-fades in 2.2s!)
                    if !isSubjectSelectionMode,
                       pendingCandidates.isEmpty,
                       countdownRemaining == nil,
                       let whisper = cinemaWhisperText,
                       !whisper.isEmpty {
                        cinemaWhisperPill(whisper)
                            .allowsHitTesting(false)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }

                    // Thumb-Friendly Bottom Disambiguation Strip (when scene is ambiguous!)
                    if !pendingCandidates.isEmpty && !isAnalyzing && !isSubjectSelectionMode && countdownRemaining == nil {
                        candidateDisambiguationStrip
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    // V3.0 Calm 1-Tap Reset Pill (`✨ 入戏 ✕`) beside/above telemetry bar when AI cinema look is live
                    if isCinemaLookActive,
                       !isSubjectSelectionMode,
                       pendingCandidates.isEmpty,
                       !isAnalyzing,
                       countdownRemaining == nil,
                       let onResetCinemaLook {
                        cinemaActiveResetRow(onReset: onResetCinemaLook)
                            .transition(.opacity)
                    }

                    if !isSubjectSelectionMode {
                        cinemaAutopilotDashboard
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
            .frame(width: hudWidth, height: hudHeight)
            .rotationEffect(.degrees(orientationModel.rotationAngleDegrees))
            .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
            .position(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
        }
    }

    // MARK: - Top AI Thinking Pill & Locked Subject Pill

    private var analyzingTopStatusPill: some View {
        let labelText: String = {
            if isSlowNetworkAnalyzing {
                return "网络稍慢，AI 思考中…"
            }
            if let subject = activeSubjectLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !subject.isEmpty {
                return "正在围绕「\(subject)」分析…"
            }
            if hasLockedSubjectSelection {
                return "正在分析圈选主角…"
            }
            return "AI 正在看画面…"
        }()

        return HStack(spacing: 8) {
            ProgressView()
                .progressViewStyle(.circular)
                .tint(Color("AccentColor"))
                .scaleEffect(0.78)

            Circle()
                .fill(Color("AccentColor"))
                .frame(width: 6, height: 6)
                .opacity(thinkingBorderPulse ? 1.0 : 0.35)

            Text(labelText)
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            if let onCancelAnalyzing {
                Button(action: onCancelAnalyzing) {
                    Text("取消")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color("AccentColor"), in: Capsule())
                        .frame(minWidth: 44, minHeight: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消 AI 分析")
            }
        }
        .padding(.leading, 13)
        .padding(.trailing, onCancelAnalyzing != nil ? 4 : 14)
        .padding(.vertical, onCancelAnalyzing != nil ? 2 : 8)
        .background(.black.opacity(0.84), in: Capsule())
        .overlay(Capsule().strokeBorder(Color("AccentColor").opacity(0.82), lineWidth: 1.1))
        .shadow(color: .black.opacity(0.60), radius: 8, y: 2)
    }

    private func lockedSubjectTopPill(_ subject: String) -> some View {
        HStack(spacing: 6) {
            Text("🎯 拍：\(subject)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(1)

            if let onClearLockedSubject {
                Button(action: onClearLockedSubject) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.82))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.16), in: Circle())
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消锁定主角")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, onClearLockedSubject != nil ? 2 : 12)
        .padding(.vertical, onClearLockedSubject != nil ? 1 : 6)
        .background(.black.opacity(0.76), in: Capsule())
        .overlay(Capsule().strokeBorder(Color("AccentColor").opacity(0.65), lineWidth: 0.9))
        .shadow(color: .black.opacity(0.50), radius: 6, y: 2)
    }

    // MARK: - Thumb-Friendly Bottom Disambiguation Strip

    private var candidateDisambiguationStrip: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color("AccentColor"))
                Text("想拍哪个？点画面标签或选一个")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let onDismissCandidates {
                    Button(action: onDismissCandidates) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white.opacity(0.82))
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.16), in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭主角选择")
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, onDismissCandidates != nil ? 2 : 12)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(pendingCandidates) { candidate in
                        Button {
                            onSelectCandidate?(candidate)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(candidate.name)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                if !candidate.hint.isEmpty {
                                    Text(candidate.hint)
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.72))
                                        .lineLimit(1)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .frame(minHeight: 44)
                            .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color("AccentColor").opacity(0.70), lineWidth: 1.0)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    if let onEnterLassoMode {
                        Button(action: onEnterLassoMode) {
                            HStack(spacing: 4) {
                                Image(systemName: "scope")
                                    .font(.caption.weight(.bold))
                                Text("自己圈")
                                    .font(.caption.weight(.bold))
                            }
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .background(Color("AccentColor"), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("自己在画面上圈选主角")
                    }
                }
                .padding(.horizontal, 10)
            }
        }
        .padding(.top, onDismissCandidates != nil ? 2 : 9)
        .padding(.bottom, 9)
        .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color("AccentColor").opacity(0.55), lineWidth: 0.9)
        )
        .shadow(color: .black.opacity(0.55), radius: 8, y: 2)
    }

    // MARK: - V3.0 Cinema Autopilot Whisper & 1-Tap Reset Pill

    private func cinemaWhisperPill(_ whisper: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "film.stack")
                .font(.caption2.weight(.bold))
                .foregroundStyle(Color("AccentColor"))
            Text(whisper)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            if let intent = activeOpticalIntent {
                Text("· \(intent.displayLabel)")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color("AccentColor"))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.black.opacity(0.76), in: Capsule())
        .overlay(Capsule().strokeBorder(Color("AccentColor").opacity(0.65), lineWidth: 0.9))
        .shadow(color: .black.opacity(0.55), radius: 6, y: 2)
    }

    private func cinemaActiveResetRow(onReset: @escaping () -> Void) -> some View {
        let shortTag: String = {
            if let caption = cinemaLookCaption?.trimmingCharacters(in: .whitespacesAndNewlines), !caption.isEmpty {
                return String(caption.prefix(8))
            }
            return "入戏"
        }()

        return HStack(spacing: 6) {
            if let intent = activeOpticalIntent {
                Text(intent.displayLabel)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color("AccentColor"))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.68), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color("AccentColor").opacity(0.45), lineWidth: 0.7))
                    .allowsHitTesting(false)
            }

            Button(action: onReset) {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color("AccentColor"))
                    Text(shortTag)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.82))
                        .frame(width: 18, height: 18)
                        .background(Color.white.opacity(0.16), in: Circle())
                }
                .padding(.leading, 9)
                .padding(.trailing, 5)
                .padding(.vertical, 4)
                .background(.black.opacity(0.74), in: Capsule())
                .overlay(Capsule().strokeBorder(Color("AccentColor").opacity(0.62), lineWidth: 0.85))
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("退出电影入戏，恢复原图")
        }
    }

    // MARK: - Single-Line Cinema Autopilot Dashboard Telemetry Bar

    private var cinemaAutopilotDashboard: some View {
        let isGlowing = isCinemaLookActive || isHardwareLockedByAI || !recentlyAIAdjustedFields.isEmpty
        let barContent = HStack(spacing: 4) {
            HStack(spacing: 3) {
                Circle()
                    .fill(isGlowing ? Color("AccentColor") : emerald)
                    .frame(width: 5, height: 5)
                Text("AI")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(isCinemaLookActive ? Color("AccentColor") : .white.opacity(0.92))
                    .lineLimit(1)
            }
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .background(
                isCinemaLookActive ? Color("AccentColor").opacity(0.18) : Color.white.opacity(0.12),
                in: Capsule()
            )

            telemetrySegment("\(telemetry.equivalentFocalLengthMM)mm", highlighted: recentlyAIAdjustedFields.contains(.zoom))
            dot
            telemetrySegment(formattedAperture, highlighted: recentlyAIAdjustedFields.contains(.aperture) || (isCinemaLookActive && activeOpticalIntent != nil))
            dot
            telemetrySegment(telemetry.formattedShutterSpeed, highlighted: recentlyAIAdjustedFields.contains(.shutter))
            dot
            telemetrySegment("ISO \(Int(telemetry.iso.rounded()))", highlighted: recentlyAIAdjustedFields.contains(.iso))
            dot
            telemetrySegment("\(Int((telemetry.kelvin / 50.0).rounded() * 50))K", highlighted: recentlyAIAdjustedFields.contains(.kelvin) || isCinemaLookActive)
            dot
            telemetrySegment(formattedEV, highlighted: recentlyAIAdjustedFields.contains(.evBias) || isCinemaLookActive)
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
                isGlowing ? Color("AccentColor").opacity(0.68) : Color.white.opacity(0.16),
                lineWidth: isCinemaLookActive ? 0.95 : 0.75
            )
        )
        .shadow(color: isCinemaLookActive ? Color("AccentColor").opacity(0.26) : .clear, radius: 7)
        .animation(.easeInOut(duration: 0.25), value: recentlyAIAdjustedFields)
        .animation(.easeInOut(duration: 0.35), value: isCinemaLookActive)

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

// MARK: - Isolated 20–60Hz Motion HUD Leaf (Zero Parent ViewfinderScreen Re-Evaluations!)

@MainActor
private struct MotionGuidanceCenterLeafView: View {
    @ObservedObject var motionTracker: MotionGuidanceTracker
    let isCompactLandscape: Bool
    let hideCenterGuidance: Bool
    let activeSubjectLabel: String?
    let onDismissGuidance: (() -> Void)?

    @State private var arrowPulse: Bool = false
    @State private var alignedCenterDimmed: Bool = false
    @State private var alignFadeTask: Task<Void, Never>?

    private let emerald = Color(red: 0.28, green: 0.90, blue: 0.56)

    var body: some View {
        let state = motionTracker.alignmentState
        let isVerifying = motionTracker.isAwaitingVerification

        ZStack {
            // Subtle breathing amber frame glow while AI is verifying the aligned frame!
            if !hideCenterGuidance && isVerifying {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(
                        Color("AccentColor").opacity(arrowPulse ? 0.85 : 0.28),
                        lineWidth: 2.2
                    )
                    .shadow(color: Color("AccentColor").opacity(arrowPulse ? 0.48 : 0.14), radius: 8)
                    .allowsHitTesting(false)
            }

            // 1. Subtle Offline Horizon Level (already EMA-smoothed — ZERO 60Hz spring transaction spam!)
            if !hideCenterGuidance && !state.hasActiveGuidance && !isVerifying && motionTracker.isWithinHorizonIndicatorRange {
                offlineHorizonLevel
                    .allowsHitTesting(false)
            }

            // 2. Active Visual Guidance Center (arrows, reticle, level, zoom, verifying, or emerald lock-in)
            if !hideCenterGuidance && ((state.hasActiveGuidance && state.visualStyle != .none) || isVerifying) {
                activeGuidanceView(state: state, isVerifying: isVerifying)
                    .padding(.bottom, isCompactLandscape ? 22 : 28)
            }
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
                .rotationEffect(.degrees(-motionTracker.horizonRollDegrees))
        }
        .shadow(color: .black.opacity(0.82), radius: 2.5)
    }

    private func activeGuidanceView(state: GuidanceAlignmentState, isVerifying: Bool) -> some View {
        VStack(spacing: isCompactLandscape ? 8 : 12) {
            guidanceVisualCenter(state: state, isVerifying: isVerifying)
                .frame(
                    width: isCompactLandscape ? 210 : 256,
                    height: isCompactLandscape ? 158 : 204
                )
                .allowsHitTesting(false)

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
                .rotationEffect(.degrees(-motionTracker.horizonRollDegrees))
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
                .fill(Color.black.opacity(0.62))
                .frame(width: 72, height: 72)
            Circle()
                .strokeBorder(Color("AccentColor").opacity(arrowPulse ? 0.96 : 0.45), lineWidth: 2.4)
                .frame(width: 72, height: 72)
                .scaleEffect(arrowPulse ? 1.06 : 0.97)
            ProgressView()
                .progressViewStyle(.circular)
                .tint(Color("AccentColor"))
                .scaleEffect(0.98)
        }
    }

    private var alignedGuidanceView: some View {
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
        let rawReason = motionTracker.liveReasonShort?.trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle: String? = {
            guard !isVerifying else { return nil }
            let cleanSubject = activeSubjectLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let reason = rawReason, !reason.isEmpty {
                if let subject = cleanSubject, !subject.isEmpty, !reason.contains(subject) {
                    return "拍「\(subject)」· \(reason)"
                }
                return reason
            }
            if let subject = cleanSubject, !subject.isEmpty {
                return "主角：\(subject)"
            }
            return nil
        }()

        return HStack(spacing: 8) {
            if isVerifying {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(Color("AccentColor"))
                    .scaleEffect(0.72)
            } else if aligned {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16, weight: .bold))
            }

            VStack(alignment: .leading, spacing: 1.5) {
                Text(isVerifying ? "AI 正在复检新画面…" : (aligned ? "拍！" : state.liveShortLabel))
                    .font(.system(size: aligned ? 17 : 15.5, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(aligned ? .black.opacity(0.75) : .white.opacity(0.84))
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
        .padding(.vertical, onDismissGuidance != nil ? 1 : (subtitle != nil ? 7 : 8))
        .frame(maxWidth: 290)
        .background(
            aligned ? emerald : Color.black.opacity(0.82),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(
                aligned ? Color.white.opacity(0.45) : Color("AccentColor").opacity(0.78),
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
}
