> [!NOTE]
> **AI Disclosure:** This Droppy droplet, its SwiftUI/CoreAudio implementation, and its documentation were developed with AI assistance.

# Advanced Audio Control

Created by **Tixul & Xielus** — centralized macOS audio control right in your notch: adjust output and mic devices, control per-app volumes, route apps to different speakers or headphones, boost quiet apps up to 200% without clipping, sculpt sound with a live 3-band FFT equalizer, and automatically switch to your highest-priority connected audio devices.

## Features

- **Output & Mic Device Sliders**: Full-width interactive pill sliders with Global Master assignment via right-click (**Set as Global Volume**) and smooth blur-fade switching between Output and Mic tabs.
- **Per-App Volume & Routing**: Zero-latency detection of active audio apps (including WebKit/XPC and Electron helpers) with destination icons for Built-in Speakers, External Devices, and Global Master.
- **200% Boost Mode**: Toggle the lightning button to proportionally expand sliders from `0–100%` to `0–200%` with a crisp `100%` midpoint line, amber boost styling, and RT-safe soft-knee limiting.
- **Live 3-Band Equalizer**: Toggle Equalizer Mode to reveal a 60fps 52-bar `vDSP` FFT spectrum with draggable `LOW`, `MID`, and `HIGH` bands, Liquid Glass pressed handles, and one-tap reset.
- **Preferred Devices (Settings)**: Drag-to-reorder Output and Input priority lists that automatically switch macOS output, input, Global Master, and tapped apps when devices connect or disconnect.
- **Global Shortcuts**: Unbound by default — assign keys for **Open Advanced Audio Control**, **Toggle Global Mute**, **Toggle Mic Mute**, and **Toggle 200% Boost Mode**.

## Build & Validate

```bash
droppykit build
droppykit validate
```

## Credits

- **Authors**: **Tixul & Xielus**
- CoreAudio per-app process tap, soft-knee limiter, and biquad EQ DSP architecture forked from [FineTune](https://github.com/ronitsingh10/FineTune) by Ronit Singh.
