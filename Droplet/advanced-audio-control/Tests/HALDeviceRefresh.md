# Device refresh isolation checks

## Evidence and queue map

In the January 2 feedback bundle (`hang-watchdog.log`, line 656, 01:37:44 +0700), Droppy 17.0.7-beta.4 on macOS 27.2 was at 3% of a core during the freeze. Its main thread received AAC's devices notification and blocked on `HALB_Mutex::Lock` inside `AudioObjectGetPropertyDataSize` for stream configuration. Better Lyrics' `LiveAudioSpectrumTap.stopTapLocked` was also waiting inside HAL (`AudioDeviceStop`). The sample does not identify the owner of either mutex, prove they were the same mutex, or establish a cross-droplet deadlock. The earlier AVFoundation listener removal/teardown samples are separate paths and this patch does not change AVFoundation.

| Path | Destination and wait behavior |
| --- | --- |
| HAL property notification | Notification queue coalesces delivery per token and posts to main; no HAL call or synchronous hop in the callback. Main merges refresh requests and retains the last valid device list. |
| Device discovery, default-device changes, volume/mute, process scan, listener add/remove | One fixed serial `HALControl` queue. It publishes value snapshots asynchronously; it never waits on main. Only one device transaction plus one merged pending transaction can exist per engine. The process scanner is likewise single-flight and has no synchronous fallback from a shortcut. |
| Tap create/rebuild/stop | Existing serial tap lifecycle queue, with independently owned handles. The temporary alive listener signals from a separate queue. CoreAudio's render callback has no dispatch or teardown calls. |
| Disable | Cancel pending scans/commands, invalidate notification tokens, discard obsolete generations and enqueue tap teardown. Cancellation cannot interrupt a HAL call already in progress; the old scan still owns its flight until it returns. No replacement worker is launched. |

Preferred-device selection and per-app mic policy use the last published live devices and default IDs. The worker verifies a requested endpoint's UID/alive state before changing HAL defaults; a following snapshot drives the confirmed active route. Wake, defaults, stream/readiness, rate and volume/mute notifications all reach the same pipeline.

## Developer checks

From `Droplet/advanced-audio-control`:

```sh
xcrun swiftc -swift-version 6 -O \
  Sources/AdvancedAudioControl/Audio/DropletHALRefresh.swift \
  Tests/HALRefreshChecks.swift -o /tmp/aac-refresh-checks
/tmp/aac-refresh-checks
```

The check stalls the worker deliberately, submits 499 changes, and verifies one follow-up and no stale publication. It also checks a failed refresh, cancellation of queued work, shutdown during an in-flight call, and re-enable before that call returns. The main actor remains free to run throughout.

Run the [real-HAL playback test](HALTeardown.md#standalone-stress-test) alone and with `-D BOTH` and Better Lyrics' existing spectrum class. `--alternate` creates and removes a temporary private virtual output backed by the built-in speakers; this does not change the system default. It exercises tap reroutes, snapshots while both tap stops are scheduled, and virtual connect/disconnect. Neither the test nor the patch modifies Better Lyrics.

## Host retest

1. With active playback, attach/detach a real USB device or Bluetooth headphones, switch outputs in AAC and in Control Centre, and verify Global Master, per-app routes, mute/boost and preferred-device ordering. Repeat with Better Lyrics' live waveform visible, and disable each droplet independently.
2. Start/stop a microphone session with an app-specific input assignment. Verify the selected mic, manual override during capture, and restoration after capture ends. Repeat after sleep/wake and while disconnecting the assigned mic.
3. If a freeze recurs, capture Droppy's main, `HALControl`, tap lifecycle, and HAL notification stacks plus CoreAudio logs. A worker blocked in HAL means audio-control operations may still stall; the expected improvement is that AAC no longer blocks Droppy's UI on that worker. A separate AVFoundation wait on main is still possible.
