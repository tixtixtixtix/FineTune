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
    public var spectrum: [Double]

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
        eq: DropletThreeBandEQ = .flat,
        spectrum: [Double] = DropletThreeBandEQ.defaultSpectrum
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
        self.spectrum = spectrum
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

// MARK: - 3-Band EQ Model (LOW / MID / HIGH)

public struct DropletThreeBandEQ: Codable, Equatable, Sendable {
    public static let minDB: Double = -12.0
    public static let maxDB: Double = 12.0
    public static let bandCount: Int = 10
    public static let isoFrequencies: [Double] = [
        31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000
    ]

    public var lowDB: Double
    public var midDB: Double
    public var highDB: Double
    public var isEnabled: Bool

    public static let flat = DropletThreeBandEQ(lowDB: 0, midDB: 0, highDB: 0, isEnabled: true)
    public static let spectrumBarCount: Int = 52

    public var isFlat: Bool {
        abs(lowDB) < 0.05 && abs(midDB) < 0.05 && abs(highDB) < 0.05
    }

    public static let idleSpectrum: [Double] = Array(repeating: 0.0, count: spectrumBarCount)

    public static let defaultSpectrum: [Double] = [
        0.94, 0.88, 0.78, 0.68, 0.56, 0.42, 0.30, 0.24, 0.34, 0.26,
        0.20, 0.28, 0.40, 0.32, 0.26, 0.44, 0.54, 0.46, 0.36, 0.42,
        0.58, 0.68, 0.50, 0.44, 0.76, 0.86, 0.70, 0.52, 0.60, 0.48,
        0.38, 0.54, 0.42, 0.34, 0.46, 0.52, 0.40, 0.32, 0.28, 0.36,
        0.30, 0.24, 0.28, 0.22, 0.26, 0.20, 0.24, 0.18, 0.22, 0.16,
        0.18, 0.14
    ]

    public init(lowDB: Double = 0, midDB: Double = 0, highDB: Double = 0, isEnabled: Bool = true) {
        self.lowDB = Self.clamp(lowDB)
        self.midDB = Self.clamp(midDB)
        self.highDB = Self.clamp(highDB)
        self.isEnabled = isEnabled
    }

    public static func clamp(_ db: Double) -> Double {
        guard db.isFinite else { return 0 }
        return min(max(db, minDB), maxDB)
    }

    /// Projects LOW / MID / HIGH gains smoothly onto 10 ISO peaking biquad bands.
    public var tenBandGainsDB: [Float] {
        let lowWeights:  [Double] = [1.00, 1.00, 0.90, 0.55, 0.15, 0.00, 0.00, 0.00, 0.00, 0.00]
        let midWeights:  [Double] = [0.00, 0.00, 0.10, 0.45, 0.85, 1.00, 0.85, 0.35, 0.05, 0.00]
        let highWeights: [Double] = [0.00, 0.00, 0.00, 0.00, 0.00, 0.00, 0.15, 0.65, 0.95, 1.00]

        return (0..<Self.bandCount).map { i in
            let combined = lowDB * lowWeights[i] + midDB * midWeights[i] + highDB * highWeights[i]
            return Float(Self.clamp(combined))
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

// MARK: - Temporary EQ Live Waveform Sensitivity Tuner Config

public struct DropletWaveformSensitivityConfig: Equatable, Codable, Sendable {
    public static let globalRange: ClosedRange<Double> = 0.25...4.0
    public static let bandRange: ClosedRange<Double> = 0.20...3.5
    public static let noiseRange: ClosedRange<Double> = 0.0...1.0

    /// When true, applies `globalSensitivity` uniformly across all 52 spectrum bars.
    /// When false, shapes each frequency zone via the 5-band sensitivity equalizer * `globalSensitivity`.
    public var useGlobalOnly: Bool
    public var globalSensitivity: Double
    public var lowSensitivity: Double      // ~45–160 Hz
    public var lowMidSensitivity: Double   // ~160–500 Hz
    public var midSensitivity: Double      // ~500–1.6 kHz
    public var highMidSensitivity: Double  // ~1.6–5 kHz
    public var highSensitivity: Double     // ~5–16 kHz
    /// Organic per-bar random height/size variation in the Low & Low-Mid section (`0.0...1.0`)
    /// to break up coarse low-frequency FFT bin banding without moving bar positions or lifting silence.
    public var lowMidNoise: Double

    public static let `default` = DropletWaveformSensitivityConfig(
        useGlobalOnly: true,
        globalSensitivity: 1.0,
        lowSensitivity: 1.0,
        lowMidSensitivity: 1.0,
        midSensitivity: 1.0,
        highMidSensitivity: 1.0,
        highSensitivity: 1.0,
        lowMidNoise: 0.0
    )

    public init(
        useGlobalOnly: Bool = true,
        globalSensitivity: Double = 1.0,
        lowSensitivity: Double = 1.0,
        lowMidSensitivity: Double = 1.0,
        midSensitivity: Double = 1.0,
        highMidSensitivity: Double = 1.0,
        highSensitivity: Double = 1.0,
        lowMidNoise: Double = 0.0
    ) {
        self.useGlobalOnly = useGlobalOnly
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
            useGlobalOnly: try c.decodeIfPresent(Bool.self, forKey: .useGlobalOnly) ?? true,
            globalSensitivity: try c.decodeIfPresent(Double.self, forKey: .globalSensitivity) ?? 1.0,
            lowSensitivity: try c.decodeIfPresent(Double.self, forKey: .lowSensitivity) ?? 1.0,
            lowMidSensitivity: try c.decodeIfPresent(Double.self, forKey: .lowMidSensitivity) ?? 1.0,
            midSensitivity: try c.decodeIfPresent(Double.self, forKey: .midSensitivity) ?? 1.0,
            highMidSensitivity: try c.decodeIfPresent(Double.self, forKey: .highMidSensitivity) ?? 1.0,
            highSensitivity: try c.decodeIfPresent(Double.self, forKey: .highSensitivity) ?? 1.0,
            lowMidNoise: try c.decodeIfPresent(Double.self, forKey: .lowMidNoise) ?? 0.0
        )
    }

    public static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    /// Computes smooth per-bar multipliers across all 52 logarithmic FFT bars (zero harsh steps between zones).
    public func barMultipliers(count: Int = DropletThreeBandEQ.spectrumBarCount) -> [Float] {
        let g = Self.clamp(globalSensitivity, to: Self.globalRange)
        guard !useGlobalOnly else {
            return Array(repeating: Float(g), count: count)
        }
        let anchors: [(Double, Double)] = [
            (0.00, Self.clamp(lowSensitivity, to: Self.bandRange)),
            (0.25, Self.clamp(lowMidSensitivity, to: Self.bandRange)),
            (0.50, Self.clamp(midSensitivity, to: Self.bandRange)),
            (0.75, Self.clamp(highMidSensitivity, to: Self.bandRange)),
            (1.00, Self.clamp(highSensitivity, to: Self.bandRange))
        ]
        let denom = Double(max(count - 1, 1))
        var out = [Float](repeating: Float(g), count: count)
        for i in 0..<count {
            let t = Double(i) / denom
            let scaled = t * Double(anchors.count - 1)
            let idx = min(Int(floor(scaled)), anchors.count - 2)
            let frac = scaled - Double(idx)
            // Cosine smoothstep interpolation for organic frequency-band transitions
            let smoothFrac = (1.0 - cos(frac * .pi)) * 0.5
            let bandMult = anchors[idx].1 + (anchors[idx + 1].1 - anchors[idx].1) * smoothFrac
            out[i] = Float(g * bandMult)
        }
        return out
    }

    /// Clean clipboard payload for testing & sharing tuned waveform sensitivity values.
    public func formattedSummaryForClipboard() -> String {
        let mode = useGlobalOnly ? "Global Only" : "Custom Per-Band EQ"
        let g = String(format: "%.2f", globalSensitivity)
        let lo = String(format: "%.2f", lowSensitivity)
        let lm = String(format: "%.2f", lowMidSensitivity)
        let m = String(format: "%.2f", midSensitivity)
        let hm = String(format: "%.2f", highMidSensitivity)
        let hi = String(format: "%.2f", highSensitivity)
        let noise = String(format: "%.2f", lowMidNoise)
        return """
        Waveform Sensitivity Test Settings:
        - Mode: \(mode)
        - Global Sensitivity: \(g)x
        - Low (45–160 Hz): \(lo)x
        - Low-Mid (160–500 Hz): \(lm)x
        - Mid (500–1.6 kHz): \(m)x
        - High-Mid (1.6–5 kHz): \(hm)x
        - High (5–16 kHz): \(hi)x
        - Low / Low-Mid Noise (Height): \(noise) (\(Int((lowMidNoise * 100).rounded()))%)
        JSON: {"useGlobalOnly":\(useGlobalOnly),"global":\(g),"low":\(lo),"lowMid":\(lm),"mid":\(m),"highMid":\(hm),"high":\(hi),"lowMidNoise":\(noise)}
        """
    }
}
