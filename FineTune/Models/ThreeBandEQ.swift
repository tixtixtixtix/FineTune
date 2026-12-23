// FineTune/Models/ThreeBandEQ.swift
import Foundation

/// Three-band interactive EQ state (LOW / MID / HIGH) mapped seamlessly onto FineTune's
/// real-time 10-band biquad EQ engine (`EQSettings` / `EQProcessor`).
nonisolated struct ThreeBandEQSettings: Codable, Equatable, Sendable {
    static let minGainDB: Float = -12.0
    static let maxGainDB: Float = 12.0

    var lowDB: Float
    var midDB: Float
    var highDB: Float
    var isEnabled: Bool

    static let flat = ThreeBandEQSettings(lowDB: 0, midDB: 0, highDB: 0, isEnabled: true)

    init(lowDB: Float = 0, midDB: Float = 0, highDB: Float = 0, isEnabled: Bool = true) {
        self.lowDB = Self.clamp(lowDB)
        self.midDB = Self.clamp(midDB)
        self.highDB = Self.clamp(highDB)
        self.isEnabled = isEnabled
    }

    static func clamp(_ value: Float) -> Float {
        guard value.isFinite else { return 0 }
        return min(max(value, minGainDB), maxGainDB)
    }

    /// Smoothly projects 3-band gains into FineTune's 10 ISO frequency bands
    /// (`31.25, 62.5, 125, 250, 500, 1k, 2k, 4k, 8k, 16k Hz`).
    func toTenBandEQ() -> EQSettings {
        let lowWeights:  [Float] = [1.00, 1.00, 0.90, 0.55, 0.15, 0.00, 0.00, 0.00, 0.00, 0.00]
        let midWeights:  [Float] = [0.00, 0.00, 0.10, 0.45, 0.85, 1.00, 0.85, 0.35, 0.05, 0.00]
        let highWeights: [Float] = [0.00, 0.00, 0.00, 0.00, 0.00, 0.00, 0.15, 0.65, 0.95, 1.00]

        let bands: [Float] = (0..<EQSettings.bandCount).map { i in
            let combined = lowDB * lowWeights[i] + midDB * midWeights[i] + highDB * highWeights[i]
            return Self.clamp(combined)
        }
        return EQSettings(bandGains: bands, isEnabled: isEnabled)
    }

    /// Extracts representative LOW / MID / HIGH band gains from a 10-band `EQSettings`.
    static func fromTenBandEQ(_ eq: EQSettings) -> ThreeBandEQSettings {
        let gains = eq.clampedGains
        guard gains.count == EQSettings.bandCount else { return .flat }
        let low = (gains[0] + gains[1] + gains[2]) / 3.0
        let mid = (gains[4] + gains[5] + gains[6]) / 3.0
        let high = (gains[7] + gains[8] + gains[9]) / 3.0
        return ThreeBandEQSettings(lowDB: low, midDB: mid, highDB: high, isEnabled: eq.isEnabled)
    }

    /// Evaluates a smooth frequency response curve in dB across normalized x ∈ [0.0, 1.0],
    /// anchored at control points LOW (`x = 0.18`), MID (`x = 0.50`), HIGH (`x = 0.82`).
    func curveGainDB(at normalizedX: Double) -> Double {
        let x = min(max(normalizedX, 0), 1)
        let sigma = 0.18
        func gaussian(_ center: Double) -> Double {
            let d = (x - center) / sigma
            return exp(-0.5 * d * d)
        }
        let wLow = gaussian(0.18) + (x < 0.18 ? (1.0 - gaussian(0.18)) * 0.85 : 0)
        let wMid = gaussian(0.50)
        let wHigh = gaussian(0.82) + (x > 0.82 ? (1.0 - gaussian(0.82)) * 0.85 : 0)
        let sum = max(wLow + wMid + wHigh, 0.0001)
        let db = (Double(lowDB) * wLow + Double(midDB) * wMid + Double(highDB) * wHigh) / sum
        return min(max(db, Double(Self.minGainDB)), Double(Self.maxGainDB))
    }
}
