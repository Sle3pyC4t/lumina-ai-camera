@preconcurrency import AVFoundation
import CoreMedia
import Foundation
import ObjectiveC

/// Snapshot of physical variable-aperture hardware capabilities probed dynamically
/// from an active `AVCaptureDevice` / `AVCaptureDevice.Format` at runtime.
public struct VariableApertureCapabilities: Equatable, Hashable, Sendable {
    /// True when the active physical lens and OS runtime support custom physical aperture control.
    public let isSupported: Bool
    /// Widest physical f-number supported by the active lens (e.g., `1.48` on iPhone 18 Pro main).
    public let minAperture: Float
    /// Narrowest physical f-number supported by the active lens (e.g., `4.0` on iPhone 18 Pro main).
    public let maxAperture: Float
    /// Current physical f-number reported by `AVCaptureDevice.lensAperture`.
    public let currentAperture: Float
    /// Discrete physical blade stops supported by the active lens, sorted wide-to-narrow.
    /// Empty when `isSupported` is `false`.
    public let supportedStops: [Float]

    public init(
        isSupported: Bool,
        minAperture: Float,
        maxAperture: Float,
        currentAperture: Float,
        supportedStops: [Float]
    ) {
        let safeCurrent = (currentAperture.isFinite && currentAperture > 0) ? currentAperture : 1.8
        let safeMin = (minAperture.isFinite && minAperture > 0) ? minAperture : safeCurrent
        let safeMax = (maxAperture.isFinite && maxAperture >= safeMin) ? maxAperture : safeMin
        let validStops = supportedStops
            .filter { $0.isFinite && $0 > 0 }
            .sorted()

        self.isSupported = isSupported && !validStops.isEmpty && (safeMax - safeMin) > 0.05
        self.minAperture = safeMin
        self.maxAperture = safeMax
        self.currentAperture = safeCurrent
        self.supportedStops = self.isSupported ? validStops : []
    }

    public static func fixed(aperture: Float) -> VariableApertureCapabilities {
        let safe = (aperture.isFinite && aperture > 0) ? aperture : 1.8
        return VariableApertureCapabilities(
            isSupported: false,
            minAperture: safe,
            maxAperture: safe,
            currentAperture: safe,
            supportedStops: []
        )
    }
}

/// Outcome of applying custom exposure settings through `VariableApertureBridge`.
public enum ApertureExposureApplicationResult: Equatable, Sendable {
    /// Physical variable aperture blades were driven directly to the returned f-stop.
    case appliedPhysicalAperture(Float)
    /// Active lens or OS does not support custom physical aperture; applied fixed-aperture custom exposure.
    case appliedFixedApertureFallback
}

/// Crash-safe compile-time & Objective-C runtime bridge for iPhone 18 Pro physical variable aperture
/// (`f/1.48`, `f/1.8`, `f/2.8`, `f/4.0`).
///
/// Design guarantees:
/// - Compiles cleanly on Xcode 16 (iOS 18 SDK) AND Xcode 26/27 (iOS 26+ SDK) from a single source file.
/// - When compiled with `-DLUMINA_VARIABLE_APERTURE_SDK` on a Swift 6.2+ toolchain exposing native
///   variable-aperture headers, calls the native Swift SDK symbols directly.
/// - Otherwise dynamically inspects Objective-C `Method` type encodings (`method_copyReturnType`,
///   `method_getNumberOfArguments`, `method_copyArgumentType`) BEFORE any `unsafeBitCast` IMP call,
///   supporting both `Float` (`'f'`) and `Double` (`'d'`) ABI encodings safely without register corruption.
/// - Strictly clamps `CMTime` duration, `ISO`, and `lensAperture` before any AVFoundation call to prevent
///   uncatchable Objective-C `NSInvalidArgumentException` crashes.
public enum VariableApertureBridge {

    /// Canonical 6-blade physical aperture stops for iPhone 18 Pro main camera.
    public static let canonicalIPhone18ProStops: [Float] = [1.48, 1.8, 2.8, 4.0]

    // Objective-C selector candidates matching Apple AVFoundation naming conventions.
    private static var minApertureSelector: Selector {
        NSSelectorFromString("minLensAperture")
    }
    private static var maxApertureSelector: Selector {
        NSSelectorFromString("maxLensAperture")
    }
    private static var supportedStopsSelectors: [Selector] {
        [
            NSSelectorFromString("supportedLensApertures"),
            NSSelectorFromString("supportedApertureStops")
        ]
    }
    private static var supportsCustomApertureSelectors: [Selector] {
        [
            NSSelectorFromString("supportsExposureModeCustomWithLensAperture:duration:ISO:"),
            NSSelectorFromString("supportsExposureModeCustomWithLensAperture:duration:iso:"),
            NSSelectorFromString("isExposureModeCustomSupportedWithLensAperture:duration:ISO:")
        ]
    }
    private static var setCustomApertureSelectors: [Selector] {
        [
            NSSelectorFromString("setExposureModeCustomWithLensAperture:duration:ISO:completionHandler:"),
            NSSelectorFromString("setExposureModeCustomWithLensAperture:duration:iso:completionHandler:")
        ]
    }

    // MARK: - Dynamic Probing

    /// Probes physical variable-aperture capability and supported stops dynamically from `device` / `format`.
    /// Never branches on device model strings.
    public static func probeCapabilities(
        for device: AVCaptureDevice,
        format: AVCaptureDevice.Format? = nil
    ) -> VariableApertureCapabilities {
        let activeFormat = format ?? device.activeFormat
        let currentAperture = sanitizeAperture(device.lensAperture, fallback: 1.8)

        let probedMin = probeMinLensAperture(device: device, format: activeFormat) ?? currentAperture
        let probedMax = probeMaxLensAperture(device: device, format: activeFormat) ?? currentAperture

        guard probedMin > 0, probedMax > probedMin + 0.05 else {
            return .fixed(aperture: currentAperture)
        }

        // Verify the runtime can actually execute custom aperture exposure with a verified ABI signature.
        let sampleDuration = clampedDuration(
            CMTime(seconds: 1.0 / 120.0, preferredTimescale: 1_000_000_000),
            for: activeFormat
        )
        let sampleISO = clampedISO(max(activeFormat.minISO, 100.0), for: activeFormat)

        guard hasVerifiedSetCustomApertureMethod(on: device) else {
            return .fixed(aperture: currentAperture)
        }

        let probedStops = probeSupportedStops(
            device: device,
            format: activeFormat,
            minAperture: probedMin,
            maxAperture: probedMax,
            sampleDuration: sampleDuration,
            sampleISO: sampleISO
        )

        guard !probedStops.isEmpty else {
            return .fixed(aperture: currentAperture)
        }

        return VariableApertureCapabilities(
            isSupported: true,
            minAperture: probedMin,
            maxAperture: probedMax,
            currentAperture: currentAperture,
            supportedStops: probedStops
        )
    }

    /// Queries whether the active lens/format supports custom exposure at the given aperture, duration, and ISO.
    public static func supportsCustomApertureExposure(
        device: AVCaptureDevice,
        format: AVCaptureDevice.Format? = nil,
        aperture: Float,
        duration: CMTime,
        iso: Float
    ) -> Bool {
        guard aperture.isFinite, aperture > 0 else { return false }
        let activeFormat = format ?? device.activeFormat
        let safeDuration = clampedDuration(duration, for: activeFormat)
        let safeISO = clampedISO(iso, for: activeFormat)

        #if compiler(>=6.2) && LUMINA_VARIABLE_APERTURE_SDK
        return activeFormat.supportsExposureModeCustom(
            lensAperture: aperture,
            duration: safeDuration,
            iso: safeISO
        )
        #else
        if let supported = invokeSupportsCustomExposure(
            on: activeFormat,
            aperture: aperture,
            duration: safeDuration,
            iso: safeISO
        ) {
            return supported
        }
        if let supported = invokeSupportsCustomExposure(
            on: device,
            aperture: aperture,
            duration: safeDuration,
            iso: safeISO
        ) {
            return supported
        }
        // If the OS exposes min/max aperture range and a verified setter method without a dedicated
        // support query selector, validate against the probed aperture bounds.
        if let minA = probeMinLensAperture(device: device, format: activeFormat),
           let maxA = probeMaxLensAperture(device: device, format: activeFormat),
           maxA > minA + 0.05,
           hasVerifiedSetCustomApertureMethod(on: device) {
            return aperture >= (minA - 0.01) && aperture <= (maxA + 0.01)
        }
        return false
        #endif
    }

    /// Snaps a requested f-number to the nearest supported physical stop in photographic log2 space.
    public static func nearestSupportedStop(
        to requested: Float,
        in capabilities: VariableApertureCapabilities
    ) -> Float? {
        guard capabilities.isSupported,
              !capabilities.supportedStops.isEmpty,
              requested.isFinite,
              requested > 0 else {
            return nil
        }
        let targetLog = log2(Double(max(requested, 0.5)))
        return capabilities.supportedStops.min { lhs, rhs in
            abs(log2(Double(lhs)) - targetLog) < abs(log2(Double(rhs)) - targetLog)
        }
    }

    // MARK: - Safe Custom Exposure Application

    /// Applies custom exposure atomically to `device` (caller MUST already hold `device.lockForConfiguration()`).
    ///
    /// - If `lensAperture` is provided and the active lens supports physical variable aperture, snaps/clamps
    ///   to a valid stop and invokes `setExposureModeCustom(lensAperture:duration:iso:completionHandler:)`.
    /// - Otherwise degrades cleanly to `device.setExposureModeCustom(duration:iso:completionHandler:)`.
    @discardableResult
    public static func applyCustomExposure(
        on device: AVCaptureDevice,
        lensAperture: Float?,
        duration: CMTime,
        iso: Float,
        completionHandler: ((CMTime) -> Void)? = nil
    ) -> ApertureExposureApplicationResult {
        let activeFormat = device.activeFormat
        let safeDuration = clampedDuration(duration, for: activeFormat)
        let safeISO = clampedISO(iso, for: activeFormat)

        if let requestedAperture = lensAperture, requestedAperture.isFinite, requestedAperture > 0 {
            let capabilities = probeCapabilities(for: device, format: activeFormat)
            if capabilities.isSupported {
                let targetAperture = nearestSupportedStop(to: requestedAperture, in: capabilities)
                    ?? min(max(requestedAperture, capabilities.minAperture), capabilities.maxAperture)

                if supportsCustomApertureExposure(
                    device: device,
                    format: activeFormat,
                    aperture: targetAperture,
                    duration: safeDuration,
                    iso: safeISO
                ) {
                    if invokeSetCustomExposure(
                        on: device,
                        aperture: targetAperture,
                        duration: safeDuration,
                        iso: safeISO,
                        completionHandler: completionHandler
                    ) {
                        return .appliedPhysicalAperture(targetAperture)
                    }
                }
            }
        }

        // Universal fallback for fixed-aperture lenses (iPhone 16, iPhone 18 Pro UW/Telephoto)
        if device.isExposureModeSupported(.custom) {
            device.setExposureModeCustom(
                duration: safeDuration,
                iso: safeISO,
                completionHandler: completionHandler
            )
        }
        return .appliedFixedApertureFallback
    }

    // MARK: - Hardware Bounds Clamping Helpers

    /// Strictly clamps a `CMTime` shutter duration into `[format.minExposureDuration, format.maxExposureDuration]`.
    public static func clampedDuration(_ duration: CMTime, for format: AVCaptureDevice.Format) -> CMTime {
        let minDuration = format.minExposureDuration
        let maxDuration = format.maxExposureDuration
        guard duration.isValid, !duration.isIndefinite, duration.seconds.isFinite else {
            return minDuration
        }
        if CMTimeCompare(duration, minDuration) < 0 {
            return minDuration
        }
        if CMTimeCompare(duration, maxDuration) > 0 {
            return maxDuration
        }
        return duration
    }

    /// Strictly clamps sensor ISO into `[format.minISO, format.maxISO]`.
    public static func clampedISO(_ iso: Float, for format: AVCaptureDevice.Format) -> Float {
        let minISO = format.minISO
        let maxISO = max(minISO, format.maxISO)
        guard iso.isFinite else { return minISO }
        return min(max(iso, minISO), maxISO)
    }

    /// Formats a physical f-stop cleanly for UI & Camera Control picker titles (e.g. `1.48` -> `"ƒ/1.48"`, `2.8` -> `"ƒ/2.8"`).
    public static func formatApertureStop(_ fNumber: Float) -> String {
        let hundredths = Int((fNumber * 100.0).rounded())
        if hundredths % 10 != 0 {
            return String(format: "ƒ/%.2f", fNumber)
        }
        return String(format: "ƒ/%.1f", fNumber)
    }

    // MARK: - Private SDK / Objective-C Runtime Bridges (ABI-Verified)

    private static func probeMinLensAperture(
        device: AVCaptureDevice,
        format: AVCaptureDevice.Format
    ) -> Float? {
        #if compiler(>=6.2) && LUMINA_VARIABLE_APERTURE_SDK
        let value = format.minLensAperture
        return (value.isFinite && value > 0) ? value : nil
        #else
        if let value = invokeFloatGetter(on: format, selector: minApertureSelector), value.isFinite, value > 0 {
            return value
        }
        if let value = invokeFloatGetter(on: device, selector: minApertureSelector), value.isFinite, value > 0 {
            return value
        }
        return nil
        #endif
    }

    private static func probeMaxLensAperture(
        device: AVCaptureDevice,
        format: AVCaptureDevice.Format
    ) -> Float? {
        #if compiler(>=6.2) && LUMINA_VARIABLE_APERTURE_SDK
        let value = format.maxLensAperture
        return (value.isFinite && value > 0) ? value : nil
        #else
        if let value = invokeFloatGetter(on: format, selector: maxApertureSelector), value.isFinite, value > 0 {
            return value
        }
        if let value = invokeFloatGetter(on: device, selector: maxApertureSelector), value.isFinite, value > 0 {
            return value
        }
        return nil
        #endif
    }

    private static func probeSupportedStops(
        device: AVCaptureDevice,
        format: AVCaptureDevice.Format,
        minAperture: Float,
        maxAperture: Float,
        sampleDuration: CMTime,
        sampleISO: Float
    ) -> [Float] {
        // 1. Prefer OS-advertised discrete aperture stop list if present.
        if let advertised = invokeNumberArrayGetter(on: format, selectors: supportedStopsSelectors)
            ?? invokeNumberArrayGetter(on: device, selectors: supportedStopsSelectors) {
            let valid = deduplicateStops(
                advertised.filter { $0.isFinite && $0 >= minAperture - 0.01 && $0 <= maxAperture + 0.01 }
            )
            if !valid.isEmpty {
                return valid
            }
        }

        // 2. Dynamically validate canonical iPhone 18 Pro stops + range endpoints against runtime support check.
        var candidates = canonicalIPhone18ProStops.filter {
            $0 >= minAperture - 0.01 && $0 <= maxAperture + 0.01
        }
        candidates.append(minAperture)
        candidates.append(maxAperture)

        return deduplicateStops(candidates).filter { stop in
            supportsCustomApertureExposure(
                device: device,
                format: format,
                aperture: stop,
                duration: sampleDuration,
                iso: sampleISO
            )
        }
    }

    private static func hasVerifiedSetCustomApertureMethod(on device: AVCaptureDevice) -> Bool {
        #if compiler(>=6.2) && LUMINA_VARIABLE_APERTURE_SDK
        return true
        #else
        for selector in setCustomApertureSelectors {
            if let method = verifiedMethod(on: device, selector: selector, expectedArgCount: 6),
               copyReturnEncoding(method) == "v",
               let apertureEnc = copyArgumentEncoding(method, index: 2),
               (apertureEnc == "f" || apertureEnc == "d"),
               isCMTimeEncoding(copyArgumentEncoding(method, index: 3)),
               let isoEnc = copyArgumentEncoding(method, index: 4),
               (isoEnc == "f" || isoEnc == "d"),
               let blockEnc = copyArgumentEncoding(method, index: 5),
               blockEnc.hasPrefix("@") {
                return true
            }
        }
        return false
        #endif
    }

    private static func invokeSetCustomExposure(
        on device: AVCaptureDevice,
        aperture: Float,
        duration: CMTime,
        iso: Float,
        completionHandler: ((CMTime) -> Void)?
    ) -> Bool {
        #if compiler(>=6.2) && LUMINA_VARIABLE_APERTURE_SDK
        device.setExposureModeCustom(
            lensAperture: aperture,
            duration: duration,
            iso: iso,
            completionHandler: completionHandler
        )
        return true
        #else
        typealias CompletionBlock = @convention(block) (CMTime) -> Void
        typealias SetFloatFloatIMP = @convention(c) (AnyObject, Selector, Float, CMTime, Float, CompletionBlock?) -> Void
        typealias SetDoubleFloatIMP = @convention(c) (AnyObject, Selector, Double, CMTime, Float, CompletionBlock?) -> Void
        typealias SetDoubleDoubleIMP = @convention(c) (AnyObject, Selector, Double, CMTime, Double, CompletionBlock?) -> Void

        for selector in setCustomApertureSelectors {
            guard let method = verifiedMethod(on: device, selector: selector, expectedArgCount: 6),
                  copyReturnEncoding(method) == "v",
                  let apertureEnc = copyArgumentEncoding(method, index: 2),
                  isCMTimeEncoding(copyArgumentEncoding(method, index: 3)),
                  let isoEnc = copyArgumentEncoding(method, index: 4),
                  let blockEnc = copyArgumentEncoding(method, index: 5),
                  blockEnc.hasPrefix("@") else {
                continue
            }

            let imp = method_getImplementation(method)
            let block: CompletionBlock? = completionHandler.map { handler in
                { syncTime in handler(syncTime) }
            }

            switch (apertureEnc, isoEnc) {
            case ("f", "f"):
                let fn = unsafeBitCast(imp, to: SetFloatFloatIMP.self)
                fn(device, selector, aperture, duration, iso, block)
                return true
            case ("d", "f"):
                let fn = unsafeBitCast(imp, to: SetDoubleFloatIMP.self)
                fn(device, selector, Double(aperture), duration, iso, block)
                return true
            case ("d", "d"):
                let fn = unsafeBitCast(imp, to: SetDoubleDoubleIMP.self)
                fn(device, selector, Double(aperture), duration, Double(iso), block)
                return true
            default:
                continue
            }
        }
        return false
        #endif
    }

    private static func invokeSupportsCustomExposure(
        on target: AnyObject,
        aperture: Float,
        duration: CMTime,
        iso: Float
    ) -> Bool? {
        typealias SupportsFloatFloatIMP = @convention(c) (AnyObject, Selector, Float, CMTime, Float) -> ObjCBool
        typealias SupportsDoubleFloatIMP = @convention(c) (AnyObject, Selector, Double, CMTime, Float) -> ObjCBool
        typealias SupportsDoubleDoubleIMP = @convention(c) (AnyObject, Selector, Double, CMTime, Double) -> ObjCBool

        for selector in supportsCustomApertureSelectors {
            guard let method = verifiedMethod(on: target, selector: selector, expectedArgCount: 5),
                  let apertureEnc = copyArgumentEncoding(method, index: 2),
                  isCMTimeEncoding(copyArgumentEncoding(method, index: 3)),
                  let isoEnc = copyArgumentEncoding(method, index: 4) else {
                continue
            }
            let retEnc = copyReturnEncoding(method)
            guard retEnc == "B" || retEnc == "c" else { continue }

            let imp = method_getImplementation(method)
            switch (apertureEnc, isoEnc) {
            case ("f", "f"):
                let fn = unsafeBitCast(imp, to: SupportsFloatFloatIMP.self)
                return fn(target, selector, aperture, duration, iso).boolValue
            case ("d", "f"):
                let fn = unsafeBitCast(imp, to: SupportsDoubleFloatIMP.self)
                return fn(target, selector, Double(aperture), duration, iso).boolValue
            case ("d", "d"):
                let fn = unsafeBitCast(imp, to: SupportsDoubleDoubleIMP.self)
                return fn(target, selector, Double(aperture), duration, Double(iso)).boolValue
            default:
                continue
            }
        }
        return nil
    }

    private static func invokeFloatGetter(on target: AnyObject, selector: Selector) -> Float? {
        guard let method = verifiedMethod(on: target, selector: selector, expectedArgCount: 2) else {
            return nil
        }
        let retEnc = copyReturnEncoding(method)

        let imp = method_getImplementation(method)
        switch retEnc {
        case "f":
            typealias FloatGetterIMP = @convention(c) (AnyObject, Selector) -> Float
            let fn = unsafeBitCast(imp, to: FloatGetterIMP.self)
            return fn(target, selector)
        case "d":
            typealias DoubleGetterIMP = @convention(c) (AnyObject, Selector) -> Double
            let fn = unsafeBitCast(imp, to: DoubleGetterIMP.self)
            let value = fn(target, selector)
            return value.isFinite ? Float(value) : nil
        default:
            return nil
        }
    }

    private static func invokeNumberArrayGetter(
        on target: AnyObject,
        selectors: [Selector]
    ) -> [Float]? {
        typealias ArrayGetterIMP = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
        for selector in selectors {
            guard let method = verifiedMethod(on: target, selector: selector, expectedArgCount: 2),
                  copyReturnEncoding(method).hasPrefix("@") else {
                continue
            }
            let imp = method_getImplementation(method)
            let fn = unsafeBitCast(imp, to: ArrayGetterIMP.self)
            if let numbers = fn(target, selector)?.takeUnretainedValue() as? [NSNumber] {
                return numbers.map { $0.floatValue }
            }
        }
        return nil
    }

    // MARK: - Objective-C Method Signature Inspection Helpers

    private static func verifiedMethod(
        on target: AnyObject,
        selector: Selector,
        expectedArgCount: UInt32
    ) -> Method? {
        guard target.responds(to: selector),
              let cls = object_getClass(target),
              let method = class_getInstanceMethod(cls, selector),
              method_getNumberOfArguments(method) == expectedArgCount else {
            return nil
        }
        return method
    }

    private static func copyReturnEncoding(_ method: Method) -> String {
        let raw = method_copyReturnType(method)
        defer { free(raw) }
        return String(cString: raw)
    }

    private static func copyArgumentEncoding(_ method: Method, index: UInt32) -> String? {
        guard let raw = method_copyArgumentType(method, index) else { return nil }
        defer { free(raw) }
        return String(cString: raw)
    }

    private static func isCMTimeEncoding(_ encoding: String?) -> Bool {
        guard let enc = encoding else { return false }
        // Standard Obj-C struct encodings for CMTime on 64-bit Darwin: "{?=qiIq}" or "{CMTime=qiIq}"
        return enc.hasPrefix("{") && enc.contains("=qiIq")
    }

    private static func deduplicateStops(_ stops: [Float]) -> [Float] {
        let sorted = stops.filter { $0.isFinite && $0 > 0 }.sorted()
        var unique: [Float] = []
        for stop in sorted {
            if let last = unique.last, abs(stop - last) < 0.02 {
                continue
            }
            unique.append(stop)
        }
        return unique
    }

    private static func sanitizeAperture(_ value: Float, fallback: Float) -> Float {
        (value.isFinite && value > 0) ? value : fallback
    }
}
