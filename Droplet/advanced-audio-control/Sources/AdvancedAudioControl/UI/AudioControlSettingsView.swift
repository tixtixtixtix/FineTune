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

// MARK: - Settings Icon Loader (Apple Icon Composer Exports, Memoized)

@MainActor
enum DropletSettingsIconLoader {
    private static var cache: [String: NSImage] = [:]

    static func image(named name: String) -> NSImage? {
        if let cached = cache[name] {
            return cached
        }
        let bundle = Bundle(for: AdvancedAudioControlDroplet.self)
        if let url = bundle.url(forResource: name, withExtension: "png", subdirectory: "Assets/SettingsIcons"),
           let img = NSImage(contentsOf: url) {
            cache[name] = img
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
            cache[name] = img
            return img
        }
        return nil
    }
}

// MARK: - Main Settings Pane (Droppy Settings → Advanced Audio Control)

struct AudioControlSettingsPane: View {
    @Bindable var engine: DropletAudioEngine
    let onOpenShortcuts: () -> Void
    let onOpenMixer: () -> Void

    private static let systemDefaultOptionID = "__system_default__"

    private var globalMasterSelection: Binding<String> {
        Binding(
            get: {
                if let uid = engine.globalMasterDeviceUID,
                   engine.outputDevices.contains(where: { $0.uid == uid }) {
                    return uid
                }
                return Self.systemDefaultOptionID
            },
            set: { uid in
                engine.setGlobalMaster(deviceUID: uid == Self.systemDefaultOptionID ? nil : uid)
            }
        )
    }

    var body: some View {
        DropletSettingsPane {
            DropletSettingsSection {
                settingsSectionHeader("Global Master")
            } content: {
                DropletSettingsCard {
                    DropletControlRow(
                        title: "Global Volume reference",
                        infoTip: "Apps routed to Global Master automatically play through this output device, or follow macOS System Default when switching outputs."
                    ) {
                        DropletLiquidMenuPicker(
                            "Global Master",
                            selection: globalMasterSelection,
                            options: [
                                SettingsPickerOption(
                                    id: Self.systemDefaultOptionID,
                                    title: "Follow System Default",
                                    icon: "globe"
                                )
                            ] + engine.outputDevices.map {
                                SettingsPickerOption(id: $0.uid, title: $0.name, icon: $0.symbolName)
                            }
                        )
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
                    DropletControlRow(
                        title: "Reset all app overrides",
                        infoTip: "Reset all per-app volume (100%), mute, output routing (Global Master), and EQ overrides."
                    ) {
                        Button("Reset all apps") {
                            engine.resetAllAppOverrides()
                        }
                        .controlSize(.small)
                        .disabled(!engine.hasAnyAppOverrides)
                    }
                    DropletControlRow(
                        title: "Reset microphone overrides",
                        infoTip: "Return all applications to follow the default microphone."
                    ) {
                        Button("Reset all to Default") {
                            engine.resetAllAppInputRoutesToDefault()
                        }
                        .controlSize(.small)
                        .disabled(engine.savedAppInputRoutes.isEmpty)
                    }
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Devices")
            } content: {
                DropletSettingsCard {
                    DropletSettingsPageLink(
                        "Preferred devices",
                        subtitle: "Set automatic priority when audio devices connect",
                        page: AudioControlSettingsPageID.preferredDevices,
                        icon: DropletSettingsIconLoader.image(named: "PreferredDevices")
                    )
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Equalizer")
            } content: {
                DropletSettingsCard {
                    DropletSettingsPageLink(
                        "Equalizer",
                        subtitle: "Basic, Conductor & Maestro EQ tiers, AutoEQ, and saved presets",
                        page: AudioControlSettingsPageID.equalizerBoost,
                        icon: DropletSettingsIconLoader.image(named: "EqualizerBoost")
                    )
                    DropletToggleRow(
                        title: "Boost Mode (0–200%)",
                        subtitle: "Extends slider range to 200% with soft-knee clipping protection and a 100% midpoint marker.",
                        isOn: $engine.isBoostMode
                    )
                    DropletToggleRow(
                        title: "Soft-knee clipping limiter",
                        subtitle: "Smoothly compresses peaks above -0.5 dBFS to keep boosted audio clean without harsh digital distortion.",
                        isOn: $engine.softLimiterEnabled
                    )
                    DropletToggleRow(
                        title: "Allow Boost on app volume shortcuts",
                        subtitle: "When enabled, pressing Increase Focused App Volume at 100% automatically enables Boost Mode and steps up to 200%.",
                        isOn: $engine.allowBoostOnFocusedAppVolumeShortcut
                    )
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Interface & controls")
            } content: {
                DropletSettingsCard {
                    DropletSettingsPageLink(
                        "Live Activity",
                        subtitle: "Compact or expanded notch feedback for mute and boost",
                        page: AudioControlSettingsPageID.liveActivity,
                        icon: DropletSettingsIconLoader.image(named: "LiveActivity")
                    )
                    DropletSettingsPageLink(
                        "Live waveform",
                        subtitle: "Calibrate the cosmetic 52-bar FFT spectrum visualizer",
                        page: AudioControlSettingsPageID.liveWaveform,
                        icon: DropletSettingsIconLoader.image(named: "EqualizerBoost")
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
                }
            }
        }
        .onAppear {
            engine.beginObservingSurface()
            engine.refreshAllDevices(triggerPreferredSwitch: false)
        }
        .onDisappear { engine.endObservingSurface() }
    }
}

enum AudioControlSettingsPageID {
    static let preferredDevices = "preferred-devices"
    static let equalizerBoost = "equalizer-boost"
    static let autoEQ = "auto-eq"
    static let customEQPresets = "custom-eq-presets"
    static let liveActivity = "live-activity"
    static let liveWaveform = "live-waveform"
}

// MARK: - Sub-Page 1: Preferred Devices (Settings Only)

struct PreferredDevicesSettingsPage: View {
    @Bindable var engine: DropletAudioEngine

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

// MARK: - Sub-Page 2: Preferred Devices (Settings Only)

// MARK: - Sub-Page: AutoEQ Headphone Correction

struct AutoEQSettingsPage: View {
    @Bindable var engine: DropletAudioEngine
    @State private var selectedDeviceUID: String = ""
    @State private var searchQuery: String = ""
    @State private var isFetchingProfileID: String? = nil
    @State private var showingImporter: Bool = false
    @State private var showCustomCreator: Bool = false
    @State private var customName: String = ""
    @State private var customParametricText: String = "Preamp: -4.0 dB\nFilter 1: ON PK Fc 100 Hz Gain 3.0 dB Q 1.0"

    private static let noPresetOptionID = "__none__"

    private var targetDeviceUID: String {
        if !selectedDeviceUID.isEmpty,
           engine.outputDevices.contains(where: { $0.uid == selectedDeviceUID }) {
            return selectedDeviceUID
        }
        return engine.resolvedGlobalMasterUID.isEmpty
            ? (engine.outputDevices.first?.uid ?? "")
            : engine.resolvedGlobalMasterUID
    }

    private var currentProfile: DropletAutoEQProfile? {
        guard !targetDeviceUID.isEmpty else { return nil }
        return engine.selectedAutoEQProfile(for: targetDeviceUID)
    }

    private var isDeviceAutoEQActive: Bool {
        guard !targetDeviceUID.isEmpty else { return false }
        return engine.isAutoEQEnabled(for: targetDeviceUID)
    }

    private var autoEQActivationBinding: Binding<Bool> {
        Binding(
            get: { isDeviceAutoEQActive },
            set: { enabled in
                guard !targetDeviceUID.isEmpty, currentProfile != nil else { return }
                withAnimation(DroppyAnimation.state) {
                    engine.setAutoEQEnabled(enabled, forDeviceUID: targetDeviceUID)
                }
            }
        )
    }

    private var devicePresetSelectionBinding: Binding<String> {
        Binding(
            get: { currentProfile?.id ?? Self.noPresetOptionID },
            set: { nextID in
                guard !targetDeviceUID.isEmpty else { return }
                if nextID == Self.noPresetOptionID {
                    engine.clearAutoEQ(forDeviceUID: targetDeviceUID)
                } else if let profile = engine.autoEQCatalogService.profile(forID: nextID) {
                    engine.selectAutoEQProfile(profile, forDeviceUID: targetDeviceUID)
                }
            }
        )
    }

    private var savedProfilesSorted: [DropletAutoEQProfile] {
        engine.autoEQCatalogService.savedProfiles.values
            .filter { $0.id != "__live_preview__" }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var matchingEntries: [DropletAutoEQCatalogEntry] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let terms = query.lowercased().split(whereSeparator: { $0.isWhitespace })
        return engine.autoEQCatalogService.catalog
            .filter { entry in
                let haystack = "\(entry.name) \(entry.measuredBy)".lowercased()
                return terms.allSatisfy { haystack.contains($0) }
            }
            .prefix(30)
            .map { $0 }
    }

    var body: some View {
        DropletSettingsPage {
            DropletSettingsSection {
                settingsSectionHeader("AutoEQ headphone correction")
            } content: {
                DropletSettingsCard {
                    DropletToggleRow(
                        title: "AutoEQ Headphone Correction",
                        subtitle: currentProfile == nil
                            ? "Select or apply a preset below to enable AutoEQ."
                            : "Apply headphone-specific parametric correction for the selected output device.",
                        isOn: autoEQActivationBinding
                    )
                    .disabled(currentProfile == nil)

                    if !engine.outputDevices.isEmpty {
                        DropletControlRow(
                            title: "Output device",
                            infoTip: "Each output device can store its own AutoEQ preset or be set to None."
                        ) {
                            let binding = Binding<String>(
                                get: { targetDeviceUID },
                                set: { nextUID in
                                    selectedDeviceUID = nextUID
                                }
                            )
                            DropletLiquidMenuPicker(
                                "Output device",
                                selection: binding,
                                options: engine.outputDevices.map {
                                    SettingsPickerOption(id: $0.uid, title: $0.name, icon: $0.symbolName)
                                }
                            )
                        }

                        DropletControlRow(
                            title: "Device preset",
                            infoTip: "Choose a saved AutoEQ preset for this device, or select None to leave this device uncorrected."
                        ) {
                            DropletLiquidMenuPicker(
                                "Device preset",
                                selection: devicePresetSelectionBinding,
                                options: [
                                    SettingsPickerOption(
                                        id: Self.noPresetOptionID,
                                        title: "None (No preset)",
                                        icon: "minus.circle"
                                    )
                                ] + savedProfilesSorted.map {
                                    SettingsPickerOption(
                                        id: $0.id,
                                        title: $0.name,
                                        icon: "headphones"
                                    )
                                }
                            )
                        }
                    }

                    DropletToggleRow(
                        title: "Apply profile preamp",
                        subtitle: "Reduces gain before EQ to prevent clipping. Turn off to rely on the soft limiter.",
                        isOn: Binding(
                            get: { engine.autoEQPreampEnabled },
                            set: { engine.setAutoEQPreampEnabled($0) }
                        )
                    )

                    if engine.shouldShowAutoEQCombineWarning(for: targetDeviceUID) {
                        autoEQCombineWarningRow(isCustomEQActive: engine.isCustomEQEnabled)
                    }
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Saved AutoEQ presets")
            } content: {
                DropletSettingsCard {
                    if savedProfilesSorted.isEmpty {
                        DropletControlRow(
                            title: "No saved presets yet",
                            infoTip: "Search the AutoEQ catalog, import a ParametricEQ .txt file, or create a custom profile below."
                        ) {
                            DropletValuePill(text: "Empty")
                        }
                    } else {
                        ForEach(savedProfilesSorted) { profile in
                            let isAssigned = currentProfile?.id == profile.id
                            DropletControlRow(
                                title: profile.name,
                                infoTip: profile.measuredBy.map { "Measured by \($0) · \(profile.filters.count) filters" }
                                    ?? "\(profile.filters.count) parametric filters"
                            ) {
                                HStack(spacing: 6) {
                                    if isAssigned {
                                        Button("Active") {
                                            if !targetDeviceUID.isEmpty {
                                                engine.clearAutoEQ(forDeviceUID: targetDeviceUID)
                                            }
                                        }
                                        .controlSize(.small)
                                        .dropletSettingsButton(prominent: true)
                                        .help("Click to unassign from this device")
                                    } else {
                                        Button("Apply") {
                                            guard !targetDeviceUID.isEmpty else { return }
                                            engine.selectAutoEQProfile(profile, forDeviceUID: targetDeviceUID)
                                        }
                                        .controlSize(.small)
                                        .disabled(targetDeviceUID.isEmpty)
                                    }

                                    Button("Delete") {
                                        engine.deleteSavedAutoEQProfile(id: profile.id)
                                    }
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("AutoEQ catalog")
            } content: {
                DropletSettingsCard {
                    DropletStackedRow(
                        title: "Search AutoEQ catalog",
                        infoTip: "Search thousands of headphone and IEM ParametricEQ profiles from the AutoEQ repository."
                    ) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                TextField("", text: $searchQuery, prompt: Text("Search headphones or IEMs (e.g. HD 600, AirPods Max)..."))
                                    .labelsHidden()
                                    .textFieldStyle(.roundedBorder)

                                if !searchQuery.isEmpty {
                                    Button {
                                        searchQuery = ""
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }

                                Button("Import .txt") {
                                    showingImporter = true
                                }
                                .controlSize(.small)

                                Button(showCustomCreator ? "Cancel" : "Create") {
                                    showCustomCreator.toggle()
                                }
                                .controlSize(.small)
                            }

                            HStack(spacing: 8) {
                                switch engine.autoEQCatalogService.catalogState {
                                case .idle:
                                    Button("Load catalog") {
                                        Task {
                                            await engine.autoEQCatalogService.loadCatalogIfNeeded()
                                        }
                                    }
                                    .controlSize(.small)
                                case .loading:
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("Loading AutoEQ catalog…")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                case .loaded:
                                    let count = engine.autoEQCatalogService.catalog.count
                                    if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        Text("\(count) profiles available — type to search")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text("\(matchingEntries.count) match\(matchingEntries.count == 1 ? "" : "es")\(matchingEntries.count == 30 ? " (showing top 30)" : "")")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                case .error(let message):
                                    Text(message)
                                        .font(.caption)
                                        .foregroundStyle(.red)
                                    Button("Retry") {
                                        Task {
                                            await engine.autoEQCatalogService.refreshCatalogFromGitHub()
                                        }
                                    }
                                    .controlSize(.small)
                                }
                            }

                            if !matchingEntries.isEmpty {
                                ScrollView {
                                    LazyVStack(spacing: 0) {
                                        ForEach(matchingEntries) { entry in
                                            let isAlreadySaved = engine.autoEQCatalogService.profile(forID: entry.id) != nil
                                            let isFetching = isFetchingProfileID == entry.id
                                            HStack(spacing: 8) {
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(entry.name)
                                                        .font(.system(size: 12.5, weight: .medium))
                                                        .lineLimit(1)
                                                    Text(entry.measuredBy)
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                }
                                                Spacer(minLength: 8)

                                                if isFetching {
                                                    ProgressView()
                                                        .controlSize(.small)
                                                } else {
                                                    Button(isAlreadySaved ? "Saved" : "Save") {
                                                        isFetchingProfileID = entry.id
                                                        Task {
                                                            if let profile = await engine.autoEQCatalogService.fetchProfile(for: entry) {
                                                                engine.saveAutoEQProfile(profile)
                                                            }
                                                            isFetchingProfileID = nil
                                                        }
                                                    }
                                                    .controlSize(.small)
                                                    .disabled(isAlreadySaved || isFetchingProfileID != nil)

                                                    Button("Save & Apply") {
                                                        guard !targetDeviceUID.isEmpty else { return }
                                                        isFetchingProfileID = entry.id
                                                        Task {
                                                            if let profile = await engine.autoEQCatalogService.fetchProfile(for: entry) {
                                                                engine.selectAutoEQProfile(profile, forDeviceUID: targetDeviceUID)
                                                            }
                                                            isFetchingProfileID = nil
                                                        }
                                                    }
                                                    .controlSize(.small)
                                                    .disabled(targetDeviceUID.isEmpty || isFetchingProfileID != nil)
                                                }
                                            }
                                            .padding(.vertical, 6)
                                            .padding(.horizontal, 8)

                                            if entry.id != matchingEntries.last?.id {
                                                Divider()
                                            }
                                        }
                                    }
                                }
                                .frame(maxHeight: 230)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color.primary.opacity(0.035))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                                )
                            }
                        }
                    }

                    if showCustomCreator {
                        DropletControlRow(title: "Custom AutoEQ name") {
                            TextField("", text: $customName, prompt: Text("My Headphones"))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 200)
                        }

                        DropletStackedRow(
                            title: "ParametricEQ filters",
                            infoTip: "Paste EqualizerAPO filter lines (Preamp, PK/LS/HS)."
                        ) {
                            VStack(alignment: .trailing, spacing: 6) {
                                TextEditor(text: $customParametricText)
                                    .font(.system(size: 11, design: .monospaced))
                                    .frame(height: 68)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                                    )
                                HStack(spacing: 6) {
                                    Button("Save") {
                                        let trimmed = customName.trimmingCharacters(in: .whitespacesAndNewlines)
                                        if let parsed = DropletAutoEQParser.parse(
                                            text: customParametricText,
                                            name: trimmed,
                                            source: .imported
                                        ) {
                                            engine.saveAutoEQProfile(parsed)
                                            customName = ""
                                            showCustomCreator = false
                                        }
                                    }
                                    .controlSize(.small)
                                    .disabled(customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                                    Button("Save & Apply") {
                                        guard !targetDeviceUID.isEmpty else { return }
                                        if engine.createCustomAutoEQProfile(
                                            name: customName,
                                            parametricText: customParametricText,
                                            forDeviceUID: targetDeviceUID
                                        ) {
                                            customName = ""
                                            showCustomCreator = false
                                        }
                                    }
                                    .controlSize(.small)
                                    .disabled(customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || targetDeviceUID.isEmpty)
                                }
                            }
                        }
                    }
                }
            }
        }
        .onAppear {
            engine.beginObservingSurface()
            engine.refreshAllDevices(triggerPreferredSwitch: false)
        }
        .onDisappear {
            engine.endObservingSurface()
        }
        .task {
            await engine.autoEQCatalogService.loadCatalogIfNeeded()
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.plainText],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first,
               let profile = engine.autoEQCatalogService.importProfile(from: url) {
                engine.saveAutoEQProfile(profile)
                if !targetDeviceUID.isEmpty {
                    engine.selectAutoEQProfile(profile, forDeviceUID: targetDeviceUID)
                }
            }
        }
    }
}

// MARK: - Saved Custom EQ Presets Settings Section (Unified Tier Editor)

private struct SavedEQPresetsSettingsSection: View {
    let engine: DropletAudioEngine
    @State private var presetName: String = ""

    // Level 1: 3-Band
    @State private var draftLowDB: Double = 0
    @State private var draftMidDB: Double = 0
    @State private var draftHighDB: Double = 0

    // Level 2: 10-Band + Preamp
    @State private var draftTenBands: [Double] = Array(repeating: 0, count: DropletThreeBandEQ.bandCount)
    @State private var draftTenBandPreamp: Double = 0
    @State private var livePreviewTenBand: Bool = false

    // Level 3: Parametric Curve (AutoEQ profile)
    @State private var draftParametricPreamp: Double = -4.0
    @State private var draftParametricFilters: [DropletAutoEQFilter] = [
        DropletAutoEQFilter(type: .lowShelf, frequency: 105, gainDB: 3.5, q: 0.71),
        DropletAutoEQFilter(type: .peaking, frequency: 1000, gainDB: -1.5, q: 1.41),
        DropletAutoEQFilter(type: .highShelf, frequency: 8000, gainDB: 2.0, q: 0.71)
    ]
    @State private var selectedFilterIndex: Int = 0
    @State private var draftParametricText: String = ""
    @State private var showingParametricImporter: Bool = false
    @State private var livePreviewParametric: Bool = false

    private var targetOutputUID: String {
        engine.resolvedGlobalMasterUID.isEmpty
            ? (engine.outputDevices.first?.uid ?? "")
            : engine.resolvedGlobalMasterUID
    }

    private var nextDefaultPresetName: String {
        let existingNames = Set(
            engine.customEQPresets.map { $0.name.lowercased() }
            + engine.autoEQCatalogService.savedProfiles.values.map { $0.name.lowercased() }
        )
        var index = 1
        while existingNames.contains("custom preset \(index)") {
            index += 1
        }
        return "Custom Preset \(index)"
    }

    var body: some View {
        DropletSettingsSection {
            settingsSectionHeader("Custom EQ presets (\(engine.eqExperienceTier.rawValue))")
        } content: {
            DropletSettingsCard {
                DropletControlRow(
                    title: "Preset name",
                    infoTip: "Saved presets are stored in Droppy preferences and persist across updates. Leave blank to auto-name."
                ) {
                    HStack(spacing: 6) {
                        TextField("", text: $presetName, prompt: Text(nextDefaultPresetName))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 155)

                        if engine.eqExperienceTier != .maestro {
                            Button("From Master") {
                                loadFromMaster()
                            }
                            .controlSize(.small)
                        }

                        Button(engine.eqExperienceTier == .maestro ? "Save & Apply" : "Save") {
                            saveCurrentDraft()
                        }
                        .controlSize(.small)
                    }
                }

                switch engine.eqExperienceTier {
                case .basic:
                    DropletSliderRow(
                        title: "Low",
                        value: String(format: "%+.1f dB", draftLowDB),
                        binding: $draftLowDB,
                        range: -12...12,
                        step: 0.5
                    )
                    DropletSliderRow(
                        title: "Mid",
                        value: String(format: "%+.1f dB", draftMidDB),
                        binding: $draftMidDB,
                        range: -12...12,
                        step: 0.5
                    )
                    DropletSliderRow(
                        title: "High",
                        value: String(format: "%+.1f dB", draftHighDB),
                        binding: $draftHighDB,
                        range: -12...12,
                        step: 0.5
                    )

                case .conductor:
                    DropletToggleRow(
                        title: "Live test while editing",
                        subtitle: "Hear 10-band and preamp changes immediately while dragging sliders.",
                        isOn: $livePreviewTenBand
                    )

                    DropletStackedRow(
                        title: "Conductor 10-band equalizer",
                        infoTip: "Preamp (-12 to +12 dB) + 10 ISO bands (32 Hz to 16 kHz)."
                    ) {
                        TenBandSettingsEditor(
                            preampDB: $draftTenBandPreamp,
                            bandsDB: $draftTenBands,
                            onChange: {
                                if livePreviewTenBand {
                                    let eq = DropletThreeBandEQ(
                                        bandsDB: draftTenBands,
                                        preampDB: draftTenBandPreamp,
                                        isEnabled: true
                                    )
                                    engine.previewMasterEQ(eq)
                                }
                            },
                            onCommit: {
                                if livePreviewTenBand {
                                    let eq = DropletThreeBandEQ(
                                        bandsDB: draftTenBands,
                                        preampDB: draftTenBandPreamp,
                                        isEnabled: true
                                    )
                                    engine.setMasterEQ(eq)
                                }
                            }
                        )
                    }

                case .maestro:
                    DropletToggleRow(
                        title: "Live test while editing",
                        subtitle: "Applies the parametric curve to the active output device while editing.",
                        isOn: $livePreviewParametric
                    )
                    .onChange(of: livePreviewParametric) { _, isOn in
                        if isOn {
                            previewParametricIfNeeded()
                        } else if !targetOutputUID.isEmpty {
                            engine.clearLivePreviewAutoEQ(forDeviceUID: targetOutputUID)
                        }
                    }

                    DropletSliderRow(
                        title: "Preamp",
                        value: String(format: "%+.1f dB", draftParametricPreamp),
                        binding: Binding(
                            get: { draftParametricPreamp },
                            set: { next in
                                draftParametricPreamp = next
                                syncTextFromParametricFilters()
                                previewParametricIfNeeded()
                            }
                        ),
                        range: -12...12,
                        step: 0.5
                    )

                    DropletStackedRow(
                        title: "Maestro parametric curve (20 Hz – 20 kHz)",
                        infoTip: "Drag control points over the live FFT spectrum to adjust frequency and gain. Syncs two-way with EqualizerAPO ParametricEQ.txt below."
                    ) {
                        ParametricCurveSettingsEditor(
                            engine: engine,
                            filters: $draftParametricFilters,
                            selectedIndex: $selectedFilterIndex,
                            onChange: {
                                syncTextFromParametricFilters()
                                previewParametricIfNeeded()
                            }
                        )
                    }

                    DropletStackedRow(
                        title: "EqualizerAPO ParametricEQ.txt",
                        infoTip: "Paste or import EqualizerAPO filter lines — edits update the curve above."
                    ) {
                        VStack(alignment: .leading, spacing: 6) {
                            TextEditor(text: $draftParametricText)
                                .font(.system(size: 11, design: .monospaced))
                                .frame(height: 76)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                                )
                                .onChange(of: draftParametricText) { _, newValue in
                                    syncParametricFiltersFromText(newValue)
                                }

                            HStack(spacing: 6) {
                                Button("Import .txt") {
                                    showingParametricImporter = true
                                }
                                .controlSize(.small)

                                Button("Add band") {
                                    guard draftParametricFilters.count < DropletAutoEQProfile.maxFilters else { return }
                                    draftParametricFilters.append(
                                        DropletAutoEQFilter(type: .peaking, frequency: 2000, gainDB: 0, q: 1.41)
                                    )
                                    selectedFilterIndex = draftParametricFilters.count - 1
                                    syncTextFromParametricFilters()
                                    previewParametricIfNeeded()
                                }
                                .controlSize(.small)
                                .disabled(draftParametricFilters.count >= DropletAutoEQProfile.maxFilters)

                                Button("Remove band") {
                                    guard draftParametricFilters.indices.contains(selectedFilterIndex),
                                          draftParametricFilters.count > 1 else { return }
                                    draftParametricFilters.remove(at: selectedFilterIndex)
                                    selectedFilterIndex = max(0, min(selectedFilterIndex, draftParametricFilters.count - 1))
                                    syncTextFromParametricFilters()
                                    previewParametricIfNeeded()
                                }
                                .controlSize(.small)
                                .disabled(draftParametricFilters.count <= 1)
                            }
                        }
                    }
                }

                ForEach(engine.customEQPresets) { preset in
                    DropletControlRow(title: preset.name) {
                        HStack(spacing: 6) {
                            Button("Master") {
                                withAnimation(DroppyAnimation.state) {
                                    engine.setMasterEQ(preset.eq)
                                }
                            }
                            .controlSize(.small)

                            Button("Apps") {
                                for app in engine.apps {
                                    engine.setAppEQ(pid: app.id, eq: preset.eq)
                                }
                            }
                            .controlSize(.small)
                            .disabled(engine.apps.isEmpty)

                            Button("Delete") {
                                engine.deleteCustomEQPreset(id: preset.id)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
        .onAppear {
            if draftParametricText.isEmpty {
                syncTextFromParametricFilters()
            }
        }
        .onDisappear {
            if !targetOutputUID.isEmpty {
                engine.clearLivePreviewAutoEQ(forDeviceUID: targetOutputUID)
            }
        }
        .fileImporter(
            isPresented: $showingParametricImporter,
            allowedContentTypes: [.plainText],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                if let text = try? String(contentsOf: url, encoding: .utf8) {
                    draftParametricText = text
                    syncParametricFiltersFromText(text)
                    if presetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        presetName = url.deletingPathExtension().lastPathComponent
                            .replacingOccurrences(of: " ParametricEQ", with: "")
                    }
                }
            }
        }
    }

    private func loadFromMaster() {
        draftLowDB = Double(engine.masterEQ.lowDB)
        draftMidDB = Double(engine.masterEQ.midDB)
        draftHighDB = Double(engine.masterEQ.highDB)
        draftTenBands = engine.masterEQ.effectiveTenBandGainsDB(for: .advanced).map { Double($0) }
        draftTenBandPreamp = engine.masterEQ.preampDB
    }

    private func saveCurrentDraft() {
        let trimmed = presetName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmed.isEmpty ? nextDefaultPresetName : trimmed

        switch engine.eqExperienceTier {
        case .basic:
            let eq = DropletThreeBandEQ(
                lowDB: draftLowDB,
                midDB: draftMidDB,
                highDB: draftHighDB,
                isEnabled: true
            )
            engine.saveCustomEQPreset(name: resolvedName, eq: eq)
            presetName = ""

        case .conductor:
            let eq = DropletThreeBandEQ(
                bandsDB: draftTenBands,
                preampDB: draftTenBandPreamp,
                isEnabled: true
            )
            engine.saveCustomEQPreset(name: resolvedName, eq: eq)
            presetName = ""

        case .maestro:
            let profile = DropletAutoEQProfile(
                id: DropletAutoEQParser.slugify(resolvedName),
                name: resolvedName,
                source: .imported,
                preampDB: Float(draftParametricPreamp),
                filters: draftParametricFilters,
                measuredBy: "Custom"
            )
            if !targetOutputUID.isEmpty {
                engine.selectAutoEQProfile(profile, forDeviceUID: targetOutputUID)
            } else {
                engine.autoEQCatalogService.saveProfile(profile)
            }
            presetName = ""
        }
    }

    private func syncTextFromParametricFilters() {
        var lines = [String(format: "Preamp: %.1f dB", draftParametricPreamp)]
        for (idx, filter) in draftParametricFilters.enumerated() {
            let code: String
            switch filter.type {
            case .peaking: code = "PK"
            case .lowShelf: code = "LSC"
            case .highShelf: code = "HSC"
            }
            lines.append(
                String(
                    format: "Filter %d: ON %@ Fc %.0f Hz Gain %.1f dB Q %.2f",
                    idx + 1,
                    code,
                    filter.frequency,
                    filter.gainDB,
                    filter.q
                )
            )
        }
        let formatted = lines.joined(separator: "\n")
        if draftParametricText != formatted {
            draftParametricText = formatted
        }
    }

    private func syncParametricFiltersFromText(_ text: String) {
        guard let parsed = DropletAutoEQParser.parse(text: text, name: "Draft", source: .imported) else {
            return
        }
        draftParametricPreamp = Double(parsed.preampDB)
        draftParametricFilters = parsed.filters
        selectedFilterIndex = min(selectedFilterIndex, max(0, parsed.filters.count - 1))
        previewParametricIfNeeded()
    }

    private func previewParametricIfNeeded() {
        guard livePreviewParametric, !targetOutputUID.isEmpty else { return }
        let profile = DropletAutoEQProfile(
            id: "__live_preview__",
            name: "Preview",
            source: .imported,
            preampDB: Float(draftParametricPreamp),
            filters: draftParametricFilters
        )
        engine.selectAutoEQProfile(profile, forDeviceUID: targetOutputUID)
    }
}

private struct TenBandSettingsEditor: View {
    @Binding var preampDB: Double
    @Binding var bandsDB: [Double]
    let onChange: () -> Void
    let onCommit: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                verticalBandSlider(label: "Preamp", value: $preampDB, accent: .orange)

                Divider()
                    .frame(height: 112)

                ForEach(0..<DropletThreeBandEQ.bandCount, id: \.self) { idx in
                    verticalBandSlider(
                        label: DropletThreeBandEQ.isoFrequencyLabels[idx],
                        value: Binding(
                            get: { bandsDB.indices.contains(idx) ? bandsDB[idx] : 0 },
                            set: { next in
                                if bandsDB.indices.contains(idx) {
                                    bandsDB[idx] = next
                                }
                            }
                        ),
                        accent: .accentColor
                    )
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.black.opacity(0.86))
            )
        }
    }

    private func verticalBandSlider(label: String, value: Binding<Double>, accent: Color) -> some View {
        VStack(spacing: 4) {
            Text(String(format: "%+.0f", value.wrappedValue))
                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.72))

            NativeLiquidGlassVerticalSlider(
                value: value.wrappedValue,
                range: DropletThreeBandEQ.minDB...DropletThreeBandEQ.maxDB,
                onDragBegan: {},
                onPreview: { next in
                    let snapped = (next * 2.0).rounded() / 2.0
                    value.wrappedValue = snapped
                    onChange()
                },
                onCommit: { final in
                    let snapped = (final * 2.0).rounded() / 2.0
                    value.wrappedValue = snapped
                    onCommit()
                }
            )
            .frame(width: 22, height: 108)

            Text(label)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct ParametricCurveSettingsEditor: View {
    let engine: DropletAudioEngine
    @Binding var filters: [DropletAutoEQFilter]
    @Binding var selectedIndex: Int
    let onChange: () -> Void

    private static let minFreq: Double = 20.0
    private static let maxFreq: Double = 20_000.0
    private static let minDB: Double = -12.0
    private static let maxDB: Double = 12.0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                let size = geo.size
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.black.opacity(0.88))

                    // Real-time 52-bar FFT spectrum behind the Level 3 parametric curve
                    DropletLiveWaveformLayerView(
                        engine: engine,
                        target: .master,
                        isPreview: false,
                        isWidgetVisible: true,
                        layoutStyle: .settingsPreview(horizontalInset: 10),
                        onWindowVisibilityChanged: { visible in
                            engine.setSettingsPreviewVisible(visible)
                        }
                    )
                    .opacity(0.45)
                    .allowsHitTesting(false)

                    Canvas { ctx, canvasSize in
                        drawGrid(in: ctx, size: canvasSize)
                        drawResponseCurve(in: ctx, size: canvasSize)
                    }

                    ForEach(Array(filters.enumerated()), id: \.offset) { idx, filter in
                        let pt = point(for: filter, in: size)
                        let isSelected = idx == selectedIndex
                        Circle()
                            .fill(isSelected ? Color.cyan : Color.orange)
                            .overlay(
                                Circle()
                                    .strokeBorder(.white, lineWidth: isSelected ? 2 : 1)
                            )
                            .frame(width: isSelected ? 14 : 10, height: isSelected ? 14 : 10)
                            .position(pt)
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { drag in
                                        selectedIndex = idx
                                        let nextFreq = freq(forX: drag.location.x, width: size.width)
                                        let nextGain = gain(forY: drag.location.y, height: size.height)
                                        filters[idx] = DropletAutoEQFilter(
                                            type: filter.type,
                                            frequency: nextFreq,
                                            gainDB: Float(nextGain),
                                            q: filter.q
                                        )
                                        onChange()
                                    }
                            )
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .frame(height: 150)

            if filters.indices.contains(selectedIndex) {
                let current = filters[selectedIndex]
                HStack(spacing: 8) {
                    Picker("Type", selection: Binding(
                        get: { current.type },
                        set: { nextType in
                            filters[selectedIndex] = DropletAutoEQFilter(
                                type: nextType,
                                frequency: current.frequency,
                                gainDB: current.gainDB,
                                q: current.q
                            )
                            onChange()
                        }
                    )) {
                        Text("PK").tag(DropletAutoEQFilter.FilterType.peaking)
                        Text("LSC").tag(DropletAutoEQFilter.FilterType.lowShelf)
                        Text("HSC").tag(DropletAutoEQFilter.FilterType.highShelf)
                    }
                    .labelsHidden()
                    .droppyNativeSegmentedPickerStyle(size: .compact)
                    .fixedSize()

                    Text(String(format: "%.0f Hz · %+.1f dB", current.frequency, current.gainDB))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)

                    Spacer(minLength: 4)

                    HStack(spacing: 4) {
                        Text("Q")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        Slider(
                            value: Binding(
                                get: { current.q },
                                set: { nextQ in
                                    filters[selectedIndex] = DropletAutoEQFilter(
                                        type: current.type,
                                        frequency: current.frequency,
                                        gainDB: current.gainDB,
                                        q: nextQ
                                    )
                                    onChange()
                                }
                            ),
                            in: 0.3...6.0,
                            step: 0.05
                        )
                        .frame(width: 90)
                        Text(String(format: "%.2f", current.q))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func x(forFreq freq: Double, width: CGFloat) -> CGFloat {
        let clamped = min(max(freq, Self.minFreq), Self.maxFreq)
        let norm = (log10(clamped) - log10(Self.minFreq)) / (log10(Self.maxFreq) - log10(Self.minFreq))
        return CGFloat(norm) * max(width, 1)
    }

    private func freq(forX x: CGFloat, width: CGFloat) -> Double {
        let norm = min(max(Double(x / max(width, 1)), 0), 1)
        let logVal = log10(Self.minFreq) + norm * (log10(Self.maxFreq) - log10(Self.minFreq))
        return (pow(10.0, logVal)).rounded()
    }

    private func y(forGain gain: Double, height: CGFloat) -> CGFloat {
        let norm = (gain - Self.minDB) / (Self.maxDB - Self.minDB)
        return CGFloat(1.0 - norm) * max(height, 1)
    }

    private func gain(forY y: CGFloat, height: CGFloat) -> Double {
        let norm = 1.0 - min(max(Double(y / max(height, 1)), 0), 1)
        let raw = Self.minDB + norm * (Self.maxDB - Self.minDB)
        return (raw * 10.0).rounded() / 10.0
    }

    private func point(for filter: DropletAutoEQFilter, in size: CGSize) -> CGPoint {
        CGPoint(
            x: x(forFreq: filter.frequency, width: size.width),
            y: y(forGain: Double(filter.gainDB), height: size.height)
        )
    }

    private func drawGrid(in ctx: GraphicsContext, size: CGSize) {
        for f in [50.0, 100.0, 200.0, 500.0, 1000.0, 2000.0, 5000.0, 10000.0] {
            let px = x(forFreq: f, width: size.width)
            var p = Path()
            p.move(to: CGPoint(x: px, y: 0))
            p.addLine(to: CGPoint(x: px, y: size.height))
            ctx.stroke(p, with: .color(.white.opacity(0.08)), lineWidth: 1)
        }
        for db in [-6.0, 0.0, 6.0] {
            let py = y(forGain: db, height: size.height)
            var p = Path()
            p.move(to: CGPoint(x: 0, y: py))
            p.addLine(to: CGPoint(x: size.width, y: py))
            ctx.stroke(p, with: .color(.white.opacity(db == 0 ? 0.22 : 0.08)), lineWidth: 1)
        }
    }

    private func drawResponseCurve(in ctx: GraphicsContext, size: CGSize) {
        let coeffs = DropletAutoEQMath.coefficientsForAutoEQFilters(filters, sampleRate: 48_000)
        guard coeffs.count >= 5 else { return }

        var path = Path()
        let steps = 120
        for step in 0...steps {
            let px = CGFloat(step) / CGFloat(steps) * size.width
            let f = freq(forX: px, width: size.width)
            let db = DropletAutoEQMath.combinedMagnitudeDB(at: f, coefficients: coeffs, sampleRate: 48_000)
            let py = y(forGain: min(max(db, Self.minDB), Self.maxDB), height: size.height)
            if step == 0 {
                path.move(to: CGPoint(x: px, y: py))
            } else {
                path.addLine(to: CGPoint(x: px, y: py))
            }
        }
        ctx.stroke(path, with: .color(.cyan), lineWidth: 2)
    }
}

// MARK: - Sub-Page 3: Equalizer & Boost

@MainActor
@ViewBuilder
private func autoEQCombineWarningRow(isCustomEQActive: Bool) -> some View {
    DropletControlRow(
        title: isCustomEQActive ? "AutoEQ + Custom EQ (Basic) active" : "AutoEQ + Default EQ active",
        infoTip: "Combining a non-flat EQ curve with AutoEQ colors the Harman target and can push peaks into the soft limiter."
    ) {
        DropletValuePill(text: "May color Harman target")
    }
}

struct CustomEQPresetsSettingsPage: View {
    @Bindable var engine: DropletAudioEngine

    private var activeOutputUID: String {
        engine.resolvedGlobalMasterUID.isEmpty
            ? (engine.outputDevices.first?.uid ?? "")
            : engine.resolvedGlobalMasterUID
    }

    var body: some View {
        DropletSettingsPage {
            DropletSettingsSection {
                settingsSectionHeader("Custom EQ")
            } content: {
                DropletSettingsCard {
                    DropletToggleRow(
                        title: "Custom EQ",
                        subtitle: "Enable custom 3-band, 10-band, and parametric EQ curves.",
                        isOn: $engine.isCustomEQEnabled
                    )

                    DropletControlRow(
                        title: "EQ tier",
                        infoTip: "Basic (3-Band) · Conductor (10-Band) · Maestro (Parametric Curve + Live FFT)."
                    ) {
                        Picker("EQ tier", selection: $engine.eqExperienceTier) {
                            ForEach(DropletAudioEngine.EQExperienceTier.allCases) { tier in
                                Text(tier.rawValue).tag(tier)
                            }
                        }
                        .labelsHidden()
                        .droppyNativeSegmentedPickerStyle(size: .header)
                        .fixedSize()
                    }

                    if engine.shouldShowAutoEQCombineWarning(for: activeOutputUID) {
                        autoEQCombineWarningRow(isCustomEQActive: engine.isCustomEQEnabled)
                    }
                }
            }

            if engine.isCustomEQEnabled {
                SavedEQPresetsSettingsSection(engine: engine)
            }
        }
        .onChange(of: engine.isCustomEQEnabled) { _, isEnabled in
            if !isEnabled, !activeOutputUID.isEmpty {
                engine.clearLivePreviewAutoEQ(forDeviceUID: activeOutputUID)
            }
        }
        .onAppear {
            engine.beginObservingSurface()
            engine.refreshAllDevices(triggerPreferredSwitch: false)
        }
        .onDisappear {
            if !activeOutputUID.isEmpty {
                engine.clearLivePreviewAutoEQ(forDeviceUID: activeOutputUID)
            }
            engine.endObservingSurface()
        }
    }
}

struct EqualizerBoostSettingsPage: View {
    @Bindable var engine: DropletAudioEngine

    private var activeOutputUID: String {
        engine.resolvedGlobalMasterUID.isEmpty
            ? (engine.outputDevices.first?.uid ?? "")
            : engine.resolvedGlobalMasterUID
    }

    var body: some View {
        DropletSettingsPage {
            DropletSettingsSection {
                settingsSectionHeader("Equalizer")
            } content: {
                DropletSettingsCard {
                    DropletToggleRow(
                        title: "Default EQ presets",
                        subtitle: "Apply Master and built-in EQ presets to audio apps.",
                        isOn: $engine.isGraphicEQEnabled
                    )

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
                    .disabled(!engine.isGraphicEQEnabled)
                    .opacity(engine.isGraphicEQEnabled ? 1 : 0.55)

                    DropletControlRow(
                        title: "Apply preset to active apps",
                        infoTip: "Immediately updates equalizer bands for all running audio apps."
                    ) {
                        Button("Apply \(engine.defaultEQPreset.rawValue)") {
                            engine.applyDefaultPresetToAllApps(engine.defaultEQPreset)
                        }
                        .controlSize(.small)
                        .disabled(!engine.isGraphicEQEnabled)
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

                    if engine.shouldShowAutoEQCombineWarning(for: activeOutputUID) {
                        autoEQCombineWarningRow(isCustomEQActive: engine.isCustomEQEnabled)
                    }
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("AutoEQ & Custom EQ")
            } content: {
                DropletSettingsCard {
                    DropletSettingsPageLink(
                        "AutoEQ Headphone Correction",
                        subtitle: "Per-device headphone profiles & catalog search",
                        page: AudioControlSettingsPageID.autoEQ,
                        icon: DropletSettingsIconLoader.image(named: "EqualizerBoost")
                    )

                    DropletSettingsPageLink(
                        "Custom EQ presets",
                        subtitle: "Create, edit, and manage custom EQ curves",
                        page: AudioControlSettingsPageID.customEQPresets,
                        icon: DropletSettingsIconLoader.image(named: "EqualizerBoost")
                    )
                }
            }
        }
        .onAppear {
            engine.beginObservingSurface()
        }
        .onDisappear {
            engine.endObservingSurface()
        }
    }
}

// MARK: - Sub-Page: Live Waveform (Cosmetic Visualizer)

struct LiveWaveformSettingsPage: View {
    @Bindable var engine: DropletAudioEngine
    @State private var didCopyWaveformSettings = false
    @State private var pasteFeedback: WaveformPasteFeedback? = nil

    private enum WaveformPasteFeedback: Equatable {
        case pasted
        case unrecognised
    }

    var body: some View {
        DropletSettingsPage {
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

    @Environment(\.dropletWidgetIsVisible) private var isVisible

    private static let cardCharcoal = Color(red: 17.0 / 255.0, green: 17.0 / 255.0, blue: 17.0 / 255.0)
    private static let eqMint    = Color(red:  39.0 / 255.0, green: 249.0 / 255.0, blue: 153.0 / 255.0)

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

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                if let app = selectedApp {
                    ZStack {
                        Canvas { ctx, size in
                            drawBackdrop(in: &ctx, size: size)
                        }
                        .allowsHitTesting(false)

                        DropletLiveWaveformLayerView(
                            engine: engine,
                            target: .app(app.id),
                            isPreview: false,
                            isWidgetVisible: isVisible,
                            layoutStyle: .settingsPreview(horizontalInset: 14),
                            onWindowVisibilityChanged: { visible in
                                engine.setSettingsPreviewVisible(visible)
                            }
                        )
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
}

// MARK: - Sub-Page 4: Live Activity (Custom Dual-Style Setting)

struct LiveActivitySettingsPage: View {
    @Bindable var engine: DropletAudioEngine

    var body: some View {
        DropletSettingsPage {
            DropletSettingsSection {
                settingsSectionHeader("Live Activity")
            } content: {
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
