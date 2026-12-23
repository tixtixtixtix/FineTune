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
                        subtitle: "Configure 200% soft-limited boost and 3-band EQ defaults",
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
                        infoTip: "Assign global shortcuts to open Advanced Audio Control, toggle Global Mute, toggle Mic Mute, or toggle 200% Boost Mode."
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
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("3-Band Equalizer defaults")
            } content: {
                DropletSettingsCard {
                    settingsUnifiedPickerRow(
                        title: "Default EQ preset",
                        subtitle: "Applied automatically to newly detected audio apps and available to apply to all running apps.",
                        options: DropletAudioEngine.EQPreset.allCases,
                        groupPosition: .top,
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
                        infoTip: "Immediately updates LOW, MID, and HIGH bands for all running audio apps."
                    ) {
                        Button("Apply \(engine.defaultEQPreset.rawValue)") {
                            engine.applyDefaultPresetToAllApps(engine.defaultEQPreset)
                        }
                        .controlSize(.small)
                    }
                }
            }

            // Temporary live EQ waveform sensitivity tuner for dialing in optimal frequency responsiveness
            DropletSettingsSection {
                settingsSectionHeader("Waveform sensitivity (Test)")
            } content: {
                DropletSettingsCard {
                    DropletControlRow(
                        title: "Preview app",
                        infoTip: "Select any active audio app to monitor its live 52-bar EQ waveform right here while tuning sensitivity."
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
                        selectedApp: selectedPreviewApp
                    )

                    DropletToggleRow(
                        title: "Global sensitivity only",
                        subtitle: "Scale the entire live EQ waveform uniformly, or turn off to customize each frequency band below.",
                        isOn: $engine.waveformSensitivity.useGlobalOnly
                    )

                    DropletSliderRow(
                        title: "Global sensitivity",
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

                    WaveformSensitivityEqualizerView(config: $engine.waveformSensitivity)
                        .disabled(engine.waveformSensitivity.useGlobalOnly)
                        .opacity(engine.waveformSensitivity.useGlobalOnly ? 0.42 : 1.0)
                        .animation(DroppyAnimation.state, value: engine.waveformSensitivity.useGlobalOnly)

                    DropletControlRow(
                        title: "Waveform sensitivity values",
                        infoTip: "Copy the current global and per-band waveform sensitivity values to your clipboard."
                    ) {
                        HStack(spacing: 8) {
                            Button("Reset") {
                                withAnimation(DroppyAnimation.state) {
                                    engine.resetWaveformSensitivity()
                                }
                            }
                            .controlSize(.small)
                            .disabled(engine.waveformSensitivity == .default)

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

/// Live 60fps 52-bar AirPods-style EQ waveform preview card inside Settings for testing sensitivity in real time.
private struct LiveWaveformSettingsPreviewCard: View {
    let engine: DropletAudioEngine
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

                // Band labels aligned with the 3 vertical dashed guides (matching notch EQ 1:1)
                GeometryReader { geo in
                    let w = max(geo.size.width, 1)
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

        var dashed = Path()
        for x in [lowX, midX, highX] {
            dashed.move(to: CGPoint(x: x, y: 2))
            dashed.addLine(to: CGPoint(x: x, y: h - 2))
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

/// Interactive 5-band vertical sensitivity equalizer for testing live EQ waveform balance.
private struct WaveformSensitivityEqualizerView: View {
    @Binding var config: DropletWaveformSensitivityConfig

    private enum Band: Int, CaseIterable, Identifiable {
        case low, lowMid, mid, highMid, high

        var id: Int { rawValue }
        var title: String {
            switch self {
            case .low: return "LOW"
            case .lowMid: return "LO-MID"
            case .mid: return "MID"
            case .highMid: return "HI-MID"
            case .high: return "HIGH"
            }
        }
        var frequencyLabel: String {
            switch self {
            case .low: return "45–160Hz"
            case .lowMid: return "160–500Hz"
            case .mid: return "500–1.6k"
            case .highMid: return "1.6–5k"
            case .high: return "5–16kHz"
            }
        }
        var tint: Color {
            switch self {
            case .low: return Color(red: 0.0, green: 0.70, blue: 1.0)
            case .lowMid: return Color(red: 0.42, green: 0.98, blue: 1.0)
            case .mid: return Color(red: 0.15, green: 0.98, blue: 0.60)
            case .highMid: return Color(red: 0.92, green: 1.0, blue: 0.39)
            case .high: return Color(red: 0.99, green: 0.70, blue: 0.30)
            }
        }
    }

    private func value(for band: Band) -> Double {
        switch band {
        case .low: return config.lowSensitivity
        case .lowMid: return config.lowMidSensitivity
        case .mid: return config.midSensitivity
        case .highMid: return config.highMidSensitivity
        case .high: return config.highSensitivity
        }
    }

    private func setValue(_ raw: Double, for band: Band) {
        let clamped = DropletWaveformSensitivityConfig.clamp(raw, to: DropletWaveformSensitivityConfig.bandRange)
        let stepped = (clamped * 20).rounded() / 20 // crisp 0.05x increments
        switch band {
        case .low: config.lowSensitivity = stepped
        case .lowMid: config.lowMidSensitivity = stepped
        case .mid: config.midSensitivity = stepped
        case .highMid: config.highMidSensitivity = stepped
        case .high: config.highSensitivity = stepped
        }
    }

    private func normalized(for val: Double) -> CGFloat {
        let range = DropletWaveformSensitivityConfig.bandRange
        let span = max(range.upperBound - range.lowerBound, 0.001)
        return CGFloat(min(max((val - range.lowerBound) / span, 0), 1))
    }

    private func valueForNormalized(_ norm: CGFloat) -> Double {
        let range = DropletWaveformSensitivityConfig.bandRange
        return range.lowerBound + Double(min(max(norm, 0), 1)) * (range.upperBound - range.lowerBound)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Per-band sensitivity equalizer")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Drag bars · Double-click to reset to 1.00x")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }

            HStack(spacing: 10) {
                ForEach(Band.allCases) { band in
                    let val = value(for: band)
                    let norm = normalized(for: val)
                    let unityNorm = normalized(for: 1.0)

                    VStack(spacing: 6) {
                        Text(String(format: "%.2fx", val))
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.primary)

                        GeometryReader { geo in
                            let h = max(geo.size.height, 1)
                            let fillHeight = max(8, norm * h)
                            let unityY = h * (1 - unityNorm)

                            ZStack(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.primary.opacity(0.08))

                                // 1.00x neutral reference tick
                                Rectangle()
                                    .fill(Color.primary.opacity(0.28))
                                    .frame(height: 1)
                                    .position(x: geo.size.width * 0.5, y: unityY)
                                    .allowsHitTesting(false)

                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: [band.tint.opacity(0.92), band.tint.opacity(0.45)],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                    )
                                    .frame(height: fillHeight)
                                    .allowsHitTesting(false)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { drag in
                                        let nextNorm = 1 - min(max(drag.location.y / h, 0), 1)
                                        setValue(valueForNormalized(nextNorm), for: band)
                                    }
                            )
                            .onTapGesture(count: 2) {
                                withAnimation(DroppyAnimation.state) {
                                    setValue(1.0, for: band)
                                }
                            }
                        }
                        .frame(height: 112)

                        VStack(spacing: 1) {
                            Text(band.title)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.primary)
                            Text(band.frequencyLabel)
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.black.opacity(0.22))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
        .padding(.vertical, 4)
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
                    subtitle: "Show audio mute, microphone mute, and boost transitions in the notch.",
                    isOn: $engine.liveActivityEnabled
                )
                DropletToggleRow(
                    title: "Keep muted status beside notch",
                    subtitle: "Keeps audio mute and microphone mute beside the notch while active. Boost only appears briefly when toggled.",
                    isOn: $engine.showPersistentMuteBesideNotch
                )
                .disabled(!engine.liveActivityEnabled)
            }

            DropletSettingsSection {
                settingsSectionHeader("Style")
            } content: {
                DropletSettingsCard {
                    HStack(alignment: .top, spacing: 12) {
                        LiveActivityStyleOptionCard(
                            style: .compact,
                            isSelected: engine.liveActivityStyle == .compact,
                            outputName: engine.activeOutputDisplayName,
                            onSelect: {
                                withAnimation(DroppyAnimation.state) {
                                    engine.liveActivityStyle = .compact
                                }
                            }
                        )
                        LiveActivityStyleOptionCard(
                            style: .expanded,
                            isSelected: engine.liveActivityStyle == .expanded,
                            outputName: engine.activeOutputDisplayName,
                            onSelect: {
                                withAnimation(DroppyAnimation.state) {
                                    engine.liveActivityStyle = .expanded
                                }
                            }
                        )
                    }
                    .padding(.vertical, 4)
                    .disabled(!engine.liveActivityEnabled)
                    .opacity(engine.liveActivityEnabled ? 1 : 0.48)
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

private struct LiveActivityStyleOptionCard: View {
    let style: DropletAudioEngine.AudioLiveActivityStyle
    let isSelected: Bool
    let outputName: String
    let onSelect: () -> Void

    private static let muteCoral = Color(red: 1.0, green: 0.34, blue: 0.34)

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 10) {
                previewStage
                    .frame(maxWidth: .infinity)
                    .frame(height: 82)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.black.opacity(0.42))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                HStack(alignment: .center, spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(style.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(style.subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.45))
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor : Color.primary.opacity(0.10),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(style.title) style")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var previewStage: some View {
        switch style {
        case .compact:
            // Mini notch-top mockup: tightly wraps the notch with leading red glyph + trailing "Muted"
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Image(systemName: "speaker.slash.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Self.muteCoral)
                        .frame(width: 30, alignment: .leading)

                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.white.opacity(0.07))
                        .frame(width: 58, height: 14)

                    Text("Muted")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Self.muteCoral)
                        .frame(width: 40, alignment: .trailing)
                }
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 9,
                        bottomTrailingRadius: 9,
                        topTrailingRadius: 0,
                        style: .continuous
                    )
                    .fill(Color.black)
                )
                Spacer(minLength: 0)
            }

        case .expanded:
            // Mini below-notch card mockup: 2-line left text ("Muted" / output name) + right large coral glyph
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.white.opacity(0.07))
                        .frame(width: 54, height: 10)
                        .padding(.top, 3)

                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text("Muted")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text(outputName)
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(Self.muteCoral)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "speaker.slash.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Self.muteCoral)
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 10)
                }
                .frame(maxWidth: 168)
                .background(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 14,
                        bottomTrailingRadius: 14,
                        topTrailingRadius: 0,
                        style: .continuous
                    )
                    .fill(Color.black)
                )
                Spacer(minLength: 0)
            }
        }
    }
}
