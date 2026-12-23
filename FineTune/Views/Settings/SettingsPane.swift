// FineTune/Views/Settings/SettingsPane.swift
import Foundation

/// Navigation destinations in the Audio Control Settings split view.
nonisolated enum SettingsPane: Hashable, Sendable, Identifiable {
    case general
    case outputPerApp
    case preferredDevices
    case equalizerBoost
    case shortcuts
    case eqPreset(UUID)
    case about

    static let primaryPanes: [SettingsPane] = [
        .general,
        .outputPerApp,
        .preferredDevices,
        .equalizerBoost,
        .shortcuts
    ]

    var id: String {
        switch self {
        case .general: return "general"
        case .outputPerApp: return "outputPerApp"
        case .preferredDevices: return "preferredDevices"
        case .equalizerBoost: return "equalizerBoost"
        case .shortcuts: return "shortcuts"
        case .eqPreset(let uuid): return "eqPreset.\(uuid.uuidString)"
        case .about: return "about"
        }
    }

    var title: String {
        switch self {
        case .general: return "General"
        case .outputPerApp: return "Output per app"
        case .preferredDevices: return "Preferred devices"
        case .equalizerBoost: return "Equalizer & Boost"
        case .shortcuts: return "Shortcuts"
        case .eqPreset: return "EQ Preset"
        case .about: return "About"
        }
    }

    var subtitle: String? {
        switch self {
        case .outputPerApp:
            return "Route each app to its own speakers or headphones"
        case .preferredDevices:
            return "Set automatic priority when audio devices connect"
        default:
            return nil
        }
    }

    /// Asset catalog name for the Icon Composer rendered icon.
    var iconAssetName: String {
        switch self {
        case .general: return "SettingsIconGeneral"
        case .outputPerApp: return "SettingsIconOutputPerApp"
        case .preferredDevices: return "SettingsIconPreferredDevices"
        case .equalizerBoost: return "SettingsIconEqualizerBoost"
        case .shortcuts: return "SettingsIconShortcuts"
        case .eqPreset: return "SettingsIconEqualizerBoost"
        case .about: return "SettingsIconAbout"
        }
    }

    /// Verified macOS 14+ SF Symbol fallback used in headless tests or when compiled assets are absent.
    var fallbackSymbolName: String {
        switch self {
        case .general: return "gearshape.fill"
        case .outputPerApp: return "hifispeaker.2.fill"
        case .preferredDevices: return "list.number"
        case .equalizerBoost: return "slider.vertical.3"
        case .shortcuts: return "command"
        case .eqPreset: return "waveform"
        case .about: return "info.circle.fill"
        }
    }

    var dynamicPresetID: UUID? {
        if case .eqPreset(let id) = self { return id }
        return nil
    }
}

/// Pure, browser-style navigation history stack for the Settings split view.
///
/// Handles deduplication, forward-stack trimming on new navigation, back/forward traversal,
/// and reconciliation when dynamic sidebar items (such as user EQ presets) are removed.
nonisolated struct SettingsNavigationHistory: Sendable, Equatable {
    private(set) var entries: [SettingsPane]
    private(set) var currentIndex: Int

    init(initial: SettingsPane = .general) {
        self.entries = [initial]
        self.currentIndex = 0
    }

    var current: SettingsPane {
        entries[currentIndex]
    }

    var canGoBack: Bool {
        currentIndex > 0
    }

    var canGoForward: Bool {
        currentIndex < entries.count - 1
    }

    /// Navigates to `pane`, deduplicating consecutive visits and trimming any forward history.
    mutating func navigate(to pane: SettingsPane) {
        guard pane != current else { return }
        if currentIndex < entries.count - 1 {
            entries.removeSubrange((currentIndex + 1)...)
        }
        entries.append(pane)
        currentIndex = entries.count - 1
    }

    /// Steps backward in history if possible and returns the new active pane.
    @discardableResult
    mutating func goBack() -> SettingsPane? {
        guard canGoBack else { return nil }
        currentIndex -= 1
        return current
    }

    /// Steps forward in history if possible and returns the new active pane.
    @discardableResult
    mutating func goForward() -> SettingsPane? {
        guard canGoForward else { return nil }
        currentIndex += 1
        return current
    }

    /// Removes deleted dynamic preset entries from history, collapses consecutive duplicates,
    /// and guarantees a valid `currentIndex` (falling back to `fallback` if empty).
    mutating func reconcile(
        validDynamicIDs: Set<UUID>,
        fallback: SettingsPane = .equalizerBoost
    ) {
        var newEntries: [SettingsPane] = []
        var newCurrentIndex = 0

        for (index, entry) in entries.enumerated() {
            if let presetID = entry.dynamicPresetID, !validDynamicIDs.contains(presetID) {
                continue
            }
            if newEntries.last != entry {
                newEntries.append(entry)
            }
            if index <= currentIndex {
                newCurrentIndex = max(0, newEntries.count - 1)
            }
        }

        if newEntries.isEmpty {
            entries = [fallback]
            currentIndex = 0
        } else {
            entries = newEntries
            currentIndex = min(max(newCurrentIndex, 0), newEntries.count - 1)
        }
    }
}

/// Central catalog of every SF Symbol used in Settings sidebar fallbacks and `SettingsRowLabel`s
/// so automated unit tests can guarantee zero broken symbol names on macOS 14+.
nonisolated enum SettingsSymbolCatalog {
    static let sidebarFallbackSymbols: [String] = [
        SettingsPane.general.fallbackSymbolName,
        SettingsPane.outputPerApp.fallbackSymbolName,
        SettingsPane.preferredDevices.fallbackSymbolName,
        SettingsPane.equalizerBoost.fallbackSymbolName,
        SettingsPane.shortcuts.fallbackSymbolName,
        SettingsPane.eqPreset(UUID()).fallbackSymbolName,
        SettingsPane.about.fallbackSymbolName
    ]

    static let rowLabelSymbols: [String] = [
        // General
        "power",
        "circle.lefthalf.filled",
        "bell.badge",
        "menubar.rectangle",
        "macwindow",
        "arrow.counterclockwise",
        // Output per app
        "globe",
        "speaker.wave.2",
        "speaker.wave.2.fill",
        "headphones",
        "laptopcomputer",
        "app.badge",
        "eye.slash",
        // Preferred devices
        "arrow.triangle.swap",
        "hifispeaker.2",
        "mic.fill",
        "plus.circle",
        "ellipsis.circle",
        "lock.fill",
        // Equalizer & Boost
        "bolt.fill",
        "slider.vertical.3",
        "waveform",
        "dial.medium",
        "ear.and.waveform",
        "sparkles",
        // Shortcuts
        "plusminus",
        "keyboard",
        "rectangle.topthird.inset.filled",
        "hand.raised.fill",
        "exclamationmark.triangle.fill",
        "command",
        // About
        "arrow.triangle.2.circlepath",
        "heart.fill",
        "star.fill",
        "doc.text",
        "stethoscope",
        "power.circle"
    ]

    static var allSymbols: [String] {
        sidebarFallbackSymbols + rowLabelSymbols
    }
}
