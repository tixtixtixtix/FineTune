import AudioToolbox
import Foundation

/// Owns device discovery and commands exclusively on `DropletHALControl.queue`.
/// The engine only receives value snapshots; it never accesses this worker's state.
final class DropletHALDevices: @unchecked Sendable {
    struct Endpoint: Hashable, Sendable {
        let id: AudioDeviceID
        let uid: String
        let isInput: Bool

        init(_ device: DropletAudioDevice) {
            id = device.deviceID
            uid = device.uid
            isInput = device.isInput
        }
    }

    struct Controls: Sendable {
        var volume: Float32?
        var muted: Bool?
    }

    struct Request: Sendable {
        var scan = false
        var output: Endpoint?
        var input: Endpoint?
        var controls: [Endpoint: Controls] = [:]

        mutating func merge(_ newer: Self) {
            scan = scan || newer.scan
            output = newer.output ?? output
            input = newer.input ?? input
            for (key, value) in newer.controls {
                let previous = controls[key]
                // A later explicit mute must not be undone by a queued slider value.
                controls[key] = Controls(volume: value.volume ?? (value.muted == true ? nil : previous?.volume),
                                         muted: value.muted ?? previous?.muted)
            }
        }
    }

    struct Snapshot: Sendable {
        let outputs: [DropletAudioDevice]
        let inputs: [DropletAudioDevice]
        let discoveredIDs: Set<AudioDeviceID>
        let outputRates: [AudioDeviceID: Double]
        let defaultOutput: AudioDeviceID
        let defaultSystemOutput: AudioDeviceID
        let defaultInput: AudioDeviceID
    }

    enum Result: Sendable {
        case commandsOnly
        case scanned(Snapshot?)
    }

    private struct FallbackMute {
        let previousVolume: Float32?
        let wroteHardwareVolume: Bool
    }

    private var fallbackMutes: [Endpoint: FallbackMute] = [:]

    func perform(_ request: Request, cancellation: DropletHALCancellation) -> Result {
        dispatchPrecondition(condition: .onQueue(DropletHALControl.queue))
        for target in [request.output, request.input].compactMap({ $0 }) {
            guard !cancellation.isCancelled else { return .commandsOnly }
            guard isCurrent(target), !cancellation.isCancelled else { continue }
            if !setSystemDefaultDevice(target.id, isInput: target.isInput, cancellation: cancellation) {
                dropletHALLog.debug("Default device switch did not verify object=\(target.id) input=\(target.isInput)")
            }
        }
        for (target, values) in request.controls {
            guard !cancellation.isCancelled else { return .commandsOnly }
            guard isCurrent(target), !cancellation.isCancelled else { continue }
            if let muted = values.muted { setHardwareMute(target, muted: muted) }
            guard !cancellation.isCancelled else { return .commandsOnly }
            if let volume = values.volume { writeHardwareVolumeDirect(deviceID: target.id, isInput: target.isInput, scalar: volume) }
        }
        guard request.scan, !cancellation.isCancelled else { return .commandsOnly }
        return .scanned(scan(cancellation: cancellation))
    }

    private func isCurrent(_ endpoint: Endpoint) -> Bool {
        readDeviceUID(endpoint.id) == endpoint.uid && isDeviceAlive(endpoint.id) == true
    }

    private func scan(cancellation: DropletHALCancellation) -> Snapshot? {
        guard let ids = readAllAudioDeviceIDs() else { return nil }
        var discovered: Set<AudioDeviceID> = []
        var outputs: [DropletAudioDevice] = []
        var inputs: [DropletAudioDevice] = []
        var rates: [AudioDeviceID: Double] = [:]
        for id in ids where id != kAudioObjectUnknown {
            guard !cancellation.isCancelled, let uid = readDeviceUID(id) else { return nil }
            guard !Self.isInternalVirtualDeviceUID(uid) else { continue }
            discovered.insert(id)
            guard let alive = isDeviceAlive(id) else { return nil }
            guard alive else { continue }
            let name = readDeviceName(id) ?? uid
            let transport = readDeviceTransportType(id)
            let bluetooth = transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
            let lowered = name.lowercased()
            let headphones = bluetooth || ["headphone", "airpods", "edifier", "buds", "earpods", "sony wh", "bose"].contains { lowered.contains($0) }
            for isInput in [false, true] {
                guard !cancellation.isCancelled, let channels = streamChannelCount(deviceID: id, isInput: isInput) else { return nil }
                guard channels > 0 else { continue }
                var device = DropletAudioDevice(
                    deviceID: id, uid: uid, name: name, isInput: isInput,
                    isBuiltIn: transport == kAudioDeviceTransportTypeBuiltIn,
                    isHeadphones: headphones, isBluetooth: bluetooth,
                    volume: Double(readHardwareVolume(deviceID: id, isInput: isInput)),
                    isMuted: readHardwareMute(deviceID: id, isInput: isInput)
                )
                // Fallback mute (volume=0) is our state, not a HAL mute property.
                let endpoint = Endpoint(device)
                if let fallback = fallbackMutes[endpoint] {
                    if !fallback.wroteHardwareVolume || device.volume <= 0.001 {
                        device.isMuted = true
                    } else {
                        // An external volume adjustment lifted a volume-based mute.
                        fallbackMutes.removeValue(forKey: endpoint)
                    }
                }
                if isInput {
                    inputs.append(device)
                } else {
                    outputs.append(device)
                    let rate = readDeviceNominalSampleRate(id)
                    if rate > 0 { rates[id] = rate }
                }
            }
        }
        guard !cancellation.isCancelled,
              let output = readDefaultDeviceID(isInput: false),
              let systemOutput = readDefaultSystemOutputDeviceID(),
              let input = readDefaultDeviceID(isInput: true) else { return nil }
        let current = Set((outputs + inputs).map(Endpoint.init))
        fallbackMutes = fallbackMutes.filter { current.contains($0.key) }
        return Snapshot(outputs: outputs, inputs: inputs, discoveredIDs: discovered, outputRates: rates,
                        defaultOutput: output, defaultSystemOutput: systemOutput, defaultInput: input)
    }

    private func readDeviceNominalSampleRate(_ deviceID: AudioDeviceID) -> Double {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &rate) == noErr, rate > 0 else {
            return 0
        }
        return rate
    }

    static func isInternalVirtualDeviceUID(_ uid: String) -> Bool {
        uid.hasPrefix("AdvancedAudioControl-")
            || uid.hasPrefix("FineTune-")
            || uid.hasPrefix("iordv.Droppy.")
            || uid.hasPrefix("better-lyrics.live-spectrum.")
            || uid.contains("RealAudioAnalyzer")
    }

    // MARK: - CoreAudio property helpers

    private func readAllAudioDeviceIDs() -> [AudioDeviceID]? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size % UInt32(MemoryLayout<AudioDeviceID>.size) == 0 else { return nil }
        if size == 0 { return [] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = Array(repeating: AudioDeviceID(kAudioObjectUnknown), count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else {
            return nil
        }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioDeviceID>.size))
    }

    private func readDefaultDeviceID(isInput: Bool) -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(
            mSelector: isInput ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var devID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &devID) == noErr ? devID : nil
    }

    private func readDefaultSystemOutputDeviceID() -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var devID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &devID) == noErr ? devID : nil
    }

    @discardableResult
    private func setSystemDefaultDevice(_ deviceID: AudioDeviceID, isInput: Bool, cancellation: DropletHALCancellation) -> Bool {
        var devID = deviceID
        var addr = AudioObjectPropertyAddress(
            mSelector: isInput ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, size, &devID)
        guard !cancellation.isCancelled else { return false }
        if !isInput {
            var sysID = deviceID
            var sysAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            _ = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &sysAddr, 0, nil, size, &sysID)
        }
        if status != noErr {
            dropletHALLog.error("Failed to set default device object=\(deviceID) input=\(isInput) status=\(status)")
            return false
        }
        return readDefaultDeviceID(isInput: isInput) == deviceID
    }

    private func isDeviceAlive(_ deviceID: AudioDeviceID) -> Bool? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &alive) == noErr ? alive != 0 : nil
    }

    private func readDeviceUID(_ deviceID: AudioDeviceID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var unmanaged: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &unmanaged) == noErr else { return nil }
        return unmanaged?.takeRetainedValue() as String?
    }

    private func readDeviceName(_ deviceID: AudioDeviceID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var unmanaged: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &unmanaged) == noErr else { return nil }
        return unmanaged?.takeRetainedValue() as String?
    }

    private func readDeviceTransportType(_ deviceID: AudioDeviceID) -> UInt32 {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        _ = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &transport)
        return transport
    }

    private func streamChannelCount(deviceID: AudioDeviceID, isInput: Bool) -> Int? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: isInput ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectHasProperty(deviceID, &addr) else { return 0 }
        let status = AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size)
        if status == kAudioHardwareUnknownPropertyError { return 0 }
        guard status == noErr else { return nil }
        if size == 0 { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, raw) == noErr else { return nil }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private func readHardwareVolume(deviceID: AudioDeviceID, isInput: Bool) -> Float32 {
        let scope = isInput ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        var vAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var vol: Float32 = 1.0
        var size = UInt32(MemoryLayout<Float32>.size)
        if AudioObjectHasProperty(deviceID, &vAddr),
           AudioObjectGetPropertyData(deviceID, &vAddr, 0, nil, &size, &vol) == noErr {
            return min(max(vol, 0), 1)
        }
        var chAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: scope,
            mElement: 1
        )
        if AudioObjectHasProperty(deviceID, &chAddr),
           AudioObjectGetPropertyData(deviceID, &chAddr, 0, nil, &size, &vol) == noErr {
            return min(max(vol, 0), 1)
        }
        return 1.0
    }

    @discardableResult
    private func writeHardwareVolumeDirect(deviceID: AudioDeviceID, isInput: Bool, scalar: Float32) -> Bool {
        let scope = isInput ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        var clamped = min(max(scalar, 0), 1)
        let size = UInt32(MemoryLayout<Float32>.size)

        var vAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &vAddr),
           AudioObjectSetPropertyData(deviceID, &vAddr, 0, nil, size, &clamped) == noErr {
            return true
        }
        var wrote = false
        for ch: UInt32 in [1, 2] {
            var chAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: scope,
                mElement: ch
            )
            if AudioObjectHasProperty(deviceID, &chAddr),
               AudioObjectSetPropertyData(deviceID, &chAddr, 0, nil, size, &clamped) == noErr {
                wrote = true
            }
        }
        return wrote
    }

    private func readHardwareMute(deviceID: AudioDeviceID, isInput: Bool) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: isInput ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        func readMute() -> Bool? {
            guard AudioObjectHasProperty(deviceID, &addr) else { return nil }
            var muted: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &muted) == noErr else { return nil }
            return muted != 0
        }
        if let masterMute = readMute() { return masterMute }
        let channels = [UInt32(1), 2].compactMap { channel in
            addr.mElement = channel
            return readMute()
        }
        return !channels.isEmpty && channels.allSatisfy { $0 }
    }

    private func setHardwareMute(_ target: Endpoint, muted: Bool) {
        let (deviceID, isInput) = (target.id, target.isInput)
        let scope = isInput ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        var val: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)

        var mainAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var settable: DarwinBoolean = false
        if AudioObjectHasProperty(deviceID, &mainAddr),
           AudioObjectIsPropertySettable(deviceID, &mainAddr, &settable) == noErr,
           settable.boolValue,
           AudioObjectSetPropertyData(deviceID, &mainAddr, 0, nil, size, &val) == noErr {
            fallbackMutes.removeValue(forKey: target)
            return
        }

        // Try per-channel mute for devices without master mute (e.g. certain USB DACs / Bluetooth headsets)
        var appliedChannelMute = false
        for ch: UInt32 in [1, 2] {
            var chAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: scope,
                mElement: ch
            )
            var chSettable: DarwinBoolean = false
            if AudioObjectHasProperty(deviceID, &chAddr),
               AudioObjectIsPropertySettable(deviceID, &chAddr, &chSettable) == noErr,
               chSettable.boolValue,
               AudioObjectSetPropertyData(deviceID, &chAddr, 0, nil, size, &val) == noErr {
                appliedChannelMute = true
            }
        }
        if appliedChannelMute {
            fallbackMutes.removeValue(forKey: target)
            return
        }

        // Devices without hardware mute can fall back to volume. For a fixed-volume
        // output retain the software mute state so a refresh doesn't unmute its taps.
        if muted {
            let current = readHardwareVolume(deviceID: deviceID, isInput: isInput)
            let previous = current > 0.001 ? current : fallbackMutes[target]?.previousVolume
            let wrote = writeHardwareVolumeDirect(deviceID: deviceID, isInput: isInput, scalar: 0)
            fallbackMutes[target] = FallbackMute(previousVolume: previous, wroteHardwareVolume: wrote)
        } else if let state = fallbackMutes.removeValue(forKey: target),
                  state.wroteHardwareVolume, let restored = state.previousVolume {
            writeHardwareVolumeDirect(deviceID: deviceID, isInput: isInput, scalar: restored)
        }
    }

}
