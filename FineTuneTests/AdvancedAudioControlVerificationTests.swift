// FineTuneTests/AdvancedAudioControlVerificationTests.swift
import AppKit
import AudioToolbox
import Foundation
import SwiftUI
import Testing
@testable import FineTune

// MARK: - Headless Mocks (Zero Network / Disk / Live CoreAudio)

@MainActor
private final class HeadlessDeviceProvider: AudioDeviceProviding {
    var outputDevices: [AudioDevice]
    var inputDevices: [AudioDevice]

    var onDeviceDisconnected: ((_ uid: String, _ name: String) -> Void)?
    var onDeviceConnected: ((_ uid: String, _ name: String) -> Void)?
    var onInputDeviceDisconnected: ((_ uid: String, _ name: String) -> Void)?
    var onInputDeviceConnected: ((_ uid: String, _ name: String) -> Void)?

    init(outputDevices: [AudioDevice] = [], inputDevices: [AudioDevice] = []) {
        self.outputDevices = outputDevices
        self.inputDevices = inputDevices
    }

    func device(for uid: String) -> AudioDevice? {
        outputDevices.first { $0.uid == uid }
    }

    func inputDevice(for uid: String) -> AudioDevice? {
        inputDevices.first { $0.uid == uid }
    }

    func start() {}
    func stop() {}
}

@MainActor
private final class HeadlessProcessMonitor: AudioProcessMonitoring {
    var activeApps: [AudioApp] = []
    var onAppsChanged: (([AudioApp]) -> Void)?
    func start() {}
    func stop() {}
}

@MainActor
private final class HeadlessDeviceVolumeMonitor: DeviceVolumeProviding {
    var defaultDeviceID: AudioDeviceID = 100
    var defaultDeviceUID: String? = "builtin-speakers"
    var defaultInputDeviceUID: String? = "builtin-mic"
    var volumes: [AudioDeviceID: Float] = [100: 0.75]
    var muteStates: [AudioDeviceID: Bool] = [100: false]

    var onVolumeChanged: ((AudioDeviceID, Float) -> Void)?
    var onMuteChanged: ((AudioDeviceID, Bool) -> Void)?
    var onDefaultDeviceChanged: ((String) -> Void)?
    var onDefaultInputDeviceChanged: ((String) -> Void)?

    private(set) var lastSetDefaultDeviceID: AudioDeviceID?
    private(set) var lastSetDefaultInputDeviceID: AudioDeviceID?

    func setDefaultDevice(_ deviceID: AudioDeviceID) -> Bool {
        defaultDeviceID = deviceID
        lastSetDefaultDeviceID = deviceID
        return true
    }

    func setDefaultInputDevice(_ deviceID: AudioDeviceID) -> Bool {
        lastSetDefaultInputDeviceID = deviceID
        return true
    }

    func setVolume(for deviceID: AudioDeviceID, to volume: Float) {
        volumes[deviceID] = volume
    }

    func setMute(for deviceID: AudioDeviceID, to muted: Bool) {
        muteStates[deviceID] = muted
    }

    func outputVolumeBackend(for deviceID: AudioDeviceID) -> VolumeControlTier {
        .hardware
    }

    func start() {}
    func stop() {}
}

// MARK: - 1. Headless Settings Root View & Window Coordinator Tests

@Suite("Settings GUI — Headless NSHostingView & Coordinator")
@MainActor
struct SettingsRootViewHeadlessTests {

    @Test("Headless SettingsRootView fits >= 660x480, configures NSWindow chrome, and attaches to coordinator")
    func headlessSettingsHostingAndWindowAttachment() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FineTuneHeadlessSettings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settings = SettingsManager(directory: tempDir)
        let deviceProvider = HeadlessDeviceProvider(
            outputDevices: [
                AudioDevice(id: 100, uid: "builtin-speakers", name: "MacBook Pro Speakers", icon: nil, supportsAutoEQ: false)
            ],
            inputDevices: [
                AudioDevice(id: 200, uid: "builtin-mic", name: "MacBook Pro Microphone", icon: nil, supportsAutoEQ: false)
            ]
        )
        let processMonitor = HeadlessProcessMonitor()
        let volumeMonitor = HeadlessDeviceVolumeMonitor()
        let engine = AudioEngine(
            permission: AudioRecordingPermission(),
            settingsManager: settings,
            autoEQProfileManager: AutoEQProfileManager(),
            deviceProvider: deviceProvider,
            processMonitor: processMonitor,
            deviceVolumeMonitor: volumeMonitor,
            startMonitorsAutomatically: false
        )

        let coordinator = SettingsWindowCoordinator()
        coordinator.markUserRequestedOpen()

        let rootView = SettingsRootView(
            settings: settings,
            audioEngine: engine,
            deviceVolumeMonitor: nil,
            accessibility: nil,
            mediaKeyStatus: nil,
            mediaKeyMonitor: nil,
            shortcutsRegistry: nil,
            updateManager: nil,
            coordinator: coordinator,
            suppressUnsolicitedLaunch: false
        )

        let hostingView = NSHostingView(rootView: rootView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 580),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isRestorable = true
        window.titleVisibility = .visible
        window.contentView = hostingView
        hostingView.layoutSubtreeIfNeeded()

        // Allow SwiftUI NSViewRepresentable bridge to settle on main run loop
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        hostingView.layoutSubtreeIfNeeded()

        let fittingSize = hostingView.fittingSize
        #expect(fittingSize.width >= 660)
        #expect(fittingSize.height >= 480)
        #expect(coordinator.window === window)
        #expect(window.isRestorable == false)
        #expect(window.titleVisibility == .hidden)

        // Verify passive bridge never intercepts hit testing
        let anchorView = SettingsWindowAnchorView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        #expect(anchorView.hitTest(NSPoint(x: 50, y: 50)) == nil)

        // Verify deep-link queue & consumption on a standalone coordinator
        let deepLinkCoordinator = SettingsWindowCoordinator()
        deepLinkCoordinator.openSettings(to: .preferredDevices, using: nil)
        #expect(deepLinkCoordinator.consumeRequestedPane() == .preferredDevices)
        #expect(deepLinkCoordinator.consumeRequestedPane() == nil)
    }
}

// MARK: - 2. SettingsNavigationHistory Tests

@Suite("SettingsNavigationHistory — Back, Forward, Dedup, Trim & Reconcile")
struct SettingsNavigationHistoryTests {

    @Test("Back/forward traversal, consecutive deduplication, and forward-stack trimming")
    func navigationStackSemantics() {
        var history = SettingsNavigationHistory(initial: .general)
        #expect(history.current == .general)
        #expect(history.canGoBack == false)
        #expect(history.canGoForward == false)

        // Deduplicating consecutive identical pane
        history.navigate(to: .general)
        #expect(history.entries == [.general])
        #expect(history.currentIndex == 0)

        history.navigate(to: .outputPerApp)
        history.navigate(to: .preferredDevices)
        history.navigate(to: .equalizerBoost)
        #expect(history.entries == [.general, .outputPerApp, .preferredDevices, .equalizerBoost])
        #expect(history.currentIndex == 3)
        #expect(history.canGoBack == true)
        #expect(history.canGoForward == false)

        // Go back twice
        #expect(history.goBack() == .preferredDevices)
        #expect(history.goBack() == .outputPerApp)
        #expect(history.current == .outputPerApp)
        #expect(history.canGoBack == true)
        #expect(history.canGoForward == true)

        // Go forward once
        #expect(history.goForward() == .preferredDevices)
        #expect(history.current == .preferredDevices)

        // Navigating to a new pane trims forward stack (.equalizerBoost dropped)
        history.navigate(to: .about)
        #expect(history.entries == [.general, .outputPerApp, .preferredDevices, .about])
        #expect(history.current == .about)
        #expect(history.canGoForward == false)
    }

    @Test("Reconciliation removes deleted dynamic presets and collapses adjacent duplicates")
    func dynamicReconciliation() {
        let presetA = UUID()
        let presetB = UUID()
        var history = SettingsNavigationHistory(initial: .equalizerBoost)
        history.navigate(to: .eqPreset(presetA))
        history.navigate(to: .equalizerBoost)
        history.navigate(to: .eqPreset(presetB))

        // Delete presetA (in middle) — adjacent .equalizerBoost entries should collapse
        history.reconcile(validDynamicIDs: [presetB], fallback: .equalizerBoost)
        #expect(history.entries == [.equalizerBoost, .eqPreset(presetB)])
        #expect(history.current == .eqPreset(presetB))

        // Delete active presetB — current index stays valid on .equalizerBoost
        history.reconcile(validDynamicIDs: [], fallback: .equalizerBoost)
        #expect(history.entries == [.equalizerBoost])
        #expect(history.current == .equalizerBoost)
        #expect(history.canGoBack == false)
        #expect(history.canGoForward == false)
    }
}

// MARK: - 3. SF Symbol Resolution Tests

@Suite("Settings SF Symbols — Resolution Verification")
@MainActor
struct SettingsSFSymbolVerificationTests {

    @Test("Every SF Symbol used in sidebar fallbacks and SettingsRowLabel resolves non-nil")
    func allConfiguredSymbolsResolve() {
        let allSymbols = SettingsSymbolCatalog.allSymbols
        #expect(!allSymbols.isEmpty)

        for symbolName in allSymbols {
            let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
            #expect(image != nil, "Expected SF Symbol '\(symbolName)' to resolve non-nil on macOS 14+")
        }
    }
}

// MARK: - 4. Preferred-Device Priority Resolution Tests

@Suite("Preferred Devices — Automatic Priority Resolution")
struct PreferredDevicePriorityTests {

    private struct StubDevice: Equatable {
        let uid: String
        let name: String
        let alive: Bool
    }

    @Test("Selects highest-priority connected device and ignores disconnected entries when enabled")
    func selectsHighestPriorityConnectedIgnoringOffline() {
        let priority = ["edifier-w60", "airpods-max", "macbook-speakers"]
        let connected = [
            StubDevice(uid: "macbook-speakers", name: "MacBook Pro Speakers", alive: true),
            StubDevice(uid: "airpods-max", name: "AirPods Max", alive: true)
        ]

        // edifier-w60 is top priority but disconnected -> selects airpods-max
        let resolved = PreferredDeviceResolver.resolveHighestPriorityConnected(
            autoSwitchEnabled: true,
            priorityOrder: priority,
            connectedDevices: connected,
            uid: \.uid,
            isAlive: \.alive
        )
        #expect(resolved?.uid == "airpods-max")

        // When edifier-w60 connects, it immediately takes priority over airpods-max
        let connectedWithTop = connected + [StubDevice(uid: "edifier-w60", name: "EDIFIER W60", alive: true)]
        let resolvedAfterConnect = PreferredDeviceResolver.resolveHighestPriorityConnected(
            autoSwitchEnabled: true,
            priorityOrder: priority,
            connectedDevices: connectedWithTop,
            uid: \.uid,
            isAlive: \.alive
        )
        #expect(resolvedAfterConnect?.uid == "edifier-w60")

        // When airpods-max disconnects and edifier-w60 is offline -> falls back to macbook-speakers
        let resolvedOnDisconnect = PreferredDeviceResolver.resolveHighestPriorityConnected(
            autoSwitchEnabled: true,
            priorityOrder: priority,
            connectedDevices: connected,
            uid: \.uid,
            isAlive: \.alive,
            excluding: "airpods-max"
        )
        #expect(resolvedOnDisconnect?.uid == "macbook-speakers")
    }

    @Test("Input priority resolution ignores dead or disconnected microphones and respects master toggle")
    func inputPriorityAndMasterToggle() {
        let inputPriority = ["usb-mic", "studio-display-mic", "macbook-mic"]
        let connectedInputs = [
            StubDevice(uid: "usb-mic", name: "USB Podcast Mic", alive: false), // present but not alive
            StubDevice(uid: "macbook-mic", name: "MacBook Pro Microphone", alive: true)
        ]

        let resolved = PreferredDeviceResolver.resolveHighestPriorityConnected(
            autoSwitchEnabled: true,
            priorityOrder: inputPriority,
            connectedDevices: connectedInputs,
            uid: \.uid,
            isAlive: \.alive
        )
        #expect(resolved?.uid == "macbook-mic")

        // Disabled master toggle returns nil (do not auto-switch)
        let disabledResult = PreferredDeviceResolver.resolveHighestPriorityConnected(
            autoSwitchEnabled: false,
            priorityOrder: inputPriority,
            connectedDevices: connectedInputs,
            uid: \.uid,
            isAlive: \.alive
        )
        #expect(disabledResult == nil)
    }

    @Test("Priority list builds offline 'Not connected' entries and reorders cleanly")
    func offlineEntryRepresentationAndReorder() {
        let order = ["edifier-w60", "macbook-speakers"]
        let connected = [StubDevice(uid: "macbook-speakers", name: "MacBook Pro Speakers", alive: true)]
        let names = ["edifier-w60": "EDIFIER W60", "macbook-speakers": "MacBook Pro Speakers"]

        let entries = PreferredDeviceResolver.buildEntries(
            priorityOrder: order,
            connectedDevices: connected,
            rememberedNames: names,
            defaultDeviceUID: "macbook-speakers",
            uid: \.uid,
            name: \.name
        )

        #expect(entries.count == 2)
        #expect(entries[0].name == "EDIFIER W60")
        #expect(entries[0].isConnected == false)
        #expect(entries[1].name == "MacBook Pro Speakers")
        #expect(entries[1].isConnected == true)
        #expect(entries[1].isCurrentDefault == true)

        let movedUp = PreferredDeviceResolver.movingUp("macbook-speakers", in: order)
        #expect(movedUp == ["macbook-speakers", "edifier-w60"])
        let movedDown = PreferredDeviceResolver.movingDown("macbook-speakers", in: movedUp)
        #expect(movedDown == ["edifier-w60", "macbook-speakers"])
        let removed = PreferredDeviceResolver.removing("edifier-w60", from: order)
        #expect(removed == ["macbook-speakers"])
    }
}

// MARK: - 5. Boost Mode Scaling Tests

@Suite("Boost Mode — Proportional 0–200% Slider Scaling")
struct BoostModeScalingTests {

    @Test("Toggling Boost Mode scales 0–100% slider positions proportionally onto 0–200% without mutating underlying gain")
    func proportionalScalingWithoutMutatingGain() {
        let storedGains: [Double] = [0.0, 0.25, 0.50, 0.75, 0.85, 1.0]

        for gain in storedGains {
            let immutableGain = gain
            let standardPosition = BoostModeScaler.sliderPosition(forGain: immutableGain, boostModeEnabled: false)
            let boostPosition = BoostModeScaler.sliderPosition(forGain: immutableGain, boostModeEnabled: true)

            #expect(abs(standardPosition - immutableGain) < 0.0001)
            #expect(abs(boostPosition - (immutableGain / 2.0)) < 0.0001)

            // Round-trip from boosted slider position recovers identical audio gain
            let recoveredGain = BoostModeScaler.gain(forSliderPosition: boostPosition, boostModeEnabled: true)
            #expect(abs(recoveredGain - immutableGain) < 0.0001)
            #expect(BoostModeScaler.isBoosted(gain: immutableGain) == false)
        }

        // 100% reference midpoint sits at exactly 0.5 in Boost Mode
        #expect(BoostModeScaler.referenceLinePosition(boostModeEnabled: false) == nil)
        #expect(BoostModeScaler.referenceLinePosition(boostModeEnabled: true) == 0.5)

        // Boosted levels (120%, 150%, 200%) map above 0.5 and format cleanly
        #expect(abs(BoostModeScaler.sliderPosition(forGain: 1.20, boostModeEnabled: true) - 0.60) < 0.0001)
        #expect(abs(BoostModeScaler.sliderPosition(forGain: 1.50, boostModeEnabled: true) - 0.75) < 0.0001)
        #expect(abs(BoostModeScaler.sliderPosition(forGain: 2.00, boostModeEnabled: true) - 1.00) < 0.0001)
        #expect(BoostModeScaler.isBoosted(gain: 1.20) == true)
        #expect(BoostModeScaler.percentageString(forGain: 1.20) == "120%")
        #expect(BoostModeScaler.percentageString(forGain: 1.50) == "150%")
    }

    @Test("Three-band EQ maps cleanly onto 10-band EQSettings within valid dB bounds")
    func threeBandEQProjection() {
        let eq = ThreeBandEQSettings(lowDB: 6.0, midDB: -3.0, highDB: 9.0, isEnabled: true)
        let tenBand = eq.toTenBandEQ()
        #expect(tenBand.bandGains.count == EQSettings.bandCount)
        #expect(tenBand.isEnabled == true)
        #expect(tenBand.bandGains[0] > 4.0)
        #expect(tenBand.bandGains[5] < -1.0)
        #expect(tenBand.bandGains[9] > 7.0)
        for gain in tenBand.bandGains {
            #expect(gain >= EQSettings.minGainDB && gain <= EQSettings.maxGainDB)
        }
    }
}
