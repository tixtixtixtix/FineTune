// FineTune/Views/Settings/Panes/GeneralSettingsPane.swift
import SwiftUI

@MainActor
struct GeneralSettingsPane: View {
    @Bindable var settings: SettingsManager
    let onResetAll: () -> Void

    @State private var showResetConfirmation = false

    var body: some View {
        SettingsPageHeader(pane: .general)

        Section("Application") {
            Toggle(isOn: $settings.appSettings.launchAtLogin) {
                SettingsRowLabel("Launch at login", systemImage: "power")
            }
            .help("Automatically start Audio Control when you sign in to macOS.")

            LabeledContent {
                Picker("Appearance", selection: $settings.appSettings.appearance) {
                    ForEach(AppearancePreference.allCases) { option in
                        Text(option.description).tag(option)
                    }
                }
                .nativeLiquidGlassTabs()
                .labelsHidden()
                .fixedSize()
            } label: {
                SettingsRowLabel("Appearance", systemImage: "circle.lefthalf.filled")
            }
            .help("Match your macOS appearance or lock the interface to Light or Dark.")

            Toggle(isOn: $settings.appSettings.showDeviceDisconnectAlerts) {
                SettingsRowLabel("Device disconnect alerts", systemImage: "bell.badge")
            }
            .help("Show a notification when a routed output device disconnects or reconnects.")
        }

        Section("Menu Bar") {
            LabeledContent {
                Picker("Icon style", selection: $settings.appSettings.menuBarIconStyle) {
                    ForEach(MenuBarIconStyle.allCases) { style in
                        Text(style.rawValue).tag(style)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            } label: {
                SettingsRowLabel("Menu bar icon", systemImage: "menubar.rectangle")
            }
            .help("Choose the glyph shown in the macOS menu bar.")

            LabeledContent {
                Picker("Popup size", selection: $settings.appSettings.popupSize) {
                    ForEach(MenuBarPopupSize.allCases) { size in
                        Text(size.description).tag(size)
                    }
                }
                .nativeLiquidGlassTabs()
                .labelsHidden()
                .fixedSize()
            } label: {
                SettingsRowLabel("Popup density", systemImage: "macwindow")
            }
            .help("Adjust spacing and maximum height of the quick audio control popup.")
        }

        Section("Data") {
            LabeledContent {
                Button("Reset Settings…", role: .destructive) {
                    showResetConfirmation = true
                }
                .buttonStyle(.bordered)
                .pillButton()
                .controlSize(.small)
                .tint(.red)
            } label: {
                SettingsRowLabel("Reset all settings", systemImage: "arrow.counterclockwise")
            }
            .help("Clear all per-app volumes, boost levels, EQ curves, and device routing preferences.")
        }
        .confirmationDialog(
            "Reset all settings?",
            isPresented: $showResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reset", role: .destructive) { onResetAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All per-app volumes, device priorities, and EQ curves will return to defaults.")
        }
    }
}
