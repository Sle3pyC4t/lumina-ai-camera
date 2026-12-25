# Lumina AI Camera — Production Architecture Design

> **Target Devices**: iPhone 16 & iPhone 18 Pro (single codebase dynamically adapting to each device's live hardware capabilities)  
> **AI Engine**: DeepSeek V4.1 Flash (`deepseek-flash`, direct on-device client with zero custom backend)  
> **Core Principle**: **AI acts as Cinematographer & Colorist (visual understanding -> strict JSON commands); Apple native pipelines act as the hands (closed-loop physical exposure control + 60fps non-destructive Display P3 rendering).**

---

## 1. System Architecture

Lumina uses a **pure iOS client + zero-backend** architecture, combining Apple Silicon (`Metal` GPU / `Vision` ANE / `AVFoundation`) with DeepSeek V4.1 Flash (native vision + sub-second structured JSON output) to achieve **closed-loop pre-capture physical lighting control** and **non-destructive post-capture film grading**.

```mermaid
flowchart TD
    UI["SwiftUI Interface + Camera Control Hardware + Voice"]
    CAM["CameraEngine (AVFoundation Exclusive Serial Queue)"]
    TEL["Telemetry & HistogramAnalyzer (<=128px GPU Stats)"]
    SOL["ExposureSolver (Closed-Loop Equal Exposure + Clamping Guardrails)"]
    REN["GradingEngine (Core Image + Metal Display P3 Pipeline)"]
    VIS["VisionMaskEngine (Foreground / Portrait Masks + GuideBoxSmoother)"]
    DS["DeepSeekClient (deepseek-flash Direct + KeychainStore)"]
    STO["LocalStore (SwiftData Projects/Presets + PhotoKit Non-Destructive Adjustments)"]

    UI --> CAM
    UI --> DS
    UI --> REN
    CAM -->|"CVPixelBuffer (60fps Zero-Copy)"| REN
    CAM -->|"Hardware KVO Telemetry"| TEL
    REN -->|"Downsampled Luma Clipping"| TEL
    CAM -->|"Throttled 5fps Frame"| VIS
    VIS -->|"Feathered Semantic Masks"| REN
    TEL -->|"Telemetry + Clipping + 512px/1024px JPEG"| DS
    DS -->|"DirectorDecision JSON"| SOL
    SOL -->|"Clamped Hardware Plan"| CAM
    DS -->|"ColorRecipe JSON"| REN
    REN -->|"MTKView 60fps Preview"| UI
    REN -->|"Full-Res 12MP/48MP ProRAW/HEIF Export"| STO
    DS -->|"Recipes & Multi-Turn History"| STO
```

### Engineering Invariants
1. **Cold Start < 0.5s**: Launches straight into `ViewfinderScreen`. Keychain API-key hydration and SwiftData container creation happen asynchronously without blocking `AVCaptureSession`.
2. **Zero Preview-to-Export Color Drift**: 60fps `MetalPreviewView` and 12MP–48MP ProRAW/HEIF exports share the exact same `GradingEngine` DAG in `extendedLinearDisplayP3` working space (`RGBAh`) outputting `displayP3`.
3. **Offline-First Pro Camera**: Missing API keys, airplane mode, or DeepSeek timeouts never block capture, manual controls, local film presets, or PhotoKit export.
4. **Closed-Loop Hardware Safety**: The AI never guesses unverified ISO/shutter/gain numbers blindly; every command is solved against live `CameraTelemetry` and hard-clamped against `CameraCapabilityProfile` before calling `AVCaptureDevice.lockForConfiguration()`.

---

## 2. Dual-Device Hardware Matrix (iPhone 16 vs iPhone 18 Pro)

All capabilities are probed dynamically at startup and on lens switches via `CameraCapabilityProfile.fromDynamicProbe(...)` — **never** by hardcoding device model identifiers.

| Capability | iPhone 16 | iPhone 18 Pro | Runtime Adaptation Strategy |
| :--- | :--- | :--- | :--- |
| **Rear Camera System** | Ultra-Wide 13mm (ƒ/2.2)<br>Main 26mm (ƒ/1.6) + 2x crop | Ultra-Wide 13mm (48MP, ƒ/2.2)<br>Main 24mm (48MP, **variable aperture**)<br>Telephoto 100mm (48MP, 4x, ƒ/2.8) + 8x | Prefer `.builtInTripleCamera`, fall back to `.builtInDualWideCamera` -> `.builtInWideAngleCamera`. Dynamically build zoom stops from `virtualDeviceSwitchOverVideoZoomFactors`. |
| **Aperture Control** | Fixed aperture on all lenses | **Main (1x / 2x)** 6-blade physical variable aperture (`ƒ/1.48 / ƒ/1.8 / ƒ/2.8 / ƒ/4.0`); UW & Tele fixed | **Aperture Routing** via `VariableApertureBridge`: drives physical iris blades when supported; otherwise automatically routes shallow-DoF targets (`< ƒ/4.0`) to `AVDepthData` / `Vision` virtual bokeh. |
| **Capture Format** | 12MP/24MP/48MP HEIF<br>Bayer RAW (DNG) | 12MP/24MP/48MP HEIF<br>**Apple ProRAW (DNG)** | Probe `photoOutput.isAppleProRAWSupported`. ProRAW preserves 12-bit linear dynamic range decoded directly through `CIRAWFilter`. |
| **Camera Control** | Supported | Supported | `.onCameraCaptureEvent` shutter + `AVCaptureSystemZoomSlider`, `AVCaptureSystemExposureBiasSlider`, plus `AVCaptureIndexPicker` for iPhone 18 Pro physical aperture stops and pinned presets. |
| **Depth & Semantic Mattes** | Supported | Supported | Enables `isDepthDataDeliveryEnabled` and skin/hair/sky `AVSemanticSegmentationMatte`, falling back to `VNGenerateForegroundInstanceMaskRequest`. |

---

## 3. Closed-Loop Physical Exposure Control (`ExposureSolver`)

Let the current sensor's linear exposure factor be:

$$K_{\text{cur}} = \frac{t_{\text{cur}} \cdot \text{ISO}_{\text{cur}}}{N_{\text{cur}}^2}$$

Given an AI exposure offset $\Delta\text{EV}$ and current auto-exposure metering error $\text{offset}_{\text{cur}}$:

$$K_{\text{target}} = K_{\text{cur}} \cdot 2^{\Delta\text{EV} - \text{offset}_{\text{cur}}}$$

`ExposureSolver` implements four priority modes:
1. **`autoWithBias` (default)**: Keeps `.continuousAutoExposure`, applying clamped `evBias`, `zoomFactor`, `focusPoint`, and optional white-balance Kelvin/Tint lock.
2. **`aperturePriority`**: Snaps `targetAperture` to the closest physical stop on variable-aperture lenses (or routes to virtual bokeh on fixed-aperture lenses), keeps ISO at `minISO` until shutter hits the OIS-aware handheld safe limit, then raises ISO within `[minISO, maxISO]`.
3. **`shutterPriority`**: Locks clamped shutter speed; on iPhone 18 Pro main lens, automatically stops down physical aperture up to `ƒ/4.0` during slow-shutter bright scenes to prevent overexposure at `minISO`, or opens wider during fast-shutter low-light scenes.
4. **`manual`**: Explicit clamped aperture + shutter + ISO + optional manual focus lens position for specialty scenes (night trails, astrophotography, fireworks).

### Hardware Crash Guardrails
- Strict clamping for `ISO`, `CMTime` duration, `exposureTargetBias`, and `videoZoomFactor`.
- Pre-flight capability checks via `VariableApertureBridge` (compiles cleanly on Xcode 16 / iOS 18 SDK and activates native physical aperture dynamically on iPhone 18 Pro SDKs).
- White-balance RGB gain normalization and clamping strictly within `1.0 ... maxWhiteBalanceGain`.
- Persistent HUD parameter pill allows one-tap reset to continuous Auto AE/AWB/AF; large lighting shifts trigger a non-intrusive auto-reset banner.

---

## 4. DeepSeek V4.1 Flash Protocol & Thinking Tiers

- **Default Endpoint**: `POST https://api.deepseek.com/chat/completions` (custom Base URL supported in Settings)
- **Default Model**: `deepseek-flash`
- **Thinking Discipline** (DeepSeek V4.1 Flash enables `thinking` by default):

| Task | `thinking` Payload | `temperature` | Image Spec & `detail` | `max_tokens` | Target Latency |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Viewfinder Director (Protocol A)** | `{"type": "disabled"}` | `0.1` | 512px max edge, JPEG 0.65, `"low"` | `450` | **0.6 – 1.2s** |
| **Darkroom Grading / Refinement (Protocol B)** | `{"type": "enabled", "reasoning_effort": "low"}` (configurable) | omitted when thinking enabled; `0.2` when disabled | 1024px max edge, JPEG 0.80, `"auto"` (text-only on follow-up turns) | `1200` | **1.5 – 3.0s** |
| **Burst Selection 2–6 shots (Protocol C)** | `{"type": "enabled", "reasoning_effort": "low"}` | omitted | 512px each, JPEG 0.65, `"low"` | `800` | **2.0 – 3.5s** |

Every request enforces `"response_format": { "type": "json_object" }`, passes through `JSONSanitizer` (stripping accidental `<think>` blocks or markdown fences), decodes with tolerant defaults, and clamps all fields. `DirectorRequestCoordinator` automatically cancels superseded in-flight viewfinder requests.

---

## 5. Non-Destructive Rendering & Storage (`GradingEngine` + PhotoKit + SwiftData)

### Unified Core Image / Metal DAG
1. **Source Decode**: `CVPixelBuffer` (preview) / `CIRAWFilter` (12-bit ProRAW exposure & WB in RAW space) / `CIImage` (HEIF/JPEG).
2. **Geometry**: Horizon straighten (`straightenDegrees`) + exact maximal inscribed axis-aligned rectangle + `aspectRatio` + `cropScale` + `cropCenterOffset` (zero black borders, masks/depth aligned identically).
3. **Global Tone & Color**: Exposure, Highlights/Shadows, Blacks/Whites film curve, Contrast/Saturation, Temperature/Tint, Vibrance.
4. **Split Tone**: Shadow & highlight hue/saturation tinting with balance.
5. **Local Semantic Masking & Virtual Bokeh**: Feathered `CIBlendWithMask` for subject, background, and sky + `CIMaskedVariableBlur` for depth/mask-driven virtual bokeh.
6. **Film Finish**: Highlight halation bloom, luminance-weighted organic film grain, and optical vignette.

### Non-Destructive PhotoKit & SwiftData
- Captures save the original high-quality ProRAW/HEIF asset to `PHPhotoLibrary`.
- Darkroom exports support both **Non-Destructive PhotoKit Edit** (`PHContentEditingOutput` + `PHAdjustmentData` embedding the `ColorRecipe` JSON so Apple Photos can revert anytime) and **Save as New Copy**.
- SwiftData persists `PhotoProjectEntity` (asset link, telemetry, recipe stack, chat history) and `UserPresetEntity` (saved film looks, pin-to-viewfinder flag).

---

## 6. Concurrency & Thermal Management

| Domain | Execution Context | Responsibilities & Safeguards |
| :--- | :--- | :--- |
| **UI & HUD** | `@MainActor` | SwiftUI state, spring + `GuideBoxSmoother` EMA damping, `CoreHaptics` lock ticks (>=85 score). |
| **Camera Hardware** | `camera.session.queue` (Serial, `.userInteractive`) | Exclusive `AVCaptureSession` and `lockForConfiguration()` ownership. |
| **Live Preview Stream** | `camera.video.queue` (Serial, `.userInteractive`) | `alwaysDiscardsLateVideoFrames = true`, zero-copy `MTKView` handoff, throttled 5fps histogram/mask sampling. |
| **Full-Res Export** | `PhotoExportActor` (Serial Actor) | Strict single-job serialization + `autoreleasepool` around 48MP `CIRAWFilter` renders to prevent burst OOM. |
| **Thermal Protection** | `ProcessInfo.thermalState` observer | `.serious` pauses Auto-Patrol & live preview bokeh; `.critical` falls back to straight hardware preview while protecting captures. |
