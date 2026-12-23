//
//  AdvancedAudioControlDroplet.swift
//  AdvancedAudioControl
//
//  DroppyKit entry point for the Advanced Audio Control Droplet (FineTune CoreAudio fork
//  + Droppy Preferred Devices prioritization in Settings).
//  - Shelf Widget: notch-wrapped 4-button top bar + audio sliders capped at ~2.5 items with a clean fade
//  - Expanded Surface: notch-wrapped 4-button top bar + full dynamic-growth mixer for all apps & EQ
//    (opened via shortcut, Settings, or MCP — no expand button clutter in the shelf widget)
//

import AppKit
import Combine
import DroppyKit
import SwiftUI

/// The class Droppy's loader instantiates, named in the bundle's `NSPrincipalClass`.
@objc(AdvancedAudioControlPrincipal)
public final class AdvancedAudioControlPrincipal: NSObject, DropletPrincipal {
    public override init() { super.init() }

    @MainActor public func makeDroplet() -> AnyObject { AdvancedAudioControlDroplet() }
}

/// Advanced Audio Control droplet.
@MainActor
public final class AdvancedAudioControlDroplet: NSObject, ObservableObject, Droplet {
    public nonisolated static let id: DropletID = "advanced-audio-control"
    public static let mixerWidgetID: ShelfWidgetID = "advanced-audio-control"
    public static let mixerExpandedSurfaceID: ExpandedSurfaceID = "audio-mixer"

    private var host: DropletHost?
    let engine = DropletAudioEngine()
    private var layoutInvalidationCancellables: Set<AnyCancellable> = []
    private var activePresentation: ExpandedSurfacePresentation?

    public func activate(host: DropletHost) throws {
        self.host = host
        engine.activate(host: host)

        // Only broadcast layout/size changes on structural UI transitions (never on live audio metering!)
        // so Droppy's ExpandedSurface host never churns or breaks the live waveform when opened via shortcut.
        let deviceCounts = Publishers.CombineLatest(
            engine.$outputDevices.map(\.count).removeDuplicates(),
            engine.$inputDevices.map(\.count).removeDuplicates()
        )
        Publishers.CombineLatest4(
            engine.$apps.map(\.count).removeDuplicates(),
            deviceCounts,
            engine.$selectedControlTab.removeDuplicates(),
            Publishers.CombineLatest(
                engine.$isEQMode.removeDuplicates(),
                engine.$selectedEQAppID.removeDuplicates()
            )
        )
        .dropFirst()
        .sink { [weak self] _, _, _, _ in
            guard let self else { return }
            self.objectWillChange.send()
            self.host?.shelf.invalidateLayout(for: Self.mixerWidgetID)
        }
        .store(in: &layoutInvalidationCancellables)

        registerShortcuts(with: host)
        host.log.info("Advanced Audio Control activated")
    }

    public func deactivate() {
        layoutInvalidationCancellables.removeAll()
        if activePresentation != nil {
            host?.notchSurface.dismissExpandedSurface(Self.mixerExpandedSurfaceID)
            activePresentation = nil
        }
        engine.deactivate()
        host = nil
    }

    // MARK: - Actions & Shortcuts

    private func registerShortcuts(with host: DropletHost) {
        host.shortcuts.register(
            id: "open-audio-mixer",
            title: "Open Advanced Audio Control",
            defaultShortcut: nil
        ) { [weak self] in
            self?.toggleExpandedMixer()
        }

        host.shortcuts.register(
            id: "toggle-global-mute",
            title: "Toggle Global Mute",
            defaultShortcut: nil
        ) { [weak self] in
            withAnimation(DroppyAnimation.state) {
                self?.engine.toggleGlobalMute()
            }
        }

        host.shortcuts.register(
            id: "toggle-mic-mute",
            title: "Toggle Microphone Mute",
            defaultShortcut: nil
        ) { [weak self] in
            withAnimation(DroppyAnimation.state) {
                self?.engine.toggleMicMute()
            }
        }

        host.shortcuts.register(
            id: "toggle-boost-mode",
            title: "Toggle 200% Boost Mode",
            defaultShortcut: nil
        ) { [weak self] in
            withAnimation(DroppyAnimation.state) {
                self?.engine.isBoostMode.toggle()
            }
        }
    }

    func openExpandedMixer(triggersHaptic: Bool = true) {
        guard let host else { return }
        engine.refreshAudioApps()
        if engine.isEQMode, let eqPID = engine.selectedEQAppID {
            engine.ensureSpectrumTap(for: eqPID)
        }
        let req = ExpandedSurfacePresentationRequest(
            surfaceID: Self.mixerExpandedSurfaceID,
            opensShelf: true,
            autoCollapseGrace: nil,
            triggersHaptic: triggersHaptic
        )
        activePresentation = host.notchSurface.presentExpandedSurface(req)
    }

    func toggleExpandedMixer() {
        let isCurrentlyPresented = host?.notchSurface.expandedState.current?.surfaceID == Self.mixerExpandedSurfaceID
            && host?.notchSurface.expandedState.current?.dropletID == Self.id
        if isCurrentlyPresented {
            dismissExpandedMixer()
        } else {
            activePresentation = nil
            openExpandedMixer()
        }
    }

    func dismissExpandedMixer() {
        host?.notchSurface.dismissExpandedSurface(Self.mixerExpandedSurfaceID)
        activePresentation = nil
    }

    private func scopedStorage<Content: View>(_ view: Content) -> AnyView {
        if let defaults = host?.preferences.userDefaults {
            return AnyView(view.defaultAppStorage(defaults))
        }
        return AnyView(view)
    }
}

// MARK: - Shelf Widget
// - Opened solo (`single`): Full notch-wrapped Expanded View (grows dynamically with apps + inline EQ)
// - Placed on the shelf (`split`): Just the audio sliders (~2.5 items with a clean bottom fade)

extension AdvancedAudioControlDroplet: ShelfWidgetCompositionProviding {
    /// Exact skinniest card width that keeps both 2-button wings (`besideExtent: 60pt`) cleanly beside the notch
    /// while preserving the full 242.5pt live EQ waveform width without shrinking it.
    private var skinnyExpandedWidth: CGFloat {
        guard let geometry = host?.environment.notchGeometry else { return 332 }
        if geometry.cutout == .none {
            return 316
        }
        // Droppy's exact wrap rule: (cardWidth - cutoutWidth) / 2 - 5 >= besideExtent (60)
        return max(316, ceil(geometry.closedWidth + 132))
    }

    public var widgetDescriptors: [ShelfWidgetDescriptor] {
        let activeDevices = engine.selectedControlTab == .output ? engine.outputDevices : engine.inputDevices
        let deviceCount = min(max(activeDevices.count, 1), 4)
        let appCount = max(engine.apps.count, 1)
        let visibleApps = min(appCount, 5)
        let devicesHeight = CGFloat(deviceCount) * 36 + CGFloat(max(deviceCount - 1, 0)) * 6
        let appsHeight = CGFloat(visibleApps) * 36 + CGFloat(max(visibleApps - 1, 0)) * 7
        let eqExtra: CGFloat = (engine.isEQMode && engine.selectedEQAppID != nil) ? 204 : 0
        let soloHeight = min(max(34 + 10 + devicesHeight + 10 + 22 + 14 + appsHeight + eqExtra + 8, 180), 500)

        let totalSplitSliders = engine.outputDevices.count + engine.apps.count
        let splitHeight: CGFloat = {
            if totalSplitSliders <= 1 { return 36 }
            if totalSplitSliders == 2 { return 79 }
            return 104 // ~2.5 audio sliders with clean bottom fade
        }()

        return [
            ShelfWidgetDescriptor(
                id: Self.mixerWidgetID,
                title: "Advanced Audio Control",
                systemImage: "speaker.wave.2.fill",
                layoutTraits: ShelfWidgetLayoutTraits(
                    single: ShelfWidgetModeSize(
                        width: skinnyExpandedWidth,
                        height: .fitting(range: soloHeight...500)
                    ),
                    split: ShelfWidgetModeSize(
                        width: 240,
                        height: .fitting(range: splitHeight...108)
                    ),
                    splitMinimumWidth: 190,
                    // Pushes the 2 left controls + 2 right controls (28 + 4 + 28 = 60pt each wing) up beside the notch
                    header: ShelfWidgetHeaderTraits(
                        height: DroppyWidgetMetrics.single.headerHeight,
                        besideExtent: 60
                    )
                )
            )
        ]
    }

    public func makeWidgetContent(_ id: ShelfWidgetID, layout: ShelfWidgetLayout) -> AnyView {
        scopedStorage(
            AudioControlShelfWidget(
                engine: engine,
                layout: layout,
                onOpenExpanded: { [weak self] in
                    self?.openExpandedMixer()
                }
            )
        )
    }

    public func makeWidgetSettingsPopover(_ id: ShelfWidgetID) -> AnyView? { nil }
}

// MARK: - Expanded Surface (Notch-Wrapped Controls + Full Auto-Growing Mixer)

extension AdvancedAudioControlDroplet: ExpandedSurfaceHosting, ExpandedSurfaceProviding {
    public var expandedSurfaceProvider: (any ExpandedSurfaceProviding)? { self }

    public var expandedSurfaces: [ExpandedSurfaceDescriptor] {
        [
            ExpandedSurfaceDescriptor(
                id: Self.mixerExpandedSurfaceID,
                title: "Advanced Audio Control",
                systemImage: "speaker.wave.2.fill",
                // Suppress autoCollapse so opening via global shortcut stays open until the user clicks outside,
                // swipes up, or presses the shortcut again.
                suppresses: [.shelfWidgets, .favoritesBar, .floatingNavLane, .autoCollapse],
                header: ShelfWidgetHeaderTraits(
                    height: DroppyWidgetMetrics.single.headerHeight,
                    besideExtent: 60
                )
            )
        ]
    }

    public func makeExpandedSurfaceView(_ id: ExpandedSurfaceID, context: ExpandedSurfaceContext) -> AnyView {
        guard id == Self.mixerExpandedSurfaceID else { return AnyView(EmptyView()) }
        return scopedStorage(
            AudioControlExpandedView(
                engine: engine,
                context: context
            )
        )
    }

    public func expandedSurfaceSize(_ id: ExpandedSurfaceID, fitting proposal: ExpandedSurfaceSizeProposal) -> CGSize? {
        guard id == Self.mixerExpandedSurfaceID else { return nil }
        let deviceCount = min(max(engine.selectedControlTab == .output ? engine.outputDevices.count : engine.inputDevices.count, 1), 4)
        let appCount = min(max(engine.apps.count, 1), 5)
        let devicesHeight = CGFloat(deviceCount) * 36 + CGFloat(max(deviceCount - 1, 0)) * 6
        let appsHeight = CGFloat(appCount) * 36 + CGFloat(max(appCount - 1, 0)) * 7
        let eqExtraHeight: CGFloat = (engine.isEQMode && engine.selectedEQAppID != nil) ? 206 : 0

        let desiredWidth = min(skinnyExpandedWidth, proposal.maximumSize.width)
        let desiredHeight = min(
            36 + 20 + devicesHeight + 36 + appsHeight + eqExtraHeight + 20,
            proposal.maximumSize.height
        )
        return CGSize(width: desiredWidth, height: max(204, desiredHeight))
    }

    public func expandedSurfaceDidDismiss(
        _ id: ExpandedSurfaceID,
        presentation: ExpandedSurfacePresentation,
        reason: ExpandedSurfaceDismissalReason
    ) {
        if activePresentation?.id == presentation.id {
            activePresentation = nil
        }
    }
}

// MARK: - Settings Pane & Sub-Pages (Preferred Devices strictly in Settings)

extension AdvancedAudioControlDroplet: SettingsPaneProviding, SettingsPagesProviding {
    public var settingsSearchEntries: [SettingsSearchEntry] {
        [
            SettingsSearchEntry(title: "Output per app", keywords: ["routing", "app", "speakers", "headphones", "global master"]),
            SettingsSearchEntry(title: "Preferred devices", keywords: ["priority", "automatic", "output order", "input order", "switch"]),
            SettingsSearchEntry(title: "Equalizer & Boost", keywords: ["eq", "boost", "200%", "limiter", "low", "mid", "high"])
        ]
    }

    public func makeSettingsPane(context: SettingsPaneContext) -> AnyView {
        scopedStorage(
            AudioControlSettingsPane(
                engine: engine,
                onOpenShortcuts: { [weak self] in
                    self?.host?.workspace.openShortcuts()
                },
                onOpenMixer: { [weak self] in
                    self?.openExpandedMixer()
                }
            )
        )
    }

    public func makeSettingsPage(id: String, context: SettingsPaneContext) -> AnyView? {
        switch id {
        case AudioControlSettingsPageID.preferredDevices:
            return scopedStorage(PreferredDevicesSettingsPage(engine: engine))
        case AudioControlSettingsPageID.outputPerApp:
            return scopedStorage(OutputPerAppSettingsPage(engine: engine))
        case AudioControlSettingsPageID.equalizerBoost:
            return scopedStorage(EqualizerBoostSettingsPage(engine: engine))
        default:
            return nil
        }
    }
}

// MARK: - MCP Tools

extension AdvancedAudioControlDroplet: MCPToolProviding {
    public var mcpTools: [DropletMCPTool] {
        [
            DropletMCPTool(
                name: "get_audio_state",
                title: "Get audio mixer state",
                summary: "Returns output devices, input devices, active audio apps, Global Master, Boost Mode, and Preferred Devices priority lists as JSON."
            ),
            DropletMCPTool(
                name: "set_boost_mode",
                title: "Set Boost Mode",
                summary: "Enables or disables 200% Boost Mode. Takes {\"enabled\": true|false}.",
                inputSchemaJSON: #"{"type":"object","properties":{"enabled":{"type":"boolean"}},"required":["enabled"]}"#
            ),
            DropletMCPTool(
                name: "set_app_volume",
                title: "Set application volume",
                summary: "Sets an active app's volume percentage (0-200) by app name. Takes {\"app\": \"Spotify\", \"percent\": 75}.",
                inputSchemaJSON: #"{"type":"object","properties":{"app":{"type":"string"},"percent":{"type":"number","minimum":0,"maximum":200}},"required":["app","percent"]}"#
            ),
            DropletMCPTool(
                name: "set_global_mute",
                title: "Set Global Mute",
                summary: "Mutes or unmutes global master audio output. Takes {\"muted\": true|false}.",
                inputSchemaJSON: #"{"type":"object","properties":{"muted":{"type":"boolean"}},"required":["muted"]}"#
            ),
            DropletMCPTool(
                name: "set_mic_mute",
                title: "Set Microphone Mute",
                summary: "Mutes or unmutes the active microphone input. Takes {\"muted\": true|false}.",
                inputSchemaJSON: #"{"type":"object","properties":{"muted":{"type":"boolean"}},"required":["muted"]}"#
            ),
            DropletMCPTool(
                name: "set_preferred_auto_switch",
                title: "Toggle automatic preferred device switching",
                summary: "Enables or disables automatic switching to preferred devices on connect/disconnect. Takes {\"enabled\": true|false}.",
                inputSchemaJSON: #"{"type":"object","properties":{"enabled":{"type":"boolean"}},"required":["enabled"]}"#
            )
        ]
    }

    public func performMCPTool(named name: String, argumentsJSON: String) async throws -> String {
        let data = Data(argumentsJSON.utf8)
        let args = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]

        switch name {
        case "get_audio_state":
            let payload: [String: Any] = [
                "boostMode": engine.isBoostMode,
                "eqMode": engine.isEQMode,
                "globalMuted": engine.isGlobalMuted,
                "micMuted": engine.isMicMuted,
                "activeOutputUID": engine.activeOutputUID,
                "activeInputUID": engine.activeInputUID,
                "globalMasterUID": engine.resolvedGlobalMasterUID,
                "autoSwitchPreferredDevices": engine.autoSwitchPreferredDevices,
                "outputPriorityOrder": engine.outputPriorityOrder,
                "inputPriorityOrder": engine.inputPriorityOrder,
                "outputs": engine.outputDevices.map { [
                    "uid": $0.uid,
                    "name": $0.name,
                    "percent": Int(($0.volume * 100).rounded()),
                    "muted": $0.isMuted
                ] },
                "inputs": engine.inputDevices.map { [
                    "uid": $0.uid,
                    "name": $0.name,
                    "percent": Int(($0.volume * 100).rounded()),
                    "muted": $0.isMuted
                ] },
                "apps": engine.apps.map { app -> [String: Any] in
                    let diag = engine.tapDiagnostics(for: app.id)
                    return [
                        "name": app.name,
                        "pid": Int(app.id),
                        "percent": Int((app.gain * 100).rounded()),
                        "muted": app.isMuted,
                        "routedDeviceUID": app.routedDeviceUID as Any,
                        "tapActive": diag.active,
                        "tapPeak": (diag.peak * 1000).rounded() / 1000,
                        "spectrumMax": (diag.maxBar * 1000).rounded() / 1000
                    ]
                },
                "lastTapError": engine.lastTapError as Any
            ]
            let json = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            return String(decoding: json, as: UTF8.self)

        case "set_boost_mode":
            guard let enabled = args["enabled"] as? Bool else {
                throw NSError(domain: "AdvancedAudioControl", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing boolean 'enabled'"])
            }
            engine.isBoostMode = enabled
            return "{\"boostMode\": \(enabled)}"

        case "set_app_volume":
            guard let appName = args["app"] as? String,
                  let percent = args["percent"] as? Double else {
                throw NSError(domain: "AdvancedAudioControl", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing 'app' string or 'percent' number"])
            }
            guard let match = engine.apps.first(where: { $0.name.localizedCaseInsensitiveContains(appName) }) else {
                throw NSError(domain: "AdvancedAudioControl", code: 3, userInfo: [NSLocalizedDescriptionKey: "No active audio app matching '\(appName)'"])
            }
            engine.setAppVolume(pid: match.id, gain: min(max(percent / 100.0, 0), 2.0))
            return "{\"app\": \"\(match.name)\", \"percent\": \(Int(min(max(percent, 0), 200).rounded()))}"

        case "set_global_mute":
            guard let muted = args["muted"] as? Bool else {
                throw NSError(domain: "AdvancedAudioControl", code: 5, userInfo: [NSLocalizedDescriptionKey: "Missing boolean 'muted'"])
            }
            engine.setGlobalMute(muted)
            return "{\"globalMuted\": \(muted)}"

        case "set_mic_mute":
            guard let muted = args["muted"] as? Bool else {
                throw NSError(domain: "AdvancedAudioControl", code: 6, userInfo: [NSLocalizedDescriptionKey: "Missing boolean 'muted'"])
            }
            engine.setMicMute(muted)
            return "{\"micMuted\": \(muted)}"

        case "set_preferred_auto_switch":
            guard let enabled = args["enabled"] as? Bool else {
                throw NSError(domain: "AdvancedAudioControl", code: 4, userInfo: [NSLocalizedDescriptionKey: "Missing boolean 'enabled'"])
            }
            engine.autoSwitchPreferredDevices = enabled
            return "{\"autoSwitchPreferredDevices\": \(enabled)}"

        default:
            throw NSError(domain: "AdvancedAudioControl", code: 404, userInfo: [NSLocalizedDescriptionKey: "Unknown tool '\(name)'"])
        }
    }
}
