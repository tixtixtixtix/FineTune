// FineTune/Views/Settings/Panes/ShortcutsSettingsPane.swift
import KeyboardShortcuts
import SwiftUI

@MainActor
struct ShortcutsSettingsPane: View {
    @Bindable var settings: SettingsManager
    var accessibility: AccessibilityPermissionService?
    var mediaKeyStatus: MediaKeyStatus?
    var mediaKeyMonitor: MediaKeyMonitor?
    var shortcutsRegistry: ShortcutsRegistry?

    var body: some View {
        SettingsPageHeader(pane: .shortcuts)

        Section("Volume Steps") {
            LabeledContent {
                Picker("Volume step", selection: $settings.appSettings.volumeHotkeyStep) {
                    ForEach(VolumeHotkeyStep.allCases) { step in
                        Text(step.description).tag(step)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            } label: {
                SettingsRowLabel("Step size", systemImage: "plusminus")
            }
            .help("Volume increment applied by media keys, global hotkeys, and keyboard navigation.")
        }

        Section("Media Keys") {
            Toggle(isOn: $settings.appSettings.mediaKeyControlEnabled) {
                SettingsRowLabel("Intercept volume keys", systemImage: "keyboard")
            }
            .help("Use F10, F11, and F12 (or hardware volume keys) to control the active audio output.")

            if let accessibility, !accessibility.isTrustedCached {
                LabeledContent {
                    Button("Grant Access") {
                        accessibility.openSystemSettings()
                    }
                    .buttonStyle(.bordered)
                    .pillButton()
                    .controlSize(.small)
                } label: {
                    SettingsRowLabel(
                        "Accessibility permission required",
                        systemImage: "hand.raised.fill",
                        tint: .orange
                    )
                }
                .padding(.leading, 18)
                .transition(.opacity.combined(with: .move(edge: .top)))
                .help("Grant Accessibility permission in System Settings to intercept hardware volume keys.")
            }

            if let mediaKeyStatus, mediaKeyStatus.isOffline {
                LabeledContent {
                    Button("Reconnect") {
                        mediaKeyMonitor?.reconcile()
                    }
                    .buttonStyle(.bordered)
                    .pillButton()
                    .controlSize(.small)
                } label: {
                    SettingsRowLabel(
                        "Media key listener offline",
                        systemImage: "exclamationmark.triangle.fill",
                        tint: .red
                    )
                }
                .padding(.leading, 18)
                .transition(.opacity.combined(with: .move(edge: .top)))
                .help("Reconnect the hardware media key event tap.")
            }

            if settings.appSettings.mediaKeyControlEnabled && (accessibility?.isTrustedCached ?? true) {
                LabeledContent {
                    Picker("HUD style", selection: $settings.appSettings.hudStyle) {
                        Text("Tahoe").tag(HUDStyle.tahoe)
                        Text("Classic").tag(HUDStyle.classic)
                    }
                    .nativeLiquidGlassTabs()
                    .labelsHidden()
                    .fixedSize()
                } label: {
                    SettingsRowLabel("On-screen HUD", systemImage: "rectangle.topthird.inset.filled")
                }
                .padding(.leading, 18)
                .transition(.opacity.combined(with: .move(edge: .top)))
                .help("Choose the visual style of the volume indicator HUD.")
            }
        }
        .animation(.easeInOut(duration: 0.18), value: settings.appSettings.mediaKeyControlEnabled)
        .onChange(of: settings.appSettings.mediaKeyControlEnabled) { _, _ in
            mediaKeyMonitor?.reconcile()
        }

        if let shortcutsRegistry {
            Section("Global Hotkeys") {
                ForEach(ShortcutAction.allCases, id: \.self) { action in
                    LabeledContent {
                        KeyboardShortcuts.Recorder(
                            for: shortcutsRegistry.name(for: action),
                            onChange: shortcutsRegistry.recordCallback(for: action)
                        )
                    } label: {
                        SettingsRowLabel(action.displayName, systemImage: "command")
                    }
                    .help(helpText(for: action))
                }
            }
        }
    }

    private func helpText(for action: ShortcutAction) -> String {
        switch action {
        case .togglePopup: return "Show or hide the Audio Control popup."
        case .targetAppVolumeUp: return "Increase volume for the currently active audio app."
        case .targetAppVolumeDown: return "Decrease volume for the currently active audio app."
        case .targetAppMuteToggle: return "Mute or unmute the currently active audio app."
        }
    }
}
