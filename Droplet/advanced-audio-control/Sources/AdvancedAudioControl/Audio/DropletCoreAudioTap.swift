//
//  DropletCoreAudioTap.swift
//  AdvancedAudioControl
//
//  Per-app CoreAudio process tap controller using 100% public macOS 14.2+ CoreAudio APIs.
//  Forked from FineTune's ProcessTapController architecture: routes individual app audio
//  through a private aggregate device with RT-safe SIMD gain & ramping (up to 200% + SoftLimiter),
//  mute, 3-band/10-band biquad EQ, and an on-demand zero-allocation 512-point vDSP FFT
//  spectrum analyzer feeding the 52-bar AirPods-style live waveform.
//
//  IMPORTANT (Swift 6 Concurrency):
//  - CoreAudio HAL I/O callback uses a `nonisolated` C-convention `AudioDeviceIOProc` directly
//    on the HAL real-time thread (zero GCD `dispatch_sync` priority inversion, zero actor checks).
//  - Tap lifecycle IPC (`activate`, `switchDevice`, `invalidate`) runs on a dedicated serial
//    background queue so CoreAudio HAL calls never stall Droppy's MainActor.
//

import Accelerate
import AudioToolbox
import Foundation
import os

// MARK: - Tap Mode

/// Distinguishes passive read-only FFT monitoring (`.unmuted`, zero playback interception) from
/// active per-app DSP/routing/gain control (`.mutedWhenTapped` through an output sub-device).
enum DropletTapMode: Equatable, Sendable {
    /// Read-only `.unmuted` process tap with NO output sub-device. Used when an app only needs
    /// Live Waveform visualization (Settings preview or flat/unity EQ view) so native playback,
    /// AirPods Spatial Audio / Dolby Atmos, and Bluetooth timing remain 100% untouched.
    case passiveMonitor
    /// Active `.mutedWhenTapped` tap routing the app through our private aggregate output device
    /// for per-app gain, boost, mute, EQ, or custom output routing.
    case activeProcessing
}

// MARK: - Non-Actor Real-Time Audio Render State (Zero Allocation / Wait-Free on HAL Thread)

private final class DropletTapRenderState: @unchecked Sendable {
    static let fftSize: Int = 512
    static let log2n: vDSP_Length = 9
    static let halfN: Int = 256
    static let barCount: Int = DropletThreeBandEQ.spectrumBarCount

    let eqProcessor: DropletBiquadEQProcessor
    let autoEQProcessor: DropletAutoEQProcessor

    // Control -> RT wait-free parameter snapshot (locked only for tiny scalar copies; RT uses trylock)
    private var paramLock = os_unfair_lock_s()
    private var sharedTargetGain: Float = 1.0
    private var sharedIsMuted: Bool = false
    private var sharedForceSilence: Bool = false
    private var sharedIsPassiveMonitor: Bool = false
    private var sharedSpectrumActive: Bool = false
    private var sharedSoftLimiterEnabled: Bool = true
    private var sharedLowMidNoiseAmount: Float = Float(DropletWaveformSensitivityConfig.default.lowMidNoise)
    private var sharedRampCoefficient: Float = 0.002
    private var sharedSensitivity: [Float] = Array(
        repeating: Float(DropletWaveformSensitivityConfig.default.globalSensitivity),
        count: DropletThreeBandEQ.spectrumBarCount
    )
    private var sharedSensitivityDirty: Bool = false
    private var sharedParamGeneration: UInt64 = 0

    // RT-thread-only control shadows
    private var rtParamGeneration: UInt64 = 0
    private var rtTargetGain: Float = 1.0
    private var rtCurrentGain: Float = 1.0
    private var rtIsMuted: Bool = false
    private var rtForceSilence: Bool = false
    private var rtIsPassiveMonitor: Bool = false
    private var rtSpectrumActive: Bool = false
    private var rtSoftLimiterEnabled: Bool = true
    private var rtLowMidNoiseAmount: Float = Float(DropletWaveformSensitivityConfig.default.lowMidNoise)
    private var rtRampCoefficient: Float = 0.002
    private var rtPeakLevel: Float = 0.0

    // 40 ms half-cosine soft-start output gate (hides CoreAudio HAL 160 ms prime-buffer step
    // discontinuity on tap startup and post-idle resume; re-arms after 200 ms of silence/mute).
    // Phase: 0 = armed (output muted), 1 = ramping (half-cosine 0 -> 1), 2 = open (passthrough).
    private var rtGatePhase: UInt8 = 0
    private var rtGateProgress: Float = 0.0
    private var rtGateSilentSamples: Int32 = 0
    private var rtGateRampSamples: Float = 1_920.0
    private var rtGateSilenceHoldSamples: Int32 = 9_600
    private static let outputGateSilenceThreshold: Float = 0.0001

    // RT -> MainActor wait-free spectrum snapshot (trylock on RT, lock on MainActor for 208-byte copy)
    private var spectrumLock = os_unfair_lock_s()
    private var publishedPeakLevel: Float = 0.0
    private var publishedHasSignal: Bool = false
    private let publishedBandLevels: UnsafeMutablePointer<Float>

    // Pre-allocated RT-safe vDSP FFT buffers (never allocated or resized in renderAudio)
    private let fftSetup: FFTSetup?
    private let ringBuffer: UnsafeMutablePointer<Float>
    private let window: UnsafeMutablePointer<Float>
    private let windowed: UnsafeMutablePointer<Float>
    private let realPart: UnsafeMutablePointer<Float>
    private let imagPart: UnsafeMutablePointer<Float>
    private let magnitudes: UnsafeMutablePointer<Float>
    private let bandLevels: UnsafeMutablePointer<Float>
    private let binStarts: UnsafeMutablePointer<Int>
    private let binEnds: UnsafeMutablePointer<Int>
    private let barWeightDB: UnsafeMutablePointer<Float>
    private let sensitivityMultipliers: UnsafeMutablePointer<Float>
    private let lowMidNoiseWeights: UnsafeMutablePointer<Float>
    private let barNoiseState: UnsafeMutablePointer<Float>

    private var noiseSeed: UInt32 = 0x6D2B_79F5
    private var ringWriteIndex: Int = 0
    private var samplesSinceFFT: Int = 0
    private var sampleRate: Double

    init(sampleRate: Double = 48_000) {
        self.sampleRate = sampleRate
        self.eqProcessor = DropletBiquadEQProcessor(sampleRate: sampleRate)
        self.autoEQProcessor = DropletAutoEQProcessor(sampleRate: sampleRate)
        self.fftSetup = vDSP_create_fftsetup(Self.log2n, FFTRadix(kFFTRadix2))

        self.publishedBandLevels = .allocate(capacity: Self.barCount)
        self.ringBuffer = .allocate(capacity: Self.fftSize)
        self.window = .allocate(capacity: Self.fftSize)
        self.windowed = .allocate(capacity: Self.fftSize)
        self.realPart = .allocate(capacity: Self.halfN)
        self.imagPart = .allocate(capacity: Self.halfN)
        self.magnitudes = .allocate(capacity: Self.halfN)
        self.bandLevels = .allocate(capacity: Self.barCount)
        self.binStarts = .allocate(capacity: Self.barCount)
        self.binEnds = .allocate(capacity: Self.barCount)
        self.barWeightDB = .allocate(capacity: Self.barCount)
        self.sensitivityMultipliers = .allocate(capacity: Self.barCount)
        self.lowMidNoiseWeights = .allocate(capacity: Self.barCount)
        self.barNoiseState = .allocate(capacity: Self.barCount)

        publishedBandLevels.initialize(repeating: 0, count: Self.barCount)
        ringBuffer.initialize(repeating: 0, count: Self.fftSize)
        window.initialize(repeating: 0, count: Self.fftSize)
        windowed.initialize(repeating: 0, count: Self.fftSize)
        realPart.initialize(repeating: 0, count: Self.halfN)
        imagPart.initialize(repeating: 0, count: Self.halfN)
        magnitudes.initialize(repeating: 0, count: Self.halfN)
        bandLevels.initialize(repeating: 0, count: Self.barCount)
        binStarts.initialize(repeating: 1, count: Self.barCount)
        binEnds.initialize(repeating: 1, count: Self.barCount)
        barWeightDB.initialize(repeating: 0, count: Self.barCount)
        sensitivityMultipliers.initialize(
            repeating: Float(DropletWaveformSensitivityConfig.default.globalSensitivity),
            count: Self.barCount
        )
        lowMidNoiseWeights.initialize(repeating: 0.0, count: Self.barCount)
        barNoiseState.initialize(repeating: 0.0, count: Self.barCount)

        // Precompute smooth Low / Low-Mid noise envelope (full across Low + Low-Mid, cosine fade into Mid)
        let denom = Float(max(Self.barCount - 1, 1))
        for bar in 0..<Self.barCount {
            let t = Float(bar) / denom
            if t <= 0.36 {
                lowMidNoiseWeights[bar] = 1.0
            } else if t < 0.54 {
                let f = (t - 0.36) / (0.54 - 0.36)
                lowMidNoiseWeights[bar] = (1.0 + cos(f * .pi)) * 0.5
            } else {
                lowMidNoiseWeights[bar] = 0.0
            }
        }

        vDSP_hann_window(window, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))
        recomputeLogBinsAndCadence(for: sampleRate)
    }

    deinit {
        if let fftSetup {
            vDSP_destroy_fftsetup(fftSetup)
        }
        publishedBandLevels.deallocate()
        ringBuffer.deallocate()
        window.deallocate()
        windowed.deallocate()
        realPart.deallocate()
        imagPart.deallocate()
        magnitudes.deallocate()
        bandLevels.deallocate()
        binStarts.deallocate()
        binEnds.deallocate()
        barWeightDB.deallocate()
        sensitivityMultipliers.deallocate()
        lowMidNoiseWeights.deallocate()
        barNoiseState.deallocate()
    }

    // MARK: - Control Thread Parameter Setters

    var targetGain: Float {
        get {
            os_unfair_lock_lock(&paramLock)
            let v = sharedTargetGain
            os_unfair_lock_unlock(&paramLock)
            return v
        }
        set {
            let clamped = newValue.isFinite ? min(max(newValue, 0.0), 2.0) : 1.0
            os_unfair_lock_lock(&paramLock)
            if sharedTargetGain != clamped {
                sharedTargetGain = clamped
                sharedParamGeneration &+= 1
            }
            os_unfair_lock_unlock(&paramLock)
        }
    }

    var isMuted: Bool {
        get {
            os_unfair_lock_lock(&paramLock)
            let v = sharedIsMuted
            os_unfair_lock_unlock(&paramLock)
            return v
        }
        set {
            os_unfair_lock_lock(&paramLock)
            if sharedIsMuted != newValue {
                sharedIsMuted = newValue
                sharedParamGeneration &+= 1
            }
            os_unfair_lock_unlock(&paramLock)
        }
    }

    var isSpectrumActive: Bool {
        get {
            os_unfair_lock_lock(&paramLock)
            let v = sharedSpectrumActive
            os_unfair_lock_unlock(&paramLock)
            return v
        }
        set {
            os_unfair_lock_lock(&paramLock)
            if sharedSpectrumActive != newValue {
                sharedSpectrumActive = newValue
                sharedParamGeneration &+= 1
            }
            os_unfair_lock_unlock(&paramLock)

            if !newValue {
                os_unfair_lock_lock(&spectrumLock)
                publishedHasSignal = false
                publishedBandLevels.update(repeating: 0, count: Self.barCount)
                os_unfair_lock_unlock(&spectrumLock)
            }
        }
    }

    var isSoftLimiterEnabled: Bool {
        get {
            os_unfair_lock_lock(&paramLock)
            let v = sharedSoftLimiterEnabled
            os_unfair_lock_unlock(&paramLock)
            return v
        }
        set {
            os_unfair_lock_lock(&paramLock)
            if sharedSoftLimiterEnabled != newValue {
                sharedSoftLimiterEnabled = newValue
                sharedParamGeneration &+= 1
            }
            os_unfair_lock_unlock(&paramLock)
        }
    }

    var isForceSilenced: Bool {
        get {
            os_unfair_lock_lock(&paramLock)
            let v = sharedForceSilence
            os_unfair_lock_unlock(&paramLock)
            return v
        }
        set {
            os_unfair_lock_lock(&paramLock)
            if sharedForceSilence != newValue {
                sharedForceSilence = newValue
                sharedParamGeneration &+= 1
            }
            os_unfair_lock_unlock(&paramLock)
        }
    }

    var peakLevel: Float {
        os_unfair_lock_lock(&spectrumLock)
        let v = publishedPeakLevel
        os_unfair_lock_unlock(&spectrumLock)
        return v
    }

    func updateSensitivityMultipliers(_ values: [Float], lowMidNoise: Float) {
        let clampedNoise = lowMidNoise.isFinite ? min(max(lowMidNoise, 0.0), 1.0) : 0.0
        os_unfair_lock_lock(&paramLock)
        let count = min(values.count, Self.barCount)
        for i in 0..<count {
            let v = values[i]
            sharedSensitivity[i] = v.isFinite ? max(v, 0.05) : 1.0
        }
        sharedLowMidNoiseAmount = clampedNoise
        sharedSensitivityDirty = true
        sharedParamGeneration &+= 1
        os_unfair_lock_unlock(&paramLock)
    }

    /// Called before `AudioDeviceStart` on `lifecycleQueue`.
    func configureForSampleRate(_ rate: Double, passiveMonitor: Bool) {
        let validRate = rate > 8_000 ? rate : 48_000
        sampleRate = validRate
        eqProcessor.updateSampleRate(validRate)
        autoEQProcessor.updateSampleRate(validRate)
        recomputeLogBinsAndCadence(for: validRate)

        let ramp = Float(1.0 - exp(-1.0 / max(validRate * 0.015, 1.0)))
        os_unfair_lock_lock(&paramLock)
        sharedRampCoefficient = ramp
        sharedIsPassiveMonitor = passiveMonitor
        sharedForceSilence = false
        rtRampCoefficient = ramp
        rtIsPassiveMonitor = passiveMonitor
        rtForceSilence = false
        rtTargetGain = sharedTargetGain
        rtIsMuted = sharedIsMuted
        rtCurrentGain = sharedIsMuted ? 0.0 : sharedTargetGain
        rtGatePhase = 0
        rtGateProgress = 0.0
        rtGateSilentSamples = 0
        rtGateRampSamples = Float(validRate * 0.040)
        rtGateSilenceHoldSamples = Int32(validRate * 0.200)
        sharedParamGeneration &+= 1
        os_unfair_lock_unlock(&paramLock)
    }

    private func recomputeLogBinsAndCadence(for rate: Double) {
        let minFreq = 45.0
        let maxFreq = min(16_000.0, rate * 0.45)
        let logMin = log2(minFreq)
        let logMax = log2(maxFreq)
        let hzPerBin = rate / Double(Self.fftSize)

        for bar in 0..<Self.barCount {
            let t0 = Double(bar) / Double(Self.barCount)
            let t1 = Double(bar + 1) / Double(Self.barCount)
            let f0 = pow(2.0, logMin + (logMax - logMin) * t0)
            let f1 = pow(2.0, logMin + (logMax - logMin) * t1)
            let centerFreq = sqrt(f0 * f1)

            let startBin = max(1, min(Self.halfN - 1, Int(floor(f0 / hzPerBin))))
            let endBin = max(startBin, min(Self.halfN - 1, Int(ceil(f1 / hzPerBin))))
            binStarts[bar] = startBin
            binEnds[bar] = endBin

            // Pink-noise tilt compensation (+2.1 dB/octave) precomputed directly in dB
            let octavesAboveMin = max(0.0, log2(centerFreq / minFreq))
            barWeightDB[bar] = Float(octavesAboveMin * 2.1)
        }
    }

    // MARK: - Zero-Allocation Spectrum Snapshots (MainActor Read)

    /// Copies the 52 live FFT bars directly into `buffer` without heap allocations.
    /// Returns `true` if any bar is non-zero; returns `false` immediately when muted/silent.
    func copySpectrum(into buffer: inout [Float]) -> Bool {
        if buffer.count != Self.barCount {
            buffer = [Float](repeating: 0, count: Self.barCount)
        }
        os_unfair_lock_lock(&spectrumLock)
        let active = publishedHasSignal && publishedPeakLevel >= 0.002
        if active {
            buffer.withUnsafeMutableBufferPointer { dst in
                guard let base = dst.baseAddress else { return }
                memcpy(base, publishedBandLevels, Self.barCount * MemoryLayout<Float>.size)
            }
        }
        os_unfair_lock_unlock(&spectrumLock)
        if !active {
            for i in 0..<Self.barCount { buffer[i] = 0 }
        }
        return active
    }

    /// Element-wise max into `buffer` for Master EQ without allocating temporary arrays.
    /// Returns `true` if this tap contributed any non-zero energy.
    func accumulateMaxSpectrum(into buffer: inout [Float]) -> Bool {
        if buffer.count != Self.barCount {
            buffer = [Float](repeating: 0, count: Self.barCount)
        }
        os_unfair_lock_lock(&spectrumLock)
        let active = publishedHasSignal && publishedPeakLevel >= 0.002
        if active {
            for i in 0..<Self.barCount {
                let v = publishedBandLevels[i]
                if v > buffer[i] { buffer[i] = v }
            }
        }
        os_unfair_lock_unlock(&spectrumLock)
        return active
    }

    /// Convenience snapshot for infrequent MCP diagnostics.
    func copySpectrumDoubles() -> [Double] {
        var tmp = [Float](repeating: 0, count: Self.barCount)
        guard copySpectrum(into: &tmp) else {
            return DropletThreeBandEQ.idleSpectrum
        }
        return tmp.map { $0 < 0.01 ? 0.0 : min(Double($0), 1.0) }
    }

    // MARK: - Direct HAL Real-Time C Callback (Zero GCD Handoff / Zero Actor Checks)

    private static let halIOProc: AudioDeviceIOProc = { _, _, inInputData, _, outOutputData, _, inClientData in
        guard let inClientData else { return noErr }
        let state = Unmanaged<DropletTapRenderState>.fromOpaque(inClientData).takeUnretainedValue()
        state.renderAudio(input: inInputData, output: outOutputData)
        return noErr
    }

    static func createDirectIOProc(
        on deviceID: AudioDeviceID,
        state: DropletTapRenderState
    ) -> (OSStatus, AudioDeviceIOProcID?, UnsafeMutableRawPointer?) {
        var procID: AudioDeviceIOProcID?
        let retained = Unmanaged.passRetained(state)
        let clientData = retained.toOpaque()
        let status = AudioDeviceCreateIOProcID(deviceID, halIOProc, clientData, &procID)
        if status != noErr || procID == nil {
            retained.release()
            return (status, nil, nil)
        }
        return (status, procID, clientData)
    }

    static func releaseDirectIOProcClientData(_ clientData: UnsafeMutableRawPointer?) {
        guard let clientData else { return }
        Unmanaged<DropletTapRenderState>.fromOpaque(clientData).release()
    }

    // MARK: - Real-Time Audio Callback (Zero Allocation / Wait-Free / Zero Actor Checks)

    @inline(__always)
    private func syncParametersFromControl() {
        guard os_unfair_lock_trylock(&paramLock) else { return }
        if sharedParamGeneration != rtParamGeneration {
            let wasSpectrumActive = rtSpectrumActive
            rtTargetGain = sharedTargetGain
            rtIsMuted = sharedIsMuted
            rtForceSilence = sharedForceSilence
            rtIsPassiveMonitor = sharedIsPassiveMonitor
            rtSpectrumActive = sharedSpectrumActive
            rtSoftLimiterEnabled = sharedSoftLimiterEnabled
            rtLowMidNoiseAmount = sharedLowMidNoiseAmount
            rtRampCoefficient = sharedRampCoefficient
            if sharedSensitivityDirty {
                for i in 0..<Self.barCount {
                    sensitivityMultipliers[i] = sharedSensitivity[i]
                }
                sharedSensitivityDirty = false
            }
            rtParamGeneration = sharedParamGeneration
            os_unfair_lock_unlock(&paramLock)

            if wasSpectrumActive && !rtSpectrumActive {
                ringWriteIndex = 0
                samplesSinceFFT = 0
                bandLevels.update(repeating: 0, count: Self.barCount)
                barNoiseState.update(repeating: 0, count: Self.barCount)
            }
        } else {
            os_unfair_lock_unlock(&paramLock)
        }
    }

    @inline(__always)
    private func nextUnitRandomSigned() -> Float {
        var x = noiseSeed
        x ^= x << 13
        x ^= x >> 17
        x ^= x << 5
        noiseSeed = x
        let unit = Float(x & 0x00FF_FFFF) / Float(0x00FF_FFFF)
        return unit * 2.0 - 1.0
    }

    func renderAudio(
        input: UnsafePointer<AudioBufferList>,
        output: UnsafeMutablePointer<AudioBufferList>
    ) {
        syncParametersFromControl()

        let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outList = UnsafeMutableAudioBufferListPointer(output)
        let inputBufferCount = inList.count
        let outputBufferCount = outList.count

        // Passive read-only spectrum monitor (`.unmuted` tap-only aggregate, zero output streams):
        // Never touches output audio — only feeds input samples into the FFT spectrum analyzer.
        if rtIsPassiveMonitor || outputBufferCount == 0 {
            guard inputBufferCount > 0 else { return }
            if rtIsMuted {
                if rtSpectrumActive || rtPeakLevel > 0 {
                    decaySpectrumForSilence()
                }
                return
            }
            let inBuf = inList[inputBufferCount - 1]
            guard let inRaw = inBuf.mData else { return }
            let inChannels = max(1, Int(inBuf.mNumberChannels))
            let inSampleCount = Int(inBuf.mDataByteSize) / MemoryLayout<Float>.size
            let frameCount = inSampleCount / inChannels
            guard frameCount > 0 else { return }

            let src = inRaw.assumingMemoryBound(to: Float.self)
            var bufferPeak: Float = 0
            vDSP_maxmgv(src, 1, &bufferPeak, vDSP_Length(inSampleCount))

            if rtSpectrumActive {
                feedMonoRingBuffer(src, frameCount: frameCount, channels: inChannels)
            }
            updateSpectrumAfterRender(bufferPeak: bufferPeak, spectrumActive: rtSpectrumActive)
            return
        }

        guard inputBufferCount > 0 else { return }

        if rtForceSilence || rtIsMuted {
            var silentFrames: Int = 512
            for outIdx in 0..<outputBufferCount {
                if let outRaw = outList[outIdx].mData {
                    let bytes = Int(outList[outIdx].mDataByteSize)
                    memset(outRaw, 0, bytes)
                    if outIdx == 0 {
                        let ch = max(1, Int(outList[outIdx].mNumberChannels))
                        silentFrames = max(1, bytes / (ch * MemoryLayout<Float>.size))
                    }
                }
            }
            // Zero current gain while muted so unmuting always ramps smoothly from silence.
            rtCurrentGain = 0.0
            if rtGatePhase != 0 {
                rtGateSilentSamples &+= Int32(silentFrames)
                if rtGateSilentSamples >= rtGateSilenceHoldSamples {
                    rtGatePhase = 0
                    rtGateProgress = 0.0
                    rtGateSilentSamples = 0
                }
            }
            if rtSpectrumActive || rtPeakLevel > 0 {
                decaySpectrumForSilence()
            }
            return
        }

        // Inspect raw tap input peak to drive the 40 ms silent->audible soft-start output gate.
        var rawInputPeak: Float = 0.0
        var primaryInFrames: Int = 512
        let primaryTapInIdx = inputBufferCount - 1
        if primaryTapInIdx >= 0, let rawPtr = inList[primaryTapInIdx].mData {
            let ch = max(1, Int(inList[primaryTapInIdx].mNumberChannels))
            let sampleCount = Int(inList[primaryTapInIdx].mDataByteSize) / MemoryLayout<Float>.size
            primaryInFrames = max(1, sampleCount / ch)
            if sampleCount > 0 {
                vDSP_maxmgv(rawPtr.assumingMemoryBound(to: Float.self), 1, &rawInputPeak, vDSP_Length(sampleCount))
            }
        }

        if rtGatePhase == 0 {
            if rawInputPeak < Self.outputGateSilenceThreshold {
                for outIdx in 0..<outputBufferCount {
                    if let outRaw = outList[outIdx].mData {
                        memset(outRaw, 0, Int(outList[outIdx].mDataByteSize))
                    }
                }
                rtCurrentGain = rtTargetGain
                if rtSpectrumActive || rtPeakLevel > 0 {
                    decaySpectrumForSilence()
                }
                return
            }
            rtGatePhase = 1
            rtGateProgress = 0.0
            rtGateSilentSamples = 0
        } else if rtGatePhase == 2 {
            if rawInputPeak < Self.outputGateSilenceThreshold {
                rtGateSilentSamples &+= Int32(primaryInFrames)
                if rtGateSilentSamples >= rtGateSilenceHoldSamples {
                    rtGatePhase = 0
                    rtGateProgress = 0.0
                    rtGateSilentSamples = 0
                }
            } else {
                rtGateSilentSamples = 0
            }
        }

        let gateStartPhase = rtGatePhase
        let gateStartProgress = rtGateProgress
        var gateEndProgress = gateStartProgress
        let target = rtTargetGain
        let startGain = rtCurrentGain
        var endGain = startGain
        let coeff = rtRampCoefficient
        let spectrumActive = rtSpectrumActive
        let limiterEnabled = rtSoftLimiterEnabled
        var bufferPeak: Float = 0
        var capturedForFFT = false

        // Non-interleaved stereo output (2 mono output buffers) from a 1-buffer interleaved stereo tap
        if inputBufferCount == 1 && outputBufferCount == 2,
           let inRaw = inList[0].mData,
           let outLeftRaw = outList[0].mData,
           let outRightRaw = outList[1].mData,
           inList[0].mNumberChannels == 2,
           outList[0].mNumberChannels == 1,
           outList[1].mNumberChannels == 1 {
            let inFrames = Int(inList[0].mDataByteSize) / (2 * MemoryLayout<Float>.size)
            let outLeftFrames = Int(outList[0].mDataByteSize) / MemoryLayout<Float>.size
            let outRightFrames = Int(outList[1].mDataByteSize) / MemoryLayout<Float>.size
            let frameCount = min(inFrames, min(outLeftFrames, outRightFrames))
            let src = inRaw.assumingMemoryBound(to: Float.self)
            let dstL = outLeftRaw.assumingMemoryBound(to: Float.self)
            let dstR = outRightRaw.assumingMemoryBound(to: Float.self)

            var current = startGain
            let isGainSteady = abs(target - current) < 1e-5
            if isGainSteady { current = target }

            for frame in 0..<frameCount {
                if !isGainSteady {
                    current += (target - current) * coeff
                }
                let l = src[frame * 2] * current
                let r = src[frame * 2 + 1] * current
                dstL[frame] = l
                dstR[frame] = r
                let m = max(abs(l), abs(r))
                if m > bufferPeak { bufferPeak = m }
            }
            if frameCount < outLeftFrames {
                memset(dstL.advanced(by: frameCount), 0, (outLeftFrames - frameCount) * MemoryLayout<Float>.size)
            }
            if frameCount < outRightFrames {
                memset(dstR.advanced(by: frameCount), 0, (outRightFrames - frameCount) * MemoryLayout<Float>.size)
            }
            // Only engage SoftLimiter when boosting above unity; flat/attenuated stays bit-transparent.
            if limiterEnabled && (startGain > 1.001 || current > 1.001 || target > 1.001) {
                DropletSoftLimiter.processBuffer(dstL, sampleCount: frameCount, knownPeak: bufferPeak, onlyAboveCeiling: false)
                DropletSoftLimiter.processBuffer(dstR, sampleCount: frameCount, knownPeak: bufferPeak, onlyAboveCeiling: false)
            }
            if gateStartPhase == 1 && frameCount > 0 {
                var p = gateStartProgress
                let rampLen = max(rtGateRampSamples, 1.0)
                var gatedPeak: Float = 0
                for frame in 0..<frameCount {
                    let mul: Float
                    if p < rampLen {
                        mul = 0.5 * (1.0 - cos(Float.pi * (p / rampLen)))
                        p += 1.0
                    } else {
                        mul = 1.0
                    }
                    let l = dstL[frame] * mul
                    let r = dstR[frame] * mul
                    dstL[frame] = l
                    dstR[frame] = r
                    let m = max(abs(l), abs(r))
                    if m > gatedPeak { gatedPeak = m }
                }
                bufferPeak = gatedPeak
                gateEndProgress = p
                if gateEndProgress >= rtGateRampSamples {
                    rtGatePhase = 2
                    rtGateProgress = 0.0
                    rtGateSilentSamples = 0
                } else {
                    rtGateProgress = gateEndProgress
                }
            }
            if spectrumActive && frameCount > 0 {
                let mask = Self.fftSize - 1
                var writeIdx = ringWriteIndex
                for frame in 0..<frameCount {
                    ringBuffer[writeIdx] = (dstL[frame] + dstR[frame]) * 0.5
                    writeIdx = (writeIdx + 1) & mask
                }
                ringWriteIndex = writeIdx
                samplesSinceFFT += frameCount
            }
            endGain = current
            if abs(target - endGain) < 1e-5 { endGain = target }
            rtCurrentGain = endGain
            updateSpectrumAfterRender(bufferPeak: bufferPeak, spectrumActive: spectrumActive)
            return
        }

        // Map trailing input stream(s) (the process tap) to output stream(s) — matches FineTune's
        // processMappedBuffers so duplex output devices never misread hardware mic buffers as tap audio.
        for outIdx in 0..<outputBufferCount {
            var current = startGain
            let outBuf = outList[outIdx]
            guard let outRaw = outBuf.mData else { continue }
            let outByteSize = Int(outBuf.mDataByteSize)

            let inIdx = inputBufferCount > outputBufferCount
                ? (inputBufferCount - outputBufferCount + outIdx)
                : outIdx
            guard inIdx >= 0, inIdx < inputBufferCount, let inRaw = inList[inIdx].mData else {
                memset(outRaw, 0, outByteSize)
                continue
            }

            let inBuf = inList[inIdx]
            let inChannels = max(1, Int(inBuf.mNumberChannels))
            let outChannels = max(1, Int(outBuf.mNumberChannels))
            let inSampleCount = Int(inBuf.mDataByteSize) / MemoryLayout<Float>.size
            let outSampleCount = outByteSize / MemoryLayout<Float>.size
            let frameCount = min(inSampleCount / inChannels, outSampleCount / outChannels)

            guard frameCount > 0 else {
                memset(outRaw, 0, outByteSize)
                continue
            }

            let src = inRaw.assumingMemoryBound(to: Float.self)
            let dst = outRaw.assumingMemoryBound(to: Float.self)
            var streamPeak: Float = 0
            var hasStreamPeak = false

            let isGainSteady = abs(target - current) < 1e-5
            if isGainSteady {
                current = target
            }

            if inChannels == outChannels {
                let sampleCount = frameCount * inChannels
                if isGainSteady {
                    // SIMD fast paths when gain is settled (>99.9% of audio buffers)
                    if abs(current - 1.0) < 1e-5 {
                        memcpy(dst, src, sampleCount * MemoryLayout<Float>.size)
                    } else if current <= 1e-6 {
                        memset(dst, 0, sampleCount * MemoryLayout<Float>.size)
                        streamPeak = 0
                        hasStreamPeak = true
                    } else {
                        var gainScalar = current
                        vDSP_vsmul(src, 1, &gainScalar, dst, 1, vDSP_Length(sampleCount))
                    }
                    if !hasStreamPeak && (spectrumActive || limiterEnabled) {
                        vDSP_maxmgv(dst, 1, &streamPeak, vDSP_Length(sampleCount))
                        hasStreamPeak = true
                    }
                } else if inChannels == 2 {
                    // Unrolled stereo ramping path
                    for frame in 0..<frameCount {
                        current += (target - current) * coeff
                        let base = frame * 2
                        let s0 = src[base] * current
                        let s1 = src[base + 1] * current
                        dst[base] = s0
                        dst[base + 1] = s1
                        let m0 = abs(s0)
                        let m1 = abs(s1)
                        let m = m0 > m1 ? m0 : m1
                        if m > streamPeak { streamPeak = m }
                    }
                    hasStreamPeak = true
                } else {
                    for frame in 0..<frameCount {
                        current += (target - current) * coeff
                        let base = frame * inChannels
                        for ch in 0..<inChannels {
                            let s = src[base + ch] * current
                            dst[base + ch] = s
                            let mag = abs(s)
                            if mag > streamPeak { streamPeak = mag }
                        }
                    }
                    hasStreamPeak = true
                }
                if sampleCount < outSampleCount {
                    memset(dst.advanced(by: sampleCount), 0, (outSampleCount - sampleCount) * MemoryLayout<Float>.size)
                }
            } else {
                let copiedChannels = min(inChannels, outChannels)
                for frame in 0..<frameCount {
                    if !isGainSteady {
                        current += (target - current) * coeff
                    }
                    let inBase = frame * inChannels
                    let outBase = frame * outChannels
                    for ch in 0..<copiedChannels {
                        let s = src[inBase + ch] * current
                        dst[outBase + ch] = s
                        let mag = abs(s)
                        if mag > streamPeak { streamPeak = mag }
                    }
                    if copiedChannels < outChannels {
                        for ch in copiedChannels..<outChannels {
                            dst[outBase + ch] = 0
                        }
                    }
                }
                hasStreamPeak = true
                let writtenSamples = frameCount * outChannels
                if writtenSamples < outSampleCount {
                    memset(dst.advanced(by: writtenSamples), 0, (outSampleCount - writtenSamples) * MemoryLayout<Float>.size)
                }
            }

            endGain = current

            // Real-time stereo AutoEQ + biquad EQ on primary stereo interleaved stream
            let didRunAutoEQ = (outChannels == 2 && outIdx == 0)
                ? autoEQProcessor.processInterleavedStereo(dst, frameCount: frameCount)
                : false
            let didRunGraphicEQ = (outChannels == 2 && outIdx == 0)
                ? eqProcessor.processInterleavedStereo(dst, frameCount: frameCount)
                : false
            let didRunEQ = didRunAutoEQ || didRunGraphicEQ

            // Soft-knee limiter protects against harsh digital clipping ONLY when Boost Mode (>100%)
            // or non-flat EQ is active; at unity/attenuated flat-EQ, bypass completely so loud masters
            // and Apple Music Sound Enhancer peaks stay 100% bit-transparent without buffer pumping.
            if limiterEnabled && (didRunEQ || startGain > 1.001 || current > 1.001 || target > 1.001) {
                DropletSoftLimiter.processBuffer(
                    dst,
                    sampleCount: frameCount * outChannels,
                    knownPeak: (!didRunEQ && hasStreamPeak) ? streamPeak : nil,
                    onlyAboveCeiling: false
                )
            }

            // Apply 40 ms half-cosine fade-in across the silent->audible edge (hides HAL startup step
            // discontinuity and any initial EQ impulse transient).
            if gateStartPhase == 1 {
                var p = gateStartProgress
                let rampLen = max(rtGateRampSamples, 1.0)
                var gatedPeak: Float = 0
                for frame in 0..<frameCount {
                    let mul: Float
                    if p < rampLen {
                        mul = 0.5 * (1.0 - cos(Float.pi * (p / rampLen)))
                        p += 1.0
                    } else {
                        mul = 1.0
                    }
                    let base = frame * outChannels
                    for ch in 0..<outChannels {
                        let v = dst[base + ch] * mul
                        dst[base + ch] = v
                        let a = abs(v)
                        if a > gatedPeak { gatedPeak = a }
                    }
                }
                streamPeak = gatedPeak
                if outIdx == 0 {
                    gateEndProgress = p
                }
            }
            if streamPeak > bufferPeak { bufferPeak = streamPeak }

            // Only feed mono FFT ring buffer when a Live Waveform UI is actively displaying this tap
            if spectrumActive && !capturedForFFT {
                capturedForFFT = true
                feedMonoRingBuffer(dst, frameCount: frameCount, channels: outChannels)
            }
        }

        if gateStartPhase == 1 {
            if gateEndProgress >= rtGateRampSamples {
                rtGatePhase = 2
                rtGateProgress = 0.0
                rtGateSilentSamples = 0
            } else {
                rtGateProgress = gateEndProgress
            }
        }

        if abs(target - endGain) < 1e-5 {
            endGain = target
        }
        rtCurrentGain = endGain
        updateSpectrumAfterRender(bufferPeak: bufferPeak, spectrumActive: spectrumActive)
    }

    @inline(__always)
    private func updateSpectrumAfterRender(bufferPeak: Float, spectrumActive: Bool) {
        if spectrumActive {
            let clampedPeak = min(bufferPeak, 1.0)
            let nextPeak = rtPeakLevel * 0.65 + clampedPeak * 0.35
            rtPeakLevel = nextPeak < 0.0005 ? 0 : nextPeak

            if rtPeakLevel < 0.002 {
                decaySpectrumForSilence()
            } else if samplesSinceFFT >= 256 {
                samplesSinceFFT = 0
                computeFFTSpectrum()
            }
        } else if bufferPeak > 0 || rtPeakLevel > 0 {
            let clampedPeak = min(bufferPeak, 1.0)
            let nextPeak = rtPeakLevel * 0.65 + clampedPeak * 0.35
            rtPeakLevel = nextPeak < 0.0005 ? 0 : nextPeak
            if os_unfair_lock_trylock(&spectrumLock) {
                publishedPeakLevel = rtPeakLevel
                os_unfair_lock_unlock(&spectrumLock)
            }
        }
    }

    @inline(__always)
    private func feedMonoRingBuffer(_ samples: UnsafeMutablePointer<Float>, frameCount: Int, channels: Int) {
        let mask = Self.fftSize - 1
        var writeIdx = ringWriteIndex
        if channels == 2 {
            for frame in 0..<frameCount {
                let base = frame * 2
                ringBuffer[writeIdx] = (samples[base] + samples[base + 1]) * 0.5
                writeIdx = (writeIdx + 1) & mask
            }
        } else if channels == 1 {
            for frame in 0..<frameCount {
                ringBuffer[writeIdx] = samples[frame]
                writeIdx = (writeIdx + 1) & mask
            }
        } else {
            let inv = 1.0 / Float(channels)
            for frame in 0..<frameCount {
                var sum: Float = 0
                let base = frame * channels
                for ch in 0..<channels {
                    sum += samples[base + ch]
                }
                ringBuffer[writeIdx] = sum * inv
                writeIdx = (writeIdx + 1) & mask
            }
        }
        ringWriteIndex = writeIdx
        samplesSinceFFT += frameCount
    }

    @inline(__always)
    private func computeFFTSpectrum() {
        guard let fftSetup else { return }

        // Linearize circular ring buffer into `windowed`
        let tailCount = Self.fftSize - ringWriteIndex
        if tailCount > 0 {
            memcpy(windowed, ringBuffer.advanced(by: ringWriteIndex), tailCount * MemoryLayout<Float>.size)
        }
        if ringWriteIndex > 0 {
            memcpy(windowed.advanced(by: tailCount), ringBuffer, ringWriteIndex * MemoryLayout<Float>.size)
        }

        // Apply Hann window
        vDSP_vmul(windowed, 1, window, 1, windowed, 1, vDSP_Length(Self.fftSize))

        // Pack real samples into split complex & run forward in-place FFT
        var split = DSPSplitComplex(realp: realPart, imagp: imagPart)
        windowed.withMemoryRebound(to: DSPComplex.self, capacity: Self.halfN) { complexPtr in
            vDSP_ctoz(complexPtr, 2, &split, 1, vDSP_Length(Self.halfN))
        }
        vDSP_fft_zrip(fftSetup, &split, 1, Self.log2n, FFTDirection(FFT_FORWARD))

        // Squared magnitudes normalized by N^2
        vDSP_zvmags(&split, 1, magnitudes, 1, vDSP_Length(Self.halfN))
        var normScale: Float = 1.0 / Float(Self.fftSize * Self.fftSize)
        vDSP_vsmul(magnitudes, 1, &normScale, magnitudes, 1, vDSP_Length(Self.halfN))

        let noiseAmount = rtLowMidNoiseAmount
        let minDB: Float = -56.0
        let invRangeDB: Float = 1.0 / 46.0 // -10 - (-56)

        var anySignal = false

        // Map FFT bins into 52 log-spaced visual bars (10*log10(power) + tiltDB eliminates sqrt)
        for bar in 0..<Self.barCount {
            let start = binStarts[bar]
            let end = binEnds[bar]
            var maxPower: Float = 0
            var sumPower: Float = 0
            let binCount = Float(max(end - start + 1, 1))
            for b in start...end {
                let p = magnitudes[b]
                sumPower += p
                if p > maxPower { maxPower = p }
            }
            let blendedPower = maxPower * 0.65 + (sumPower / binCount) * 0.35
            let db = 10.0 * log10(max(blendedPower, 1e-14)) + barWeightDB[bar]
            let normalized = min(max((db - minDB) * invRangeDB, 0.0), 1.0)
            let sensitivity = sensitivityMultipliers[bar]
            var shaped = normalized > 0 ? min(pow(normalized, 1.15) * 1.48 * sensitivity, 1.0) : 0.0

            // Organic per-bar random height/size variation in Low & Low-Mid to break up FFT bin banding
            let zoneWeight = lowMidNoiseWeights[bar]
            let noiseAmt = noiseAmount * zoneWeight
            if noiseAmt > 0.001 && shaped > 0.01 {
                let targetNoise = nextUnitRandomSigned()
                let smoothNoise = barNoiseState[bar] * 0.72 + targetNoise * 0.28
                barNoiseState[bar] = smoothNoise
                let sizeMultiplier = max(0.15, 1.0 + smoothNoise * noiseAmt * 0.75)
                shaped = min(shaped * sizeMultiplier, 1.0)
            } else {
                barNoiseState[bar] *= 0.80
                if abs(barNoiseState[bar]) < 1e-4 { barNoiseState[bar] = 0 }
            }

            let prev = bandLevels[bar]
            let smoothed: Float
            if shaped > prev {
                smoothed = prev * 0.40 + shaped * 0.60   // Snappy transient attack
            } else {
                smoothed = prev * 0.74 + shaped * 0.26   // Organic Apple-style release
            }
            let finalVal: Float = smoothed < 0.008 ? 0.0 : min(smoothed, 1.0)
            bandLevels[bar] = finalVal
            if finalVal > 0.01 { anySignal = true }
        }

        if os_unfair_lock_trylock(&spectrumLock) {
            publishedPeakLevel = rtPeakLevel
            publishedHasSignal = anySignal
            memcpy(publishedBandLevels, bandLevels, Self.barCount * MemoryLayout<Float>.size)
            os_unfair_lock_unlock(&spectrumLock)
        }
    }

    @inline(__always)
    private func decaySpectrumForSilence() {
        rtPeakLevel *= 0.78
        if rtPeakLevel < 0.0005 { rtPeakLevel = 0 }
        var anySignal = false
        for i in 0..<Self.barCount {
            let next = bandLevels[i] * 0.72
            let val: Float = next < 0.008 ? 0.0 : next
            bandLevels[i] = val
            if val > 0.01 { anySignal = true }
        }
        if os_unfair_lock_trylock(&spectrumLock) {
            publishedPeakLevel = rtPeakLevel
            publishedHasSignal = anySignal
            memcpy(publishedBandLevels, bandLevels, Self.barCount * MemoryLayout<Float>.size)
            os_unfair_lock_unlock(&spectrumLock)
        }
    }
}

// MARK: - Asynchronous Background CoreAudio Tap Lifecycle Box

/// Owns the CoreAudio process tap, private aggregate device, and IOProc handles strictly on
/// `DropletCoreAudioTap.lifecycleQueue` so MainActor never blocks on `coreaudiod` Mach IPC.
private final class DropletTapHardwareSession: @unchecked Sendable {
    let pid: pid_t
    let processObjectIDs: [AudioObjectID]
    let renderState: DropletTapRenderState

    private var stateLock = os_unfair_lock_s()
    private var _generation: UInt64 = 0
    private var _isActive: Bool = false
    private var _isActivating: Bool = false
    private var _targetDeviceUID: String
    private var _mode: DropletTapMode

    // Exclusively touched on `DropletCoreAudioTap.lifecycleQueue`
    private var tapDescriptionStorage: AnyObject?
    private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateDeviceID: AudioDeviceID = AudioDeviceID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var ioProcClientData: UnsafeMutableRawPointer?

    init(
        pid: pid_t,
        processObjectIDs: [AudioObjectID],
        targetDeviceUID: String,
        mode: DropletTapMode,
        renderState: DropletTapRenderState
    ) {
        self.pid = pid
        self.processObjectIDs = processObjectIDs
        self._targetDeviceUID = targetDeviceUID
        self._mode = mode
        self.renderState = renderState
    }

    deinit {
        // Safety net: ensure CoreAudio handles can never leak even if dropped unexpectedly
        let agg = aggregateDeviceID
        let proc = ioProcID
        let clientData = ioProcClientData
        let tap = tapID
        if agg != AudioDeviceID(kAudioObjectUnknown) || tap != AudioObjectID(kAudioObjectUnknown) {
            Self.destroyHandles(agg: agg, proc: proc, clientData: clientData, tap: tap)
        }
    }

    var isActive: Bool {
        os_unfair_lock_lock(&stateLock)
        let v = _isActive
        os_unfair_lock_unlock(&stateLock)
        return v
    }

    var isActiveOrActivating: Bool {
        os_unfair_lock_lock(&stateLock)
        let v = _isActive || _isActivating
        os_unfair_lock_unlock(&stateLock)
        return v
    }

    var targetDeviceUID: String {
        os_unfair_lock_lock(&stateLock)
        let v = _targetDeviceUID
        os_unfair_lock_unlock(&stateLock)
        return v
    }

    var mode: DropletTapMode {
        os_unfair_lock_lock(&stateLock)
        let v = _mode
        os_unfair_lock_unlock(&stateLock)
        return v
    }

    func beginActivation(deviceUID: String, mode: DropletTapMode) -> UInt64 {
        os_unfair_lock_lock(&stateLock)
        _generation &+= 1
        let gen = _generation
        _targetDeviceUID = deviceUID
        _mode = mode
        _isActivating = true
        os_unfair_lock_unlock(&stateLock)
        return gen
    }

    func beginInvalidation() -> UInt64 {
        os_unfair_lock_lock(&stateLock)
        _generation &+= 1
        let gen = _generation
        _isActive = false
        _isActivating = false
        os_unfair_lock_unlock(&stateLock)
        return gen
    }

    private func isCurrentGeneration(_ gen: UInt64) -> Bool {
        os_unfair_lock_lock(&stateLock)
        let matches = (_generation == gen)
        os_unfair_lock_unlock(&stateLock)
        return matches
    }

    private func finishActivation(gen: UInt64, success: Bool) {
        os_unfair_lock_lock(&stateLock)
        if _generation == gen {
            _isActivating = false
            _isActive = success
        }
        os_unfair_lock_unlock(&stateLock)
    }

    /// Runs exclusively on `DropletCoreAudioTap.lifecycleQueue`.
    func performActivateOnQueue(
        deviceUID: String,
        mode: DropletTapMode,
        gen: UInt64,
        forceSilenceBeforeRebuild: Bool = false
    ) -> Error? {
        guard isCurrentGeneration(gen) else { return nil }
        guard #available(macOS 14.2, *) else {
            finishActivation(gen: gen, success: false)
            return nil
        }
        guard !processObjectIDs.isEmpty else {
            finishActivation(gen: gen, success: false)
            return nil
        }

        if forceSilenceBeforeRebuild && aggregateDeviceID != AudioDeviceID(kAudioObjectUnknown) {
            renderState.isForceSilenced = true
        }

        // Tear down any prior hardware objects before rebuilding
        performTeardownOnQueue()
        guard isCurrentGeneration(gen) else { return nil }

        let isPassive = (mode == .passiveMonitor)
        let tapDescription = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        tapDescription.uuid = UUID()
        tapDescription.muteBehavior = isPassive ? .unmuted : .mutedWhenTapped
        tapDescription.isPrivate = true

        var createdTapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(tapDescription, &createdTapID)
        guard tapStatus == noErr, createdTapID != AudioObjectID(kAudioObjectUnknown) else {
            finishActivation(gen: gen, success: false)
            return NSError(domain: NSOSStatusErrorDomain, code: Int(tapStatus))
        }
        tapDescriptionStorage = tapDescription
        tapID = createdTapID

        guard isCurrentGeneration(gen) else {
            performTeardownOnQueue()
            return nil
        }

        let tapUID = (try? readTapUID(tapID: createdTapID)) ?? tapDescription.uuid.uuidString
        let aggUID = "AdvancedAudioControl-\(pid)-\(UUID().uuidString)"
        let aggregateDescription: [String: Any]

        if isPassive {
            // Read-only tap-only aggregate (no output sub-device, .unmuted):
            // Never intercepts, resamples, or modifies the app's native audio playback.
            aggregateDescription = [
                kAudioAggregateDeviceNameKey: "AdvancedAudioControl-Monitor-\(pid)",
                kAudioAggregateDeviceUIDKey: aggUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [
                    [
                        kAudioSubTapUIDKey: tapUID,
                        kAudioSubTapDriftCompensationKey: false
                    ]
                ]
            ]
        } else {
            let tapSampleRate = readTapSampleRate(tapID: createdTapID)
            let driftComp = shouldEnableSubTapDriftCompensation(
                targetDeviceUID: deviceUID,
                tapSampleRate: tapSampleRate
            )
            aggregateDescription = [
                kAudioAggregateDeviceNameKey: "AdvancedAudioControl-\(pid)",
                kAudioAggregateDeviceUIDKey: aggUID,
                kAudioAggregateDeviceMainSubDeviceKey: deviceUID,
                kAudioAggregateDeviceClockDeviceKey: deviceUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: true,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [
                    [
                        kAudioSubDeviceUIDKey: deviceUID,
                        kAudioSubDeviceDriftCompensationKey: false
                    ]
                ],
                kAudioAggregateDeviceTapListKey: [
                    [
                        kAudioSubTapUIDKey: tapUID,
                        kAudioSubTapDriftCompensationKey: driftComp
                    ]
                ]
            ]
        }

        var createdAggID: AudioDeviceID = AudioDeviceID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &createdAggID)
        guard aggStatus == noErr, createdAggID != AudioObjectID(kAudioObjectUnknown) else {
            performTeardownOnQueue()
            finishActivation(gen: gen, success: false)
            return NSError(domain: NSOSStatusErrorDomain, code: Int(aggStatus))
        }
        aggregateDeviceID = createdAggID

        // Wait asynchronously on this background queue via CoreAudio property listener (zero MainActor stall)
        let alive = waitUntilDeviceAlive(deviceID: createdAggID, timeout: 1.0, gen: gen)
        guard isCurrentGeneration(gen) else {
            performTeardownOnQueue()
            return nil
        }
        guard alive else {
            performTeardownOnQueue()
            finishActivation(gen: gen, success: false)
            return NSError(
                domain: "AdvancedAudioControl.Tap",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Aggregate device did not become alive within timeout"]
            )
        }

        let sampleRate = readNominalSampleRate(deviceID: createdAggID)
        if isPassive {
            // Request a low-latency 512-frame buffer (~10.7 ms @ 48 kHz = ~94 Hz) on tap-only
            // passive monitors so CoreAudio never defaults to large 2048–4096 frame bursts.
            requestLowLatencyBufferSize(deviceID: createdAggID, preferredFrames: 512)
        }
        renderState.configureForSampleRate(sampleRate, passiveMonitor: isPassive)

        let (status, procID, clientData) = DropletTapRenderState.createDirectIOProc(
            on: createdAggID,
            state: renderState
        )
        guard status == noErr, let procID else {
            performTeardownOnQueue()
            finishActivation(gen: gen, success: false)
            return NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        ioProcID = procID
        ioProcClientData = clientData

        // Disable unused hardware input streams on duplex outputs so only the trailing tap stream runs
        if !isPassive {
            disableHardwareInputStreams(aggregateID: createdAggID, procID: procID)
        }

        guard isCurrentGeneration(gen) else {
            performTeardownOnQueue()
            return nil
        }

        let startStatus = AudioDeviceStart(createdAggID, procID)
        if startStatus != noErr {
            performTeardownOnQueue()
            finishActivation(gen: gen, success: false)
            return NSError(domain: NSOSStatusErrorDomain, code: Int(startStatus))
        }

        finishActivation(gen: gen, success: true)
        return nil
    }

    /// Runs exclusively on `DropletCoreAudioTap.lifecycleQueue`.
    func performTeardownOnQueue() {
        let agg = aggregateDeviceID
        let proc = ioProcID
        let clientData = ioProcClientData
        let tap = tapID

        ioProcID = nil
        ioProcClientData = nil
        aggregateDeviceID = AudioDeviceID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        tapDescriptionStorage = nil

        Self.destroyHandles(agg: agg, proc: proc, clientData: clientData, tap: tap)
    }

    private static func destroyHandles(
        agg: AudioDeviceID,
        proc: AudioDeviceIOProcID?,
        clientData: UnsafeMutableRawPointer?,
        tap: AudioObjectID
    ) {
        if agg != AudioDeviceID(kAudioObjectUnknown) {
            if let proc {
                AudioDeviceStop(agg, proc)
                AudioDeviceDestroyIOProcID(agg, proc)
            }
            DropletTapRenderState.releaseDirectIOProcClientData(clientData)
            AudioHardwareDestroyAggregateDevice(agg)
        } else {
            DropletTapRenderState.releaseDirectIOProcClientData(clientData)
        }
        if #available(macOS 14.2, *), tap != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tap)
        }
    }

    // MARK: - Background CoreAudio Property Helpers

    private func isAlive(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &alive) == noErr && alive != 0
    }

    private func waitUntilDeviceAlive(deviceID: AudioDeviceID, timeout: TimeInterval, gen: UInt64) -> Bool {
        if isAlive(deviceID) { return true }

        let semaphore = DispatchSemaphore(value: 0)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let listenerQueue = DispatchQueue.global(qos: .userInitiated)
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            semaphore.signal()
        }
        let added = AudioObjectAddPropertyListenerBlock(deviceID, &address, listenerQueue, block) == noErr
        defer {
            if added {
                AudioObjectRemovePropertyListenerBlock(deviceID, &address, listenerQueue, block)
            }
        }

        let deadline = CFAbsoluteTimeGetCurrent() + timeout
        while CFAbsoluteTimeGetCurrent() < deadline {
            guard isCurrentGeneration(gen) else { return false }
            if isAlive(deviceID) { return true }
            let remaining = max(0.005, min(0.04, deadline - CFAbsoluteTimeGetCurrent()))
            _ = semaphore.wait(timeout: .now() + remaining)
        }
        return isAlive(deviceID)
    }

    private func disableHardwareInputStreams(aggregateID: AudioDeviceID, procID: AudioDeviceIOProcID) {
        let inputCount = streamCount(deviceID: aggregateID, scope: kAudioObjectPropertyScopeInput)
        let outputCount = streamCount(deviceID: aggregateID, scope: kAudioObjectPropertyScopeOutput)
        guard inputCount > 0, outputCount > 0 else { return }
        let usedInputStreams = min(outputCount, inputCount)
        guard inputCount > usedInputStreams else { return }

        let headerSize = MemoryLayout<UnsafeMutableRawPointer>.size + MemoryLayout<UInt32>.size
        let totalSize = headerSize + inputCount * MemoryLayout<UInt32>.size
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: totalSize,
            alignment: MemoryLayout<UnsafeMutableRawPointer>.alignment
        )
        defer { raw.deallocate() }

        raw.storeBytes(of: unsafeBitCast(procID, to: UnsafeMutableRawPointer.self), as: UnsafeMutableRawPointer.self)
        raw.storeBytes(of: UInt32(inputCount), toByteOffset: MemoryLayout<UnsafeMutableRawPointer>.size, as: UInt32.self)
        let flags = raw.advanced(by: headerSize).assumingMemoryBound(to: UInt32.self)
        for i in 0..<inputCount {
            flags[i] = i >= (inputCount - usedInputStreams) ? 1 : 0
        }

        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyIOProcStreamUsage,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectSetPropertyData(aggregateID, &addr, 0, nil, UInt32(totalSize), raw)
    }

    private func streamCount(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        return Int(size) / MemoryLayout<AudioStreamID>.size
    }

    private func resolveDeviceID(forUID uid: String) -> AudioDeviceID? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var cfUID = uid as CFString
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafePointer(to: &cfUID) { uidPtr in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &addr,
                UInt32(MemoryLayout<CFString>.size),
                uidPtr,
                &size,
                &deviceID
            )
        }
        if status == noErr && deviceID != AudioDeviceID(kAudioObjectUnknown) {
            return deviceID
        }

        // Fallback: enumerate system devices in case CoreAudio UID translation lags during reconnect
        var listAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var listSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &listAddr, 0, nil, &listSize) == noErr,
              listSize > 0 else { return nil }
        let count = Int(listSize) / MemoryLayout<AudioDeviceID>.size
        var ids = Array(repeating: AudioDeviceID(kAudioObjectUnknown), count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &listAddr, 0, nil, &listSize, &ids) == noErr else {
            return nil
        }
        var uidAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        for id in ids where id != AudioDeviceID(kAudioObjectUnknown) {
            var unmanaged: Unmanaged<CFString>?
            var uSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            if AudioObjectGetPropertyData(id, &uidAddr, 0, nil, &uSize, &unmanaged) == noErr,
               let candidate = unmanaged?.takeRetainedValue() as String?,
               candidate == uid {
                return id
            }
        }
        return nil
    }

    private func readTapSampleRate(tapID: AudioObjectID) -> Double? {
        guard #available(macOS 14.2, *) else { return nil }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &asbd) == noErr,
              asbd.mSampleRate > 0 else { return nil }
        return asbd.mSampleRate
    }

    /// Sub-tap drift compensation MUST be OFF when the tap and output share a clock domain
    /// (Bluetooth A2DP/SCO or virtual devices — enabling it makes the HAL varispeed resampler
    /// fight Bluetooth wireless frame jitter, producing audible crackling/crunchy distortion).
    /// Enable it for wired/USB outputs OR when cross-rate routing (`tapRate != outputRate`) requires SRC.
    private func shouldEnableSubTapDriftCompensation(targetDeviceUID: String, tapSampleRate: Double?) -> Bool {
        guard let deviceID = resolveDeviceID(forUID: targetDeviceUID) else {
            // Default OFF on unresolvable device (matches FineTune 638175d: safer on unknown BT)
            return false
        }
        var transport: UInt32 = 0
        var tSize = UInt32(MemoryLayout<UInt32>.size)
        var tAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let transportKnown = AudioObjectGetPropertyData(deviceID, &tAddr, 0, nil, &tSize, &transport) == noErr
        let isBTOrVirtual = !transportKnown
            || transport == kAudioDeviceTransportTypeBluetooth
            || transport == kAudioDeviceTransportTypeBluetoothLE
            || transport == kAudioDeviceTransportTypeVirtual

        if isBTOrVirtual {
            // Only enable if tap & Bluetooth/virtual target run at genuinely different sample rates
            // (e.g. cross-device routing from 44.1 kHz speakers default to 48 kHz AirPods).
            if let tapSampleRate {
                let targetRate = readNominalSampleRate(deviceID: deviceID)
                if abs(tapSampleRate - targetRate) > 1.0 {
                    return true
                }
            }
            return false
        }
        return true
    }

    private func readTapUID(tapID: AudioObjectID) throws -> String {
        guard #available(macOS 14.2, *) else { return "" }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var unmanaged: Unmanaged<CFString>?
        let status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &unmanaged)
        guard status == noErr, let uid = unmanaged?.takeRetainedValue() as String? else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return uid
    }

    private func readNominalSampleRate(deviceID: AudioDeviceID) -> Double {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 48_000
        var size = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate)
        return (status == noErr && rate > 0) ? rate : 48_000
    }

    private func requestLowLatencyBufferSize(deviceID: AudioDeviceID, preferredFrames: UInt32) {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSize,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(deviceID, &addr),
              AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr,
              settable.boolValue else { return }

        var target = preferredFrames
        var rangeAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSizeRange,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var range = AudioValueRange()
        var rangeSize = UInt32(MemoryLayout<AudioValueRange>.size)
        if AudioObjectHasProperty(deviceID, &rangeAddr),
           AudioObjectGetPropertyData(deviceID, &rangeAddr, 0, nil, &rangeSize, &range) == noErr,
           range.mMaximum >= range.mMinimum, range.mMinimum > 0 {
            let clamped = min(max(Double(target), range.mMinimum), range.mMaximum)
            target = UInt32(clamped.rounded())
        }
        _ = AudioObjectSetPropertyData(deviceID, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &target)
    }
}

// MARK: - MainActor Tap Lifecycle Facade (Non-Blocking)

@MainActor
final class DropletCoreAudioTap {
    private nonisolated static let lifecycleQueue = DispatchQueue(
        label: "AdvancedAudioControl.TapLifecycle",
        qos: .userInitiated
    )

    let pid: pid_t
    let processObjectIDs: [AudioObjectID]

    private let renderState = DropletTapRenderState(sampleRate: 48_000)
    private let session: DropletTapHardwareSession

    var targetDeviceUID: String { session.targetDeviceUID }
    var mode: DropletTapMode { session.mode }

    var gain: Float {
        get { renderState.targetGain }
        set { renderState.targetGain = newValue }
    }

    var isMuted: Bool {
        get { renderState.isMuted }
        set { renderState.isMuted = newValue }
    }

    var isSpectrumActive: Bool {
        get { renderState.isSpectrumActive }
        set { renderState.isSpectrumActive = newValue }
    }

    var isSoftLimiterEnabled: Bool {
        get { renderState.isSoftLimiterEnabled }
        set { renderState.isSoftLimiterEnabled = newValue }
    }

    var peakLevel: Float { renderState.peakLevel }

    var isActive: Bool { session.isActive }
    var isActiveOrActivating: Bool { session.isActiveOrActivating }

    /// Zero-allocation copy of the 52 live vDSP FFT spectrum bars into `buffer`.
    func copySpectrum(into buffer: inout [Float]) -> Bool {
        renderState.copySpectrum(into: &buffer)
    }

    /// Zero-allocation element-wise max of this tap's 52 FFT bars into `buffer`.
    func accumulateMaxSpectrum(into buffer: inout [Float]) -> Bool {
        renderState.accumulateMaxSpectrum(into: &buffer)
    }

    /// Convenience snapshot for infrequent MCP diagnostics.
    func liveSpectrumSnapshot() -> [Double] {
        renderState.copySpectrumDoubles()
    }

    init(
        pid: pid_t,
        processObjectIDs: [AudioObjectID],
        targetDeviceUID: String,
        mode: DropletTapMode = .activeProcessing
    ) {
        self.pid = pid
        self.processObjectIDs = processObjectIDs
        self.session = DropletTapHardwareSession(
            pid: pid,
            processObjectIDs: processObjectIDs,
            targetDeviceUID: targetDeviceUID,
            mode: mode,
            renderState: renderState
        )
    }

    /// Scans CoreAudio for any orphaned `AdvancedAudioControl-*` aggregate devices left behind
    /// by a prior crash or force-quit and destroys them on the background lifecycle queue.
    nonisolated static func destroyOrphanedAggregatesAsync() {
        lifecycleQueue.async {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
                  size > 0 else { return }
            let count = Int(size) / MemoryLayout<AudioDeviceID>.size
            var ids = Array(repeating: AudioDeviceID(kAudioObjectUnknown), count: count)
            guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else {
                return
            }

            var tAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyTransportType,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var nameAddr = AudioObjectPropertyAddress(
                mSelector: kAudioObjectPropertyName,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            for devID in ids where devID != AudioDeviceID(kAudioObjectUnknown) {
                var transport: UInt32 = 0
                var tSize = UInt32(MemoryLayout<UInt32>.size)
                guard AudioObjectGetPropertyData(devID, &tAddr, 0, nil, &tSize, &transport) == noErr,
                      transport == kAudioDeviceTransportTypeAggregate else { continue }
                var unmanaged: Unmanaged<CFString>?
                var nSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
                guard AudioObjectGetPropertyData(devID, &nameAddr, 0, nil, &nSize, &unmanaged) == noErr,
                      let name = unmanaged?.takeRetainedValue() as String?,
                      name.hasPrefix("AdvancedAudioControl-") else { continue }
                _ = AudioHardwareDestroyAggregateDevice(devID)
            }
        }
    }

    func updateEQ(_ eq: DropletThreeBandEQ, mode: DropletEQMode = .basic) {
        renderState.eqProcessor.updateEQ(eq, mode: mode)
    }

    func updateAutoEQ(profile: DropletAutoEQProfile?, preampEnabled: Bool) {
        renderState.autoEQProcessor.updateProfile(profile, preampEnabled: preampEnabled)
    }

    func updateWaveformSensitivity(_ config: DropletWaveformSensitivityConfig) {
        renderState.updateSensitivityMultipliers(
            config.barMultipliers(count: DropletTapRenderState.barCount),
            lowMidNoise: Float(config.lowMidNoise)
        )
    }

    /// Activates the CoreAudio process tap asynchronously on the serial background lifecycle queue
    /// so Droppy's MainActor never stalls on HAL IPC or aggregate device bring-up.
    func activateAsync(completion: (@MainActor @Sendable (Error?) -> Void)? = nil) {
        let uid = session.targetDeviceUID
        let currentMode = session.mode
        let gen = session.beginActivation(deviceUID: uid, mode: currentMode)
        let sessionRef = session
        Self.lifecycleQueue.async {
            let error = sessionRef.performActivateOnQueue(deviceUID: uid, mode: currentMode, gen: gen)
            if let completion {
                Task { @MainActor in
                    completion(error)
                }
            }
        }
    }

    func switchDeviceAsync(
        to newDeviceUID: String,
        mode newMode: DropletTapMode? = nil,
        forceRebuild: Bool = false,
        completion: (@MainActor @Sendable (Error?) -> Void)? = nil
    ) {
        let resolvedMode = newMode ?? session.mode
        if !forceRebuild,
           resolvedMode == session.mode,
           (resolvedMode == .passiveMonitor || newDeviceUID == session.targetDeviceUID),
           session.isActiveOrActivating {
            completion?(nil)
            return
        }
        let gen = session.beginActivation(deviceUID: newDeviceUID, mode: resolvedMode)
        let sessionRef = session
        Self.lifecycleQueue.async {
            let error = sessionRef.performActivateOnQueue(
                deviceUID: newDeviceUID,
                mode: resolvedMode,
                gen: gen,
                forceSilenceBeforeRebuild: forceRebuild
            )
            if let completion {
                Task { @MainActor in
                    completion(error)
                }
            }
        }
    }

    func invalidateAsync() {
        _ = session.beginInvalidation()
        let sessionRef = session
        Self.lifecycleQueue.async {
            sessionRef.performTeardownOnQueue()
        }
    }

    /// Synchronous teardown used strictly during `DropletAudioEngine.deactivate()` so no HAL
    /// callback can outlive droplet deactivation.
    func invalidateSync() {
        _ = session.beginInvalidation()
        let sessionRef = session
        Self.lifecycleQueue.sync {
            sessionRef.performTeardownOnQueue()
        }
    }
}
