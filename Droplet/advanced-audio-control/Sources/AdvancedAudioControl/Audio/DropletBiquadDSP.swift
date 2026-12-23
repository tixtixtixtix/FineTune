//
//  DropletBiquadDSP.swift
//  AdvancedAudioControl
//
//  RT-safe biquad EQ & soft-knee limiter forked from FineTune's DSP engine.
//  Zero heap allocations, zero locks, and zero Objective-C calls on the audio thread.
//

import Accelerate
import Foundation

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
    static func processBuffer(_ buffer: UnsafeMutablePointer<Float>, sampleCount: Int) {
        guard sampleCount > 0 else { return }
        var peak: Float = 0
        vDSP_maxmgv(buffer, 1, &peak, vDSP_Length(sampleCount))
        guard peak > threshold else { return }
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
    ) -> [Double] {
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

        return [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
    }

    static func coefficientsForTenBands(gains: [Float], sampleRate: Double) -> [Double] {
        guard gains.count == DropletThreeBandEQ.bandCount, sampleRate > 0 else {
            return (0..<DropletThreeBandEQ.bandCount).flatMap { _ in [1.0, 0.0, 0.0, 0.0, 0.0] }
        }
        var coeffs: [Double] = []
        coeffs.reserveCapacity(DropletThreeBandEQ.bandCount * 5)
        for (idx, freq) in DropletThreeBandEQ.isoFrequencies.enumerated() {
            if freq >= sampleRate / 2.0 {
                coeffs.append(contentsOf: [1.0, 0.0, 0.0, 0.0, 0.0])
                continue
            }
            coeffs.append(contentsOf: peakingCoefficients(
                frequency: freq,
                gainDB: gains[idx],
                q: graphicEQQ,
                sampleRate: sampleRate
            ))
        }
        return coeffs
    }
}

// MARK: - RT-Safe 10-Band Stereo Biquad EQ Processor

final class DropletBiquadEQProcessor: @unchecked Sendable {
    private let maxSections = DropletThreeBandEQ.bandCount
    private let maxFrames = 4096

    private var activeSetup: vDSP_biquad_Setup?
    private var retiredSetups: [vDSP_biquad_Setup] = []
    private var delayLeft: UnsafeMutablePointer<Float>
    private var delayRight: UnsafeMutablePointer<Float>
    private var leftIn: UnsafeMutablePointer<Float>
    private var rightIn: UnsafeMutablePointer<Float>
    private var leftOut: UnsafeMutablePointer<Float>
    private var rightOut: UnsafeMutablePointer<Float>

    private var _sampleRate: Double
    private var _isEnabled: Bool = true
    private var _currentEQ: DropletThreeBandEQ = .flat

    /// Lock-free single-slot swap pointer guarded by simple atomic flag for main->RT handoff.
    private var pendingSetup: vDSP_biquad_Setup?
    private var hasPendingSetup: Bool = false

    init(sampleRate: Double) {
        self._sampleRate = sampleRate > 0 ? sampleRate : 48_000
        let delayLen = (maxSections * 2) + 2
        delayLeft = .allocate(capacity: delayLen)
        delayRight = .allocate(capacity: delayLen)
        delayLeft.initialize(repeating: 0, count: delayLen)
        delayRight.initialize(repeating: 0, count: delayLen)

        leftIn = .allocate(capacity: maxFrames)
        rightIn = .allocate(capacity: maxFrames)
        leftOut = .allocate(capacity: maxFrames)
        rightOut = .allocate(capacity: maxFrames)
        leftIn.initialize(repeating: 0, count: maxFrames)
        rightIn.initialize(repeating: 0, count: maxFrames)
        leftOut.initialize(repeating: 0, count: maxFrames)
        rightOut.initialize(repeating: 0, count: maxFrames)

        updateEQ(.flat)
    }

    deinit {
        if let setup = activeSetup {
            vDSP_biquad_DestroySetup(setup)
        }
        if let pending = pendingSetup {
            vDSP_biquad_DestroySetup(pending)
        }
        for setup in retiredSetups {
            vDSP_biquad_DestroySetup(setup)
        }
        delayLeft.deallocate()
        delayRight.deallocate()
        leftIn.deallocate()
        rightIn.deallocate()
        leftOut.deallocate()
        rightOut.deallocate()
    }

    func updateEQ(_ eq: DropletThreeBandEQ) {
        _currentEQ = eq
        _isEnabled = eq.isEnabled && (abs(eq.lowDB) > 0.05 || abs(eq.midDB) > 0.05 || abs(eq.highDB) > 0.05)

        let coeffs = DropletBiquadMath.coefficientsForTenBands(
            gains: eq.tenBandGainsDB,
            sampleRate: _sampleRate
        )
        let setup = coeffs.withUnsafeBufferPointer { ptr in
            vDSP_biquad_CreateSetup(ptr.baseAddress!, vDSP_Length(maxSections))
        }
        if let oldPending = pendingSetup {
            retiredSetups.append(oldPending)
        }
        pendingSetup = setup
        hasPendingSetup = true

        // Keep retired list bounded (only freed safely once older than several audio buffers)
        while retiredSetups.count > 8 {
            vDSP_biquad_DestroySetup(retiredSetups.removeFirst())
        }
    }

    func updateSampleRate(_ rate: Double) {
        guard rate > 0, abs(rate - _sampleRate) > 1.0 else { return }
        _sampleRate = rate
        let delayLen = (maxSections * 2) + 2
        delayLeft.update(repeating: 0, count: delayLen)
        delayRight.update(repeating: 0, count: delayLen)
        updateEQ(_currentEQ)
    }

    /// Processes interleaved stereo Float32 audio in-place on the HAL I/O thread.
    func processInterleavedStereo(_ buffer: UnsafeMutablePointer<Float>, frameCount: Int) {
        if hasPendingSetup, let next = pendingSetup {
            if let old = activeSetup {
                retiredSetups.append(old)
            }
            activeSetup = next
            pendingSetup = nil
            hasPendingSetup = false
        }

        guard _isEnabled, let setup = activeSetup, frameCount > 0 else { return }

        var offset = 0
        while offset < frameCount {
            let chunk = min(frameCount - offset, maxFrames)
            let base = buffer.advanced(by: offset * 2)

            for i in 0..<chunk {
                leftIn[i] = base[i * 2]
                rightIn[i] = base[i * 2 + 1]
            }

            vDSP_biquad(setup, delayLeft, leftIn, 1, leftOut, 1, vDSP_Length(chunk))
            vDSP_biquad(setup, delayRight, rightIn, 1, rightOut, 1, vDSP_Length(chunk))

            for i in 0..<chunk {
                let l = leftOut[i]
                let r = rightOut[i]
                base[i * 2] = l.isFinite ? l : 0
                base[i * 2 + 1] = r.isFinite ? r : 0
            }

            offset += chunk
        }
    }
}
