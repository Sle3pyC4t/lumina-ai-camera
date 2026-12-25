import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import LuminaCore
import Metal
import MetalKit
import SwiftUI
import UIKit

/// Aspect scaling behavior for the live Metal viewfinder surface.
public enum PreviewContentMode: Equatable, Sendable {
    /// Fills the entire Metal surface edge-to-edge while preserving aspect ratio (standard camera viewfinder).
    case aspectFill
    /// Fits the entire sensor frame inside the Metal surface with letterboxing if aspect ratios differ.
    case aspectFit
}

/// Zero-copy GPU Display P3 Metal renderer consuming live `CVPixelBuffer` camera frames at 60fps
/// and rendering them through `LuminaCore.GradingEngine` directly into an `MTKView` drawable texture.
///
/// V2 Production Hardening:
/// - **P0-3 (Zero Background Metal Crashes)**: Automatically observes `UIApplication.willResignActiveNotification`
///   / `didEnterBackgroundNotification` / `didBecomeActiveNotification`, supports external `isPaused` gating
///   (for Darkroom/Burst full-screen covers), and guards `UIApplication.shared.applicationState == .active`
///   before acquiring drawables or committing command buffers.
/// - **P1-9 (Zero `CIContext` Contention)**: Owns a dedicated `CIContext(mtlCommandQueue:)` strictly for live
///   60fps viewfinder presentation so histogram analysis, thumbnail baking, and 48MP export never stall frames.
/// - **P1-6 (Exact `.aspectFill` Coordinate Mapping)**: Exposes `viewPointToNormalizedImagePoint(_:in:)` and
///   `normalizedImageRectToViewRect(_:in:)` matching the exact scale & crop offset rendered onto the drawable.
/// - **P2-9 & P2-10**: Passes `applyGeometry: false` (so `16:9` saved presets never distort portrait viewfinder)
///   and an incrementing per-frame `frameSeed` (organic animated film grain).
public final class MetalPreviewRenderer: NSObject, MTKViewDelegate, @unchecked Sendable {

    public let gradingEngine: GradingEngine
    public let metalDevice: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let previewCIContext: CIContext

    private struct RenderState {
        var latestPixelBuffer: CVPixelBuffer?
        var frameSequence: UInt64 = 0
        var lastRenderedSequence: UInt64 = 0
        var stateDirty: Bool = false
        var recipe: ColorRecipe = .identity
        var masks: SemanticMasks?
        var virtualApertureBlurRadius: Double = 0.0
        var isGradingSuspended: Bool = false
        var isMirrored: Bool = false
        var contentMode: PreviewContentMode = .aspectFill
        var lastSourceSize: CGSize = .zero
    }

    private let stateLock = NSLock()
    private var state = RenderState()
    private var currentDrawableSize: CGSize = .zero

    @MainActor private weak var attachedView: MTKView?
    @MainActor private var isAppActive: Bool = true
    @MainActor private var isExternallyPaused: Bool = false
    private var lifecycleObservers: [NSObjectProtocol] = []

    public init(gradingEngine: GradingEngine = .shared) {
        self.gradingEngine = gradingEngine
        let device = gradingEngine.mtlDevice ?? MTLCreateSystemDefaultDevice()
        self.metalDevice = device
        let queue = device?.makeCommandQueue()
        self.commandQueue = queue

        // Dedicated CIContext bound to this renderer's own MTLCommandQueue (P1-9 fix: zero contention).
        let contextOptions: [CIContextOption: Any] = [
            .workingColorSpace: gradingEngine.workingColorSpace,
            .outputColorSpace: gradingEngine.outputColorSpace,
            .cacheIntermediates: false
        ]
        if let queue = queue {
            self.previewCIContext = CIContext(mtlCommandQueue: queue, options: contextOptions)
        } else if let device = device {
            self.previewCIContext = CIContext(mtlDevice: device, options: contextOptions)
        } else {
            self.previewCIContext = gradingEngine.context
        }

        super.init()
        registerAppLifecycleObservers()
    }

    deinit {
        for token in lifecycleObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    // MARK: - App Lifecycle & Overlay Pause Control (P0-3 Fix)

    /// Externally pauses or resumes Metal rendering (e.g., while full-screen Darkroom/Burst covers are visible).
    @MainActor
    public func setExternallyPaused(_ paused: Bool) {
        isExternallyPaused = paused
        syncViewPauseState()
    }

    private func registerAppLifecycleObservers() {
        let center = NotificationCenter.default

        let resignToken = center.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isAppActive = false
                self?.syncViewPauseState()
            }
        }

        let backgroundToken = center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isAppActive = false
                self?.syncViewPauseState()
            }
        }

        let activeToken = center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isAppActive = true
                self?.markDirty()
                self?.syncViewPauseState()
            }
        }

        lifecycleObservers = [resignToken, backgroundToken, activeToken]
    }

    @MainActor
    private func syncViewPauseState() {
        let shouldPause = !isAppActive || isExternallyPaused
        attachedView?.isPaused = shouldPause
    }

    private func markDirty() {
        stateLock.lock()
        state.stateDirty = true
        stateLock.unlock()
    }

    // MARK: - Thread-Safe Frame & Parameter Updates

    /// Called directly from `camera.video.queue` at 60fps with zero CPU copies.
    public func enqueueFrame(_ pixelBuffer: CVPixelBuffer) {
        let width = CGFloat(CVPixelBufferGetWidth(pixelBuffer))
        let height = CGFloat(CVPixelBufferGetHeight(pixelBuffer))
        stateLock.lock()
        state.latestPixelBuffer = pixelBuffer
        if width > 0 && height > 0 {
            let nextSize = CGSize(width: width, height: height)
            if state.lastSourceSize != nextSize {
                state.lastSourceSize = nextSize
                state.stateDirty = true
            }
        }
        state.frameSequence &+= 1
        stateLock.unlock()
    }

    /// Updates live grading recipe applied on every rendered frame.
    public func updateRecipe(_ recipe: ColorRecipe) {
        stateLock.lock()
        if state.recipe != recipe {
            state.recipe = recipe
            state.stateDirty = true
        }
        stateLock.unlock()
    }

    /// Updates semantic masks computed asynchronously at 5fps by `VisionMaskEngine`.
    public func updateMasks(_ masks: SemanticMasks?) {
        stateLock.lock()
        state.masks = masks
        state.stateDirty = true
        stateLock.unlock()
    }

    /// Updates virtual bokeh blur radius (non-zero when fixed-aperture lenses receive shallow-DoF commands).
    public func updateVirtualApertureBlurRadius(_ radius: Double) {
        let clamped = radius.isFinite ? max(0.0, min(radius, 30.0)) : 0.0
        stateLock.lock()
        if abs(state.virtualApertureBlurRadius - clamped) > 0.05 {
            state.virtualApertureBlurRadius = clamped
            state.stateDirty = true
        }
        stateLock.unlock()
    }

    /// Suspends live grading during `.critical` thermal state so preview degrades cleanly to passthrough.
    public func updateGradingSuspended(_ suspended: Bool) {
        stateLock.lock()
        if state.isGradingSuspended != suspended {
            state.isGradingSuspended = suspended
            state.stateDirty = true
        }
        stateLock.unlock()
    }

    /// Mirrors horizontal presentation for the front-facing camera.
    public func updateMirrored(_ mirrored: Bool) {
        stateLock.lock()
        if state.isMirrored != mirrored {
            state.isMirrored = mirrored
            state.stateDirty = true
        }
        stateLock.unlock()
    }

    /// Updates aspect-fill / aspect-fit framing mode.
    public func updateContentMode(_ contentMode: PreviewContentMode) {
        stateLock.lock()
        if state.contentMode != contentMode {
            state.contentMode = contentMode
            state.stateDirty = true
        }
        stateLock.unlock()
    }

    /// Atomically updates all render parameters in one lock acquisition.
    public func updateRenderState(
        recipe: ColorRecipe,
        masks: SemanticMasks?,
        virtualApertureBlurRadius: Double,
        isGradingSuspended: Bool,
        isMirrored: Bool
    ) {
        stateLock.lock()
        state.recipe = recipe
        state.masks = masks
        state.virtualApertureBlurRadius = virtualApertureBlurRadius.isFinite
            ? max(0.0, min(virtualApertureBlurRadius, 30.0))
            : 0.0
        state.isGradingSuspended = isGradingSuspended
        state.isMirrored = isMirrored
        state.stateDirty = true
        stateLock.unlock()
    }

    // MARK: - Exact `.aspectFill` / `.aspectFit` Coordinate Mapping (P1-6 Fix)

    /// Converts a point in SwiftUI/UIKit view coordinates (top-left origin) into exact normalized
    /// `[0, 1]` sensor-image coordinates accounting for `.aspectFill` / `.aspectFit` scaling & crop.
    public func viewPointToNormalizedImagePoint(_ viewPoint: CGPoint, in viewSize: CGSize) -> CGPoint {
        guard viewSize.width > 0, viewSize.height > 0 else {
            return CGPoint(x: 0.5, y: 0.5)
        }
        let contentRect = renderedContentRect(in: viewSize)
        guard contentRect.width > 0, contentRect.height > 0 else {
            let nx = min(max(viewPoint.x / viewSize.width, 0.0), 1.0)
            let ny = min(max(viewPoint.y / viewSize.height, 0.0), 1.0)
            return CGPoint(x: nx, y: ny)
        }
        let nx = min(max((viewPoint.x - contentRect.origin.x) / contentRect.width, 0.0), 1.0)
        let ny = min(max((viewPoint.y - contentRect.origin.y) / contentRect.height, 0.0), 1.0)
        return CGPoint(x: nx, y: ny)
    }

    /// Converts a normalized `[0, 1]` rect in sensor-image coordinates (e.g., AI `GuideBox`) into
    /// exact SwiftUI/UIKit view coordinates matching the `.aspectFill` / `.aspectFit` presentation.
    public func normalizedImageRectToViewRect(_ normalizedRect: CGRect, in viewSize: CGSize) -> CGRect {
        guard viewSize.width > 0, viewSize.height > 0 else { return .zero }
        let contentRect = renderedContentRect(in: viewSize)
        guard contentRect.width > 0, contentRect.height > 0 else {
            return CGRect(
                x: normalizedRect.origin.x * viewSize.width,
                y: normalizedRect.origin.y * viewSize.height,
                width: normalizedRect.size.width * viewSize.width,
                height: normalizedRect.size.height * viewSize.height
            )
        }
        return CGRect(
            x: contentRect.origin.x + normalizedRect.origin.x * contentRect.width,
            y: contentRect.origin.y + normalizedRect.origin.y * contentRect.height,
            width: normalizedRect.size.width * contentRect.width,
            height: normalizedRect.size.height * contentRect.height
        )
    }

    /// Computes the exact scaled & centered image rectangle inside `viewSize` (top-left origin).
    public func renderedContentRect(in viewSize: CGSize) -> CGRect {
        guard viewSize.width > 0, viewSize.height > 0 else { return .zero }

        stateLock.lock()
        let srcSize = state.lastSourceSize
        let mode = state.contentMode
        stateLock.unlock()

        guard srcSize.width > 0, srcSize.height > 0 else {
            return CGRect(origin: .zero, size: viewSize)
        }

        let scaleX = viewSize.width / srcSize.width
        let scaleY = viewSize.height / srcSize.height
        let scale = (mode == .aspectFill) ? max(scaleX, scaleY) : min(scaleX, scaleY)
        let scaledW = srcSize.width * scale
        let scaledH = srcSize.height * scale
        let originX = (viewSize.width - scaledW) * 0.5
        let originY = (viewSize.height - scaledH) * 0.5
        return CGRect(x: originX, y: originY, width: scaledW, height: scaledH)
    }

    /// Configures an `MTKView` for zero-copy Display P3 Core Image rendering.
    @MainActor
    public func configure(view: MTKView) {
        attachedView = view
        isAppActive = (UIApplication.shared.applicationState == .active)

        view.device = metalDevice
        view.delegate = self
        view.framebufferOnly = false
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 60
        view.enableSetNeedsDisplay = false
        view.autoResizeDrawable = true
        view.clearColor = MTLClearColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
        view.backgroundColor = .black
        view.contentMode = .scaleAspectFill
        if let metalLayer = view.layer as? CAMetalLayer {
            metalLayer.colorspace = gradingEngine.outputColorSpace
            metalLayer.framebufferOnly = false
        }
        syncViewPauseState()
    }

    @MainActor
    public func detach(from view: MTKView) {
        if attachedView === view {
            attachedView = nil
        }
        view.isPaused = true
        view.delegate = nil
    }

    // MARK: - MTKViewDelegate

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        stateLock.lock()
        currentDrawableSize = size
        state.stateDirty = true
        stateLock.unlock()
    }

    public func draw(in view: MTKView) {
        MainActor.assumeIsolated {
            self.renderFrame(in: view)
        }
    }

    @MainActor
    private func renderFrame(in view: MTKView) {
        // P0-3 fix: NEVER touch Metal drawables or commit command buffers outside active foreground state.
        guard isAppActive,
              !isExternallyPaused,
              !view.isPaused,
              UIApplication.shared.applicationState == .active else {
            return
        }
        guard let commandQueue = commandQueue else { return }

        let reportedSize = view.drawableSize
        guard reportedSize.width > 1, reportedSize.height > 1 else { return }

        // Snapshot frame + grading state atomically under lock.
        stateLock.lock()
        guard let pixelBuffer = state.latestPixelBuffer else {
            stateLock.unlock()
            return
        }
        let needsDraw = (state.frameSequence != state.lastRenderedSequence) || state.stateDirty
        if !needsDraw {
            stateLock.unlock()
            return
        }
        let currentFrameSequence = state.frameSequence
        state.lastRenderedSequence = currentFrameSequence
        state.stateDirty = false
        let recipe = state.recipe
        let masks = state.masks
        let blurRadius = state.virtualApertureBlurRadius
        let isSuspended = state.isGradingSuspended
        let isMirrored = state.isMirrored
        let contentMode = state.contentMode
        stateLock.unlock()

        autoreleasepool {
            // Build Core Image graph BEFORE acquiring `view.currentDrawable` (P1-9 fix: zero drawable starvation).
            // P2-9 fix: `applyGeometry: false` keeps live portrait viewfinder immune to 16:9/cropped presets.
            // P2-10 fix: per-frame `frameSeed` animates film grain organically at 60fps.
            var image: CIImage
            if isSuspended {
                image = CIImage(cvPixelBuffer: pixelBuffer)
            } else {
                let frameSeed = Int(currentFrameSequence & 0x7FFF_FFFF)
                image = gradingEngine.renderPreview(
                    pixelBuffer: pixelBuffer,
                    recipe: recipe,
                    masks: masks,
                    depthMap: nil,
                    virtualApertureBlurRadius: blurRadius,
                    applyGeometry: false,
                    frameSeed: frameSeed
                )
            }

            guard !image.extent.isEmpty,
                  !image.extent.isInfinite,
                  image.extent.width > 1,
                  image.extent.height > 1 else {
                return
            }

            // Acquire drawable only after input image is verified valid.
            guard let drawable = view.currentDrawable,
                  let commandBuffer = commandQueue.makeCommandBuffer() else {
                return
            }

            // P1-9 fix: use actual acquired drawable texture pixel dimensions.
            let textureSize = CGSize(
                width: CGFloat(drawable.texture.width),
                height: CGFloat(drawable.texture.height)
            )
            guard textureSize.width > 1, textureSize.height > 1 else { return }

            if image.extent.origin != .zero {
                image = image.transformed(
                    by: CGAffineTransform(translationX: -image.extent.origin.x, y: -image.extent.origin.y)
                )
            }

            if isMirrored {
                let width = image.extent.width
                image = image.transformed(
                    by: CGAffineTransform(scaleX: -1.0, y: 1.0)
                        .concatenating(CGAffineTransform(translationX: width, y: 0.0))
                )
            }

            let srcWidth = image.extent.width
            let srcHeight = image.extent.height
            let scaleX = textureSize.width / max(srcWidth, 1.0)
            let scaleY = textureSize.height / max(srcHeight, 1.0)
            let scale: CGFloat = (contentMode == .aspectFill) ? max(scaleX, scaleY) : min(scaleX, scaleY)

            let scaledWidth = srcWidth * scale
            let scaledHeight = srcHeight * scale
            let offsetX = (textureSize.width - scaledWidth) * 0.5
            let offsetY = (textureSize.height - scaledHeight) * 0.5

            let drawableBounds = CGRect(origin: .zero, size: textureSize)
            let positioned = image
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .transformed(by: CGAffineTransform(translationX: offsetX, y: offsetY))

            let finalImage: CIImage
            if contentMode == .aspectFit {
                let backdrop = CIImage(color: CIColor.black).cropped(to: drawableBounds)
                finalImage = positioned.composited(over: backdrop).cropped(to: drawableBounds)
            } else {
                finalImage = positioned.cropped(to: drawableBounds)
            }

            previewCIContext.render(
                finalImage,
                to: drawable.texture,
                commandBuffer: commandBuffer,
                bounds: drawableBounds,
                colorSpace: gradingEngine.outputColorSpace
            )

            commandBuffer.present(drawable)
            commandBuffer.commit()
        }
    }
}

// MARK: - SwiftUI MetalPreviewView

/// SwiftUI `UIViewRepresentable` hosting a 60fps Display P3 `MTKView` with built-in
/// `.aspectFill`-accurate tap-to-focus/expose, pinch-to-zoom, and background/overlay pause gating.
public struct MetalPreviewView: UIViewRepresentable {

    public let renderer: MetalPreviewRenderer
    public var contentMode: PreviewContentMode
    /// When `true`, pauses Metal rendering cleanly (e.g. during scenePhase != .active or full-screen covers).
    public var isPaused: Bool
    /// Receives exact normalized `[0, 1]` sensor-image tap coordinates (accounting for `.aspectFill` crop).
    public var onTapToFocus: ((CGPoint) -> Void)?
    /// Receives exact normalized `[0, 1]` sensor-image coordinates on a 0.45s long press to lock AE/AF.
    public var onLongPressLockAEAF: ((CGPoint) -> Void)?
    /// Receives normalized vertical drag delta (`dy / viewHeight`; negative = drag up = brighter EV)
    /// from single-finger vertical drag without conflicting with pinch-to-zoom.
    public var onVerticalExposureDrag: ((CGFloat) -> Void)?
    /// Receives incremental pinch scale deltas (`1.0` = no change) on every gesture update.
    public var onPinchZoomScaleDelta: ((CGFloat) -> Void)?
    /// Invoked when a pinch-to-zoom gesture finishes or cancels.
    public var onPinchZoomEnded: (() -> Void)?

    public init(
        renderer: MetalPreviewRenderer,
        contentMode: PreviewContentMode = .aspectFill,
        isPaused: Bool = false,
        onTapToFocus: ((CGPoint) -> Void)? = nil,
        onLongPressLockAEAF: ((CGPoint) -> Void)? = nil,
        onVerticalExposureDrag: ((CGFloat) -> Void)? = nil,
        onPinchZoomScaleDelta: ((CGFloat) -> Void)? = nil,
        onPinchZoomEnded: (() -> Void)? = nil
    ) {
        self.renderer = renderer
        self.contentMode = contentMode
        self.isPaused = isPaused
        self.onTapToFocus = onTapToFocus
        self.onLongPressLockAEAF = onLongPressLockAEAF
        self.onVerticalExposureDrag = onVerticalExposureDrag
        self.onPinchZoomScaleDelta = onPinchZoomScaleDelta
        self.onPinchZoomEnded = onPinchZoomEnded
    }

    /// Convenience initializer binding directly to `CameraEngine`'s preview renderer and default
    /// tap-to-focus / long-press AE/AF lock / pinch-to-zoom handlers.
    @MainActor
    public init(
        cameraEngine: CameraEngine,
        contentMode: PreviewContentMode = .aspectFill,
        isPaused: Bool = false,
        onTapToFocus: ((CGPoint) -> Void)? = nil,
        onLongPressLockAEAF: ((CGPoint) -> Void)? = nil,
        onVerticalExposureDrag: ((CGFloat) -> Void)? = nil,
        onPinchZoomScaleDelta: ((CGFloat) -> Void)? = nil,
        onPinchZoomEnded: (() -> Void)? = nil
    ) {
        self.renderer = cameraEngine.previewRenderer
        self.contentMode = contentMode
        self.isPaused = isPaused
        self.onTapToFocus = { [weak cameraEngine] point in
            Task { @MainActor in
                cameraEngine?.focusAndExpose(at: point)
            }
            onTapToFocus?(point)
        }
        self.onLongPressLockAEAF = { [weak cameraEngine] point in
            Task { @MainActor in
                cameraEngine?.lockAEAF(atNormalizedPoint: point)
            }
            onLongPressLockAEAF?(point)
        }
        self.onVerticalExposureDrag = onVerticalExposureDrag
        self.onPinchZoomScaleDelta = { [weak cameraEngine] delta in
            Task { @MainActor in
                cameraEngine?.applyPinchZoomDelta(delta)
            }
            onPinchZoomScaleDelta?(delta)
        }
        self.onPinchZoomEnded = onPinchZoomEnded
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func makeUIView(context: Context) -> MTKView {
        let mtkView = MTKView(frame: .zero, device: renderer.metalDevice)
        renderer.updateContentMode(contentMode)
        renderer.setExternallyPaused(isPaused)
        renderer.configure(view: mtkView)
        mtkView.isMultipleTouchEnabled = true
        mtkView.isUserInteractionEnabled = true

        let tapRecognizer = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTap(_:))
        )
        tapRecognizer.numberOfTapsRequired = 1
        mtkView.addGestureRecognizer(tapRecognizer)

        let longPressRecognizer = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        longPressRecognizer.minimumPressDuration = 0.45
        longPressRecognizer.allowableMovement = 14.0
        mtkView.addGestureRecognizer(longPressRecognizer)
        tapRecognizer.require(toFail: longPressRecognizer)

        let panRecognizer = UIPanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleVerticalPan(_:))
        )
        panRecognizer.minimumNumberOfTouches = 1
        panRecognizer.maximumNumberOfTouches = 1
        panRecognizer.delegate = context.coordinator
        mtkView.addGestureRecognizer(panRecognizer)
        context.coordinator.verticalPanRecognizer = panRecognizer

        let pinchRecognizer = UIPinchGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handlePinch(_:))
        )
        pinchRecognizer.delegate = context.coordinator
        mtkView.addGestureRecognizer(pinchRecognizer)
        context.coordinator.pinchRecognizer = pinchRecognizer

        return mtkView
    }

    public func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.parent = self
        renderer.updateContentMode(contentMode)
        renderer.setExternallyPaused(isPaused)
        if uiView.delegate !== renderer {
            renderer.configure(view: uiView)
        }
    }

    public static func dismantleUIView(_ uiView: MTKView, coordinator: Coordinator) {
        coordinator.parent.renderer.detach(from: uiView)
    }

    // MARK: - Gesture Coordinator

    @MainActor
    public final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: MetalPreviewView
        weak var verticalPanRecognizer: UIPanGestureRecognizer?
        weak var pinchRecognizer: UIPinchGestureRecognizer?

        init(parent: MetalPreviewView) {
            self.parent = parent
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended,
                  let view = recognizer.view,
                  view.bounds.width > 0,
                  view.bounds.height > 0 else {
                return
            }
            let location = recognizer.location(in: view)
            // P1-6 fix: map tap through exact .aspectFill content rect!
            let normalizedPoint = parent.renderer.viewPointToNormalizedImagePoint(
                location,
                in: view.bounds.size
            )
            parent.onTapToFocus?(normalizedPoint)
        }

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began,
                  let view = recognizer.view,
                  view.bounds.width > 0,
                  view.bounds.height > 0 else {
                return
            }
            let location = recognizer.location(in: view)
            let normalizedPoint = parent.renderer.viewPointToNormalizedImagePoint(
                location,
                in: view.bounds.size
            )
            parent.onLongPressLockAEAF?(normalizedPoint)
        }

        @objc func handleVerticalPan(_ recognizer: UIPanGestureRecognizer) {
            guard recognizer.state == .changed,
                  let view = recognizer.view,
                  view.bounds.height > 0 else {
                return
            }
            let translation = recognizer.translation(in: view)
            recognizer.setTranslation(.zero, in: view)
            guard translation.y.isFinite, abs(translation.y) > 0.25 else { return }
            let normalizedDeltaY = translation.y / view.bounds.height
            parent.onVerticalExposureDrag?(normalizedDeltaY)
        }

        @objc func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
            switch recognizer.state {
            case .changed:
                let delta = recognizer.scale
                recognizer.scale = 1.0
                if delta.isFinite && delta > 0 {
                    parent.onPinchZoomScaleDelta?(delta)
                }
            case .ended, .cancelled, .failed:
                parent.onPinchZoomEnded?()
            default:
                break
            }
        }

        public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === verticalPanRecognizer,
               let pan = gestureRecognizer as? UIPanGestureRecognizer,
               let view = pan.view {
                guard parent.onVerticalExposureDrag != nil, pan.numberOfTouches == 1 else {
                    return false
                }
                let velocity = pan.velocity(in: view)
                return abs(velocity.y) > abs(velocity.x) * 1.4
            }
            return true
        }

        public func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // Never let two-finger pinch-zoom collide with single-finger vertical EV drag.
            if (gestureRecognizer === verticalPanRecognizer && otherGestureRecognizer === pinchRecognizer)
                || (gestureRecognizer === pinchRecognizer && otherGestureRecognizer === verticalPanRecognizer) {
                return false
            }
            return false
        }
    }
}
