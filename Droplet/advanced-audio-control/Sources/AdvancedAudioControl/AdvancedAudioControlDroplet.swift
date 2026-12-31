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
@_weakLinked import DroppyKit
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
    private let liveActivitySubject = CurrentValueSubject<LiveActivityState?, Never>(nil)
    private var currentLiveActivitySeat: DropletLiveActivitySeat = .none(.idle)

    public func activate(host: DropletHost) throws {
        self.host = host
        engine.activate(host: host)

        // Only broadcast layout/size changes on structural UI transitions (never on live audio metering!)
        // so Droppy's ExpandedSurface host never churns or breaks the live waveform when opened via shortcut.
        engine.layoutDidChange
            .sink { [weak self] in
                guard let self else { return }
                self.objectWillChange.send()
                self.host?.shelf.invalidateLayout(for: Self.mixerWidgetID)
            }
            .store(in: &layoutInvalidationCancellables)

        // Live Activity beside the notch:
        // - Persistent for active Audio Mute & Mic Mute (NEVER persistent for Boost)
        // - Also carries 1.6s transient Compact notifications so notifications and Live Activity
        //   share the exact tight Live Activity width with zero size jump.
        engine.liveActivityDidChange
            .sink { [weak self] in
                self?.syncMuteLiveActivity()
            }
            .store(in: &layoutInvalidationCancellables)

        syncMuteLiveActivity()
        registerShortcuts(with: host)
        host.log.info("Advanced Audio Control activated")
    }

    public func deactivate() {
        layoutInvalidationCancellables.removeAll()
        liveActivitySubject.send(nil)
        if activePresentation != nil {
            host?.notchSurface.dismissExpandedSurface(Self.mixerExpandedSurfaceID)
            activePresentation = nil
        }
        engine.deactivate()
        host = nil
    }

    private func syncMuteLiveActivity() {
        guard engine.shouldPublishLiveActivity else {
            if liveActivitySubject.value != nil {
                liveActivitySubject.send(nil)
            }
            return
        }

        let nextState = LiveActivityState(
            priority: .status,
            kind: .custom,
            accessibilityTitle: "Audio Control",
            accessibilityValue: { [weak engine] in engine?.liveActivityAccessibilityValue ?? "" },
            isInteractive: false,
            joinsPersistentActivitySet: true,
            compactPresentation: CompactLiveActivityPresentationMetadata(
                id: "aac.mute-status",
                accessibilityLabel: "Audio Control",
                accessibilityValue: "",
                preferredWidth: 68
            ),
            expandedWidgetID: Self.mixerWidgetID.rawValue
        )
        if liveActivitySubject.value != nextState {
            liveActivitySubject.send(nextState)
        }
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
            title: "Toggle Mic Mute",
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

        host.shortcuts.register(
            id: "increase-focused-app-volume",
            title: "Increase Focused App Volume",
            defaultShortcut: nil
        ) { [weak self] in
            self?.engine.handleFocusedAppVolumeShortcut(
                shortcutID: "increase-focused-app-volume",
                isIncrease: true
            )
        }

        host.shortcuts.register(
            id: "decrease-focused-app-volume",
            title: "Decrease Focused App Volume",
            defaultShortcut: nil
        ) { [weak self] in
            self?.engine.handleFocusedAppVolumeShortcut(
                shortcutID: "decrease-focused-app-volume",
                isIncrease: false
            )
        }
    }

    func openExpandedMixer(triggersHaptic: Bool = true) {
        guard let host else { return }
        engine.scheduleRefreshAudioApps(immediate: true)
        if let eqTarget = engine.selectedEQTarget, engine.equalizerAppearance == .liveWaveform {
            engine.ensureSpectrumTaps(for: eqTarget)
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

    /// Exact natural content height of `AudioControlMixerContent` so the notch chin hugs
    /// the bottom card with zero excess black margin and resizes pill-by-pill as audio apps
    /// appear, disappear, switch tabs, or toggle the inline 3-band EQ (Master or per-app).
    private func exactMixerHeight(forWidth cardWidth: CGFloat) -> CGFloat {
        let eqCardWidth = max(cardWidth - 14, 240)
        // InlineThreeBandEqualizerView: 10pt top + graph (width / 2.02) + 18pt labels + 10pt bottom + 7pt VStack gap
        let singleEQHeight: CGFloat = floor(eqCardWidth / 2.02) + 45

        let hasMasterEQ = engine.selectedControlTab == .output
            && engine.selectedEQTarget == .master
            && !engine.outputDevices.isEmpty

        let activeDevices = engine.selectedControlTab == .output ? engine.outputDevices : engine.inputDevices
        let baseDevicesHeight: CGFloat
        if activeDevices.count > 4 {
            baseDevicesHeight = 96
        } else {
            let deviceCount = max(activeDevices.count, 1)
            baseDevicesHeight = CGFloat(deviceCount) * 36 + CGFloat(max(deviceCount - 1, 0)) * 6
        }
        let devicesHeight = baseDevicesHeight + (hasMasterEQ ? singleEQHeight : 0)

        if engine.selectedControlTab == .input {
            let inputAppCount = engine.inputApps.count
            let inputAppsInnerHeight: CGFloat
            if inputAppCount == 0 {
                inputAppsInnerHeight = 36
            } else if inputAppCount > 5 {
                inputAppsInnerHeight = 210
            } else {
                inputAppsInnerHeight = CGFloat(inputAppCount) * 36
                    + CGFloat(max(inputAppCount - 1, 0)) * 7
            }
            // VStack(spacing: 8): header(34) + gap(8) + devices + gap(8) + App Inputs header(17+5) + card pad(14) + rows
            return 34 + 8 + devicesHeight + 8 + 22 + 14 + inputAppsInnerHeight
        }

        let hasAppEQ: Bool = {
            guard case .app(let eqID) = engine.selectedEQTarget else { return false }
            return engine.apps.contains(where: { $0.id == eqID })
        }()
        let eqBlockHeight: CGFloat = hasAppEQ ? singleEQHeight : 0

        let appCount = engine.apps.count
        let scrollThreshold = (hasAppEQ || hasMasterEQ) ? 3 : 5
        let appsInnerHeight: CGFloat
        if appCount == 0 {
            appsInnerHeight = 36
        } else if appCount > scrollThreshold {
            appsInnerHeight = hasAppEQ ? 320 : (hasMasterEQ ? 140 : 210)
        } else {
            appsInnerHeight = CGFloat(appCount) * 36
                + CGFloat(max(appCount - 1, 0)) * 7
                + eqBlockHeight
        }

        // VStack(spacing: 8): header(34) + gap(8) + devices + gap(8) + Apps header(13+5) + card pad(14) + appsInner
        return 34 + 8 + devicesHeight + 8 + 18 + 14 + appsInnerHeight
    }

    public var widgetDescriptors: [ShelfWidgetDescriptor] {
        let width = skinnyExpandedWidth
        let soloHeight = min(max(exactMixerHeight(forWidth: width), 84), 464)

        let totalSplitSliders = engine.outputDevices.count + engine.apps.count
        let hasSplitDivider = !engine.outputDevices.isEmpty && !engine.apps.isEmpty
        let splitHeight: CGFloat = {
            if totalSplitSliders <= 1 { return 36 }
            if totalSplitSliders == 2 { return hasSplitDivider ? 89 : 79 }
            return 104 // ~2.5 audio sliders + system/app divider with clean bottom fade
        }()

        return [
            ShelfWidgetDescriptor(
                id: Self.mixerWidgetID,
                title: "Advanced Audio Control",
                systemImage: "speaker.wave.2.fill",
                layoutTraits: ShelfWidgetLayoutTraits(
                    single: ShelfWidgetModeSize(
                        width: width,
                        contentHeight: soloHeight
                    ),
                    split: ShelfWidgetModeSize(
                        width: 240,
                        contentHeight: splitHeight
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

// MARK: - Native Command Center Tile (DroppyKit 1.35.0)

extension AdvancedAudioControlDroplet: CommandCenterTileProviding {
    private static let appsTileID = DropletCommandCenterTileID("audio-apps-tile")
    private static let mixerTileID = DropletCommandCenterTileID("audio-mixer-tile")
    private static let eqTileID = DropletCommandCenterTileID("audio-eq-tile")

    public var commandCenterTiles: [DropletCommandCenterTileDescriptor] {
        [
            DropletCommandCenterTileDescriptor(
                id: Self.appsTileID,
                title: "App Volumes",
                subtitle: "Per-app audio levels & routing",
                systemImage: "waveform",
                supportedSizes: [.large, .hero],
                defaultSize: .large,
                supportsIslandCompact: false,
                supportsDetailPopover: false
            ),
            DropletCommandCenterTileDescriptor(
                id: Self.mixerTileID,
                title: "Audio Devices",
                subtitle: "Output & Source switching",
                systemImage: "speaker.wave.2.fill",
                supportedSizes: [.large, .hero],
                defaultSize: .large,
                supportsIslandCompact: false,
                supportsDetailPopover: false
            ),
            DropletCommandCenterTileDescriptor(
                id: Self.eqTileID,
                title: "Equalizer",
                subtitle: "Master & App EQ",
                systemImage: "slider.vertical.3",
                supportedSizes: [.large, .hero],
                defaultSize: .large,
                supportsIslandCompact: false,
                supportsDetailPopover: false
            )
        ]
    }

    public func makeCommandCenterTileView(
        _ tileID: DropletCommandCenterTileID,
        context: DropletCommandCenterTileContext
    ) -> AnyView {
        if tileID == Self.appsTileID {
            return scopedStorage(
                AudioControlAppsTileView(
                    engine: engine,
                    context: context
                )
            )
        }
        if tileID == Self.eqTileID {
            return scopedStorage(
                AudioControlEqualizerTileView(
                    engine: engine,
                    context: context
                )
            )
        }
        return scopedStorage(
            AudioControlCommandCenterTileView(
                engine: engine,
                context: context
            )
        )
    }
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
        let desiredWidth = min(skinnyExpandedWidth, proposal.maximumSize.width)
        let naturalHeight = exactMixerHeight(forWidth: desiredWidth)
        let desiredHeight = min(max(84, naturalHeight), proposal.maximumSize.height)
        return CGSize(width: desiredWidth, height: desiredHeight)
    }

    public func expandedSurfaceDidDismiss(
        _ id: ExpandedSurfaceID,
        presentation: ExpandedSurfacePresentation,
        reason: ExpandedSurfaceDismissalReason
    ) {
        if activePresentation?.id == presentation.id {
            activePresentation = nil
        }
        engine.closeEqualizerIfOpen()
    }
}

// MARK: - Live Activity (Persistent Audio Mute & Mic Mute Beside Notch — Never Boost)

extension AdvancedAudioControlDroplet: LiveActivityProviding {
    public var liveActivityState: AnyPublisher<LiveActivityState?, Never> {
        liveActivitySubject.eraseToAnyPublisher()
    }

    public func liveActivitySeatDidChange(_ seat: DropletLiveActivitySeat) {
        currentLiveActivitySeat = seat
        engine.currentLiveActivitySeat = seat
    }

    public func makeCompactLeading(context: CompactLiveActivityContext) -> AnyView {
        scopedStorage(AudioMuteLiveActivityLeading(engine: engine, context: context))
    }

    public func makeCompactTrailing(context: CompactLiveActivityContext) -> AnyView {
        scopedStorage(AudioMuteLiveActivityTrailing(engine: engine, context: context))
    }

    public func makeCompanionCompact(context: CompactLiveActivityContext) -> AnyView {
        scopedStorage(AudioMuteCompanionMark(engine: engine, context: context))
    }
}

// MARK: - Settings Pane & Sub-Pages (Preferred Devices strictly in Settings)

extension AdvancedAudioControlDroplet: SettingsPaneProviding, SettingsPagesProviding {
    public var settingsSearchEntries: [SettingsSearchEntry] {
        [
            SettingsSearchEntry(title: "Output & input per app", keywords: ["routing", "app", "speakers", "headphones", "microphone", "mic", "input", "global master"]),
            SettingsSearchEntry(title: "Preferred devices", keywords: ["priority", "automatic", "output order", "input order", "switch"]),
            SettingsSearchEntry(title: "Equalizer & Boost", keywords: ["eq", "boost", "200%", "limiter", "low", "mid", "high", "10-band", "advanced", "basic", "simple", "appearance", "slider", "sliders", "frequency", "waveform", "sensitivity", "shortcut", "focused"]),
            SettingsSearchEntry(title: "Live Activity", keywords: ["live activity", "notch", "compact", "expanded", "mute", "mic", "boost", "hud", "indicator"]),
            SettingsSearchEntry(title: "Animation speed", keywords: ["speed", "smooth", "turtle", "human", "cheetah", "eagle", "slider", "bars"])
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
        case AudioControlSettingsPageID.equalizerBoost:
            return scopedStorage(EqualizerBoostSettingsPage(engine: engine))
        case AudioControlSettingsPageID.autoEQ:
            return scopedStorage(AutoEQSettingsPage(engine: engine))
        case AudioControlSettingsPageID.customEQPresets:
            return scopedStorage(CustomEQPresetsSettingsPage(engine: engine))
        case AudioControlSettingsPageID.liveActivity:
            return scopedStorage(LiveActivitySettingsPage(engine: engine))
        case AudioControlSettingsPageID.liveWaveform:
            return scopedStorage(LiveWaveformSettingsPage(engine: engine))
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
            ),
            DropletMCPTool(
                name: "set_app_input",
                title: "Assign microphone per app",
                summary: "Assigns a microphone input device to an app (or clears it when device is null). Takes {\"app\": \"Discord\", \"device\": \"MacBook Pro Microphone\"}.",
                inputSchemaJSON: #"{"type":"object","properties":{"app":{"type":"string"},"device":{"type":["string","null"]}},"required":["app"]}"#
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
                "allowBoostOnFocusedAppVolumeShortcut": engine.allowBoostOnFocusedAppVolumeShortcut,
                "eqTarget": {
                    switch engine.selectedEQTarget {
                    case .master: return "master"
                    case .app(let pid): return "app:\(pid)"
                    case nil: return NSNull()
                    }
                }() as Any,
                "eqAppPID": engine.selectedEQAppID.map(Int.init) as Any,
                "equalizerMode": engine.equalizerMode.rawValue,
                "equalizerAppearance": engine.equalizerAppearance.rawValue,
                "masterEQ": [
                    "lowDB": engine.masterEQ.lowDB,
                    "midDB": engine.masterEQ.midDB,
                    "highDB": engine.masterEQ.highDB,
                    "bandsDB": engine.masterEQ.bandsDB
                ],
                "globalMuted": engine.isGlobalMuted,
                "micMuted": engine.isMicMuted,
                "liveActivityEnabled": engine.liveActivityEnabled,
                "liveActivityStyle": engine.liveActivityStyle.rawValue,
                "showPersistentMuteBesideNotch": engine.showPersistentMuteBesideNotch,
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
                        "tapMode": diag.mode as Any,
                        "tapPeak": (diag.peak * 1000).rounded() / 1000,
                        "spectrumMax": (diag.maxBar * 1000).rounded() / 1000
                    ]
                },
                "inputApps": engine.inputApps.map { app -> [String: Any] in
                    [
                        "name": app.name,
                        "persistenceID": app.persistenceID,
                        "capturing": app.isCapturingInput,
                        "assignedInputUID": app.assignedInputUID as Any,
                        "activeInputDeviceUID": app.activeInputDeviceUID as Any
                    ]
                },
                "savedAppInputRoutes": engine.savedAppInputRoutes,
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

        case "set_app_input":
            guard let appName = args["app"] as? String else {
                throw NSError(domain: "AdvancedAudioControl", code: 7, userInfo: [NSLocalizedDescriptionKey: "Missing 'app' string"])
            }
            let deviceName = args["device"] as? String
            let targetUID: String?
            if let deviceName, !deviceName.isEmpty {
                guard let dev = engine.inputDevices.first(where: {
                    $0.name.localizedCaseInsensitiveContains(deviceName) || $0.uid == deviceName
                }) else {
                    throw NSError(domain: "AdvancedAudioControl", code: 8, userInfo: [NSLocalizedDescriptionKey: "No connected input device matching '\(deviceName)'"])
                }
                targetUID = dev.uid
            } else {
                targetUID = nil
            }
            if let live = engine.inputApps.first(where: { $0.name.localizedCaseInsensitiveContains(appName) }) {
                engine.setAppInputRoute(persistenceID: live.persistenceID, appName: live.name, deviceUID: targetUID)
                return "{\"app\": \"\(live.name)\", \"deviceUID\": \(targetUID.map { "\"\($0)\"" } ?? "null")}"
            }
            if let running = engine.assignableRunningAppsForInput().first(where: { $0.name.localizedCaseInsensitiveContains(appName) }) {
                engine.setAppInputRoute(persistenceID: running.persistenceID, appName: running.name, deviceUID: targetUID)
                return "{\"app\": \"\(running.name)\", \"deviceUID\": \(targetUID.map { "\"\($0)\"" } ?? "null")}"
            }
            throw NSError(domain: "AdvancedAudioControl", code: 9, userInfo: [NSLocalizedDescriptionKey: "No running app matching '\(appName)'"])

        default:
            throw NSError(domain: "AdvancedAudioControl", code: 404, userInfo: [NSLocalizedDescriptionKey: "Unknown tool '\(name)'"])
        }
    }
}
