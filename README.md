# Advanced Audio Control — Droppy Droplet

A **DroppyKit** macOS droplet forked from [FineTune](https://github.com/ronitsingh10/FineTune)'s CoreAudio process-tap engine, bringing per-app volume sliders, independent output routing, 200% soft-limited boost, a live 512-point `vDSP` FFT 3-band Equalizer with Apple Liquid Glass handles, global shortcuts, and automatic **Preferred Devices** prioritization in Settings right into Droppy.

## Features

- **Shelf & Expanded Notch Mixer**: Compact 2.5-slider fade view when placed on the shelf; full notch-wrapped mixer with top master controls beside the cutout when opened solo or via shortcut.
- **Per-App Volume & Routing**: Control each audio-producing app's gain (`0–200%`), mute state, and output destination (Built-in speakers, external headphones/DAC, or Global Master).
- **200% Boost Mode**: Smoothly rescales sliders from `0–100%` to `0–200%` around a `100%` midpoint line with amber boosted accents and RT-safe soft-knee limiting.
- **Live 3-Band EQ (`LOW` / `MID` / `HIGH`)**: 60fps 52-bar real-time FFT spectrum, exact dot-intersecting Bézier EQ curve, native macOS 26/27 Liquid Glass pressed thumbs (`NSGlassEffectView`), and one-tap reset.
- **Preferred Devices (Settings)**: Drag-to-reorder Output & Input priority lists with automatic connect/disconnect switching.
- **Global Shortcuts** *(unbound by default)*: Open Advanced Audio Control, Toggle Global Mute, Toggle Microphone Mute, and Toggle 200% Boost Mode, with smooth in-place notch HUD transitions.

## Build & Install

```bash
cd Droplet/advanced-audio-control
droppykit build
droppykit validate
```

The built universal bundle is output to `Droplet/advanced-audio-control/.build/AdvancedAudioControl.droplet`.

## Attribution

CoreAudio process-tap, per-app routing, and DSP architecture forked from [FineTune](https://github.com/ronitsingh10/FineTune).
