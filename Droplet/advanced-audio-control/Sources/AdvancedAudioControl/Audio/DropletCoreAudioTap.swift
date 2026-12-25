//
//  DropletCoreAudioTap.swift
//  AdvancedAudioControl
//
//  Per-app CoreAudio process tap controller using 100% public macOS 14.2+ CoreAudio APIs.
//  Forked from FineTune's ProcessTapController architecture: routes individual app audio
//  through a private aggregate device with RT-safe gain ramping (up to 200% + SoftLimiter),
//  mute, 3-band/10-band biquad EQ, and a real-time zero-allocation 512-point vDSP FFT
//  spectrum analyzer feeding the 52-bar AirPods-style live waveform.
//
//  IMPORTANT (Swift 6 Concurrency):
//  All CoreAudio HAL I/O callback closures MUST be created in a `nonisolated` context on a
//  non-actor-isolated `DropletTapRenderState` object so Swift 6 never inserts a MainActor
//  isolation check (`_swift_task_checkIsolatedSwift`) on the real-time HAL I/O thread.
//

import Accelerate
import AudioToolbox
import Foundation

// MARK: - Non-Actor Real-Time Audio Render State (Zero Allocation / Zero Locks on HAL Thread)

private final class DropletTapRenderState: @unchecked Sendable {
    static let fftSize: Int = 512
    static let log2n: vDSP_Length = 9
    static let halfN: Int = 256
    static let barCount: Int = DropletThreeBandEQ.spectrumBarCount

    var targetGain: Float = 1.0
    var currentGain: Float = 1.0
    var isMuted: Bool = false
    var peakLevel: Float = 0.0
    var rampCoefficient: Float = 0.002
    let eqProcessor: DropletBiquadEQProcessor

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
    private let barWeights: UnsafeMutablePointer<Float>
    private let sensitivityMultipliers: UnsafeMutablePointer<Float>
    private let lowMidNoiseWeights: UnsafeMutablePointer<Float>
    private let barNoiseState: UnsafeMutablePointer<Float>

    var lowMidNoiseAmount: Float = Float(DropletWaveformSensitivityConfig.default.lowMidNoise)
    private var noiseSeed: UInt32 = 0x6D2B_79F5

    private var ringWriteIndex: Int = 0
    private var samplesSinceFFT: Int = 0
    private var sampleRate: Double

    init(sampleRate: Double = 48_000) {
        self.sampleRate = sampleRate
        self.eqProcessor = DropletBiquadEQProcessor(sampleRate: sampleRate)
        self.fftSetup = vDSP_create_fftsetup(Self.log2n, FFTRadix(kFFTRadix2))

        self.ringBuffer = .allocate(capacity: Self.fftSize)
        self.window = .allocate(capacity: Self.fftSize)
        self.windowed = .allocate(capacity: Self.fftSize)
        self.realPart = .allocate(capacity: Self.halfN)
        self.imagPart = .allocate(capacity: Self.halfN)
        self.magnitudes = .allocate(capacity: Self.halfN)
        self.bandLevels = .allocate(capacity: Self.barCount)
        self.binStarts = .allocate(capacity: Self.barCount)
        self.binEnds = .allocate(capacity: Self.barCount)
        self.barWeights = .allocate(capacity: Self.barCount)
        self.sensitivityMultipliers = .allocate(capacity: Self.barCount)
        self.lowMidNoiseWeights = .allocate(capacity: Self.barCount)
        self.barNoiseState = .allocate(capacity: Self.barCount)

        ringBuffer.initialize(repeating: 0, count: Self.fftSize)
        window.initialize(repeating: 0, count: Self.fftSize)
        windowed.initialize(repeating: 0, count: Self.fftSize)
        realPart.initialize(repeating: 0, count: Self.halfN)
        imagPart.initialize(repeating: 0, count: Self.halfN)
        magnitudes.initialize(repeating: 0, count: Self.halfN)
        bandLevels.initialize(repeating: 0, count: Self.barCount)
        binStarts.initialize(repeating: 1, count: Self.barCount)
        binEnds.initialize(repeating: 1, count: Self.barCount)
        barWeights.initialize(repeating: 1, count: Self.barCount)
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
        recomputeLogBins(for: sampleRate)
    }

    deinit {
        if let fftSetup {
            vDSP_destroy_fftsetup(fftSetup)
        }
        ringBuffer.deallocate()
        window.deallocate()
        windowed.deallocate()
        realPart.deallocate()
        imagPart.deallocate()
        magnitudes.deallocate()
        bandLevels.deallocate()
        binStarts.deallocate()
        binEnds.deallocate()
        barWeights.deallocate()
        sensitivityMultipliers.deallocate()
        lowMidNoiseWeights.deallocate()
        barNoiseState.deallocate()
    }

    @inline(__always)
    private func nextUnitRandomSigned() -> Float {
        var x = noiseSeed
        x ^= x << 13
        x ^= x >> 17
        x ^= x << 5
        noiseSeed = x
        // Map UInt32 uniformly into [-1.0, +1.0] without allocation
        let unit = Float(x & 0x00FF_FFFF) / Float(0x00FF_FFFF)
        return unit * 2.0 - 1.0
    }

    /// Lock-free RT-safe update of the 52 per-bar waveform sensitivity multipliers + low/low-mid noise.
    func updateSensitivityMultipliers(_ values: [Float], lowMidNoise: Float) {
        let count = min(values.count, Self.barCount)
        for i in 0..<count {
            let v = values[i]
            sensitivityMultipliers[i] = v.isFinite ? max(v, 0.05) : 1.0
        }
        lowMidNoiseAmount = lowMidNoise.isFinite ? min(max(lowMidNoise, 0.0), 1.0) : 0.0
    }

    /// Recomputes logarithmic frequency-bin ranges (`45 Hz` -> `16 kHz`) across all 52 spectrum bars.
    /// Called only on setup / sample-rate changes before `AudioDeviceStart`.
    func updateSampleRate(_ rate: Double) {
        let validRate = rate > 8_000 ? rate : 48_000
        sampleRate = validRate
        eqProcessor.updateSampleRate(validRate)
        recomputeLogBins(for: validRate)
    }

    private func recomputeLogBins(for rate: Double) {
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

            // Pink-noise tilt compensation (~+2.6 dB/octave) so bass, vocals, and treble balance cleanly
            let octavesAboveMin = max(0.0, log2(centerFreq / minFreq))
            barWeights[bar] = Float(pow(10.0, (octavesAboveMin * 2.1) / 20.0))
        }
    }

    /// Lock-free snapshot of the 52 live FFT bars (aligned Float reads are atomic on ARM64/x86-64).
    func copySpectrum() -> [Double] {
        if isMuted || peakLevel < 0.002 {
            return DropletThreeBandEQ.idleSpectrum
        }
        var out = [Double](repeating: 0.0, count: Self.barCount)
        for i in 0..<Self.barCount {
            let v = Double(bandLevels[i])
            out[i] = v < 0.01 ? 0.0 : min(v, 1.0)
        }
        return out
    }

    /// Creates a completely nonisolated AudioDeviceIOProcBlock (zero actor isolation checks on RT thread).
    static func createIOProc(
        on deviceID: AudioDeviceID,
        queue: DispatchQueue,
        state: DropletTapRenderState
    ) -> (OSStatus, AudioDeviceIOProcID?) {
        var procID: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, queue) { _, inInputData, _, outOutputData, _ in
            state.renderAudio(input: inInputData, output: outOutputData)
        }
        return (status, procID)
    }

    // MARK: - Real-Time Audio Callback (Zero Allocation / Zero Locks / Zero Actor Checks)

    func renderAudio(
        input: UnsafePointer<AudioBufferList>,
        output: UnsafeMutablePointer<AudioBufferList>
    ) {
        let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outList = UnsafeMutableAudioBufferListPointer(output)
        let inputBufferCount = inList.count
        let outputBufferCount = outList.count
        guard inputBufferCount > 0, outputBufferCount > 0 else { return }

        if isMuted {
            for outIdx in 0..<outputBufferCount {
                if let outRaw = outList[outIdx].mData {
                    memset(outRaw, 0, Int(outList[outIdx].mDataByteSize))
                }
            }
            decaySpectrumForSilence()
            return
        }

        let target = targetGain
        var current = currentGain
        let coeff = rampCoefficient
        var bufferPeak: Float = 0
        var capturedForFFT = false

        // Map trailing input stream(s) (the process tap) to output stream(s) — matches FineTune's
        // processMappedBuffers so duplex output devices never misread hardware mic buffers as tap audio.
        for outIdx in 0..<outputBufferCount {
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

            if inChannels == outChannels {
                let sampleCount = frameCount * inChannels
                for frame in 0..<frameCount {
                    current += (target - current) * coeff
                    let base = frame * inChannels
                    for ch in 0..<inChannels {
                        let s = src[base + ch] * current
                        dst[base + ch] = s
                        let mag = abs(s)
                        if mag > bufferPeak { bufferPeak = mag }
                    }
                }
                if sampleCount < outSampleCount {
                    memset(dst.advanced(by: sampleCount), 0, (outSampleCount - sampleCount) * MemoryLayout<Float>.size)
                }
            } else {
                let copiedChannels = min(inChannels, outChannels)
                for frame in 0..<frameCount {
                    current += (target - current) * coeff
                    let inBase = frame * inChannels
                    let outBase = frame * outChannels
                    for ch in 0..<copiedChannels {
                        let s = src[inBase + ch] * current
                        dst[outBase + ch] = s
                        let mag = abs(s)
                        if mag > bufferPeak { bufferPeak = mag }
                    }
                    if copiedChannels < outChannels {
                        for ch in copiedChannels..<outChannels {
                            dst[outBase + ch] = 0
                        }
                    }
                }
                let writtenSamples = frameCount * outChannels
                if writtenSamples < outSampleCount {
                    memset(dst.advanced(by: writtenSamples), 0, (outSampleCount - writtenSamples) * MemoryLayout<Float>.size)
                }
            }

            // Real-time stereo biquad EQ on primary stereo interleaved stream
            if outChannels == 2 && outIdx == 0 {
                eqProcessor.processInterleavedStereo(dst, frameCount: frameCount)
            }

            // Soft-knee limiter protects against harsh digital clipping during 100%-200% Boost Mode
            DropletSoftLimiter.processBuffer(dst, sampleCount: frameCount * outChannels)

            // Feed post-EQ, post-limiter audio into the mono FFT ring buffer
            if !capturedForFFT {
                capturedForFFT = true
                feedMonoRingBuffer(dst, frameCount: frameCount, channels: outChannels)
            }
        }

        currentGain = current
        peakLevel = peakLevel * 0.65 + min(bufferPeak, 1.0) * 0.35

        if peakLevel < 0.002 {
            decaySpectrumForSilence()
        } else if samplesSinceFFT >= 256 {
            samplesSinceFFT = 0
            computeFFTSpectrum()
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

        // Map FFT bins into 52 log-spaced visual bars with 2x active intensity sensitivity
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
            let amplitude = sqrt(max(blendedPower, 0)) * barWeights[bar]

            // Perceptual log compression + 2x active signal intensity boost (silence stays 0.0)
            let db = 20.0 * log10(max(amplitude, 1e-7))
            let minDB: Float = -56.0
            let maxDB: Float = -10.0
            let normalized = min(max((db - minDB) / (maxDB - minDB), 0.0), 1.0)
            // Smooth curve scaled by live global/per-band waveform sensitivity (silence stays 0.0)
            let sensitivity = sensitivityMultipliers[bar]
            var shaped = min(pow(normalized, 1.15) * 1.48 * sensitivity, 1.0)

            // Organic per-bar random height/size variation in Low & Low-Mid to break up FFT bin banding
            let zoneWeight = lowMidNoiseWeights[bar]
            let noiseAmt = lowMidNoiseAmount * zoneWeight
            if noiseAmt > 0.001 && shaped > 0.01 {
                let targetNoise = nextUnitRandomSigned()
                let smoothNoise = barNoiseState[bar] * 0.72 + targetNoise * 0.28
                barNoiseState[bar] = smoothNoise
                let sizeMultiplier = max(0.15, 1.0 + smoothNoise * noiseAmt * 0.75)
                shaped = min(shaped * sizeMultiplier, 1.0)
            } else {
                barNoiseState[bar] *= 0.80
            }

            let prev = bandLevels[bar]
            let smoothed: Float
            if shaped > prev {
                smoothed = prev * 0.40 + shaped * 0.60   // Snappy transient attack
            } else {
                smoothed = prev * 0.74 + shaped * 0.26   // Organic Apple-style release
            }
            bandLevels[bar] = smoothed < 0.008 ? 0.0 : smoothed
        }
    }

    @inline(__always)
    private func decaySpectrumForSilence() {
        peakLevel *= 0.78
        if peakLevel < 0.0005 { peakLevel = 0 }
        for i in 0..<Self.barCount {
            let next = bandLevels[i] * 0.72
            bandLevels[i] = next < 0.008 ? 0.0 : next
        }
    }
}

// MARK: - MainActor Tap Lifecycle Controller

@MainActor
final class DropletCoreAudioTap {
    let pid: pid_t
    let processObjectIDs: [AudioObjectID]
    private(set) var targetDeviceUID: String

    private let renderState = DropletTapRenderState(sampleRate: 48_000)
    private var tapDescriptionStorage: AnyObject?
    private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateDeviceID: AudioDeviceID = AudioDeviceID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let ioQueue = DispatchQueue(label: "AdvancedAudioControl.TapIO", qos: .userInitiated)

    var gain: Float {
        get { renderState.targetGain }
        set { renderState.targetGain = newValue.isFinite ? min(max(newValue, 0.0), 2.0) : 1.0 }
    }

    var isMuted: Bool {
        get { renderState.isMuted }
        set { renderState.isMuted = newValue }
    }

    var peakLevel: Float { renderState.peakLevel }

    var isActive: Bool {
        tapID != AudioObjectID(kAudioObjectUnknown)
            && aggregateDeviceID != AudioDeviceID(kAudioObjectUnknown)
            && ioProcID != nil
    }

    /// Returns a lock-free snapshot of the 52 live vDSP FFT spectrum bars for this tapped app.
    func liveSpectrumSnapshot() -> [Double] {
        renderState.copySpectrum()
    }

    init(pid: pid_t, processObjectIDs: [AudioObjectID], targetDeviceUID: String) {
        self.pid = pid
        self.processObjectIDs = processObjectIDs
        self.targetDeviceUID = targetDeviceUID
    }

    func updateEQ(_ eq: DropletThreeBandEQ, mode: DropletEQMode = .basic) {
        renderState.eqProcessor.updateEQ(eq, mode: mode)
    }

    func updateWaveformSensitivity(_ config: DropletWaveformSensitivityConfig) {
        renderState.updateSensitivityMultipliers(
            config.barMultipliers(count: DropletTapRenderState.barCount),
            lowMidNoise: Float(config.lowMidNoise)
        )
    }

    func activate() throws {
        guard #available(macOS 14.2, *) else { return }
        guard tapID == AudioObjectID(kAudioObjectUnknown) else { return }
        guard !processObjectIDs.isEmpty else { return }

        let tapDescription = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        tapDescription.uuid = UUID()
        tapDescription.muteBehavior = .mutedWhenTapped
        tapDescription.isPrivate = true

        var createdTapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(tapDescription, &createdTapID)
        guard tapStatus == noErr, createdTapID != AudioObjectID(kAudioObjectUnknown) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(tapStatus))
        }
        tapDescriptionStorage = tapDescription
        tapID = createdTapID

        let tapUID = (try? readTapUID(tapID: createdTapID)) ?? tapDescription.uuid.uuidString
        let isBT = isBluetoothDevice(uid: targetDeviceUID)
        let aggUID = "AdvancedAudioControl-\(pid)-\(UUID().uuidString)"
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AdvancedAudioControl-\(pid)",
            kAudioAggregateDeviceUIDKey: aggUID,
            kAudioAggregateDeviceMainSubDeviceKey: targetDeviceUID,
            kAudioAggregateDeviceClockDeviceKey: targetDeviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [
                    kAudioSubDeviceUIDKey: targetDeviceUID,
                    kAudioSubDeviceDriftCompensationKey: false
                ]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: !isBT
                ]
            ]
        ]

        var createdAggID: AudioDeviceID = AudioDeviceID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &createdAggID)
        guard aggStatus == noErr, createdAggID != AudioObjectID(kAudioObjectUnknown) else {
            AudioHardwareDestroyProcessTap(createdTapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
            tapDescriptionStorage = nil
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(aggStatus))
        }
        aggregateDeviceID = createdAggID

        // Wait briefly for CoreAudio HAL to mark the new private aggregate alive before binding IOProc
        _ = waitUntilDeviceAlive(deviceID: createdAggID, timeout: 0.75)

        let sampleRate = readNominalSampleRate(deviceID: createdAggID)
        renderState.updateSampleRate(sampleRate)
        renderState.rampCoefficient = Float(1.0 - exp(-1.0 / max(sampleRate * 0.015, 1.0)))

        let (status, procID) = DropletTapRenderState.createIOProc(
            on: createdAggID,
            queue: ioQueue,
            state: renderState
        )
        guard status == noErr, let procID else {
            invalidate()
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        ioProcID = procID

        // Disable unused hardware input streams on duplex outputs so only the trailing tap stream runs
        disableHardwareInputStreams(aggregateID: createdAggID, procID: procID)

        let startStatus = AudioDeviceStart(createdAggID, procID)
        if startStatus != noErr {
            invalidate()
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(startStatus))
        }
    }

    func switchDevice(to newDeviceUID: String) throws {
        guard newDeviceUID != targetDeviceUID || !isActive else { return }
        targetDeviceUID = newDeviceUID
        invalidate()
        try activate()
    }

    func invalidate() {
        let agg = aggregateDeviceID
        let proc = ioProcID
        let tap = tapID

        ioProcID = nil
        aggregateDeviceID = AudioDeviceID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        tapDescriptionStorage = nil

        if agg != AudioDeviceID(kAudioObjectUnknown) {
            if let proc {
                AudioDeviceStop(agg, proc)
                AudioDeviceDestroyIOProcID(agg, proc)
            }
            AudioHardwareDestroyAggregateDevice(agg)
        }
        if #available(macOS 14.2, *), tap != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tap)
        }
    }

    // MARK: - CoreAudio Property Helpers

    private func waitUntilDeviceAlive(deviceID: AudioDeviceID, timeout: TimeInterval) -> Bool {
        let deadline = CFAbsoluteTimeGetCurrent() + timeout
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        while CFAbsoluteTimeGetCurrent() < deadline {
            var alive: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &alive) == noErr && alive != 0 {
                return true
            }
            CFRunLoopRunInMode(.defaultMode, 0.008, false)
        }
        return false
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

    private func isBluetoothDevice(uid: String) -> Bool {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var cfUID = uid as CFString
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status: OSStatus = withUnsafeMutablePointer(to: &cfUID) { uidPtr in
            withUnsafeMutablePointer(to: &deviceID) { devPtr in
                var translation = AudioValueTranslation(
                    mInputData: UnsafeMutableRawPointer(uidPtr),
                    mInputDataSize: UInt32(MemoryLayout<CFString>.size),
                    mOutputData: UnsafeMutableRawPointer(devPtr),
                    mOutputDataSize: UInt32(MemoryLayout<AudioDeviceID>.size)
                )
                var size = UInt32(MemoryLayout<AudioValueTranslation>.size)
                return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &translation)
            }
        }
        guard status == noErr, deviceID != AudioDeviceID(kAudioObjectUnknown) else {
            return false
        }
        var transport: UInt32 = 0
        var tSize = UInt32(MemoryLayout<UInt32>.size)
        var tAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &tAddr, 0, nil, &tSize, &transport) == noErr else { return false }
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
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
}
