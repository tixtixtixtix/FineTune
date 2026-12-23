> [!NOTE]
> **AI Disclosure:** This Droppy droplet, its SwiftUI/CoreAudio implementation, documentation, and supporting scripts were developed with AI assistance.

<p align="center">
  <img src="screenshots/icon.png" width="128" height="128" alt="Advanced Audio Control icon" />
</p>

<h1 align="center">Advanced Audio Control</h1>

<p align="center">
  <strong>Per-app volume control, output routing, 200% boost, live 3-band EQ, and automatic Preferred Devices priority — built natively for <a href="https://getdroppy.app">Droppy</a>.</strong>
</p>

<p align="center">
  Created by <strong>Tixul &amp; Xielus</strong> · Powered by a CoreAudio process-tap engine forked from <a href="https://github.com/ronitsingh10/FineTune">FineTune</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14.0%2B-black?style=flat-square&logo=apple" alt="macOS 14.0+" />
  <img src="https://img.shields.io/badge/Droppy-15.3%2B-black?style=flat-square" alt="Droppy 15.3+" />
  <img src="https://img.shields.io/badge/Architecture-Universal%20(arm64%20%2B%20x86__64)-black?style=flat-square" alt="Universal Binary" />
</p>

---

## Preview

<table>
  <tr>
    <td align="center" width="50%">
      <img src="screenshots/mixer.png" alt="Expanded Notch Mixer" />
      <br /><sub><strong>Notch Mixer &amp; Per-App Output Routing</strong></sub>
    </td>
    <td align="center" width="50%">
      <img src="screenshots/mic-inputs.png" alt="Mic Tab and Per-App Input Assignment" />
      <br /><sub><strong>Mic Tab &amp; Per-App Microphone Assignment</strong></sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="screenshots/boost.png" alt="200% Boost Mode" />
      <br /><sub><strong>200% Boost Mode</strong></sub>
    </td>
    <td align="center" width="50%">
      <img src="screenshots/equalizer.png" alt="Inline 3-Band Equalizer" />
      <br /><sub><strong>Live 3-Band Equalizer (FFT)</strong></sub>
    </td>
  </tr>
</table>

---

## Features

### Notch Mixer, Shelf & Command Center
- **Expanded Notch View**: Top master bar tucked cleanly beside the notch cutout (`Output`, `Mic`, `Equalizer`, `Boost`) with a chin that resizes smoothly to match your active audio apps.
- **Compact Shelf Widget**: Displays 2.5 interactive sliders with a smooth bottom fade and a subtle divider between system devices and per-app volumes.
- **Command Center (`2×4` & `4×4`)**: Full expanded-style mixer inside Droppy's Command Center with compact bottom-right mode buttons.
- **Output & Mic Switching**: Smooth blur-fade transition between Output devices (with apps mixer) and Microphone inputs.

### Per-App Volume, Routing & Microphone Input
- **Instant App Detection**: Per-process CoreAudio listeners detect audio apps (including WebKit/XPC and Electron helpers like Kaset, SakuraCord, Yab, Music, Spotify, and Discord) as soon as playback or microphone capture starts or stops.
- **Independent Output Routing**: Route any app to Built-in Speakers, external headphones/DACs, or **Global Master** — indicated right on each slider (`laptop`, `headphones`, or `globe` icon).
- **Per-App Microphone Assignment**: Assign a preferred microphone to any app right from the **Mic** tab (`App Inputs` + `+ App`) or in **Settings → Output & input per app**. Whenever an assigned app starts capturing audio (or takes focus while recording), macOS automatically switches system input to that mic and restores your preferred mic when it stops.
- **Global Master**: Secondary-click (right-click) any output device and select **Set as Global Volume** to pin the default reference for Global-following apps.

### 200% Boost Mode
- Toggle the lightning button (or shortcut) to proportionally expand every slider from `0–100%` to `0–200%` without shifting current playback volume.
- Crisp white `100%` midpoint reference line, amber boost fills and percentage readouts above `100%`, and a real-time soft-knee limiter to prevent digital clipping.

### Live 3-Band Equalizer
- Toggle Equalizer Mode to reveal an inline 3-band (`LOW`, `MID`, `HIGH`) parametric EQ directly beneath any app.
- **60fps Live FFT Spectrum**: Zero-allocation 512-point `vDSP` FFT mapped logarithmically across 52 bars.
- **Native Geometry & Liquid Glass**: Smooth dot-intersecting cubic Bézier curve, native macOS 26/27 Liquid Glass pressed handles (`NSGlassEffectView`), and a one-tap reset button.

### Settings & Preferred Devices Priority

<table>
  <tr>
    <td align="center" width="50%">
      <img src="screenshots/settings.png" alt="Advanced Audio Control Settings" />
      <br /><sub><strong>Droppy Settings Integration</strong></sub>
    </td>
    <td align="center" width="50%">
      <img src="screenshots/preferred-devices.png" alt="Preferred Devices Priority Order" />
      <br /><sub><strong>Preferred Devices (Settings Only)</strong></sub>
    </td>
  </tr>
</table>

- **Automatic Device Prioritization**: Drag-to-reorder **Output order** and **Input order** lists directly in Droppy Settings.
- **Smart Switching**: Automatically switches macOS default output, system alert output, default input, Global Master, and active per-app taps to your highest-priority connected device (including multi-stage Bluetooth / AirPods handshakes).
- **Offline Awareness**: Remembers disconnected devices with a `Not connected` label and trailing `…` menu (`Move Up`, `Move Down`, `Set as Global Volume`, `Remove`).

### Global Shortcuts
All shortcuts are **unbound by default** and configurable in **Droppy Settings → Advanced Audio Control → Configure shortcuts**:

| Shortcut | Behavior |
| :--- | :--- |
| **Open Advanced Audio Control** | Toggles the expanded mixer surface in the notch |
| **Toggle Global Mute** | Mutes/unmutes system output and active per-app taps with a live notch HUD |
| **Toggle Mic Mute** | Mutes/unmutes the active microphone input with a mic notch HUD |
| **Toggle 200% Boost Mode** | Smoothly morphs between `100%` and `200%` boost states |

---

## Installation

### Download a Release (Recommended)
1. Download `AdvancedAudioControl.droplet.zip` from the [latest GitHub Release](https://github.com/tixtixtixtix/FineTune/releases/latest).
2. Unzip the archive to reveal `AdvancedAudioControl.droplet`.
3. Double-click `AdvancedAudioControl.droplet` (or drag it into **Droppy → Settings → Droplets**) to install.

### Build from Source
Requires macOS 14+, Xcode, and the [DroppyKit CLI](https://getdroppy.app) (`droppykit`):

```bash
cd Droplet/advanced-audio-control
droppykit build
droppykit validate
```

The universal (`arm64` + `x86_64`) droplet bundle is generated at:
`Droplet/advanced-audio-control/.build/AdvancedAudioControl.droplet`

---

## Credits & License

- **Authors**: **Tixul & Xielus**
- **Upstream Attribution**: CoreAudio process-tap, per-app routing, soft-knee limiter, and biquad EQ DSP architecture forked from [FineTune](https://github.com/ronitsingh10/FineTune) by Ronit Singh.
- **License**: GPL-3.0 — see [LICENSE](Droplet/advanced-audio-control/LICENSE).
