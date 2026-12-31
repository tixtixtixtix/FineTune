//
//  DropletBiquadDSP.swift
//  AdvancedAudioControl
//
//  RT-safe biquad EQ & soft-knee limiter forked from FineTune's DSP engine.
//  Zero heap allocations, zero blocking locks, and zero Objective-C calls on the audio thread.
//

import Accelerate
import Foundation
import os

// MARK: - RT-Safe Soft-Knee Limiter

enum DropletSoftLimiter {
    static let threshold: Float = 0.95
    static let ceiling: Float = 1.0

    @inline(__always)
    static var headroom: Float { ceiling - threshold }

    @inline(__always)
    static func apply(_ sample: Float) -> Float {
        let absSample = abs(sample)
        if absSample <= threshold { return sample }
        let overshoot = absSample - threshold
        let compressed = threshold + headroom * (overshoot / (overshoot + headroom))
        return sample >= 0 ? compressed : -compressed
    }

    @inline(__always)
    static func processBuffer(
        _ buffer: UnsafeMutablePointer<Float>,
        sampleCount: Int,
        knownPeak: Float? = nil,
        onlyAboveCeiling: Bool = false
    ) {
        guard sampleCount > 0 else { return }
        let gateThreshold = onlyAboveCeiling ? ceiling : threshold
        if let knownPeak {
            guard knownPeak > gateThreshold else { return }
        } else {
            var peak: Float = 0
            vDSP_maxmgv(buffer, 1, &peak, vDSP_Length(sampleCount))
            guard peak > gateThreshold else { return }
        }
        for i in 0..<sampleCount {
            buffer[i] = apply(buffer[i])
        }
    }
}

// MARK: - RBJ Audio EQ Cookbook Coefficients

enum DropletBiquadMath {
    static let graphicEQQ: Double = 1.4

    static func peakingCoefficients(
        frequency: Double,
        gainDB: Float,
        q: Double,
        sampleRate: Double
    ) -> (Double, Double, Double, Double, Double) {
        let A = pow(10.0, Double(gainDB) / 40.0)
        let omega = 2.0 * .pi * frequency / sampleRate
        let sinW = sin(omega)
        let cosW = cos(omega)
        let alpha = sinW / (2.0 * q)

        let b0 = 1.0 + alpha * A
        let b1 = -2.0 * cosW
        let b2 = 1.0 - alpha * A
        let a0 = 1.0 + alpha / A
        let a1 = -2.0 * cosW
        let a2 = 1.0 - alpha / A

        let invA0 = 1.0 / a0
        return (b0 * invA0, b1 * invA0, b2 * invA0, a1 * invA0, a2 * invA0)
    }

    /// Builds compact biquad coefficients for only the non-flat (`|gain| >= 0.05 dB`) ISO bands
    /// below Nyquist, avoiding identity `[1, 0, 0, 0, 0]` passes on the audio thread.
    static func activeCoefficientsForTenBands(
        gains: [Float],
        sampleRate: Double
    ) -> (coefficients: [Double], sectionCount: Int, sectionMask: UInt16) {
        guard gains.count == DropletThreeBandEQ.bandCount, sampleRate > 0 else {
            return ([], 0, 0)
        }
        let nyquist = sampleRate * 0.5
        var coeffs: [Double] = []
        coeffs.reserveCapacity(DropletThreeBandEQ.bandCount * 5)
        var sectionCount = 0
        var sectionMask: UInt16 = 0

        for idx in 0..<DropletThreeBandEQ.bandCount {
            let gain = gains[idx]
            guard abs(gain) >= 0.05 else { continue }
            let freq = DropletThreeBandEQ.isoFrequencies[idx]
            guard freq < nyquist else { continue }

            let (b0, b1, b2, a1, a2) = peakingCoefficients(
                frequency: freq,
                gainDB: gain,
                q: graphicEQQ,
                sampleRate: sampleRate
            )
            coeffs.append(b0)
            coeffs.append(b1)
            coeffs.append(b2)
            coeffs.append(a1)
            coeffs.append(a2)
            sectionCount += 1
            sectionMask |= (1 << idx)
        }
        return (coeffs, sectionCount, sectionMask)
    }
}

// MARK: - RT-Safe 10-Band Stereo Biquad EQ Processor

final class DropletBiquadEQProcessor: @unchecked Sendable {
    private let maxSections = DropletThreeBandEQ.bandCount
    private let maxFrames = 4096

    private struct PendingState {
        var setup: vDSP_biquad_Setup? = nil
        var isEnabled: Bool = false
        var preampGain: Float = 1.0
        var sectionMask: UInt16 = 0
        var resetDelays: Bool = false
        var generation: UInt64 = 0
    }

    // Wait-free RT handoff: control threads build/destroy vDSP setups OUTSIDE this lock and hold
    // it only for a ~10 ns struct swap; the RT thread uses os_unfair_lock_trylock (never blocks).
    private var handoffLock = os_unfair_lock_s()
    private var pending = PendingState()
    private var appliedGeneration: UInt64 = 0
    private var retiredSetups: [(generation: UInt64, setup: vDSP_biquad_Setup)] = []

    // RT-thread-only state (never touched outside processInterleavedStereo after init)
    private var activeSetup: vDSP_biquad_Setup?
    private var activeEnabled: Bool = false
    private var activePreampGain: Float = 1.0
    private var activeSectionMask: UInt16 = 0
    private var rtAppliedGeneration: UInt64 = 0
    private var delayLeft: UnsafeMutablePointer<Float>
    private var delayRight: UnsafeMutablePointer<Float>
    private var leftOut: UnsafeMutablePointer<Float>
    private var rightOut: UnsafeMutablePointer<Float>
    private let delayLen: Int

    // Control-thread state (serialized under controlLock so MainActor + lifecycleQueue stay safe)
    private var controlLock = os_unfair_lock_s()
    private var _sampleRate: Double
    private var _isEnabled: Bool = false
    private var _currentEQ: DropletThreeBandEQ = .flat
    private var _currentMode: DropletEQMode = .basic
    private var _currentGains: [Float] = Array(repeating: 0, count: DropletThreeBandEQ.bandCount)
    private var hasInitializedSetup: Bool = false

    init(sampleRate: Double) {
        self._sampleRate = sampleRate > 0 ? sampleRate : 48_000
        self.delayLen = (maxSections * 2) + 2

        delayLeft = .allocate(capacity: delayLen)
        delayRight = .allocate(capacity: delayLen)
        delayLeft.initialize(repeating: 0, count: delayLen)
        delayRight.initialize(repeating: 0, count: delayLen)

        // Stride-2 input reads straight from the interleaved buffer (no leftIn/rightIn buffers needed)
        leftOut = .allocate(capacity: maxFrames)
        rightOut = .allocate(capacity: maxFrames)
        leftOut.initialize(repeating: 0, count: maxFrames)
        rightOut.initialize(repeating: 0, count: maxFrames)
    }

    deinit {
        if let setup = pending.setup {
            vDSP_biquad_DestroySetup(setup)
            pending.setup = nil
        }
        for entry in retiredSetups {
            vDSP_biquad_DestroySetup(entry.setup)
        }
        retiredSetups.removeAll()
        delayLeft.deallocate()
        delayRight.deallocate()
        leftOut.deallocate()
        rightOut.deallocate()
    }

    func updateEQ(_ eq: DropletThreeBandEQ, mode: DropletEQMode = .basic, force: Bool = false) {
        let gains = eq.effectiveTenBandGainsDB(for: mode)
        let hasNonZeroGain = gains.contains { abs($0) >= 0.05 }
        let hasNonZeroPreamp = abs(eq.preampDB) >= 0.05
        let nextEnabled = eq.isEnabled && (hasNonZeroGain || hasNonZeroPreamp)

        os_unfair_lock_lock(&controlLock)
        let sampleRate = _sampleRate
        if hasInitializedSetup && !force,
           nextEnabled == _isEnabled,
           mode == _currentMode,
           abs(eq.preampDB - _currentEQ.preampDB) < 0.05,
           gains.count == _currentGains.count,
           zip(gains, _currentGains).allSatisfy({ abs($0 - $1) < 0.05 }) {
            os_unfair_lock_unlock(&controlLock)
            return
        }
        hasInitializedSetup = true
        _currentEQ = eq
        _currentMode = mode
        _currentGains = gains
        _isEnabled = nextEnabled
        os_unfair_lock_unlock(&controlLock)

        // Build new setup completely outside handoffLock (zero contention with RT thread)
        var newSetup: vDSP_biquad_Setup? = nil
        var newMask: UInt16 = 0
        var effectiveEnabled = false
        let preampLinear: Float = nextEnabled ? Float(pow(10.0, eq.preampDB / 20.0)) : 1.0

        if nextEnabled {
            let built = DropletBiquadMath.activeCoefficientsForTenBands(
                gains: gains,
                sampleRate: sampleRate
            )
            if built.sectionCount > 0 {
                newSetup = built.coefficients.withUnsafeBufferPointer { ptr in
                    vDSP_biquad_CreateSetup(ptr.baseAddress!, vDSP_Length(built.sectionCount))
                }
                if newSetup != nil {
                    newMask = built.sectionMask
                    effectiveEnabled = true
                }
            } else if hasNonZeroPreamp {
                effectiveEnabled = true
            }
        }

        publishState(
            newSetup: newSetup,
            isEnabled: effectiveEnabled,
            preampGain: preampLinear,
            sectionMask: newMask,
            resetDelays: force
        )
    }

    func updateSampleRate(_ rate: Double) {
        guard rate > 0 else { return }
        os_unfair_lock_lock(&controlLock)
        guard abs(rate - _sampleRate) > 1.0 else {
            os_unfair_lock_unlock(&controlLock)
            return
        }
        _sampleRate = rate
        let eq = _currentEQ
        let mode = _currentMode
        os_unfair_lock_unlock(&controlLock)

        updateEQ(eq, mode: mode, force: true)
    }

    private func publishState(
        newSetup: vDSP_biquad_Setup?,
        isEnabled: Bool,
        preampGain: Float,
        sectionMask: UInt16,
        resetDelays: Bool
    ) {
        var toDestroy: [vDSP_biquad_Setup] = []

        os_unfair_lock_lock(&handoffLock)
        let prevGen = pending.generation
        if let previousSetup = pending.setup {
            retiredSetups.append((generation: prevGen, setup: previousSetup))
        }
        let nextGen = prevGen &+ 1
        pending = PendingState(
            setup: newSetup,
            isEnabled: isEnabled,
            preampGain: preampGain,
            sectionMask: sectionMask,
            resetDelays: pending.resetDelays || resetDelays,
            generation: nextGen
        )

        // Safely reclaim any retired setup the RT thread has provably moved past
        let confirmedRTGen = appliedGeneration
        if !retiredSetups.isEmpty {
            var remaining: [(generation: UInt64, setup: vDSP_biquad_Setup)] = []
            remaining.reserveCapacity(retiredSetups.count)
            for entry in retiredSetups {
                // Once RT applied a strictly newer generation (or never started and no RT has observed entry),
                // wait until confirmedRTGen > entry.generation before destroying.
                if confirmedRTGen > entry.generation {
                    toDestroy.append(entry.setup)
                } else {
                    remaining.append(entry)
                }
            }
            retiredSetups = remaining
        }
        os_unfair_lock_unlock(&handoffLock)

        // Destroy retired setups outside the lock
        for stale in toDestroy {
            vDSP_biquad_DestroySetup(stale)
        }
    }

    /// Processes interleaved stereo Float32 audio in-place on the HAL I/O thread.
    /// Strictly zero heap allocations, wait-free (`trylock`), and zero Objective-C calls.
    /// Returns `true` if EQ filtering was applied to `buffer`.
    @discardableResult
    func processInterleavedStereo(_ buffer: UnsafeMutablePointer<Float>, frameCount: Int) -> Bool {
        if os_unfair_lock_trylock(&handoffLock) {
            if pending.generation != rtAppliedGeneration {
                let topologyChanged = pending.sectionMask != activeSectionMask
                    || (!activeEnabled && pending.isEnabled)
                    || pending.resetDelays
                activeSetup = pending.setup
                activeEnabled = pending.isEnabled
                activePreampGain = pending.preampGain
                activeSectionMask = pending.sectionMask
                rtAppliedGeneration = pending.generation
                appliedGeneration = pending.generation
                pending.resetDelays = false
                os_unfair_lock_unlock(&handoffLock)

                if topologyChanged {
                    delayLeft.update(repeating: 0, count: delayLen)
                    delayRight.update(repeating: 0, count: delayLen)
                }
            } else {
                os_unfair_lock_unlock(&handoffLock)
            }
        }

        guard activeEnabled, frameCount > 0 else { return false }

        if abs(activePreampGain - 1.0) > 0.0001 {
            var gain = activePreampGain
            vDSP_vsmul(buffer, 1, &gain, buffer, 1, vDSP_Length(frameCount * 2))
        }

        guard let setup = activeSetup else { return abs(activePreampGain - 1.0) > 0.0001 }

        var offset = 0
        while offset < frameCount {
            let chunk = min(frameCount - offset, maxFrames)
            let base = buffer.advanced(by: offset * 2)

            // Read directly from interleaved stereo with stride 2 (eliminates scalar deinterleave)
            vDSP_biquad(setup, delayLeft, base, 2, leftOut, 1, vDSP_Length(chunk))
            vDSP_biquad(setup, delayRight, base.advanced(by: 1), 2, rightOut, 1, vDSP_Length(chunk))

            var sawNonFinite = false
            for i in 0..<chunk {
                let l = leftOut[i]
                let r = rightOut[i]
                if l.isFinite && r.isFinite {
                    base[i * 2] = l
                    base[i * 2 + 1] = r
                } else {
                    sawNonFinite = true
                    base[i * 2] = 0
                    base[i * 2 + 1] = 0
                }
            }

            // Clear biquad delay registers if a NaN/Inf ever occurs so it cannot poison subsequent buffers
            if sawNonFinite {
                delayLeft.update(repeating: 0, count: delayLen)
                delayRight.update(repeating: 0, count: delayLen)
            }

            offset += chunk
        }
        return true
    }
}

extension DropletAutoEQMath {
    /// Evaluates the combined magnitude response (in dB) of cascaded 5-coeff biquad sections at `freq`.
    public static func combinedMagnitudeDB(at freq: Double, coefficients: [Double], sampleRate: Double) -> Double {
        guard freq > 0, sampleRate > 0, coefficients.count >= 5 else { return 0 }
        let w = 2.0 * .pi * freq / sampleRate
        let cosW = cos(w)
        let cos2W = cos(2.0 * w)
        let sinW = sin(w)
        let sin2W = sin(2.0 * w)

        var totalDB = 0.0
        var i = 0
        while i + 4 < coefficients.count {
            let b0 = coefficients[i]
            let b1 = coefficients[i + 1]
            let b2 = coefficients[i + 2]
            let a1 = coefficients[i + 3]
            let a2 = coefficients[i + 4]

            let numRe = b0 + b1 * cosW + b2 * cos2W
            let numIm = -(b1 * sinW + b2 * sin2W)
            let denRe = 1.0 + a1 * cosW + a2 * cos2W
            let denIm = -(a1 * sinW + a2 * sin2W)

            let numMag2 = numRe * numRe + numIm * numIm
            let denMag2 = max(denRe * denRe + denIm * denIm, 1e-12)
            totalDB += 10.0 * log10(max(numMag2 / denMag2, 1e-12))
            i += 5
        }
        return totalDB
    }
}
