//
//  DropletAudioEngine.swift
//  AdvancedAudioControl
//
//  Real-time CoreAudio engine forked from FineTune for DroppyKit.
//  Uses 100% public CoreAudio / Darwin sysctl APIs and host.preferences persistence.
//

import AppKit
import AudioToolbox
import Combine
import CoreGraphics
import Darwin
@_weakLinked import DroppyKit
import Foundation
import SwiftUI

@MainActor
public final class DropletAudioEngine: ObservableObject {

    // MARK: - Published State

    @Published public private(set) var outputDevices: [DropletAudioDevice] = []
    @Published public private(set) var inputDevices: [DropletAudioDevice] = []
    @Published public private(set) var activeOutputUID: String = ""
    @Published public private(set) var activeInputUID: String = ""
    @Published public private(set) var apps: [DropletAudioApp] = []
    @Published public private(set) var inputApps: [DropletInputApp] = []

    // Custom Live Activity presentation style (stored in our droplet's own Settings page)
    public enum AudioLiveActivityStyle: String, CaseIterable, Identifiable, Codable, Sendable {
        case compact = "compact"
        case expanded = "expanded"

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .compact: return "Compact"
            case .expanded: return "Expanded"
            }
        }

        public var subtitle: String {
            switch self {
            case .compact: return "Wraps tightly around the notch"
            case .expanded: return "Sits cleanly below the notch"
            }
        }
    }

    // Smooth volume bar animation speed (Droppy-style 4-option animal toggle)
    public enum SliderBarAnimationSpeed: String, CaseIterable, Identifiable, Codable, Sendable {
        case turtle = "turtle"
        case human = "human"
        case cheetah = "cheetah"
        case eagle = "eagle"

        public var id: String { rawValue }

        public var symbolName: String {
            switch self {
            case .turtle: return "tortoise.fill"
            case .human: return "person.fill"
            case .cheetah: return "cat.fill"
            case .eagle: return "bird.fill"
            }
        }

        public var tooltipTitle: String {
            switch self {
            case .turtle: return "Turtle (Slower)"
            case .human: return "Human (Default)"
            case .cheetah: return "Cheetah (Snappier)"
            case .eagle: return "Eagle (Instant)"
            }
        }

        /// Animation curve for volume bar fill scaling; `nil` disables smoothing completely.
        public var barAnimation: Animation? {
            switch self {
            case .turtle: return .smooth(duration: 0.48)
            case .human: return DroppyAnimation.state
            case .cheetah: return .smooth(duration: 0.13)
            case .eagle: return nil
            }
        }

        /// Strictly zero-bounce animation curve for EQ curve and handle movement (never overshoots or bounces).
        public var eqAnimation: Animation? {
            switch self {
            case .turtle: return .easeOut(duration: 0.34)
            case .human: return .easeOut(duration: 0.16)
            case .cheetah: return .easeOut(duration: 0.08)
            case .eagle: return nil
            }
        }

        /// Animation curve for percentage numeric transitions; `nil` disables numeric smoothing completely.
        public var numericAnimation: Animation? {
            switch self {
            case .turtle: return .easeOut(duration: 0.22)
            case .human: return DroppyAnimation.hoverQuick
            case .cheetah: return .easeOut(duration: 0.06)
            case .eagle: return nil
            }
        }
    }

    public enum EQTarget: Equatable, Hashable, Sendable {
        case master
        case app(pid_t)
    }

    public enum LiveActivityPreviewKind: Sendable {
        case audioMuted
        case audioUnmuted
        case micMuted
        case micUnmuted
        case boostOn
        case boostOff
    }

    // Shared live HUD state for smooth in-place morphing across Boost, Mute, and Global Master.
    // Unified Expanded layout: grey state text on top + large bold white device name below + semantic right icon.
    public struct AudioHUDState: Equatable, Sendable {
        public let symbol: String
        public let symbolColor: Color
        public let compactTrailingText: String
        public let compactTrailingColor: Color
        public let expandedStateText: String
        public let expandedDeviceName: String
        public let key: String
    }

    private static let muteCoral = Color(red: 1.0, green: 0.34, blue: 0.34)
    private static let boostAmber = Color(red: 0.98, green: 0.62, blue: 0.08)

    @Published public private(set) var hudState = AudioHUDState(
        symbol: "speaker.wave.2.fill",
        symbolColor: .white,
        compactTrailingText: "Unmuted",
        compactTrailingColor: .white,
        expandedStateText: "Unmuted",
        expandedDeviceName: "Speakers",
        key: "init"
    )

    /// Live state for the Droppy-style segmented slider HUD shown when adjusting the focused app's volume.
    public struct FocusedAppVolumeHUDState: Equatable {
        public let appPID: pid_t
        public let appName: String
        public let appIcon: NSImage
        public let gain: Double
        public let isBoostMode: Bool

        public static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.appPID == rhs.appPID
                && lhs.appName == rhs.appName
                && abs(lhs.gain - rhs.gain) < 0.0005
                && lhs.isBoostMode == rhs.isBoostMode
        }
    }

    @Published public private(set) var focusedAppHUDState: FocusedAppVolumeHUDState? = nil

    /// Transient compact notification rendered directly inside the Live Activity surface so compact
    /// notifications (`Muted`, `Unmuted`, `Boost On`, `Boost Off`, `Global`) share the exact tight
    /// Live Activity width with zero size jump or handoff flicker.
    @Published public private(set) var transientCompactActivity: AudioHUDState? = nil
    public var currentLiveActivitySeat: DropletLiveActivitySeat = .none(.idle)

    // Custom Live Activity settings (configured on our dedicated Live Activity Settings page)
    @Published public var liveActivityEnabled: Bool = true {
        didSet {
            guard oldValue != liveActivityEnabled else { return }
            if !liveActivityEnabled {
                clearTransientCompactActivity()
            }
            persistPreferences()
        }
    }
    @Published public var liveActivityStyle: AudioLiveActivityStyle = .compact {
        didSet {
            guard oldValue != liveActivityStyle else { return }
            if liveActivityStyle != .compact {
                clearTransientCompactActivity()
            }
            persistPreferences()
        }
    }
    @Published public var showPersistentMuteBesideNotch: Bool = true {
        didSet {
            guard oldValue != showPersistentMuteBesideNotch else { return }
            persistPreferences()
        }
    }

    /// True only when Audio Mute or Mic Mute should persistently sit beside the notch (NEVER Boost).
    public var hasPersistentMuteLiveActivity: Bool {
        liveActivityEnabled && showPersistentMuteBesideNotch && (isGlobalMuted || isMicMuted)
    }

    /// True whenever the Live Activity surface should be published (either a 1.6s compact notification
    /// or persistent Audio/Mic Mute).
    public var shouldPublishLiveActivity: Bool {
        transientCompactActivity != nil || hasPersistentMuteLiveActivity
    }

    public var liveActivityAccessibilityValue: String {
        if let transient = transientCompactActivity {
            return "\(transient.expandedDeviceName) \(transient.expandedStateText)"
        }
        switch (isGlobalMuted, isMicMuted) {
        case (true, true): return "\(activeOutputDisplayName) and \(activeInputDisplayName) Muted"
        case (true, false): return "\(activeOutputDisplayName) Muted"
        case (false, true): return "\(activeInputDisplayName) Muted"
        case (false, false): return ""
        }
    }

    public var activeOutputDisplayName: String {
        if let active = outputDevices.first(where: { $0.uid == activeOutputUID }) {
            return active.name
        }
        if let master = outputDevices.first(where: { $0.uid == resolvedGlobalMasterUID }) {
            return master.name
        }
        return outputDevices.first?.name ?? "All Audio"
    }

    public var activeInputDisplayName: String {
        if let active = inputDevices.first(where: { $0.uid == activeInputUID }) {
            return active.name
        }
        return inputDevices.first?.name ?? "Microphone"
    }

    // Smooth slider bar speed (default: Human = DroppyAnimation.state)
    @Published public var sliderBarAnimationSpeed: SliderBarAnimationSpeed = .human {
        didSet {
            guard oldValue != sliderBarAnimationSpeed else { return }
            persistPreferences()
        }
    }

    // Live EQ waveform sensitivity & low/low-mid noise settings
    @Published public var waveformSensitivity: DropletWaveformSensitivityConfig = .default {
        didSet {
            guard oldValue != waveformSensitivity else { return }
            syncWaveformSensitivityToTaps()
            persistPreferences()
        }
    }

    // Equalizer mode (Basic 3-band vs Advanced 10-band) & appearance (Live waveform vs Native Liquid Glass Sliders)
    @Published public var equalizerMode: DropletEQMode = .basic {
        didSet {
            guard oldValue != equalizerMode else { return }
            syncAllTapEQs()
            persistPreferences()
        }
    }
    @Published public var equalizerAppearance: DropletEQAppearance = .liveWaveform {
        didSet {
            guard oldValue != equalizerAppearance else { return }
            if equalizerAppearance == .liveWaveform, let target = selectedEQTarget {
                ensureSpectrumTaps(for: target)
            }
            persistPreferences()
        }
    }

    public var isAdvancedEqualizer: Bool {
        get { equalizerMode == .advanced }
        set { equalizerMode = newValue ? .advanced : .basic }
    }

    // Master EQ applied globally across all active audio apps
    @Published public var masterEQ: DropletThreeBandEQ = .flat

    // UI Mode State (Notch & Command Center)
    @Published public var selectedControlTab: ControlTab = .output {
        didSet {
            if selectedControlTab != .output, selectedEQTarget != nil {
                selectedEQTarget = nil
            }
        }
    }
    @Published public var isBoostMode: Bool = false {
        didSet {
            guard oldValue != isBoostMode else { return }
            persistPreferences()
            if suppressNextBoostHUD {
                suppressNextBoostHUD = false
            } else {
                presentBoostHUD(enabled: isBoostMode)
            }
        }
    }
    @Published public var selectedEQTarget: EQTarget? = nil {
        didSet {
            if let target = selectedEQTarget, equalizerAppearance == .liveWaveform {
                ensureSpectrumTaps(for: target)
            }
        }
    }
    public var selectedEQAppID: pid_t? {
        get {
            if case .app(let pid) = selectedEQTarget { return pid }
            return nil
        }
        set {
            selectedEQTarget = newValue.map { .app($0) }
        }
    }
    /// Settings preview app PID so the Live Waveform settings card keeps a live FFT tap active while open.
    @Published public var previewSpectrumAppID: pid_t? = nil {
        didSet {
            if let pid = previewSpectrumAppID {
                ensureSpectrumTap(for: pid)
            }
        }
    }
    @Published public private(set) var isGlobalMuted: Bool = false
    @Published public private(set) var isMicMuted: Bool = false

    // Global Master Output Reference
    @Published public var globalMasterDeviceUID: String? = nil {
        didSet {
            guard oldValue != globalMasterDeviceUID else { return }
            persistPreferences()
            rerouteGlobalMasterApps()
        }
    }

    // Preferred Devices (Settings Only)
    @Published public var autoSwitchPreferredDevices: Bool = true {
        didSet {
            guard oldValue != autoSwitchPreferredDevices else { return }
            persistPreferences()
            if autoSwitchPreferredDevices {
                applyPreferredOutputPriorityNow()
                applyPreferredInputPriorityNow()
            }
        }
    }
    @Published public var outputPriorityOrder: [String] = [] {
        didSet {
            guard oldValue != outputPriorityOrder else { return }
            persistPreferences()
        }
    }
    @Published public var inputPriorityOrder: [String] = [] {
        didSet {
            guard oldValue != inputPriorityOrder else { return }
            persistPreferences()
        }
    }
    @Published public var knownOutputNames: [String: String] = [:]
    @Published public var knownInputNames: [String: String] = [:]

    // Persisted Per-App Preferences
    @Published public var savedAppGains: [String: Double] = [:]
    @Published public var savedAppMutes: [String: Bool] = [:]
    @Published public var savedAppRoutes: [String: String] = [:]
    @Published public var savedAppInputRoutes: [String: String] = [:]
    @Published public var savedAppInputNames: [String: String] = [:]
    @Published public var savedAppEQ: [String: DropletThreeBandEQ] = [:]
    @Published public var defaultEQPreset: EQPreset = .flat {
        didSet {
            guard oldValue != defaultEQPreset else { return }
            persistPreferences()
        }
    }
    @Published public var softLimiterEnabled: Bool = true {
        didSet {
            guard oldValue != softLimiterEnabled else { return }
            persistPreferences()
        }
    }
    /// Allows the Increase Focused App Volume shortcut to automatically enable 200% Boost Mode
    /// once the focused app is already at 100%. Decreasing volume never disables Boost Mode.
    @Published public var allowBoostOnFocusedAppVolumeShortcut: Bool = true {
        didSet {
            guard oldValue != allowBoostOnFocusedAppVolumeShortcut else { return }
            persistPreferences()
        }
    }

    public enum ControlTab: String, CaseIterable, Sendable {
        case output
        case input
    }

    public enum EQPreset: String, CaseIterable, Identifiable, Codable, Sendable {
        case flat = "Flat"
        case bassBoost = "Bass Boost"
        case vocalClarity = "Vocal Clarity"
        case trebleLift = "Treble Lift"
        case lateNight = "Late Night"

        public var id: String { rawValue }

        public var symbolName: String {
            switch self {
            case .flat: return "waveform"
            case .bassBoost: return "speaker.wave.3.fill"
            case .vocalClarity: return "mic.fill"
            case .trebleLift: return "sparkles"
            case .lateNight: return "moon.fill"
            }
        }

        public var eq: DropletThreeBandEQ {
            switch self {
            case .flat: return DropletThreeBandEQ(lowDB: 0, midDB: 0, highDB: 0, isEnabled: true)
            case .bassBoost: return DropletThreeBandEQ(lowDB: 6.5, midDB: 0.5, highDB: 1.5, isEnabled: true)
            case .vocalClarity: return DropletThreeBandEQ(lowDB: -2.0, midDB: 4.5, highDB: 2.5, isEnabled: true)
            case .trebleLift: return DropletThreeBandEQ(lowDB: 0.0, midDB: 1.0, highDB: 6.0, isEnabled: true)
            case .lateNight: return DropletThreeBandEQ(lowDB: -4.0, midDB: 2.0, highDB: -1.5, isEnabled: true)
            }
        }
    }

    // MARK: - Private State

    private var host: DropletHost?
    private var taps: [pid_t: DropletCoreAudioTap] = [:]
    public private(set) var lastTapError: String? = nil
    private var deviceBoostMultipliers: [String: Double] = [:]
    private var preMuteVolumes: [AudioDeviceID: Float32] = [:]
    private var isActivated = false
    private var isHydratingPreferences = false
    private var isApplyingPreferredSwitch = false
    private var suppressHUD = true
    private var suppressNextBoostHUD = false

    private var devicesListenerBlock: AudioObjectPropertyListenerBlock?
    private var defaultOutputListenerBlock: AudioObjectPropertyListenerBlock?
    private var defaultInputListenerBlock: AudioObjectPropertyListenerBlock?
    private var processesListenerBlock: AudioObjectPropertyListenerBlock?
    private var processRunningListenerBlocks: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    private var processRunningOutputListenerBlocks: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    private var processRunningInputListenerBlocks: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    private var deviceAliveListenerBlocks: [AudioDeviceID: AudioObjectPropertyListenerBlock] = [:]
    private var deviceOutputStreamListenerBlocks: [AudioDeviceID: AudioObjectPropertyListenerBlock] = [:]
    private var deviceInputStreamListenerBlocks: [AudioDeviceID: AudioObjectPropertyListenerBlock] = [:]
    private var volumeListenerBlocks: [AudioDeviceID: AudioObjectPropertyListenerBlock] = [:]
    private var outputMuteListenerBlocks: [AudioDeviceID: AudioObjectPropertyListenerBlock] = [:]
    private var inputMuteListenerBlocks: [AudioDeviceID: AudioObjectPropertyListenerBlock] = [:]

    private var processPollTimer: Timer?
    private var preferredSettleTasks: [Task<Void, Never>] = []
    private var tapRetryTask: Task<Void, Never>?
    private var appRefreshCoalesceTask: Task<Void, Never>?
    private var persistDebounceTask: Task<Void, Never>?
    private var transientCompactActivityTask: Task<Void, Never>?
    private var compactHUDFallbackTask: Task<Void, Never>?
    private var focusedAppVolumeRepeatTask: Task<Void, Never>?
    private var lastFocusedShortcutHostTriggerTime: CFAbsoluteTime = 0
    private var lastFocusedShortcutStepTime: CFAbsoluteTime = 0
    private var lastFocusedShortcutDirection: Bool = true
    private var lastFocusedHUDPresentTime: CFAbsoluteTime = 0
    private var lastFocusedHUDPID: pid_t = 0
    private var workspaceActivationObserver: NSObjectProtocol?
    private var activeAutoInputOverrideAppID: String? = nil
    private var preAppOverrideInputUID: String? = nil
    private var manualInputOverrideDuringCapture = false
    private var draggingDeviceUID: String? = nil
    private var visibleSurfaceCount: Int = 0
    private var visibleNotchSurfaceCount: Int = 0
    private var wasNotchSurfaceExpanded: Bool = false
    private var cancellables: Set<AnyCancellable> = []

    // Performance caches (avoid repeated IconServices / sysctl / realpath / NSWorkspace work on MainActor)
    private struct ProcessActivityEntry: Equatable {
        let objID: AudioObjectID
        let runningOut: Bool
        let runningIn: Bool
    }
    private var lastProcessActivityFingerprint: [ProcessActivityEntry] = []
    private var lastFingerprintFrontmostPID: pid_t = 0
    private var lastFingerprintInputRouteRevision: Int = -1
    private var inputRouteRevision: Int = 0
    private var cachedAppIcons: [String: NSImage] = [:]
    private var resolvedHostPIDCache: [pid_t: pid_t] = [:]
    private let fallbackAppIcon: NSImage = NSImage(systemSymbolName: "app.fill", accessibilityDescription: "App") ?? NSImage()

    // Preference keys inside Droppy's droplet-scoped preference domain
    private enum PrefKey {
        static let autoSwitch = "preferred.autoSwitch"
        static let outputPriority = "preferred.outputOrder"
        static let inputPriority = "preferred.inputOrder"
        static let outputNames = "preferred.outputNames"
        static let inputNames = "preferred.inputNames"
        static let globalMaster = "audio.globalMasterUID"
        static let boostMode = "audio.boostMode"
        static let appGains = "audio.appGains"
        static let appMutes = "audio.appMutes"
        static let appRoutes = "audio.appRoutes"
        static let appInputRoutes = "audio.appInputRoutes"
        static let appInputNames = "audio.appInputNames"
        static let appEQ = "audio.appEQ"
        static let masterEQ = "audio.masterEQ"
        static let defaultPreset = "audio.defaultEQPreset"
        static let softLimiter = "audio.softLimiter"
        static let focusedAppShortcutBoost = "audio.focusedAppShortcutBoost"
        static let liveActivityEnabled = "liveActivity.enabled"
        static let liveActivityStyle = "liveActivity.style"
        static let liveActivityPersistentMute = "liveActivity.persistentMute"
        static let sliderBarAnimationSpeed = "ui.sliderBarAnimationSpeed"
        static let waveformSensitivity = "eq.waveformSensitivity"
        static let equalizerMode = "eq.mode"
        static let equalizerAppearance = "eq.appearance"
    }

    public init() {}

    // MARK: - Lifecycle

    public func activate(host: DropletHost) {
        guard !isActivated else { return }
        self.host = host
        isActivated = true
        suppressHUD = true

        loadPreferences(from: host.preferences)
        refreshAllDevices(triggerPreferredSwitch: true)
        if autoSwitchPreferredDevices,
           let pinned = globalMasterDeviceUID,
           pinned == activeOutputUID {
            // Heal legacy builds that wrote the active device into globalMasterDeviceUID;
            // keeping it nil lets Global Master follow the active / preferred output automatically.
            globalMasterDeviceUID = nil
        }
        refreshAudioApps()
        installCoreAudioListeners()
        installWorkspaceActivationObserver()
        startProcessMonitorTimer()

        // Immediately refresh apps whenever the shelf or expanded surface opens,
        // and auto-close any open inline Equalizer ONLY when the notch transitions from open -> collapsed
        // (never when shelf.didChange fires from layout invalidation while Command Center is open).
        wasNotchSurfaceExpanded = host.shelf.isExpanded || host.notchSurface.expandedState.current != nil

        let handleNotchExpansionChange: () -> Void = { [weak self] in
            guard let self, let host = self.host else { return }
            let isNowOpen = host.shelf.isExpanded || host.notchSurface.expandedState.current != nil
            if isNowOpen {
                self.scheduleRefreshAudioApps(immediate: true)
            } else if self.wasNotchSurfaceExpanded {
                self.closeEqualizerIfOpen()
            }
            self.wasNotchSurfaceExpanded = isNowOpen
        }

        host.shelf.didChange
            .sink { _ in handleNotchExpansionChange() }
            .store(in: &cancellables)

        host.notchSurface.didChange
            .sink { _ in handleNotchExpansionChange() }
            .store(in: &cancellables)

        suppressHUD = false
        host.log.info("DropletAudioEngine activated (\(outputDevices.count) outputs, \(inputDevices.count) inputs, \(apps.count) audio apps)")
    }

    public func beginObservingSurface() {
        visibleSurfaceCount += 1
        scheduleRefreshAudioApps(immediate: true)
    }

    public func endObservingSurface() {
        visibleSurfaceCount = max(0, visibleSurfaceCount - 1)
    }

    public func beginObservingNotchSurface() {
        visibleNotchSurfaceCount += 1
        beginObservingSurface()
    }

    public func endObservingNotchSurface() {
        visibleNotchSurfaceCount = max(0, visibleNotchSurfaceCount - 1)
        endObservingSurface()
        if visibleNotchSurfaceCount == 0 {
            closeEqualizerIfOpen()
        }
    }

    public func closeEqualizerIfOpen() {
        if selectedEQTarget != nil {
            selectedEQTarget = nil
        }
    }

    #if DEBUG
    internal func injectSnapshotState(
        outputDevices: [DropletAudioDevice],
        activeOutputUID: String,
        apps: [DropletAudioApp]
    ) {
        self.outputDevices = outputDevices
        self.activeOutputUID = activeOutputUID
        self.apps = apps
    }
    #endif

    public func deactivate() {
        guard isActivated else { return }
        isActivated = false

        processPollTimer?.invalidate()
        processPollTimer = nil
        cancelPreferredDeviceSettleChecks()
        tapRetryTask?.cancel()
        tapRetryTask = nil
        appRefreshCoalesceTask?.cancel()
        appRefreshCoalesceTask = nil
        focusedAppVolumeRepeatTask?.cancel()
        focusedAppVolumeRepeatTask = nil
        clearTransientCompactActivity()
        flushPreferencesNow()
        if let observer = workspaceActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            workspaceActivationObserver = nil
        }
        cancellables.removeAll()
        cachedAppIcons.removeAll()
        resolvedHostPIDCache.removeAll()

        removeCoreAudioListeners()

        for tap in taps.values {
            tap.invalidate()
        }
        taps.removeAll()
        host = nil
    }

    // MARK: - Preview / Live Data Resolution

    /// Devices shown in UI: live devices, falling back to realistic demo fixtures ONLY in non-interactive previews.
    public func displayedDevices(for tab: ControlTab, isPreview: Bool) -> [DropletAudioDevice] {
        let live = tab == .output ? outputDevices : inputDevices
        if isPreview && live.isEmpty {
            return tab == .output ? Self.previewOutputDevices : Self.previewInputDevices
        }
        if isPreview && tab == .output && live.count == 1 {
            // Ensure preview shows both active + inactive device pill like the documentation
            return [live[0], Self.previewOutputDevices[1]]
        }
        return live
    }

    public func displayedActiveUID(for tab: ControlTab, isPreview: Bool) -> String {
        let active = tab == .output ? activeOutputUID : activeInputUID
        if !active.isEmpty { return active }
        if isPreview {
            return tab == .output ? Self.previewOutputDevices[0].uid : Self.previewInputDevices[0].uid
        }
        return ""
    }

    public func displayedApps(isPreview: Bool) -> [DropletAudioApp] {
        if !apps.isEmpty { return apps }
        if isPreview { return Self.previewApps }
        return []
    }

    public func displayedInputApps(isPreview: Bool) -> [DropletInputApp] {
        if !inputApps.isEmpty { return inputApps }
        if isPreview { return Self.previewInputApps }
        return []
    }

    public func assignableRunningAppsForInput() -> [DropletAssignableApp] {
        let existingIDs = Set(inputApps.map(\.persistenceID))
        let selfPID = getpid()
        var seen = Set<String>()
        var result: [DropletAssignableApp] = []
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  app.bundleURL?.pathExtension == "app",
                  app.processIdentifier != selfPID,
                  app.bundleIdentifier != "iordv.Droppy" else { continue }
            let name = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? "App"
            let persistenceID = app.bundleIdentifier ?? name
            guard !existingIDs.contains(persistenceID), seen.insert(persistenceID).inserted else { continue }
            result.append(
                DropletAssignableApp(
                    pid: app.processIdentifier,
                    persistenceID: persistenceID,
                    name: name,
                    bundleID: app.bundleIdentifier,
                    icon: fallbackAppIcon
                )
            )
        }
        result.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return result
    }

    public var savedOnlyInputAppRules: [(persistenceID: String, name: String, assignedUID: String)] {
        let liveIDs = Set(inputApps.map(\.persistenceID))
        return savedAppInputRoutes
            .filter { !liveIDs.contains($0.key) }
            .map { (persistenceID: $0.key, name: savedAppInputNames[$0.key] ?? $0.key, assignedUID: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public var resolvedGlobalMasterUID: String {
        if let uid = globalMasterDeviceUID, outputDevices.contains(where: { $0.uid == uid }) {
            return uid
        }
        return activeOutputUID.isEmpty ? (outputDevices.first?.uid ?? "") : activeOutputUID
    }

    public var resolvedGlobalMasterName: String {
        let uid = resolvedGlobalMasterUID
        return outputDevices.first(where: { $0.uid == uid })?.name
            ?? knownOutputNames[uid]
            ?? "System Default"
    }

    // MARK: - Device Actions

    public func selectOutputDevice(_ uid: String) {
        guard let device = outputDevices.first(where: { $0.uid == uid }) else { return }
        cancelPreferredDeviceSettleChecks()
        if setSystemDefaultDevice(device.deviceID, isInput: false) {
            activeOutputUID = uid
        } else {
            let liveID = readDefaultDeviceID(isInput: false)
            if let liveUID = outputDevices.first(where: { $0.deviceID == liveID })?.uid {
                activeOutputUID = liveUID
            }
        }
        if let activeDev = outputDevices.first(where: { $0.uid == activeOutputUID }) {
            isGlobalMuted = activeDev.isMuted
        }
        host?.feedback.play(.tick)
        if globalMasterDeviceUID == nil {
            rerouteGlobalMasterApps()
        }
    }

    public func selectInputDevice(_ uid: String) {
        guard let device = inputDevices.first(where: { $0.uid == uid }) else { return }
        cancelPreferredDeviceSettleChecks()
        if inputApps.contains(where: \.isCapturingInput) {
            manualInputOverrideDuringCapture = true
        }
        if setSystemDefaultDevice(device.deviceID, isInput: true) {
            activeInputUID = uid
        } else {
            let liveID = readDefaultDeviceID(isInput: true)
            if let liveUID = inputDevices.first(where: { $0.deviceID == liveID })?.uid {
                activeInputUID = liveUID
            }
        }
        if let activeDev = inputDevices.first(where: { $0.uid == activeInputUID }) {
            isMicMuted = activeDev.isMuted
        }
        host?.feedback.play(.tick)
    }

    public func setGlobalMaster(deviceUID: String) {
        guard outputDevices.contains(where: { $0.uid == deviceUID }) else { return }
        cancelPreferredDeviceSettleChecks()
        globalMasterDeviceUID = deviceUID
        let name = outputDevices.first(where: { $0.uid == deviceUID })?.name ?? deviceUID
        host?.feedback.play(.success)
        presentSharedAudioHUD(
            state: AudioHUDState(
                symbol: "globe",
                symbolColor: .white,
                compactTrailingText: "Global",
                compactTrailingColor: .white,
                expandedStateText: "Global Volume",
                expandedDeviceName: name,
                key: "global-\(deviceUID)"
            ),
            accessibilityLabel: "Global Volume set to \(name)"
        )
    }

    /// Real-time audio-only device volume update during active slider drag (zero `@Published` tree redraws).
    public func previewDeviceVolume(_ uid: String, isInput: Bool, to gain: Double) {
        let clamped = min(max(gain.isFinite ? gain : 0, 0.0), 2.0)
        draggingDeviceUID = uid
        if isInput {
            guard let dev = inputDevices.first(where: { $0.uid == uid }) else { return }
            let hardwareScalar = min(clamped, 1.0)
            setHardwareVolume(deviceID: dev.deviceID, isInput: true, scalar: Float32(hardwareScalar))
            let nextMuted = hardwareScalar <= 0.001
            if nextMuted != dev.isMuted {
                setHardwareMute(deviceID: dev.deviceID, isInput: true, muted: nextMuted)
            }
            return
        }

        guard let dev = outputDevices.first(where: { $0.uid == uid }) else { return }
        let hardwareScalar = min(clamped, 1.0)
        setHardwareVolume(deviceID: dev.deviceID, isInput: false, scalar: Float32(hardwareScalar))
        let nextMuted = clamped <= 0.001
        if nextMuted != dev.isMuted {
            setHardwareMute(deviceID: dev.deviceID, isInput: false, muted: nextMuted)
        }
        deviceBoostMultipliers[uid] = max(clamped, 1.0)
        for app in apps {
            let targetUID = app.routedDeviceUID ?? resolvedGlobalMasterUID
            if targetUID == uid {
                let tap = ensureTapIfNeeded(for: app)
                tap?.gain = Float(effectiveGain(for: app))
                if clamped > 0.001 && isGlobalMuted && (uid == resolvedGlobalMasterUID || uid == activeOutputUID) {
                    tap?.isMuted = app.isMuted
                }
            }
        }
    }

    public func setDeviceVolume(_ uid: String, isInput: Bool, to gain: Double) {
        if draggingDeviceUID == uid {
            draggingDeviceUID = nil
        }
        let clamped = min(max(gain.isFinite ? gain : 0, 0.0), 2.0)
        if isInput {
            guard let idx = inputDevices.firstIndex(where: { $0.uid == uid }) else { return }
            let hardwareScalar = min(clamped, 1.0)
            let nextMuted = hardwareScalar <= 0.001
            let wasMuted = inputDevices[idx].isMuted
            let isEdgeSnap = hardwareScalar == 0 || hardwareScalar == 1.0
            let needsMicUnmute = hardwareScalar > 0.001 && isMicMuted && uid == activeInputUID
            if !isEdgeSnap && !needsMicUnmute && abs(inputDevices[idx].volume - hardwareScalar) < 0.002 && wasMuted == nextMuted {
                return
            }
            inputDevices[idx].volume = hardwareScalar
            if wasMuted != nextMuted {
                inputDevices[idx].isMuted = nextMuted
                setHardwareMute(deviceID: inputDevices[idx].deviceID, isInput: true, muted: nextMuted)
            }
            if hardwareScalar > 0.001 && isMicMuted && uid == activeInputUID {
                isMicMuted = false
            }
            setHardwareVolume(deviceID: inputDevices[idx].deviceID, isInput: true, scalar: Float32(hardwareScalar))
            return
        }

        guard let idx = outputDevices.firstIndex(where: { $0.uid == uid }) else { return }
        let nextMuted = clamped <= 0.001
        let wasMuted = outputDevices[idx].isMuted
        let isEdgeSnap = clamped == 0 || abs(clamped - 1.0) < 0.001 || clamped == 2.0
        let needsGlobalUnmute = clamped > 0.001 && isGlobalMuted && (uid == resolvedGlobalMasterUID || uid == activeOutputUID)
        if !isEdgeSnap && !needsGlobalUnmute && abs(outputDevices[idx].volume - clamped) < 0.002 && wasMuted == nextMuted {
            return
        }
        outputDevices[idx].volume = clamped
        if wasMuted != nextMuted {
            outputDevices[idx].isMuted = nextMuted
            setHardwareMute(deviceID: outputDevices[idx].deviceID, isInput: false, muted: nextMuted)
        }
        if clamped > 0.001 && isGlobalMuted && (uid == resolvedGlobalMasterUID || uid == activeOutputUID) {
            isGlobalMuted = false
            for app in apps {
                taps[app.id]?.isMuted = app.isMuted
            }
        }

        let hardwareScalar = min(clamped, 1.0)
        setHardwareVolume(deviceID: outputDevices[idx].deviceID, isInput: false, scalar: Float32(hardwareScalar))

        // Track software boost portion (> 1.0) for taps targeting this device
        deviceBoostMultipliers[uid] = max(clamped, 1.0)
        syncTapGainsForDevice(uid)
    }

    public func toggleDeviceMute(_ uid: String, isInput: Bool) {
        if isInput {
            guard let idx = inputDevices.firstIndex(where: { $0.uid == uid }) else { return }
            let next = !inputDevices[idx].isMuted
            inputDevices[idx].isMuted = next
            setHardwareMute(deviceID: inputDevices[idx].deviceID, isInput: true, muted: next)
            if uid == activeInputUID {
                isMicMuted = next
            }
        } else {
            guard let idx = outputDevices.firstIndex(where: { $0.uid == uid }) else { return }
            let next = !outputDevices[idx].isMuted
            outputDevices[idx].isMuted = next
            setHardwareMute(deviceID: outputDevices[idx].deviceID, isInput: false, muted: next)
            if uid == resolvedGlobalMasterUID {
                isGlobalMuted = next
            }
        }
    }

    public func toggleGlobalMute() {
        setGlobalMute(!isGlobalMuted)
    }

    public func setGlobalMute(_ muted: Bool) {
        isGlobalMuted = muted

        let targetUIDs = Set([resolvedGlobalMasterUID, activeOutputUID].filter { !$0.isEmpty })
        for idx in outputDevices.indices where targetUIDs.contains(outputDevices[idx].uid) {
            outputDevices[idx].isMuted = muted
            setHardwareMute(deviceID: outputDevices[idx].deviceID, isInput: false, muted: muted)
        }

        // Mirror global mute onto active per-app taps so individually routed apps silence immediately too
        for app in apps {
            if let tap = taps[app.id] {
                tap.isMuted = muted || app.isMuted
            }
        }

        host?.feedback.play(.tick)
        presentAudioMuteHUD(muted: muted)
    }

    public func toggleMicMute() {
        setMicMute(!isMicMuted)
    }

    public func setMicMute(_ muted: Bool) {
        isMicMuted = muted

        let targetUID = activeInputUID.isEmpty ? (inputDevices.first?.uid ?? "") : activeInputUID
        if let idx = inputDevices.firstIndex(where: { $0.uid == targetUID }) {
            inputDevices[idx].isMuted = muted
            setHardwareMute(deviceID: inputDevices[idx].deviceID, isInput: true, muted: muted)
        }

        host?.feedback.play(.tick)
        presentMicMuteHUD(muted: muted)
    }

    /// Preview any Live Activity state directly in the notch from the custom Live Activity Settings page.
    public func previewLiveActivityHUD(_ kind: LiveActivityPreviewKind) {
        let wasSuppressed = suppressHUD
        suppressHUD = false
        defer { suppressHUD = wasSuppressed }

        switch kind {
        case .audioMuted:
            presentAudioMuteHUD(muted: true, forcePresent: true)
        case .audioUnmuted:
            presentAudioMuteHUD(muted: false, forcePresent: true)
        case .micMuted:
            presentMicMuteHUD(muted: true, forcePresent: true)
        case .micUnmuted:
            presentMicMuteHUD(muted: false, forcePresent: true)
        case .boostOn:
            presentBoostHUD(enabled: true, forcePresent: true)
        case .boostOff:
            presentBoostHUD(enabled: false, forcePresent: true)
        }
    }

    /// Ensures live CoreAudio process tap(s) are active for `target` so real-time FFT waveform data flows.
    public func ensureSpectrumTaps(for target: EQTarget) {
        switch target {
        case .master:
            for app in apps {
                _ = ensureTapIfNeeded(for: app, forceForSpectrum: true)
            }
        case .app(let pid):
            ensureSpectrumTap(for: pid)
        }
    }

    /// Ensures a live CoreAudio process tap is active for `pid` so real-time FFT waveform data flows.
    public func ensureSpectrumTap(for pid: pid_t) {
        guard let app = apps.first(where: { $0.id == pid }) else { return }
        _ = ensureTapIfNeeded(for: app, forceForSpectrum: true)
    }

    /// Copies the current waveform sensitivity settings JSON to the system clipboard.
    public func copyWaveformSensitivityToClipboard() {
        let text = waveformSensitivity.formattedSummaryForClipboard()
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        host?.feedback.play(.success)
    }

    /// Parses and applies waveform settings from the system clipboard. Returns `false` if unrecognised.
    @discardableResult
    public func pasteWaveformSensitivityFromClipboard() -> Bool {
        guard let text = NSPasteboard.general.string(forType: .string),
              let parsed = DropletWaveformSensitivityConfig.parseFromClipboard(text) else {
            host?.feedback.play(.failure)
            return false
        }
        waveformSensitivity = parsed
        host?.feedback.play(.success)
        return true
    }

    /// Resets waveform sensitivity and low/low-mid noise back to defaults (`0.70x` / `55%`).
    public func resetWaveformSensitivity() {
        waveformSensitivity = .default
        host?.feedback.play(.tick)
    }

    private func syncWaveformSensitivityToTaps() {
        for tap in taps.values {
            tap.updateWaveformSensitivity(waveformSensitivity)
        }
    }

    /// Diagnostics helper for MCP live inspection of tap & FFT health.
    public func tapDiagnostics(for pid: pid_t) -> (active: Bool, peak: Double, maxBar: Double) {
        guard let tap = taps[pid] else { return (false, 0, 0) }
        let bars = tap.liveSpectrumSnapshot()
        return (true, Double(tap.peakLevel), bars.max() ?? 0)
    }

    /// Lock-free 60fps spectrum read for `InlineThreeBandEqualizerView` (Master or per-app).
    public func liveSpectrumValues(for target: EQTarget, isPreview: Bool) -> [Double] {
        switch target {
        case .master:
            return liveMasterSpectrumValues(isPreview: isPreview)
        case .app(let pid):
            return liveSpectrumValues(for: pid, isPreview: isPreview)
        }
    }

    /// Lock-free 60fps combined spectrum read across all active non-muted audio apps for Master EQ.
    public func liveMasterSpectrumValues(isPreview: Bool) -> [Double] {
        if isPreview {
            return DropletThreeBandEQ.defaultSpectrum
        }
        guard !isGlobalMuted else {
            return DropletThreeBandEQ.idleSpectrum
        }
        var combined = [Double](repeating: 0.0, count: DropletThreeBandEQ.spectrumBarCount)
        var anyActive = false
        for app in apps where !app.isMuted {
            guard let tap = taps[app.id] else { continue }
            let bars = tap.liveSpectrumSnapshot()
            let count = min(bars.count, combined.count)
            for i in 0..<count {
                if bars[i] > combined[i] {
                    combined[i] = bars[i]
                    anyActive = true
                }
            }
        }
        return anyActive ? combined : DropletThreeBandEQ.idleSpectrum
    }

    /// Lock-free 60fps spectrum read for a single tapped app — never triggers `objectWillChange`.
    public func liveSpectrumValues(for pid: pid_t, isPreview: Bool) -> [Double] {
        if isPreview {
            return DropletThreeBandEQ.defaultSpectrum
        }
        guard !isGlobalMuted else {
            return DropletThreeBandEQ.idleSpectrum
        }
        if let app = apps.first(where: { $0.id == pid }), app.isMuted {
            return DropletThreeBandEQ.idleSpectrum
        }
        guard let tap = taps[pid] else {
            return DropletThreeBandEQ.idleSpectrum
        }
        return tap.liveSpectrumSnapshot()
    }

    /// Effective EQ applied to `app` (Master EQ summed with per-app EQ in the active mode).
    private func effectiveEQ(for app: DropletAudioApp, masterOverride: DropletThreeBandEQ? = nil) -> DropletThreeBandEQ {
        (masterOverride ?? masterEQ).combined(with: app.eq, mode: equalizerMode)
    }

    private func needsLiveSpectrum(for pid: pid_t) -> Bool {
        if previewSpectrumAppID == pid { return true }
        guard equalizerAppearance == .liveWaveform else { return false }
        return selectedEQTarget == .master || selectedEQAppID == pid
    }

    private func syncAllTapEQs() {
        for app in apps {
            let tap = ensureTapIfNeeded(for: app, forceForSpectrum: needsLiveSpectrum(for: app.id))
            tap?.updateEQ(effectiveEQ(for: app), mode: equalizerMode)
        }
    }

    /// Real-time audio-only Master EQ update during active drag across ALL audio apps (zero `@Published` churn).
    public func previewMasterEQ(_ eq: DropletThreeBandEQ) {
        let mode = equalizerMode
        for app in apps {
            let tap = ensureTapIfNeeded(for: app, forceForSpectrum: needsLiveSpectrum(for: app.id) || !eq.isFlat(for: mode))
            tap?.updateEQ(effectiveEQ(for: app, masterOverride: eq), mode: mode)
        }
    }

    /// Commits Master EQ and applies it globally across all active audio apps immediately.
    public func setMasterEQ(_ eq: DropletThreeBandEQ) {
        let mode = equalizerMode
        if masterEQ.isApproximatelyEqual(to: eq, for: mode) && masterEQ.isFlat == eq.isFlat {
            return
        }
        masterEQ = eq
        for app in apps {
            let tap = ensureTapIfNeeded(for: app, forceForSpectrum: needsLiveSpectrum(for: app.id))
            tap?.updateEQ(effectiveEQ(for: app), mode: mode)
        }
        persistPreferences()
    }

    public func resetMasterEQ() {
        setMasterEQ(.flat)
    }

    // MARK: - Per-App Audio Actions

    /// Real-time audio-only per-app gain update during active slider drag (zero `@Published` tree redraws).
    public func previewAppVolume(pid: pid_t, gain: Double) {
        let clamped = min(max(gain.isFinite ? gain : 1.0, 0.0), 2.0)
        guard let app = apps.first(where: { $0.id == pid }) else { return }
        var transient = app
        transient.gain = clamped
        if clamped > 0.001 && transient.isMuted {
            transient.isMuted = false
        }
        let tap = ensureTapIfNeeded(for: transient)
        tap?.gain = Float(effectiveGain(for: transient))
        tap?.isMuted = isGlobalMuted || transient.isMuted
    }

    /// Real-time audio-only per-app EQ update during active EQ handle drag (zero `@Published` tree redraws).
    public func previewAppEQ(pid: pid_t, eq: DropletThreeBandEQ) {
        guard let app = apps.first(where: { $0.id == pid }) else { return }
        let mode = equalizerMode
        var transient = app
        transient.eq = eq
        let tap = ensureTapIfNeeded(for: transient, forceForSpectrum: needsLiveSpectrum(for: pid) || !eq.isFlat(for: mode))
        tap?.updateEQ(effectiveEQ(for: transient), mode: mode)
    }

    public func setAppVolume(pid: pid_t, gain: Double) {
        let clamped = min(max(gain.isFinite ? gain : 1.0, 0.0), 2.0)
        guard let idx = apps.firstIndex(where: { $0.id == pid }) else { return }
        let isEdgeSnap = clamped == 0 || abs(clamped - 1.0) < 0.001 || clamped == 2.0
        if !isEdgeSnap && abs(apps[idx].gain - clamped) < 0.002 && !apps[idx].isMuted {
            return
        }
        apps[idx].gain = clamped
        if clamped > 0.001 && apps[idx].isMuted {
            apps[idx].isMuted = false
        }
        savedAppGains[apps[idx].persistenceID] = clamped
        savedAppMutes[apps[idx].persistenceID] = apps[idx].isMuted

        let tap = ensureTapIfNeeded(for: apps[idx])
        tap?.gain = Float(effectiveGain(for: apps[idx]))
        tap?.isMuted = isGlobalMuted || apps[idx].isMuted
        persistPreferences()
    }

    public func toggleAppMute(pid: pid_t) {
        guard let idx = apps.firstIndex(where: { $0.id == pid }) else { return }
        apps[idx].isMuted.toggle()
        savedAppMutes[apps[idx].persistenceID] = apps[idx].isMuted
        let tap = ensureTapIfNeeded(for: apps[idx])
        tap?.isMuted = isGlobalMuted || apps[idx].isMuted
        persistPreferences()
    }

    /// Default macOS volume increment: 1/16th (6.25%, one segment on the 16-segment volume slider).
    public static let macVolumeStep: Double = 1.0 / 16.0

    /// Handles Increase/Decrease Focused App Volume shortcuts with dual click/hold ergonomics:
    /// - **Rapid clicking (tap-tap-tap)**: every release → re-press fires a `6.25%` step immediately
    ///   with zero pause (even faster than host shortcut debounce).
    /// - **Press & hold**: fires 1 step immediately, waits through a short initial pause (`360ms`)
    ///   so volumes never spiral out of control, then repeats smoothly (`70ms` per segment) while held
    ///   with a brief detent at `100%` before crossing into Boost.
    public func handleFocusedAppVolumeShortcut(shortcutID: String, isIncrease: Bool) {
        let now = CFAbsoluteTimeGetCurrent()
        lastFocusedShortcutHostTriggerTime = now

        // Deduplicate if our rapid-click rising-edge watcher already fired this exact press < 45ms ago
        let alreadyHandledByEdgeWatcher = (isIncrease == lastFocusedShortcutDirection)
            && (now - lastFocusedShortcutStepTime) < 0.045
        if !alreadyHandledByEdgeWatcher {
            let step = isIncrease ? Self.macVolumeStep : -Self.macVolumeStep
            let result = adjustFocusedAppVolumeDetailed(delta: step)
            lastFocusedShortcutStepTime = now
            lastFocusedShortcutDirection = isIncrease
            guard result.matchedApp else { return }
        }

        startFocusedAppShortcutWatcher(activeShortcutID: shortcutID, isIncrease: isIncrease)
    }

    private func startFocusedAppShortcutWatcher(activeShortcutID: String, isIncrease: Bool) {
        focusedAppVolumeRepeatTask?.cancel()
        focusedAppVolumeRepeatTask = nil

        let incShortcut = host?.shortcuts.currentShortcut(id: "increase-focused-app-volume")
        let decShortcut = host?.shortcuts.currentShortcut(id: "decrease-focused-app-volume")
        guard incShortcut != nil || decShortcut != nil else { return }

        let relevantMods: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

        func isBindingHeld(_ shortcut: DropletKeyboardShortcut?) -> Bool {
            guard let shortcut else { return false }
            guard CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(shortcut.keyCode)) else {
                return false
            }
            let required = NSEvent.ModifierFlags(rawValue: shortcut.modifiers).intersection(relevantMods)
            let current = NSEvent.modifierFlags.intersection(relevantMods)
            return current.contains(required)
        }

        let startTime = CFAbsoluteTimeGetCurrent()
        let initialIncHeld = isIncrease && isBindingHeld(incShortcut)
        let initialDecHeld = !isIncrease && isBindingHeld(decShortcut)

        focusedAppVolumeRepeatTask = Task { @MainActor [weak self] in
            var incWasHeld = initialIncHeld
            var decWasHeld = initialDecHeld
            var activeHoldIsIncrease: Bool? = initialIncHeld ? true : (initialDecHeld ? false : nil)
            var holdStartTime: CFAbsoluteTime = startTime
            var lastRepeatTime: CFAbsoluteTime = startTime
            var lastActivityTime: CFAbsoluteTime = startTime
            var holdStepCount = 0
            var hundredDetentUntil: CFAbsoluteTime = 0

            // Stay alive briefly (up to 1.6s after last activity) at ~60Hz to catch rapid clicks
            // cleanly with zero pause AND handle smooth hold-to-repeat after the initial pause.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 16_000_000)
                guard !Task.isCancelled, let self, self.isActivated else { return }

                let now = CFAbsoluteTimeGetCurrent()
                let incHeld = isBindingHeld(incShortcut)
                let decHeld = isBindingHeld(decShortcut)

                // 1. Detect fresh click (rising edge: released -> pressed again) -> instant step, ZERO pause!
                let incRisingEdge = incHeld && !incWasHeld
                let decRisingEdge = decHeld && !decWasHeld

                if incRisingEdge || decRisingEdge {
                    let edgeIsIncrease = incRisingEdge
                    let edgeTime = now
                    // Yield 12ms so if Droppy's host shortcut callback already delivers this press,
                    // we avoid double-stepping while remaining completely imperceptible (<1 frame).
                    try? await Task.sleep(nanoseconds: 12_000_000)
                    guard !Task.isCancelled, self.isActivated else { return }

                    let afterWait = CFAbsoluteTimeGetCurrent()
                    let hostAlreadyFired = self.lastFocusedShortcutHostTriggerTime >= (edgeTime - 0.020)
                    if !hostAlreadyFired {
                        let step = edgeIsIncrease ? Self.macVolumeStep : -Self.macVolumeStep
                        _ = self.adjustFocusedAppVolumeDetailed(delta: step)
                        self.lastFocusedShortcutStepTime = afterWait
                        self.lastFocusedShortcutDirection = edgeIsIncrease
                    }

                    incWasHeld = isBindingHeld(incShortcut)
                    decWasHeld = isBindingHeld(decShortcut)
                    activeHoldIsIncrease = edgeIsIncrease
                    holdStartTime = afterWait
                    lastRepeatTime = afterWait
                    lastActivityTime = afterWait
                    holdStepCount = 0
                    hundredDetentUntil = 0
                    continue
                }

                // 2. Detect release -> stop holding immediately, keep watcher warm briefly for rapid taps
                if !incHeld && !decHeld {
                    incWasHeld = false
                    decWasHeld = false
                    activeHoldIsIncrease = nil
                    holdStepCount = 0
                    hundredDetentUntil = 0
                    if now - lastActivityTime >= 1.5 {
                        return
                    }
                    continue
                }

                incWasHeld = incHeld
                decWasHeld = decHeld

                // 3. Key is continuously held -> honor the 360ms initial pause, then repeat every 70ms
                let holdIsIncrease = activeHoldIsIncrease ?? incHeld
                let heldDuration = now - holdStartTime
                guard heldDuration >= 0.36 else { continue }
                guard now >= hundredDetentUntil else { continue }
                guard now - lastRepeatTime >= 0.070 else { continue }
                guard holdStepCount < 40 else { return } // safety ceiling

                let step = holdIsIncrease ? Self.macVolumeStep : -Self.macVolumeStep
                let result = self.adjustFocusedAppVolumeDetailed(delta: step)
                self.lastFocusedShortcutStepTime = now
                self.lastFocusedShortcutDirection = holdIsIncrease
                lastRepeatTime = now
                lastActivityTime = now
                holdStepCount += 1

                if !result.matchedApp || result.reachedLimit {
                    activeHoldIsIncrease = nil
                    // Wait until released rather than spinning at the boundary
                    hundredDetentUntil = now + 10.0
                    continue
                }

                // Brief tactile detent at 100% while HOLDING Increase before crossing into Boost
                if holdIsIncrease && result.justReachedHundred && self.allowBoostOnFocusedAppVolumeShortcut && !self.isBoostMode {
                    hundredDetentUntil = now + 0.28
                }
            }
        }
    }

    private struct FocusedAppAdjustResult {
        let matchedApp: Bool
        let justReachedHundred: Bool
        let reachedLimit: Bool
    }

    /// Adjusts the volume of the currently focused (frontmost) audio-producing application.
    /// - Increasing (`delta > 0`): steps by `6.25%` (1/16 segment), stops cleanly at 100% first;
    ///   if already at 100% (or above) and `allowBoostOnFocusedAppVolumeShortcut` is enabled,
    ///   automatically enables 200% Boost Mode and continues up to 200%.
    /// - Decreasing (`delta < 0`): lowers volume by `6.25%` down to 0% without ever disabling Boost Mode.
    @discardableResult
    public func adjustFocusedAppVolume(delta: Double) -> Bool {
        adjustFocusedAppVolumeDetailed(delta: delta).matchedApp
    }

    private func adjustFocusedAppVolumeDetailed(delta: Double) -> FocusedAppAdjustResult {
        guard delta.isFinite, delta != 0 else {
            return FocusedAppAdjustResult(matchedApp: false, justReachedHundred: false, reachedLimit: true)
        }

        guard let frontmost = NSWorkspace.shared.frontmostApplication else {
            host?.feedback.play(.failure)
            return FocusedAppAdjustResult(matchedApp: false, justReachedHundred: false, reachedLimit: true)
        }

        func findFocusedAudioApp() -> DropletAudioApp? {
            if let byPID = apps.first(where: { $0.id == frontmost.processIdentifier }) {
                return byPID
            }
            if let bid = frontmost.bundleIdentifier, !bid.isEmpty,
               let byBundle = apps.first(where: { $0.bundleID == bid || $0.persistenceID == bid }) {
                return byBundle
            }
            if let locName = frontmost.localizedName, !locName.isEmpty,
               let byName = apps.first(where: { $0.name.localizedCaseInsensitiveCompare(locName) == .orderedSame }) {
                return byName
            }
            return nil
        }

        var targetApp = findFocusedAudioApp()
        if targetApp == nil {
            refreshAudioApps(force: true)
            targetApp = findFocusedAudioApp()
        }

        guard let app = targetApp else {
            host?.feedback.play(.failure)
            return FocusedAppAdjustResult(matchedApp: false, justReachedHundred: false, reachedLimit: true)
        }

        let rawCurrent = app.isMuted ? 0.0 : app.gain
        // Snap nearly-exact 1/16 segment positions so repeated 6.25% steps never accumulate drift
        let nearestSegment = (rawCurrent / Self.macVolumeStep).rounded() * Self.macVolumeStep
        let currentGain = abs(rawCurrent - nearestSegment) < 0.002 ? nearestSegment : rawCurrent

        let nextGain: Double
        var justReachedHundred = false
        var reachedLimit = false

        if delta > 0 {
            if currentGain >= 0.998 {
                if allowBoostOnFocusedAppVolumeShortcut {
                    if !isBoostMode {
                        suppressNextBoostHUD = true
                        isBoostMode = true
                    }
                    nextGain = min(currentGain + delta, DropletBoostScaler.boostMax)
                    reachedLimit = nextGain >= DropletBoostScaler.boostMax - 0.001
                } else {
                    // Boost via shortcut disabled: keep capped at 100% (or current gain if already manually boosted)
                    nextGain = max(currentGain, DropletBoostScaler.standardMax)
                    reachedLimit = true
                }
            } else {
                let rawNext = currentGain + delta
                if rawNext >= 0.998 {
                    nextGain = 1.0
                    justReachedHundred = true
                    reachedLimit = !allowBoostOnFocusedAppVolumeShortcut
                } else {
                    nextGain = rawNext
                }
            }
        } else {
            // Never disable Boost Mode when decreasing volume
            let rawNext = currentGain + delta
            if rawNext <= 0.002 {
                nextGain = 0.0
                reachedLimit = true
            } else {
                nextGain = rawNext
            }
        }

        // Preserve exact 1/16th (6.25%) precision without truncating to whole percents
        let snappedNext = (nextGain / Self.macVolumeStep).rounded() * Self.macVolumeStep
        let finalGain = abs(nextGain - snappedNext) < 0.002
            ? min(max(snappedNext, 0.0), DropletBoostScaler.boostMax)
            : min(max(nextGain, 0.0), DropletBoostScaler.boostMax)

        setAppVolume(pid: app.id, gain: finalGain)

        if finalGain <= 0.001,
           let idx = apps.firstIndex(where: { $0.id == app.id }),
           !apps[idx].isMuted {
            apps[idx].isMuted = true
            savedAppMutes[apps[idx].persistenceID] = true
            taps[app.id]?.isMuted = true
            persistPreferences()
        }

        host?.feedback.play(.tick)
        presentFocusedAppVolumeHUD(app: app, gain: finalGain)
        return FocusedAppAdjustResult(
            matchedApp: true,
            justReachedHundred: justReachedHundred,
            reachedLimit: reachedLimit
        )
    }

    /// Updates the focused app's volume when scrubbing directly on the segmented volume HUD slider.
    public func setFocusedAppVolumeFromHUD(pid: pid_t, gain: Double) {
        let clamped = min(max(gain.isFinite ? gain : 0, 0.0), isBoostMode ? DropletBoostScaler.boostMax : DropletBoostScaler.standardMax)
        let roundedGain = (clamped * 100.0).rounded() / 100.0
        setAppVolume(pid: pid, gain: roundedGain)
        if roundedGain <= 0.001,
           let idx = apps.firstIndex(where: { $0.id == pid }),
           !apps[idx].isMuted {
            apps[idx].isMuted = true
            savedAppMutes[apps[idx].persistenceID] = true
            taps[pid]?.isMuted = true
            persistPreferences()
        }
        if let app = apps.first(where: { $0.id == pid }) {
            focusedAppHUDState = FocusedAppVolumeHUDState(
                appPID: app.id,
                appName: app.name,
                appIcon: app.icon,
                gain: roundedGain,
                isBoostMode: isBoostMode
            )
        }
    }

    public func setAppRoute(pid: pid_t, deviceUID: String?) {
        guard let idx = apps.firstIndex(where: { $0.id == pid }) else { return }
        apps[idx].routedDeviceUID = deviceUID
        if let deviceUID {
            savedAppRoutes[apps[idx].persistenceID] = deviceUID
        } else {
            savedAppRoutes.removeValue(forKey: apps[idx].persistenceID)
        }

        let targetUID = deviceUID ?? resolvedGlobalMasterUID
        if !targetUID.isEmpty {
            if let existing = taps[pid] {
                try? existing.switchDevice(to: targetUID)
                existing.gain = Float(effectiveGain(for: apps[idx]))
            } else {
                _ = ensureTapIfNeeded(for: apps[idx])
            }
        }
        persistPreferences()
        host?.feedback.play(.tick)
    }

    public func setAppEQ(pid: pid_t, eq: DropletThreeBandEQ) {
        guard let idx = apps.firstIndex(where: { $0.id == pid }) else { return }
        let mode = equalizerMode
        if apps[idx].eq.isApproximatelyEqual(to: eq, for: mode) && apps[idx].eq.isFlat == eq.isFlat {
            return
        }
        apps[idx].eq = eq
        savedAppEQ[apps[idx].persistenceID] = eq

        let tap = ensureTapIfNeeded(for: apps[idx], forceForSpectrum: needsLiveSpectrum(for: pid))
        tap?.updateEQ(effectiveEQ(for: apps[idx]), mode: mode)
        persistPreferences()
    }

    public func resetAppEQ(pid: pid_t) {
        setAppEQ(pid: pid, eq: .flat)
    }

    public func applyDefaultPresetToAllApps(_ preset: EQPreset) {
        defaultEQPreset = preset
        let eq = preset.eq
        let mode = equalizerMode
        for i in apps.indices {
            apps[i].eq = eq
            savedAppEQ[apps[i].persistenceID] = eq
            let tap = ensureTapIfNeeded(for: apps[i], forceForSpectrum: needsLiveSpectrum(for: apps[i].id))
            tap?.updateEQ(effectiveEQ(for: apps[i]), mode: mode)
        }
        persistPreferences()
    }

    public func resetAllAppRoutesToGlobal() {
        savedAppRoutes.removeAll()
        for i in apps.indices {
            apps[i].routedDeviceUID = nil
            let targetUID = resolvedGlobalMasterUID
            if !targetUID.isEmpty, let tap = taps[apps[i].id] {
                try? tap.switchDevice(to: targetUID)
            }
        }
        persistPreferences()
    }

    // MARK: - Per-App Microphone Input Assignment & Auto-Switching

    public func setAppInputRoute(persistenceID: String, appName: String? = nil, deviceUID: String?) {
        if let deviceUID, !deviceUID.isEmpty {
            savedAppInputRoutes[persistenceID] = deviceUID
            if let appName, !appName.isEmpty {
                savedAppInputNames[persistenceID] = appName
            } else if let liveName = inputApps.first(where: { $0.persistenceID == persistenceID })?.name {
                savedAppInputNames[persistenceID] = liveName
            }
            if let dev = inputDevices.first(where: { $0.uid == deviceUID }) {
                knownInputNames[deviceUID] = dev.name
            }
        } else {
            savedAppInputRoutes.removeValue(forKey: persistenceID)
            savedAppInputNames.removeValue(forKey: persistenceID)
        }

        manualInputOverrideDuringCapture = false
        inputRouteRevision &+= 1
        persistPreferences()
        refreshAudioApps(force: true)
        evaluatePerAppInputRouting(forceSwitchForAppID: persistenceID)
        host?.feedback.play(.tick)
    }

    public func resetAllAppInputRoutesToDefault() {
        savedAppInputRoutes.removeAll()
        savedAppInputNames.removeAll()
        manualInputOverrideDuringCapture = false
        inputRouteRevision &+= 1
        persistPreferences()
        refreshAudioApps(force: true)
        evaluatePerAppInputRouting()
        host?.feedback.play(.tick)
    }

    public func inputIndicator(for app: DropletInputApp) -> DropletAppInputIndicator {
        guard let assignedUID = app.assignedInputUID else {
            return .defaultMic
        }
        if let dev = inputDevices.first(where: { $0.uid == assignedUID })
            ?? Self.previewInputDevices.first(where: { $0.uid == assignedUID }) {
            return dev.isBuiltIn ? .builtInMic : .externalMic
        }
        let name = (knownInputNames[assignedUID] ?? "").lowercased()
        if name.contains("macbook") || name.contains("built-in") {
            return .builtInMic
        }
        return .externalMic
    }

    public func inputDeviceDisplayName(for uid: String?) -> String {
        guard let uid, !uid.isEmpty else { return "Default" }
        return inputDevices.first(where: { $0.uid == uid })?.name
            ?? knownInputNames[uid]
            ?? Self.previewInputDevices.first(where: { $0.uid == uid })?.name
            ?? uid
    }

    private func resolveActivePerAppInputWinner(preferredAppID: String? = nil) -> (app: DropletInputApp, device: DropletAudioDevice)? {
        let capturingWithDevice: [(app: DropletInputApp, device: DropletAudioDevice)] = inputApps.compactMap { app in
            guard app.isCapturingInput,
                  let assignedUID = app.assignedInputUID,
                  let device = inputDevices.first(where: { $0.uid == assignedUID && isDeviceAlive($0.deviceID) }) else {
                return nil
            }
            return (app, device)
        }
        guard !capturingWithDevice.isEmpty else { return nil }

        if let preferredAppID,
           let match = capturingWithDevice.first(where: { $0.app.persistenceID == preferredAppID }) {
            return match
        }
        if let frontmost = capturingWithDevice.first(where: { $0.app.isFrontmost }) {
            return frontmost
        }
        if let currentID = activeAutoInputOverrideAppID,
           let stillActive = capturingWithDevice.first(where: { $0.app.persistenceID == currentID }) {
            return stillActive
        }
        return capturingWithDevice.first
    }

    private func evaluatePerAppInputRouting(forceSwitchForAppID: String? = nil) {
        let anyCapturing = inputApps.contains(where: \.isCapturingInput)
        if !anyCapturing {
            manualInputOverrideDuringCapture = false
        }

        if let winner = resolveActivePerAppInputWinner(preferredAppID: forceSwitchForAppID) {
            if manualInputOverrideDuringCapture && forceSwitchForAppID == nil {
                return
            }
            if activeAutoInputOverrideAppID == nil {
                preAppOverrideInputUID = activeInputUID
            }
            activeAutoInputOverrideAppID = winner.app.persistenceID
            let liveDefaultID = readDefaultDeviceID(isInput: true)
            if liveDefaultID != winner.device.deviceID || activeInputUID != winner.device.uid {
                isApplyingPreferredSwitch = true
                defer { isApplyingPreferredSwitch = false }
                if setSystemDefaultDevice(winner.device.deviceID, isInput: true) {
                    activeInputUID = winner.device.uid
                    isMicMuted = winner.device.isMuted
                    host?.log.info("Per-app mic switched to \(winner.device.name) for \(winner.app.name)")
                }
            }
            return
        }

        // No capturing app requires an assigned mic anymore — restore preferred or previous default mic.
        guard activeAutoInputOverrideAppID != nil else { return }
        activeAutoInputOverrideAppID = nil
        let restoreUID = preAppOverrideInputUID
        preAppOverrideInputUID = nil

        if autoSwitchPreferredDevices {
            applyPreferredInputPriorityNow()
        } else if let restoreUID,
                  let dev = inputDevices.first(where: { $0.uid == restoreUID && isDeviceAlive($0.deviceID) }) {
            let liveDefaultID = readDefaultDeviceID(isInput: true)
            if liveDefaultID != dev.deviceID {
                isApplyingPreferredSwitch = true
                defer { isApplyingPreferredSwitch = false }
                if setSystemDefaultDevice(dev.deviceID, isInput: true) {
                    activeInputUID = dev.uid
                    isMicMuted = dev.isMuted
                    host?.log.info("Restored default mic to \(dev.name)")
                }
            }
        }
    }

    public func outputIndicator(for app: DropletAudioApp) -> DropletAppOutputIndicator {
        guard let routedUID = app.routedDeviceUID else {
            return .globalMaster
        }
        if let dev = outputDevices.first(where: { $0.uid == routedUID }) {
            return (dev.isBuiltIn && !dev.isHeadphones) ? .builtInSpeaker : .externalDevice
        }
        // Fallback check on remembered name
        let name = (knownOutputNames[routedUID] ?? "").lowercased()
        if name.contains("macbook") || name.contains("built-in") {
            return .builtInSpeaker
        }
        return .externalDevice
    }

    // MARK: - Preferred Devices Management (Settings Only)

    public var outputPriorityEntries: [DropletPreferredDeviceEntry] {
        DropletPreferredDeviceResolver.buildEntries(
            priorityOrder: outputPriorityOrder,
            connectedDevices: outputDevices,
            rememberedNames: knownOutputNames,
            defaultUID: activeOutputUID
        )
    }

    public var inputPriorityEntries: [DropletPreferredDeviceEntry] {
        DropletPreferredDeviceResolver.buildEntries(
            priorityOrder: inputPriorityOrder,
            connectedDevices: inputDevices,
            rememberedNames: knownInputNames,
            defaultUID: activeInputUID
        )
    }

    public var availableOutputsToAdd: [DropletAudioDevice] {
        let existing = Set(outputPriorityOrder)
        return outputDevices.filter { !existing.contains($0.uid) }
    }

    public var availableInputsToAdd: [DropletAudioDevice] {
        let existing = Set(inputPriorityOrder)
        return inputDevices.filter { !existing.contains($0.uid) }
    }

    public func addOutputToPriority(_ uid: String) {
        guard !outputPriorityOrder.contains(uid) else { return }
        if let dev = outputDevices.first(where: { $0.uid == uid }) {
            knownOutputNames[uid] = dev.name
        }
        outputPriorityOrder.append(uid)
        if autoSwitchPreferredDevices {
            applyPreferredOutputPriorityNow()
        }
    }

    public func addInputToPriority(_ uid: String) {
        guard !inputPriorityOrder.contains(uid) else { return }
        if let dev = inputDevices.first(where: { $0.uid == uid }) {
            knownInputNames[uid] = dev.name
        }
        inputPriorityOrder.append(uid)
        if autoSwitchPreferredDevices {
            applyPreferredInputPriorityNow()
        }
    }

    public func moveOutputPriorityUp(_ uid: String) {
        outputPriorityOrder = DropletPreferredDeviceResolver.moveUp(uid, in: outputPriorityOrder)
        if autoSwitchPreferredDevices { applyPreferredOutputPriorityNow() }
    }

    public func moveOutputPriorityDown(_ uid: String) {
        outputPriorityOrder = DropletPreferredDeviceResolver.moveDown(uid, in: outputPriorityOrder)
        if autoSwitchPreferredDevices { applyPreferredOutputPriorityNow() }
    }

    public func reorderOutputPriority(moving draggedUID: String, before targetUID: String) {
        guard draggedUID != targetUID,
              let fromIdx = outputPriorityOrder.firstIndex(of: draggedUID),
              let toIdx = outputPriorityOrder.firstIndex(of: targetUID) else { return }
        var next = outputPriorityOrder
        let item = next.remove(at: fromIdx)
        next.insert(item, at: toIdx)
        outputPriorityOrder = next
        if autoSwitchPreferredDevices { applyPreferredOutputPriorityNow() }
    }

    public func removeOutputFromPriority(_ uid: String) {
        outputPriorityOrder.removeAll { $0 == uid }
        if autoSwitchPreferredDevices { applyPreferredOutputPriorityNow() }
    }

    public func moveInputPriorityUp(_ uid: String) {
        inputPriorityOrder = DropletPreferredDeviceResolver.moveUp(uid, in: inputPriorityOrder)
        if autoSwitchPreferredDevices { applyPreferredInputPriorityNow() }
    }

    public func moveInputPriorityDown(_ uid: String) {
        inputPriorityOrder = DropletPreferredDeviceResolver.moveDown(uid, in: inputPriorityOrder)
        if autoSwitchPreferredDevices { applyPreferredInputPriorityNow() }
    }

    public func reorderInputPriority(moving draggedUID: String, before targetUID: String) {
        guard draggedUID != targetUID,
              let fromIdx = inputPriorityOrder.firstIndex(of: draggedUID),
              let toIdx = inputPriorityOrder.firstIndex(of: targetUID) else { return }
        var next = inputPriorityOrder
        let item = next.remove(at: fromIdx)
        next.insert(item, at: toIdx)
        inputPriorityOrder = next
        if autoSwitchPreferredDevices { applyPreferredInputPriorityNow() }
    }

    public func removeInputFromPriority(_ uid: String) {
        inputPriorityOrder.removeAll { $0 == uid }
        if autoSwitchPreferredDevices { applyPreferredInputPriorityNow() }
    }

    public func applyPreferredOutputPriorityNow() {
        guard autoSwitchPreferredDevices, !isApplyingPreferredSwitch else { return }
        guard let winner = DropletPreferredDeviceResolver.resolveHighestPriority(
            autoSwitchEnabled: true,
            priorityOrder: outputPriorityOrder,
            connectedDevices: outputDevices,
            isAlive: { [self] id in isDeviceAlive(id) }
        ) else { return }

        let liveDefaultID = readDefaultDeviceID(isInput: false)
        let liveSysDefaultID = readDefaultSystemOutputDeviceID()
        let needsDefaultSwitch = liveDefaultID != winner.deviceID
            || liveSysDefaultID != winner.deviceID
            || activeOutputUID != winner.uid
        let needsGlobalSync = (globalMasterDeviceUID != nil && globalMasterDeviceUID != winner.uid)
            || resolvedGlobalMasterUID != winner.uid
        let hasStaleGlobalTaps = apps.contains { app in
            guard app.routedDeviceUID == nil, let tap = taps[app.id] else { return false }
            return !tap.isActive || tap.targetDeviceUID != winner.uid
        }

        guard needsDefaultSwitch || needsGlobalSync || hasStaleGlobalTaps else { return }

        isApplyingPreferredSwitch = true
        defer { isApplyingPreferredSwitch = false }

        if needsDefaultSwitch {
            let switched = setSystemDefaultDevice(winner.deviceID, isInput: false)
            let verifiedID = readDefaultDeviceID(isInput: false)
            if switched || verifiedID == winner.deviceID {
                activeOutputUID = winner.uid
            } else if let actualUID = outputDevices.first(where: { $0.deviceID == verifiedID })?.uid {
                activeOutputUID = actualUID
            }
        }
        // Clear any stale explicit pin so Global Master follows the preferred output cleanly
        // (and never stays trapped on BuiltInSpeakerDevice when Bluetooth headphones reconnect).
        if globalMasterDeviceUID != nil {
            globalMasterDeviceUID = nil
        }
        isGlobalMuted = winner.isMuted
        rerouteGlobalMasterApps()
        host?.log.info("Preferred output auto-switched to \(winner.name) (\(winner.uid))")
    }

    public func applyPreferredInputPriorityNow() {
        guard autoSwitchPreferredDevices, !isApplyingPreferredSwitch else { return }
        // Respect an active per-app microphone override while that app is capturing audio
        if !manualInputOverrideDuringCapture,
           let perAppWinner = resolveActivePerAppInputWinner() {
            let liveDefaultID = readDefaultDeviceID(isInput: true)
            guard liveDefaultID != perAppWinner.device.deviceID || activeInputUID != perAppWinner.device.uid else { return }
            isApplyingPreferredSwitch = true
            defer { isApplyingPreferredSwitch = false }
            if setSystemDefaultDevice(perAppWinner.device.deviceID, isInput: true) {
                activeInputUID = perAppWinner.device.uid
                isMicMuted = perAppWinner.device.isMuted
                host?.log.info("Maintained per-app mic \(perAppWinner.device.name) for \(perAppWinner.app.name)")
            }
            return
        }
        guard let winner = DropletPreferredDeviceResolver.resolveHighestPriority(
            autoSwitchEnabled: true,
            priorityOrder: inputPriorityOrder,
            connectedDevices: inputDevices,
            isAlive: { [self] id in isDeviceAlive(id) }
        ) else { return }

        let liveDefaultID = readDefaultDeviceID(isInput: true)
        guard liveDefaultID != winner.deviceID || activeInputUID != winner.uid else { return }

        isApplyingPreferredSwitch = true
        defer { isApplyingPreferredSwitch = false }

        let switched = setSystemDefaultDevice(winner.deviceID, isInput: true)
        let verifiedID = readDefaultDeviceID(isInput: true)
        if switched || verifiedID == winner.deviceID {
            activeInputUID = winner.uid
            isMicMuted = winner.isMuted
            host?.log.info("Preferred input auto-switched to \(winner.name) (\(winner.uid))")
        } else if let actualUID = inputDevices.first(where: { $0.deviceID == verifiedID })?.uid {
            activeInputUID = actualUID
        }
    }

    // MARK: - CoreAudio Tap Helpers

    private func effectiveGain(for app: DropletAudioApp) -> Double {
        let targetUID = app.routedDeviceUID ?? resolvedGlobalMasterUID
        let deviceBoost = deviceBoostMultipliers[targetUID] ?? 1.0
        return min(app.gain * deviceBoost, 2.0)
    }

    private func syncTapGainsForDevice(_ deviceUID: String) {
        for app in apps {
            let targetUID = app.routedDeviceUID ?? resolvedGlobalMasterUID
            if targetUID == deviceUID {
                let tap = ensureTapIfNeeded(for: app)
                tap?.gain = Float(effectiveGain(for: app))
            }
        }
    }

    private func needsTapProcessing(
        for app: DropletAudioApp,
        targetUID: String,
        forceForSpectrum: Bool = false
    ) -> Bool {
        forceForSpectrum
            || abs(app.gain - 1.0) > 0.005
            || app.isMuted
            || isGlobalMuted
            || app.routedDeviceUID != nil
            || (masterEQ.isEnabled && !masterEQ.isFlat(for: equalizerMode))
            || (app.eq.isEnabled && !app.eq.isFlat(for: equalizerMode))
            || (deviceBoostMultipliers[targetUID] ?? 1.0) > 1.005
    }

    private func ensureTapIfNeeded(for app: DropletAudioApp, forceForSpectrum: Bool = false) -> DropletCoreAudioTap? {
        if let existing = taps[app.id] {
            if existing.isActive {
                return existing
            }
            existing.invalidate()
            taps.removeValue(forKey: app.id)
        }
        let targetUID = app.routedDeviceUID ?? resolvedGlobalMasterUID
        guard !targetUID.isEmpty, !app.processObjectIDs.isEmpty else { return nil }

        guard needsTapProcessing(for: app, targetUID: targetUID, forceForSpectrum: forceForSpectrum) else {
            return nil
        }

        let tap = DropletCoreAudioTap(
            pid: app.id,
            processObjectIDs: app.processObjectIDs,
            targetDeviceUID: targetUID
        )
        tap.gain = Float(effectiveGain(for: app))
        tap.isMuted = isGlobalMuted || app.isMuted
        tap.updateEQ(effectiveEQ(for: app), mode: equalizerMode)
        tap.updateWaveformSensitivity(waveformSensitivity)

        do {
            try tap.activate()
            taps[app.id] = tap
            lastTapError = nil
            host?.log.info("Process tap active for \(app.name) (pid \(app.id)) -> \(targetUID)")
            return tap
        } catch {
            lastTapError = "\(app.name): \(error.localizedDescription)"
            host?.log.error("Process tap activation failed for \(app.name): \(error.localizedDescription)")
            return nil
        }
    }

    private func rerouteTap(for app: DropletAudioApp, to targetUID: String) {
        guard let tap = taps[app.id] else { return }
        let forceSpectrum = needsLiveSpectrum(for: app.id)
        if !needsTapProcessing(for: app, targetUID: targetUID, forceForSpectrum: forceSpectrum) {
            tap.invalidate()
            taps.removeValue(forKey: app.id)
            return
        }
        do {
            try tap.switchDevice(to: targetUID)
            tap.gain = Float(effectiveGain(for: app))
            tap.isMuted = isGlobalMuted || app.isMuted
            tap.updateEQ(effectiveEQ(for: app), mode: equalizerMode)
            lastTapError = nil
            host?.log.info("Rerouted tap for \(app.name) -> \(targetUID)")
        } catch {
            // Destroy failed tap so the app immediately falls back to macOS's live system output
            // instead of staying muted or stuck on the old device; retry once Bluetooth settles.
            tap.invalidate()
            taps.removeValue(forKey: app.id)
            lastTapError = "\(app.name): \(error.localizedDescription)"
            host?.log.error("Tap reroute failed for \(app.name) -> \(targetUID): \(error.localizedDescription)")
            scheduleTapRetry()
        }
    }

    private func scheduleTapRetry() {
        tapRetryTask?.cancel()
        tapRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, let self, self.isActivated else { return }
            self.refreshAudioApps(force: true)
        }
    }

    private func rerouteGlobalMasterApps() {
        let masterUID = resolvedGlobalMasterUID
        guard !masterUID.isEmpty else { return }
        for app in apps where app.routedDeviceUID == nil {
            if taps[app.id] != nil {
                rerouteTap(for: app, to: masterUID)
            }
        }
    }

    // MARK: - CoreAudio Hardware Enumeration

    public func refreshAllDevices(triggerPreferredSwitch: Bool, onlyIfTopologyChanged: Bool = false) {
        let previousOutputUIDs = Set(outputDevices.map(\.uid))
        let previousInputUIDs = Set(inputDevices.map(\.uid))
        let allIDs = readAllAudioDeviceIDs()
        var nextOutputs: [DropletAudioDevice] = []
        var nextInputs: [DropletAudioDevice] = []

        for deviceID in allIDs {
            guard isDeviceAlive(deviceID),
                  let uid = readDeviceUID(deviceID),
                  !Self.isInternalVirtualDeviceUID(uid) else { continue }

            let name = readDeviceName(deviceID) ?? uid
            let transport = readDeviceTransportType(deviceID)
            let isBuiltIn = transport == kAudioDeviceTransportTypeBuiltIn
            let isBluetooth = transport == kAudioDeviceTransportTypeBluetooth
                || transport == kAudioDeviceTransportTypeBluetoothLE
            let lowered = name.lowercased()
            let isHeadphones = isBluetooth
                || lowered.contains("headphone")
                || lowered.contains("airpods")
                || lowered.contains("edifier")
                || lowered.contains("buds")
                || lowered.contains("earpods")
                || lowered.contains("sony wh")
                || lowered.contains("bose")

            if streamChannelCount(deviceID: deviceID, isInput: false) > 0 {
                let hwVol = Double(readHardwareVolume(deviceID: deviceID, isInput: false))
                let boost = deviceBoostMultipliers[uid] ?? 1.0
                let effectiveVol = hwVol >= 0.995 ? max(hwVol, boost) : hwVol
                let muted = readHardwareMute(deviceID: deviceID, isInput: false)
                nextOutputs.append(
                    DropletAudioDevice(
                        deviceID: deviceID,
                        uid: uid,
                        name: name,
                        isInput: false,
                        isBuiltIn: isBuiltIn,
                        isHeadphones: isHeadphones,
                        isBluetooth: isBluetooth,
                        volume: effectiveVol,
                        isMuted: muted
                    )
                )
                knownOutputNames[uid] = name
            }

            if streamChannelCount(deviceID: deviceID, isInput: true) > 0 {
                let hwVol = Double(readHardwareVolume(deviceID: deviceID, isInput: true))
                let muted = readHardwareMute(deviceID: deviceID, isInput: true)
                nextInputs.append(
                    DropletAudioDevice(
                        deviceID: deviceID,
                        uid: uid,
                        name: name,
                        isInput: true,
                        isBuiltIn: isBuiltIn,
                        isHeadphones: isHeadphones,
                        isBluetooth: isBluetooth,
                        volume: hwVol,
                        isMuted: muted
                    )
                )
                knownInputNames[uid] = name
            }
        }

        let previousActiveOutputUID = activeOutputUID
        if outputDevices != nextOutputs {
            outputDevices = nextOutputs
        }
        if inputDevices != nextInputs {
            inputDevices = nextInputs
        }

        let defOutID = readDefaultDeviceID(isInput: false)
        let nextActiveOut = nextOutputs.first(where: { $0.deviceID == defOutID })?.uid ?? nextOutputs.first?.uid
        if let nextActiveOut, activeOutputUID != nextActiveOut {
            activeOutputUID = nextActiveOut
        }

        if let master = nextOutputs.first(where: { $0.uid == resolvedGlobalMasterUID }),
           isGlobalMuted != master.isMuted {
            isGlobalMuted = master.isMuted
        }

        let defInID = readDefaultDeviceID(isInput: true)
        let nextActiveIn = nextInputs.first(where: { $0.deviceID == defInID })?.uid ?? nextInputs.first?.uid
        if let nextActiveIn, activeInputUID != nextActiveIn {
            activeInputUID = nextActiveIn
        }
        if let activeInput = nextInputs.first(where: { $0.uid == activeInputUID }),
           isMicMuted != activeInput.isMuted {
            isMicMuted = activeInput.isMuted
        }

        // Seed priority orders on first launch if empty
        if outputPriorityOrder.isEmpty && !nextOutputs.isEmpty {
            outputPriorityOrder = nextOutputs.map(\.uid)
        }
        if inputPriorityOrder.isEmpty && !nextInputs.isEmpty {
            inputPriorityOrder = nextInputs.map(\.uid)
        }

        syncDeviceTopologyListeners(for: allIDs)
        syncDeviceVolumeListeners()

        let outputTopologyChanged = Set(nextOutputs.map(\.uid)) != previousOutputUIDs
        let inputTopologyChanged = Set(nextInputs.map(\.uid)) != previousInputUIDs

        if triggerPreferredSwitch && autoSwitchPreferredDevices {
            if !onlyIfTopologyChanged || outputTopologyChanged {
                applyPreferredOutputPriorityNow()
            }
            if !onlyIfTopologyChanged || inputTopologyChanged {
                applyPreferredInputPriorityNow()
            }
        } else if previousActiveOutputUID != activeOutputUID && globalMasterDeviceUID == nil {
            rerouteGlobalMasterApps()
        }
    }

    private static let systemDaemonPrefixes: [String] = [
        "com.apple.siri",
        "com.apple.Siri",
        "com.apple.assistant",
        "com.apple.audio",
        "com.apple.coreaudio",
        "com.apple.mediaremote",
        "com.apple.accessibility.heard",
        "com.apple.hearingd",
        "com.apple.voicebankingd",
        "com.apple.systemsound",
        "com.apple.FrontBoardServices",
        "com.apple.frontboard",
        "com.apple.springboard",
        "com.apple.notificationcenter",
        "com.apple.NotificationCenter",
        "com.apple.UserNotifications",
        "com.apple.usernotifications",
        "com.apple.SpeechRecognitionCore",
        "com.apple.speech",
        "com.apple.dictation",
        "com.apple.corespeech",
        "com.apple.CoreSpeech",
        "com.apple.VoiceControl",
        "com.apple.voicecontrol",
        "com.apple.controlcenter",
        "com.apple.systemuiserver"
    ]

    private static let systemDaemonNames: [String] = [
        "systemsoundserverd",
        "systemsoundserv",
        "coreaudiod",
        "audiomxd",
        "speechrecognitiond",
        "dictationd",
        "corespeech",
        "mediaremoteuiservice"
    ]

    /// Known WebKit / XPC / Electron / Chromium helper suffixes appended to a host app's localized name.
    private static let helperProcessSuffixes: [String] = [
        " Graphics and Media",
        " Web Content",
        " Networking",
        " Helper (Renderer)",
        " Helper (GPU)",
        " Helper (Audio)",
        " Helper (Plugin)",
        " Helper (Alerts)",
        " Helper",
        " GPU",
        " Media",
        " Audio",
        " Renderer"
    ]

    private static func isSystemDaemon(bundleID: String?, name: String) -> Bool {
        if let bundleID {
            let loweredBID = bundleID.lowercased()
            if systemDaemonPrefixes.contains(where: { loweredBID.hasPrefix($0.lowercased()) }) {
                return true
            }
        }
        let lowered = name.lowercased()
        return systemDaemonNames.contains(where: { lowered.hasPrefix($0) })
    }

    /// Coalesces bursts of CoreAudio process callbacks (which often arrive 4–12× per millisecond
    /// on Play/Pause) into a single MainActor pass within one display frame (~16ms).
    public func scheduleRefreshAudioApps(immediate: Bool = false) {
        if immediate {
            appRefreshCoalesceTask?.cancel()
            appRefreshCoalesceTask = nil
            refreshAudioApps()
            return
        }
        guard appRefreshCoalesceTask == nil else { return }
        appRefreshCoalesceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 16_000_000)
            guard let self else { return }
            self.appRefreshCoalesceTask = nil
            guard self.isActivated else { return }
            self.refreshAudioApps()
        }
    }

    private func cachedIcon(for running: NSRunningApplication?, persistenceID: String) -> NSImage {
        if let existing = cachedAppIcons[persistenceID] {
            return existing
        }
        let icon = running?.icon ?? fallbackAppIcon
        if cachedAppIcons.count >= 64 {
            cachedAppIcons.removeAll(keepingCapacity: true)
        }
        cachedAppIcons[persistenceID] = icon
        return icon
    }

    public func refreshAudioApps(force: Bool = false) {
        let processObjects = readAudioProcessObjectList()
        syncPerProcessAudioListeners(for: processObjects)

        var activeEntries: [ProcessActivityEntry] = []
        activeEntries.reserveCapacity(12)
        for objID in processObjects {
            let outRun = isProcessRunningAudio(objID)
            let inRun = isProcessRunningInput(objID)
            if outRun || inRun {
                activeEntries.append(ProcessActivityEntry(objID: objID, runningOut: outRun, runningIn: inRun))
            }
        }

        let frontmostPID: pid_t = savedAppInputRoutes.isEmpty
            ? 0
            : (NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0)

        // Fast-path exit (< 40µs): skip NSWorkspace / sysctl / proc_pidpath / IconServices
        // completely when the exact same audio processes & running flags are active.
        if !force,
           activeEntries == lastProcessActivityFingerprint,
           frontmostPID == lastFingerprintFrontmostPID,
           inputRouteRevision == lastFingerprintInputRouteRevision {
            return
        }
        lastProcessActivityFingerprint = activeEntries
        lastFingerprintFrontmostPID = frontmostPID
        lastFingerprintInputRouteRevision = inputRouteRevision

        let runningApps = NSWorkspace.shared.runningApplications
        let runningAppsByPID = Dictionary(
            runningApps.map { ($0.processIdentifier, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let appBundles = runningApps.filter { $0.bundleURL?.pathExtension == "app" }
        let regularApps = appBundles.filter { $0.activationPolicy == .regular }
        let accessoryApps = appBundles.filter { $0.activationPolicy != .regular }

        // Prune exited PIDs from host resolution cache
        if resolvedHostPIDCache.count > 128 {
            resolvedHostPIDCache.removeAll(keepingCapacity: true)
        }

        var groupedByHostPID: [pid_t: [AudioObjectID]] = [:]
        var resolvedAppByHostPID: [pid_t: NSRunningApplication] = [:]
        var fallbackNameByHostPID: [pid_t: String] = [:]

        var inputGroupedByHostPID: [pid_t: [AudioObjectID]] = [:]
        var inputActiveDeviceByHostPID: [pid_t: String] = [:]
        let selfPID = getpid()

        for entry in activeEntries {
            let objID = entry.objID
            let runningOutput = entry.runningOut
            let runningInput = entry.runningIn
            guard let rawPID = readProcessPID(objID),
                  rawPID > 0,
                  rawPID != selfPID else { continue }

            let caBundleID = readProcessBundleID(objID)
            // NSRunningApplication(processIdentifier:) also resolves XPC services (like WebKit GPU /
            // "Kaset Graphics and Media") that NSWorkspace.shared.runningApplications omits.
            let rawApp = runningAppsByPID[rawPID] ?? NSRunningApplication(processIdentifier: rawPID)
            let rawBundleID = caBundleID ?? rawApp?.bundleIdentifier
            if rawBundleID == "iordv.Droppy" { continue }

            let rawName = rawApp?.localizedName
                ?? processName(for: rawPID)
                ?? caBundleID?.components(separatedBy: ".").last
                ?? ""

            if Self.isSystemDaemon(bundleID: rawBundleID, name: rawName) {
                continue
            }

            let targetPID: pid_t
            if let cachedHostPID = resolvedHostPIDCache[rawPID],
               let cachedHostApp = runningAppsByPID[cachedHostPID] {
                if cachedHostPID == selfPID || cachedHostApp.bundleIdentifier == "iordv.Droppy" { continue }
                resolvedAppByHostPID[cachedHostPID] = cachedHostApp
                targetPID = cachedHostPID
            } else if let hostApp = resolveHostApplication(
                for: rawPID,
                rawApp: rawApp,
                caBundleID: caBundleID,
                runningAppsByPID: runningAppsByPID,
                regularApps: regularApps,
                accessoryApps: accessoryApps
            ) {
                let hostPID = hostApp.processIdentifier
                if hostPID == selfPID || hostApp.bundleIdentifier == "iordv.Droppy" { continue }
                resolvedHostPIDCache[rawPID] = hostPID
                resolvedAppByHostPID[hostPID] = hostApp
                targetPID = hostPID
            } else {
                let cleanedName = Self.stripHelperSuffix(from: rawName)
                if !cleanedName.isEmpty {
                    fallbackNameByHostPID[rawPID] = cleanedName
                }
                targetPID = rawPID
            }

            if runningOutput {
                groupedByHostPID[targetPID, default: []].append(objID)
            }
            if runningInput {
                inputGroupedByHostPID[targetPID, default: []].append(objID)
                if inputActiveDeviceByHostPID[targetPID] == nil,
                   let activeInUID = readProcessInputDeviceUID(objID) {
                    inputActiveDeviceByHostPID[targetPID] = activeInUID
                }
            }
        }

        var nextApps: [DropletAudioApp] = []
        let activePIDs = Set(groupedByHostPID.keys)

        // Tear down taps for exited apps
        for (pid, tap) in taps where !activePIDs.contains(pid) {
            tap.invalidate()
            taps.removeValue(forKey: pid)
        }

        let existingByPID = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })

        for (pid, objectIDs) in groupedByHostPID {
            let sortedIDs = objectIDs.sorted()
            let running = resolvedAppByHostPID[pid]
                ?? runningAppsByPID[pid]
                ?? NSRunningApplication(processIdentifier: pid)
            let rawDisplay = running?.localizedName
                ?? fallbackNameByHostPID[pid]
                ?? processName(for: pid)
                ?? "App \(pid)"
            let name = Self.stripHelperSuffix(from: rawDisplay)
            let bundleID = running?.bundleIdentifier
            let persistenceID = bundleID ?? name
            let icon = cachedIcon(for: running, persistenceID: persistenceID)

            let prior = existingByPID[pid]
            let gain = prior?.gain ?? savedAppGains[persistenceID] ?? 1.0
            let muted = prior?.isMuted ?? savedAppMutes[persistenceID] ?? false
            let route = prior?.routedDeviceUID ?? savedAppRoutes[persistenceID]
            let eq = prior?.eq ?? savedAppEQ[persistenceID] ?? defaultEQPreset.eq
            let spectrum = prior?.spectrum ?? DropletThreeBandEQ.idleSpectrum

            let app = DropletAudioApp(
                id: pid,
                processObjectIDs: sortedIDs,
                persistenceID: persistenceID,
                name: name,
                bundleID: bundleID,
                icon: icon,
                gain: gain,
                isMuted: muted,
                routedDeviceUID: route,
                eq: eq,
                spectrum: spectrum
            )
            nextApps.append(app)
            // Rebuild tap if dead or if helper process objects changed; reroute if Global Master changed
            let expectedTargetUID = app.routedDeviceUID ?? resolvedGlobalMasterUID
            if let existingTap = taps[pid] {
                if !existingTap.isActive || Set(existingTap.processObjectIDs) != Set(sortedIDs) {
                    existingTap.invalidate()
                    taps.removeValue(forKey: pid)
                } else if !expectedTargetUID.isEmpty && existingTap.targetDeviceUID != expectedTargetUID {
                    rerouteTap(for: app, to: expectedTargetUID)
                }
            }
            let forceSpectrum = needsLiveSpectrum(for: pid)
            if let activeTap = ensureTapIfNeeded(for: app, forceForSpectrum: forceSpectrum) {
                activeTap.updateEQ(effectiveEQ(for: app), mode: equalizerMode)
            }
        }

        nextApps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        let changed = apps.count != nextApps.count || zip(apps, nextApps).contains { lhs, rhs in
            lhs.id != rhs.id
                || lhs.processObjectIDs != rhs.processObjectIDs
                || lhs.name != rhs.name
                || lhs.bundleID != rhs.bundleID
                || abs(lhs.gain - rhs.gain) > 0.0005
                || lhs.isMuted != rhs.isMuted
                || lhs.routedDeviceUID != rhs.routedDeviceUID
                || lhs.eq != rhs.eq
        }
        if changed {
            apps = nextApps
        }

        // Build per-app microphone input list:
        // 1) Apps currently capturing from a microphone (isCapturingInput = true, shown first)
        // 2) Active playback audio apps (so users can pre-assign mics to Discord/Zoom/browser before joining calls)
        // 3) Currently running apps that already have a saved mic assignment
        var nextInputApps: [DropletInputApp] = []
        var seenInputPersistenceIDs = Set<String>()

        for (pid, objectIDs) in inputGroupedByHostPID {
            let sortedIDs = objectIDs.sorted()
            let running = resolvedAppByHostPID[pid]
                ?? runningAppsByPID[pid]
                ?? NSRunningApplication(processIdentifier: pid)
            let rawDisplay = running?.localizedName
                ?? fallbackNameByHostPID[pid]
                ?? processName(for: pid)
                ?? "App \(pid)"
            let name = Self.stripHelperSuffix(from: rawDisplay)
            let bundleID = running?.bundleIdentifier
            let persistenceID = bundleID ?? name
            guard seenInputPersistenceIDs.insert(persistenceID).inserted else { continue }
            let icon = cachedIcon(for: running, persistenceID: persistenceID)

            nextInputApps.append(
                DropletInputApp(
                    pid: pid,
                    processObjectIDs: sortedIDs,
                    persistenceID: persistenceID,
                    name: name,
                    bundleID: bundleID,
                    icon: icon,
                    assignedInputUID: savedAppInputRoutes[persistenceID],
                    activeInputDeviceUID: inputActiveDeviceByHostPID[pid],
                    isCapturingInput: true,
                    isFrontmost: pid == frontmostPID
                )
            )
        }

        for app in nextApps where seenInputPersistenceIDs.insert(app.persistenceID).inserted {
            nextInputApps.append(
                DropletInputApp(
                    pid: app.id,
                    processObjectIDs: [],
                    persistenceID: app.persistenceID,
                    name: app.name,
                    bundleID: app.bundleID,
                    icon: app.icon,
                    assignedInputUID: savedAppInputRoutes[app.persistenceID],
                    activeInputDeviceUID: nil,
                    isCapturingInput: false,
                    isFrontmost: app.id == frontmostPID
                )
            )
        }

        for app in appBundles {
            let name = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? ""
            let persistenceID = app.bundleIdentifier ?? name
            guard !persistenceID.isEmpty,
                  let assignedUID = savedAppInputRoutes[persistenceID],
                  seenInputPersistenceIDs.insert(persistenceID).inserted else { continue }
            let icon = cachedIcon(for: app, persistenceID: persistenceID)
            nextInputApps.append(
                DropletInputApp(
                    pid: app.processIdentifier,
                    processObjectIDs: [],
                    persistenceID: persistenceID,
                    name: name.isEmpty ? (savedAppInputNames[persistenceID] ?? persistenceID) : name,
                    bundleID: app.bundleIdentifier,
                    icon: icon,
                    assignedInputUID: assignedUID,
                    activeInputDeviceUID: nil,
                    isCapturingInput: false,
                    isFrontmost: app.processIdentifier == frontmostPID
                )
            )
        }

        nextInputApps.sort { lhs, rhs in
            if lhs.isCapturingInput != rhs.isCapturingInput {
                return lhs.isCapturingInput && !rhs.isCapturingInput
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        let inputChanged = inputApps.count != nextInputApps.count || zip(inputApps, nextInputApps).contains { lhs, rhs in
            lhs.persistenceID != rhs.persistenceID
                || lhs.pid != rhs.pid
                || lhs.name != rhs.name
                || lhs.assignedInputUID != rhs.assignedInputUID
                || lhs.activeInputDeviceUID != rhs.activeInputDeviceUID
                || lhs.isCapturingInput != rhs.isCapturingInput
                || lhs.isFrontmost != rhs.isFrontmost
        }
        if inputChanged {
            inputApps = nextInputApps
        }

        evaluatePerAppInputRouting()

        if case .app(let eqPID) = selectedEQTarget, !nextApps.contains(where: { $0.id == eqPID }) {
            selectedEQTarget = nil
        }
        if let previewPID = previewSpectrumAppID, !nextApps.contains(where: { $0.id == previewPID }) {
            previewSpectrumAppID = nextApps.first?.id
        }
    }

    // MARK: - Listeners & Timers

    /// Builds a nonisolated CoreAudio property listener block so Swift 6 never injects a MainActor
    /// executor check inside CoreAudio's callback trampoline.
    private nonisolated static func makePropertyListener(
        _ handler: @escaping @MainActor @Sendable () -> Void
    ) -> AudioObjectPropertyListenerBlock {
        return { _, _ in
            Task { @MainActor in
                handler()
            }
        }
    }

    private func installCoreAudioListeners() {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)

        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let devBlock = Self.makePropertyListener { [weak self] in
            self?.handleDeviceTopologyChanged()
        }
        devicesListenerBlock = devBlock
        AudioObjectAddPropertyListenerBlock(systemObject, &devicesAddr, DispatchQueue.main, devBlock)

        var defOutAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let outBlock = Self.makePropertyListener { [weak self] in
            self?.refreshAllDevices(triggerPreferredSwitch: false)
        }
        defaultOutputListenerBlock = outBlock
        AudioObjectAddPropertyListenerBlock(systemObject, &defOutAddr, DispatchQueue.main, outBlock)

        var defInAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let inBlock = Self.makePropertyListener { [weak self] in
            self?.refreshAllDevices(triggerPreferredSwitch: false)
        }
        defaultInputListenerBlock = inBlock
        AudioObjectAddPropertyListenerBlock(systemObject, &defInAddr, DispatchQueue.main, inBlock)

        var procAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let procBlock = Self.makePropertyListener { [weak self] in
            self?.scheduleRefreshAudioApps()
        }
        processesListenerBlock = procBlock
        AudioObjectAddPropertyListenerBlock(systemObject, &procAddr, DispatchQueue.main, procBlock)
    }

    private func installWorkspaceActivationObserver() {
        if let existing = workspaceActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(existing)
        }
        workspaceActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isActivated, !self.savedAppInputRoutes.isEmpty else { return }
                if self.inputApps.contains(where: \.isCapturingInput) {
                    self.scheduleRefreshAudioApps()
                }
            }
        }
    }

    private func removeCoreAudioListeners() {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)

        if let block = devicesListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &addr, DispatchQueue.main, block)
            devicesListenerBlock = nil
        }
        if let block = defaultOutputListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &addr, DispatchQueue.main, block)
            defaultOutputListenerBlock = nil
        }
        if let block = defaultInputListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &addr, DispatchQueue.main, block)
            defaultInputListenerBlock = nil
        }
        if let block = processesListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyProcessObjectList,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &addr, DispatchQueue.main, block)
            processesListenerBlock = nil
        }

        clearPerProcessAudioListeners()
        clearDeviceTopologyListeners()
        clearDeviceVolumeListeners()
    }

    /// Handles CoreAudio device connect/disconnect and Bluetooth readiness transitions (e.g. AirPods
    /// becoming alive or publishing A2DP streams slightly after initial Bluetooth association).
    private func handleDeviceTopologyChanged() {
        let prevOutputs = Set(outputDevices.map(\.uid))
        let prevInputs = Set(inputDevices.map(\.uid))
        refreshAllDevices(triggerPreferredSwitch: true, onlyIfTopologyChanged: true)
        guard autoSwitchPreferredDevices else { return }
        let topologyChanged = Set(outputDevices.map(\.uid)) != prevOutputs
            || Set(inputDevices.map(\.uid)) != prevInputs
        if topologyChanged {
            schedulePreferredDeviceSettleChecks()
        }
    }

    private func schedulePreferredDeviceSettleChecks() {
        cancelPreferredDeviceSettleChecks()
        let delaysNanoseconds: [UInt64] = [400_000_000, 1_200_000_000, 2_500_000_000]
        preferredSettleTasks = delaysNanoseconds.map { delay in
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled, let self, self.isActivated, self.autoSwitchPreferredDevices else { return }
                self.refreshAllDevices(triggerPreferredSwitch: true)
            }
        }
    }

    private func cancelPreferredDeviceSettleChecks() {
        for task in preferredSettleTasks {
            task.cancel()
        }
        preferredSettleTasks.removeAll()
    }

    /// Watches `kAudioDevicePropertyDeviceIsAlive` and output/input `StreamConfiguration` on every
    /// physical/Bluetooth device so AirPods finishing A2DP startup trigger preferred-device switching
    /// even when CoreAudio does not re-emit `kAudioHardwarePropertyDevices`.
    private func syncDeviceTopologyListeners(for deviceIDs: [AudioDeviceID]) {
        let validIDs = Set(deviceIDs.filter { id in
            guard let uid = readDeviceUID(id) else { return false }
            return !Self.isInternalVirtualDeviceUID(uid)
        })

        let removed = Set(deviceAliveListenerBlocks.keys)
            .union(deviceOutputStreamListenerBlocks.keys)
            .union(deviceInputStreamListenerBlocks.keys)
            .subtracting(validIDs)
        for devID in removed {
            removeDeviceTopologyListeners(for: devID)
        }

        let added = validIDs.subtracting(deviceAliveListenerBlocks.keys)
        for devID in added {
            let block = Self.makePropertyListener { [weak self] in
                self?.handleDeviceTopologyChanged()
            }
            var aliveAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsAlive,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectHasProperty(devID, &aliveAddr),
               AudioObjectAddPropertyListenerBlock(devID, &aliveAddr, DispatchQueue.main, block) == noErr {
                deviceAliveListenerBlocks[devID] = block
            }

            var outStreamAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreamConfiguration,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectHasProperty(devID, &outStreamAddr),
               AudioObjectAddPropertyListenerBlock(devID, &outStreamAddr, DispatchQueue.main, block) == noErr {
                deviceOutputStreamListenerBlocks[devID] = block
            }

            var inStreamAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreamConfiguration,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectHasProperty(devID, &inStreamAddr),
               AudioObjectAddPropertyListenerBlock(devID, &inStreamAddr, DispatchQueue.main, block) == noErr {
                deviceInputStreamListenerBlocks[devID] = block
            }
        }
    }

    private func removeDeviceTopologyListeners(for devID: AudioDeviceID) {
        if let block = deviceAliveListenerBlocks.removeValue(forKey: devID) {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsAlive,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(devID, &addr, DispatchQueue.main, block)
        }
        if let block = deviceOutputStreamListenerBlocks.removeValue(forKey: devID) {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreamConfiguration,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(devID, &addr, DispatchQueue.main, block)
        }
        if let block = deviceInputStreamListenerBlocks.removeValue(forKey: devID) {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreamConfiguration,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(devID, &addr, DispatchQueue.main, block)
        }
    }

    private func clearDeviceTopologyListeners() {
        let all = Set(deviceAliveListenerBlocks.keys)
            .union(deviceOutputStreamListenerBlocks.keys)
            .union(deviceInputStreamListenerBlocks.keys)
        for devID in all {
            removeDeviceTopologyListeners(for: devID)
        }
    }

    /// Attaches zero-latency CoreAudio listeners for `kAudioProcessPropertyIsRunning` and
    /// `kAudioProcessPropertyIsRunningOutput` on every audio process object so Play/Pause
    /// transitions (e.g. Kaset, SakuraCord, Yab, Music) appear instantaneously (< 5ms).
    private func syncPerProcessAudioListeners(for processObjects: [AudioObjectID]) {
        let currentSet = Set(processObjects)

        let removed = Set(processRunningListenerBlocks.keys).subtracting(currentSet)
        for objID in removed {
            removePerProcessListeners(for: objID)
        }

        let added = currentSet.subtracting(processRunningListenerBlocks.keys)
        for objID in added {
            let block = Self.makePropertyListener { [weak self] in
                self?.scheduleRefreshAudioApps()
            }
            var runAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunning,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectHasProperty(objID, &runAddr),
               AudioObjectAddPropertyListenerBlock(objID, &runAddr, DispatchQueue.main, block) == noErr {
                processRunningListenerBlocks[objID] = block
            }

            var outAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningOutput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectHasProperty(objID, &outAddr),
               AudioObjectAddPropertyListenerBlock(objID, &outAddr, DispatchQueue.main, block) == noErr {
                processRunningOutputListenerBlocks[objID] = block
            }

            var inAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningInput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectHasProperty(objID, &inAddr),
               AudioObjectAddPropertyListenerBlock(objID, &inAddr, DispatchQueue.main, block) == noErr {
                processRunningInputListenerBlocks[objID] = block
            }
        }
    }

    private func removePerProcessListeners(for objID: AudioObjectID) {
        if let block = processRunningListenerBlocks.removeValue(forKey: objID) {
            var runAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunning,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(objID, &runAddr, DispatchQueue.main, block)
        }
        if let block = processRunningOutputListenerBlocks.removeValue(forKey: objID) {
            var outAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningOutput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(objID, &outAddr, DispatchQueue.main, block)
        }
        if let block = processRunningInputListenerBlocks.removeValue(forKey: objID) {
            var inAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningInput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(objID, &inAddr, DispatchQueue.main, block)
        }
    }

    private func clearPerProcessAudioListeners() {
        let allIDs = Set(processRunningListenerBlocks.keys)
            .union(processRunningOutputListenerBlocks.keys)
            .union(processRunningInputListenerBlocks.keys)
        for objID in allIDs {
            removePerProcessListeners(for: objID)
        }
    }

    private func syncDeviceVolumeListeners() {
        let currentOutputIDs = Set(outputDevices.map(\.deviceID))
        let currentInputIDs = Set(inputDevices.map(\.deviceID))

        for devID in Set(volumeListenerBlocks.keys).subtracting(currentOutputIDs) {
            if let block = volumeListenerBlocks.removeValue(forKey: devID) {
                var addr = AudioObjectPropertyAddress(
                    mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                    mScope: kAudioDevicePropertyScopeOutput,
                    mElement: kAudioObjectPropertyElementMain
                )
                AudioObjectRemovePropertyListenerBlock(devID, &addr, DispatchQueue.main, block)
            }
        }
        for devID in Set(outputMuteListenerBlocks.keys).subtracting(currentOutputIDs) {
            if let block = outputMuteListenerBlocks.removeValue(forKey: devID) {
                var addr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyMute,
                    mScope: kAudioDevicePropertyScopeOutput,
                    mElement: kAudioObjectPropertyElementMain
                )
                AudioObjectRemovePropertyListenerBlock(devID, &addr, DispatchQueue.main, block)
            }
        }
        for devID in Set(inputMuteListenerBlocks.keys).subtracting(currentInputIDs) {
            if let block = inputMuteListenerBlocks.removeValue(forKey: devID) {
                var addr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyMute,
                    mScope: kAudioDevicePropertyScopeInput,
                    mElement: kAudioObjectPropertyElementMain
                )
                AudioObjectRemovePropertyListenerBlock(devID, &addr, DispatchQueue.main, block)
            }
        }

        for dev in outputDevices {
            let devID = dev.deviceID
            if volumeListenerBlocks[devID] == nil {
                var addr = AudioObjectPropertyAddress(
                    mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                    mScope: kAudioDevicePropertyScopeOutput,
                    mElement: kAudioObjectPropertyElementMain
                )
                if AudioObjectHasProperty(devID, &addr) {
                    let block = Self.makePropertyListener { [weak self] in
                        self?.syncVolumeFromHardware(deviceID: devID)
                    }
                    if AudioObjectAddPropertyListenerBlock(devID, &addr, DispatchQueue.main, block) == noErr {
                        volumeListenerBlocks[devID] = block
                    }
                }
            }
            if outputMuteListenerBlocks[devID] == nil {
                var addr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyMute,
                    mScope: kAudioDevicePropertyScopeOutput,
                    mElement: kAudioObjectPropertyElementMain
                )
                if AudioObjectHasProperty(devID, &addr) {
                    let block = Self.makePropertyListener { [weak self] in
                        self?.syncMuteFromHardware(deviceID: devID, isInput: false)
                    }
                    if AudioObjectAddPropertyListenerBlock(devID, &addr, DispatchQueue.main, block) == noErr {
                        outputMuteListenerBlocks[devID] = block
                    }
                }
            }
        }

        for dev in inputDevices where inputMuteListenerBlocks[dev.deviceID] == nil {
            let devID = dev.deviceID
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectHasProperty(devID, &addr) else { continue }
            let block = Self.makePropertyListener { [weak self] in
                self?.syncMuteFromHardware(deviceID: devID, isInput: true)
            }
            if AudioObjectAddPropertyListenerBlock(devID, &addr, DispatchQueue.main, block) == noErr {
                inputMuteListenerBlocks[devID] = block
            }
        }
    }

    private func clearDeviceVolumeListeners() {
        for (devID, block) in volumeListenerBlocks {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(devID, &addr, DispatchQueue.main, block)
        }
        volumeListenerBlocks.removeAll()

        for (devID, block) in outputMuteListenerBlocks {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(devID, &addr, DispatchQueue.main, block)
        }
        outputMuteListenerBlocks.removeAll()

        for (devID, block) in inputMuteListenerBlocks {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(devID, &addr, DispatchQueue.main, block)
        }
        inputMuteListenerBlocks.removeAll()
    }

    private func syncMuteFromHardware(deviceID: AudioDeviceID, isInput: Bool) {
        if isInput {
            guard let idx = inputDevices.firstIndex(where: { $0.deviceID == deviceID }) else { return }
            let uid = inputDevices[idx].uid
            if draggingDeviceUID == uid { return }
            let muted = readHardwareMute(deviceID: deviceID, isInput: true)
            if inputDevices[idx].isMuted != muted {
                inputDevices[idx].isMuted = muted
            }
            if uid == activeInputUID && isMicMuted != muted {
                isMicMuted = muted
            }
            return
        }

        guard let idx = outputDevices.firstIndex(where: { $0.deviceID == deviceID }) else { return }
        let uid = outputDevices[idx].uid
        if draggingDeviceUID == uid { return }
        let muted = readHardwareMute(deviceID: deviceID, isInput: false)
        if outputDevices[idx].isMuted != muted {
            outputDevices[idx].isMuted = muted
        }
        if (uid == activeOutputUID || uid == resolvedGlobalMasterUID) && isGlobalMuted != muted {
            isGlobalMuted = muted
            for app in apps {
                taps[app.id]?.isMuted = muted || app.isMuted
            }
        }
    }

    private func syncVolumeFromHardware(deviceID: AudioDeviceID) {
        guard let idx = outputDevices.firstIndex(where: { $0.deviceID == deviceID }) else { return }
        let uid = outputDevices[idx].uid
        // Avoid CoreAudio echo redraws while the user is actively dragging this slider
        if draggingDeviceUID == uid { return }
        let hw = Double(readHardwareVolume(deviceID: deviceID, isInput: false))
        let nextVol: Double
        if hw < 0.995 {
            deviceBoostMultipliers[uid] = 1.0
            nextVol = hw
        } else {
            nextVol = max(hw, deviceBoostMultipliers[uid] ?? 1.0)
        }
        guard abs(outputDevices[idx].volume - nextVol) >= 0.002 else { return }
        outputDevices[idx].volume = nextVol
    }

    private func startProcessMonitorTimer() {
        processPollTimer?.invalidate()
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isActivated else { return }
                let surfaceOpen = self.visibleSurfaceCount > 0
                    || self.host?.shelf.isExpanded == true
                    || self.host?.notchSurface.expandedState.current != nil
                if surfaceOpen {
                    self.refreshAudioApps()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        processPollTimer = timer
    }

    // MARK: - Persistence via host.preferences

    private func loadPreferences(from prefs: DropletPreferencesService) {
        isHydratingPreferences = true
        defer { isHydratingPreferences = false }

        autoSwitchPreferredDevices = prefs.value(forKey: PrefKey.autoSwitch, default: true)
        outputPriorityOrder = prefs.value(forKey: PrefKey.outputPriority, default: []).filter { !Self.isInternalVirtualDeviceUID($0) }
        inputPriorityOrder = prefs.value(forKey: PrefKey.inputPriority, default: []).filter { !Self.isInternalVirtualDeviceUID($0) }
        knownOutputNames = prefs.value(forKey: PrefKey.outputNames, default: [:]).filter { !Self.isInternalVirtualDeviceUID($0.key) }
        knownInputNames = prefs.value(forKey: PrefKey.inputNames, default: [:]).filter { !Self.isInternalVirtualDeviceUID($0.key) }
        globalMasterDeviceUID = prefs.value(forKey: PrefKey.globalMaster, as: String.self)
        isBoostMode = prefs.value(forKey: PrefKey.boostMode, default: false)
        savedAppGains = prefs.value(forKey: PrefKey.appGains, default: [:])
        savedAppMutes = prefs.value(forKey: PrefKey.appMutes, default: [:])
        savedAppRoutes = prefs.value(forKey: PrefKey.appRoutes, default: [:])
        savedAppInputRoutes = prefs.value(forKey: PrefKey.appInputRoutes, default: [:])
        savedAppInputNames = prefs.value(forKey: PrefKey.appInputNames, default: [:])
        savedAppEQ = prefs.value(forKey: PrefKey.appEQ, default: [:])
        masterEQ = prefs.value(forKey: PrefKey.masterEQ, default: .flat)
        defaultEQPreset = prefs.value(forKey: PrefKey.defaultPreset, default: .flat)
        softLimiterEnabled = prefs.value(forKey: PrefKey.softLimiter, default: true)
        allowBoostOnFocusedAppVolumeShortcut = prefs.value(forKey: PrefKey.focusedAppShortcutBoost, default: true)
        liveActivityEnabled = prefs.value(forKey: PrefKey.liveActivityEnabled, default: true)
        liveActivityStyle = prefs.value(forKey: PrefKey.liveActivityStyle, default: .compact)
        showPersistentMuteBesideNotch = prefs.value(forKey: PrefKey.liveActivityPersistentMute, default: true)
        sliderBarAnimationSpeed = prefs.value(forKey: PrefKey.sliderBarAnimationSpeed, default: .human)
        equalizerMode = prefs.value(forKey: PrefKey.equalizerMode, default: .basic)
        equalizerAppearance = prefs.value(forKey: PrefKey.equalizerAppearance, default: .liveWaveform)
        let loadedSensitivity = prefs.value(
            forKey: PrefKey.waveformSensitivity,
            default: DropletWaveformSensitivityConfig.default
        )
        // Migrate legacy flat 1.00x / 0% test defaults onto the permanent calibrated defaults (0.70x / 55%)
        if abs(loadedSensitivity.globalSensitivity - 1.0) < 0.001
            && abs(loadedSensitivity.lowMidNoise) < 0.001 {
            waveformSensitivity = .default
        } else {
            waveformSensitivity = DropletWaveformSensitivityConfig(
                useGlobalOnly: true,
                globalSensitivity: loadedSensitivity.globalSensitivity,
                lowMidNoise: loadedSensitivity.lowMidNoise
            )
        }
    }

    private func persistPreferences() {
        guard !isHydratingPreferences, host != nil else { return }
        persistDebounceTask?.cancel()
        persistDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let self else { return }
            self.flushPreferencesNow()
        }
    }

    private func flushPreferencesNow() {
        persistDebounceTask?.cancel()
        persistDebounceTask = nil
        guard !isHydratingPreferences, let prefs = host?.preferences else { return }
        prefs.setValue(autoSwitchPreferredDevices, forKey: PrefKey.autoSwitch)
        prefs.setValue(outputPriorityOrder, forKey: PrefKey.outputPriority)
        prefs.setValue(inputPriorityOrder, forKey: PrefKey.inputPriority)
        prefs.setValue(knownOutputNames, forKey: PrefKey.outputNames)
        prefs.setValue(knownInputNames, forKey: PrefKey.inputNames)
        prefs.setValue(globalMasterDeviceUID, forKey: PrefKey.globalMaster)
        prefs.setValue(isBoostMode, forKey: PrefKey.boostMode)
        prefs.setValue(savedAppGains, forKey: PrefKey.appGains)
        prefs.setValue(savedAppMutes, forKey: PrefKey.appMutes)
        prefs.setValue(savedAppRoutes, forKey: PrefKey.appRoutes)
        prefs.setValue(savedAppInputRoutes, forKey: PrefKey.appInputRoutes)
        prefs.setValue(savedAppInputNames, forKey: PrefKey.appInputNames)
        prefs.setValue(savedAppEQ, forKey: PrefKey.appEQ)
        prefs.setValue(masterEQ, forKey: PrefKey.masterEQ)
        prefs.setValue(defaultEQPreset, forKey: PrefKey.defaultPreset)
        prefs.setValue(softLimiterEnabled, forKey: PrefKey.softLimiter)
        prefs.setValue(allowBoostOnFocusedAppVolumeShortcut, forKey: PrefKey.focusedAppShortcutBoost)
        prefs.setValue(liveActivityEnabled, forKey: PrefKey.liveActivityEnabled)
        prefs.setValue(liveActivityStyle, forKey: PrefKey.liveActivityStyle)
        prefs.setValue(showPersistentMuteBesideNotch, forKey: PrefKey.liveActivityPersistentMute)
        prefs.setValue(sliderBarAnimationSpeed, forKey: PrefKey.sliderBarAnimationSpeed)
        prefs.setValue(waveformSensitivity, forKey: PrefKey.waveformSensitivity)
        prefs.setValue(equalizerMode, forKey: PrefKey.equalizerMode)
        prefs.setValue(equalizerAppearance, forKey: PrefKey.equalizerAppearance)
    }

    private func presentAudioMuteHUD(muted: Bool, forcePresent: Bool = false) {
        let outputName = activeOutputDisplayName
        let state = AudioHUDState(
            symbol: muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
            symbolColor: muted ? Self.muteCoral : .white,
            compactTrailingText: muted ? "Muted" : "Unmuted",
            compactTrailingColor: muted ? Self.muteCoral : .white,
            expandedStateText: muted ? "Muted" : "Unmuted",
            expandedDeviceName: outputName,
            key: muted ? "audio-muted" : "audio-unmuted"
        )
        presentSharedAudioHUD(
            state: state,
            accessibilityLabel: muted ? "\(outputName) muted" : "\(outputName) unmuted",
            forcePresent: forcePresent
        )
    }

    private func presentMicMuteHUD(muted: Bool, forcePresent: Bool = false) {
        let inputName = activeInputDisplayName
        let state = AudioHUDState(
            symbol: muted ? "mic.slash.fill" : "mic.fill",
            symbolColor: muted ? Self.muteCoral : .white,
            compactTrailingText: muted ? "Muted" : "Unmuted",
            compactTrailingColor: muted ? Self.muteCoral : .white,
            expandedStateText: muted ? "Muted" : "Unmuted",
            expandedDeviceName: inputName,
            key: muted ? "mic-muted" : "mic-unmuted"
        )
        presentSharedAudioHUD(
            state: state,
            accessibilityLabel: muted ? "\(inputName) muted" : "\(inputName) unmuted",
            forcePresent: forcePresent
        )
    }

    private func presentBoostHUD(enabled: Bool, forcePresent: Bool = false) {
        let outputName = activeOutputDisplayName
        let state = AudioHUDState(
            symbol: enabled ? "bolt.fill" : "bolt.slash.fill",
            symbolColor: enabled ? Self.boostAmber : .white,
            compactTrailingText: enabled ? "Boost On" : "Boost Off",
            compactTrailingColor: enabled ? Self.boostAmber : Color.white.opacity(0.80),
            expandedStateText: enabled ? "Boost On" : "Boost Off",
            expandedDeviceName: outputName,
            key: enabled ? "boost-on" : "boost-off"
        )
        presentSharedAudioHUD(
            state: state,
            accessibilityLabel: enabled ? "Boost Mode on for \(outputName)" : "Boost Mode off for \(outputName)",
            forcePresent: forcePresent
        )
    }

    private func presentFocusedAppVolumeHUD(app: DropletAudioApp, gain: Double) {
        guard !suppressHUD, let host else { return }
        guard liveActivityEnabled else { return }

        let nextState = FocusedAppVolumeHUDState(
            appPID: app.id,
            appName: app.name,
            appIcon: app.icon,
            gain: gain,
            isBoostMode: isBoostMode
        )
        focusedAppHUDState = nextState

        let now = CFAbsoluteTimeGetCurrent()
        // Avoid re-posting DropletHUDRequest on every 65ms repeat/rapid tap;
        // `@ObservedObject` updates the live slider immediately at 120fps, while re-presenting
        // every ~0.35s keeps Droppy's 1.6s auto-dismiss timer alive smoothly.
        let needsHostPresent = (now - lastFocusedHUDPresentTime) >= 0.35 || lastFocusedHUDPID != app.id
        guard needsHostPresent else { return }

        clearTransientCompactActivity()
        host.hud.dismiss(id: "aac.audio-state")

        let percent = Int((min(max(gain, 0), DropletBoostScaler.boostMax) * 100).rounded())
        let engineRef = self
        let request = DropletHUDRequest(
            id: "aac.focused-app-volume",
            duration: 1.6,
            priority: .high,
            accessibilityLabel: "\(app.name) volume \(percent) percent",
            isExpanded: true,
            expandedContentHeight: 36
        ) {
            FocusedAppVolumeHUDCompactStrip(engine: engineRef)
        } expanded: {
            FocusedAppVolumeHUDSliderView(engine: engineRef)
        }
        if host.hud.present(request) {
            lastFocusedHUDPresentTime = now
            lastFocusedHUDPID = app.id
        } else {
            lastFocusedHUDPresentTime = 0
        }
    }

    private func clearTransientCompactActivity() {
        transientCompactActivityTask?.cancel()
        transientCompactActivityTask = nil
        compactHUDFallbackTask?.cancel()
        compactHUDFallbackTask = nil
        if transientCompactActivity != nil {
            transientCompactActivity = nil
        }
    }

    /// Presents global audio feedback in the user's chosen style:
    /// - Compact: renders directly through the droplet's tight Live Activity surface (`preferredWidth: 68`)
    ///   so notifications and persistent Live Activity are pixel-identical in size and morph smoothly in place
    ///   (falling back to a compact HUD strip only if Droppy's Now Playing/Call holds the compact seat).
    /// - Expanded: presents the unified below-notch card via `DropletHUDRequest`.
    private func presentSharedAudioHUD(
        state nextState: AudioHUDState,
        accessibilityLabel: String,
        forcePresent: Bool = false
    ) {
        guard !suppressHUD, let host else { return }
        guard forcePresent || liveActivityEnabled else { return }

        withAnimation(DroppyAnimation.state) {
            hudState = nextState
        }

        host.hud.dismiss(id: "aac.focused-app-volume")
        lastFocusedHUDPresentTime = 0

        let engineRef = self
        switch liveActivityStyle {
        case .compact:
            host.hud.dismiss(id: "aac.audio-state")
            transientCompactActivityTask?.cancel()
            compactHUDFallbackTask?.cancel()

            withAnimation(DroppyAnimation.state) {
                transientCompactActivity = nextState
            }

            transientCompactActivityTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                guard !Task.isCancelled, let self else { return }
                withAnimation(DroppyAnimation.state) {
                    if self.transientCompactActivity == nextState {
                        self.transientCompactActivity = nil
                    }
                }
            }

            // If Droppy's own Now Playing / Call / Recording owns the notch so our Live Activity
            // couldn't take the `.compact` seat, fall back to a transient HUD strip so feedback is never lost.
            compactHUDFallbackTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 220_000_000)
                guard !Task.isCancelled, let self, let host = self.host else { return }
                guard self.liveActivityStyle == .compact,
                      self.transientCompactActivity == nextState,
                      self.currentLiveActivitySeat != .compact else { return }
                let request = DropletHUDRequest(
                    id: "aac.audio-state",
                    duration: 1.4,
                    priority: .high,
                    accessibilityLabel: accessibilityLabel
                ) {
                    AudioHUDLeadingWing(engine: engineRef)
                } trailing: {
                    AudioHUDTrailingWing(engine: engineRef)
                }
                host.hud.present(request)
            }

        case .expanded:
            clearTransientCompactActivity()
            let request = DropletHUDRequest(
                id: "aac.audio-state",
                duration: 1.9,
                priority: .high,
                accessibilityLabel: accessibilityLabel,
                isExpanded: true,
                expandedContentHeight: DroppyLiveActivityMetrics.cardContentHeight
            ) {
                HStack(spacing: DroppyLiveActivityMetrics.contentSpacing) {
                    AudioHUDLeadingWing(engine: engineRef)
                    Spacer(minLength: 0)
                    AudioHUDTrailingWing(engine: engineRef)
                }
            } expanded: {
                AudioHUDExpandedCard(engine: engineRef)
            }
            host.hud.present(request)
        }
    }

    private static func isInternalVirtualDeviceUID(_ uid: String) -> Bool {
        uid.hasPrefix("AdvancedAudioControl-")
            || uid.hasPrefix("FineTune-")
            || uid.hasPrefix("iordv.Droppy.")
            || uid.contains("RealAudioAnalyzer")
    }

    // MARK: - Low-Level Public CoreAudio & sysctl Helpers

    private func readAllAudioDeviceIDs() -> [AudioDeviceID] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = Array(repeating: AudioDeviceID(kAudioObjectUnknown), count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids
    }

    private func readDefaultDeviceID(isInput: Bool) -> AudioDeviceID {
        var addr = AudioObjectPropertyAddress(
            mSelector: isInput ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var devID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        _ = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &devID)
        return devID
    }

    private func readDefaultSystemOutputDeviceID() -> AudioDeviceID {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var devID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        _ = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &devID)
        return devID
    }

    @discardableResult
    private func setSystemDefaultDevice(_ deviceID: AudioDeviceID, isInput: Bool) -> Bool {
        var devID = deviceID
        var addr = AudioObjectPropertyAddress(
            mSelector: isInput ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, size, &devID)
        if !isInput {
            var sysID = deviceID
            var sysAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            _ = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &sysAddr, 0, nil, size, &sysID)
        }
        if status != noErr {
            host?.log.error("Failed to set default \(isInput ? "input" : "output") device \(deviceID) (OSStatus \(status))")
            return false
        }
        return readDefaultDeviceID(isInput: isInput) == deviceID
    }

    private func isDeviceAlive(_ deviceID: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &alive) == noErr && alive != 0
    }

    private func readDeviceUID(_ deviceID: AudioDeviceID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var unmanaged: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &unmanaged) == noErr else { return nil }
        return unmanaged?.takeRetainedValue() as String?
    }

    private func readDeviceName(_ deviceID: AudioDeviceID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var unmanaged: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &unmanaged) == noErr else { return nil }
        return unmanaged?.takeRetainedValue() as String?
    }

    private func readDeviceTransportType(_ deviceID: AudioDeviceID) -> UInt32 {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        _ = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &transport)
        return transport
    }

    private func streamChannelCount(deviceID: AudioDeviceID, isInput: Bool) -> Int {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: isInput ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private func readHardwareVolume(deviceID: AudioDeviceID, isInput: Bool) -> Float32 {
        let scope = isInput ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        var vAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var vol: Float32 = 1.0
        var size = UInt32(MemoryLayout<Float32>.size)
        if AudioObjectHasProperty(deviceID, &vAddr),
           AudioObjectGetPropertyData(deviceID, &vAddr, 0, nil, &size, &vol) == noErr {
            return min(max(vol, 0), 1)
        }
        var chAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: scope,
            mElement: 1
        )
        if AudioObjectHasProperty(deviceID, &chAddr),
           AudioObjectGetPropertyData(deviceID, &chAddr, 0, nil, &size, &vol) == noErr {
            return min(max(vol, 0), 1)
        }
        return 1.0
    }

    private func setHardwareVolume(deviceID: AudioDeviceID, isInput: Bool, scalar: Float32) {
        let scope = isInput ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        var clamped = min(max(scalar, 0), 1)
        let size = UInt32(MemoryLayout<Float32>.size)

        var vAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &vAddr) {
            _ = AudioObjectSetPropertyData(deviceID, &vAddr, 0, nil, size, &clamped)
            return
        }
        for ch: UInt32 in [1, 2] {
            var chAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: scope,
                mElement: ch
            )
            if AudioObjectHasProperty(deviceID, &chAddr) {
                _ = AudioObjectSetPropertyData(deviceID, &chAddr, 0, nil, size, &clamped)
            }
        }
    }

    private func readHardwareMute(deviceID: AudioDeviceID, isInput: Bool) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: isInput ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return false }
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &muted) == noErr && muted != 0
    }

    private func setHardwareMute(deviceID: AudioDeviceID, isInput: Bool, muted: Bool) {
        let scope = isInput ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        var val: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)

        var mainAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var settable: DarwinBoolean = false
        if AudioObjectHasProperty(deviceID, &mainAddr),
           AudioObjectIsPropertySettable(deviceID, &mainAddr, &settable) == noErr,
           settable.boolValue,
           AudioObjectSetPropertyData(deviceID, &mainAddr, 0, nil, size, &val) == noErr {
            return
        }

        // Try per-channel mute for devices without master mute (e.g. certain USB DACs / Bluetooth headsets)
        var appliedChannelMute = false
        for ch: UInt32 in [1, 2] {
            var chAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: scope,
                mElement: ch
            )
            var chSettable: DarwinBoolean = false
            if AudioObjectHasProperty(deviceID, &chAddr),
               AudioObjectIsPropertySettable(deviceID, &chAddr, &chSettable) == noErr,
               chSettable.boolValue,
               AudioObjectSetPropertyData(deviceID, &chAddr, 0, nil, size, &val) == noErr {
                appliedChannelMute = true
            }
        }
        if appliedChannelMute { return }

        // Fallback for devices that don't expose kAudioDevicePropertyMute: drop/restore scalar volume
        if muted {
            let current = readHardwareVolume(deviceID: deviceID, isInput: isInput)
            if current > 0.001 {
                preMuteVolumes[deviceID] = current
            }
            setHardwareVolume(deviceID: deviceID, isInput: isInput, scalar: 0.0)
        } else if let restored = preMuteVolumes.removeValue(forKey: deviceID) {
            setHardwareVolume(deviceID: deviceID, isInput: isInput, scalar: restored)
        }
    }

    private func readAudioProcessObjectList() -> [AudioObjectID] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var list = Array(repeating: AudioObjectID(kAudioObjectUnknown), count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &list) == noErr else {
            return []
        }
        return list
    }

    private func isProcessRunningAudio(_ objectID: AudioObjectID) -> Bool {
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)

        var outAddr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(objectID, &outAddr),
           AudioObjectGetPropertyData(objectID, &outAddr, 0, nil, &size, &running) == noErr,
           running != 0 {
            return true
        }

        // Matches FineTune's AudioProcessMonitor: WebKit / XPC audio helpers (e.g. Kaset)
        // can report kAudioProcessPropertyIsRunning == 1 even when IsRunningOutput lags or reports 0.
        var anyAddr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunning,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(objectID, &anyAddr),
           AudioObjectGetPropertyData(objectID, &anyAddr, 0, nil, &size, &running) == noErr,
           running != 0 {
            return true
        }
        return false
    }

    private func isProcessRunningInput(_ objectID: AudioObjectID) -> Bool {
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var inAddr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningInput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        return AudioObjectHasProperty(objectID, &inAddr)
            && AudioObjectGetPropertyData(objectID, &inAddr, 0, nil, &size, &running) == noErr
            && running != 0
    }

    private func readProcessInputDeviceUID(_ objectID: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyDevices,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(objectID, &addr) else { return nil }
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(objectID, &addr, 0, nil, &size) == noErr, size > 0 else { return nil }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devs = Array(repeating: AudioDeviceID(kAudioObjectUnknown), count: count)
        guard AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &devs) == noErr else { return nil }
        for devID in devs where devID != AudioDeviceID(kAudioObjectUnknown) {
            if let uid = readDeviceUID(devID), !Self.isInternalVirtualDeviceUID(uid) {
                return uid
            }
        }
        return nil
    }

    private func readProcessPID(_ objectID: AudioObjectID) -> pid_t? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &pid) == noErr, pid > 0 else { return nil }
        return pid
    }

    private func readProcessBundleID(_ objectID: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(objectID, &addr) else { return nil }
        var unmanaged: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &unmanaged) == noErr,
              let bundleID = unmanaged?.takeRetainedValue() as String?,
              !bundleID.isEmpty else { return nil }
        return bundleID
    }

    private static func stripHelperSuffix(from name: String) -> String {
        var trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in helperProcessSuffixes {
            if trimmed.count > suffix.count,
               trimmed.lowercased().hasSuffix(suffix.lowercased()) {
                trimmed = String(trimmed.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        return trimmed.isEmpty ? name : trimmed
    }

    /// Resolves any audio-producing process (including WebKit/WKWebView XPC services like
    /// "Kaset Graphics and Media", Safari Web Content, or Electron/Chromium helpers) back to its
    /// user-facing `.app` using 100% public AppKit, CoreAudio, and Darwin sysctl/libproc APIs.
    private func resolveHostApplication(
        for rawPID: pid_t,
        rawApp: NSRunningApplication?,
        caBundleID: String?,
        runningAppsByPID: [pid_t: NSRunningApplication],
        regularApps: [NSRunningApplication],
        accessoryApps: [NSRunningApplication]
    ) -> NSRunningApplication? {
        let prioritizedApps = regularApps + accessoryApps

        // 1. Walk up ancestor PIDs (handles Electron / Chromium / Firefox / Discord / SakuraCord helpers)
        var current = rawPID
        var visited = Set<pid_t>()
        while current > 1 && !visited.contains(current) {
            visited.insert(current)
            if let app = runningAppsByPID[current] ?? NSRunningApplication(processIdentifier: current),
               app.activationPolicy == .regular,
               app.bundleURL?.pathExtension == "app" {
                return app
            }
            guard let parent = parentPID(of: current), parent > 1, parent != current else { break }
            current = parent
        }

        // 2. Check enclosing `.app` bundle path on executableURL, bundleURL, or Darwin proc_pidpath
        var candidateURLs: [URL] = [rawApp?.executableURL, rawApp?.bundleURL].compactMap { $0 }
        if let execPath = executablePath(for: rawPID) {
            candidateURLs.append(URL(fileURLWithPath: execPath))
        }
        for url in candidateURLs {
            let comps = url.pathComponents
            if let appIdx = comps.firstIndex(where: { $0.hasSuffix(".app") }) {
                let outerPath = NSString.path(withComponents: Array(comps.prefix(through: appIdx)))
                let outerURL = URL(fileURLWithPath: outerPath).standardizedFileURL
                if let match = prioritizedApps.first(where: { $0.bundleURL?.standardizedFileURL == outerURL }) {
                    return match
                }
            }
        }

        // 3. Match WebKit / XPC helper display names (e.g. "Kaset Graphics and Media" -> "Kaset")
        let candidateNames = [rawApp?.localizedName, processName(for: rawPID)]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        for rawName in candidateNames {
            let baseName = Self.stripHelperSuffix(from: rawName)
            if let match = prioritizedApps.first(where: { app in
                if let loc = app.localizedName, loc.localizedCaseInsensitiveCompare(baseName) == .orderedSame {
                    return true
                }
                if let bundleName = app.bundleURL?.deletingPathExtension().lastPathComponent,
                   bundleName.localizedCaseInsensitiveCompare(baseName) == .orderedSame {
                    return true
                }
                return false
            }) {
                return match
            }
        }

        // 4. Match by bundle ID exact or prefix (e.g. "com.vendor.app.helper" -> "com.vendor.app")
        let candidateBundles = [caBundleID, rawApp?.bundleIdentifier].compactMap { $0 }
        for bid in candidateBundles {
            if let exact = prioritizedApps.first(where: { $0.bundleIdentifier == bid }) {
                return exact
            }
            if let prefixMatch = prioritizedApps.first(where: {
                guard let hostBID = $0.bundleIdentifier, !hostBID.isEmpty else { return false }
                return bid.hasPrefix(hostBID + ".")
            }) {
                return prefixMatch
            }
        }

        // 5. Fallback: return direct running app if it's a valid `.app` bundle (e.g. menu-bar apps like Klack)
        if let rawApp, rawApp.bundleURL?.pathExtension == "app" {
            return rawApp
        }
        return nil
    }

    private func executablePath(for pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
    }

    private func parentPID(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        let result = sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0)
        guard result == 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    private func processName(for pid: pid_t) -> String? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0 else { return nil }
        let name = withUnsafePointer(to: &info.kp_proc.p_comm) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) + 1) {
                String(cString: $0)
            }
        }
        return name.isEmpty ? nil : name
    }

    // MARK: - Preview Fixtures (Non-Interactive Harness / Settings Previews Only)

    public static let previewOutputDevices: [DropletAudioDevice] = [
        DropletAudioDevice(
            deviceID: 101,
            uid: "preview-macbook-speakers",
            name: "MacBook Pro Speaker",
            isInput: false,
            isBuiltIn: true,
            isHeadphones: false,
            isBluetooth: false,
            volume: 1.0,
            isMuted: false
        ),
        DropletAudioDevice(
            deviceID: 102,
            uid: "preview-edifier-w60",
            name: "EDIFIER W60",
            isInput: false,
            isBuiltIn: false,
            isHeadphones: true,
            isBluetooth: true,
            volume: 0.60,
            isMuted: false
        )
    ]

    public static let previewInputDevices: [DropletAudioDevice] = [
        DropletAudioDevice(
            deviceID: 201,
            uid: "preview-macbook-mic",
            name: "MacBook Pro Microphone",
            isInput: true,
            isBuiltIn: true,
            isHeadphones: false,
            isBluetooth: false,
            volume: 0.80,
            isMuted: false
        )
    ]

    public static var previewApps: [DropletAudioApp] {
        [
            DropletAudioApp(
                id: 9001,
                processObjectIDs: [],
                persistenceID: "net.whatsapp.WhatsApp",
                name: "WhatsApp",
                bundleID: "net.whatsapp.WhatsApp",
                icon: makePreviewAppBadge(symbol: "phone.bubble.fill", color: NSColor(red: 0.14, green: 0.82, blue: 0.36, alpha: 1)),
                gain: 0.85,
                isMuted: false,
                routedDeviceUID: "preview-macbook-speakers",
                eq: DropletThreeBandEQ(lowDB: 3.5, midDB: -1.5, highDB: 4.0)
            ),
            DropletAudioApp(
                id: 9002,
                processObjectIDs: [],
                persistenceID: "com.spotify.client",
                name: "Spotify",
                bundleID: "com.spotify.client",
                icon: makePreviewAppBadge(symbol: "music.note", color: NSColor(red: 0.11, green: 0.73, blue: 0.33, alpha: 1)),
                gain: 0.75,
                isMuted: false,
                routedDeviceUID: nil,
                eq: DropletThreeBandEQ(lowDB: 2.0, midDB: 0.0, highDB: 1.5)
            ),
            DropletAudioApp(
                id: 9003,
                processObjectIDs: [],
                persistenceID: "com.hnc.Discord",
                name: "Discord",
                bundleID: "com.hnc.Discord",
                icon: makePreviewAppBadge(symbol: "headphones", color: NSColor(red: 0.35, green: 0.40, blue: 0.95, alpha: 1)),
                gain: 0.75,
                isMuted: false,
                routedDeviceUID: "preview-edifier-w60",
                eq: .flat
            )
        ]
    }

    public static var previewInputApps: [DropletInputApp] {
        [
            DropletInputApp(
                pid: 9003,
                processObjectIDs: [],
                persistenceID: "com.hnc.Discord",
                name: "Discord",
                bundleID: "com.hnc.Discord",
                icon: makePreviewAppBadge(symbol: "headphones", color: NSColor(red: 0.35, green: 0.40, blue: 0.95, alpha: 1)),
                assignedInputUID: "preview-macbook-mic",
                activeInputDeviceUID: "preview-macbook-mic",
                isCapturingInput: true,
                isFrontmost: true
            ),
            DropletInputApp(
                pid: 9001,
                processObjectIDs: [],
                persistenceID: "net.whatsapp.WhatsApp",
                name: "WhatsApp",
                bundleID: "net.whatsapp.WhatsApp",
                icon: makePreviewAppBadge(symbol: "phone.bubble.fill", color: NSColor(red: 0.14, green: 0.82, blue: 0.36, alpha: 1)),
                assignedInputUID: nil,
                activeInputDeviceUID: nil,
                isCapturingInput: false,
                isFrontmost: false
            )
        ]
    }

    private static func makePreviewAppBadge(symbol: String, color: NSColor) -> NSImage {
        let size = NSSize(width: 24, height: 24)
        let image = NSImage(size: size, flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect).fill()
            let cfg = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
                .applying(.init(paletteColors: [.white]))
            if let sym = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(cfg) {
                let symSize = sym.size
                let target = NSRect(
                    x: (rect.width - symSize.width) / 2,
                    y: (rect.height - symSize.height) / 2,
                    width: symSize.width,
                    height: symSize.height
                )
                sym.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1)
            }
            return true
        }
        image.isTemplate = false
        return image
    }
}
