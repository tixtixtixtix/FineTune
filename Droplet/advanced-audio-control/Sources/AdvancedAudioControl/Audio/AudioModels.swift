//
//  AudioModels.swift
//  AdvancedAudioControl
//

import AppKit
import AudioToolbox
import Foundation

// MARK: - Device Model

public struct DropletAudioDevice: Identifiable, Hashable, Sendable {
    public var id: String { uid }
    public let deviceID: AudioDeviceID
    public let uid: String
    public let name: String
    public let isInput: Bool
    public let isBuiltIn: Bool
    public let isHeadphones: Bool
    public let isBluetooth: Bool
    public var volume: Double       // 0.0...2.0 (hardware 0...1 + optional software boost >1)
    public var isMuted: Bool

    public var symbolName: String {
        if isInput {
            return "mic.fill"
        }
        if isBuiltIn && !isHeadphones {
            return "laptopcomputer"
        }
        if isHeadphones || isBluetooth {
            return "headphones"
        }
        return "speaker.wave.2.fill"
    }
}

// MARK: - App Output Destination Indicator

public enum DropletAppOutputIndicator: Equatable, Sendable {
    case builtInSpeaker
    case externalDevice
    case globalMaster

    public var symbolName: String {
        switch self {
        case .builtInSpeaker: return "laptopcomputer"
        case .externalDevice: return "headphones"
        case .globalMaster: return "globe"
        }
    }

    public var accessibilityLabel: String {
        switch self {
        case .builtInSpeaker: return "Built-in speakers"
        case .externalDevice: return "External audio device"
        case .globalMaster: return "Follows Global Master"
        }
    }
}

public enum DropletAppInputIndicator: Equatable, Sendable {
    case builtInMic
    case externalMic
    case defaultMic

    public var symbolName: String {
        switch self {
        case .builtInMic: return "laptopcomputer"
        case .externalMic: return "mic.fill"
        case .defaultMic: return "globe"
        }
    }

    public var accessibilityLabel: String {
        switch self {
        case .builtInMic: return "Built-in microphone"
        case .externalMic: return "External microphone"
        case .defaultMic: return "Follows Default Mic"
        }
    }
}

public struct DropletInputApp: Identifiable {
    public var id: String { persistenceID }
    public let pid: pid_t?
    public let processObjectIDs: [AudioObjectID]
    public let persistenceID: String
    public let name: String
    public let bundleID: String?
    public let icon: NSImage
    public var assignedInputUID: String?      // nil = follows Default / Preferred Mic
    public let activeInputDeviceUID: String?  // live input device reported by CoreAudio
    public let isCapturingInput: Bool
    public let isFrontmost: Bool

    public init(
        pid: pid_t?,
        processObjectIDs: [AudioObjectID],
        persistenceID: String,
        name: String,
        bundleID: String?,
        icon: NSImage,
        assignedInputUID: String? = nil,
        activeInputDeviceUID: String? = nil,
        isCapturingInput: Bool = false,
        isFrontmost: Bool = false
    ) {
        self.pid = pid
        self.processObjectIDs = processObjectIDs
        self.persistenceID = persistenceID
        self.name = name
        self.bundleID = bundleID
        self.icon = icon
        self.assignedInputUID = assignedInputUID
        self.activeInputDeviceUID = activeInputDeviceUID
        self.isCapturingInput = isCapturingInput
        self.isFrontmost = isFrontmost
    }
}

public struct DropletAssignableApp: Identifiable {
    public var id: String { persistenceID }
    public let pid: pid_t
    public let persistenceID: String
    public let name: String
    public let bundleID: String?
    public let icon: NSImage
}

// MARK: - Active Audio App Model

public struct DropletAudioApp: Identifiable {
    public let id: pid_t
    public let processObjectIDs: [AudioObjectID]
    public let persistenceID: String
    public let name: String
    public let bundleID: String?
    public let icon: NSImage
    public var gain: Double              // 0.0...2.0 (1.0 = 100%, 2.0 = 200%)
    public var isMuted: Bool
    public var routedDeviceUID: String?  // nil = follows Global Master
    public var eq: DropletThreeBandEQ

    public init(
        id: pid_t,
        processObjectIDs: [AudioObjectID],
        persistenceID: String,
        name: String,
        bundleID: String?,
        icon: NSImage,
        gain: Double = 1.0,
        isMuted: Bool = false,
        routedDeviceUID: String? = nil,
        eq: DropletThreeBandEQ = .flat
    ) {
        self.id = id
        self.processObjectIDs = processObjectIDs
        self.persistenceID = persistenceID
        self.name = name
        self.bundleID = bundleID
        self.icon = icon
        self.gain = gain
        self.isMuted = isMuted
        self.routedDeviceUID = routedDeviceUID
        self.eq = eq
    }
}

// MARK: - Boost Mode Proportional Scaling

public enum DropletBoostScaler: Sendable {
    public static let standardMax: Double = 1.0
    public static let boostMax: Double = 2.0
    public static let midpointPosition: Double = 0.5

    /// Maps an underlying gain (`0.0...2.0`) onto the slider track (`0.0...1.0`) without mutating gain.
    public static func sliderPosition(forGain gain: Double, boostMode: Bool) -> Double {
        guard gain.isFinite, gain > 0 else { return 0 }
        let maxRange = boostMode ? boostMax : standardMax
        return min(max(gain / maxRange, 0), 1)
    }

    /// Maps a visual slider track fraction (`0.0...1.0`) back to audio gain (`0.0...2.0`).
    public static func gain(forSliderPosition position: Double, boostMode: Bool) -> Double {
        guard position.isFinite, position > 0 else { return 0 }
        let clamped = min(max(position, 0), 1)
        return clamped * (boostMode ? boostMax : standardMax)
    }

    public static func isBoosted(_ gain: Double) -> Bool {
        gain.isFinite && gain > standardMax + 0.0005
    }

    public static func percentageText(forGain gain: Double) -> String {
        let clamped = gain.isFinite ? min(max(gain, 0), boostMax) : 0
        return "\(Int((clamped * 100).rounded()))%"
    }
}

// MARK: - Equalizer Mode & Appearance Settings

public enum DropletEQMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case basic = "basic"
    case advanced = "advanced"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .basic: return "Basic"
        case .advanced: return "Advanced"
        }
    }
}

public enum DropletEQAppearance: String, CaseIterable, Identifiable, Codable, Sendable {
    case liveWaveform = "liveWaveform"
    case slider = "slider"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .liveWaveform: return "Live waveform"
        case .slider: return "Slider"
        }
    }
}

// MARK: - Equalizer Model (Basic 3-Band LOW / MID / HIGH + Advanced 10-Band ISO)

public struct DropletThreeBandEQ: Codable, Equatable, Sendable {
    public static let minDB: Double = -12.0
    public static let maxDB: Double = 12.0
    public static let bandCount: Int = 10
    public static let isoFrequencies: [Double] = [
        31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000
    ]
    public static let isoFrequencyLabels: [String] = [
        "32", "64", "125", "250", "500", "1K", "2K", "4K", "8K", "16K"
    ]

    public var lowDB: Double
    public var midDB: Double
    public var highDB: Double
    public var bandsDB: [Double]
    public var preampDB: Double
    public var isEnabled: Bool

    public static let flat = DropletThreeBandEQ(lowDB: 0, midDB: 0, highDB: 0, isEnabled: true)
    public static let spectrumBarCount: Int = 52

    public var isFlat: Bool {
        abs(lowDB) < 0.05
            && abs(midDB) < 0.05
            && abs(highDB) < 0.05
            && abs(preampDB) < 0.05
            && bandsDB.allSatisfy { abs($0) < 0.05 }
    }

    public func isFlat(for mode: DropletEQMode) -> Bool {
        switch mode {
        case .basic:
            return abs(lowDB) < 0.05 && abs(midDB) < 0.05 && abs(highDB) < 0.05 && abs(preampDB) < 0.05
        case .advanced:
            return abs(preampDB) < 0.05 && bandsDB.allSatisfy { abs($0) < 0.05 }
        }
    }

    public static let idleSpectrum: [Double] = Array(repeating: 0.0, count: spectrumBarCount)

    public static let defaultSpectrumFloat: [Float] = defaultSpectrum.map { Float($0) }

    public static let defaultSpectrum: [Double] = [
        0.94, 0.88, 0.78, 0.68, 0.56, 0.42, 0.30, 0.24, 0.34, 0.26,
        0.20, 0.28, 0.40, 0.32, 0.26, 0.44, 0.54, 0.46, 0.36, 0.42,
        0.58, 0.68, 0.50, 0.44, 0.76, 0.86, 0.70, 0.52, 0.60, 0.48,
        0.38, 0.54, 0.42, 0.34, 0.46, 0.52, 0.40, 0.32, 0.28, 0.36,
        0.30, 0.24, 0.28, 0.22, 0.26, 0.20, 0.24, 0.18, 0.22, 0.16,
        0.18, 0.14
    ]

    public init(
        lowDB: Double = 0,
        midDB: Double = 0,
        highDB: Double = 0,
        bandsDB: [Double]? = nil,
        preampDB: Double = 0,
        isEnabled: Bool = true
    ) {
        let clampedLow = Self.clamp(lowDB)
        let clampedMid = Self.clamp(midDB)
        let clampedHigh = Self.clamp(highDB)
        self.lowDB = clampedLow
        self.midDB = clampedMid
        self.highDB = clampedHigh
        if let bandsDB {
            self.bandsDB = Self.normalizedTenBands(bandsDB)
        } else {
            self.bandsDB = Self.projectedTenBands(low: clampedLow, mid: clampedMid, high: clampedHigh)
        }
        self.preampDB = Self.clamp(preampDB)
        self.isEnabled = isEnabled
    }

    public init(bandsDB: [Double], preampDB: Double = 0, isEnabled: Bool = true) {
        let normalized = Self.normalizedTenBands(bandsDB)
        self.init(alreadyNormalizedBands: normalized, preampDB: preampDB, isEnabled: isEnabled)
    }

    private init(alreadyNormalizedBands normalized: [Double], preampDB: Double = 0, isEnabled: Bool) {
        let low = Self.clamp((normalized[0] + normalized[1] + normalized[2]) / 3.0)
        let mid = Self.clamp((normalized[3] + normalized[4] + normalized[5] + normalized[6]) / 4.0)
        let high = Self.clamp((normalized[7] + normalized[8] + normalized[9]) / 3.0)
        self.lowDB = low
        self.midDB = mid
        self.highDB = high
        self.bandsDB = normalized
        self.preampDB = Self.clamp(preampDB)
        self.isEnabled = isEnabled
    }

    private init(
        clampedLow: Double,
        clampedMid: Double,
        clampedHigh: Double,
        alreadyNormalizedBands: [Double],
        preampDB: Double = 0,
        isEnabled: Bool
    ) {
        self.lowDB = clampedLow
        self.midDB = clampedMid
        self.highDB = clampedHigh
        self.bandsDB = alreadyNormalizedBands
        self.preampDB = Self.clamp(preampDB)
        self.isEnabled = isEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case lowDB
        case midDB
        case highDB
        case bandsDB
        case preampDB
        case isEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let low = try c.decodeIfPresent(Double.self, forKey: .lowDB) ?? 0
        let mid = try c.decodeIfPresent(Double.self, forKey: .midDB) ?? 0
        let high = try c.decodeIfPresent(Double.self, forKey: .highDB) ?? 0
        let preamp = try c.decodeIfPresent(Double.self, forKey: .preampDB) ?? 0
        let enabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        let decodedBands = try c.decodeIfPresent([Double].self, forKey: .bandsDB)
        self.init(
            lowDB: low,
            midDB: mid,
            highDB: high,
            bandsDB: decodedBands,
            preampDB: preamp,
            isEnabled: enabled
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(lowDB, forKey: .lowDB)
        try c.encode(midDB, forKey: .midDB)
        try c.encode(highDB, forKey: .highDB)
        try c.encode(bandsDB, forKey: .bandsDB)
        try c.encode(preampDB, forKey: .preampDB)
        try c.encode(isEnabled, forKey: .isEnabled)
    }

    public static func clamp(_ db: Double) -> Double {
        guard db.isFinite else { return 0 }
        return min(max(db, minDB), maxDB)
    }

    public static func normalizedTenBands(_ raw: [Double]) -> [Double] {
        var out = Array(repeating: 0.0, count: bandCount)
        let limit = min(raw.count, bandCount)
        for i in 0..<limit {
            out[i] = clamp(raw[i])
        }
        return out
    }

    /// Projects LOW / MID / HIGH gains smoothly onto 10 ISO peaking biquad bands.
    public static func projectedTenBands(low: Double, mid: Double, high: Double) -> [Double] {
        let lowWeights:  [Double] = [1.00, 1.00, 0.90, 0.55, 0.15, 0.00, 0.00, 0.00, 0.00, 0.00]
        let midWeights:  [Double] = [0.00, 0.00, 0.10, 0.45, 0.85, 1.00, 0.85, 0.35, 0.05, 0.00]
        let highWeights: [Double] = [0.00, 0.00, 0.00, 0.00, 0.00, 0.00, 0.15, 0.65, 0.95, 1.00]

        return (0..<bandCount).map { i in
            clamp(low * lowWeights[i] + mid * midWeights[i] + high * highWeights[i])
        }
    }

    /// Summarizes 10 ISO bands into approximate LOW / MID / HIGH gains for Basic mode display.
    public static func summaryThreeBands(from bands: [Double]) -> (low: Double, mid: Double, high: Double) {
        let b = normalizedTenBands(bands)
        let low = clamp((b[0] + b[1] + b[2]) / 3.0)
        let mid = clamp((b[3] + b[4] + b[5] + b[6]) / 4.0)
        let high = clamp((b[7] + b[8] + b[9]) / 3.0)
        return (low, mid, high)
    }

    /// Returns a copy after updating one Basic band and projecting cleanly onto the 10-band curve.
    public func updatingBasicBand(low: Double? = nil, mid: Double? = nil, high: Double? = nil) -> DropletThreeBandEQ {
        let nextLow = Self.clamp(low ?? lowDB)
        let nextMid = Self.clamp(mid ?? midDB)
        let nextHigh = Self.clamp(high ?? highDB)
        return DropletThreeBandEQ(
            clampedLow: nextLow,
            clampedMid: nextMid,
            clampedHigh: nextHigh,
            alreadyNormalizedBands: Self.projectedTenBands(low: nextLow, mid: nextMid, high: nextHigh),
            isEnabled: true
        )
    }

    /// Returns a copy after updating a single Advanced ISO band (`0..<10`) while preserving exact 10-band state.
    public func updatingAdvancedBand(at index: Int, db: Double) -> DropletThreeBandEQ {
        var nextBands: [Double]
        if bandsDB.count == Self.bandCount {
            nextBands = bandsDB
        } else {
            nextBands = Self.normalizedTenBands(bandsDB)
        }
        if index >= 0 && index < Self.bandCount {
            nextBands[index] = Self.clamp(db)
        }
        return DropletThreeBandEQ(alreadyNormalizedBands: nextBands, isEnabled: true)
    }

    public func isApproximatelyEqual(to other: DropletThreeBandEQ, for mode: DropletEQMode) -> Bool {
        guard isEnabled == other.isEnabled else { return false }
        switch mode {
        case .basic:
            return abs(lowDB - other.lowDB) < 0.05
                && abs(midDB - other.midDB) < 0.05
                && abs(highDB - other.highDB) < 0.05
        case .advanced:
            let a = Self.normalizedTenBands(bandsDB)
            let b = Self.normalizedTenBands(other.bandsDB)
            for i in 0..<Self.bandCount where abs(a[i] - b[i]) >= 0.05 {
                return false
            }
            return true
        }
    }

    /// Combines Master EQ with an individual app's EQ, clamped safely to [-12, +12] dB per band.
    public func combined(with other: DropletThreeBandEQ, mode: DropletEQMode = .basic) -> DropletThreeBandEQ {
        let aEnabled = isEnabled && !isFlat(for: mode)
        let bEnabled = other.isEnabled && !other.isFlat(for: mode)
        if !aEnabled && !bEnabled { return .flat }

        let totalPreamp = Self.clamp((aEnabled ? preampDB : 0) + (bEnabled ? other.preampDB : 0))
        switch mode {
        case .basic:
            let aLow = aEnabled ? lowDB : 0
            let aMid = aEnabled ? midDB : 0
            let aHigh = aEnabled ? highDB : 0
            let bLow = bEnabled ? other.lowDB : 0
            let bMid = bEnabled ? other.midDB : 0
            let bHigh = bEnabled ? other.highDB : 0
            return DropletThreeBandEQ(
                lowDB: Self.clamp(aLow + bLow),
                midDB: Self.clamp(aMid + bMid),
                highDB: Self.clamp(aHigh + bHigh),
                preampDB: totalPreamp,
                isEnabled: true
            )

        case .advanced:
            let aBands = aEnabled ? Self.normalizedTenBands(bandsDB) : Array(repeating: 0.0, count: Self.bandCount)
            let bBands = bEnabled ? Self.normalizedTenBands(other.bandsDB) : Array(repeating: 0.0, count: Self.bandCount)
            let merged = (0..<Self.bandCount).map { i in
                Self.clamp(aBands[i] + bBands[i])
            }
            return DropletThreeBandEQ(bandsDB: merged, preampDB: totalPreamp, isEnabled: true)
        }
    }

    /// Projects LOW / MID / HIGH gains smoothly onto 10 ISO peaking biquad bands.
    public var tenBandGainsDB: [Float] {
        Self.projectedTenBands(low: lowDB, mid: midDB, high: highDB).map { Float($0) }
    }

    /// Effective 10 ISO peaking biquad gains for the active equalizer mode.
    public func effectiveTenBandGainsDB(for mode: DropletEQMode) -> [Float] {
        switch mode {
        case .basic:
            return tenBandGainsDB
        case .advanced:
            if bandsDB.count == Self.bandCount {
                return bandsDB.map { Float(Self.clamp($0)) }
            }
            return Self.normalizedTenBands(bandsDB).map { Float($0) }
        }
    }

    /// Smooth curve gain in dB at normalized horizontal position `x ∈ [0, 1]`.
    public func curveGainDB(at normalizedX: Double) -> Double {
        let x = min(max(normalizedX, 0), 1)
        let sigma = 0.18
        func gaussian(_ center: Double) -> Double {
            let d = (x - center) / sigma
            return exp(-0.5 * d * d)
        }
        let wLow = gaussian(0.18) + (x < 0.18 ? (1.0 - gaussian(0.18)) * 0.85 : 0)
        let wMid = gaussian(0.50)
        let wHigh = gaussian(0.82) + (x > 0.82 ? (1.0 - gaussian(0.82)) * 0.85 : 0)
        let total = max(wLow + wMid + wHigh, 0.0001)
        let db = (lowDB * wLow + midDB * wMid + highDB * wHigh) / total
        return Self.clamp(db)
    }
}

// MARK: - Preferred Devices Priority Model

public struct DropletPreferredDeviceEntry: Identifiable, Hashable, Sendable {
    public var id: String { uid }
    public let uid: String
    public let name: String
    public let isConnected: Bool
    public let isCurrentDefault: Bool
}

public enum DropletPreferredDeviceResolver: Sendable {
    private static func hardwareBaseUID(_ uid: String) -> String? {
        if uid.hasSuffix(":output") {
            return String(uid.dropLast(":output".count))
        }
        if uid.hasSuffix(":input") {
            return String(uid.dropLast(":input".count))
        }
        return nil
    }

    public static func resolveHighestPriority(
        autoSwitchEnabled: Bool,
        priorityOrder: [String],
        connectedDevices: [DropletAudioDevice],
        isAlive: (AudioDeviceID) -> Bool = { _ in true },
        excluding excludedUID: String? = nil
    ) -> DropletAudioDevice? {
        guard autoSwitchEnabled else { return nil }
        let byUID = Dictionary(connectedDevices.map { ($0.uid, $0) }, uniquingKeysWith: { _, latest in latest })
        for uid in priorityOrder {
            guard uid != excludedUID else { continue }
            if let device = byUID[uid], isAlive(device.deviceID) {
                return device
            }
            // Fallback for Bluetooth devices whose `:output`/`:input` suffix format varies across profiles
            let targetBase = hardwareBaseUID(uid) ?? uid
            if targetBase.contains("-"),
               let match = connectedDevices.first(where: { dev in
                   guard dev.uid != excludedUID, isAlive(dev.deviceID) else { return false }
                   let devBase = hardwareBaseUID(dev.uid) ?? dev.uid
                   return devBase.caseInsensitiveCompare(targetBase) == .orderedSame
               }) {
                return match
            }
        }
        return connectedDevices.first { $0.uid != excludedUID && isAlive($0.deviceID) }
    }

    public static func buildEntries(
        priorityOrder: [String],
        connectedDevices: [DropletAudioDevice],
        rememberedNames: [String: String],
        defaultUID: String?
    ) -> [DropletPreferredDeviceEntry] {
        let connectedByUID = Dictionary(connectedDevices.map { ($0.uid, $0) }, uniquingKeysWith: { _, latest in latest })
        var seen = Set<String>()
        var entries: [DropletPreferredDeviceEntry] = []

        for uid in priorityOrder where seen.insert(uid).inserted {
            if let live = connectedByUID[uid] {
                entries.append(
                    DropletPreferredDeviceEntry(
                        uid: uid,
                        name: live.name,
                        isConnected: true,
                        isCurrentDefault: uid == defaultUID
                    )
                )
            } else {
                entries.append(
                    DropletPreferredDeviceEntry(
                        uid: uid,
                        name: rememberedNames[uid] ?? uid,
                        isConnected: false,
                        isCurrentDefault: false
                    )
                )
            }
        }
        return entries
    }

    public static func moveUp(_ uid: String, in list: [String]) -> [String] {
        guard let idx = list.firstIndex(of: uid), idx > 0 else { return list }
        var next = list
        next.swapAt(idx, idx - 1)
        return next
    }

    public static func moveDown(_ uid: String, in list: [String]) -> [String] {
        guard let idx = list.firstIndex(of: uid), idx < list.count - 1 else { return list }
        var next = list
        next.swapAt(idx, idx + 1)
        return next
    }
}

// MARK: - Live EQ Waveform Sensitivity Config

public struct DropletWaveformSensitivityConfig: Equatable, Codable, Sendable {
    public static let globalRange: ClosedRange<Double> = 0.25...4.0
    public static let bandRange: ClosedRange<Double> = 0.20...3.5
    public static let noiseRange: ClosedRange<Double> = 0.0...1.0

    /// Always true (uniform global sensitivity); preserved in JSON for copy/paste compatibility.
    public var useGlobalOnly: Bool
    public var globalSensitivity: Double
    public var lowSensitivity: Double
    public var lowMidSensitivity: Double
    public var midSensitivity: Double
    public var highMidSensitivity: Double
    public var highSensitivity: Double
    /// Organic per-bar random height/size variation in the Low & Low-Mid section (`0.0...1.0`)
    /// to break up coarse low-frequency FFT bin banding without moving bar positions or lifting silence.
    public var lowMidNoise: Double

    public static let `default` = DropletWaveformSensitivityConfig(
        useGlobalOnly: true,
        globalSensitivity: 0.70,
        lowSensitivity: 1.00,
        lowMidSensitivity: 1.00,
        midSensitivity: 1.00,
        highMidSensitivity: 1.00,
        highSensitivity: 1.00,
        lowMidNoise: 0.55
    )

    public init(
        useGlobalOnly: Bool = true,
        globalSensitivity: Double = 0.70,
        lowSensitivity: Double = 1.00,
        lowMidSensitivity: Double = 1.00,
        midSensitivity: Double = 1.00,
        highMidSensitivity: Double = 1.00,
        highSensitivity: Double = 1.00,
        lowMidNoise: Double = 0.55
    ) {
        self.useGlobalOnly = true
        self.globalSensitivity = Self.clamp(globalSensitivity, to: Self.globalRange)
        self.lowSensitivity = Self.clamp(lowSensitivity, to: Self.bandRange)
        self.lowMidSensitivity = Self.clamp(lowMidSensitivity, to: Self.bandRange)
        self.midSensitivity = Self.clamp(midSensitivity, to: Self.bandRange)
        self.highMidSensitivity = Self.clamp(highMidSensitivity, to: Self.bandRange)
        self.highSensitivity = Self.clamp(highSensitivity, to: Self.bandRange)
        self.lowMidNoise = Self.clamp(lowMidNoise, to: Self.noiseRange)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            useGlobalOnly: true,
            globalSensitivity: try c.decodeIfPresent(Double.self, forKey: .globalSensitivity) ?? 0.70,
            lowSensitivity: try c.decodeIfPresent(Double.self, forKey: .lowSensitivity) ?? 1.00,
            lowMidSensitivity: try c.decodeIfPresent(Double.self, forKey: .lowMidSensitivity) ?? 1.00,
            midSensitivity: try c.decodeIfPresent(Double.self, forKey: .midSensitivity) ?? 1.00,
            highMidSensitivity: try c.decodeIfPresent(Double.self, forKey: .highMidSensitivity) ?? 1.00,
            highSensitivity: try c.decodeIfPresent(Double.self, forKey: .highSensitivity) ?? 1.00,
            lowMidNoise: try c.decodeIfPresent(Double.self, forKey: .lowMidNoise) ?? 0.55
        )
    }

    public static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return range.lowerBound }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    /// Computes uniform per-bar multipliers across all 52 logarithmic FFT bars.
    public func barMultipliers(count: Int = DropletThreeBandEQ.spectrumBarCount) -> [Float] {
        let g = Self.clamp(globalSensitivity, to: Self.globalRange)
        return Array(repeating: Float(g), count: count)
    }

    /// Canonical compact JSON payload for copying and sharing waveform settings.
    public func formattedSummaryForClipboard() -> String {
        let g = String(format: "%.2f", globalSensitivity)
        let noise = String(format: "%.2f", lowMidNoise)
        return "{\"useGlobalOnly\":true,\"global\":\(g),\"low\":1.00,\"lowMid\":1.00,\"mid\":1.00,\"highMid\":1.00,\"high\":1.00,\"lowMidNoise\":\(noise)}"
    }

    /// Parses a waveform settings JSON payload (or legacy summary containing a `JSON: {...}` line).
    /// Returns `nil` when the clipboard text does not match the expected format.
    public static func parseFromClipboard(_ raw: String) -> DropletWaveformSensitivityConfig? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let jsonString: String
        if trimmed.hasPrefix("{") && trimmed.hasSuffix("}") {
            jsonString = trimmed
        } else if let start = trimmed.firstIndex(of: "{"),
                  let end = trimmed.lastIndex(of: "}"),
                  start < end {
            jsonString = String(trimmed[start...end])
        } else {
            return nil
        }

        guard let data = jsonString.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = object as? [String: Any],
              !dict.isEmpty else {
            return nil
        }

        let allowedKeys: Set<String> = [
            "useGlobalOnly", "global", "low", "lowMid", "mid", "highMid", "high", "lowMidNoise"
        ]
        // Reject arbitrary unrelated JSON payloads
        guard Set(dict.keys).isSubset(of: allowedKeys) else {
            return nil
        }

        func numericValue(forKey key: String) -> Double? {
            guard let rawVal = dict[key] else { return nil }
            guard let num = rawVal as? NSNumber,
                  CFGetTypeID(num) != CFBooleanGetTypeID() else {
                return nil
            }
            let d = num.doubleValue
            return d.isFinite ? d : nil
        }

        // Validate optional non-global keys if present
        if let rawBool = dict["useGlobalOnly"] {
            guard let num = rawBool as? NSNumber,
                  CFGetTypeID(num) == CFBooleanGetTypeID() else {
                return nil
            }
        }
        for bandKey in ["low", "lowMid", "mid", "highMid", "high"] where dict[bandKey] != nil {
            guard numericValue(forKey: bandKey) != nil else { return nil }
        }

        // Require at least `global` or `lowMidNoise` as a valid number
        let parsedGlobal = dict["global"] != nil ? numericValue(forKey: "global") : nil
        let parsedNoise = dict["lowMidNoise"] != nil ? numericValue(forKey: "lowMidNoise") : nil
        if dict["global"] != nil && parsedGlobal == nil { return nil }
        if dict["lowMidNoise"] != nil && parsedNoise == nil { return nil }
        guard parsedGlobal != nil || parsedNoise != nil else { return nil }

        let steppedGlobal = ((Self.clamp(parsedGlobal ?? Self.default.globalSensitivity, to: Self.globalRange)) * 20).rounded() / 20
        let steppedNoise = ((Self.clamp(parsedNoise ?? Self.default.lowMidNoise, to: Self.noiseRange)) * 20).rounded() / 20

        return DropletWaveformSensitivityConfig(
            useGlobalOnly: true,
            globalSensitivity: steppedGlobal,
            lowSensitivity: 1.00,
            lowMidSensitivity: 1.00,
            midSensitivity: 1.00,
            highMidSensitivity: 1.00,
            highSensitivity: 1.00,
            lowMidNoise: steppedNoise
        )
    }
}

/// Reusable 52-bar spectrum scratch & display-rate interpolation buffer stored as `@State` in
/// live waveform views so 60/120 fps `Canvas` redraws incur zero per-frame heap allocations,
/// zero SwiftUI state invalidations, and silky frame-rate-independent motion even on Bluetooth devices.
@MainActor
final class DropletSpectrumScratchBuffer {
    var target: [Float] = [Float](repeating: 0, count: DropletThreeBandEQ.spectrumBarCount)
    var display: [Float] = [Float](repeating: 0, count: DropletThreeBandEQ.spectrumBarCount)
    private var lastTimestamp: TimeInterval = 0

    /// Advances `display` toward `target` for `date` using frame-rate-independent smoothing.
    /// Returns `true` if any bar is visible (`> 0.008`), or `false` when fully settled at silence.
    func advance(at date: Date, hasSignal: Bool, immediate: Bool) -> Bool {
        let count = DropletThreeBandEQ.spectrumBarCount
        let now = date.timeIntervalSinceReferenceDate

        if immediate {
            lastTimestamp = now
            if hasSignal {
                for i in 0..<count { display[i] = target[i] }
                return true
            }
            for i in 0..<count { display[i] = 0 }
            return false
        }

        let dt: Double
        if lastTimestamp > 0 {
            dt = min(max(now - lastTimestamp, 1.0 / 240.0), 1.0 / 20.0)
        } else {
            dt = 1.0 / 60.0
        }
        lastTimestamp = now

        // Snappy 12 ms attack + smooth 32 ms release glides cleanly across 60/120 Hz frames and BT jitter
        let atkAlpha = Float(1.0 - exp(-dt / 0.012))
        let relAlpha = Float(1.0 - exp(-dt / 0.032))
        var anyVisible = false

        for i in 0..<count {
            let goal: Float = hasSignal ? target[i] : 0.0
            let cur = display[i]
            let alpha = goal > cur ? atkAlpha : relAlpha
            var next = cur + (goal - cur) * alpha
            if next < 0.008 { next = 0.0 }
            display[i] = next
            if next > 0.01 { anyVisible = true }
        }
        return anyVisible
    }
}
