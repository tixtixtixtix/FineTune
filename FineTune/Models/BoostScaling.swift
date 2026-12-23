// FineTune/Models/BoostScaling.swift
import Foundation

/// Pure scaling math for Boost Mode (`0–100%` standard range vs. `0–200%` boosted range).
///
/// Toggling Boost Mode repositions existing volume levels proportionally inside the visual
/// slider track (`0.0...1.0`) without mutating the underlying audio gain value.
nonisolated enum BoostModeScaler: Sendable {
    static let standardMaxGain: Double = 1.0
    static let boostMaxGain: Double = 2.0

    /// Normalized position (`0.0...1.0`) of the 100% reference line when Boost Mode is active.
    static let boostMidpointPosition: Double = 0.5

    /// Converts an underlying audio gain (`0.0...2.0`) into a visual slider fraction (`0.0...1.0`).
    ///
    /// - Note: Does not mutate or clamp away boosted gain values in storage; in standard mode
    ///   visual rendering saturates at `1.0`, while in Boost Mode `1.0` sits at `0.5` and `2.0` at `1.0`.
    static func sliderPosition(forGain gain: Double, boostModeEnabled: Bool) -> Double {
        guard gain.isFinite, gain > 0 else { return 0 }
        let maxGain = boostModeEnabled ? boostMaxGain : standardMaxGain
        return min(max(gain / maxGain, 0), 1)
    }

    /// Converts a visual slider fraction (`0.0...1.0`) back into an underlying audio gain.
    static func gain(forSliderPosition position: Double, boostModeEnabled: Bool) -> Double {
        guard position.isFinite, position > 0 else { return 0 }
        let clamped = min(max(position, 0), 1)
        let maxGain = boostModeEnabled ? boostMaxGain : standardMaxGain
        return clamped * maxGain
    }

    /// Returns `true` when the audio gain exceeds unity (`100%`).
    static func isBoosted(gain: Double) -> Bool {
        gain.isFinite && gain > standardMaxGain + 0.0005
    }

    /// Formats a gain (`0.0...2.0`) as an integer percentage string (e.g. `"75%"`, `"120%"`, `"150%"`).
    static func percentageString(forGain gain: Double) -> String {
        let clamped = gain.isFinite ? min(max(gain, 0), boostMaxGain) : 0
        return "\(Int((clamped * 100).rounded()))%"
    }

    /// Position of the crisp vertical `100%` reference midpoint line (`0.5` in Boost Mode, `nil` otherwise).
    static func referenceLinePosition(boostModeEnabled: Bool) -> Double? {
        boostModeEnabled ? boostMidpointPosition : nil
    }
}
