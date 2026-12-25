import AVFoundation
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Pure-Swift procedural mechanical acoustic engine synthesizing 5 ultra-short (`14–42ms`),
/// dry, matte-damped 48kHz 16-bit mono PCM instrument sounds in memory (`< 12 KB` total,
/// zero bundled `.wav`/`.mp3` assets) played through a lightweight 2-voice `AVAudioPlayer` pool.
///
/// Audio safety & etiquette guarantees (`#205` / `#206`):
/// - Uses `AVAudioSession.Category.ambient` with `[.mixWithOthers]` configured lazily ONLY when
///   sound is enabled and speech recognition is inactive — 100% honors the iPhone physical Mute
///   switch and NEVER pauses or ducks background Spotify / Apple Music / podcasts.
/// - `AVAudioPlayer(data:)` 2-voice pool incurs 0% idle CPU and zero background CoreAudio threads,
///   avoiding `AVAudioEngine` Bluetooth HFP/A2DP reconfiguration crashes.
/// - Cooperates with `SpeechCommandRecognizer` via `setSuppressedForSpeech(_:)` with a 200ms
///   post-speech grace window so clicks never bleed into the microphone or fight `.playAndRecord`.
@MainActor
public final class LuminaSoundEngine {

    public static let shared = LuminaSoundEngine()

    public static let enabledDefaultsKey = "lumina.enableSoundEffects"

    public enum SoundKind: CaseIterable, Hashable, Sendable {
        case apertureBladeClick
        case zoomGearTick
        case precisionDetent
        case opticalLockConfirm
        case shutterButtonActuate
    }

    /// Global user preference toggle (`UserDefaults` key `"lumina.enableSoundEffects"`, default `true`).
    public private(set) var isEnabled: Bool

    private var isAppActive: Bool = true
    private var isSuppressedForSpeech: Bool = false
    private var hasConfiguredAmbientSession: Bool = false
    private var isPreparingBuffers: Bool = false

    private var wavBuffers: [SoundKind: Data] = [:]
    private var voicePools: [SoundKind: [AVAudioPlayer]] = [:]
    private var nextVoiceIndex: [SoundKind: Int] = [:]

    private var lastZoomTickTimestamp: TimeInterval = 0
    private var lastDetentTimestamp: TimeInterval = 0
    private var lastOpticalConfirmTimestamp: TimeInterval = 0

    private nonisolated(unsafe) var speechGraceTask: Task<Void, Never>?
    private nonisolated(unsafe) var zoomCadenceTask: Task<Void, Never>?
    private nonisolated(unsafe) var prepareTask: Task<Void, Never>?
    private nonisolated(unsafe) var lifecycleObservers: [NSObjectProtocol] = []

    private init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.enabledDefaultsKey) == nil {
            self.isEnabled = true
        } else {
            self.isEnabled = defaults.bool(forKey: Self.enabledDefaultsKey)
        }
        #if canImport(UIKit)
        self.isAppActive = (UIApplication.shared.applicationState == .active)
        #endif
        registerLifecycleObservers()
        prewarmInBackgroundIfEnabled()
    }

    deinit {
        speechGraceTask?.cancel()
        zoomCadenceTask?.cancel()
        prepareTask?.cancel()
        for token in lifecycleObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    // MARK: - Settings & Speech Coordination

    /// Updates persisted sound preference cleanly (default `true`).
    public func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.enabledDefaultsKey)
        if !enabled {
            stopAllPlayers()
        } else {
            prewarmInBackgroundIfEnabled()
        }
    }

    /// Suppresses all mechanical sound playback while `SpeechCommandRecognizer` owns the microphone
    /// and enforces a `200ms` post-speech grace window before re-allowing lazy `.ambient` audio.
    public func setSuppressedForSpeech(_ suppressed: Bool) {
        speechGraceTask?.cancel()
        speechGraceTask = nil

        if suppressed {
            isSuppressedForSpeech = true
            hasConfiguredAmbientSession = false
            stopAllPlayers()
        } else {
            speechGraceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled, let self = self else { return }
                self.isSuppressedForSpeech = false
            }
        }
    }

    // MARK: - 5 Mechanical Precision Instrument Sounds

    /// 34ms dual-transient metallic 6-blade aperture click (`0ms` + `22ms`, gain `0.22`).
    public func playApertureBladeClick() {
        play(.apertureBladeClick)
    }

    /// 14ms dry knurled lens-ring tick (`40ms` throttle, gain `0.14`).
    public func playZoomGearTick() {
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastZoomTickTimestamp) >= 0.040 else { return }
        lastZoomTickTimestamp = now
        play(.zoomGearTick)
    }

    /// Rhythmic `55ms` focus-ring gear ticks synced with `LuminaHapticsEngine.playZoomRampCadence(steps:)`.
    public func playZoomRampCadence(steps: Int = 4) {
        guard canPlaySound() else { return }
        zoomCadenceTask?.cancel()
        let clampedSteps = min(max(steps, 2), 8)
        zoomCadenceTask = Task { @MainActor [weak self] in
            for idx in 0..<clampedSteps {
                guard !Task.isCancelled, let self = self, self.canPlaySound() else { return }
                let volumeScale: Float = (idx == clampedSteps - 1) ? 1.15 : (0.82 + Float(idx) * 0.08)
                self.play(.zoomGearTick, volumeScale: min(volumeScale, 1.2))
                if idx + 1 < clampedSteps {
                    try? await Task.sleep(nanoseconds: 55_000_000)
                }
            }
        }
    }

    /// 18ms warm brass detent click for horizon `0°` slot, film roll selection, and Look DNA load (`gain 0.12`).
    public func playPrecisionDetent(respectHorizonCooldown: Bool = false) {
        if respectHorizonCooldown {
            let now = ProcessInfo.processInfo.systemUptime
            guard (now - lastDetentTimestamp) >= 0.45 else { return }
            lastDetentTimestamp = now
        }
        play(.precisionDetent)
    }

    /// 42ms non-musical damped lens micro-step confirmation (`650ms` cooldown, gain `0.10`)
    /// for Live Cinema develop completion and confirmed zero-defect green lock-in.
    public func playOpticalLockConfirm() {
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastOpticalConfirmTimestamp) >= 0.65 else { return }
        lastOpticalConfirmTimestamp = now
        play(.opticalLockConfirm)
    }

    /// 16ms deep brass micro-switch actuation (`gain 0.18`) that blends naturally into iOS native
    /// shutter curtain without double-shutter echo.
    public func playShutterButtonActuate() {
        play(.shutterButtonActuate)
    }

    // MARK: - Playback & 2-Voice AVAudioPlayer Pool

    private func canPlaySound() -> Bool {
        guard isEnabled, isAppActive, !isSuppressedForSpeech else { return false }
        #if canImport(UIKit)
        guard UIApplication.shared.applicationState == .active else { return false }
        #endif
        return true
    }

    private func play(_ kind: SoundKind, volumeScale: Float = 1.0) {
        guard canPlaySound() else { return }
        configureAmbientAudioSessionIfNeeded()

        if voicePools[kind] == nil {
            if let data = wavBuffers[kind] {
                installVoicePool(for: kind, wavData: data)
            } else {
                // Lazy fallback if triggered before background utility prewarm completed.
                let generated = ProceduralMechanicalDSP.synthesizeWAV(for: kind)
                wavBuffers[kind] = generated
                installVoicePool(for: kind, wavData: generated)
            }
        }

        guard let pool = voicePools[kind], !pool.isEmpty else { return }
        let idx = (nextVoiceIndex[kind] ?? 0) % pool.count
        nextVoiceIndex[kind] = (idx + 1) % pool.count

        let player = pool[idx]
        player.volume = min(max(volumeScale, 0.0), 1.0)
        player.currentTime = 0
        player.play()
    }

    private func installVoicePool(for kind: SoundKind, wavData: Data) {
        var players: [AVAudioPlayer] = []
        players.reserveCapacity(2)
        for _ in 0..<2 {
            if let player = try? AVAudioPlayer(data: wavData, fileTypeHint: AVFileType.wav.rawValue) {
                player.volume = 1.0
                player.prepareToPlay()
                players.append(player)
            }
        }
        if !players.isEmpty {
            voicePools[kind] = players
            nextVoiceIndex[kind] = 0
        }
    }

    private func prewarmInBackgroundIfEnabled() {
        guard isEnabled, wavBuffers.count < SoundKind.allCases.count, !isPreparingBuffers else { return }
        isPreparingBuffers = true
        prepareTask?.cancel()
        prepareTask = Task.detached(priority: .utility) {
            var synthesized: [SoundKind: Data] = [:]
            for kind in SoundKind.allCases {
                synthesized[kind] = ProceduralMechanicalDSP.synthesizeWAV(for: kind)
            }
            let result = synthesized
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                self.isPreparingBuffers = false
                for (kind, data) in result {
                    if self.wavBuffers[kind] == nil {
                        self.wavBuffers[kind] = data
                    }
                    if self.isEnabled && self.voicePools[kind] == nil {
                        self.installVoicePool(for: kind, wavData: data)
                    }
                }
            }
        }
    }

    private func configureAmbientAudioSessionIfNeeded() {
        guard !hasConfiguredAmbientSession, !isSuppressedForSpeech else { return }
        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            // Strictly `.ambient` + `.mixWithOthers`: honors iPhone Mute switch, never pauses/ducks music.
            try session.setCategory(.ambient, options: [.mixWithOthers])
            hasConfiguredAmbientSession = true
        } catch {
            // Non-fatal: playback degrades silently without interrupting camera.
        }
        #else
        hasConfiguredAmbientSession = true
        #endif
    }

    private func stopAllPlayers() {
        zoomCadenceTask?.cancel()
        zoomCadenceTask = nil
        for pool in voicePools.values {
            for player in pool where player.isPlaying {
                player.stop()
            }
        }
    }

    private func handleAppBackgrounded() {
        isAppActive = false
        hasConfiguredAmbientSession = false
        stopAllPlayers()
    }

    private func registerLifecycleObservers() {
        let center = NotificationCenter.default
        #if canImport(UIKit)
        let willResignName = UIApplication.willResignActiveNotification
        let didBackgroundName = UIApplication.didEnterBackgroundNotification
        let didBecomeActiveName = UIApplication.didBecomeActiveNotification
        #else
        let willResignName = Notification.Name("UIApplicationWillResignActiveNotification")
        let didBackgroundName = Notification.Name("UIApplicationDidEnterBackgroundNotification")
        let didBecomeActiveName = Notification.Name("UIApplicationDidBecomeActiveNotification")
        #endif

        var tokens: [NSObjectProtocol] = []

        tokens.append(
            center.addObserver(forName: willResignName, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleAppBackgrounded()
                }
            }
        )

        tokens.append(
            center.addObserver(forName: didBackgroundName, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleAppBackgrounded()
                }
            }
        )

        tokens.append(
            center.addObserver(forName: didBecomeActiveName, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isAppActive = true
                }
            }
        )

        #if os(iOS)
        tokens.append(
            center.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: AVAudioSession.sharedInstance(),
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.hasConfiguredAmbientSession = false
                    self?.stopAllPlayers()
                }
            }
        )
        #endif

        lifecycleObservers = tokens
    }
}

// MARK: - Procedural 48kHz 16-bit Mono Mechanical DSP Synthesizer (Zero Assets, < 12 KB)

private enum ProceduralMechanicalDSP {

    private static let sampleRate: Double = 48_000.0
    private static let twoPi: Double = 2.0 * Double.pi

    private struct SplitMix64 {
        var state: UInt64

        init(seed: UInt64) {
            self.state = seed
        }

        mutating func nextDoubleSigned() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z = z ^ (z >> 31)
            let unit = Double(z >> 11) * (1.0 / Double(1 << 53))
            return unit * 2.0 - 1.0
        }
    }

    private struct BiquadBandpass {
        let b0: Double, b1: Double, b2: Double, a1: Double, a2: Double
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0

        init(centerHz: Double, q: Double, sampleRate: Double) {
            let omega = twoPi * centerHz / sampleRate
            let sinW = sin(omega)
            let cosW = cos(omega)
            let alpha = sinW / max(2.0 * q, 0.25)
            let a0 = 1.0 + alpha
            self.b0 = alpha / a0
            self.b1 = 0.0
            self.b2 = -alpha / a0
            self.a1 = (-2.0 * cosW) / a0
            self.a2 = (1.0 - alpha) / a0
        }

        mutating func process(_ x: Double) -> Double {
            let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1
            x1 = x
            y2 = y1
            y1 = y
            return y
        }
    }

    static func synthesizeWAV(for kind: LuminaSoundEngine.SoundKind) -> Data {
        let samples: [Double]
        let peakGain: Double

        switch kind {
        case .apertureBladeClick:
            samples = renderApertureBladeClick()
            peakGain = 0.22
        case .zoomGearTick:
            samples = renderZoomGearTick()
            peakGain = 0.14
        case .precisionDetent:
            samples = renderPrecisionDetent()
            peakGain = 0.12
        case .opticalLockConfirm:
            samples = renderOpticalLockConfirm()
            peakGain = 0.10
        case .shutterButtonActuate:
            samples = renderShutterButtonActuate()
            peakGain = 0.18
        }

        return encodeWAV16BitMono(samples: samples, peakGain: peakGain, sampleRate: Int(sampleRate))
    }

    /// 34ms dual-transient metallic 6-blade click (`0ms` primary snap + `22ms` blade settle).
    private static func renderApertureBladeClick() -> [Double] {
        let count = Int(sampleRate * 0.034)
        var rng = SplitMix64(seed: 0xA9E8_148F_0001)
        var bpPrimary = BiquadBandpass(centerHz: 3_800.0, q: 2.2, sampleRate: sampleRate)
        var bpSettle = BiquadBandpass(centerHz: 4_600.0, q: 2.6, sampleRate: sampleRate)
        var out = [Double](repeating: 0.0, count: count)

        for i in 0..<count {
            let t = Double(i) / sampleRate
            let noise = rng.nextDoubleSigned()

            // 0ms primary metallic snap
            let attack1 = min(1.0, t / 0.0005)
            let crisp1 = bpPrimary.process(noise) * exp(-t / 0.0040) * 1.35
            let metal1 = (sin(twoPi * 1_650.0 * t) * 0.55 + sin(twoPi * 2_900.0 * t) * 0.45) * exp(-t / 0.0090) * 0.55
            let body1 = sin(twoPi * 210.0 * t) * exp(-t / 0.0080) * 0.48
            var v = attack1 * (crisp1 + metal1 + body1)

            // 22ms subtle blade settle click (40% level)
            let t2 = t - 0.022
            if t2 >= 0.0 {
                let attack2 = min(1.0, t2 / 0.0004)
                let crisp2 = bpSettle.process(noise) * exp(-t2 / 0.0050) * 0.55
                let settleTone = sin(twoPi * 2_800.0 * t2) * exp(-t2 / 0.0055) * 0.22
                v += attack2 * (crisp2 + settleTone)
            }
            out[i] = v
        }
        return out
    }

    /// 14ms ultra-dry knurled lens-ring tick (`3.2kHz` narrow noise + `1.15kHz` damped tap).
    private static func renderZoomGearTick() -> [Double] {
        let count = Int(sampleRate * 0.014)
        var rng = SplitMix64(seed: 0x2006_6EA8_0002)
        var bp = BiquadBandpass(centerHz: 3_200.0, q: 3.0, sampleRate: sampleRate)
        var out = [Double](repeating: 0.0, count: count)

        for i in 0..<count {
            let t = Double(i) / sampleRate
            let attack = min(1.0, t / 0.00035)
            let friction = bp.process(rng.nextDoubleSigned()) * exp(-t / 0.0025) * 1.45
            let knock = sin(twoPi * 1_150.0 * t) * exp(-t / 0.0045) * 0.55
            out[i] = attack * (friction + knock)
        }
        return out
    }

    /// 18ms warm steel-bearing brass slot detent (`920Hz -> 760Hz` + light `2.4kHz` surface click).
    private static func renderPrecisionDetent() -> [Double] {
        let count = Int(sampleRate * 0.018)
        var rng = SplitMix64(seed: 0xDE7E_1170_0003)
        var bp = BiquadBandpass(centerHz: 2_400.0, q: 2.4, sampleRate: sampleRate)
        var out = [Double](repeating: 0.0, count: count)
        var phase = 0.0

        for i in 0..<count {
            let t = Double(i) / sampleRate
            let freq = 920.0 - (160.0 * min(t / 0.014, 1.0))
            phase += twoPi * freq / sampleRate
            let attack = min(1.0, t / 0.0005)
            let warmResonance = sin(phase) * exp(-t / 0.0070) * 0.80
            let surfaceTick = bp.process(rng.nextDoubleSigned()) * exp(-t / 0.0030) * 0.65
            out[i] = attack * (warmResonance + surfaceTick)
        }
        return out
    }

    /// 42ms non-musical damped lens micro-step confirmation (air-damped onset + dry `580Hz -> 820Hz` micro-steps).
    private static func renderOpticalLockConfirm() -> [Double] {
        let count = Int(sampleRate * 0.042)
        var rng = SplitMix64(seed: 0x0971_CA10_0004)
        var bpAir = BiquadBandpass(centerHz: 950.0, q: 1.4, sampleRate: sampleRate)
        var out = [Double](repeating: 0.0, count: count)

        for i in 0..<count {
            let t = Double(i) / sampleRate
            let noise = rng.nextDoubleSigned()

            // 0..15ms soft air-damped lens travel
            let airEnv = sin(Double.pi * min(t / 0.018, 1.0)) * exp(-t / 0.012)
            var v = bpAir.process(noise) * airEnv * 0.35

            // Micro-step 1 at 12ms (580Hz damped mechanical settle)
            let t1 = t - 0.012
            if t1 >= 0.0 {
                let a1 = min(1.0, t1 / 0.0008)
                v += a1 * sin(twoPi * 580.0 * t1) * exp(-t1 / 0.0065) * 0.65
            }

            // Micro-step 2 at 24ms (820Hz crisp damped stop)
            let t2 = t - 0.024
            if t2 >= 0.0 {
                let a2 = min(1.0, t2 / 0.0006)
                v += a2 * sin(twoPi * 820.0 * t2) * exp(-t2 / 0.0060) * 0.78
            }

            out[i] = v
        }
        return out
    }

    /// 16ms deep brass micro-switch actuation (`190Hz` damped body thump + `2.2kHz` crisp contact).
    private static func renderShutterButtonActuate() -> [Double] {
        let count = Int(sampleRate * 0.016)
        var rng = SplitMix64(seed: 0x5407_7E80_0005)
        var bp = BiquadBandpass(centerHz: 2_200.0, q: 2.0, sampleRate: sampleRate)
        var out = [Double](repeating: 0.0, count: count)

        for i in 0..<count {
            let t = Double(i) / sampleRate
            let attack = min(1.0, t / 0.0004)
            let thump = sin(twoPi * 190.0 * t) * exp(-t / 0.0070) * 0.90
            let switchSnap = bp.process(rng.nextDoubleSigned()) * exp(-t / 0.0030) * 1.10
            out[i] = attack * (thump + switchSnap)
        }
        return out
    }

    /// Normalizes DC offset, applies a 1.5ms tail fade-out (zero click), scales to `peakGain`,
    /// and packs into a standard 44-byte RIFF PCM 16-bit mono WAV container.
    private static func encodeWAV16BitMono(
        samples rawSamples: [Double],
        peakGain: Double,
        sampleRate: Int
    ) -> Data {
        guard !rawSamples.isEmpty else { return Data() }

        let count = rawSamples.count
        var mean = 0.0
        for s in rawSamples { mean += s }
        mean /= Double(count)

        var centered = [Double](repeating: 0.0, count: count)
        var peak = 1e-6
        let fadeOutSamples = min(count / 4, Int(Double(sampleRate) * 0.0015))
        for i in 0..<count {
            var v = rawSamples[i] - mean
            if fadeOutSamples > 0 && i >= count - fadeOutSamples {
                let rem = Double(count - 1 - i) / Double(fadeOutSamples)
                v *= max(0.0, rem)
            }
            centered[i] = v
            let a = abs(v)
            if a > peak { peak = a }
        }

        let scale = (min(max(peakGain, 0.0), 0.95) / peak) * 32_767.0
        let dataBytes = count * 2
        let chunkSize = 36 + dataBytes

        var wav = Data()
        wav.reserveCapacity(44 + dataBytes)

        func appendASCII(_ str: String) {
            wav.append(contentsOf: str.utf8)
        }
        func appendUInt32LE(_ val: UInt32) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        func appendUInt16LE(_ val: UInt16) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }

        appendASCII("RIFF")
        appendUInt32LE(UInt32(chunkSize))
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendUInt32LE(16)                      // PCM subchunk size
        appendUInt16LE(1)                       // AudioFormat = PCM
        appendUInt16LE(1)                       // NumChannels = Mono
        appendUInt32LE(UInt32(sampleRate))      // SampleRate = 48000
        appendUInt32LE(UInt32(sampleRate * 2))  // ByteRate = SampleRate * 1 * 2
        appendUInt16LE(2)                       // BlockAlign = 2
        appendUInt16LE(16)                      // BitsPerSample = 16
        appendASCII("data")
        appendUInt32LE(UInt32(dataBytes))

        for v in centered {
            let clamped = min(max(v * scale, -32_767.0), 32_767.0)
            var pcm = Int16(clamped.rounded()).littleEndian
            withUnsafeBytes(of: &pcm) { wav.append(contentsOf: $0) }
        }
        return wav
    }
}
