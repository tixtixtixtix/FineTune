# Changelog

## [1.0.14] - 2027-01-02

- Moved CoreAudio device discovery, listener registration, and hardware controls off Droppy’s main thread so a stalled HAL call does not block the UI through these paths.
- Coalesced device-change bursts, kept the last valid device list during refreshes, and discarded stale results after shutdown or re-enable.
- Added regression checks for blocked discovery and playback stress with a second process tap active.

## [1.0.13] - 2027-01-01

- Moved CoreAudio listener removal and tap shutdown off the main queue when disabling the droplet or quitting Droppy.
- Made teardown idempotent and kept render state alive until CoreAudio stops and deregisters its callback, without changing the real-time audio path.
- Added HAL lifecycle tracing and a playback stress test for output switches and rapid enable/disable cycles.

## [1.0.0] - 2026-12-22

- Added per-application volume sliders, output routing indicators, and Global Master selection in the notch.
- Added 200% Boost Mode with proportional dynamic scaling, a 100% midpoint reference line, amber styling, and RT-safe soft-knee limiting.
- Added Equalizer Mode with an inline frequency spectrum visualizer and draggable LOW, MID, and HIGH bands backed by real-time biquad filtering.
- Added Settings-only Preferred Devices output and input priority ordering with automatic device switching on connect and disconnect.
