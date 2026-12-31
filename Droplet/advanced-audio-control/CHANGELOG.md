# Changelog

## [1.1.0] - 2026-12-30

- Added three dedicated Command Center tiles: App Volumes, Audio Devices (`Output` and `Source` icon tabs), and Equalizer (`Master EQ` / per-app EQ).
- Merged Command Center device/source switching and mute/boost controls into a single top icon bar with no bottom overlay overlap.
- Added AutoEQ headphone correction with EqualizerAPO `ParametricEQ.txt` parsing, RBJ shelf/peaking biquad DSP, GitHub catalog search, `.txt` import, and preamp bypass.

## [1.0.0] - 2026-12-22

- Added per-application volume sliders, output routing indicators, and Global Master selection in the notch.
- Added 200% Boost Mode with proportional dynamic scaling, a 100% midpoint reference line, amber styling, and RT-safe soft-knee limiting.
- Added Equalizer Mode with an inline frequency spectrum visualizer and draggable LOW, MID, and HIGH bands backed by real-time biquad filtering.
- Added Settings-only Preferred Devices output and input priority ordering with automatic device switching on connect and disconnect.
