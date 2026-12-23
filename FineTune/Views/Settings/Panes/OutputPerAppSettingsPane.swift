// FineTune/Views/Settings/Panes/OutputPerAppSettingsPane.swift
import AudioToolbox
import SwiftUI

@MainActor
struct OutputPerAppSettingsPane: View {
    @Bindable var settings: SettingsManager
    @Bindable var audioEngine: AudioEngine
    var deviceVolumeMonitor: DeviceVolumeMonitor?

    private var globalMasterSelection: Binding<String> {
        Binding(
            get: {
                settings.globalMasterDeviceUID
                    ?? deviceVolumeMonitor?.defaultDeviceUID
                    ?? audioEngine.deviceVolumeMonitor.defaultDeviceUID
                    ?? audioEngine.outputDevices.first?.uid
                    ?? ""
            },
            set: { newUID in
                if let device = audioEngine.outputDevices.first(where: { $0.uid == newUID }) {
                    audioEngine.setGlobalMasterDevice(device.id)
                }
            }
        )
    }

    private var systemSoundsSelection: Binding<String> {
        Binding(
            get: {
                guard let deviceVolumeMonitor else { return "__global__" }
                if deviceVolumeMonitor.isSystemFollowingDefault {
                    return "__global__"
                }
                return deviceVolumeMonitor.systemDeviceUID ?? "__global__"
            },
            set: { newValue in
                guard let deviceVolumeMonitor else { return }
                if newValue == "__global__" {
                    deviceVolumeMonitor.setSystemFollowDefault()
                } else if let device = audioEngine.outputDevices.first(where: { $0.uid == newValue }) {
                    deviceVolumeMonitor.setSystemDeviceExplicit(device.id)
                }
            }
        )
    }

    var body: some View {
        SettingsPageHeader(pane: .outputPerApp)

        Section("Global Master") {
            LabeledContent {
                Picker("Global Master", selection: globalMasterSelection) {
                    ForEach(audioEngine.prioritySortedOutputDevices) { device in
                        Text(device.name).tag(device.uid)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(maxWidth: 210)
                .disabled(audioEngine.outputDevices.isEmpty)
            } label: {
                SettingsRowLabel("Global volume device", systemImage: "globe")
            }
            .help("Default audio destination for apps set to follow Global Master settings.")

            LabeledContent {
                HStack(spacing: 8) {
                    Slider(
                        value: Binding(
                            get: { Double(settings.appSettings.defaultNewAppVolume) },
                            set: { settings.appSettings.defaultNewAppVolume = Float($0) }
                        ),
                        in: 0.1...1.0
                    )
                    .frame(maxWidth: 180)
                    SettingsValueText("\(Int((settings.appSettings.defaultNewAppVolume * 100).rounded()))%")
                }
            } label: {
                SettingsRowLabel("Default new app volume", systemImage: "speaker.wave.2")
            }
            .help("Starting volume level assigned when a new audio application launches.")

            LabeledContent {
                Picker("System sounds", selection: systemSoundsSelection) {
                    Text("Follow Global Master").tag("__global__")
                    Divider()
                    ForEach(audioEngine.prioritySortedOutputDevices) { device in
                        Text(device.name).tag(device.uid)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(maxWidth: 210)
            } label: {
                SettingsRowLabel("System alerts output", systemImage: "speaker.wave.2.fill")
            }
            .help("Choose where macOS alerts and sound effects play.")
        }

        Section("Application Routing") {
            let activeApps = audioEngine.apps
            if activeApps.isEmpty {
                LabeledContent {
                    Text("None active")
                        .foregroundStyle(.secondary)
                } label: {
                    SettingsRowLabel("Active audio apps", systemImage: "app.badge")
                }
                .help("Apps currently producing audio appear here for per-app speaker or headphone routing.")
            } else {
                ForEach(activeApps) { app in
                    appRoutingRow(for: app)
                }
            }
        }

        let ignoredApps = settings.getIgnoredAppInfo()
        if !ignoredApps.isEmpty {
            Section("Hidden Applications") {
                ForEach(ignoredApps, id: \.persistenceIdentifier) { info in
                    LabeledContent {
                        Button("Restore") {
                            audioEngine.unignoreApp(info.persistenceIdentifier)
                        }
                        .buttonStyle(.bordered)
                        .pillButton()
                        .controlSize(.small)
                    } label: {
                        SettingsRowLabel(info.displayName, systemImage: "eye.slash")
                    }
                    .help("Restore this application to per-app audio control.")
                }
            }
        }
    }

    private func appRoutingRow(for app: AudioApp) -> some View {
        let isFollowing = audioEngine.isFollowingDefault(for: app)
        let currentUID = audioEngine.getDeviceUID(for: app)
        let destinationIcon = destinationSymbol(isFollowingGlobal: isFollowing, deviceUID: currentUID)
        let gainPercent = BoostModeScaler.percentageString(forGain: Double(audioEngine.continuousGain(for: app)))

        let routeBinding = Binding<String>(
            get: {
                if audioEngine.isFollowingDefault(for: app) {
                    return "__global__"
                }
                return audioEngine.getDeviceUID(for: app) ?? "__global__"
            },
            set: { selection in
                if selection == "__global__" {
                    audioEngine.setDevice(for: app, deviceUID: nil)
                } else {
                    audioEngine.setDevice(for: app, deviceUID: selection)
                }
            }
        )

        return LabeledContent {
            HStack(spacing: 10) {
                Image(systemName: destinationIcon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                    .accessibilityHidden(true)

                Picker("Output for \(app.name)", selection: routeBinding) {
                    Text("Global Master").tag("__global__")
                    Divider()
                    ForEach(audioEngine.prioritySortedOutputDevices) { device in
                        Text(device.name).tag(device.uid)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(maxWidth: 185)

                SettingsValueText(gainPercent, width: 44)
            }
        } label: {
            HStack(spacing: 10) {
                Image(nsImage: app.icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 20, height: 20)
                Text(app.name)
                    .lineLimit(1)
            }
        }
        .help("Route \(app.name) to Global Master or a specific speaker or headphone output.")
    }

    private func destinationSymbol(isFollowingGlobal: Bool, deviceUID: String?) -> String {
        if isFollowingGlobal {
            return "globe"
        }
        guard let uid = deviceUID,
              let device = audioEngine.outputDevices.first(where: { $0.uid == uid }) else {
            return "headphones"
        }
        if device.id.readTransportType() == .builtIn && !device.id.builtInHasHeadphonesActive() {
            return "laptopcomputer"
        }
        return "headphones"
    }
}
