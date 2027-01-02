# CoreAudio teardown investigation

## 15:12 watchdog sample

`logs/hang-watchdog.log`, Droppy 17.0.7-beta.4 (17070004), macOS 27.2 (26B118), DockDoor off. The older 00:52 `.ips` is unrelated.

- Main queue: AVFoundation `__DeviceIsAliveListener_block_invoke` → `_refreshConnectionID` → `_removePropertyListeners` → `AudioObjectRemovePropertyListener` → CoreAudio condition wait.
- HAL proxy notification listener queue: `AudioObjectsPublishedAndDied` → `HALDevice::Teardown` → `HALObject::PropertiesChanged` → synchronous dispatch waiting for main.
- The Advanced Audio Control IOProc was rendering in a separate HAL thread. The sample does not identify the device being torn down or the code that requested its removal. Neither a Droplet lifecycle wait nor one of its listener removals is on the sampled main stack.

## Droplet lifecycle / queue edges

| Action | When AAC requests teardown |
| --- | --- |
| Output switch | Affected active taps rebuild for the new output; passive taps have no output subdevice. A sample-rate change can also force a rebuild on the same output. Physical device death can independently trigger HAL teardown. |
| EQ | Parameter updates on an existing active tap don't rebuild it. Non-flat processing can upgrade a passive tap; disabling EQ or closing its waveform can downgrade or prune a tap if nothing else needs it. |
| Disable / quit | The droplet's deactivation stops scheduling work, drops listener tokens, and queues tap teardown. On process exit, HAL owns cleanup of private aggregates if the host exits before the queued work runs. |
| Other paths | Failed/cancelled activation and removal of a vanished process also tear down owned handles. Activation no longer scans for aggregates to destroy by name; these private devices aren't persistent across process launches. |

The old deactivation performed main → synchronous tap queue → blocking CoreAudio calls, and removed engine listeners synchronously on main. The new path queues removals/teardown without waiting; engine notification handlers are handed off asynchronously to main and stale callbacks cannot use a dropped token. Activation's temporary alive listener only signals a semaphore on a separate queue. The IOProc still runs directly on the HAL thread and never waits for main or the lifecycle queue. Teardown consumes each set of handles once, stops/deregisters the IOProc before releasing its client data, then requests aggregate and tap destruction. A failed stop/deregister intentionally leaves the callback retain until process exit rather than assuming the callback is gone. These changes do not alter AVFoundation's own listener handling, nor do they move all non-teardown HAL reads/writes off main.

## Host regression procedure

1. On the affected host/OS, keep DockDoor and Better Lyrics Mini Player disabled. Start playback and use two outputs. Enable per-app gain or non-flat EQ so AAC is actively processing, not just monitoring. Capture AAC and system logs:
   ```sh
   log stream --style compact --level debug \
     --predicate '(subsystem == "AdvancedAudioControl" AND category == "HAL") OR process == "coreaudiod"'
   ```
2. Switch outputs repeatedly, toggle EQ and open/close its waveform, disable/re-enable AAC rapidly, then quit with the tap active. Check that audio returns to native playback, peak/waveform activity returns on re-enable, and no HAL call begins without returning while the host stays running. Correlate the timestamps and aggregate/tap IDs around any watchdog sample. Keep the new sample separate from previous crash reports.
3. Repeat with Better Lyrics Mini Player enabled **and its live spectrum active**, then disable each droplet independently and quit with both active. Better Lyrics' own deactivation is outside this patch.

## Standalone stress test

From `Droplet/advanced-audio-control`, compile the actual tap sources and run with the PID of a separate process playing continuous test audio (e.g. `afplay` with a local test tone):

```sh
xcrun swiftc -swift-version 6 -O \
  Sources/AdvancedAudioControl/Audio/{AudioModels,DropletBiquadDSP,DropletCoreAudioTap,DropletHALListener,DropletHALRefresh,DropletHALDevices}.swift \
  Tests/HALLifecycleStress.swift -o /tmp/aac-hal-stress
/tmp/aac-hal-stress <playback-pid> --alternate
```

`--alternate` creates a private test output, without changing the system default. To also run the Better Lyrics spectrum class, compile with `-D BOTH` and its `LiveAudioSpectrum.swift`; embed an Info.plist with `NSAudioCaptureUsageDescription` via `-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker /path/to/Info.plist`. System audio capture must be available. `-D BASELINE` supports building with the old three tap source files (omit `DropletHALListener.swift`, `DropletHALRefresh.swift`, and `DropletHALDevices.swift`).

## Local results

On macOS 27.3, standalone playback stress with AVFoundation discovery alive: 20 create/upgrade/rebuild/disable cycles and 40 target changes between built-in output and a private virtual output backed by the same speakers passed both before and after the patch. The original hang did not reproduce. The patched run with the real Better Lyrics `LiveAudioSpectrumTap` class also passed (signal from both engines in 20/20 cycles). Its control-plane trace recorded 80 aggregate starts and teardown completions, 20 listener additions and removals, and no teardown errors. A follow-up run also passed 50 immediate enable/rebuild/disable bursts without stale completions. This was not a full Droppy run: the installed host was beta.2 and UI automation lacked Accessibility access. Two physical/Bluetooth outputs, both droplet UI lifecycles, quit inside Droppy, and the original beta.4/27.2 hang still need host verification.
