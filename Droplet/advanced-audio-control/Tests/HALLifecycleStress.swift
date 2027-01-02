import AudioToolbox
import AVFoundation
import Foundation

func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T) -> OSStatus {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size = UInt32(MemoryLayout<T>.size)
    return withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
}

@main struct Stress {
    static func main() async throws {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var output = AudioDeviceID(0)
        precondition(read(system, kAudioHardwarePropertyDefaultOutputDevice, &output) == noErr)
        var outputUID: Unmanaged<CFString>?
        precondition(read(output, kAudioDevicePropertyDeviceUID, &outputUID) == noErr)
        let uid = outputUID!.takeRetainedValue() as String
        let pid = pid_t(CommandLine.arguments[1])!
        var processObject: AudioObjectID = 0
        var lookup = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var target = pid
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        precondition(AudioObjectGetPropertyData(system, &lookup, UInt32(MemoryLayout<pid_t>.size), &target, &size, &processObject) == noErr && processObject != 0)
        // Keep AVFoundation observing the HAL topology in this process. This is not the Droppy host.
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified)
        print("Capture devices: \(discovery.devices.count); output: \(uid)")

        #if !BASELINE
        let discoveryWorker = DropletHALDevices()
        var topologyNotifications = 0
        let topologyListener = DropletHALListener(system, kAudioHardwarePropertyDevices) {
            topologyNotifications += 1
        }
        // Scan runs after listener registration on the same serial worker.
        let baselineSnapshot = await scanDevices(discoveryWorker)
        precondition(baselineSnapshot.defaultOutput == output && baselineSnapshot.outputs.contains { $0.deviceID == output })
        #endif

        var alternateID: AudioDeviceID = 0
        let alternateUID = "aac-test-output-\(UUID())"
        if CommandLine.arguments.contains("--alternate") {
            let description: [String: Any] = [
                kAudioAggregateDeviceNameKey: "AAC stress test output",
                kAudioAggregateDeviceUIDKey: alternateUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceMainSubDeviceKey: uid,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]]
            ]
            let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &alternateID)
            precondition(status == noErr && alternateID != 0)
        }
        defer { if alternateID != 0 { _ = AudioHardwareDestroyAggregateDevice(alternateID) } }
        #if BOTH
        let token = UUID()
        LiveAudioSpectrumTap.shared.retain(token: token)
        defer { LiveAudioSpectrumTap.shared.forceStopAll() }
        var bothWithSignal = 0
        #endif
        var rendersWithSignal = 0
        for _ in 0..<20 {
            #if !BASELINE
            var listener: DropletHALListener? = DropletHALListener(system, kAudioHardwarePropertyDevices) {}
            #endif
            let tap = DropletCoreAudioTap(pid: pid, processObjectIDs: [processObject], targetDeviceUID: uid, mode: .passiveMonitor)
            tap.isSpectrumActive = true
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                tap.activateAsync { error in if let error { c.resume(throwing: error) } else { c.resume() } }
            }
            precondition(tap.isActive)
            // Give playback a window to reach the tap so activity isn't inferred from start status.
            try await Task.sleep(for: .milliseconds(90))
            if tap.liveSpectrumSnapshot().contains(where: { $0 > 0 }) { rendersWithSignal += 1 }
            #if BOTH
            if LiveAudioSpectrumTap.shared.snapshot().max() > 0 { bothWithSignal += 1 }
            #endif
            tap.updateEQ(DropletThreeBandEQ(midDB: 4))
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                tap.switchDeviceAsync(to: uid, mode: .activeProcessing) { error in
                    if let error { c.resume(throwing: error) } else { c.resume() }
                }
            }
            precondition(tap.isActive)
            tap.updateEQ(DropletThreeBandEQ(midDB: 4, isEnabled: false))
            let outputs = alternateID == 0 ? [uid] : [alternateUID, uid]
            for nextOutput in outputs {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    tap.switchDeviceAsync(to: nextOutput, mode: .activeProcessing, forceRebuild: true) { error in
                        if let error { c.resume(throwing: error) } else { c.resume() }
                    }
                }
                precondition(tap.isActive)
            }
            #if BASELINE
            tap.invalidateSync()
            tap.invalidateSync()
            #else
            withExtendedLifetime(listener) {}
            listener = nil
            #if BOTH
            LiveAudioSpectrumTap.shared.release(token: token)
            #endif
            async let snapshotDuringStop = scanDevices(discoveryWorker)
            tap.invalidateAsync(reason: "stress-test disable")
            tap.invalidateAsync(reason: "stress-test repeated disable")
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                DropletCoreAudioTap.lifecycleQueue.async { c.resume() }
            }
            let snapshot = await snapshotDuringStop
            precondition(snapshot.outputs.contains { $0.uid == uid })
            #if BOTH
            LiveAudioSpectrumTap.shared.retain(token: token)
            #endif
            #endif
            precondition(!tap.isActiveOrActivating)
        }
        #if !BASELINE
        for _ in 0..<50 {
            let tap = DropletCoreAudioTap(pid: pid, processObjectIDs: [processObject], targetDeviceUID: uid)
            tap.activateAsync { _ in preconditionFailure("Stale activation completion") }
            tap.switchDeviceAsync(to: uid, forceRebuild: true) { _ in preconditionFailure("Stale rebuild completion") }
            tap.invalidateAsync(reason: "stress-test queued disable")
            tap.invalidateAsync(reason: "stress-test queued repeated disable")
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DropletCoreAudioTap.lifecycleQueue.async { c.resume() }
        }
        print("50 immediate enable/rebuild/disable bursts, no stale completions")
        #endif
        print("20 passive/active/rebuild/disable cycles; passive signal in \(rendersWithSignal)/20")
        precondition(rendersWithSignal > 0, "No AAC signal: check playback PID and system audio recording permission")
        #if BOTH
        print("Better Lyrics spectrum activity in \(bothWithSignal)/20 cycles")
        precondition(bothWithSignal > 0, "No Better Lyrics signal: check capture permission and usage description")
        #endif
        print(alternateID != 0 ? "40 virtual/built-in output transitions" : "Single output; forced rebuilds only")
        #if !BASELINE
        if alternateID != 0 {
            let attached = await scanDevices(discoveryWorker)
            precondition(attached.outputs.contains { $0.uid == alternateUID }, "Virtual output missing after connect")
            precondition(AudioHardwareDestroyAggregateDevice(alternateID) == noErr)
            alternateID = 0
            let deadline = ContinuousClock.now + .seconds(3)
            while await scanDevices(discoveryWorker).outputs.contains(where: { $0.uid == alternateUID }) {
                precondition(ContinuousClock.now < deadline, "Virtual output still present after disconnect")
                try await Task.sleep(for: .milliseconds(25))
            }
            precondition(topologyNotifications > 0, "HAL did not deliver a device-list notification")
            print("Virtual output connect/disconnect reflected in HAL notifications and snapshots")
        }
        withExtendedLifetime(topologyListener) {}
        print("20 device snapshots completed while tap stops were scheduled")
        #endif
        withExtendedLifetime(discovery) {}
    }

    #if !BASELINE
    private static func scanDevices(_ worker: DropletHALDevices) async -> DropletHALDevices.Snapshot {
        await withCheckedContinuation { continuation in
            DropletHALControl.queue.async {
                let result = worker.perform(.init(scan: true), cancellation: DropletHALCancellation())
                guard case .scanned(let snapshot?) = result else { preconditionFailure("No valid device snapshot") }
                continuation.resume(returning: snapshot)
            }
        }
    }
    #endif
}
