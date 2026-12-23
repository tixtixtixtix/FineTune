// FineTune/Views/Settings/Panes/AboutSettingsPane.swift
import AppKit
import SwiftUI

@MainActor
struct AboutSettingsPane: View {
    var updateManager: UpdateManager?
    let onRefreshAudioEngine: () -> Void

    private var versionShort: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    private var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    var body: some View {
        SettingsPageHeader(pane: .about)

        Section {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage ?? NSImage())
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 36, height: 36)
                    .shadow(color: .black.opacity(0.24), radius: 4, y: 1.5)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Advanced Audio Control")
                        .font(.headline)
                    Text("DroppyKit Droplet · Fork of FineTune")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text("Version \(versionShort) (\(buildNumber))")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .padding(.vertical, 2)
        }

        if let updateManager {
            AboutUpdatesSection(updateManager: updateManager)
        }

        Section("Attributions & Links") {
            LabeledContent {
                Button("Open GitHub") {
                    if let url = URL(string: "https://github.com/ronitsingh10/FineTune") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.bordered)
                .pillButton()
                .controlSize(.small)
            } label: {
                SettingsRowLabel("Built on FineTune (Ronit Singh)", systemImage: "star.fill")
            }
            .help("Per-app CoreAudio process tap, routing, boost, and biquad EQ engine forked from FineTune.")

            LabeledContent {
                Button("View License") {
                    NSWorkspace.shared.open(DesignTokens.Links.license)
                }
                .buttonStyle(.bordered)
                .pillButton()
                .controlSize(.small)
            } label: {
                SettingsRowLabel("License (GPL-3.0)", systemImage: "doc.text")
            }
            .help("View the upstream FineTune open-source license.")

            LabeledContent {
                Button("Support FineTune") {
                    NSWorkspace.shared.open(DesignTokens.Links.support)
                }
                .buttonStyle(.bordered)
                .pillButton()
                .controlSize(.small)
            } label: {
                SettingsRowLabel("Sponsor upstream project", systemImage: "heart.fill")
            }
            .help("Support the original FineTune project.")
        }

        Section("Diagnostics") {
            LabeledContent {
                Button("Refresh Devices") {
                    onRefreshAudioEngine()
                }
                .buttonStyle(.bordered)
                .pillButton()
                .controlSize(.small)
            } label: {
                SettingsRowLabel("Audio device registry", systemImage: "stethoscope")
            }
            .help("Re-evaluate preferred output/input priorities and synchronize active taps.")

            LabeledContent {
                Button("Quit Audio Control", role: .destructive) {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.bordered)
                .pillButton()
                .controlSize(.small)
                .tint(.red)
            } label: {
                SettingsRowLabel("Quit application", systemImage: "power.circle")
            }
            .help("Exit Advanced Audio Control.")
        }
    }
}

@MainActor
private struct AboutUpdatesSection: View {
    @ObservedObject var updateManager: UpdateManager

    var body: some View {
        Section("Updates") {
            Toggle(
                isOn: Binding(
                    get: { updateManager.automaticallyChecksForUpdates },
                    set: { updateManager.automaticallyChecksForUpdates = $0 }
                )
            ) {
                SettingsRowLabel("Check for updates automatically", systemImage: "arrow.triangle.2.circlepath")
            }
            .help("Periodically check for new Audio Control releases.")

            LabeledContent {
                Button("Check Now") {
                    updateManager.checkForUpdates()
                }
                .buttonStyle(.bordered)
                .pillButton()
                .controlSize(.small)
                .disabled(!updateManager.canCheckForUpdates)
            } label: {
                SettingsRowLabel("Software updates", systemImage: "arrow.triangle.2.circlepath")
            }
            .help("Check immediately for an available update.")
        }
    }
}
