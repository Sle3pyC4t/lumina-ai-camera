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
public final class MetalPreviewRenderer: NSObject, MTKViewDelegate, @unchecked Sendable {

    public let gradingEngine: GradingEngine
    public let metalDevice: MTLDevice?
    private let commandQueue: MTLCommandQueue?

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
    }

    private let stateLock = NSLock()
    private var state = RenderState()
    private var currentDrawableSize: CGSize = .zero

    public init(gradingEngine: GradingEngine = .shared) {
        self.gradingEngine = gradingEngine
        let device = gradingEngine.mtlDevice ?? MTLCreateSystemDefaultDevice()
        self.metalDevice = device
        self.commandQueue = device?.makeCommandQueue()
        super.init()
    }

    // MARK: - Thread-Safe Frame & Parameter Updates

    /// Called directly from `camera.video.queue` at 60fps with zero CPU copies.
    public func enqueueFrame(_ pixelBuffer: CVPixelBuffer) {
        stateLock.lock()
        state.latestPixelBuffer = pixelBuffer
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

    /// Configures an `MTKView` for zero-copy Display P3 Core Image rendering.
    @MainActor
    public func configure(view: MTKView) {
        view.device = metalDevice
        view.delegate = self
        view.framebufferOnly = false
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 60
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.autoResizeDrawable = true
        view.clearColor = MTLClearColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
        view.backgroundColor = .black
        view.contentMode = .scaleAspectFill
        if let metalLayer = view.layer as? CAMetalLayer {
            metalLayer.colorspace = gradingEngine.outputColorSpace
            metalLayer.framebufferOnly = false
        }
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
        guard let commandQueue = commandQueue else { return }

        let drawableSize = view.drawableSize
        guard drawableSize.width > 1, drawableSize.height > 1 else { return }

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
        state.lastRenderedSequence = state.frameSequence
        state.stateDirty = false
        let recipe = state.recipe
        let masks = state.masks
        let blurRadius = state.virtualApertureBlurRadius
        let isSuspended = state.isGradingSuspended
        let isMirrored = state.isMirrored
        let contentMode = state.contentMode
        stateLock.unlock()

        autoreleasepool {
            guard let drawable = view.currentDrawable,
                  let commandBuffer = commandQueue.makeCommandBuffer() else {
                return
            }

            // Build Core Image graph (zero-copy CVPixelBuffer wrapper).
            var image: CIImage
            if isSuspended {
                image = CIImage(cvPixelBuffer: pixelBuffer)
            } else {
                image = gradingEngine.renderPreview(
                    pixelBuffer: pixelBuffer,
                    recipe: recipe,
                    masks: masks,
                    depthMap: nil,
                    virtualApertureBlurRadius: blurRadius
                )
            }

            guard !image.extent.isEmpty, !image.extent.isInfinite else { return }

            // Normalize origin to (0, 0).
            if image.extent.origin != .zero {
                image = image.transformed(
                    by: CGAffineTransform(translationX: -image.extent.origin.x, y: -image.extent.origin.y)
                )
            }

            // Mirror horizontally when using front-facing camera.
            if isMirrored {
                let width = image.extent.width
                image = image.transformed(
                    by: CGAffineTransform(scaleX: -1.0, y: 1.0)
                        .concatenating(CGAffineTransform(translationX: width, y: 0.0))
                )
            }

            // Aspect-fill or aspect-fit into drawable pixel bounds.
            let srcWidth = image.extent.width
            let srcHeight = image.extent.height
            let scaleX = drawableSize.width / max(srcWidth, 1.0)
            let scaleY = drawableSize.height / max(srcHeight, 1.0)
            let scale: CGFloat
            switch contentMode {
            case .aspectFill:
                scale = max(scaleX, scaleY)
            case .aspectFit:
                scale = min(scaleX, scaleY)
            }

            let scaledWidth = srcWidth * scale
            let scaledHeight = srcHeight * scale
            let offsetX = (drawableSize.width - scaledWidth) * 0.5
            let offsetY = (drawableSize.height - scaledHeight) * 0.5

            let drawableBounds = CGRect(origin: .zero, size: drawableSize)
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

            gradingEngine.context.render(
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
/// tap-to-focus/expose and pinch-to-zoom gestures.
public struct MetalPreviewView: UIViewRepresentable {

    public let renderer: MetalPreviewRenderer
    public var contentMode: PreviewContentMode
    /// Receives normalized `[0, 1]` tap coordinates (top-left origin, matching SwiftUI layout).
    public var onTapToFocus: ((CGPoint) -> Void)?
    /// Receives incremental pinch scale deltas (`1.0` = no change) on every gesture update.
    public var onPinchZoomScaleDelta: ((CGFloat) -> Void)?
    /// Invoked when a pinch-to-zoom gesture finishes or cancels.
    public var onPinchZoomEnded: (() -> Void)?

    public init(
        renderer: MetalPreviewRenderer,
        contentMode: PreviewContentMode = .aspectFill,
        onTapToFocus: ((CGPoint) -> Void)? = nil,
        onPinchZoomScaleDelta: ((CGFloat) -> Void)? = nil,
        onPinchZoomEnded: (() -> Void)? = nil
    ) {
        self.renderer = renderer
        self.contentMode = contentMode
        self.onTapToFocus = onTapToFocus
        self.onPinchZoomScaleDelta = onPinchZoomScaleDelta
        self.onPinchZoomEnded = onPinchZoomEnded
    }

    /// Convenience initializer binding directly to `CameraEngine`'s preview renderer and default
    /// tap-to-focus / pinch-to-zoom handlers.
    @MainActor
    public init(
        cameraEngine: CameraEngine,
        contentMode: PreviewContentMode = .aspectFill,
        onTapToFocus: ((CGPoint) -> Void)? = nil,
        onPinchZoomScaleDelta: ((CGFloat) -> Void)? = nil,
        onPinchZoomEnded: (() -> Void)? = nil
    ) {
        self.renderer = cameraEngine.previewRenderer
        self.contentMode = contentMode
        self.onTapToFocus = { [weak cameraEngine] point in
            Task { @MainActor in
                cameraEngine?.focusAndExpose(at: point)
            }
            onTapToFocus?(point)
        }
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
        renderer.configure(view: mtkView)
        mtkView.isMultipleTouchEnabled = true
        mtkView.isUserInteractionEnabled = true

        let tapRecognizer = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTap(_:))
        )
        tapRecognizer.numberOfTapsRequired = 1
        mtkView.addGestureRecognizer(tapRecognizer)

        let pinchRecognizer = UIPinchGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handlePinch(_:))
        )
        mtkView.addGestureRecognizer(pinchRecognizer)

        return mtkView
    }

    public func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.parent = self
        renderer.updateContentMode(contentMode)
        if uiView.delegate !== renderer {
            renderer.configure(view: uiView)
        }
    }

    public static func dismantleUIView(_ uiView: MTKView, coordinator: Coordinator) {
        uiView.isPaused = true
        uiView.delegate = nil
    }

    // MARK: - Gesture Coordinator

    @MainActor
    public final class Coordinator: NSObject {
        var parent: MetalPreviewView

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
            let normalizedX = min(max(location.x / view.bounds.width, 0.0), 1.0)
            let normalizedY = min(max(location.y / view.bounds.height, 0.0), 1.0)
            parent.onTapToFocus?(CGPoint(x: normalizedX, y: normalizedY))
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
    }
}
