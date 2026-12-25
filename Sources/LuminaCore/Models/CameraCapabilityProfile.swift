import Foundation

/// Runtime hardware capability snapshot probed dynamically from the active camera device/lens.
/// Sent to DeepSeek as a hard boundary contract and consumed by `ExposureSolver` to enforce
/// device-safe physical limits without ever branching on hardcoded device model identifiers.
public struct CameraCapabilityProfile: Codable, Equatable, Hashable, Sendable {
    /// Descriptive device/lens class string for logging & diagnostics only (never for branching logic).
    public let deviceClass: String
    /// Optical / in-sensor zoom factors available to the user & AI director (relative to 1x main lens).
    /// Example: iPhone 16 `[0.5, 1.0, 2.0]`; iPhone 18 Pro `[0.5, 1.0, 2.0, 4.0, 8.0]`.
    public let availableZoomFactors: [Double]
    /// Minimum sensor ISO supported by the active format.
    public let minISO: Float
    /// Maximum sensor ISO supported by the active format.
    public let maxISO: Float
    /// Fastest (shortest) shutter duration in seconds supported by the active format (e.g. 1/80000).
    public let minShutterSeconds: Double
    /// Slowest (longest) shutter duration in seconds permitted for capture (default handheld upper bound <= 1.0s).
    public let maxShutterSeconds: Double
    /// Minimum exposure compensation bias supported by the active device (in EV).
    public let minExposureTargetBias: Float
    /// Maximum exposure compensation bias supported by the active device (in EV).
    public let maxExposureTargetBias: Float
    /// Maximum per-channel white balance gain supported by the active device (typically 4.0).
    public let maxWhiteBalanceGain: Float
    /// True when the active lens supports physical variable aperture control (e.g., iPhone 18 Pro main lens).
    public let supportsVariableAperture: Bool
    /// Physical aperture stops supported on the active lens, sorted wide-to-narrow (e.g. `[1.48, 1.8, 2.8, 4.0]`).
    /// Empty when `supportsVariableAperture` is `false`.
    public let supportedApertureStops: [Float]
    /// Active lens fixed physical aperture (or widest/current physical aperture when variable aperture is active).
    public let fixedAperture: Float
    /// True when Apple ProRAW capture is supported on the current output configuration.
    public let supportsProRAW: Bool
    /// True when the active lens has optical image stabilization (OIS / sensor-shift OIS).
    public let hasOpticalImageStabilization: Bool
    /// 35mm equivalent focal length (in mm) at 1.0x main zoom factor (e.g. 26mm on iPhone 16, 24mm on iPhone 18 Pro).
    public let baseEquivalentFocalLengthMM: Double

    public init(
        deviceClass: String,
        availableZoomFactors: [Double],
        minISO: Float,
        maxISO: Float,
        minShutterSeconds: Double,
        maxShutterSeconds: Double,
        minExposureTargetBias: Float = -8.0,
        maxExposureTargetBias: Float = 8.0,
        maxWhiteBalanceGain: Float = 4.0,
        supportsVariableAperture: Bool,
        supportedApertureStops: [Float],
        fixedAperture: Float,
        supportsProRAW: Bool,
        hasOpticalImageStabilization: Bool = true,
        baseEquivalentFocalLengthMM: Double = 24.0
    ) {
        self.deviceClass = deviceClass
        let sanitizedZooms = availableZoomFactors.filter { $0.isFinite && $0 > 0 }.sorted()
        self.availableZoomFactors = sanitizedZooms.isEmpty ? [1.0] : sanitizedZooms
        self.minISO = max(1.0, min(minISO, maxISO))
        self.maxISO = max(self.minISO, maxISO)
        self.minShutterSeconds = max(1e-6, min(minShutterSeconds, maxShutterSeconds))
        self.maxShutterSeconds = max(self.minShutterSeconds, maxShutterSeconds)
        self.minExposureTargetBias = min(minExposureTargetBias, maxExposureTargetBias)
        self.maxExposureTargetBias = max(minExposureTargetBias, maxExposureTargetBias)
        self.maxWhiteBalanceGain = max(1.0, maxWhiteBalanceGain)
        let validStops = supportedApertureStops.filter { $0.isFinite && $0 > 0 }.sorted()
        self.supportsVariableAperture = supportsVariableAperture && !validStops.isEmpty
        self.supportedApertureStops = self.supportsVariableAperture ? validStops : []
        self.fixedAperture = fixedAperture.isFinite && fixedAperture > 0 ? fixedAperture : 1.8
        self.supportsProRAW = supportsProRAW
        self.hasOpticalImageStabilization = hasOpticalImageStabilization
        self.baseEquivalentFocalLengthMM = baseEquivalentFocalLengthMM.isFinite && baseEquivalentFocalLengthMM > 0
            ? baseEquivalentFocalLengthMM
            : 24.0
    }

    // MARK: - Codable (tolerant defaults for optional capability metadata)

    private enum CodingKeys: String, CodingKey {
        case deviceClass
        case availableZoomFactors
        case minISO
        case maxISO
        case minShutterSeconds
        case maxShutterSeconds
        case minExposureTargetBias
        case maxExposureTargetBias
        case maxWhiteBalanceGain
        case supportsVariableAperture
        case supportedApertureStops
        case fixedAperture
        case supportsProRAW
        case hasOpticalImageStabilization
        case baseEquivalentFocalLengthMM
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let deviceClass = (try? container.decode(String.self, forKey: .deviceClass)) ?? "UnknownCamera"
        let availableZoomFactors = (try? container.decode([Double].self, forKey: .availableZoomFactors)) ?? [1.0]
        let minISO = container.decodeLossyFloat(forKey: .minISO) ?? 34.0
        let maxISO = container.decodeLossyFloat(forKey: .maxISO) ?? 3072.0
        let minShutterSeconds = container.decodeLossyDouble(forKey: .minShutterSeconds) ?? (1.0 / 80_000.0)
        let maxShutterSeconds = container.decodeLossyDouble(forKey: .maxShutterSeconds) ?? 1.0
        let minBias = container.decodeLossyFloat(forKey: .minExposureTargetBias) ?? -8.0
        let maxBias = container.decodeLossyFloat(forKey: .maxExposureTargetBias) ?? 8.0
        let maxWBGain = container.decodeLossyFloat(forKey: .maxWhiteBalanceGain) ?? 4.0
        let supportsVar = (try? container.decode(Bool.self, forKey: .supportsVariableAperture)) ?? false
        let stops = (try? container.decode([Float].self, forKey: .supportedApertureStops)) ?? []
        let fixedAperture = container.decodeLossyFloat(forKey: .fixedAperture) ?? (stops.first ?? 1.8)
        let supportsProRAW = (try? container.decode(Bool.self, forKey: .supportsProRAW)) ?? false
        let hasOIS = (try? container.decode(Bool.self, forKey: .hasOpticalImageStabilization)) ?? true
        let baseFocal = container.decodeLossyDouble(forKey: .baseEquivalentFocalLengthMM) ?? 24.0

        self.init(
            deviceClass: deviceClass,
            availableZoomFactors: availableZoomFactors,
            minISO: minISO,
            maxISO: maxISO,
            minShutterSeconds: minShutterSeconds,
            maxShutterSeconds: maxShutterSeconds,
            minExposureTargetBias: minBias,
            maxExposureTargetBias: maxBias,
            maxWhiteBalanceGain: maxWBGain,
            supportsVariableAperture: supportsVar,
            supportedApertureStops: stops,
            fixedAperture: fixedAperture,
            supportsProRAW: supportsProRAW,
            hasOpticalImageStabilization: hasOIS,
            baseEquivalentFocalLengthMM: baseFocal
        )
    }

    // MARK: - Dynamic Probing Factory

    /// Constructs a `CameraCapabilityProfile` purely from runtime-probed hardware values
    /// (e.g., `AVCaptureDevice` + `AVCaptureDevice.Format` + `AVCapturePhotoOutput`),
    /// without inspecting device model identifiers.
    public static func fromDynamicProbe(
        deviceClass: String,
        availableZoomFactors: [Double],
        minISO: Float,
        maxISO: Float,
        minShutterSeconds: Double,
        maxShutterSeconds: Double,
        minExposureTargetBias: Float = -8.0,
        maxExposureTargetBias: Float = 8.0,
        maxWhiteBalanceGain: Float = 4.0,
        minLensAperture: Float,
        maxLensAperture: Float,
        currentLensAperture: Float,
        supportsCustomApertureExposure: Bool,
        probedApertureStops: [Float] = [],
        supportsProRAW: Bool,
        hasOpticalImageStabilization: Bool = true,
        baseEquivalentFocalLengthMM: Double = 24.0
    ) -> CameraCapabilityProfile {
        let isVariable = supportsCustomApertureExposure && minLensAperture > 0 && (maxLensAperture - minLensAperture) > 0.05
        let resolvedStops: [Float]
        if isVariable {
            let validProbed = probedApertureStops
                .filter { $0.isFinite && $0 >= minLensAperture - 0.01 && $0 <= maxLensAperture + 0.01 }
                .sorted()
            if !validProbed.isEmpty {
                resolvedStops = validProbed
            } else {
                // Default canonical physical blade stops bounded by probed range
                let standardStops: [Float] = [1.48, 1.8, 2.8, 4.0].filter {
                    $0 >= minLensAperture - 0.01 && $0 <= maxLensAperture + 0.01
                }
                resolvedStops = standardStops.isEmpty ? [minLensAperture, maxLensAperture] : standardStops
            }
        } else {
            resolvedStops = []
        }

        let effectiveFixedAperture = currentLensAperture > 0 ? currentLensAperture : max(minLensAperture, 1.0)
        return CameraCapabilityProfile(
            deviceClass: deviceClass,
            availableZoomFactors: availableZoomFactors,
            minISO: minISO,
            maxISO: maxISO,
            minShutterSeconds: minShutterSeconds,
            maxShutterSeconds: maxShutterSeconds,
            minExposureTargetBias: minExposureTargetBias,
            maxExposureTargetBias: maxExposureTargetBias,
            maxWhiteBalanceGain: maxWhiteBalanceGain,
            supportsVariableAperture: isVariable,
            supportedApertureStops: resolvedStops,
            fixedAperture: effectiveFixedAperture,
            supportsProRAW: supportsProRAW,
            hasOpticalImageStabilization: hasOpticalImageStabilization,
            baseEquivalentFocalLengthMM: baseEquivalentFocalLengthMM
        )
    }

    // MARK: - Capability Queries

    /// Minimum optical/supported zoom factor.
    public var minZoomFactor: Double {
        availableZoomFactors.first ?? 1.0
    }

    /// Maximum optical/in-sensor zoom factor advertised to the AI director.
    public var maxZoomFactor: Double {
        availableZoomFactors.last ?? 1.0
    }

    /// Clamps a requested zoom factor into the device's supported zoom range.
    public func clampedZoomFactor(_ requested: Double) -> Double {
        guard requested.isFinite else { return 1.0 }
        return min(max(requested, minZoomFactor), maxZoomFactor)
    }

    /// Snaps a target aperture to the closest physical stop if variable aperture is supported.
    /// Returns `nil` when the active lens has a fixed aperture.
    public func nearestSupportedAperture(to target: Float) -> Float? {
        guard supportsVariableAperture, !supportedApertureStops.isEmpty, target.isFinite else {
            return nil
        }
        // Compare in photographic stop space (log2 of f-number) for perceptually uniform snapping.
        let safeTarget = max(target, 0.5)
        let targetLog = log2(Double(safeTarget))
        return supportedApertureStops.min { lhs, rhs in
            abs(log2(Double(lhs)) - targetLog) < abs(log2(Double(rhs)) - targetLog)
        }
    }

    /// Narrowest (highest f-number) physical aperture available on the active lens.
    public var narrowestAperture: Float {
        if supportsVariableAperture, let maxStop = supportedApertureStops.max() {
            return maxStop
        }
        return fixedAperture
    }

    /// Widest (lowest f-number) physical aperture available on the active lens.
    public var widestAperture: Float {
        if supportsVariableAperture, let minStop = supportedApertureStops.min() {
            return minStop
        }
        return fixedAperture
    }

    // MARK: - Factory Presets (Tests, Previews & Simulation)

    /// iPhone 16 — Main 26mm f/1.6 fixed-aperture camera (dual-wide system: 0.5x / 1x / 2x).
    public static let iPhone16Main = CameraCapabilityProfile(
        deviceClass: "iPhone 16 (Main 26mm)",
        availableZoomFactors: [0.5, 1.0, 2.0],
        minISO: 34.0,
        maxISO: 3072.0,
        minShutterSeconds: 1.0 / 80_000.0,
        maxShutterSeconds: 1.0,
        minExposureTargetBias: -8.0,
        maxExposureTargetBias: 8.0,
        maxWhiteBalanceGain: 4.0,
        supportsVariableAperture: false,
        supportedApertureStops: [],
        fixedAperture: 1.6,
        supportsProRAW: false,
        hasOpticalImageStabilization: true,
        baseEquivalentFocalLengthMM: 26.0
    )

    /// iPhone 16 — Ultra-Wide 13mm f/2.2 fixed-aperture camera.
    public static let iPhone16UltraWide = CameraCapabilityProfile(
        deviceClass: "iPhone 16 (Ultra Wide 13mm)",
        availableZoomFactors: [0.5, 1.0, 2.0],
        minISO: 34.0,
        maxISO: 2304.0,
        minShutterSeconds: 1.0 / 40_000.0,
        maxShutterSeconds: 1.0,
        minExposureTargetBias: -8.0,
        maxExposureTargetBias: 8.0,
        maxWhiteBalanceGain: 4.0,
        supportsVariableAperture: false,
        supportedApertureStops: [],
        fixedAperture: 2.2,
        supportsProRAW: false,
        hasOpticalImageStabilization: false,
        baseEquivalentFocalLengthMM: 26.0
    )

    /// iPhone 18 Pro — Main 24mm camera with 6-blade physical variable aperture (f/1.48, f/1.8, f/2.8, f/4.0).
    public static let iPhone18ProMain = CameraCapabilityProfile(
        deviceClass: "iPhone 18 Pro (Main 24mm Variable Aperture)",
        availableZoomFactors: [0.5, 1.0, 2.0, 4.0, 8.0],
        minISO: 25.0,
        maxISO: 6400.0,
        minShutterSeconds: 1.0 / 80_000.0,
        maxShutterSeconds: 1.0,
        minExposureTargetBias: -8.0,
        maxExposureTargetBias: 8.0,
        maxWhiteBalanceGain: 4.0,
        supportsVariableAperture: true,
        supportedApertureStops: [1.48, 1.8, 2.8, 4.0],
        fixedAperture: 1.48,
        supportsProRAW: true,
        hasOpticalImageStabilization: true,
        baseEquivalentFocalLengthMM: 24.0
    )

    /// iPhone 18 Pro — Ultra-Wide 13mm f/2.2 fixed-aperture camera.
    public static let iPhone18ProUltraWide = CameraCapabilityProfile(
        deviceClass: "iPhone 18 Pro (Ultra Wide 13mm)",
        availableZoomFactors: [0.5, 1.0, 2.0, 4.0, 8.0],
        minISO: 34.0,
        maxISO: 3072.0,
        minShutterSeconds: 1.0 / 50_000.0,
        maxShutterSeconds: 1.0,
        minExposureTargetBias: -8.0,
        maxExposureTargetBias: 8.0,
        maxWhiteBalanceGain: 4.0,
        supportsVariableAperture: false,
        supportedApertureStops: [],
        fixedAperture: 2.2,
        supportsProRAW: true,
        hasOpticalImageStabilization: false,
        baseEquivalentFocalLengthMM: 24.0
    )

    /// iPhone 18 Pro — Telephoto 100mm (4x) f/2.8 fixed-aperture camera.
    public static let iPhone18ProTelephoto = CameraCapabilityProfile(
        deviceClass: "iPhone 18 Pro (Telephoto 100mm)",
        availableZoomFactors: [0.5, 1.0, 2.0, 4.0, 8.0],
        minISO: 34.0,
        maxISO: 3200.0,
        minShutterSeconds: 1.0 / 60_000.0,
        maxShutterSeconds: 1.0,
        minExposureTargetBias: -8.0,
        maxExposureTargetBias: 8.0,
        maxWhiteBalanceGain: 4.0,
        supportsVariableAperture: false,
        supportedApertureStops: [],
        fixedAperture: 2.8,
        supportsProRAW: true,
        hasOpticalImageStabilization: true,
        baseEquivalentFocalLengthMM: 24.0
    )

    /// Convenience preset selector matching the active lens for a given zoom factor on iPhone 16.
    public static func iPhone16(forZoom zoom: Double = 1.0) -> CameraCapabilityProfile {
        zoom < 1.0 ? .iPhone16UltraWide : .iPhone16Main
    }

    /// Convenience preset selector matching the active lens for a given zoom factor on iPhone 18 Pro.
    public static func iPhone18Pro(forZoom zoom: Double = 1.0) -> CameraCapabilityProfile {
        if zoom < 1.0 {
            return .iPhone18ProUltraWide
        } else if zoom >= 4.0 {
            return .iPhone18ProTelephoto
        } else {
            return .iPhone18ProMain
        }
    }
}
