// FineTune/Views/Settings/Panes/PreferredDevicesSettingsPane.swift
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct PreferredDevicesSettingsPane: View {
    @Bindable var settings: SettingsManager
    @Bindable var audioEngine: AudioEngine

    @State private var draggedOutputUID: String?
    @State private var draggedInputUID: String?

    private var autoSwitchEnabled: Bool {
        settings.appSettings.autoSwitchPreferredDevices
    }

    private var outputEntries: [PreferredDeviceEntry] {
        audioEngine.preferredOutputEntries
    }

    private var inputEntries: [PreferredDeviceEntry] {
        audioEngine.preferredInputEntries
    }

    private var availableOutputDevicesToAdd: [AudioDevice] {
        let existing = Set(settings.devicePriorityOrder)
        return audioEngine.outputDevices.filter { !existing.contains($0.uid) }
    }

    private var availableInputDevicesToAdd: [AudioDevice] {
        let existing = Set(settings.inputDevicePriorityOrder)
        return audioEngine.inputDevices.filter { !existing.contains($0.uid) }
    }

    var body: some View {
        SettingsPageHeader(pane: .preferredDevices, dimmed: !autoSwitchEnabled)

        Section {
            Toggle(isOn: $settings.appSettings.autoSwitchPreferredDevices) {
                HStack(spacing: 6) {
                    SettingsRowLabel(
                        "Switch to preferred device automatically",
                        systemImage: "arrow.triangle.swap"
                    )
                    SettingsInfoBadge(
                        tooltip: "Automatically switches your active output and input to the highest-priority connected device whenever audio hardware connects or disconnects."
                    )
                }
            }
            .help("Automatically switch to the highest-priority connected output and input device.")

            if autoSwitchEnabled {
                Toggle(isOn: $settings.appSettings.lockInputDevice) {
                    SettingsRowLabel("Prevent macOS input hijacking", systemImage: "lock.fill")
                }
                .padding(.leading, 18)
                .transition(.opacity.combined(with: .move(edge: .top)))
                .help("Keep Bluetooth headphones from stealing microphone input unless they outrank your preferred microphone.")
            }
        }
        .animation(.easeInOut(duration: 0.18), value: autoSwitchEnabled)
        .onChange(of: settings.appSettings.autoSwitchPreferredDevices) { _, enabled in
            if enabled {
                audioEngine.applyPreferredOutputPriorityNow()
                audioEngine.applyPreferredInputPriorityNow()
            }
        }

        // MARK: - Output order

        Section {
            if outputEntries.isEmpty {
                LabeledContent {
                    Text("No devices prioritized")
                        .foregroundStyle(.secondary)
                } label: {
                    SettingsRowLabel("Output devices", systemImage: "hifispeaker.2")
                }
            } else {
                ForEach(Array(outputEntries.enumerated()), id: \.element.uid) { index, entry in
                    preferredDeviceRow(
                        entry: entry,
                        index: index,
                        total: outputEntries.count,
                        onMoveUp: {
                            settings.moveOutputDeviceUp(uid: entry.uid)
                            audioEngine.applyPreferredOutputPriorityNow()
                        },
                        onMoveDown: {
                            settings.moveOutputDeviceDown(uid: entry.uid)
                            audioEngine.applyPreferredOutputPriorityNow()
                        },
                        onRemove: {
                            settings.removeOutputDeviceFromPriority(uid: entry.uid)
                            audioEngine.applyPreferredOutputPriorityNow()
                        }
                    )
                    .onDrag {
                        draggedOutputUID = entry.uid
                        return NSItemProvider(object: entry.uid as NSString)
                    }
                    .onDrop(
                        of: [UTType.plainText],
                        delegate: PriorityReorderDropDelegate(
                            targetUID: entry.uid,
                            draggedUID: $draggedOutputUID,
                            currentOrder: { settings.devicePriorityOrder },
                            applyOrder: { newOrder in
                                settings.setDevicePriorityOrder(newOrder)
                                audioEngine.applyPreferredOutputPriorityNow()
                            }
                        )
                    )
                }
            }
        } header: {
            Text("Output order")
        } footer: {
            HStack {
                Spacer()
                addDeviceMenu(
                    devices: availableOutputDevicesToAdd,
                    onAdd: { device in
                        settings.addOutputDeviceToPriority(uid: device.uid, name: device.name)
                        audioEngine.applyPreferredOutputPriorityNow()
                    }
                )
            }
            .padding(.top, 4)
        }
        .disabled(!autoSwitchEnabled)

        // MARK: - Input order

        Section {
            if inputEntries.isEmpty {
                LabeledContent {
                    Text("No devices prioritized")
                        .foregroundStyle(.secondary)
                } label: {
                    SettingsRowLabel("Input devices", systemImage: "mic.fill")
                }
            } else {
                ForEach(Array(inputEntries.enumerated()), id: \.element.uid) { index, entry in
                    preferredDeviceRow(
                        entry: entry,
                        index: index,
                        total: inputEntries.count,
                        onMoveUp: {
                            settings.moveInputDeviceUp(uid: entry.uid)
                            audioEngine.applyPreferredInputPriorityNow()
                        },
                        onMoveDown: {
                            settings.moveInputDeviceDown(uid: entry.uid)
                            audioEngine.applyPreferredInputPriorityNow()
                        },
                        onRemove: {
                            settings.removeInputDeviceFromPriority(uid: entry.uid)
                            audioEngine.applyPreferredInputPriorityNow()
                        }
                    )
                    .onDrag {
                        draggedInputUID = entry.uid
                        return NSItemProvider(object: entry.uid as NSString)
                    }
                    .onDrop(
                        of: [UTType.plainText],
                        delegate: PriorityReorderDropDelegate(
                            targetUID: entry.uid,
                            draggedUID: $draggedInputUID,
                            currentOrder: { settings.inputDevicePriorityOrder },
                            applyOrder: { newOrder in
                                settings.setInputDevicePriorityOrder(newOrder)
                                audioEngine.applyPreferredInputPriorityNow()
                            }
                        )
                    )
                }
            }
        } header: {
            Text("Input order")
        } footer: {
            HStack {
                Spacer()
                addDeviceMenu(
                    devices: availableInputDevicesToAdd,
                    onAdd: { device in
                        settings.addInputDeviceToPriority(uid: device.uid, name: device.name)
                        audioEngine.applyPreferredInputPriorityNow()
                    }
                )
            }
            .padding(.top, 4)
        }
        .disabled(!autoSwitchEnabled)
    }

    // MARK: - Row & Add Menu Primitives

    private func preferredDeviceRow(
        entry: PreferredDeviceEntry,
        index: Int,
        total: Int,
        onMoveUp: @escaping () -> Void,
        onMoveDown: @escaping () -> Void,
        onRemove: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Text(entry.name)
                .foregroundStyle(entry.isConnected ? .primary : .secondary)
                .lineLimit(1)

            Spacer(minLength: 8)

            if !entry.isConnected {
                Text("Not connected")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Menu {
                Button("Move Up", systemImage: "arrow.up", action: onMoveUp)
                    .disabled(index == 0)
                Button("Move Down", systemImage: "arrow.down", action: onMoveDown)
                    .disabled(index >= total - 1)
                Divider()
                Button("Remove", systemImage: "trash", role: .destructive, action: onRemove)
            } label: {
                Image(systemName: "ellipsis.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Reorder or remove \(entry.name)")
            .accessibilityLabel("Actions for \(entry.name)")
        }
        .contentShape(Rectangle())
        .help("Drag to reorder priority. Higher entries take precedence when connected.")
    }

    private func addDeviceMenu(
        devices: [AudioDevice],
        onAdd: @escaping (AudioDevice) -> Void
    ) -> some View {
        Menu {
            if devices.isEmpty {
                Text("All connected devices are already listed")
            } else {
                ForEach(devices) { device in
                    Button(device.name) {
                        onAdd(device)
                    }
                }
            }
        } label: {
            Text("Add device")
        }
        .menuStyle(.borderedButton)
        .pillButton()
        .controlSize(.small)
        .fixedSize()
        .disabled(devices.isEmpty)
        .help("Add a connected audio device to this priority list.")
    }
}

private struct PriorityReorderDropDelegate: DropDelegate {
    let targetUID: String
    @Binding var draggedUID: String?
    let currentOrder: () -> [String]
    let applyOrder: ([String]) -> Void

    func dropEntered(info: DropInfo) {
        guard let draggedUID, draggedUID != targetUID else { return }
        var order = currentOrder()
        guard let from = order.firstIndex(of: draggedUID),
              let to = order.firstIndex(of: targetUID) else {
            return
        }
        withAnimation(.easeInOut(duration: 0.16)) {
            order.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
            applyOrder(order)
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedUID = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}
