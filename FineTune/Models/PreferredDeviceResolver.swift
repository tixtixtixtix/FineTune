// FineTune/Models/PreferredDeviceResolver.swift
import Foundation

/// Represents an entry in the Settings "Preferred devices" priority list,
/// supporting both currently connected devices and remembered offline ("Not connected") devices.
nonisolated struct PreferredDeviceEntry: Identifiable, Hashable, Codable, Sendable {
    var id: String { uid }
    let uid: String
    let name: String
    let isConnected: Bool
    let isCurrentDefault: Bool
}

/// Pure, deterministic priority resolution and list-manipulation logic for
/// "Preferred devices" automatic input/output switching.
nonisolated enum PreferredDeviceResolver: Sendable {
    /// Selects the highest-priority connected and alive device when automatic switching is enabled.
    ///
    /// - Parameters:
    ///   - autoSwitchEnabled: Master toggle (`"Switch to preferred device automatically"`).
    ///     Returns `nil` when `false` so manual selection is respected.
    ///   - priorityOrder: Ordered device UIDs, highest priority first.
    ///   - connectedDevices: Currently connected CoreAudio devices.
    ///   - uid: Extracts the stable CoreAudio UID from a device value.
    ///   - isAlive: Checks whether the device is currently alive/ready.
    ///   - excluding: Optional UID being disconnected right now.
    /// - Returns: Highest-priority connected alive device, or `nil` when disabled or none available.
    static func resolveHighestPriorityConnected<Device>(
        autoSwitchEnabled: Bool,
        priorityOrder: [String],
        connectedDevices: [Device],
        uid: (Device) -> String,
        isAlive: (Device) -> Bool = { _ in true },
        excluding excludedUID: String? = nil
    ) -> Device? {
        guard autoSwitchEnabled else { return nil }

        var byUID: [String: Device] = [:]
        for device in connectedDevices {
            byUID[uid(device)] = device
        }

        // First walk explicit user priority list, skipping disconnected or dead entries.
        for candidateUID in priorityOrder {
            guard candidateUID != excludedUID,
                  let device = byUID[candidateUID],
                  isAlive(device) else {
                continue
            }
            return device
        }

        // Fallback: first alive connected device not excluded.
        return connectedDevices.first { device in
            uid(device) != excludedUID && isAlive(device)
        }
    }

    /// Builds UI rows for a priority list, preserving offline remembered devices as `"Not connected"`.
    static func buildEntries<Device>(
        priorityOrder: [String],
        connectedDevices: [Device],
        rememberedNames: [String: String],
        defaultDeviceUID: String?,
        uid: (Device) -> String,
        name: (Device) -> String
    ) -> [PreferredDeviceEntry] {
        let connectedByUID = Dictionary(
            connectedDevices.map { (uid($0), $0) },
            uniquingKeysWith: { _, latest in latest }
        )

        var seen = Set<String>()
        var entries: [PreferredDeviceEntry] = []

        for itemUID in priorityOrder where seen.insert(itemUID).inserted {
            if let live = connectedByUID[itemUID] {
                entries.append(
                    PreferredDeviceEntry(
                        uid: itemUID,
                        name: name(live),
                        isConnected: true,
                        isCurrentDefault: itemUID == defaultDeviceUID
                    )
                )
            } else {
                let fallbackName = rememberedNames[itemUID] ?? itemUID
                entries.append(
                    PreferredDeviceEntry(
                        uid: itemUID,
                        name: fallbackName,
                        isConnected: false,
                        isCurrentDefault: false
                    )
                )
            }
        }
        return entries
    }

    static func movingUp(_ uid: String, in order: [String]) -> [String] {
        guard let idx = order.firstIndex(of: uid), idx > 0 else { return order }
        var copy = order
        copy.swapAt(idx, idx - 1)
        return copy
    }

    static func movingDown(_ uid: String, in order: [String]) -> [String] {
        guard let idx = order.firstIndex(of: uid), idx < order.count - 1 else { return order }
        var copy = order
        copy.swapAt(idx, idx + 1)
        return copy
    }

    static func removing(_ uid: String, from order: [String]) -> [String] {
        order.filter { $0 != uid }
    }

    static func adding(_ uid: String, to order: [String]) -> [String] {
        guard !order.contains(uid) else { return order }
        return order + [uid]
    }
}
