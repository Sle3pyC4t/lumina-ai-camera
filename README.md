# Lumina AI Camera (iOS)

Production-grade iOS AI Camera built for **iPhone 16** and **iPhone 18 Pro** with direct **DeepSeek V4.1 Flash (`deepseek-flash`)** integration — zero custom backend required.

> **Philosophy**: AI acts as Cinematographer & Colorist (visual understanding -> strict JSON contracts); Apple's native AVFoundation, Metal, Core Image, Vision, and PhotoKit pipelines act as the hands (closed-loop physical lighting control + 60fps non-destructive Display P3 rendering).

---

## Key Capabilities

- **Sub-0.5s Cold Start & Offline-First**: Opens straight into the 60fps Metal Display P3 viewfinder with zero login or paywall blocking. Works as a full manual/film-preset camera even without an API key or network connection.
- **Closed-Loop Physical Exposure Control (`ExposureSolver`)**:
  - Computes exact linear exposure factor $K_{\text{target}} = K_{\text{cur}} \cdot 2^{\Delta\text{EV} - \text{offset}_{\text{cur}}}$.
  - Supports **Auto + Bias**, **Aperture Priority**, **Shutter Priority** (auto-stopping down physical iris blades on iPhone 18 Pro during slow-shutter bright scenes), and **Manual**.
  - Strict hardware clamping & white-balance RGB gain normalization prevent AVFoundation Objective-C exceptions.
- **Zero-Drift Display P3 Pipeline (`GradingEngine`)**:
  - 60fps live `MTKView` preview and full-resolution 12MP–48MP ProRAW (`CIRAWFilter`) / HEIF exports share the identical `extendedLinearDisplayP3` -> `displayP3` Core Image DAG.
  - Supports non-destructive horizon straightening, maximal inscribed cropping, split toning, organic luminance-weighted film grain, warm highlight halation, vignette, and feathered semantic local masking (`Vision` + `AVDepthData` virtual bokeh).
- **Direct DeepSeek V4.1 Flash Vision Protocols**:
  - **Protocol A — Viewfinder Director**: Explicitly sends `"thinking": {"type": "disabled"}` (512px JPEG, `"low"` detail) for 0.6–1.2s composition tips, EMA-smoothed guide boxes, haptic lock ticks (`>= 85` score), and hardware control commands. Supports Manual, Auto-Patrol (2.5s), Off, and hold-to-talk on-device voice commands (`SFSpeechRecognizer`).
  - **Protocol B — AI Darkroom**: Multi-turn natural language grading (`thinking: enabled, reasoning_effort: low`, configurable) with hold-to-compare original, pinch-zoom, 3 context-aware quick capsules, full two-way manual sliders (`ColorRecipe`), and one-tap **Save as Preset**.
  - **Protocol C — Burst Picker**: Evaluates 2–6 burst frames for sharpness, eyes, framing, and distractions, surfacing the AI Best Shot with per-frame scores & critiques.
- **Non-Destructive PhotoKit & SwiftData**:
  - Saves original ProRAW/HEIF assets to Apple Photos and writes Darkroom grades via `PHContentEditingOutput` + `PHAdjustmentData` (carrying `ColorRecipe` JSON so native Apple Photos can **Revert to Original** anytime), alongside "Save as New Copy".

---

## Dual-Device Hardware Matrix (iPhone 16 vs iPhone 18 Pro)

All hardware capabilities are discovered dynamically at runtime through `CameraCapabilityProfile` (zero hardcoded model identifiers).

| Capability | iPhone 16 | iPhone 18 Pro | Adaptive Runtime Behavior |
| :--- | :--- | :--- | :--- |
| **Rear Camera System** | 13mm UW (ƒ/2.2) + 26mm Main (ƒ/1.6) + 2x | 13mm UW (48MP) + 24mm Main (48MP, variable iris) + 100mm Tele (4x, ƒ/2.8) + 8x | Auto-discovers `.builtInTripleCamera` -> `.builtInDualWideCamera` -> `.builtInWideAngleCamera`; builds dynamic zoom wheel (`0.5/1/2` vs `0.5/1/2/4/8`). |
| **Aperture Control** | Fixed aperture on all lenses | **Main (1x / 2x)** 6-blade physical iris (`ƒ/1.48, ƒ/1.8, ƒ/2.8, ƒ/4.0`); UW & Tele fixed | `VariableApertureBridge` drives physical iris stops when supported and routes shallow-DoF requests on fixed lenses to depth/mask virtual bokeh automatically. |
| **RAW Capture** | Bayer RAW (DNG) + HEIF | **Apple ProRAW (DNG)** + HEIF | Probes `photoOutput.isAppleProRAWSupported`; decodes 12-bit RAW via `CIRAWFilter`. |
| **Camera Control Button** | Full support | Full support | `.onCameraCaptureEvent` shutter + `AVCaptureSystemZoomSlider`, `AVCaptureSystemExposureBiasSlider`, plus `AVCaptureIndexPicker` for iPhone 18 Pro aperture stops & pinned presets. |
| **Depth & Semantic Mattes** | `AVDepthData` + skin/hair/sky mattes | `AVDepthData` + skin/hair/sky mattes | Falls back automatically to offline `VNGenerateForegroundInstanceMaskRequest` when embedded mattes are absent. |

---

## Repository Layout

```text
ai_camera/
├── Package.swift                       # Swift 5.10 cross-platform LuminaCore package (.macOS(.v14), .iOS("18.0"))
├── project.yml                         # XcodeGen specification (iOS 18.0+, links local LuminaCore)
├── LuminaCamera.xcodeproj/             # Ready-to-open Xcode project (plutil-verified)
├── DESIGN.md                           # Full production architecture specification
├── Sources/
│   ├── LuminaCore/
│   │   ├── Models/                     # CameraCapabilityProfile, CameraTelemetry, DirectorDecision, ColorRecipe, BurstSelectionResult, PresetModels
│   │   ├── Exposure/                   # ExposureSolver (4 modes + hardware guardrails + WB gain clamping)
│   │   ├── Rendering/                  # GradingEngine, FilmEffects (Display P3 GPU Core Image pipeline)
│   │   ├── Telemetry/                  # HistogramAnalyzer (<=128px GPU + vDSP clipping stats)
│   │   ├── Vision/                     # VisionMaskEngine + GuideBoxSmoother (EMA + hysteresis)
│   │   ├── AI/                         # DeepSeekClient, DirectorRequestCoordinator, PromptBuilder, ImageEncoder, JSONSanitizer, DeepSeekWireTypes
│   │   └── Storage/                    # KeychainStore (Security) + InMemorySecretStore
│   └── LuminaTestRunner/               # Native CLT test runner (`swift run LuminaTestRunner`)
├── Tests/
│   └── LuminaCoreTests/                # Xcode XCTest suites (ExposureSolver, ColorRecipeCodec, GradingEngine, DeepSeekClient)
└── iOSApp/
    ├── App/                            # AICameraApp, AppSettings
    ├── Camera/                         # CameraEngine, VariableApertureBridge, CameraControlManager, MetalPreviewView
    ├── Export/                         # PhotoExporter (PhotoExportActor + PhotoKit PHAdjustmentData)
    ├── Speech/                         # SpeechCommandRecognizer (on-device SFSpeechRecognizer)
    ├── Storage/                        # SwiftDataModels (PhotoProjectEntity, UserPresetEntity, LuminaModelContainer)
    ├── Features/
    │   ├── Viewfinder/                 # ViewfinderScreen, DirectorHUDOverlay, VoiceCommandBar
    │   ├── Darkroom/                   # DarkroomScreen, ManualSlidersSheet, BurstPickerView
    │   ├── Presets/                    # PresetLibraryView
    │   └── Settings/                   # SettingsView
    └── Resources/                      # Info.plist, Assets.xcassets
```

---

## 零 Xcode 云端打包（GitHub Actions）+ Sideloadly 安装到 iPhone 16 / 18 Pro

本机没有 Xcode 也没有付费开发者账号？只需 **GitHub 账号 + 普通免费 Apple ID**，即可全程云端编译 `.ipa` 并安装到你的真机：

1. **推送代码到 GitHub**（支持创建 **Private 私有仓库**，GitHub Free 每月自带免费 macOS Actions 构建时长）：
   ```bash
   git remote add origin https://github.com/<你的用户名>/ai_camera.git
   git push -u origin main
   ```
2. **云端自动构建无签名 `.ipa`**：
   - 打开 GitHub 仓库 → **Actions** → **Build Unsigned iOS IPA**（推送到 `main` 会自动触发，也可点击右上角 **Run workflow** 手动触发）。
   - 工作流在 Apple Silicon `macos-26` 上自动运行全部 `LuminaCore` 单测（`swift run LuminaTestRunner` + `swift test`）并编译打包 `LuminaCamera-unsigned.ipa`。
   - 构建完成后，在页面底部 **Artifacts** 点击下载 **`LuminaCamera-unsigned-ipa`** 并解压得到 `LuminaCamera-unsigned.ipa`。
3. **用 Sideloadly 签名装入 iPhone**：
   - 在 Mac 或 Windows 下载安装免费工具 [Sideloadly](https://sideloadly.io/)，用数据线连接 **iPhone 16** 或 **iPhone 18 Pro** 并在手机上点击「信任此电脑」。
   - 将 `LuminaCamera-unsigned.ipa` 拖入 Sideloadly，在 **Apple Account** 输入你的**普通免费 Apple ID**（本工程不包含任何 iCloud/Push/App Groups 等付费专属权限，`SwiftData` 强制纯本地存储，免费账号 100% 兼容）。
   - 建议保持默认自动 Bundle ID，并开启 **Wi-Fi 自动续签**（免费 Apple ID 证书有效期 7 天，连同一 Wi-Fi 自动续签无需反复插线）。
   - 点击 **Start** 等待安装完成。
4. **iPhone 首次打开设置**：
   - **开启开发者模式**（iOS 18+ 首次侧载必做）：iPhone **设置 → 隐私与安全性 → 开发者模式** → 开启并按提示重启。
   - **信任个人证书**：iPhone **设置 → 通用 → VPN 与设备管理** → 点选你的 Apple ID → **信任**。
   - 回到桌面打开 **Lumina** → 点击右上角 **⚙ 设置** → 填入 DeepSeek API Key 即可开拍！

---

## Building & Running Tests

### 1. Run Cross-Platform Core Build & Unit Tests (macOS CLI / CLT or Xcode)

`LuminaCore` is 100% cross-platform between macOS 14+ and iOS 18+ (zero UIKit/AppKit dependencies).

```bash
# Build LuminaCore library
swift build

# Run the native standalone test runner (works even on CommandLineTools-only Macs without Xcode.app)
swift run LuminaTestRunner

# Run filtered tests
swift run LuminaTestRunner --filter ExposureSolver

# On a Mac with Xcode.app installed, run full XCTest target
swift test
```

### 2. Open in Xcode & Sign to iPhone 16 / iPhone 18 Pro

1. Open `LuminaCamera.xcodeproj` in **Xcode 16+** (or regenerate anytime with `xcodegen generate` from `project.yml`).
2. Select the `LuminaCamera` target -> **Signing & Capabilities** -> pick your Apple Developer Team (Automatic Signing is pre-enabled).
3. Connect your **iPhone 16** or **iPhone 18 Pro** via USB, select it as the run destination, and press **Cmd+R**.
4. *(Optional — iPhone 18 Pro Physical Variable Aperture SDK)*: `VariableApertureBridge.swift` compiles cleanly on Xcode 16 (iOS 18 SDK) out of the box and dynamically activates native physical iris controls on iPhone 18 Pro runtimes via runtime selector dispatch (or direct SDK compilation when built with the corresponding newer iOS SDK / `-DLUMINA_VARIABLE_APERTURE_SDK`).

---

## DeepSeek V4.1 Flash Setup

1. Launch **Lumina** on your iPhone — the viewfinder opens immediately without any login gate.
2. Tap the **Settings (`⚙`)** button in the top-right corner of the viewfinder.
3. Paste your DeepSeek API Key (`sk-...`) — it is encrypted and stored exclusively in the iOS Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
4. Verify or customize:
   - **Base URL**: `https://api.deepseek.com` (supports OpenAI-compatible custom proxy URLs)
   - **Model**: `deepseek-flash`
   - **Darkroom Thinking**: Enabled (`low` effort recommended; Viewfinder Director always forces `thinking: disabled` for sub-second response)
5. Tap **Test Connection** to confirm end-to-end reachability and inspect latency.
6. Scroll down to **Hardware Capability Inspector** to inspect the live `CameraCapabilityProfile` probed from your active iPhone lens.
