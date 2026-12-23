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
import DroppyKit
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
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                    }
                    DropletControlRow(
                        title: "Expanded mixer",
                        infoTip: "Open the full Advanced Audio Control mixer in the notch right now."
                    ) {
                        Button("Open in notch") {
                            onOpenMixer()
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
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
                        .buttonStyle(.bordered)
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
                        .buttonStyle(.bordered)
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
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
    }
}
