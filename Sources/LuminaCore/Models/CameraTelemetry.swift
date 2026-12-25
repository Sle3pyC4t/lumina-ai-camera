import Foundation

/// Real-time optical, exposure, white-balance, and histogram clipping telemetry sampled from the camera.
/// Attached alongside preview frames sent to DeepSeek so the AI director sees absolute lighting conditions.
public struct CameraTelemetry: Codable, Equatable, Hashable, Sendable {
    /// Current sensor ISO sensitivity.
    public let iso: Float
    /// Current shutter duration in seconds (e.g., `0.01667` for 1/60s).
    public let shutterSeconds: Double
    /// Current physical lens aperture (f-number, e.g. `1.6`, `1.48`, `2.8`).
    public let aperture: Float
    /// Current exposure compensation bias in EV.
    public let evBias: Float
    /// System auto-exposure metering offset in EV (`0.0` indicates balanced metering).
    public let exposureTargetOffset: Float
    /// Current zoom factor relative to the 1.0x main camera (`0.5`, `1.0`, `2.0`, `4.0`, `8.0`).
    public let zoomFactor: Double
    /// 35mm-equivalent focal length in millimeters (`13`, `24`, `48`, `100`, etc.).
    public let equivalentFocalLengthMM: Int
    /// Estimated scene color temperature in Kelvin derived from white-balance gains.
    public let kelvin: Float
    /// Estimated green-magenta tint shift (`-150 ... +150`).
    public let tint: Float
    /// Normalized lens focus position (`0.0` = closest macro, `1.0` = infinity).
    public let focusLensPosition: Float
    /// Percentage of pixels with luma > 0.98 (`0.0 ... 100.0`).
    public let highlightClipPct: Float
    /// Percentage of pixels with luma < 0.02 (`0.0 ... 100.0`).
    public let shadowClipPct: Float
    /// Mean frame luminance (`0.0 ... 1.0`).
    public let meanLuma: Float

    public init(
        iso: Float = 100.0,
        shutterSeconds: Double = 1.0 / 120.0,
        aperture: Float = 1.6,
        evBias: Float = 0.0,
        exposureTargetOffset: Float = 0.0,
        zoomFactor: Double = 1.0,
        equivalentFocalLengthMM: Int = 24,
        kelvin: Float = 5500.0,
        tint: Float = 0.0,
        focusLensPosition: Float = 0.5,
        highlightClipPct: Float = 0.0,
        shadowClipPct: Float = 0.0,
        meanLuma: Float = 0.5
    ) {
        self.iso = iso.isFinite && iso > 0 ? iso : 100.0
        self.shutterSeconds = shutterSeconds.isFinite && shutterSeconds > 0 ? shutterSeconds : (1.0 / 120.0)
        self.aperture = aperture.isFinite && aperture > 0 ? aperture : 1.8
        self.evBias = evBias.isFinite ? evBias : 0.0
        self.exposureTargetOffset = exposureTargetOffset.isFinite ? exposureTargetOffset : 0.0
        self.zoomFactor = zoomFactor.isFinite && zoomFactor > 0 ? zoomFactor : 1.0
        self.equivalentFocalLengthMM = max(1, equivalentFocalLengthMM)
        self.kelvin = kelvin.isFinite ? min(max(kelvin, 1500.0), 15_000.0) : 5500.0
        self.tint = tint.isFinite ? min(max(tint, -150.0), 150.0) : 0.0
        self.focusLensPosition = focusLensPosition.isFinite ? min(max(focusLensPosition, 0.0), 1.0) : 0.5
        self.highlightClipPct = highlightClipPct.isFinite ? min(max(highlightClipPct, 0.0), 100.0) : 0.0
        self.shadowClipPct = shadowClipPct.isFinite ? min(max(shadowClipPct, 0.0), 100.0) : 0.0
        self.meanLuma = meanLuma.isFinite ? min(max(meanLuma, 0.0), 1.0) : 0.5
    }

    /// Linear sensor exposure factor `K = (t * ISO) / N^2`.
    public var linearExposureFactor: Double {
        let n = Double(max(aperture, 0.5))
        return (shutterSeconds * Double(iso)) / (n * n)
    }

    /// Human-readable shutter speed label for viewfinder HUD display (e.g. `"1/250s"` or `"0.5s"`).
    public var formattedShutterSpeed: String {
        guard shutterSeconds > 0, shutterSeconds.isFinite else { return "1/60s" }
        if shutterSeconds >= 0.5 {
            return String(format: "%.1fs", shutterSeconds)
        }
        let denominator = max(1, Int((1.0 / shutterSeconds).rounded()))
        return "1/\(denominator)s"
    }

    /// Neutral baseline telemetry fixture for tests and SwiftUI previews.
    public static let neutral = CameraTelemetry()
}
