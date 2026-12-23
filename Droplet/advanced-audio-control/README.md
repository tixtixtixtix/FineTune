# Advanced Audio Control

Centralized macOS audio control right in your notch: adjust output devices, control per-app volumes, route apps to different speakers or headphones, boost quiet apps up to 200% without clipping, and sculpt sound with an inline 3-band equalizer.

## Features

- **Output & Input Device Sliders**: Full-width interactive pill sliders with Global Master assignment via right-click ("Set as Global Volume").
- **Per-App Volume & Routing**: Control every active audio app individually and see each app's output destination (built-in speakers, headphones, or Global Master).
- **200% Boost Mode**: Toggle the lightning button to expand sliders proportionally from 0–100% to 0–200% with a crisp 100% midpoint line, amber boost styling, and soft-knee limiting.
- **Inline 3-Band Equalizer**: Toggle Equalizer Mode to reveal a live spectrum visualizer with draggable LOW, MID, and HIGH bands per application.
- **Preferred Devices (Settings)**: Drag-to-reorder output and input priority lists that automatically switch to your highest-priority connected audio device.

## Credits

- CoreAudio per-app process tap, soft-knee limiter, and biquad EQ DSP architecture inspired by [FineTune](https://github.com/ronitsingh10/FineTune) by Ronit Singh.
