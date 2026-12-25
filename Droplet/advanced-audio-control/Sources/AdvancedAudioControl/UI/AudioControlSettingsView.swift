//
//  AudioControlSettingsView.swift
//  AdvancedAudioControl
//
//  Droppy Settings pane and sub-pages for Advanced Audio Control:
//  - Main pane: Output per app, Preferred devices, Equalizer & Boost navigation links + Shortcuts
//  - Preferred devices page (Settings ONLY — matches Droppy priority order design):
//      * "Switch to preferred device automatically" with (i) tooltip
//      * Drag-to-reorder Output order & Input order lists with "Not connected", "..." options menu,
//        and trailing "Add device" dropdown pill button
//  - Output per app page: Global Master & per-app routing
//  - Equalizer & Boost page: Boost Mode defaults, soft limiter, and 3-band EQ presets
//

import AppKit
@_weakLinked import DroppyKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Settings Icon Loader (Apple Icon Composer Exports)

enum DropletSettingsIconLoader {
    static func image(named name: String) -> NSImage? {
        let bundle = Bundle(for: AdvancedAudioControlDroplet.self)
        if let url = bundle.url(forResource: name, withExtension: "png", subdirectory: "Assets/SettingsIcons"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        // Development / harness fallback when running outside the packaged .droplet bundle
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // UI
            .deletingLastPathComponent() // AdvancedAudioControl
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // package root
            .appendingPathComponent("Assets/SettingsIcons/\(name).png")
        if FileManager.default.fileExists(atPath: sourceURL.path),
           let img = NSImage(contentsOf: sourceURL) {
            return img
        }
        return nil
    }
}

// MARK: - Main Settings Pane (Droppy Settings → Advanced Audio Control)

struct AudioControlSettingsPane: View {
    @ObservedObject var engine: DropletAudioEngine
    let onOpenShortcuts: () -> Void
    let onOpenMixer: () -> Void

    var body: some View {
        DropletSettingsPane {
            // Sub-page navigation rows matching Droppy's native Settings design
            DropletSettingsSection {
                settingsSectionHeader("Settings")
            } content: {
                DropletSettingsCard {
                    DropletSettingsPageLink(
                        "Output & input per app",
                        subtitle: "Route each app's speakers and microphone input",
                        page: AudioControlSettingsPageID.outputPerApp,
                        icon: DropletSettingsIconLoader.image(named: "OutputPerApp")
                    )
                    DropletSettingsPageLink(
                        "Preferred devices",
                        subtitle: "Set automatic priority when audio devices connect",
                        page: AudioControlSettingsPageID.preferredDevices,
                        icon: DropletSettingsIconLoader.image(named: "PreferredDevices")
                    )
                    DropletSettingsPageLink(
                        "Equalizer & Boost",
                        subtitle: "Configure 200% boost, 3-band or 10-band EQ, and appearance",
                        page: AudioControlSettingsPageID.equalizerBoost,
                        icon: DropletSettingsIconLoader.image(named: "EqualizerBoost")
                    )
                    DropletSettingsPageLink(
                        "Live Activity",
                        subtitle: "Compact or expanded notch feedback for mute and boost",
                        page: AudioControlSettingsPageID.liveActivity,
                        icon: DropletSettingsIconLoader.image(named: "LiveActivity")
                    )
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Audio engine")
            } content: {
                DropletSettingsCard {
                    DropletToggleRow(
                        title: "Boost Mode (0–200%)",
                        subtitle: "Extends slider range to 200% with soft-knee clipping protection and a 100% midpoint marker.",
                        isOn: $engine.isBoostMode
                    )
                    DropletControlRow(
                        title: "Animation speed",
                        infoTip: "Controls smooth volume bar speed: Turtle (slower), Human (default), Cheetah (snappier), or Eagle (instant — disables bar smoothing)."
                    ) {
                        DropletGlassTabBar(
                            "Animation speed",
                            items: DropletAudioEngine.SliderBarAnimationSpeed.allCases.map { speed in
                                DropletGlassTabBarItem(
                                    id: speed,
                                    title: speed.tooltipTitle,
                                    systemImage: speed.symbolName,
                                    showsTitle: false
                                )
                            },
                            selection: Binding<DropletAudioEngine.SliderBarAnimationSpeed?>(
                                get: { engine.sliderBarAnimationSpeed },
                                set: { if let next = $0 { engine.sliderBarAnimationSpeed = next } }
                            ),
                            size: .header
                        )
                        .fixedSize()
                    }
                    DropletControlRow(
                        title: "Global Master output",
                        infoTip: "Default audio device for apps set to follow Global Settings. You can also right-click any output device in the notch and choose Set as Global Volume."
                    ) {
                        DropletValuePill(text: engine.resolvedGlobalMasterName)
                    }
                    DropletControlRow(
                        title: "Keyboard shortcuts",
                        infoTip: "Assign global shortcuts to open Advanced Audio Control, toggle Global Mute, toggle Mic Mute, toggle 200% Boost Mode, or increase/decrease the focused app's volume."
                    ) {
                        Button("Configure shortcuts") {
                            onOpenShortcuts()
                        }
                        .controlSize(.small)
                    }
                    DropletControlRow(
                        title: "Expanded mixer",
                        infoTip: "Open the full Advanced Audio Control mixer in the notch right now."
                    ) {
                        Button("Open in notch") {
                            onOpenMixer()
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .onAppear { engine.beginObservingSurface() }
        .onDisappear { engine.endObservingSurface() }
    }
}

enum AudioControlSettingsPageID {
    static let outputPerApp = "output-per-app"
    static let preferredDevices = "preferred-devices"
    static let equalizerBoost = "equalizer-boost"
    static let liveActivity = "live-activity"
}

// MARK: - Sub-Page 1: Preferred Devices (Settings Only)

struct PreferredDevicesSettingsPage: View {
    @ObservedObject var engine: DropletAudioEngine

    @State private var draggingOutputUID: String?
    @State private var draggingInputUID: String?

    var body: some View {
        DropletSettingsPage {
            // Master automatic priority toggle with (i) tooltip
            DropletSettingsCard {
                DropletToggleRow(
                    title: "Switch to preferred device automatically",
                    subtitle: "When enabled, macOS automatically switches system output, input, and Global Master to the highest-priority connected device whenever audio devices connect or disconnect.",
                    isOn: $engine.autoSwitchPreferredDevices
                )
            }

            // Output priority order section
            DropletSettingsSection {
                settingsSectionHeader("Output order")
            } content: {
                DropletSettingsCard {
                    let entries = engine.outputPriorityEntries
                    if entries.isEmpty {
                        Text("No preferred output devices configured yet.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            PreferredDevicePriorityRow(
                                entry: entry,
                                canMoveUp: index > 0,
                                canMoveDown: index < entries.count - 1,
                                isOutput: true,
                                isGlobalMaster: entry.uid == engine.resolvedGlobalMasterUID,
                                onMoveUp: { engine.moveOutputPriorityUp(entry.uid) },
                                onMoveDown: { engine.moveOutputPriorityDown(entry.uid) },
                                onSetGlobalMaster: { engine.setGlobalMaster(deviceUID: entry.uid) },
                                onRemove: { engine.removeOutputFromPriority(entry.uid) }
                            )
                            .onDrag {
                                draggingOutputUID = entry.uid
                                return NSItemProvider(object: entry.uid as NSString)
                            }
                            .onDrop(
                                of: [UTType.text],
                                delegate: PriorityListDropDelegate(
                                    targetUID: entry.uid,
                                    draggingUID: $draggingOutputUID,
                                    onReorder: { dragged, target in
                                        engine.reorderOutputPriority(moving: dragged, before: target)
                                    }
                                )
                            )
                        }
                    }
                }
                .disabled(!engine.autoSwitchPreferredDevices)

                HStack {
                    Spacer()
                    AddPreferredDeviceButton(
                        devices: engine.availableOutputsToAdd,
                        emptyTitle: "All outputs added",
                        onAdd: { engine.addOutputToPriority($0) }
                    )
                    .disabled(!engine.autoSwitchPreferredDevices)
                }
                .padding(.top, 4)
            }

            // Input priority order section
            DropletSettingsSection {
                settingsSectionHeader("Input order")
            } content: {
                DropletSettingsCard {
                    let entries = engine.inputPriorityEntries
                    if entries.isEmpty {
                        Text("No preferred input devices configured yet.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            PreferredDevicePriorityRow(
                                entry: entry,
                                canMoveUp: index > 0,
                                canMoveDown: index < entries.count - 1,
                                isOutput: false,
                                isGlobalMaster: false,
                                onMoveUp: { engine.moveInputPriorityUp(entry.uid) },
                                onMoveDown: { engine.moveInputPriorityDown(entry.uid) },
                                onSetGlobalMaster: nil,
                                onRemove: { engine.removeInputFromPriority(entry.uid) }
                            )
                            .onDrag {
                                draggingInputUID = entry.uid
                                return NSItemProvider(object: entry.uid as NSString)
                            }
                            .onDrop(
                                of: [UTType.text],
                                delegate: PriorityListDropDelegate(
                                    targetUID: entry.uid,
                                    draggingUID: $draggingInputUID,
                                    onReorder: { dragged, target in
                                        engine.reorderInputPriority(moving: dragged, before: target)
                                    }
                                )
                            )
                        }
                    }
                }
                .disabled(!engine.autoSwitchPreferredDevices)

                HStack {
                    Spacer()
                    AddPreferredDeviceButton(
                        devices: engine.availableInputsToAdd,
                        emptyTitle: "All inputs added",
                        onAdd: { engine.addInputToPriority($0) }
                    )
                    .disabled(!engine.autoSwitchPreferredDevices)
                }
                .padding(.top, 4)
            }
        }
        .onAppear {
            engine.beginObservingSurface()
            engine.refreshAllDevices(triggerPreferredSwitch: false)
        }
        .onDisappear {
            engine.endObservingSurface()
        }
    }
}

private struct PreferredDevicePriorityRow: View {
    let entry: DropletPreferredDeviceEntry
    let canMoveUp: Bool
    let canMoveDown: Bool
    let isOutput: Bool
    let isGlobalMaster: Bool
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onSetGlobalMaster: (() -> Void)?
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(entry.name)
                .foregroundStyle(entry.isConnected ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 8)

            if !entry.isConnected {
                Text("Not connected")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            DroppyKitLiquidMenuButton(
                title: "\(entry.name) options",
                attachment: .topTrailing,
                items: { menuItems }
            ) {
                Image(systemName: "ellipsis.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                    .contentShape(Circle())
            }
            .help("Reorder or remove \(entry.name)")
        }
        .contentShape(Rectangle())
    }

    private var menuItems: [DropletLiquidMenuItem] {
        var items: [DropletLiquidMenuItem] = [
            DropletLiquidMenuItem(
                title: "Move Up",
                systemImage: "arrow.up",
                isEnabled: canMoveUp,
                action: onMoveUp
            ),
            DropletLiquidMenuItem(
                title: "Move Down",
                systemImage: "arrow.down",
                isEnabled: canMoveDown,
                action: onMoveDown
            )
        ]
        if isOutput, entry.isConnected, let onSetGlobalMaster {
            items.append(
                DropletLiquidMenuItem(
                    title: "Set as Global Volume",
                    systemImage: "globe",
                    isSelected: isGlobalMaster,
                    beginsGroup: true,
                    action: onSetGlobalMaster
                )
            )
        }
        items.append(
            DropletLiquidMenuItem(
                title: "Remove",
                systemImage: "trash.fill",
                beginsGroup: true,
                isDestructive: true,
                action: onRemove
            )
        )
        return items
    }
}

private struct AddPreferredDeviceButton: View {
    let devices: [DropletAudioDevice]
    let emptyTitle: String
    let onAdd: (String) -> Void

    var body: some View {
        DroppyKitLiquidMenuButton(
            title: "Add device",
            attachment: .topTrailing,
            items: {
                if devices.isEmpty {
                    return [
                        DropletLiquidMenuItem(
                            title: emptyTitle,
                            systemImage: "checkmark.circle",
                            isEnabled: false
                        )
                    ]
                }
                return devices.map { device in
                    DropletLiquidMenuItem(
                        title: device.name,
                        systemImage: device.symbolName,
                        action: { onAdd(device.uid) }
                    )
                }
            }
        ) {
            HStack(spacing: 5) {
                Text("Add device")
                    .font(.system(size: 12.5, weight: .medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
            }
            .foregroundStyle(devices.isEmpty ? .tertiary : .secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
            )
        }
        .disabled(devices.isEmpty)
    }
}

private struct PriorityListDropDelegate: DropDelegate {
    let targetUID: String
    @Binding var draggingUID: String?
    let onReorder: (String, String) -> Void

    func dropEntered(info: DropInfo) {
        guard let dragged = draggingUID, dragged != targetUID else { return }
        onReorder(dragged, targetUID)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingUID = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}

// MARK: - Sub-Page 2: Output Per App

struct OutputPerAppSettingsPage: View {
    @ObservedObject var engine: DropletAudioEngine

    private var globalMasterSelection: Binding<String> {
        Binding(
            get: { engine.resolvedGlobalMasterUID },
            set: { uid in engine.setGlobalMaster(deviceUID: uid) }
        )
    }

    var body: some View {
        DropletSettingsPage {
            DropletSettingsSection {
                settingsSectionHeader("Global Master")
            } content: {
                DropletSettingsCard {
                    DropletControlRow(
                        title: "Global Volume reference",
                        infoTip: "Apps routed to Global Master automatically play through this output device."
                    ) {
                        if engine.outputDevices.isEmpty {
                            DropletValuePill(text: "System Default")
                        } else {
                            DropletLiquidMenuPicker(
                                "Global Master",
                                selection: globalMasterSelection,
                                options: engine.outputDevices.map {
                                    SettingsPickerOption(id: $0.uid, title: $0.name, icon: $0.symbolName)
                                }
                            )
                        }
                    }
                    DropletControlRow(
                        title: "Reset app routing overrides",
                        infoTip: "Return all applications to follow Global Master settings."
                    ) {
                        Button("Reset all to Global") {
                            engine.resetAllAppRoutesToGlobal()
                        }
                        .controlSize(.small)
                    }
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Output per app")
            } content: {
                DropletSettingsCard {
                    if engine.apps.isEmpty {
                        Text("Play audio in any app to route its output independently.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(engine.apps) { app in
                            let selection = Binding<String>(
                                get: { app.routedDeviceUID ?? "__global__" },
                                set: { next in
                                    engine.setAppRoute(pid: app.id, deviceUID: next == "__global__" ? nil : next)
                                }
                            )
                            let options: [SettingsPickerOption<String>] = [
                                SettingsPickerOption(
                                    id: "__global__",
                                    title: "Global Master",
                                    icon: "globe"
                                )
                            ] + engine.outputDevices.map {
                                SettingsPickerOption(id: $0.uid, title: $0.name, icon: $0.symbolName)
                            }

                            DropletControlRow(title: app.name) {
                                DropletLiquidMenuPicker(
                                    "\(app.name) output",
                                    selection: selection,
                                    options: options
                                )
                            }
                        }
                    }
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Microphone per app")
            } content: {
                DropletSettingsCard {
                    DropletControlRow(
                        title: "Reset microphone overrides",
                        infoTip: "When an app with an assigned microphone starts capturing audio, macOS automatically switches system input to that mic and restores your preferred mic when it stops."
                    ) {
                        Button("Reset all to Default") {
                            engine.resetAllAppInputRoutesToDefault()
                        }
                        .controlSize(.small)
                        .disabled(engine.savedAppInputRoutes.isEmpty)
                    }

                    let savedOffline = engine.savedOnlyInputAppRules
                    if engine.inputApps.isEmpty && savedOffline.isEmpty {
                        Text("Assign a microphone to any running app below — macOS switches automatically when that app records.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(engine.inputApps) { app in
                            inputAppSettingsRow(
                                persistenceID: app.persistenceID,
                                name: app.isCapturingInput ? "\(app.name) (Live)" : app.name,
                                assignedUID: app.assignedInputUID
                            )
                        }

                        ForEach(savedOffline, id: \.persistenceID) { rule in
                            inputAppSettingsRow(
                                persistenceID: rule.persistenceID,
                                name: rule.name,
                                assignedUID: rule.assignedUID
                            )
                        }
                    }
                }

                HStack {
                    Spacer()
                    AddInputAppButton(
                        appsProvider: { engine.assignableRunningAppsForInput() },
                        hasInputs: !engine.inputDevices.isEmpty,
                        onAdd: { app in
                            let defaultTarget = engine.activeInputUID.isEmpty
                                ? engine.inputDevices.first?.uid
                                : engine.activeInputUID
                            engine.setAppInputRoute(
                                persistenceID: app.persistenceID,
                                appName: app.name,
                                deviceUID: defaultTarget
                            )
                        }
                    )
                }
                .padding(.top, 4)
            }
        }
        .onAppear {
            engine.beginObservingSurface()
            engine.refreshAllDevices(triggerPreferredSwitch: false)
        }
        .onDisappear {
            engine.endObservingSurface()
        }
    }

    private func inputAppSettingsRow(
        persistenceID: String,
        name: String,
        assignedUID: String?
    ) -> some View {
        let selection = Binding<String>(
            get: { assignedUID ?? "__default__" },
            set: { next in
                engine.setAppInputRoute(
                    persistenceID: persistenceID,
                    appName: name.replacingOccurrences(of: " (Live)", with: ""),
                    deviceUID: next == "__default__" ? nil : next
                )
            }
        )

        var options: [SettingsPickerOption<String>] = [
            SettingsPickerOption(
                id: "__default__",
                title: "Follow Default Mic",
                icon: "globe"
            )
        ] + engine.inputDevices.map {
            SettingsPickerOption(id: $0.uid, title: $0.name, icon: "mic.fill")
        }

        if let assignedUID, !engine.inputDevices.contains(where: { $0.uid == assignedUID }) {
            let offlineName = engine.knownInputNames[assignedUID] ?? assignedUID
            options.append(
                SettingsPickerOption(
                    id: assignedUID,
                    title: "\(offlineName) (Not connected)",
                    icon: "mic.slash.fill"
                )
            )
        }

        return DropletControlRow(title: name) {
            DropletLiquidMenuPicker(
                "\(name) microphone",
                selection: selection,
                options: options
            )
        }
    }
}

private struct AddInputAppButton: View {
    let appsProvider: () -> [DropletAssignableApp]
    let hasInputs: Bool
    let onAdd: (DropletAssignableApp) -> Void

    var body: some View {
        DroppyKitLiquidMenuButton(
            title: "Add app",
            attachment: .topTrailing,
            items: {
                let apps = appsProvider()
                if apps.isEmpty || !hasInputs {
                    return [
                        DropletLiquidMenuItem(
                            title: hasInputs ? "No additional running apps" : "No microphones connected",
                            systemImage: "checkmark.circle",
                            isEnabled: false
                        )
                    ]
                }
                return apps.map { app in
                    DropletLiquidMenuItem(
                        title: app.name,
                        systemImage: "app.fill",
                        action: { onAdd(app) }
                    )
                }
            }
        ) {
            HStack(spacing: 5) {
                Text("Add app")
                    .font(.system(size: 12.5, weight: .medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
            }
            .foregroundStyle(!hasInputs ? .tertiary : .secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
            )
        }
        .disabled(!hasInputs)
    }
}

// MARK: - Sub-Page 3: Equalizer & Boost

struct EqualizerBoostSettingsPage: View {
    @ObservedObject var engine: DropletAudioEngine
    @State private var didCopyWaveformSettings = false
    @State private var pasteFeedback: WaveformPasteFeedback? = nil

    private enum WaveformPasteFeedback: Equatable {
        case pasted
        case unrecognised
    }

    var body: some View {
        DropletSettingsPage {
            DropletSettingsSection {
                settingsSectionHeader("Boost Mode")
            } content: {
                DropletSettingsCard {
                    DropletToggleRow(
                        title: "Enable 200% Boost Mode",
                        subtitle: "Extends slider range from 0–100% to 0–200%, repositioned proportionally around a crisp 100% midpoint line with amber boosted accents.",
                        isOn: $engine.isBoostMode
                    )
                    DropletToggleRow(
                        title: "Soft-knee clipping limiter",
                        subtitle: "Smoothly compresses peaks above -0.5 dBFS to keep boosted audio clean without harsh digital distortion.",
                        isOn: $engine.softLimiterEnabled
                    )
                    DropletToggleRow(
                        title: "Allow Boost on app volume shortcuts",
                        subtitle: "When enabled, pressing Increase Focused App Volume at 100% automatically enables Boost Mode and steps up to 200%. Decreasing volume never disables Boost Mode.",
                        isOn: $engine.allowBoostOnFocusedAppVolumeShortcut
                    )
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Equalizer")
            } content: {
                DropletSettingsCard {
                    DropletToggleRow(
                        title: "Advanced mode",
                        subtitle: "Use 10 frequency bands (32 Hz–16 kHz) instead of basic LOW, MID, and HIGH bands.",
                        isOn: Binding(
                            get: { engine.equalizerMode == .advanced },
                            set: { isAdvanced in
                                withAnimation(DroppyAnimation.state) {
                                    engine.equalizerMode = isAdvanced ? .advanced : .basic
                                }
                            }
                        )
                    )

                    DropletControlRow(
                        title: "Appearance",
                        infoTip: "Choose between native vertical Liquid Glass sliders or the interactive live spectrum waveform."
                    ) {
                        HStack(spacing: 8) {
                            EqualizerAppearancePickerTile(
                                appearance: .slider,
                                mode: engine.equalizerMode,
                                isSelected: engine.equalizerAppearance == .slider,
                                onSelect: {
                                    withAnimation(DroppyAnimation.state) {
                                        engine.equalizerAppearance = .slider
                                    }
                                }
                            )
                            EqualizerAppearancePickerTile(
                                appearance: .liveWaveform,
                                mode: engine.equalizerMode,
                                isSelected: engine.equalizerAppearance == .liveWaveform,
                                onSelect: {
                                    withAnimation(DroppyAnimation.state) {
                                        engine.equalizerAppearance = .liveWaveform
                                    }
                                }
                            )
                        }
                    }

                    settingsUnifiedPickerRow(
                        title: "Default EQ preset",
                        subtitle: "Applied automatically to newly detected audio apps and available to apply to all running apps.",
                        options: DropletAudioEngine.EQPreset.allCases,
                        groupPosition: .middle,
                        isSelected: { $0 == engine.defaultEQPreset },
                        action: { preset in
                            engine.defaultEQPreset = preset
                        }
                    ) { preset, isSelected, isEnabled in
                        settingsUnifiedSegmentLabel(
                            icon: preset.symbolName,
                            title: preset.rawValue,
                            isSelected: isSelected,
                            isEnabled: isEnabled
                        )
                    }

                    DropletControlRow(
                        title: "Apply preset to active apps",
                        infoTip: "Immediately updates equalizer bands for all running audio apps."
                    ) {
                        Button("Apply \(engine.defaultEQPreset.rawValue)") {
                            engine.applyDefaultPresetToAllApps(engine.defaultEQPreset)
                        }
                        .controlSize(.small)
                    }

                    if !engine.masterEQ.isFlat(for: engine.equalizerMode) {
                        DropletControlRow(
                            title: "Master Equalizer",
                            infoTip: "Master EQ applies across all audio apps at once. Right-click your output device in the notch or Command Center to adjust."
                        ) {
                            Button("Reset Master EQ") {
                                withAnimation(DroppyAnimation.state) {
                                    engine.resetMasterEQ()
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }

            // Live EQ waveform sensitivity and low/low-mid noise settings
            DropletSettingsSection {
                settingsSectionHeader("Live waveform")
            } content: {
                DropletSettingsCard {
                    DropletControlRow(
                        title: "Preview app",
                        infoTip: "Select any active audio app to monitor its live 52-bar EQ waveform while adjusting sensitivity and noise."
                    ) {
                        if engine.apps.isEmpty {
                            DropletValuePill(text: "No audio playing")
                        } else {
                            let selection = Binding<pid_t>(
                                get: {
                                    if let chosen = engine.previewSpectrumAppID,
                                       engine.apps.contains(where: { $0.id == chosen }) {
                                        return chosen
                                    }
                                    return engine.apps.first?.id ?? 0
                                },
                                set: { nextPID in
                                    engine.previewSpectrumAppID = nextPID
                                }
                            )
                            DropletLiquidMenuPicker(
                                "Preview app",
                                selection: selection,
                                options: engine.apps.map {
                                    SettingsPickerOption(id: $0.id, title: $0.name, icon: "waveform")
                                }
                            )
                        }
                    }

                    LiveWaveformSettingsPreviewCard(
                        engine: engine,
                        mode: engine.equalizerMode,
                        selectedApp: selectedPreviewApp
                    )

                    DropletSliderRow(
                        title: "Waveform sensitivity",
                        value: String(format: "%.2fx", engine.waveformSensitivity.globalSensitivity),
                        binding: $engine.waveformSensitivity.globalSensitivity,
                        range: DropletWaveformSensitivityConfig.globalRange,
                        step: 0.05
                    )

                    DropletSliderRow(
                        title: "Low / low-mid noise",
                        value: "\(Int((engine.waveformSensitivity.lowMidNoise * 100).rounded()))%",
                        binding: $engine.waveformSensitivity.lowMidNoise,
                        range: DropletWaveformSensitivityConfig.noiseRange,
                        step: 0.05
                    )

                    DropletControlRow(
                        title: "Settings preset",
                        infoTip: "Copy or paste waveform sensitivity settings JSON, or reset to defaults (0.70x / 55%)."
                    ) {
                        HStack(spacing: 8) {
                            if let feedback = pasteFeedback {
                                Text(feedback == .pasted ? "Pasted" : "Unrecognised format")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(feedback == .pasted ? Color.green : Color.orange)
                                    .transition(.opacity)
                            }

                            Button("Reset") {
                                withAnimation(DroppyAnimation.state) {
                                    pasteFeedback = nil
                                    engine.resetWaveformSensitivity()
                                }
                            }
                            .controlSize(.small)
                            .disabled(engine.waveformSensitivity == .default)

                            Button {
                                let ok = engine.pasteWaveformSensitivityFromClipboard()
                                withAnimation(DroppyAnimation.state) {
                                    pasteFeedback = ok ? .pasted : .unrecognised
                                }
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 2_400_000_000)
                                    withAnimation(DroppyAnimation.state) {
                                        pasteFeedback = nil
                                    }
                                }
                            } label: {
                                Label("Paste settings", systemImage: "doc.on.clipboard")
                            }
                            .controlSize(.small)

                            Button {
                                engine.copyWaveformSensitivityToClipboard()
                                withAnimation(DroppyAnimation.state) {
                                    didCopyWaveformSettings = true
                                }
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 1_800_000_000)
                                    withAnimation(DroppyAnimation.state) {
                                        didCopyWaveformSettings = false
                                    }
                                }
                            } label: {
                                Label(
                                    didCopyWaveformSettings ? "Copied" : "Copy settings",
                                    systemImage: didCopyWaveformSettings ? "checkmark" : "doc.on.doc"
                                )
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
        .onAppear {
            engine.beginObservingSurface()
            syncPreviewSelection()
        }
        .onChange(of: engine.apps.map(\.id)) { _, _ in
            syncPreviewSelection()
        }
        .onDisappear {
            engine.previewSpectrumAppID = nil
            engine.endObservingSurface()
        }
    }

    private var selectedPreviewApp: DropletAudioApp? {
        if let chosen = engine.previewSpectrumAppID,
           let match = engine.apps.first(where: { $0.id == chosen }) {
            return match
        }
        return engine.apps.first
    }

    private func syncPreviewSelection() {
        if let chosen = engine.previewSpectrumAppID,
           engine.apps.contains(where: { $0.id == chosen }) {
            engine.ensureSpectrumTap(for: chosen)
        } else if let first = engine.apps.first {
            engine.previewSpectrumAppID = first.id
        } else {
            engine.previewSpectrumAppID = nil
        }
    }
}

/// Visual picker tile matching Droppy's native `PickerTile` (`100x48`, `6pt` continuous corners,
/// `3pt` accent selection ring with `3.5pt` outer pad) for choosing Equalizer appearance
/// (`Slider` vs `Live waveform`), reflecting the active Basic (3-band) or Advanced (10-band) mode.
private struct EqualizerAppearancePickerTile: View {
    let appearance: DropletEQAppearance
    let mode: DropletEQMode
    let isSelected: Bool
    let onSelect: () -> Void

    private static let tileWidth: CGFloat = 100
    private static let tileHeight: CGFloat = 48
    private static let cornerRadius: CGFloat = 6
    private static let ringPad: CGFloat = 3.5
    private static let cardCharcoal = Color(red: 17.0 / 255.0, green: 17.0 / 255.0, blue: 17.0 / 255.0)
    private static let sliderBlue = Color(red: 0.05, green: 0.48, blue: 1.0)
    private static let eqOrange  = Color(red: 253.0 / 255.0, green: 179.0 / 255.0, blue:  76.0 / 255.0)
    private static let eqYellow  = Color(red: 234.0 / 255.0, green: 255.0 / 255.0, blue: 100.0 / 255.0)
    private static let eqMint    = Color(red:  39.0 / 255.0, green: 249.0 / 255.0, blue: 153.0 / 255.0)
    private static let eqCyan    = Color(red: 106.0 / 255.0, green: 249.0 / 255.0, blue: 255.0 / 255.0)
    private static let eqBlueLow = Color(red:   0.0 / 255.0, green: 178.0 / 255.0, blue: 255.0 / 255.0)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)

        Button(action: onSelect) {
            VStack(spacing: 3) {
                thumbnail
                    .frame(width: Self.tileWidth, height: Self.tileHeight)
                    .clipShape(shape)
                    .padding(Self.ringPad)
                    .overlay {
                        if isSelected {
                            RoundedRectangle(cornerRadius: Self.cornerRadius + Self.ringPad, style: .continuous)
                                .strokeBorder(Color.accentColor, lineWidth: 3)
                        }
                    }

                Text(verbatim: appearance.title)
                    .font(.subheadline)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    .frame(width: Self.tileWidth + Self.ringPad * 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(appearance.title) equalizer appearance")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var thumbnail: some View {
        ZStack {
            Self.cardCharcoal

            switch appearance {
            case .slider:
                let count = mode == .advanced ? 10 : 3
                let thumbLevels: [CGFloat] = mode == .advanced
                    ? [0.62, 0.56, 0.50, 0.44, 0.48, 0.55, 0.60, 0.52, 0.56, 0.50]
                    : [0.58, 0.46, 0.54]
                Canvas { ctx, size in
                    let insetX: CGFloat = mode == .advanced ? 10 : 22
                    let spanX = max(size.width - insetX * 2, 1)
                    let topY: CGFloat = 8
                    let bottomY: CGFloat = size.height - 8
                    let trackHeight = bottomY - topY
                    let trackWidth: CGFloat = mode == .advanced ? 1.8 : 2.2
                    let thumbW: CGFloat = mode == .advanced ? 4.4 : 6.0
                    let thumbH: CGFloat = mode == .advanced ? 7.6 : 9.6

                    for i in 0..<count {
                        let frac = count > 1 ? CGFloat(i) / CGFloat(count - 1) : 0.5
                        let x = insetX + spanX * frac
                        let level = thumbLevels[i]
                        let thumbY = bottomY - level * trackHeight

                        let bgRect = CGRect(x: x - trackWidth * 0.5, y: topY, width: trackWidth, height: trackHeight)
                        ctx.fill(Path(roundedRect: bgRect, cornerRadius: trackWidth * 0.5), with: .color(.white.opacity(0.22)))

                        let fillRect = CGRect(x: x - trackWidth * 0.5, y: thumbY, width: trackWidth, height: max(bottomY - thumbY, 0))
                        ctx.fill(Path(roundedRect: fillRect, cornerRadius: trackWidth * 0.5), with: .color(Self.sliderBlue))

                        let thumbRect = CGRect(x: x - thumbW * 0.5, y: thumbY - thumbH * 0.5, width: thumbW, height: thumbH)
                        ctx.fill(Path(roundedRect: thumbRect, cornerRadius: thumbW * 0.5), with: .color(.white))
                    }
                }

            case .liveWaveform:
                Canvas { ctx, size in
                    let midY = size.height * 0.5
                    let bars: [CGFloat] = [
                        0.72, 0.88, 0.68, 0.52, 0.36, 0.44, 0.60, 0.48, 0.32, 0.54,
                        0.76, 0.66, 0.46, 0.38, 0.56, 0.64, 0.42, 0.30, 0.46, 0.34,
                        0.28, 0.40, 0.30, 0.22
                    ]
                    let insetX: CGFloat = 8
                    let spanX = size.width - insetX * 2
                    let step = spanX / CGFloat(bars.count)
                    let barW = max(step * 0.52, 1.5)
                    let maxH = size.height - 12

                    var barPath = Path()
                    for (idx, amp) in bars.enumerated() {
                        let x = insetX + CGFloat(idx) * step
                        let h = max(3, amp * maxH)
                        barPath.addRoundedRect(
                            in: CGRect(x: x, y: midY - h * 0.5, width: barW, height: h),
                            cornerSize: CGSize(width: barW * 0.5, height: barW * 0.5)
                        )
                    }
                    let waveGrad = Gradient(stops: [
                        .init(color: Self.eqOrange, location: 0.0),
                        .init(color: Self.eqYellow, location: 0.15),
                        .init(color: Self.eqMint, location: 0.30),
                        .init(color: Self.eqBlueLow, location: 0.50),
                        .init(color: Self.eqMint, location: 0.70),
                        .init(color: Self.eqYellow, location: 0.85),
                        .init(color: Self.eqOrange, location: 1.0)
                    ])
                    ctx.fill(
                        barPath,
                        with: .linearGradient(waveGrad, startPoint: CGPoint(x: 0, y: 6), endPoint: CGPoint(x: 0, y: size.height - 6))
                    )

                    let pts: [CGPoint] = mode == .advanced
                        ? [
                            CGPoint(x: 10, y: 12), CGPoint(x: 19, y: 12), CGPoint(x: 28, y: 16),
                            CGPoint(x: 37, y: 27), CGPoint(x: 46, y: 36), CGPoint(x: 55, y: 36),
                            CGPoint(x: 64, y: 30), CGPoint(x: 73, y: 24), CGPoint(x: 82, y: 22),
                            CGPoint(x: 90, y: 22)
                        ]
                        : [
                            CGPoint(x: 22, y: 26), CGPoint(x: 50, y: 18), CGPoint(x: 78, y: 25)
                        ]

                    var curve = Path()
                    curve.move(to: CGPoint(x: 5, y: pts[0].y))
                    curve.addLine(to: pts[0])
                    for i in 0..<(pts.count - 1) {
                        let p0 = pts[i]
                        let p1 = pts[i + 1]
                        let mx = (p0.x + p1.x) * 0.5
                        curve.addCurve(to: p1, control1: CGPoint(x: mx, y: p0.y), control2: CGPoint(x: mx, y: p1.y))
                    }
                    curve.addLine(to: CGPoint(x: size.width - 5, y: pts.last!.y))

                    ctx.stroke(curve, with: .color(Self.cardCharcoal.opacity(0.9)), style: StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round))
                    let curveGrad = Gradient(stops: [
                        .init(color: Self.eqOrange, location: 0.0),
                        .init(color: Self.eqYellow, location: 0.25),
                        .init(color: Self.eqMint, location: 0.50),
                        .init(color: Self.eqCyan, location: 0.75),
                        .init(color: Self.eqBlueLow, location: 1.0)
                    ])
                    ctx.stroke(
                        curve,
                        with: .linearGradient(curveGrad, startPoint: CGPoint(x: 0, y: 10), endPoint: CGPoint(x: 0, y: size.height - 10)),
                        style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
                    )

                    let dotR: CGFloat = mode == .advanced ? 2.1 : 3.2
                    for p in pts {
                        let dotRect = CGRect(x: p.x - dotR, y: p.y - dotR, width: dotR * 2, height: dotR * 2)
                        ctx.fill(Path(ellipseIn: dotRect.insetBy(dx: -0.9, dy: -0.9)), with: .color(Self.cardCharcoal))
                        let t = min(max((p.y - 10) / (size.height - 20), 0), 1)
                        let dotColor: Color = t < 0.25 ? Self.eqOrange : (t < 0.45 ? Self.eqYellow : (t < 0.65 ? Self.eqMint : Self.eqCyan))
                        ctx.fill(Path(ellipseIn: dotRect), with: .color(dotColor))
                    }
                }
            }
        }
    }
}

/// Live 60fps 52-bar AirPods-style EQ waveform preview card inside Settings for testing sensitivity in real time.
private struct LiveWaveformSettingsPreviewCard: View {
    let engine: DropletAudioEngine
    let mode: DropletEQMode
    let selectedApp: DropletAudioApp?

    private static let cardCharcoal = Color(red: 17.0 / 255.0, green: 17.0 / 255.0, blue: 17.0 / 255.0)
    private static let eqOrange  = Color(red: 253.0 / 255.0, green: 179.0 / 255.0, blue:  76.0 / 255.0)
    private static let eqYellow  = Color(red: 234.0 / 255.0, green: 255.0 / 255.0, blue: 100.0 / 255.0)
    private static let eqMint    = Color(red:  39.0 / 255.0, green: 249.0 / 255.0, blue: 153.0 / 255.0)
    private static let eqCyan    = Color(red: 106.0 / 255.0, green: 249.0 / 255.0, blue: 255.0 / 255.0)
    private static let eqBlueLow = Color(red:   0.0 / 255.0, green: 178.0 / 255.0, blue: 255.0 / 255.0)

    private static let midZoneGradient = Gradient(stops: [
        .init(color: .white.opacity(0.00), location: 0.00),
        .init(color: .white.opacity(0.05), location: 0.18),
        .init(color: .white.opacity(0.13), location: 0.50),
        .init(color: .white.opacity(0.05), location: 0.82),
        .init(color: .white.opacity(0.00), location: 1.00)
    ])

    private static let dashStyle = StrokeStyle(lineWidth: 1, lineCap: .butt, dash: [2.5, 3.5])
    private static let dashGradient = Gradient(stops: [
        .init(color: .white.opacity(0.00), location: 0.00),
        .init(color: .white.opacity(0.22), location: 0.12),
        .init(color: .white.opacity(0.22), location: 0.88),
        .init(color: .white.opacity(0.00), location: 1.00)
    ])

    private static let waveformGradient = Gradient(stops: [
        .init(color: eqOrange,  location: 0.000),
        .init(color: eqYellow,  location: 0.125),
        .init(color: eqMint,    location: 0.250),
        .init(color: eqCyan,    location: 0.375),
        .init(color: eqBlueLow, location: 0.500),
        .init(color: eqCyan,    location: 0.625),
        .init(color: eqMint,    location: 0.750),
        .init(color: eqYellow,  location: 0.875),
        .init(color: eqOrange,  location: 1.000)
    ])

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                if let app = selectedApp {
                    ZStack {
                        Canvas { ctx, size in
                            drawBackdrop(in: &ctx, size: size)
                        }
                        .allowsHitTesting(false)

                        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { _ in
                            let spectrum = engine.liveSpectrumValues(for: app.id, isPreview: false)
                            Canvas { ctx, size in
                                drawWaveform(in: &ctx, size: size, spectrum: spectrum)
                            }
                        }
                        .allowsHitTesting(false)
                    }
                    .frame(height: 122)
                    .padding(.top, 26)
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "waveform")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.45))
                        Text("Play audio in any app to preview its live waveform")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 122)
                    .padding(.top, 26)
                }

                // Band labels aligned with the vertical dashed guides (matching notch EQ 1:1)
                GeometryReader { geo in
                    let w = max(geo.size.width, 1)
                    if mode == .advanced {
                        let labels = DropletThreeBandEQ.isoFrequencyLabels
                        let insetX: CGFloat = 18
                        let spanX = max(w - insetX * 2, 1)
                        ZStack {
                            ForEach(0..<labels.count, id: \.self) { idx in
                                let x = insetX + spanX * (CGFloat(idx) / CGFloat(labels.count - 1))
                                Text(labels[idx])
                                    .position(x: x, y: geo.size.height * 0.5)
                            }
                        }
                        .font(.system(size: 9.5, weight: .medium))
                        .tracking(0.1)
                        .foregroundStyle(.white.opacity(0.38))
                    } else {
                        ZStack {
                            Text("LOW")
                                .position(x: 0.20 * w, y: geo.size.height * 0.5)
                            Text("MID")
                                .position(x: 0.50 * w, y: geo.size.height * 0.5)
                            Text("HIGH")
                                .position(x: 0.80 * w, y: geo.size.height * 0.5)
                        }
                        .font(.system(size: 10, weight: .medium))
                        .tracking(0.6)
                        .foregroundStyle(.white.opacity(0.38))
                    }
                }
                .frame(height: 16)
                .padding(.bottom, 8)
                .allowsHitTesting(false)
            }

            // Compact header overlay showing the monitored app + live indicator
            HStack(spacing: 6) {
                if let app = selectedApp {
                    Image(nsImage: app.icon)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 16, height: 16)
                        .clipShape(Circle())
                    Text(app.name)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.86))
                        .lineLimit(1)
                } else {
                    Text("Live waveform preview")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer(minLength: 4)
                if selectedApp != nil {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(Self.eqMint)
                            .frame(width: 6, height: 6)
                        Text("Live")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.72))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule(style: .continuous).fill(Color.white.opacity(0.08)))
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 9)
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Self.cardCharcoal)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.vertical, 4)
    }

    private func drawBackdrop(in ctx: inout GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height

        var dashed = Path()
        if mode == .advanced {
            let insetX: CGFloat = 18
            let spanX = max(w - insetX * 2, 1)
            let count = DropletThreeBandEQ.bandCount
            for idx in 0..<count {
                let x = insetX + spanX * (CGFloat(idx) / CGFloat(count - 1))
                dashed.move(to: CGPoint(x: x, y: 2))
                dashed.addLine(to: CGPoint(x: x, y: h - 2))
            }
        } else {
            let lowX = 0.20 * w
            let midX = 0.50 * w
            let highX = 0.80 * w

            let zoneLeft = (lowX + midX) * 0.5
            let zoneRight = (midX + highX) * 0.5
            ctx.fill(
                Path(CGRect(x: zoneLeft, y: 0, width: zoneRight - zoneLeft, height: h)),
                with: .linearGradient(
                    Self.midZoneGradient,
                    startPoint: CGPoint(x: midX, y: 0),
                    endPoint: CGPoint(x: midX, y: h)
                )
            )

            for x in [lowX, midX, highX] {
                dashed.move(to: CGPoint(x: x, y: 2))
                dashed.addLine(to: CGPoint(x: x, y: h - 2))
            }
        }
        ctx.stroke(
            dashed,
            with: .linearGradient(
                Self.dashGradient,
                startPoint: CGPoint(x: 0, y: 2),
                endPoint: CGPoint(x: 0, y: h - 2)
            ),
            style: Self.dashStyle
        )
    }

    private func drawWaveform(in ctx: inout GraphicsContext, size: CGSize, spectrum: [Double]) {
        let w = size.width
        let h = size.height
        let midY = h * 0.5
        let inset: CGFloat = 14
        let plotWidth = max(w - inset * 2, 1)

        let barCount = DropletThreeBandEQ.spectrumBarCount
        let targetBarWidth: CGFloat = 2.8
        let targetGap: CGFloat = 1.9
        let targetSpan = targetBarWidth * CGFloat(barCount) + targetGap * CGFloat(barCount - 1)
        let scale = plotWidth < targetSpan ? (plotWidth / targetSpan) : 1.0
        let barWidth = targetBarWidth * scale
        let gap = targetGap * scale
        let totalBarsWidth = barWidth * CGFloat(barCount) + gap * CGFloat(barCount - 1)
        let startX = (w - totalBarsWidth) * 0.5
        let maxBarSpan = max(h - 10, 1)
        let gradTopY = midY - maxBarSpan * 0.5
        let gradBottomY = midY + maxBarSpan * 0.5
        let barCorner = barWidth * 0.5
        let stepX = barWidth + gap

        var barsPath = Path()
        let specCount = spectrum.count
        var hasAnyBar = false
        for i in 0..<barCount {
            let energy = i < specCount ? spectrum[i] : 0.0
            guard energy > 0.014 else { continue }
            hasAnyBar = true
            let clamped = min(max(energy, 0.0), 1.0)
            let barHeight = max(barWidth * 1.4, CGFloat(clamped) * maxBarSpan)
            let rect = CGRect(
                x: startX + CGFloat(i) * stepX,
                y: midY - barHeight * 0.5,
                width: barWidth,
                height: barHeight
            )
            barsPath.addRoundedRect(in: rect, cornerSize: CGSize(width: barCorner, height: barCorner))
        }
        if hasAnyBar {
            ctx.fill(
                barsPath,
                with: .linearGradient(
                    Self.waveformGradient,
                    startPoint: CGPoint(x: 0, y: gradTopY),
                    endPoint: CGPoint(x: 0, y: gradBottomY)
                )
            )
        }
    }
}

// MARK: - Sub-Page 4: Live Activity (Custom Dual-Style Setting)

struct LiveActivitySettingsPage: View {
    @ObservedObject var engine: DropletAudioEngine

    var body: some View {
        DropletSettingsPage {
            DropletSettingsCard {
                DropletToggleRow(
                    title: "Global audio live activity",
                    subtitle: "Show audio mute, microphone mute, boost, and focused app volume transitions in the notch.",
                    isOn: $engine.liveActivityEnabled
                )
                DropletToggleRow(
                    title: "Keep muted status beside notch",
                    subtitle: "Keeps audio mute and microphone mute beside the notch while active. Boost only appears briefly when toggled.",
                    isOn: $engine.showPersistentMuteBesideNotch
                )
                .disabled(!engine.liveActivityEnabled)

                DropletControlRow(
                    title: "How live activities look",
                    infoTip: "Choose between an expanded card below the notch or a tight compact strip around it."
                ) {
                    HStack(spacing: 8) {
                        LiveActivityStylePickerTile(
                            style: .expanded,
                            isSelected: engine.liveActivityStyle == .expanded,
                            outputName: engine.activeOutputDisplayName,
                            onSelect: {
                                withAnimation(DroppyAnimation.state) {
                                    engine.liveActivityStyle = .expanded
                                }
                            }
                        )
                        LiveActivityStylePickerTile(
                            style: .compact,
                            isSelected: engine.liveActivityStyle == .compact,
                            outputName: engine.activeOutputDisplayName,
                            onSelect: {
                                withAnimation(DroppyAnimation.state) {
                                    engine.liveActivityStyle = .compact
                                }
                            }
                        )
                    }
                    .disabled(!engine.liveActivityEnabled)
                    .opacity(engine.liveActivityEnabled ? 1 : 0.45)
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Preview in notch")
            } content: {
                DropletSettingsCard {
                    DropletControlRow(
                        title: "Audio mute",
                        infoTip: "Previews the global audio mute and unmute states in your selected style."
                    ) {
                        HStack(spacing: 6) {
                            Button("Muted") {
                                engine.previewLiveActivityHUD(.audioMuted)
                            }
                            .controlSize(.small)

                            Button("Unmuted") {
                                engine.previewLiveActivityHUD(.audioUnmuted)
                            }
                            .controlSize(.small)
                        }
                    }

                    DropletControlRow(
                        title: "Microphone mute",
                        infoTip: "Previews the microphone mute and unmute states in your selected style."
                    ) {
                        HStack(spacing: 6) {
                            Button("Muted") {
                                engine.previewLiveActivityHUD(.micMuted)
                            }
                            .controlSize(.small)

                            Button("Unmuted") {
                                engine.previewLiveActivityHUD(.micUnmuted)
                            }
                            .controlSize(.small)
                        }
                    }

                    DropletControlRow(
                        title: "Boost mode",
                        infoTip: "Boost appears transiently when toggled and never stays beside the notch."
                    ) {
                        HStack(spacing: 6) {
                            Button("Boost on") {
                                engine.previewLiveActivityHUD(.boostOn)
                            }
                            .controlSize(.small)

                            Button("Boost off") {
                                engine.previewLiveActivityHUD(.boostOff)
                            }
                            .controlSize(.small)
                        }
                    }
                }
                .disabled(!engine.liveActivityEnabled)
            }
        }
        .onAppear { engine.beginObservingSurface() }
        .onDisappear { engine.endObservingSurface() }
    }
}

/// Visual picker tile matching Droppy's native `PickerTile` (`100x48`, `6pt` continuous corners,
/// `3pt` accent selection ring with `3.5pt` outer pad, vibrant blue desktop backdrop, pure black
/// curved notch silhouette with zero grey camera pill, and sentence-case caption underneath).
private struct LiveActivityStylePickerTile: View {
    let style: DropletAudioEngine.AudioLiveActivityStyle
    let isSelected: Bool
    let outputName: String
    let onSelect: () -> Void

    private static let tileWidth: CGFloat = 100
    private static let tileHeight: CGFloat = 48
    private static let cornerRadius: CGFloat = 6
    private static let ringPad: CGFloat = 3.5
    private static let muteCoral = Color(red: 1.0, green: 0.34, blue: 0.34)

    /// Concise device label so the `100x48` thumbnail never truncates awkwardly.
    private var shortDeviceLabel: String {
        let trimmed = outputName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.contains("speaker") { return "Speakers" }
        if lower.contains("airpods") { return "AirPods" }
        if lower.contains("headphone") { return "Headphones" }
        if trimmed.count <= 10, !trimmed.isEmpty { return trimmed }
        if let firstWord = trimmed.split(separator: " ").first, !firstWord.isEmpty {
            return String(firstWord.prefix(10))
        }
        return "Speakers"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)

        Button(action: onSelect) {
            VStack(spacing: 3) {
                thumbnail
                    .frame(width: Self.tileWidth, height: Self.tileHeight)
                    .clipShape(shape)
                    .padding(Self.ringPad)
                    .overlay {
                        if isSelected {
                            RoundedRectangle(cornerRadius: Self.cornerRadius + Self.ringPad, style: .continuous)
                                .strokeBorder(Color.accentColor, lineWidth: 3)
                        }
                    }

                Text(verbatim: style.title)
                    .font(.subheadline)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    .frame(width: Self.tileWidth + Self.ringPad * 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(style.title) live activity style")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var desktopBackdrop: some View {
        LinearGradient(
            colors: [
                Color(red: 0.08, green: 0.14, blue: 0.99),
                Color(red: 0.05, green: 0.08, blue: 0.90)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    @ViewBuilder
    private var thumbnail: some View {
        ZStack(alignment: .top) {
            desktopBackdrop

            switch style {
            case .expanded:
                // Deep curved black notch silhouette sitting below the top edge (pure black, zero grey notch pill)
                DroppyNotchShellShape(topCornerRadius: 10, bottomRadius: 11)
                    .fill(Color.black)
                    .overlay(alignment: .bottom) {
                        HStack(alignment: .center, spacing: 5) {
                            Image(systemName: "speaker.slash.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Self.muteCoral)
                            VStack(alignment: .leading, spacing: 0.5) {
                                Text("Muted")
                                    .font(.system(size: 6.5, weight: .medium))
                                    .foregroundStyle(Color.white.opacity(0.58))
                                    .lineLimit(1)
                                Text(shortDeviceLabel)
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 6)
                    }
                    .frame(width: 94, height: 37)

            case .compact:
                // Tight shallow compact black notch strip hugging the top edge (pure black, zero grey notch pill)
                DroppyNotchShellShape(topCornerRadius: 6, bottomRadius: 7)
                    .fill(Color.black)
                    .overlay {
                        HStack(spacing: 4) {
                            Image(systemName: "speaker.slash.fill")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(Self.muteCoral)
                            Spacer(minLength: 4)
                            Text("Muted")
                                .font(.system(size: 7.5, weight: .semibold))
                                .foregroundStyle(Self.muteCoral)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                    }
                    .frame(width: 90, height: 17)
            }
        }
    }
}
