// FineTune/Views/Settings/SettingsRootView.swift
import SwiftUI

/// First-party macOS System Settings / macOS Tahoe Liquid Glass Settings shell for Advanced Audio Control.
@MainActor
struct SettingsRootView: View {
    @Bindable var settings: SettingsManager
    @Bindable var audioEngine: AudioEngine
    var deviceVolumeMonitor: DeviceVolumeMonitor?
    var accessibility: AccessibilityPermissionService?
    var mediaKeyStatus: MediaKeyStatus?
    var mediaKeyMonitor: MediaKeyMonitor?
    var shortcutsRegistry: ShortcutsRegistry?
    var updateManager: UpdateManager?
    var coordinator: SettingsWindowCoordinator = .shared
    var suppressUnsolicitedLaunch: Bool = true

    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var history = SettingsNavigationHistory(initial: .general)
    @FocusState private var isSidebarFocused: Bool

    private var sidebarSelection: Binding<SettingsPane?> {
        Binding(
            get: { history.current },
            set: { newPane in
                guard let newPane else { return }
                history.navigate(to: newPane)
            }
        )
    }

    private var userPresets: [UserEQPreset] {
        settings.getUserPresets()
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 200, ideal: 215, max: 245)
        } detail: {
            detailContent
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        ControlGroup {
                            Button {
                                history.goBack()
                            } label: {
                                Image(systemName: "chevron.backward")
                            }
                            .keyboardShortcut("[", modifiers: .command)
                            .disabled(!history.canGoBack)
                            .help("Back")

                            Button {
                                history.goForward()
                            } label: {
                                Image(systemName: "chevron.forward")
                            }
                            .keyboardShortcut("]", modifiers: .command)
                            .disabled(!history.canGoForward)
                            .help("Forward")
                        }
                        .controlGroupStyle(.navigation)
                    }
                }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 660, idealWidth: 720, minHeight: 480, idealHeight: 580)
        .preferredColorScheme(settings.appSettings.appearance.swiftUIColorScheme)
        .background(
            SettingsWindowBridge(
                coordinator: coordinator,
                suppressUnsolicitedLaunch: suppressUnsolicitedLaunch
            )
            .frame(width: 0, height: 0)
        )
        .background(
            WindowAppearanceBridge(appearance: settings.appSettings.appearance.nsAppearance)
                .frame(width: 0, height: 0)
        )
        .onAppear {
            if let requested = coordinator.consumeRequestedPane() {
                history.navigate(to: requested)
            }
            isSidebarFocused = true
            DispatchQueue.main.async {
                isSidebarFocused = true
            }
        }
        .onChange(of: coordinator.requestedPane) { _, _ in
            if let requested = coordinator.consumeRequestedPane() {
                history.navigate(to: requested)
            }
        }
        .onChange(of: userPresets.map(\.id)) { _, validIDs in
            history.reconcile(validDynamicIDs: Set(validIDs), fallback: .equalizerBoost)
        }
    }

    // MARK: - Sidebar

    private var sidebarContent: some View {
        List(selection: sidebarSelection) {
            Section {
                ForEach(SettingsPane.primaryPanes) { pane in
                    SettingsSidebarRow(
                        pane: pane,
                        dimmed: isDimmed(pane)
                    )
                    .tag(pane)
                }
            }

            if !userPresets.isEmpty {
                Section("EQ Presets") {
                    ForEach(userPresets) { preset in
                        let pane = SettingsPane.eqPreset(preset.id)
                        SettingsSidebarRow(
                            pane: pane,
                            titleOverride: preset.name
                        )
                        .tag(pane)
                        .contextMenu {
                            Button("Duplicate") {
                                let copy = settings.createUserPreset(
                                    name: preset.name,
                                    settings: preset.settings
                                )
                                history.navigate(to: .eqPreset(copy.id))
                            }
                            Divider()
                            Button("Remove", role: .destructive) {
                                settings.deleteUserPreset(id: preset.id)
                                let valid = Set(settings.getUserPresets().map(\.id))
                                history.reconcile(validDynamicIDs: valid, fallback: .equalizerBoost)
                            }
                        }
                    }
                }
            }

            Section {
                SettingsSidebarRow(pane: .about)
                    .tag(SettingsPane.about)
            }
        }
        .listStyle(.sidebar)
        .contentMargins(.top, 6, for: .scrollContent)
        .focused($isSidebarFocused)
    }

    // MARK: - Detail Container

    private var detailContent: some View {
        Form {
            switch history.current {
            case .general:
                GeneralSettingsPane(
                    settings: settings,
                    onResetAll: {
                        audioEngine.handleSettingsReset()
                        deviceVolumeMonitor?.setSystemFollowDefault()
                    }
                )

            case .outputPerApp:
                OutputPerAppSettingsPane(
                    settings: settings,
                    audioEngine: audioEngine,
                    deviceVolumeMonitor: deviceVolumeMonitor
                )

            case .preferredDevices:
                PreferredDevicesSettingsPane(
                    settings: settings,
                    audioEngine: audioEngine
                )

            case .equalizerBoost:
                EqualizerBoostSettingsPane(
                    settings: settings,
                    audioEngine: audioEngine,
                    onSelectPreset: { presetID in
                        history.navigate(to: .eqPreset(presetID))
                    }
                )

            case .shortcuts:
                ShortcutsSettingsPane(
                    settings: settings,
                    accessibility: accessibility,
                    mediaKeyStatus: mediaKeyStatus,
                    mediaKeyMonitor: mediaKeyMonitor,
                    shortcutsRegistry: shortcutsRegistry
                )

            case .eqPreset(let presetID):
                if let preset = userPresets.first(where: { $0.id == presetID }) {
                    EQPresetDetailPane(
                        settings: settings,
                        preset: preset,
                        onDuplicate: {
                            let copy = settings.createUserPreset(
                                name: preset.name,
                                settings: preset.settings
                            )
                            history.navigate(to: .eqPreset(copy.id))
                        },
                        onDelete: {
                            settings.deleteUserPreset(id: preset.id)
                            let valid = Set(settings.getUserPresets().map(\.id))
                            history.reconcile(validDynamicIDs: valid, fallback: .equalizerBoost)
                        }
                    )
                } else {
                    EqualizerBoostSettingsPane(
                        settings: settings,
                        audioEngine: audioEngine,
                        onSelectPreset: { newID in
                            history.navigate(to: .eqPreset(newID))
                        }
                    )
                }

            case .about:
                AboutSettingsPane(
                    updateManager: updateManager,
                    onRefreshAudioEngine: {
                        audioEngine.registerNewDevicesInPriority()
                        audioEngine.applyPreferredOutputPriorityNow()
                        audioEngine.applyPreferredInputPriorityNow()
                    }
                )
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .buttonBorderShape(.capsule)
        .contentMargins(.top, 8, for: .scrollContent)
        .id(history.current)
    }

    private func isDimmed(_ pane: SettingsPane) -> Bool {
        switch pane {
        case .preferredDevices:
            return !settings.appSettings.autoSwitchPreferredDevices
        default:
            return false
        }
    }
}
