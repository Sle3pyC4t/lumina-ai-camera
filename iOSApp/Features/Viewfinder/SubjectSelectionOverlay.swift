import LuminaCore
import SwiftUI

/// V2.4 Interactive Subject Alignment Overlay:
///
/// 1. **Freehand Lasso & Tap Drawing Canvas** (`isSelectionMode == true`):
///    - Lets the user tap an object OR draw a freehand amber circle around anything in the viewfinder.
///    - Strictly gated on `isSelectionMode == true` so normal tap-to-focus, pinch zoom, and vertical EV drag
///      never experience gesture competition.
///    - Uses `@GestureState` so system interruptions can never freeze the drawing canvas.
///    - Converts portrait screen coordinates -> portrait normalized image coordinates (via `MetalPreviewRenderer`)
///      -> upright physical-orientation coordinates (via `MotionMath.portraitNormalizedRectToUpright`), matching
///      `GradingEngine.orientPortraitFrameForAI` + `GradingEngine.annotateSubjectSelection` pixel-for-pixel!
/// 2. **Interactive Candidate Pins (`subjectStatus == .ambiguous`)**:
///    - Renders crisp amber corner brackets + gravity-rotated clickable pill tags right over each visible object
///      proposed by DeepSeek Vision.
/// 3. **Transient Confirmation Brackets (`subjectStatus == .clear`)**:
///    - Briefly flashes golden corner brackets + `🎯 <name>` for `1.5s` whenever a subject is newly confirmed/locked,
///      then fades out completely so composition stays 100% unobstructed.
@MainActor
public struct SubjectSelectionOverlay: View {
    public let previewRenderer: MetalPreviewRenderer
    @ObservedObject public var orientationModel: DeviceOrientationModel
    public let isSelectionMode: Bool
    public let candidates: [SubjectCandidate]
    public let confirmedSubjectBox: NormalizedRect?
    public let confirmedSubjectName: String?
    public let confirmedFlashToken: UUID
    public let onSelectCandidate: (SubjectCandidate) -> Void
    public let onCompleteUserSelection: (UserSubjectSelection) -> Void
    public let onCancelSelectionMode: () -> Void

    @GestureState private var isDraggingLasso: Bool = false
    @State private var lassoPoints: [CGPoint] = []
    @State private var handledNormalDragEnd: Bool = false
    @State private var showConfirmedBrackets: Bool = false
    @State private var confirmFadeTask: Task<Void, Never>?

    public init(
        previewRenderer: MetalPreviewRenderer,
        orientationModel: DeviceOrientationModel,
        isSelectionMode: Bool,
        candidates: [SubjectCandidate],
        confirmedSubjectBox: NormalizedRect?,
        confirmedSubjectName: String?,
        confirmedFlashToken: UUID,
        onSelectCandidate: @escaping (SubjectCandidate) -> Void,
        onCompleteUserSelection: @escaping (UserSubjectSelection) -> Void,
        onCancelSelectionMode: @escaping () -> Void
    ) {
        self.previewRenderer = previewRenderer
        self.orientationModel = orientationModel
        self.isSelectionMode = isSelectionMode
        self.candidates = candidates
        self.confirmedSubjectBox = confirmedSubjectBox
        self.confirmedSubjectName = confirmedSubjectName
        self.confirmedFlashToken = confirmedFlashToken
        self.onSelectCandidate = onSelectCandidate
        self.onCompleteUserSelection = onCompleteUserSelection
        self.onCancelSelectionMode = onCancelSelectionMode
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack {
                // 1. Transient 1.5s Confirmation Corner Brackets (non-interactive, auto-fades cleanly!)
                if !isSelectionMode,
                   candidates.isEmpty,
                   showConfirmedBrackets,
                   let box = confirmedSubjectBox {
                    confirmedSubjectBoxView(uprightBox: box, name: confirmedSubjectName, in: geo.size)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }

                // 2. Clickable Candidate Pins & Corner Brackets (when scene is ambiguous!)
                if !isSelectionMode && !candidates.isEmpty {
                    ForEach(candidates) { candidate in
                        candidateOverlayView(candidate, in: geo.size)
                    }
                    .transition(.opacity)
                }

                // 3. Freehand Lasso & Tap Drawing Canvas (mounted ONLY in selection mode!)
                if isSelectionMode {
                    lassoDrawingLayer(in: geo.size)
                        .transition(.opacity)
                }
            }
        }
        .onChange(of: confirmedFlashToken) { _, _ in
            triggerConfirmedBracketFlash()
        }
        .onChange(of: isSelectionMode) { _, active in
            if !active {
                lassoPoints = []
            }
        }
        .onDisappear {
            confirmFadeTask?.cancel()
            confirmFadeTask = nil
            lassoPoints = []
        }
    }

    // MARK: - 1. Transient Confirmation Corner Brackets

    private func confirmedSubjectBoxView(uprightBox: NormalizedRect, name: String?, in viewSize: CGSize) -> some View {
        let rect = clampedViewRect(forUprightBox: uprightBox, in: viewSize)
        return ZStack {
            CornerBracketShape(cornerLength: min(18, min(rect.width, rect.height) * 0.28))
                .stroke(Color.black.opacity(0.68), style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)

            CornerBracketShape(cornerLength: min(18, min(rect.width, rect.height) * 0.28))
                .stroke(Color("AccentColor"), style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)

            if let name, !name.isEmpty {
                let badgePos: CGPoint = {
                    switch orientationModel.physicalOrientation {
                    case .portrait:
                        return CGPoint(
                            x: min(max(rect.midX, 56), max(56, viewSize.width - 56)),
                            y: max(28, rect.minY - 16)
                        )
                    case .landscapeRight:
                        return CGPoint(
                            x: min(max(rect.maxX + 16, 28), max(28, viewSize.width - 28)),
                            y: min(max(rect.midY, 56), max(56, viewSize.height - 56))
                        )
                    case .landscapeLeft:
                        return CGPoint(
                            x: min(max(rect.minX - 16, 28), max(28, viewSize.width - 28)),
                            y: min(max(rect.midY, 56), max(56, viewSize.height - 56))
                        )
                    }
                }()
                Text("🎯 \(name)")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(.black)
                    .lineLimit(1)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color("AccentColor"), in: Capsule())
                    .shadow(color: .black.opacity(0.55), radius: 5, y: 2)
                    .rotationEffect(.degrees(orientationModel.rotationAngleDegrees))
                    .position(badgePos)
            }
        }
    }

    // MARK: - 2. Interactive Candidate Pin + Corner Brackets

    private func candidateOverlayView(_ candidate: SubjectCandidate, in viewSize: CGSize) -> some View {
        let rect = clampedViewRect(forUprightBox: candidate.box, in: viewSize)
        // Keep candidate pins clear of the bottom disambiguation strip + telemetry bar in ALL 3 orientations!
        let (labelX, labelY): (CGFloat, CGFloat) = {
            switch orientationModel.physicalOrientation {
            case .portrait:
                let maxY = max(56, viewSize.height - 156)
                return (
                    min(max(rect.midX, 64), max(64, viewSize.width - 64)),
                    min(max(rect.midY, 44), maxY)
                )
            case .landscapeRight:
                // +90° CW HUD: bottom disambiguation strip sits along portrait LEFT edge (x near 0)
                let minX = min(156, max(64, viewSize.width - 64))
                return (
                    min(max(rect.midX, minX), max(minX, viewSize.width - 44)),
                    min(max(rect.midY, 64), max(64, viewSize.height - 64))
                )
            case .landscapeLeft:
                // -90° CCW HUD: bottom disambiguation strip sits along portrait RIGHT edge (x near width)
                let maxX = max(44, viewSize.width - 156)
                return (
                    min(max(rect.midX, 44), maxX),
                    min(max(rect.midY, 64), max(64, viewSize.height - 64))
                )
            }
        }()

        return ZStack {
            CornerBracketShape(cornerLength: min(16, min(rect.width, rect.height) * 0.28))
                .stroke(Color.black.opacity(0.65), style: StrokeStyle(lineWidth: 4.0, lineCap: .round, lineJoin: .round))
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)

            CornerBracketShape(cornerLength: min(16, min(rect.width, rect.height) * 0.28))
                .stroke(Color("AccentColor").opacity(0.92), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)

            Button {
                onSelectCandidate(candidate)
            } label: {
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color("AccentColor"))
                        .frame(width: 6, height: 6)
                    Text(candidate.name)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(.black.opacity(0.78), in: Capsule())
                .overlay(Capsule().strokeBorder(Color("AccentColor").opacity(0.90), lineWidth: 1.2))
                .shadow(color: .black.opacity(0.60), radius: 6, y: 2)
                .rotationEffect(.degrees(orientationModel.rotationAngleDegrees))
                .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .position(x: labelX, y: labelY)
            .accessibilityLabel("选择主角：\(candidate.name)")
        }
    }

    // MARK: - 3. Freehand Lasso & Tap Drawing Layer

    private func lassoDrawingLayer(in viewSize: CGSize) -> some View {
        let isRotatedLandscape = orientationModel.physicalOrientation != .portrait
        let bannerW = isRotatedLandscape ? viewSize.height : viewSize.width
        let bannerH = isRotatedLandscape ? viewSize.width : viewSize.height

        return ZStack {
            // Subtle dark scrim capturing single-finger tap or freehand lasso drag
            Color.black.opacity(0.24)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .updating($isDraggingLasso) { _, state, _ in
                            state = true
                        }
                        .onChanged { value in
                            if lassoPoints.isEmpty {
                                lassoPoints = [value.startLocation]
                            }
                            if let last = lassoPoints.last {
                                if hypot(value.location.x - last.x, value.location.y - last.y) >= 3.0 {
                                    lassoPoints.append(value.location)
                                }
                            }
                        }
                        .onEnded { value in
                            handledNormalDragEnd = true
                            var pts = lassoPoints
                            if pts.isEmpty {
                                pts = [value.startLocation]
                            }
                            pts.append(value.location)
                            lassoPoints = []
                            finalizeUserDrawing(points: pts, in: viewSize)
                        }
                )
                .onChange(of: isDraggingLasso) { _, dragging in
                    if dragging {
                        handledNormalDragEnd = false
                    } else if !handledNormalDragEnd {
                        // System interrupted the gesture — clean up cleanly!
                        lassoPoints = []
                    }
                }

            // Glowing freehand amber-gold stroke while user is drawing
            if lassoPoints.count >= 2 {
                let path = Path { p in
                    p.move(to: lassoPoints[0])
                    for pt in lassoPoints.dropFirst() {
                        p.addLine(to: pt)
                    }
                }

                path
                    .fill(Color("AccentColor").opacity(0.12))
                    .allowsHitTesting(false)

                path
                    .stroke(Color.black.opacity(0.55), style: StrokeStyle(lineWidth: 6.0, lineCap: .round, lineJoin: .round))
                    .allowsHitTesting(false)

                path
                    .stroke(Color("AccentColor"), style: StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round))
                    .shadow(color: Color("AccentColor").opacity(0.85), radius: 8)
                    .allowsHitTesting(false)
            }

            // Gravity-rotated top instruction banner (upright in both Portrait & Landscape!)
            VStack {
                HStack(spacing: 10) {
                    Image(systemName: "lasso.badge.sparkles")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color("AccentColor"))
                    Text("点一下或画个圈，告诉 AI 想拍什么")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 2)
                    Button(action: onCancelSelectionMode) {
                        Text("取消")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color("AccentColor"), in: Capsule())
                            .frame(minWidth: 44, minHeight: 38)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("取消圈选主角")
                }
                .padding(.leading, 14)
                .padding(.trailing, 6)
                .padding(.vertical, 4)
                .background(.black.opacity(0.86), in: Capsule())
                .overlay(Capsule().strokeBorder(Color("AccentColor").opacity(0.75), lineWidth: 1.0))
                .shadow(color: .black.opacity(0.60), radius: 8, y: 2)
                .padding(.horizontal, 12)
                .padding(.top, 12)

                Spacer()
            }
            .frame(width: bannerW, height: bannerH)
            .rotationEffect(.degrees(orientationModel.rotationAngleDegrees))
            .animation(.easeInOut(duration: 0.22), value: orientationModel.physicalOrientation)
            .position(x: viewSize.width * 0.5, y: viewSize.height * 0.5)
        }
    }

    // MARK: - Coordinate Conversion & Helpers

    private func finalizeUserDrawing(points: [CGPoint], in viewSize: CGSize) {
        guard !points.isEmpty, viewSize.width > 0, viewSize.height > 0 else { return }

        var minX = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude

        for pt in points {
            minX = min(minX, pt.x)
            maxX = max(maxX, pt.x)
            minY = min(minY, pt.y)
            maxY = max(maxY, pt.y)
        }

        let extent = max(maxX - minX, maxY - minY)
        let orientation = orientationModel.physicalOrientation

        if extent >= 28.0 {
            let p1 = previewRenderer.viewPointToNormalizedImagePoint(CGPoint(x: minX, y: minY), in: viewSize)
            let p2 = previewRenderer.viewPointToNormalizedImagePoint(CGPoint(x: maxX, y: maxY), in: viewSize)
            let portraitRect = NormalizedRect(
                x: min(Double(p1.x), Double(p2.x)),
                y: min(Double(p1.y), Double(p2.y)),
                w: max(abs(Double(p2.x - p1.x)), 0.08),
                h: max(abs(Double(p2.y - p1.y)), 0.08)
            ).clamped()

            let uprightRect = MotionMath.portraitNormalizedRectToUpright(portraitRect, orientation: orientation).clamped()
            let selection = UserSubjectSelection(
                name: nil,
                normalizedBox: uprightRect,
                normalizedPoint: uprightRect.center,
                mode: .freehandLasso
            ).clamped()
            onCompleteUserSelection(selection)
        } else {
            let tapPoint = points.last ?? points[0]
            let portraitCG = previewRenderer.viewPointToNormalizedImagePoint(tapPoint, in: viewSize)
            let portraitPt = NormalizedPoint(x: Double(portraitCG.x), y: Double(portraitCG.y)).clamped()
            let uprightPt = MotionMath.portraitNormalizedPointToUpright(portraitPt, orientation: orientation).clamped()

            let boxSize = 0.26
            let boxX = min(max(uprightPt.x - boxSize * 0.5, 0.0), 1.0 - boxSize)
            let boxY = min(max(uprightPt.y - boxSize * 0.5, 0.0), 1.0 - boxSize)
            let uprightRect = NormalizedRect(x: boxX, y: boxY, w: boxSize, h: boxSize).clamped()

            let selection = UserSubjectSelection(
                name: nil,
                normalizedBox: uprightRect,
                normalizedPoint: uprightPt,
                mode: .screenTap
            ).clamped()
            onCompleteUserSelection(selection)
        }
    }

    private func clampedViewRect(forUprightBox uprightBox: NormalizedRect, in viewSize: CGSize) -> CGRect {
        let portraitRect = MotionMath.uprightNormalizedRectToPortrait(
            uprightBox.clamped(),
            orientation: orientationModel.physicalOrientation
        )
        let cgPortrait = CGRect(
            x: portraitRect.x,
            y: portraitRect.y,
            width: portraitRect.width,
            height: portraitRect.height
        )
        let raw = previewRenderer.normalizedImageRectToViewRect(cgPortrait, in: viewSize)
        let minSide: CGFloat = 46.0
        let w = min(max(raw.width, minSide), max(minSide, viewSize.width - 16))
        let h = min(max(raw.height, minSide), max(minSide, viewSize.height - 16))
        let x = min(max(raw.midX - w * 0.5, 8), max(8, viewSize.width - w - 8))
        let y = min(max(raw.midY - h * 0.5, 8), max(8, viewSize.height - h - 8))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private func triggerConfirmedBracketFlash() {
        confirmFadeTask?.cancel()
        confirmFadeTask = nil
        guard confirmedSubjectBox != nil else {
            showConfirmedBrackets = false
            return
        }
        withAnimation(.easeOut(duration: 0.16)) {
            showConfirmedBrackets = true
        }
        confirmFadeTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.35)) {
                showConfirmedBrackets = false
            }
        }
    }
}

// MARK: - Crisp L-Shaped Corner Brackets

private struct CornerBracketShape: Shape {
    let cornerLength: CGFloat

    func path(in rect: CGRect) -> Path {
        let len = max(6, min(cornerLength, min(rect.width, rect.height) * 0.45))
        var path = Path()

        // Top-left
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + len))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + len, y: rect.minY))

        // Top-right
        path.move(to: CGPoint(x: rect.maxX - len, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + len))

        // Bottom-right
        path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - len))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - len, y: rect.maxY))

        // Bottom-left
        path.move(to: CGPoint(x: rect.minX + len, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - len))

        return path
    }
}
