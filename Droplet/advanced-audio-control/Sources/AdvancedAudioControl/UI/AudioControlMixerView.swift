//
//  AudioControlMixerView.swift
//  AdvancedAudioControl
//
//  Notch UI for the Advanced Audio Control Droplet:
//  - Top Master Control Bar pushed up beside the notch/camera cutout via ShelfWidgetNotchWrapRow:
//      * Left wing: Speaker Output (speaker.wave.2.fill) + Microphone Input (mic.fill)
//      * Right wing: Boost Mode (bolt.fill)
//      * Zero expand or EQ-mode button clutter
//  - Shelf Widget: device sliders + Apps Slider capped at ~2.5 items with a clean bottom fade
//    indicating scrollability
//  - Expanded Surface: full mixer that grows dynamically as apps accumulate (all apps + inline EQ)
//  - Boost Mode (0-200% proportional scaling, 100% white midpoint line, amber boosted accents)
//  - Per-App Inline 3-Band Equalizer via right-click menu on speaker state (auto-closes on notch collapse)
//  - Dual-style Global Audio Live Activity (Compact notch-wrap & Expanded below-notch card)
//    with persistent Audio Mute & Mic Mute sitting beside the notch (never Boost).
//
//  Preferred Devices is intentionally excluded here and lives exclusively in Settings.
//

import AppKit
@_weakLinked import DroppyKit
import SwiftUI

// MARK: - Live Activity & Dual-Style Global Audio State HUD Views

/// Compact leading wing (matches persistent Live Activity leading wing size & metrics 1:1).
struct AudioHUDLeadingWing: View {
    let engine: DropletAudioEngine

    var body: some View {
        Image(systemName: engine.hudState.symbol)
            .font(.system(size: DroppyLiveActivityMetrics.iconSize, weight: .semibold))
            .foregroundStyle(engine.hudState.symbolColor)
            .contentTransition(.symbolEffect(.replace))
            .animation(DroppyAnimation.state, value: engine.hudState)
    }
}

/// Compact trailing wing (matches persistent Live Activity trailing wing size & metrics 1:1).
struct AudioHUDTrailingWing: View {
    let engine: DropletAudioEngine

    var body: some View {
        ZStack(alignment: .trailing) {
            Text(verbatim: engine.hudState.compactTrailingText)
                .id(engine.hudState.key)
                .font(.system(size: DroppyLiveActivityMetrics.labelFontSize, weight: .semibold))
                .foregroundStyle(engine.hudState.compactTrailingColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .transition(DroppyTransition.compactContent)
        }
        .animation(DroppyAnimation.state, value: engine.hudState)
    }
}

/// Unified expanded card sitting cleanly below the notch:
/// Left semantic glyph + right 2-line text (muted grey state on top, large bold white device name below).
struct AudioHUDExpandedCard: View {
    let engine: DropletAudioEngine

    var body: some View {
        let state = engine.hudState
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: state.symbol)
                .font(.system(size: 25, weight: .semibold))
                .foregroundStyle(state.symbolColor)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 34, height: 34, alignment: .center)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: state.expandedStateText)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(verbatim: state.expandedDeviceName)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .id(state.key)
            .transition(DroppyTransition.compactContent)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .animation(DroppyAnimation.state, value: engine.hudState)
    }
}

/// Droppy-style 16-segment volume HUD for the focused app, replacing the volume speaker glyph
/// with the focused app's icon on the left and supporting smooth 0–100% and 0–200% Boost scaling.
struct FocusedAppVolumeHUDSliderView: View {
    let engine: DropletAudioEngine
    @State private var dragGain: Double? = nil

    private let segmentCount = 16
    private let segmentGap: CGFloat = 2
    private let barHeight: CGFloat = 6

    var body: some View {
        if let state = engine.focusedAppHUDState {
            let displayedGain = dragGain ?? state.gain
            let isMuted = displayedGain <= 0.001
            let isBoostMode = state.isBoostMode
            let sliderFraction = DropletBoostScaler.sliderPosition(forGain: isMuted ? 0 : displayedGain, boostMode: isBoostMode)
            let isBoostedOver100 = isBoostMode && DropletBoostScaler.isBoosted(displayedGain) && !isMuted
            let standardFillFraction = isBoostedOver100 ? DropletBoostScaler.midpointPosition : sliderFraction
            let boostedHalfFraction = isBoostedOver100
                ? min(max((sliderFraction - DropletBoostScaler.midpointPosition) * 2.0, 0), 1)
                : 0
            let barAnimation: Animation? = {
                if dragGain != nil { return nil }
                switch engine.sliderBarAnimationSpeed {
                case .turtle: return .easeOut(duration: 0.20)
                case .human: return .easeOut(duration: 0.08)
                case .cheetah: return .easeOut(duration: 0.045)
                case .eagle: return nil
                }
            }()

            HStack(alignment: .center, spacing: 14) {
                Image(nsImage: state.appIcon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 26, height: 26)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .opacity(isMuted ? 0.55 : 1.0)
                    .overlay(alignment: .bottomTrailing) {
                        if isMuted {
                            Image(systemName: "speaker.slash.fill")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(AudioMixerPalette.muteRed)
                                .padding(2)
                                .background(Circle().fill(Color.black))
                                .offset(x: 3, y: 3)
                        }
                    }
                    .animation(DroppyAnimation.state, value: isMuted)

                GeometryReader { geo in
                    let totalWidth = max(geo.size.width, 1)
                    let midX = totalWidth * DropletBoostScaler.midpointPosition

                    ZStack(alignment: .leading) {
                        // Base segmented track + GPU-scaled fills masked to 16 Droppy-style capsule segments
                        ZStack(alignment: .leading) {
                            Rectangle()
                                .fill(Color.white.opacity(0.22))

                            // Subtle amber boost zone tint on the right half when Boost Mode is active
                            if isBoostMode {
                                Rectangle()
                                    .fill(AudioMixerPalette.boostAmber.opacity(0.22))
                                    .frame(width: totalWidth * 0.5)
                                    .offset(x: midX)
                            }

                            // Crisp white standard fill (0–100%)
                            Rectangle()
                                .fill(Color.white)
                                .scaleEffect(x: max(standardFillFraction, 0.0001), y: 1, anchor: .leading)
                                .opacity(standardFillFraction > 0.0005 ? 1 : 0)
                                .animation(barAnimation, value: standardFillFraction)
                                .animation(barAnimation, value: isBoostMode)

                            // Vibrant amber boosted fill (100–200%)
                            Rectangle()
                                .fill(AudioMixerPalette.boostAmber)
                                .frame(width: totalWidth * 0.5)
                                .scaleEffect(x: max(boostedHalfFraction, 0.0001), y: 1, anchor: .leading)
                                .offset(x: midX)
                                .opacity(isBoostedOver100 ? 1 : 0)
                                .animation(barAnimation, value: boostedHalfFraction)
                                .animation(barAnimation, value: isBoostedOver100)
                        }
                        .frame(height: barHeight)
                        .mask {
                            HStack(spacing: segmentGap) {
                                ForEach(0..<segmentCount, id: \.self) { _ in
                                    Rectangle().fill(Color.black)
                                }
                            }
                            .clipShape(Capsule(style: .continuous))
                        }

                        // Subtle 100% midpoint tick between segment 8 and segment 9 when Boost Mode is active
                        if isBoostMode {
                            Capsule(style: .continuous)
                                .fill(Color.white.opacity(0.92))
                                .frame(width: 1.5, height: barHeight + 4)
                                .offset(x: midX - 0.75)
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let raw = min(max(Double(value.location.x / totalWidth), 0), 1)
                                let snapped = raw < 0.015 ? 0 : (raw > 0.985 ? 1 : raw)
                                let nextGain = DropletBoostScaler.gain(forSliderPosition: snapped, boostMode: isBoostMode)
                                dragGain = nextGain
                                engine.previewAppVolume(pid: state.appPID, gain: nextGain)
                            }
                            .onEnded { value in
                                let raw = min(max(Double(value.location.x / totalWidth), 0), 1)
                                let snapped = raw < 0.015 ? 0 : (raw > 0.985 ? 1 : raw)
                                let finalGain = DropletBoostScaler.gain(forSliderPosition: snapped, boostMode: isBoostMode)
                                dragGain = nil
                                engine.setFocusedAppVolumeFromHUD(pid: state.appPID, gain: finalGain)
                            }
                    )
                }
                .frame(height: 24)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }
}

/// Compact strip fallback for the focused-app volume HUD request.
struct FocusedAppVolumeHUDCompactStrip: View {
    let engine: DropletAudioEngine

    var body: some View {
        if let state = engine.focusedAppHUDState {
            let percent = Int((min(max(state.gain, 0), DropletBoostScaler.boostMax) * 100).rounded())
            let color: Color = percent == 0
                ? AudioMixerPalette.muteRed
                : (percent > 100 ? AudioMixerPalette.boostAmber : .white)

            HStack(spacing: DroppyLiveActivityMetrics.contentSpacing) {
                Image(nsImage: state.appIcon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 15, height: 15)
                    .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                Spacer(minLength: 0)
                Text("\(percent)%")
                    .font(.system(size: DroppyLiveActivityMetrics.labelFontSize, weight: .semibold).monospacedDigit())
                    .foregroundStyle(color)
                    .lineLimit(1)
            }
        }
    }
}

/// Compact Live Activity leading wing: shows either a 1.6s transient Compact notification
/// (Muted, Unmuted, Boost On/Off, Global) or persistent Audio/Mic Mute at the exact same size.
struct AudioMuteLiveActivityLeading: View {
    let engine: DropletAudioEngine
    let context: CompactLiveActivityContext
    @Environment(\.dropletCompactPresentation) private var presentation

    var body: some View {
        let content = Group {
            if let transient = engine.transientCompactActivity {
                Image(systemName: transient.symbol)
                    .font(.system(size: DroppyLiveActivityMetrics.iconSize, weight: .semibold))
                    .foregroundStyle(transient.symbolColor)
                    .contentTransition(.symbolEffect(.replace))
            } else {
                HStack(spacing: 4) {
                    if engine.isGlobalMuted && engine.isMicMuted {
                        Image(systemName: "speaker.slash.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(AudioMixerPalette.muteRed)
                        Image(systemName: "mic.slash.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(AudioMixerPalette.muteRed)
                    } else if engine.isMicMuted {
                        Image(systemName: "mic.slash.fill")
                            .font(.system(size: DroppyLiveActivityMetrics.iconSize, weight: .semibold))
                            .foregroundStyle(AudioMixerPalette.muteRed)
                    } else {
                        Image(systemName: "speaker.slash.fill")
                            .font(.system(size: DroppyLiveActivityMetrics.iconSize, weight: .semibold))
                            .foregroundStyle(AudioMixerPalette.muteRed)
                    }
                }
            }
        }

        if presentation.pausesLiveContent {
            content
        } else {
            content
                .animation(DroppyAnimation.state, value: engine.transientCompactActivity)
                .animation(DroppyAnimation.state, value: engine.isGlobalMuted)
                .animation(DroppyAnimation.state, value: engine.isMicMuted)
        }
    }
}

/// Compact Live Activity trailing wing: morphs seamlessly between transient notifications and persistent "Muted".
struct AudioMuteLiveActivityTrailing: View {
    let engine: DropletAudioEngine
    let context: CompactLiveActivityContext
    @Environment(\.dropletCompactPresentation) private var presentation

    private var labelText: String {
        engine.transientCompactActivity?.compactTrailingText ?? "Muted"
    }

    private var labelColor: Color {
        engine.transientCompactActivity?.compactTrailingColor ?? AudioMixerPalette.muteRed
    }

    private var labelKey: String {
        // Keep identical key across transient "Muted" -> persistent "Muted" handoff for zero flicker
        if labelText == "Muted" {
            return "muted"
        }
        return engine.transientCompactActivity?.key ?? "muted"
    }

    var body: some View {
        let text = Text(verbatim: labelText)
            .font(.system(size: DroppyLiveActivityMetrics.labelFontSize, weight: .semibold))
            .foregroundStyle(labelColor)
            .lineLimit(1)
            .minimumScaleFactor(0.76)

        if presentation.pausesLiveContent {
            text
        } else {
            ZStack(alignment: .trailing) {
                text
                    .id(labelKey)
                    .transition(DroppyTransition.compactContent)
            }
            .animation(DroppyAnimation.state, value: labelKey)
        }
    }
}

/// Companion puck mark when riding beside another Droppy activity.
struct AudioMuteCompanionMark: View {
    let engine: DropletAudioEngine
    let context: CompactLiveActivityContext

    private var symbolName: String {
        if let transient = engine.transientCompactActivity { return transient.symbol }
        if engine.isGlobalMuted { return "speaker.slash.fill" }
        if engine.isMicMuted { return "mic.slash.fill" }
        return "speaker.slash.fill"
    }

    private var symbolColor: Color {
        engine.transientCompactActivity?.symbolColor ?? AudioMixerPalette.muteRed
    }

    var body: some View {
        let side = max(12, min(context.slotSize.width, context.slotSize.height))
        Image(systemName: symbolName)
            .font(.system(size: min(14, side * 0.65), weight: .semibold))
            .foregroundStyle(symbolColor)
            .frame(width: context.slotSize.width, height: context.slotSize.height)
    }
}

// MARK: - Shelf Widget & Control Center
// - Opened solo (`single`): Full notch-wrapped Expanded View (4 master buttons beside the notch)
// - Tall Control Center card (`split`, height >= 145pt): Full Expanded-style view with small buttons
//   floating in the bottom-right corner and a soft dark fade vignette around them
// - Small Shelf card (`split`, height < 145pt): Just the audio sliders (~2.5 items) with a clean
//   divider between system and app volumes and a bottom fade

struct AudioControlShelfWidget: View {
    let engine: DropletAudioEngine
    let layout: ShelfWidgetLayout
    let onOpenExpanded: () -> Void

    var body: some View {
        DropletWidgetComposition {
            AudioControlMixerContent(
                engine: engine,
                layout: layout,
                isPreview: layout.isPreview,
                controlsPlacement: .top
            )
        } split: {
            AudioControlSplitOrControlCenterView(
                engine: engine,
                layout: layout,
                onOpenExpanded: onOpenExpanded
            )
        }
        .textSelection(.disabled)
        .onAppear {
            if !layout.isPreview { engine.beginObservingNotchSurface() }
        }
        .onDisappear {
            if !layout.isPreview { engine.endObservingNotchSurface() }
        }
    }
}

private struct AudioControlSplitOrControlCenterView: View {
    let engine: DropletAudioEngine
    let layout: ShelfWidgetLayout
    let onOpenExpanded: () -> Void

    var body: some View {
        GeometryReader { geo in
            if geo.size.height >= 116 {
                // Control Center / Command Center card (2x4, 4x4, etc.):
                // full expanded-style mixer with small floating buttons at bottom-right + seamless alpha pocket fade
                AudioControlMixerContent(
                    engine: engine,
                    layout: layout,
                    isPreview: layout.isPreview,
                    controlsPlacement: .bottomRightFloating,
                    initialCommandCenterTab: .output
                )
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            } else {
                // Small / Shelf widget (<= 108pt): 2.5 audio sliders + hairline divider between system & app volumes
                AudioControlShelfSlidersContent(
                    engine: engine,
                    layout: layout,
                    maxViewportHeight: max(geo.size.height, 36),
                    onOpenExpanded: onOpenExpanded
                )
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct AudioControlShelfSlidersContent: View {
    let engine: DropletAudioEngine
    let layout: ShelfWidgetLayout
    let maxViewportHeight: CGFloat
    let onOpenExpanded: () -> Void

    private var devices: [DropletAudioDevice] {
        engine.displayedDevices(for: .output, isPreview: layout.isPreview)
    }

    private var activeUID: String {
        engine.displayedActiveUID(for: .output, isPreview: layout.isPreview)
    }

    private var activeApps: [DropletAudioApp] {
        engine.displayedApps(isPreview: layout.isPreview)
    }

    private var totalSliderCount: Int {
        devices.count + activeApps.count
    }

    /// 2.5 sliders: 2 full 36pt pills (72pt) + 2 gaps (14pt) + half of 3rd pill (18pt) = 104pt.
    private var shelfViewportHeight: CGFloat {
        min(maxViewportHeight, 104)
    }

    var body: some View {
        Group {
            if totalSliderCount == 0 {
                HStack(spacing: 8) {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.5))
                    Text("No active audio sliders")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                    Spacer()
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.08))
                )
            } else if totalSliderCount > 2 {
                ScrollView(.vertical, showsIndicators: false) {
                    slidersStack
                        .padding(.bottom, 16)
                }
                .frame(minHeight: shelfViewportHeight, maxHeight: shelfViewportHeight)
                .modifier(BottomScrollFadeModifier(fadeHeight: 28))
            } else {
                slidersStack
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .textSelection(.disabled)
        .background { NonIBeamCursorShield() }
    }

    private var slidersStack: some View {
        VStack(spacing: 7) {
            ForEach(devices) { device in
                DeviceVolumeSliderPill(
                    device: device,
                    isActive: device.uid == activeUID,
                    isGlobalMaster: device.uid == engine.resolvedGlobalMasterUID,
                    isGlobalMuted: engine.isGlobalMuted,
                    isBoostMode: engine.isBoostMode,
                    barAnimation: engine.sliderBarAnimationSpeed.barAnimation,
                    numericAnimation: engine.sliderBarAnimationSpeed.numericAnimation,
                    onSelect: { engine.selectOutputDevice(device.uid) },
                    onPreviewVolume: { engine.previewDeviceVolume(device.uid, isInput: false, to: $0) },
                    onSetVolume: { engine.setDeviceVolume(device.uid, isInput: false, to: $0) },
                    onSetGlobalMaster: { engine.setGlobalMaster(deviceUID: device.uid) },
                    onToggleMute: { engine.toggleDeviceMute(device.uid, isInput: false) },
                    equalizerMenuItems: { shelfEqualizerMenuItems },
                    onOpenExpanded: onOpenExpanded
                )
            }

            // Crisp horizontal divider between system output devices and app sliders in the shelf view
            if !devices.isEmpty && !activeApps.isEmpty {
                Rectangle()
                    .fill(Color.white.opacity(0.14))
                    .frame(height: 1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 1)
            }

            ForEach(activeApps) { app in
                AppVolumeSliderPill(
                    app: app,
                    indicator: engine.outputIndicator(for: app),
                    outputDevices: devices,
                    globalMasterName: engine.resolvedGlobalMasterName,
                    isGlobalMuted: engine.isGlobalMuted,
                    isBoostMode: engine.isBoostMode,
                    isSelectedForEQ: engine.selectedEQTarget == .app(app.id),
                    barAnimation: engine.sliderBarAnimationSpeed.barAnimation,
                    numericAnimation: engine.sliderBarAnimationSpeed.numericAnimation,
                    onPreviewVolume: { engine.previewAppVolume(pid: app.id, gain: $0) },
                    onSetVolume: { engine.setAppVolume(pid: app.id, gain: $0) },
                    onRouteToDevice: { engine.setAppRoute(pid: app.id, deviceUID: $0) },
                    onToggleMute: { engine.toggleAppMute(pid: app.id) },
                    onToggleEQ: {
                        if engine.selectedEQTarget == .app(app.id) {
                            engine.selectedEQTarget = nil
                        } else {
                            engine.selectedControlTab = .output
                            engine.selectedEQTarget = .app(app.id)
                            onOpenExpanded()
                        }
                    },
                    onResetEQ: { engine.resetAppEQ(pid: app.id) },
                    onOpenExpanded: onOpenExpanded
                )
            }
        }
    }

    private var shelfEqualizerMenuItems: [DropletLiquidMenuItem] {
        var items: [DropletLiquidMenuItem] = []
        let isMasterEQOpen = engine.selectedEQTarget == .master
        items.append(
            DropletLiquidMenuItem(
                title: isMasterEQOpen ? "Close Master Equalizer" : "Open Master Equalizer",
                systemImage: isMasterEQOpen ? "xmark.circle" : "slider.vertical.3",
                beginsGroup: true,
                action: {
                    if isMasterEQOpen {
                        engine.selectedEQTarget = nil
                    } else {
                        engine.selectedControlTab = .output
                        engine.selectedEQTarget = .master
                        onOpenExpanded()
                    }
                }
            )
        )
        if !engine.masterEQ.isFlat(for: engine.equalizerMode) {
            items.append(
                DropletLiquidMenuItem(
                    title: "Reset Master EQ to Flat",
                    systemImage: "arrow.counterclockwise",
                    action: { engine.resetMasterEQ() }
                )
            )
        }
        if case .app = engine.selectedEQTarget {
            items.append(
                DropletLiquidMenuItem(
                    title: "Close App Equalizer",
                    systemImage: "xmark.circle",
                    action: { engine.selectedEQTarget = nil }
                )
            )
        } else if activeApps.count == 1, let onlyApp = activeApps.first {
            items.append(
                DropletLiquidMenuItem(
                    title: "Open Equalizer (\(onlyApp.name))",
                    systemImage: "slider.vertical.3",
                    action: {
                        engine.selectedControlTab = .output
                        engine.selectedEQTarget = .app(onlyApp.id)
                        onOpenExpanded()
                    }
                )
            )
        } else if activeApps.count > 1 {
            items.append(
                DropletLiquidMenuItem(
                    title: "App Equalizer",
                    systemImage: "slider.vertical.3",
                    children: activeApps.map { app in
                        DropletLiquidMenuItem(
                            title: app.name,
                            systemImage: "slider.vertical.3",
                            action: {
                                engine.selectedControlTab = .output
                                engine.selectedEQTarget = .app(app.id)
                                onOpenExpanded()
                            }
                        )
                    }
                )
            )
        }
        return items
    }
}

// MARK: - Command Center Tile (Native 1.35.0)

struct AudioControlAppsTileView: View {
    let engine: DropletAudioEngine
    let context: DropletCommandCenterTileContext

    var body: some View {
        AudioControlMixerContent(
            engine: engine,
            layout: nil,
            isPreview: context.isPreview,
            controlsPlacement: .bottomRightFloating,
            lockedCommandCenterTab: .apps
        )
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: DroppyRadius.large, style: .continuous)
                .fill(Color.black.opacity(0.88))
        )
        .allowsHitTesting(!context.isEditing)
        .textSelection(.disabled)
    }
}

struct AudioControlCommandCenterTileView: View {
    let engine: DropletAudioEngine
    let context: DropletCommandCenterTileContext

    var body: some View {
        AudioControlMixerContent(
            engine: engine,
            layout: nil,
            isPreview: context.isPreview,
            controlsPlacement: .bottomRightFloating,
            initialCommandCenterTab: .output,
            showAppsTab: false
        )
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: DroppyRadius.large, style: .continuous)
                .fill(Color.black.opacity(0.88))
        )
        .allowsHitTesting(!context.isEditing)
        .textSelection(.disabled)
    }
}

struct AudioControlEqualizerTileView: View {
    let engine: DropletAudioEngine
    let context: DropletCommandCenterTileContext
    @State private var selectedTarget: DropletAudioEngine.EQTarget = .master

    private var activeApps: [DropletAudioApp] {
        engine.displayedApps(isPreview: context.isPreview)
    }

    private var resolvedTarget: DropletAudioEngine.EQTarget {
        if case .app(let pid) = selectedTarget, activeApps.contains(where: { $0.id == pid }) {
            return .app(pid)
        }
        return .master
    }

    private var targetTitle: String {
        if case .app(let pid) = resolvedTarget,
           let app = activeApps.first(where: { $0.id == pid }) {
            return app.name
        }
        return "Master EQ"
    }

    private var currentEQ: DropletThreeBandEQ {
        if case .app(let pid) = resolvedTarget,
           let app = activeApps.first(where: { $0.id == pid }) {
            return app.eq
        }
        return engine.masterEQ
    }

    private var targetMenuItems: [DropletLiquidMenuItem] {
        var items: [DropletLiquidMenuItem] = [
            DropletLiquidMenuItem(
                title: "Master EQ",
                systemImage: "speaker.wave.2.fill",
                isSelected: resolvedTarget == .master,
                action: { selectedTarget = .master }
            )
        ]
        if !activeApps.isEmpty {
            items.append(contentsOf: activeApps.enumerated().map { index, app in
                DropletLiquidMenuItem(
                    title: app.name,
                    systemImage: "app.fill",
                    isSelected: resolvedTarget == .app(app.id),
                    beginsGroup: index == 0,
                    action: { selectedTarget = .app(app.id) }
                )
            })
        }
        return items
    }

    private var activeOutputUID: String {
        engine.displayedActiveUID(for: .output, isPreview: context.isPreview)
    }

    private var activeDeviceAutoEQ: DropletAutoEQProfile? {
        engine.selectedAutoEQProfile(for: activeOutputUID)
    }

    private var isDeviceAutoEQOn: Bool {
        engine.isAutoEQEnabled(for: activeOutputUID)
    }

    private var presetMenuItems: [DropletLiquidMenuItem] {
        eqPresetMenuItems(
            engine: engine,
            currentEQ: currentEQ,
            activeOutputUID: activeOutputUID,
            onApplyPreset: { nextEQ in
                withAnimation(engine.sliderBarAnimationSpeed.eqAnimation) {
                    engine.applyEQ(nextEQ, to: resolvedTarget)
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                DroppyKitLiquidMenuButton(
                    title: targetTitle,
                    attachment: .bottomLeading,
                    items: { targetMenuItems }
                ) {
                    HStack(spacing: 5) {
                        Image(systemName: "slider.vertical.3")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(AudioMixerPalette.eqBlue)
                        Text(targetTitle)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(0.10))
                    )
                }

                DroppyKitLiquidMenuButton(
                    title: "Presets",
                    attachment: .bottomLeading,
                    items: { presetMenuItems }
                ) {
                    HStack(spacing: 4) {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.78))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(0.10))
                    )
                }
                .help("Apply saved EQ preset or AutoEQ profile")
                .accessibilityLabel("EQ Presets")

                Spacer(minLength: 4)

                Button {
                    withAnimation(DroppyAnimation.state) {
                        engine.toggleEQBypass()
                    }
                } label: {
                    Image(systemName: "power")
                }
                .buttonStyle(DroppyWashCircleButtonStyle(
                    diameter: 24,
                    tone: engine.isAnyEQEnabled ? .accent(AudioMixerPalette.eqBlue) : .neutral,
                    usesAdaptiveForegrounds: false
                ))
                .help(engine.isAnyEQEnabled ? "EQ & Presets On — Click to bypass" : "EQ & Presets Bypassed — Click to enable")
                .accessibilityLabel(engine.isAnyEQEnabled ? "EQ & Presets On" : "EQ & Presets Bypassed")

                if let autoEQ = activeDeviceAutoEQ {
                    Button {
                        withAnimation(DroppyAnimation.state) {
                            engine.toggleAutoEQ(forDeviceUID: activeOutputUID)
                        }
                    } label: {
                        Image(systemName: "headphones")
                    }
                    .buttonStyle(DroppyWashCircleButtonStyle(
                        diameter: 24,
                        tone: isDeviceAutoEQOn ? .accent(AudioMixerPalette.eqBlue) : .neutral,
                        usesAdaptiveForegrounds: false
                    ))
                    .help(isDeviceAutoEQOn ? "AutoEQ On: \(autoEQ.name)" : "AutoEQ Off: \(autoEQ.name)")
                    .accessibilityLabel("Toggle AutoEQ")
                }

                if !currentEQ.isFlat(for: engine.equalizerMode) {
                    Button {
                        withAnimation(engine.sliderBarAnimationSpeed.eqAnimation) {
                            if case .app(let pid) = resolvedTarget {
                                engine.resetAppEQ(pid: pid)
                            } else {
                                engine.resetMasterEQ()
                            }
                        }
                    } label: {
                        Text("Reset")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .buttonStyle(DroppyWashPillButtonStyle(
                        height: DroppyWashSize.row,
                        tone: .neutral,
                        usesAdaptiveForegrounds: false
                    ))
                }
            }

            InlineEqualizerView(
                engine: engine,
                mode: engine.equalizerMode,
                appearance: engine.equalizerAppearance,
                target: resolvedTarget,
                eq: currentEQ,
                isPreview: context.isPreview,
                onPreviewEQ: { nextEQ in
                    if case .app(let pid) = resolvedTarget {
                        engine.previewAppEQ(pid: pid, eq: nextEQ)
                    } else {
                        engine.previewMasterEQ(nextEQ)
                    }
                },
                onUpdateEQ: { nextEQ in
                    if case .app(let pid) = resolvedTarget {
                        engine.setAppEQ(pid: pid, eq: nextEQ)
                    } else {
                        engine.setMasterEQ(nextEQ)
                    }
                },
                onReset: {
                    if case .app(let pid) = resolvedTarget {
                        engine.resetAppEQ(pid: pid)
                    } else {
                        engine.resetMasterEQ()
                    }
                },
                onClose: {},
                fillsHeight: true
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: DroppyRadius.large, style: .continuous)
                .fill(Color.black.opacity(0.88))
        )
        .allowsHitTesting(!context.isEditing)
        .textSelection(.disabled)
    }
}

// MARK: - Expanded Surface (Full Auto-Growing Mixer & Inline 3-Band EQ)

struct AudioControlExpandedView: View {
    let engine: DropletAudioEngine
    let context: ExpandedSurfaceContext

    var body: some View {
        let layout = context.shelfWidgetLayout(usesAdaptiveForegrounds: false)
        ExpandedSurfaceBox(context: context) {
            AudioControlMixerContent(
                engine: engine,
                layout: layout,
                isPreview: context.isPreview,
                controlsPlacement: .top
            )
        }
        .textSelection(.disabled)
        .onAppear {
            if !context.isPreview { engine.beginObservingNotchSurface() }
        }
        .onDisappear {
            if !context.isPreview { engine.endObservingNotchSurface() }
        }
    }
}

// MARK: - Mode Switch Blur + Fade Transition (Matches Droppy Agents Droplet)

private struct AudioModeBlurFadeModifier: ViewModifier {
    let blur: CGFloat
    let opacity: Double
    let scale: CGFloat

    func body(content: Content) -> some View {
        content
            .blur(radius: blur)
            .scaleEffect(scale)
            .opacity(opacity)
    }
}

private extension AnyTransition {
    static var audioModeBlurFade: AnyTransition {
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let blurRadius: CGFloat = reduced ? 0 : 6
        let scaleValue: CGFloat = reduced ? 1.0 : 0.985
        return .asymmetric(
            insertion: .modifier(
                active: AudioModeBlurFadeModifier(blur: blurRadius, opacity: 0, scale: scaleValue),
                identity: AudioModeBlurFadeModifier(blur: 0, opacity: 1, scale: 1)
            )
            .animation(.spring(response: 0.28, dampingFraction: 0.86)),
            removal: .modifier(
                active: AudioModeBlurFadeModifier(blur: blurRadius, opacity: 0, scale: scaleValue),
                identity: AudioModeBlurFadeModifier(blur: 0, opacity: 1, scale: 1)
            )
            .animation(.easeOut(duration: 0.14))
        )
    }
}

@MainActor
private func eqPresetMenuItems(
    engine: DropletAudioEngine,
    currentEQ: DropletThreeBandEQ,
    activeOutputUID: String,
    onApplyPreset: @escaping (DropletThreeBandEQ) -> Void
) -> [DropletLiquidMenuItem] {
    var items: [DropletLiquidMenuItem] = DropletAudioEngine.EQPreset.allCases.map { preset in
        DropletLiquidMenuItem(
            title: preset.rawValue,
            systemImage: preset.symbolName,
            isSelected: currentEQ.isApproximatelyEqual(to: preset.eq, for: engine.equalizerMode),
            action: { onApplyPreset(preset.eq) }
        )
    }

    if !engine.customEQPresets.isEmpty {
        items.append(contentsOf: engine.customEQPresets.enumerated().map { idx, preset in
            DropletLiquidMenuItem(
                title: preset.name,
                systemImage: "bookmark.fill",
                isSelected: currentEQ.isApproximatelyEqual(to: preset.eq, for: engine.equalizerMode),
                beginsGroup: idx == 0,
                action: { onApplyPreset(preset.eq) }
            )
        })
    }

    let activeDeviceAutoEQ = engine.selectedAutoEQProfile(for: activeOutputUID)
    let isDeviceAutoEQOn = engine.isAutoEQEnabled(for: activeOutputUID)
    let savedAutoEQs = engine.autoEQCatalogService.savedProfiles.values
        .filter { $0.id != "__live_preview__" }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    if !savedAutoEQs.isEmpty && !activeOutputUID.isEmpty {
        items.append(contentsOf: savedAutoEQs.enumerated().map { idx, profile in
            DropletLiquidMenuItem(
                title: "AutoEQ: \(profile.name)",
                systemImage: "headphones",
                isSelected: isDeviceAutoEQOn && activeDeviceAutoEQ?.id == profile.id,
                beginsGroup: idx == 0,
                action: {
                    withAnimation(DroppyAnimation.state) {
                        engine.selectAutoEQProfile(profile, forDeviceUID: activeOutputUID)
                    }
                }
            )
        })
    }

    return items
}

// MARK: - Shared Mixer Content

private enum AudioMixerControlsPlacement {
    case top
    case bottomRightFloating
}

private enum CommandCenterTab: String, CaseIterable {
    case apps
    case output
    case source

    var title: String {
        switch self {
        case .apps: return "Apps"
        case .output: return "Output"
        case .source: return "Source"
        }
    }
}

private struct AudioControlMixerContent: View {
    let engine: DropletAudioEngine
    let layout: ShelfWidgetLayout?
    let isPreview: Bool
    var controlsPlacement: AudioMixerControlsPlacement = .top
    var lockedCommandCenterTab: CommandCenterTab? = nil
    var showAppsTab: Bool = true
    @State private var commandCenterTab: CommandCenterTab

    init(
        engine: DropletAudioEngine,
        layout: ShelfWidgetLayout?,
        isPreview: Bool,
        controlsPlacement: AudioMixerControlsPlacement = .top,
        lockedCommandCenterTab: CommandCenterTab? = nil,
        initialCommandCenterTab: CommandCenterTab = .apps,
        showAppsTab: Bool = true
    ) {
        self.engine = engine
        self.layout = layout
        self.isPreview = isPreview
        self.controlsPlacement = controlsPlacement
        self.lockedCommandCenterTab = lockedCommandCenterTab
        self.showAppsTab = showAppsTab
        _commandCenterTab = State(initialValue: lockedCommandCenterTab ?? initialCommandCenterTab)
    }

    private var activeCommandCenterTab: CommandCenterTab {
        lockedCommandCenterTab ?? commandCenterTab
    }

    private var visibleCommandCenterTabs: [CommandCenterTab] {
        showAppsTab ? CommandCenterTab.allCases : [.output, .source]
    }

    private var layoutMetrics: DroppyWidgetMetrics { layout?.metrics ?? .split }
    private var layoutIsSplit: Bool { layout?.isSplit ?? true }
    private var layoutIsWrapped: Bool { layout?.isWrapped ?? false }
    private var layoutNotchWrap: ShelfWidgetNotchWrap? { layout?.notchWrap }
    private var layoutUsesAdaptiveForegrounds: Bool { layout?.usesAdaptiveForegrounds ?? false }

    private var devices: [DropletAudioDevice] {
        engine.displayedDevices(for: engine.selectedControlTab, isPreview: isPreview)
    }

    private var activeUID: String {
        engine.displayedActiveUID(for: engine.selectedControlTab, isPreview: isPreview)
    }

    private var activeApps: [DropletAudioApp] {
        engine.displayedApps(isPreview: isPreview)
    }

    private var activeInputApps: [DropletInputApp] {
        engine.displayedInputApps(isPreview: isPreview)
    }

    private var controlDiameter: CGFloat {
        controlsPlacement == .bottomRightFloating
            ? layoutMetrics.listRowControlSize
            : layoutMetrics.headerControlSize
    }

    private var controlSpacing: CGFloat {
        if controlsPlacement == .bottomRightFloating {
            return 5
        }
        return layoutIsWrapped ? 4 : min(layoutMetrics.controlSpacing, 6)
    }

    var body: some View {
        Group {
            switch controlsPlacement {
            case .top:
                VStack(alignment: .leading, spacing: layoutMetrics.rowSpacing) {
                    topMasterControlBar
                    modeTransitionedBody
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)

            case .bottomRightFloating:
                // Background context menu catches right-clicks on empty space without stealing
                // per-app or per-device pill right-clicks inside the ScrollView.
                VStack(alignment: .leading, spacing: layoutMetrics.rowSpacing) {
                    commandCenterTopBar

                    ScrollView(.vertical, showsIndicators: false) {
                        commandCenterTabBody
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .contentShape(Rectangle())
                .dropletContextMenu("Audio Control") {
                    speakerContextMenuItems
                }
            }
        }
        .textSelection(.disabled)
        .background { NonIBeamCursorShield() }
    }

    private var commandCenterTopBar: some View {
        HStack(spacing: 5) {
            if lockedCommandCenterTab == .apps {
                HStack(spacing: 5) {
                    Image(systemName: "waveform")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                    Text("Apps")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                }
                .padding(.leading, 2)
            } else {
                HStack(spacing: DroppyWashChoiceButtonStyle.spacing) {
                    ForEach(visibleCommandCenterTabs, id: \.self) { tab in
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                commandCenterTab = tab
                                switch tab {
                                case .apps:
                                    break
                                case .output:
                                    engine.selectedControlTab = .output
                                case .source:
                                    engine.selectedControlTab = .input
                                }
                            }
                        } label: {
                            Image(systemName: {
                                switch tab {
                                case .apps: return "rectangle.stack.fill"
                                case .output: return "hifispeaker.fill"
                                case .source: return "waveform.and.mic"
                                }
                            }())
                        }
                        .buttonStyle(DroppyWashChoiceButtonStyle(
                            isSelected: activeCommandCenterTab == tab,
                            accent: AudioMixerPalette.eqBlue,
                            isIconOnly: true,
                            usesAdaptiveForegrounds: layoutUsesAdaptiveForegrounds
                        ))
                        .help(tab.title)
                        .accessibilityLabel(tab.title)
                    }
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 5) {
                if activeCommandCenterTab == .apps && engine.hasAppVolumeOrMuteOverrides {
                    Button {
                        withAnimation(DroppyAnimation.state) {
                            engine.resetAllAppVolumesAndMutes()
                        }
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .buttonStyle(DroppyWashCircleButtonStyle(
                        diameter: DroppyWashSize.row,
                        tone: .neutral,
                        usesAdaptiveForegrounds: layoutUsesAdaptiveForegrounds
                    ))
                    .transition(.scale.combined(with: .opacity))
                    .help("Reset all app volumes to 100% (Global)")
                    .accessibilityLabel("Reset all app volumes to 100%")
                }

                Button {
                    withAnimation(DroppyAnimation.state) {
                        engine.toggleGlobalMute()
                    }
                } label: {
                    Image(systemName: engine.isGlobalMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(DroppyWashCircleButtonStyle(
                    diameter: DroppyWashSize.row,
                    tone: engine.isGlobalMuted ? .accent(AudioMixerPalette.muteRed) : .neutral,
                    usesAdaptiveForegrounds: layoutUsesAdaptiveForegrounds
                ))
                .animation(DroppyAnimation.state, value: engine.isGlobalMuted)
                .help(engine.isGlobalMuted ? "Global Mute On — Click to unmute" : "Mute Global Output")
                .accessibilityLabel(engine.isGlobalMuted ? "Global Mute On" : "Mute Global Output")

                if lockedCommandCenterTab != .apps {
                    Button {
                        withAnimation(DroppyAnimation.state) {
                            engine.toggleMicMute()
                        }
                    } label: {
                        Image(systemName: engine.isMicMuted ? "mic.slash.fill" : "mic.fill")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(DroppyWashCircleButtonStyle(
                        diameter: DroppyWashSize.row,
                        tone: engine.isMicMuted ? .accent(AudioMixerPalette.muteRed) : .neutral,
                        usesAdaptiveForegrounds: layoutUsesAdaptiveForegrounds
                    ))
                    .animation(DroppyAnimation.state, value: engine.isMicMuted)
                    .help(engine.isMicMuted ? "Mic muted — Click to unmute" : "Mute Mic")
                    .accessibilityLabel(engine.isMicMuted ? "Mic muted" : "Mute Mic")
                }

                Button {
                    withAnimation(DroppyAnimation.state) {
                        engine.isBoostMode.toggle()
                    }
                } label: {
                    Image(systemName: "bolt.fill")
                }
                .buttonStyle(DroppyWashCircleButtonStyle(
                    diameter: DroppyWashSize.row,
                    tone: engine.isBoostMode ? .accent(AudioMixerPalette.boostAmber) : .neutral,
                    usesAdaptiveForegrounds: layoutUsesAdaptiveForegrounds
                ))
                .animation(DroppyAnimation.state, value: engine.isBoostMode)
                .help("Boost Mode (0–200%)")
                .accessibilityLabel("Boost Mode")
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var commandCenterTabBody: some View {
        ZStack(alignment: .top) {
            Group {
                switch activeCommandCenterTab {
                case .apps:
                    if activeApps.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "waveform")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white.opacity(0.45))
                            Text("No apps playing audio")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white.opacity(0.55))
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.white.opacity(0.08))
                        )
                    } else {
                        appRowsStack
                    }
                case .output:
                    deviceSelectorSection
                case .source:
                    VStack(alignment: .leading, spacing: layoutMetrics.rowSpacing) {
                        deviceSelectorSection
                        inputAppsSection
                    }
                }
            }
            .id(activeCommandCenterTab)
            .transition(.audioModeBlurFade)
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: activeCommandCenterTab)
    }

    private var modeTransitionedBody: some View {
        ZStack(alignment: .top) {
            VStack(alignment: .leading, spacing: layoutMetrics.rowSpacing) {
                deviceSelectorSection
                if engine.selectedControlTab == .output {
                    appsSliderSection
                } else {
                    inputAppsSection
                }
            }
            .id(engine.selectedControlTab)
            .transition(.audioModeBlurFade)
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: engine.selectedControlTab)
    }

    // MARK: 1. Top Master Control Bar (Pushed Up Beside the Notch When Wrapped)

    private var topMasterControlBar: some View {
        Group {
            if let wrap = layoutNotchWrap {
                ShelfWidgetNotchWrapRow(wrap) {
                    leftMasterControls
                } trailing: {
                    rightMasterControls
                }
            } else {
                HStack(spacing: controlSpacing) {
                    leftMasterControls
                    Spacer(minLength: 6)
                    rightMasterControls
                }
                .frame(height: layoutMetrics.headerHeight)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .preference(key: ShelfWidgetHeaderPresenceKey.self, value: true)
    }

    private var leftMasterControls: some View {
        HStack(spacing: controlSpacing) {
            Button {
                if engine.selectedControlTab == .output && engine.isGlobalMuted {
                    withAnimation(DroppyAnimation.state) {
                        engine.toggleGlobalMute()
                    }
                } else {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                        engine.selectedControlTab = .output
                    }
                }
            } label: {
                Image(systemName: engine.isGlobalMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(DroppyWashCircleButtonStyle(
                diameter: controlDiameter,
                tone: engine.isGlobalMuted
                    ? .accent(AudioMixerPalette.muteRed)
                    : (engine.selectedControlTab == .output ? .accent(.white.opacity(0.85)) : .neutral),
                usesAdaptiveForegrounds: layoutUsesAdaptiveForegrounds
            ))
            .animation(DroppyAnimation.state, value: engine.isGlobalMuted)
            .animation(DroppyAnimation.state, value: engine.selectedControlTab)
            .dropletContextMenu("Output") {
                speakerContextMenuItems
            }
            .help(engine.isGlobalMuted ? "Global Mute On — Click to unmute" : "Output devices (right-click for mute & custom EQ)")
            .accessibilityLabel(engine.isGlobalMuted ? "Global Mute On" : "Output devices")

            Button {
                if engine.selectedControlTab == .input && engine.isMicMuted {
                    withAnimation(DroppyAnimation.state) {
                        engine.toggleMicMute()
                    }
                } else {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                        engine.selectedControlTab = .input
                    }
                }
            } label: {
                Image(systemName: engine.isMicMuted ? "mic.slash.fill" : "mic.fill")
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(DroppyWashCircleButtonStyle(
                diameter: controlDiameter,
                tone: engine.isMicMuted
                    ? .accent(AudioMixerPalette.muteRed)
                    : (engine.selectedControlTab == .input ? .accent(.white.opacity(0.85)) : .neutral),
                usesAdaptiveForegrounds: layoutUsesAdaptiveForegrounds
            ))
            .animation(DroppyAnimation.state, value: engine.isMicMuted)
            .animation(DroppyAnimation.state, value: engine.selectedControlTab)
            .dropletContextMenu("Mic") {
                [
                    DropletLiquidMenuItem(
                        title: engine.isMicMuted ? "Unmute Mic" : "Mute Mic",
                        systemImage: engine.isMicMuted ? "mic.fill" : "mic.slash.fill",
                        action: {
                            withAnimation(DroppyAnimation.state) {
                                engine.toggleMicMute()
                            }
                        }
                    )
                ]
            }
            .help(engine.isMicMuted ? "Mic muted — Click to unmute" : "Mic inputs (right-click to mute)")
            .accessibilityLabel(engine.isMicMuted ? "Mic muted" : "Mic inputs")
        }
    }

    private var speakerContextMenuItems: [DropletLiquidMenuItem] {
        var items: [DropletLiquidMenuItem] = [
            DropletLiquidMenuItem(
                title: engine.isGlobalMuted ? "Unmute Global Output" : "Mute Global Output",
                systemImage: engine.isGlobalMuted ? "speaker.wave.2.fill" : "speaker.slash.fill",
                action: { engine.toggleGlobalMute() }
            )
        ]
        items.append(contentsOf: speakerEqualizerMenuItems)
        return items
    }

    private var speakerEqualizerMenuItems: [DropletLiquidMenuItem] {
        var items: [DropletLiquidMenuItem] = []
        let isMasterEQOpen = engine.selectedEQTarget == .master

        if lockedCommandCenterTab != .apps {
            items.append(
                DropletLiquidMenuItem(
                    title: isMasterEQOpen ? "Close Master Equalizer" : "Open Master Equalizer",
                    systemImage: isMasterEQOpen ? "xmark.circle" : "slider.vertical.3",
                    beginsGroup: true,
                    action: {
                        withAnimation(DroppyAnimation.state) {
                            if isMasterEQOpen {
                                engine.selectedEQTarget = nil
                            } else {
                                engine.selectedControlTab = .output
                                engine.selectedEQTarget = .master
                                if controlsPlacement == .bottomRightFloating {
                                    commandCenterTab = .output
                                }
                            }
                        }
                    }
                )
            )

            if !engine.masterEQ.isFlat(for: engine.equalizerMode) {
                items.append(
                    DropletLiquidMenuItem(
                        title: "Reset Master EQ to Flat",
                        systemImage: "arrow.counterclockwise",
                        action: {
                            withAnimation(engine.sliderBarAnimationSpeed.eqAnimation) {
                                engine.resetMasterEQ()
                            }
                        }
                    )
                )
            }
        }

        if showAppsTab {
            if case .app = engine.selectedEQTarget {
                items.append(
                    DropletLiquidMenuItem(
                        title: "Close App Equalizer",
                        systemImage: "xmark.circle",
                        action: {
                            withAnimation(DroppyAnimation.state) {
                                engine.selectedEQTarget = nil
                            }
                        }
                    )
                )
            } else if activeApps.count == 1, let onlyApp = activeApps.first {
                items.append(
                    DropletLiquidMenuItem(
                        title: "Open Equalizer (\(onlyApp.name))",
                        systemImage: "slider.vertical.3",
                        action: {
                            if engine.selectedEQTarget == .app(onlyApp.id) {
                                engine.selectedEQTarget = nil
                            } else {
                                engine.selectedControlTab = .output
                                engine.selectedEQTarget = .app(onlyApp.id)
                                if controlsPlacement == .bottomRightFloating {
                                    commandCenterTab = .apps
                                }
                            }
                        }
                    )
                )
            } else if activeApps.count > 1 {
                items.append(
                    DropletLiquidMenuItem(
                        title: "App Equalizer",
                        systemImage: "slider.vertical.3",
                        children: activeApps.map { app in
                            DropletLiquidMenuItem(
                                title: app.name,
                                systemImage: "slider.vertical.3",
                                isSelected: engine.selectedEQTarget == .app(app.id),
                                action: {
                                    withAnimation(DroppyAnimation.state) {
                                        engine.selectedControlTab = .output
                                        engine.selectedEQTarget = .app(app.id)
                                        if controlsPlacement == .bottomRightFloating {
                                            commandCenterTab = .apps
                                        }
                                    }
                                }
                            )
                        }
                    )
                )
            }
        }
        return items
    }

    private var rightMasterControls: some View {
        HStack(spacing: controlSpacing) {
            // In Command Center, Droppy owns tile right-click for its resize/remove menu,
            // so expose Master & App Equalizer via a compact left-click Liquid Menu button here.
            if controlsPlacement == .bottomRightFloating {
                DroppyKitLiquidMenuButton(
                    title: "Equalizer",
                    attachment: .topTrailing,
                    items: { speakerEqualizerMenuItems }
                ) {
                    Image(systemName: "slider.vertical.3")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(
                            engine.selectedEQTarget != nil
                                ? Color.white
                                : Color.white.opacity(0.86)
                        )
                        .frame(width: controlDiameter, height: controlDiameter)
                        .background(
                            Circle()
                                .fill(
                                    engine.selectedEQTarget != nil
                                        ? AudioMixerPalette.eqBlue
                                        : Color.white.opacity(0.14)
                                )
                        )
                        .contentShape(Circle())
                }
                .animation(DroppyAnimation.state, value: engine.selectedEQTarget != nil)
                .help("Open Master or App Equalizer")
                .accessibilityLabel("Equalizer")
            }

            Button {
                withAnimation(DroppyAnimation.state) {
                    engine.isBoostMode.toggle()
                }
            } label: {
                Image(systemName: "bolt.fill")
            }
            .buttonStyle(DroppyWashCircleButtonStyle(
                diameter: controlDiameter,
                tone: engine.isBoostMode ? .accent(AudioMixerPalette.boostAmber) : .neutral,
                usesAdaptiveForegrounds: layoutUsesAdaptiveForegrounds
            ))
            .animation(DroppyAnimation.state, value: engine.isBoostMode)
            .help("Boost Mode (0–200%)")
            .accessibilityLabel("Boost Mode")
        }
    }

    // MARK: 2. Output / Input Device Selector Pills

    private var deviceSelectorSection: some View {
        let needsDeviceScroll = controlsPlacement != .bottomRightFloating && devices.count > 4
        let deviceList = VStack(spacing: 6) {
            if devices.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: engine.selectedControlTab == .output ? "speaker.slash.fill" : "mic.slash.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.45))
                    Text(engine.selectedControlTab == .output ? "No output devices found" : "No input devices found")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                    Spacer()
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.08))
                )
            } else {
                ForEach(devices) { device in
                    let isActiveDevice = device.uid == activeUID
                    let isMasterEQExpanded = !device.isInput
                        && isActiveDevice
                        && engine.selectedEQTarget == .master

                    VStack(spacing: 7) {
                        DeviceVolumeSliderPill(
                            device: device,
                            isActive: isActiveDevice,
                            isGlobalMaster: !device.isInput && device.uid == engine.resolvedGlobalMasterUID,
                            isGlobalMuted: device.isInput ? engine.isMicMuted : engine.isGlobalMuted,
                            isBoostMode: engine.isBoostMode && !device.isInput,
                            isSelectedForEQ: isMasterEQExpanded,
                            barAnimation: engine.sliderBarAnimationSpeed.barAnimation,
                            numericAnimation: engine.sliderBarAnimationSpeed.numericAnimation,
                            onSelect: {
                                if device.isInput {
                                    engine.selectInputDevice(device.uid)
                                } else {
                                    engine.selectOutputDevice(device.uid)
                                }
                            },
                            onPreviewVolume: { nextGain in
                                engine.previewDeviceVolume(device.uid, isInput: device.isInput, to: nextGain)
                            },
                            onSetVolume: { nextGain in
                                engine.setDeviceVolume(device.uid, isInput: device.isInput, to: nextGain)
                            },
                            onSetGlobalMaster: {
                                engine.setGlobalMaster(deviceUID: device.uid)
                            },
                            onToggleMute: {
                                engine.toggleDeviceMute(device.uid, isInput: device.isInput)
                            },
                            onToggleEQ: device.isInput ? nil : {
                                withAnimation(DroppyAnimation.state) {
                                    if engine.selectedEQTarget == .master {
                                        engine.selectedEQTarget = nil
                                    } else {
                                        engine.selectedControlTab = .output
                                        engine.selectedEQTarget = .master
                                    }
                                }
                            },
                            equalizerMenuItems: { device.isInput ? [] : speakerEqualizerMenuItems }
                        )

                        if isMasterEQExpanded {
                            InlineEqualizerView(
                                engine: engine,
                                mode: engine.equalizerMode,
                                appearance: engine.equalizerAppearance,
                                target: .master,
                                eq: engine.masterEQ,
                                isPreview: isPreview,
                                onPreviewEQ: { nextEQ in
                                    engine.previewMasterEQ(nextEQ)
                                },
                                onUpdateEQ: { nextEQ in
                                    engine.setMasterEQ(nextEQ)
                                },
                                onReset: {
                                    engine.resetMasterEQ()
                                },
                                onClose: {
                                    withAnimation(DroppyAnimation.state) {
                                        engine.selectedEQTarget = nil
                                    }
                                }
                            )
                        }
                    }
                }
            }
        }

        return Group {
            if needsDeviceScroll && engine.selectedEQTarget != .master {
                let cap: CGFloat = layoutIsSplit ? 54 : 96
                ScrollView(.vertical, showsIndicators: false) {
                    deviceList
                        .padding(.bottom, 12)
                }
                .frame(maxHeight: cap)
                .modifier(BottomScrollFadeModifier(fadeHeight: 20))
            } else {
                deviceList
            }
        }
    }

    // MARK: 3. Apps Slider Section (2.5-Item Pure Fade on Shelf / Full Dynamic Growth in Expanded)

    private var hasExpandedAppEQ: Bool {
        guard case .app(let eqID) = engine.selectedEQTarget else { return false }
        return activeApps.contains(where: { $0.id == eqID })
    }

    private var hasExpandedMasterEQ: Bool {
        engine.selectedControlTab == .output && engine.selectedEQTarget == .master && !devices.isEmpty
    }

    private var appsNeedsScroll: Bool {
        if controlsPlacement == .bottomRightFloating {
            return false // Control Center uses a single outer ScrollView
        }
        return activeApps.count > ((hasExpandedAppEQ || hasExpandedMasterEQ) ? 3 : 5)
    }

    private var appsViewportHeight: CGFloat {
        // Expanded view grows up to 5 full apps (~210pt), or 3 apps + full 1:1 EQ card (~320pt), then scrolls smoothly
        if hasExpandedAppEQ { return 320 }
        if hasExpandedMasterEQ { return 140 }
        return 210
    }

    private var appsSliderSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Apps Slider")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
                .padding(.leading, 4)

            Group {
                if activeApps.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "waveform")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.45))
                        Text("No apps playing audio")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                } else if appsNeedsScroll {
                    ScrollView(.vertical, showsIndicators: false) {
                        appRowsStack
                            .padding(.bottom, 16)
                    }
                    .frame(minHeight: appsViewportHeight, maxHeight: appsViewportHeight)
                    .modifier(BottomScrollFadeModifier(fadeHeight: 28))
                } else {
                    appRowsStack
                }
            }
            .padding(7)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white.opacity(0.06))
            )
        }
    }

    // MARK: 3b. Per-App Microphone Input Section (Mic Tab)

    private var inputAppsNeedsScroll: Bool {
        if controlsPlacement == .bottomRightFloating {
            return false
        }
        return activeInputApps.count > 5
    }

    private var inputAppsViewportHeight: CGFloat {
        210
    }

    private var inputAppsSection: some View {
        let availableInputs = engine.displayedDevices(for: .input, isPreview: isPreview)

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("App Inputs")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.leading, 4)

                Spacer(minLength: 4)

                if !isPreview && !availableInputs.isEmpty {
                    DroppyKitLiquidMenuButton(
                        title: "Assign mic to app",
                        attachment: .topTrailing,
                        items: {
                            let assignable = engine.assignableRunningAppsForInput()
                            if assignable.isEmpty {
                                return [
                                    DropletLiquidMenuItem(
                                        title: "All running apps listed",
                                        systemImage: "checkmark.circle",
                                        isEnabled: false
                                    )
                                ]
                            }
                            let preferredMicUID = engine.activeInputUID.isEmpty
                                ? availableInputs.first?.uid
                                : engine.activeInputUID
                            return assignable.map { candidate in
                                DropletLiquidMenuItem(
                                    title: candidate.name,
                                    systemImage: "mic.fill",
                                    action: {
                                        engine.setAppInputRoute(
                                            persistenceID: candidate.persistenceID,
                                            appName: candidate.name,
                                            deviceUID: preferredMicUID
                                        )
                                    }
                                )
                            }
                        }
                    ) {
                        HStack(spacing: 3) {
                            Image(systemName: "plus")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("App")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(.white.opacity(0.72))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.white.opacity(0.10))
                        )
                    }
                    .help("Assign a microphone to any running app")
                }
            }

            Group {
                if activeInputApps.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.45))
                        Text("No active apps — use + App to assign")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                } else if inputAppsNeedsScroll {
                    ScrollView(.vertical, showsIndicators: false) {
                        inputAppRowsStack(availableInputs: availableInputs)
                            .padding(.bottom, 16)
                    }
                    .frame(minHeight: inputAppsViewportHeight, maxHeight: inputAppsViewportHeight)
                    .modifier(BottomScrollFadeModifier(fadeHeight: 28))
                } else {
                    inputAppRowsStack(availableInputs: availableInputs)
                }
            }
            .padding(7)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white.opacity(0.06))
            )
        }
    }

    private func inputAppRowsStack(availableInputs: [DropletAudioDevice]) -> some View {
        let defaultMicName = engine.inputDeviceDisplayName(
            for: engine.displayedActiveUID(for: .input, isPreview: isPreview)
        )
        return VStack(spacing: 7) {
            ForEach(activeInputApps) { app in
                AppInputRoutePill(
                    app: app,
                    indicator: engine.inputIndicator(for: app),
                    assignedDeviceLabel: app.assignedInputUID == nil
                        ? "Default"
                        : engine.inputDeviceDisplayName(for: app.assignedInputUID),
                    inputDevices: availableInputs,
                    defaultMicName: defaultMicName,
                    onAssignInput: { deviceUID in
                        engine.setAppInputRoute(
                            persistenceID: app.persistenceID,
                            appName: app.name,
                            deviceUID: deviceUID
                        )
                    }
                )
            }
        }
    }

    private var appRowsStack: some View {
        let outputDevicesList = engine.displayedDevices(for: .output, isPreview: isPreview)
        let masterName = engine.resolvedGlobalMasterName
        return VStack(spacing: 7) {
            ForEach(activeApps) { app in
                let isSelectedEQ = engine.selectedEQTarget == .app(app.id)
                VStack(spacing: 7) {
                    AppVolumeSliderPill(
                        app: app,
                        indicator: engine.outputIndicator(for: app),
                        outputDevices: outputDevicesList,
                        globalMasterName: masterName,
                        isGlobalMuted: engine.isGlobalMuted,
                        isBoostMode: engine.isBoostMode,
                        isSelectedForEQ: isSelectedEQ,
                        barAnimation: engine.sliderBarAnimationSpeed.barAnimation,
                        numericAnimation: engine.sliderBarAnimationSpeed.numericAnimation,
                        onPreviewVolume: { nextGain in
                            engine.previewAppVolume(pid: app.id, gain: nextGain)
                        },
                        onSetVolume: { nextGain in
                            engine.setAppVolume(pid: app.id, gain: nextGain)
                        },
                        onRouteToDevice: { deviceUID in
                            engine.setAppRoute(pid: app.id, deviceUID: deviceUID)
                        },
                        onToggleMute: {
                            engine.toggleAppMute(pid: app.id)
                        },
                        onToggleEQ: {
                            withAnimation(DroppyAnimation.state) {
                                if engine.selectedEQTarget == .app(app.id) {
                                    engine.selectedEQTarget = nil
                                } else {
                                    engine.selectedEQTarget = .app(app.id)
                                }
                            }
                        },
                        onResetEQ: {
                            engine.resetAppEQ(pid: app.id)
                        }
                    )

                    if isSelectedEQ {
                        InlineEqualizerView(
                            engine: engine,
                            mode: engine.equalizerMode,
                            appearance: engine.equalizerAppearance,
                            target: .app(app.id),
                            eq: app.eq,
                            isPreview: isPreview,
                            onPreviewEQ: { nextEQ in
                                engine.previewAppEQ(pid: app.id, eq: nextEQ)
                            },
                            onUpdateEQ: { nextEQ in
                                engine.setAppEQ(pid: app.id, eq: nextEQ)
                            },
                            onReset: {
                                engine.resetAppEQ(pid: app.id)
                            },
                            onClose: {
                                withAnimation(DroppyAnimation.state) {
                                    engine.selectedEQTarget = nil
                                }
                            }
                        )
                    }
                }
            }
        }
    }
}

// MARK: - Clean Bottom Fade Mask (~2.5-Item Scroll Hint, No Blur)

private struct BottomScrollFadeModifier: ViewModifier {
    let fadeHeight: CGFloat

    func body(content: Content) -> some View {
        content
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0.0),
                            .init(color: .black.opacity(0.45), location: 0.55),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: fadeHeight)
                }
            }
    }
}

// MARK: - Output / Input Device Pill Slider

private struct DeviceVolumeSliderPill: View {
    let device: DropletAudioDevice
    let isActive: Bool
    let isGlobalMaster: Bool
    let isGlobalMuted: Bool
    let isBoostMode: Bool
    var isSelectedForEQ: Bool = false
    let barAnimation: Animation?
    let numericAnimation: Animation?
    let onSelect: () -> Void
    let onPreviewVolume: (Double) -> Void
    let onSetVolume: (Double) -> Void
    let onSetGlobalMaster: () -> Void
    let onToggleMute: () -> Void
    var onToggleEQ: (() -> Void)? = nil
    var equalizerMenuItems: () -> [DropletLiquidMenuItem] = { [] }
    var onOpenExpanded: (() -> Void)? = nil

    @Environment(\.dropletWidgetLayout) private var widgetLayout
    @State private var dragVolume: Double? = nil

    private struct TransitionKey: Equatable {
        let isBoostMode: Bool
        let isEffectivelyMuted: Bool
        let isActive: Bool
        let isBoostedOver100: Bool
        let isSelectedForEQ: Bool
    }

    private var displayedVolume: Double {
        dragVolume ?? device.volume
    }

    private var isEffectivelyMuted: Bool {
        if let dragVolume {
            return dragVolume <= 0.001
        }
        return device.isMuted || (isGlobalMuted && (isActive || isGlobalMaster))
    }

    private var sliderFraction: Double {
        DropletBoostScaler.sliderPosition(forGain: isEffectivelyMuted ? 0 : displayedVolume, boostMode: isBoostMode)
    }

    private var isBoostedOver100: Bool {
        isBoostMode && DropletBoostScaler.isBoosted(displayedVolume) && !isEffectivelyMuted
    }

    private var displayedPercentage: Int {
        isEffectivelyMuted ? 0 : Int((min(max(displayedVolume, 0), DropletBoostScaler.boostMax) * 100).rounded())
    }

    private var transitionKey: TransitionKey {
        TransitionKey(
            isBoostMode: isBoostMode,
            isEffectivelyMuted: isEffectivelyMuted,
            isActive: isActive,
            isBoostedOver100: isBoostedOver100,
            isSelectedForEQ: isSelectedForEQ
        )
    }

    private var trackBackgroundColor: Color {
        if isEffectivelyMuted {
            return Color.white.opacity(0.08)
        }
        if isBoostedOver100 {
            return AudioMixerPalette.boostDarkTrack
        }
        if isActive {
            return Color.white.opacity(0.28)
        }
        return Color.white.opacity(0.11)
    }

    var body: some View {
        GeometryReader { geo in
            let totalWidth = max(geo.size.width, 1)
            let midX = totalWidth * DropletBoostScaler.midpointPosition
            let standardFillFraction = isBoostedOver100 ? DropletBoostScaler.midpointPosition : sliderFraction
            let boostedHalfFraction = isBoostedOver100
                ? min(max((sliderFraction - DropletBoostScaler.midpointPosition) * 2.0, 0), 1)
                : 0
            let excludedFrames: [CGRect] = (isSelectedForEQ && onToggleEQ != nil)
                ? [CGRect(x: max(0, totalWidth - 34), y: 4, width: 29, height: 28)]
                : []

            ZStack(alignment: .leading) {
                // Layer 1: Pure display visuals (non-interactive so text & scaled bars never steal clicks or cursors)
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(trackBackgroundColor)
                        .animation(DroppyAnimation.state, value: transitionKey)

                    // GPU-accelerated scaleEffect fill smoothly glides according to selected bar animation speed
                    Rectangle()
                        .fill(isActive ? Color.white : Color.white.opacity(isBoostedOver100 ? 0.32 : 0.26))
                        .scaleEffect(x: max(standardFillFraction, 0.0001), y: 1, anchor: .leading)
                        .opacity(standardFillFraction > 0.0005 ? 1 : 0)
                        .animation(barAnimation, value: standardFillFraction)
                        .animation(barAnimation, value: transitionKey)

                    Rectangle()
                        .fill(AudioMixerPalette.boostAmberFill)
                        .frame(width: totalWidth * 0.5)
                        .scaleEffect(x: max(boostedHalfFraction, 0.0001), y: 1, anchor: .leading)
                        .offset(x: midX)
                        .opacity(isBoostedOver100 ? 1 : 0)
                        .animation(barAnimation, value: boostedHalfFraction)
                        .animation(barAnimation, value: isBoostedOver100)

                    // Crisp vertical white 100% reference midpoint line fades smoothly in/out on Boost & Mute transitions
                    Rectangle()
                        .fill(Color.white)
                        .frame(width: 1.5, height: geo.size.height)
                        .offset(x: midX - 0.75)
                        .opacity(isBoostMode ? (isEffectivelyMuted ? 0.30 : 0.92) : 0)
                        .animation(barAnimation, value: transitionKey)

                    // Split-contrast masked labels move in lockstep on the GPU with the white active fill
                    if isActive {
                        deviceRowForeground(isDarkInk: false)
                            .overlay(alignment: .leading) {
                                deviceRowForeground(isDarkInk: true)
                                    .mask(alignment: .leading) {
                                        Rectangle()
                                            .scaleEffect(x: max(standardFillFraction, 0.0001), y: 1, anchor: .leading)
                                            .opacity(standardFillFraction > 0.0005 ? 1 : 0)
                                            .animation(barAnimation, value: standardFillFraction)
                                    }
                            }
                    } else {
                        deviceRowForeground(isDarkInk: false)
                    }
                }
                .allowsHitTesting(false)

                // Layer 2: Full-capsule AppKit click/drag & cursor surface (zero I-beam leakage, first-click active)
                PillSliderInteractionView(
                    isInteractive: widgetLayout?.isInteractive ?? true,
                    clickSelectsWhenInactive: !isActive,
                    excludedButtonFrames: excludedFrames,
                    onPreviewRatio: { ratio in
                        let nextGain = DropletBoostScaler.gain(forSliderPosition: ratio, boostMode: isBoostMode)
                        dragVolume = nextGain
                        onPreviewVolume(nextGain)
                    },
                    onCommitRatio: { ratio in
                        let finalGain = DropletBoostScaler.gain(forSliderPosition: ratio, boostMode: isBoostMode)
                        onSetVolume(finalGain)
                        dragVolume = nil
                    },
                    onClickInactive: {
                        onSelect()
                    },
                    enableDoubleClick: true,
                    onDoubleClick: {
                        onToggleMute()
                    }
                )

                // Layer 3: Compact interactive EQ close button when Master EQ is expanded
                if isSelectedForEQ, let onToggleEQ {
                    HStack {
                        Spacer(minLength: 0)
                        Button(action: onToggleEQ) {
                            Image(systemName: "slider.vertical.3")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 26, height: 26)
                                .background(
                                    Circle()
                                        .fill(AudioMixerPalette.eqBlue)
                                )
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 5)
                        .help("Close Master Equalizer")
                        .accessibilityLabel("Close Master Equalizer")
                    }
                }
            }
            .clipShape(Capsule(style: .continuous))
            .contentShape(Capsule(style: .continuous))
        }
        .frame(height: 36)
        .textSelection(.disabled)
        .dropletContextMenu(device.name) {
            contextMenuItems
        }
    }

    private func deviceRowForeground(isDarkInk: Bool) -> some View {
        let fg: Color = isDarkInk
            ? Color.black.opacity(0.90)
            : Color.white.opacity(isEffectivelyMuted ? 0.56 : 0.94)
        let hasCloseButton = isSelectedForEQ && onToggleEQ != nil
        return HStack(spacing: 8) {
            Image(systemName: isEffectivelyMuted ? (device.isInput ? "mic.slash.fill" : "speaker.slash.fill") : device.symbolName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isEffectivelyMuted && !isDarkInk ? AudioMixerPalette.muteRed : fg)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 18)

            Text(device.name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(fg)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                trailingAccessory(isDarkInk: isDarkInk)

                if hasCloseButton {
                    // Reserve exact room for the interactive EQ close button rendered in Layer 3
                    Color.clear
                        .frame(width: 26, height: 26)
                }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, hasCloseButton ? 5 : 12)
    }

    @ViewBuilder
    private func trailingAccessory(isDarkInk: Bool) -> some View {
        if isActive {
            HStack(spacing: 5) {
                if isEffectivelyMuted {
                    Text("Muted")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(isDarkInk ? Color.black.opacity(0.85) : AudioMixerPalette.muteRed)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .transition(DroppyTransition.element)
                } else {
                    Text("\(displayedPercentage)%")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(
                            isBoostedOver100
                                ? AudioMixerPalette.boostAmberText
                                : (isDarkInk ? Color.black.opacity(0.88) : Color.white.opacity(0.92))
                        )
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .contentTransition(numericAnimation != nil ? .numericText(value: Double(displayedPercentage)) : .identity)
                        .animation(numericAnimation, value: displayedPercentage)
                }
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isDarkInk ? Color.black.opacity(0.88) : Color.white.opacity(0.92))
            }
        } else {
            Text("\(displayedPercentage)%")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(
                    isEffectivelyMuted
                        ? AudioMixerPalette.muteRed.opacity(0.85)
                        : (isBoostedOver100 ? AudioMixerPalette.boostAmberText : Color.white.opacity(0.76))
                )
                .contentTransition(numericAnimation != nil ? .numericText(value: Double(displayedPercentage)) : .identity)
                .animation(numericAnimation, value: displayedPercentage)
        }
    }

    private var contextMenuItems: [DropletLiquidMenuItem] {
        var items: [DropletLiquidMenuItem] = []
        if !device.isInput {
            items.append(
                DropletLiquidMenuItem(
                    title: "Set as Global Volume",
                    systemImage: "globe",
                    isSelected: isGlobalMaster,
                    action: onSetGlobalMaster
                )
            )
        }
        items.append(
            DropletLiquidMenuItem(
                title: device.isInput ? "Set as Active Input" : "Set as Active Output",
                systemImage: "checkmark.circle.fill",
                isSelected: isActive,
                action: onSelect
            )
        )
        items.append(
            DropletLiquidMenuItem(
                title: device.isMuted ? "Unmute" : "Mute",
                systemImage: device.isInput
                    ? (device.isMuted ? "mic.fill" : "mic.slash.fill")
                    : (device.isMuted ? "speaker.wave.2.fill" : "speaker.slash.fill"),
                beginsGroup: true,
                action: onToggleMute
            )
        )
        let eqItems = equalizerMenuItems()
        if !eqItems.isEmpty {
            items.append(contentsOf: eqItems)
        }
        if let onOpenExpanded {
            items.append(
                DropletLiquidMenuItem(
                    title: "Open Expanded Mixer",
                    systemImage: "rectangle.expand.vertical",
                    beginsGroup: true,
                    action: onOpenExpanded
                )
            )
        }
        return items
    }
}

// MARK: - Per-App Microphone Input Pill (Mic Tab)

private struct AppInputRoutePill: View {
    let app: DropletInputApp
    let indicator: DropletAppInputIndicator
    let assignedDeviceLabel: String
    let inputDevices: [DropletAudioDevice]
    let defaultMicName: String
    let onAssignInput: (String?) -> Void

    private var hasExplicitAssignment: Bool {
        app.assignedInputUID != nil
    }

    private var compactDeviceLabel: String {
        assignedDeviceLabel
            .replacingOccurrences(of: " Microphone", with: " Mic")
            .replacingOccurrences(of: " microphone", with: " mic")
    }

    var body: some View {
        HStack(spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                Image(nsImage: app.icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 22, height: 22)
                    .clipShape(Circle())

                if app.isCapturingInput {
                    Circle()
                        .fill(Color(red: 1.0, green: 0.58, blue: 0.08))
                        .frame(width: 7, height: 7)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.black.opacity(0.85), lineWidth: 1.2)
                        )
                        .offset(x: 1, y: 1)
                }
            }

            Text(app.name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.95))
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
                .allowsHitTesting(false)

            Spacer(minLength: 6)

            DroppyKitLiquidMenuButton(
                title: "Mic for \(app.name)",
                attachment: .topTrailing,
                items: { inputMenuItems }
            ) {
                HStack(spacing: 4) {
                    Image(systemName: indicator.symbolName)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(
                            hasExplicitAssignment
                                ? Color.white.opacity(0.95)
                                : Color.white.opacity(0.68)
                        )
                    Text(compactDeviceLabel)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(
                            hasExplicitAssignment
                                ? Color.white.opacity(0.95)
                                : Color.white.opacity(0.72)
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.55))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    Capsule(style: .continuous)
                        .fill(
                            hasExplicitAssignment
                                ? Color.white.opacity(0.20)
                                : Color.white.opacity(0.10)
                        )
                )
            }
            .help("Assign microphone for \(app.name) — auto-switches system input while recording")
        }
        .padding(.leading, 8)
        .padding(.trailing, 7)
        .frame(height: 36)
        .background(
            Capsule(style: .continuous)
                .fill(app.isCapturingInput ? Color.white.opacity(0.16) : Color.white.opacity(0.11))
        )
        .clipShape(Capsule(style: .continuous))
        .contentShape(Capsule(style: .continuous))
        .textSelection(.disabled)
        .dropletContextMenu(app.name) {
            inputMenuItems
        }
    }

    private var inputMenuItems: [DropletLiquidMenuItem] {
        var items: [DropletLiquidMenuItem] = [
            DropletLiquidMenuItem(
                title: "Follow Default (\(defaultMicName))",
                systemImage: "globe",
                isSelected: app.assignedInputUID == nil,
                action: { onAssignInput(nil) }
            )
        ]
        for (idx, device) in inputDevices.enumerated() {
            items.append(
                DropletLiquidMenuItem(
                    title: device.name,
                    systemImage: "mic.fill",
                    isSelected: app.assignedInputUID == device.uid,
                    beginsGroup: idx == 0,
                    action: { onAssignInput(device.uid) }
                )
            )
        }
        return items
    }
}

// MARK: - Per-App Pill Slider

private struct AppVolumeSliderPill: View {
    let app: DropletAudioApp
    let indicator: DropletAppOutputIndicator
    let outputDevices: [DropletAudioDevice]
    let globalMasterName: String
    let isGlobalMuted: Bool
    let isBoostMode: Bool
    let isSelectedForEQ: Bool
    let barAnimation: Animation?
    let numericAnimation: Animation?
    let onPreviewVolume: (Double) -> Void
    let onSetVolume: (Double) -> Void
    let onRouteToDevice: (String?) -> Void
    let onToggleMute: () -> Void
    let onToggleEQ: () -> Void
    let onResetEQ: () -> Void
    var onOpenExpanded: (() -> Void)? = nil

    @Environment(\.dropletWidgetLayout) private var widgetLayout
    @State private var dragGain: Double? = nil

    private struct TransitionKey: Equatable {
        let isBoostMode: Bool
        let isEffectivelyMuted: Bool
        let isSelectedForEQ: Bool
        let isBoostedOver100: Bool
    }

    private var displayedGain: Double {
        dragGain ?? app.gain
    }

    private var isEffectivelyMuted: Bool {
        if let dragGain {
            return isGlobalMuted || dragGain <= 0.001
        }
        return app.isMuted || isGlobalMuted
    }

    private var sliderFraction: Double {
        DropletBoostScaler.sliderPosition(forGain: isEffectivelyMuted ? 0 : displayedGain, boostMode: isBoostMode)
    }

    private var isBoostedOver100: Bool {
        isBoostMode && DropletBoostScaler.isBoosted(displayedGain) && !isEffectivelyMuted
    }

    private var displayedPercentage: Int {
        isEffectivelyMuted ? 0 : Int((min(max(displayedGain, 0), DropletBoostScaler.boostMax) * 100).rounded())
    }

    private var transitionKey: TransitionKey {
        TransitionKey(
            isBoostMode: isBoostMode,
            isEffectivelyMuted: isEffectivelyMuted,
            isSelectedForEQ: isSelectedForEQ,
            isBoostedOver100: isBoostedOver100
        )
    }

    private var trackBackgroundColor: Color {
        if isEffectivelyMuted && !isSelectedForEQ {
            return Color.white.opacity(0.08)
        }
        if isBoostedOver100 && !isSelectedForEQ {
            return AudioMixerPalette.boostDarkTrack
        }
        return Color.white.opacity(0.11)
    }

    var body: some View {
        GeometryReader { geo in
            let totalWidth = max(geo.size.width, 1)
            let midX = totalWidth * DropletBoostScaler.midpointPosition
            let standardFillFraction = isSelectedForEQ
                ? sliderFraction
                : (isBoostedOver100 ? DropletBoostScaler.midpointPosition : sliderFraction)
            let boostedHalfFraction = (!isSelectedForEQ && isBoostedOver100)
                ? min(max((sliderFraction - DropletBoostScaler.midpointPosition) * 2.0, 0), 1)
                : 0

            let routingTrailingPad: CGFloat = isSelectedForEQ ? 79 : 52
            let routingButtonRect = CGRect(
                x: max(0, totalWidth - (routingTrailingPad + 23)),
                y: 6,
                width: 24,
                height: 24
            )
            let excludedButtonRects: [CGRect] = isSelectedForEQ
                ? [routingButtonRect, CGRect(x: max(0, totalWidth - 34), y: 4, width: 29, height: 28)]
                : [routingButtonRect]

            ZStack(alignment: .leading) {
                // Layer 1: Pure display visuals (non-interactive so text & scaled bars never steal clicks or cursors)
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(trackBackgroundColor)
                        .animation(DroppyAnimation.state, value: transitionKey)

                    // GPU-accelerated scaleEffect fill smoothly glides according to selected bar animation speed
                    Rectangle()
                        .fill(
                            isSelectedForEQ
                                ? AudioMixerPalette.eqBlue
                                : Color.white.opacity(isBoostedOver100 ? 0.30 : 0.24)
                        )
                        .scaleEffect(x: max(standardFillFraction, 0.0001), y: 1, anchor: .leading)
                        .opacity(standardFillFraction > 0.0005 ? 1 : 0)
                        .animation(barAnimation, value: standardFillFraction)
                        .animation(barAnimation, value: transitionKey)

                    Rectangle()
                        .fill(AudioMixerPalette.boostAmberFill)
                        .frame(width: totalWidth * 0.5)
                        .scaleEffect(x: max(boostedHalfFraction, 0.0001), y: 1, anchor: .leading)
                        .offset(x: midX)
                        .opacity(!isSelectedForEQ && isBoostedOver100 ? 1 : 0)
                        .animation(barAnimation, value: boostedHalfFraction)
                        .animation(barAnimation, value: transitionKey)

                    // Crisp vertical white 100% reference line fades smoothly in/out on Boost & Mute transitions
                    Rectangle()
                        .fill(Color.white)
                        .frame(width: 1.5, height: geo.size.height)
                        .offset(x: midX - 0.75)
                        .opacity(isBoostMode ? (isEffectivelyMuted ? 0.30 : 0.92) : 0)
                        .animation(barAnimation, value: transitionKey)

                    HStack(spacing: 8) {
                        Image(nsImage: app.icon)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 22, height: 22)
                            .clipShape(Circle())
                            .opacity(isEffectivelyMuted ? 0.55 : 1.0)

                        Text(app.name)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(isEffectivelyMuted ? 0.55 : 0.96))
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 6)

                        HStack(spacing: 6) {
                            // Reserve space for the interactive output routing button rendered in Layer 3
                            Color.clear
                                .frame(width: 22, height: 22)

                            Text("\(displayedPercentage)%")
                                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                .foregroundStyle(
                                    isEffectivelyMuted
                                        ? AudioMixerPalette.muteRed.opacity(0.85)
                                        : (isBoostedOver100 && !isSelectedForEQ ? AudioMixerPalette.boostAmberText : Color.white.opacity(0.86))
                                )
                                .contentTransition(numericAnimation != nil ? .numericText(value: Double(displayedPercentage)) : .identity)
                                .animation(numericAnimation, value: displayedPercentage)
                                .frame(width: 36, alignment: .trailing)

                            if isSelectedForEQ {
                                // Reserve exact room for the interactive EQ close button rendered in Layer 3
                                Color.clear
                                    .frame(width: 26, height: 26)
                            }
                        }
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, isSelectedForEQ ? 5 : 10)
                }
                .allowsHitTesting(false)

                // Layer 2: Full-capsule AppKit click/drag & cursor surface (zero I-beam leakage, first-click active)
                PillSliderInteractionView(
                    isInteractive: widgetLayout?.isInteractive ?? true,
                    clickSelectsWhenInactive: false,
                    excludedButtonFrames: excludedButtonRects,
                    onPreviewRatio: { ratio in
                        let nextGain = DropletBoostScaler.gain(forSliderPosition: ratio, boostMode: isBoostMode)
                        dragGain = nextGain
                        onPreviewVolume(nextGain)
                    },
                    onCommitRatio: { ratio in
                        let finalGain = DropletBoostScaler.gain(forSliderPosition: ratio, boostMode: isBoostMode)
                        onSetVolume(finalGain)
                        dragGain = nil
                    },
                    onClickInactive: {}
                )

                // Layer 3: Compact interactive trailing buttons (output routing shifted left of EQ close button when open)
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    DroppyKitLiquidMenuButton(
                        title: app.name,
                        attachment: .automatic,
                        items: { appContextMenuItems }
                    ) {
                        Image(systemName: isEffectivelyMuted ? "speaker.slash.fill" : indicator.symbolName)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(
                                isEffectivelyMuted
                                    ? AudioMixerPalette.muteRed.opacity(0.85)
                                    : (isBoostedOver100 && !isSelectedForEQ ? AudioMixerPalette.boostAmberText.opacity(0.9) : Color.white.opacity(0.84))
                            )
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .padding(.trailing, routingTrailingPad)
                    .help("\(indicator.accessibilityLabel) — Click for output routing & equalizer")
                }

                if isSelectedForEQ {
                    HStack {
                        Spacer(minLength: 0)
                        Button(action: onToggleEQ) {
                            Image(systemName: "slider.vertical.3")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 26, height: 26)
                                .background(
                                    Circle()
                                        .fill(Color.white.opacity(0.22))
                                )
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 5)
                        .help("Close Equalizer")
                        .accessibilityLabel("Close Equalizer")
                    }
                }
            }
            .clipShape(Capsule(style: .continuous))
            .contentShape(Capsule(style: .continuous))
        }
        .frame(height: 36)
        .textSelection(.disabled)
        .dropletContextMenu(app.name) {
            appContextMenuItems
        }
    }

    private var routingMenuItems: [DropletLiquidMenuItem] {
        var items: [DropletLiquidMenuItem] = [
            DropletLiquidMenuItem(
                title: "Global Master (\(globalMasterName))",
                systemImage: "globe",
                isSelected: app.routedDeviceUID == nil,
                action: { onRouteToDevice(nil) }
            )
        ]
        for (idx, device) in outputDevices.enumerated() {
            items.append(
                DropletLiquidMenuItem(
                    title: device.name,
                    systemImage: device.symbolName,
                    isSelected: app.routedDeviceUID == device.uid,
                    beginsGroup: idx == 0,
                    action: { onRouteToDevice(device.uid) }
                )
            )
        }
        return items
    }

    private var appContextMenuItems: [DropletLiquidMenuItem] {
        var items = routingMenuItems
        items.append(
            DropletLiquidMenuItem(
                title: app.isMuted ? "Unmute \(app.name)" : "Mute \(app.name)",
                systemImage: app.isMuted ? "speaker.wave.2.fill" : "speaker.slash.fill",
                beginsGroup: true,
                action: onToggleMute
            )
        )
        items.append(
            DropletLiquidMenuItem(
                title: isSelectedForEQ ? "Close Equalizer" : "Open Equalizer",
                systemImage: isSelectedForEQ ? "xmark.circle" : "slider.vertical.3",
                beginsGroup: true,
                action: onToggleEQ
            )
        )
        items.append(
            DropletLiquidMenuItem(
                title: "Reset EQ to Flat",
                systemImage: "arrow.counterclockwise",
                action: onResetEQ
            )
        )
        if let onOpenExpanded {
            items.append(
                DropletLiquidMenuItem(
                    title: "Open Expanded Mixer",
                    systemImage: "rectangle.expand.vertical",
                    beginsGroup: true,
                    action: onOpenExpanded
                )
            )
        }
        return items
    }
}

// MARK: - Inline Equalizer View (Basic 3-Band & Advanced 10-Band × Live Waveform & Native Liquid Glass Sliders)

private struct InlineEQStageFrameModifier: ViewModifier {
    let fillsHeight: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if fillsHeight {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            content.aspectRatio(2.02, contentMode: .fit)
        }
    }
}

private struct InlineEqualizerView: View {
    let engine: DropletAudioEngine
    let mode: DropletEQMode
    let appearance: DropletEQAppearance
    let target: DropletAudioEngine.EQTarget
    let eq: DropletThreeBandEQ
    let isPreview: Bool
    let onPreviewEQ: (DropletThreeBandEQ) -> Void
    let onUpdateEQ: (DropletThreeBandEQ) -> Void
    let onReset: () -> Void
    let onClose: () -> Void
    var fillsHeight: Bool = false

    private static let basicLabels: [String] = ["LOW", "MID", "HIGH"]
    private static let basicNormalizedX: [CGFloat] = [0.20, 0.50, 0.80]

    @Environment(\.dropletWidgetIsVisible) private var isWidgetVisible
    @State private var activeBandIndex: Int?
    @State private var hoveredBandIndex: Int?
    @State private var isResetHovered = false
    @State private var dragEQ: DropletThreeBandEQ? = nil

    private let plotHorizontalInset: CGFloat = 12
    private var verticalInset: CGFloat { mode == .advanced ? 20 : 18 }

    private var bandCount: Int {
        mode == .advanced ? DropletThreeBandEQ.bandCount : 3
    }

    private var bandLabels: [String] {
        mode == .advanced ? DropletThreeBandEQ.isoFrequencyLabels : Self.basicLabels
    }

    private var displayedEQ: DropletThreeBandEQ {
        dragEQ ?? eq
    }

    private var isDisplayedFlat: Bool {
        displayedEQ.isFlat(for: mode)
    }

    private var activeOutputUID: String {
        engine.displayedActiveUID(for: .output, isPreview: isPreview)
    }

    private var activeDeviceAutoEQ: DropletAutoEQProfile? {
        engine.selectedAutoEQProfile(for: activeOutputUID)
    }

    private var isDeviceAutoEQOn: Bool {
        engine.isAutoEQEnabled(for: activeOutputUID)
    }

    private var presetMenuItems: [DropletLiquidMenuItem] {
        eqPresetMenuItems(
            engine: engine,
            currentEQ: displayedEQ,
            activeOutputUID: activeOutputUID,
            onApplyPreset: { nextEQ in
                if appearance == .slider {
                    dragEQ = nil
                    onUpdateEQ(nextEQ)
                } else {
                    withAnimation(engine.sliderBarAnimationSpeed.eqAnimation) {
                        dragEQ = nil
                        onUpdateEQ(nextEQ)
                    }
                }
            }
        )
    }

    private func gain(for bandIndex: Int) -> Double {
        let current = displayedEQ
        switch mode {
        case .basic:
            switch bandIndex {
            case 0: return current.lowDB
            case 1: return current.midDB
            default: return current.highDB
            }
        case .advanced:
            guard bandIndex >= 0 && bandIndex < current.bandsDB.count else { return 0 }
            return current.bandsDB[bandIndex]
        }
    }

    private func makeUpdatedEQ(_ db: Double, for bandIndex: Int) -> DropletThreeBandEQ {
        let current = displayedEQ
        switch mode {
        case .basic:
            switch bandIndex {
            case 0: return current.updatingBasicBand(low: db)
            case 1: return current.updatingBasicBand(mid: db)
            default: return current.updatingBasicBand(high: db)
            }
        case .advanced:
            return current.updatingAdvancedBand(at: bandIndex, db: db)
        }
    }

    private func previewGain(_ db: Double, for bandIndex: Int) {
        let next = makeUpdatedEQ(db, for: bandIndex)
        dragEQ = next
        onPreviewEQ(next)
    }

    private func commitGain(_ db: Double, for bandIndex: Int) {
        let next = makeUpdatedEQ(db, for: bandIndex)
        dragEQ = nil
        onUpdateEQ(next)
    }

    /// Horizontal center X for band `index` in a plot of `width`.
    /// - Basic (3-band): exact 20% / 50% / 80% matching the PDF.
    /// - Advanced (10-band): evenly spaced with balanced leading inset and room at the upper-right
    ///   so the `16K` slider/handle clears the top-right Reset button cleanly.
    private func bandX(for index: Int, in width: CGFloat) -> CGFloat {
        switch mode {
        case .basic:
            let clamped = min(max(index, 0), Self.basicNormalizedX.count - 1)
            return Self.basicNormalizedX[clamped] * width
        case .advanced:
            let leadingInset = max(20, width * 0.072)
            let trailingInset = max(36, width * 0.122)
            let span = max(width - leadingInset - trailingInset, 1)
            let fraction = CGFloat(index) / CGFloat(max(DropletThreeBandEQ.bandCount - 1, 1))
            return leadingInset + span * fraction
        }
    }

    private func yPosition(forDB db: Double, in height: CGFloat) -> CGFloat {
        let usable = max(height - verticalInset * 2, 1)
        let normalized = (DropletThreeBandEQ.maxDB - db) / (DropletThreeBandEQ.maxDB - DropletThreeBandEQ.minDB)
        return verticalInset + CGFloat(normalized) * usable
    }

    private func db(forY y: CGFloat, in height: CGFloat) -> Double {
        let usable = max(height - verticalInset * 2, 1)
        let normalized = min(max((y - verticalInset) / usable, 0), 1)
        return DropletThreeBandEQ.maxDB - Double(normalized) * (DropletThreeBandEQ.maxDB - DropletThreeBandEQ.minDB)
    }

    /// Samples the exact 5-stop vertical gradient from the PDF reference:
    /// 0.00 (#FDB34C) -> 0.25 (#EAFF64) -> 0.50 (#27F999) -> 0.75 (#6AF9FF) -> 1.00 (#00B2FF).
    private func dotColor(forDB db: Double) -> Color {
        let t = min(max((DropletThreeBandEQ.maxDB - db) / (DropletThreeBandEQ.maxDB - DropletThreeBandEQ.minDB), 0), 1)
        let stops: [(Double, Double, Double)] = [
            (253.0 / 255.0, 179.0 / 255.0,  76.0 / 255.0), // #FDB34C Highest
            (234.0 / 255.0, 255.0 / 255.0, 100.0 / 255.0), // #EAFF64 Upper-mid
            ( 39.0 / 255.0, 249.0 / 255.0, 153.0 / 255.0), // #27F999 Middle (0 dB)
            (106.0 / 255.0, 249.0 / 255.0, 255.0 / 255.0), // #6AF9FF Lower-mid
            (  0.0 / 255.0, 178.0 / 255.0, 255.0 / 255.0)  // #00B2FF Lowest
        ]
        let scaled = t * Double(stops.count - 1)
        let idx = min(Int(floor(scaled)), stops.count - 2)
        let frac = scaled - Double(idx)
        let a = stops[idx]
        let b = stops[idx + 1]
        return Color(
            red: a.0 + (b.0 - a.0) * frac,
            green: a.1 + (b.1 - a.1) * frac,
            blue: a.2 + (b.2 - a.2) * frac
        )
    }

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                // Main EQ interactive stage (same exact aspect ratio in auto-growing containers; fills width+height in fixed-height Command Center tiles)
                GeometryReader { geo in
                    let width = max(geo.size.width, 1)
                    let height = max(geo.size.height, 1)

                    Group {
                        switch appearance {
                        case .liveWaveform:
                            liveWaveformStage(width: width, height: height)
                        case .slider:
                            nativeSliderStage(width: width, height: height)
                        }
                    }
                }
                .modifier(InlineEQStageFrameModifier(fillsHeight: fillsHeight))
                .padding(.top, fillsHeight ? 6 : 10)

                // Axis Labels centered directly under their vertical sliders / dashed guides
                GeometryReader { geo in
                    let width = max(geo.size.width, 1)
                    let labels = bandLabels
                    ZStack {
                        ForEach(0..<labels.count, id: \.self) { idx in
                            Text(labels[idx])
                                .font(.system(size: mode == .advanced ? 9.5 : 10.5, weight: .medium))
                                .tracking(mode == .advanced ? 0.1 : 0.6)
                                .foregroundStyle(AudioMixerPalette.eqMutedLabel)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .position(x: bandX(for: idx, in: width), y: geo.size.height * 0.5)
                        }
                    }
                }
                .frame(height: 18)
                .padding(.bottom, fillsHeight ? 6 : 10)
                .allowsHitTesting(false)
            }

            // Overlaid top controls: drag-only dB badge (top-left) + presets, power, AutoEQ, and Reset (top-right)
            HStack(spacing: 5) {
                if let activeBandIndex, activeBandIndex < bandLabels.count {
                    Text("\(bandLabels[activeBandIndex])  \(formattedDB(gain(for: activeBandIndex)))")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.82))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.white.opacity(0.10))
                        )
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }

                Spacer(minLength: 4)

                DroppyKitLiquidMenuButton(
                    title: "Presets",
                    attachment: .bottomTrailing,
                    items: { presetMenuItems }
                ) {
                    HStack(spacing: 3) {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.78))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    .padding(.horizontal, 7)
                    .frame(height: 22)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(0.11))
                    )
                }
                .help("Apply saved EQ preset or AutoEQ profile")
                .accessibilityLabel("EQ Presets")

                Button {
                    withAnimation(DroppyAnimation.state) {
                        engine.toggleEQBypass()
                    }
                } label: {
                    Image(systemName: "power")
                }
                .buttonStyle(DroppyWashCircleButtonStyle(
                    diameter: DroppyWashSize.row,
                    tone: engine.isAnyEQEnabled ? .accent(AudioMixerPalette.eqBlue) : .neutral,
                    usesAdaptiveForegrounds: false
                ))
                .help(engine.isAnyEQEnabled ? "EQ & Presets On — Click to bypass" : "EQ & Presets Bypassed — Click to enable")
                .accessibilityLabel(engine.isAnyEQEnabled ? "EQ & Presets On" : "EQ & Presets Bypassed")

                if let autoEQ = activeDeviceAutoEQ {
                    Button {
                        withAnimation(DroppyAnimation.state) {
                            engine.toggleAutoEQ(forDeviceUID: activeOutputUID)
                        }
                    } label: {
                        Image(systemName: "headphones")
                    }
                    .buttonStyle(DroppyWashCircleButtonStyle(
                        diameter: DroppyWashSize.row,
                        tone: isDeviceAutoEQOn ? .accent(AudioMixerPalette.eqBlue) : .neutral,
                        usesAdaptiveForegrounds: false
                    ))
                    .help(isDeviceAutoEQOn ? "AutoEQ On: \(autoEQ.name)" : "AutoEQ Off: \(autoEQ.name)")
                    .accessibilityLabel("Toggle AutoEQ")
                }

                Button {
                    if appearance == .slider {
                        dragEQ = nil
                        onReset()
                    } else {
                        withAnimation(engine.sliderBarAnimationSpeed.eqAnimation) {
                            dragEQ = nil
                            onReset()
                        }
                    }
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(
                            isDisplayedFlat
                                ? Color.white.opacity(0.45)
                                : (isResetHovered ? Color.white : Color.white.opacity(0.84))
                        )
                        .frame(width: 22, height: 22)
                        .background(
                            Circle()
                                .fill(Color.white.opacity(isResetHovered && !isDisplayedFlat ? 0.18 : 0.11))
                        )
                }
                .buttonStyle(.plain)
                .disabled(isDisplayedFlat)
                .onHover { isResetHovered = $0 }
                .help(mode == .advanced ? "Reset all 10 frequency bands to 0 dB" : "Reset LOW, MID, and HIGH bands to 0 dB")
                .accessibilityLabel("Reset Equalizer")
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .animation(.easeOut(duration: 0.14), value: activeBandIndex != nil)
        }
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(AudioMixerPalette.eqCardCharcoal)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .textSelection(.disabled)
        .onAppear {
            if !isPreview && appearance == .liveWaveform {
                engine.ensureSpectrumTaps(for: target)
            }
        }
        .onChange(of: mode) { _, _ in
            dragEQ = nil
            activeBandIndex = nil
            hoveredBandIndex = nil
        }
        .onChange(of: appearance) { _, nextAppearance in
            dragEQ = nil
            activeBandIndex = nil
            hoveredBandIndex = nil
            if !isPreview && nextAppearance == .liveWaveform {
                engine.ensureSpectrumTaps(for: target)
            }
        }
        .dropletContextMenu(target == .master ? "Master Equalizer" : "Equalizer") {
            [
                DropletLiquidMenuItem(
                    title: target == .master ? "Close Master Equalizer" : "Close Equalizer",
                    systemImage: "xmark.circle",
                    action: onClose
                ),
                DropletLiquidMenuItem(
                    title: target == .master ? "Reset Master EQ to Flat" : "Reset EQ to Flat",
                    systemImage: "arrow.counterclockwise",
                    beginsGroup: true,
                    action: onReset
                ),
                DropletLiquidMenuItem(
                    title: "Mode",
                    systemImage: "slider.horizontal.3",
                    beginsGroup: true,
                    children: [
                        DropletLiquidMenuItem(
                            title: "Basic (3-Band)",
                            systemImage: "slider.vertical.3",
                            isSelected: engine.equalizerMode == .basic,
                            action: {
                                withAnimation(DroppyAnimation.state) {
                                    engine.equalizerMode = .basic
                                }
                            }
                        ),
                        DropletLiquidMenuItem(
                            title: "Advanced (10-Band)",
                            systemImage: "chart.bar.xaxis",
                            isSelected: engine.equalizerMode == .advanced,
                            action: {
                                withAnimation(DroppyAnimation.state) {
                                    engine.equalizerMode = .advanced
                                }
                            }
                        )
                    ]
                ),
                DropletLiquidMenuItem(
                    title: "Appearance",
                    systemImage: "sparkles",
                    children: [
                        DropletLiquidMenuItem(
                            title: "Live waveform",
                            systemImage: "waveform",
                            isSelected: engine.equalizerAppearance == .liveWaveform,
                            action: {
                                withAnimation(DroppyAnimation.state) {
                                    engine.equalizerAppearance = .liveWaveform
                                }
                            }
                        ),
                        DropletLiquidMenuItem(
                            title: "Slider",
                            systemImage: "slider.vertical.3",
                            isSelected: engine.equalizerAppearance == .slider,
                            action: {
                                withAnimation(DroppyAnimation.state) {
                                    engine.equalizerAppearance = .slider
                                }
                            }
                        )
                    ]
                )
            ]
        }
    }

    // MARK: - Appearance 1: Live Waveform + Interactive Curve (3-Band Basic & 10-Band Advanced)

    @ViewBuilder
    private func liveWaveformStage(width: CGFloat, height: CGFloat) -> some View {
        let eqCurveAnimation: Animation? = (activeBandIndex != nil)
            ? nil
            : engine.sliderBarAnimationSpeed.eqAnimation

        ZStack {
            // Static backdrop (Basic: MID zone + 3 dashed guides; Advanced: 10 dashed guides)
            Canvas { ctx, size in
                drawEQBackdrop(in: &ctx, size: size)
            }
            .allowsHitTesting(false)

            // Zero-GPU-in-process Core Animation CALayer waveform (no SwiftUI TimelineView, no Canvas,
            // no RenderBox/Metal command buffers, zero NSView relayout, pauses automatically when hidden/silent).
            DropletLiveWaveformLayerView(
                engine: engine,
                target: target,
                isPreview: isPreview,
                isWidgetVisible: isWidgetVisible,
                layoutStyle: .notchEQ(mode: mode, plotHorizontalInset: plotHorizontalInset)
            )
            .allowsHitTesting(false)

            // Zero-bounce EQ curve (3-band S-curve in Basic, Fritsch-Carlson monotone 10-band spline in Advanced)
            if mode == .basic {
                let curveShape = EQCurveShape(
                    lowDB: displayedEQ.lowDB,
                    midDB: displayedEQ.midDB,
                    highDB: displayedEQ.highDB,
                    plotHorizontalInset: plotHorizontalInset,
                    verticalInset: verticalInset
                )
                curveShape
                    .stroke(
                        AudioMixerPalette.eqCardCharcoal.opacity(0.92),
                        style: Self.curveBackingStyle
                    )
                    .animation(eqCurveAnimation, value: displayedEQ)
                    .allowsHitTesting(false)

                curveShape
                    .stroke(
                        LinearGradient(
                            gradient: Self.curveGradient,
                            startPoint: UnitPoint(x: 0.5, y: verticalInset / height),
                            endPoint: UnitPoint(x: 0.5, y: max((height - verticalInset) / height, 0.01))
                        ),
                        style: Self.curveStrokeStyle
                    )
                    .animation(eqCurveAnimation, value: displayedEQ)
                    .allowsHitTesting(false)
            } else {
                let leadingInset = max(20, width * 0.072)
                let trailingInset = max(36, width * 0.122)
                let curveShape = TenBandEQCurveShape(
                    bands: AnimatableTenBands(displayedEQ.bandsDB),
                    plotHorizontalInset: plotHorizontalInset,
                    leadingBandInset: leadingInset,
                    trailingBandInset: trailingInset,
                    verticalInset: verticalInset
                )
                curveShape
                    .stroke(
                        AudioMixerPalette.eqCardCharcoal.opacity(0.92),
                        style: Self.advancedCurveBackingStyle
                    )
                    .animation(eqCurveAnimation, value: displayedEQ)
                    .allowsHitTesting(false)

                curveShape
                    .stroke(
                        LinearGradient(
                            gradient: Self.curveGradient,
                            startPoint: UnitPoint(x: 0.5, y: verticalInset / height),
                            endPoint: UnitPoint(x: 0.5, y: max((height - verticalInset) / height, 0.01))
                        ),
                        style: Self.advancedCurveStrokeStyle
                    )
                    .animation(eqCurveAnimation, value: displayedEQ)
                    .allowsHitTesting(false)
            }

            // Interactive band handles (3 handles in Basic, 10 handles in Advanced)
            let labels = bandLabels
            let hitWidth: CGFloat = mode == .advanced ? max(22, (width - 50) / 9.0) : 34
            ForEach(0..<labels.count, id: \.self) { idx in
                let bandDB = gain(for: idx)
                let handleX = bandX(for: idx, in: width)
                let handleY = yPosition(forDB: bandDB, in: height)
                let isPressed = activeBandIndex == idx
                let isHovered = hoveredBandIndex == idx
                let color = dotColor(forDB: bandDB)

                EQBandHandleThumb(
                    color: color,
                    isPressed: isPressed,
                    isHovered: isHovered,
                    isCompact: mode == .advanced
                )
                .frame(width: hitWidth, height: 34)
                .contentShape(Rectangle())
                .position(x: handleX, y: handleY)
                .animation(eqCurveAnimation, value: handleY)
                .onHover { hovering in
                    hoveredBandIndex = hovering ? idx : (hoveredBandIndex == idx ? nil : hoveredBandIndex)
                    if hovering {
                        NSCursor.pointingHand.set()
                    } else if activeBandIndex == nil {
                        NSCursor.arrow.set()
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if activeBandIndex != idx {
                                activeBandIndex = idx
                            }
                            let nextDB = db(forY: value.location.y, in: height)
                            previewGain(nextDB, for: idx)
                        }
                        .onEnded { value in
                            let nextDB = db(forY: value.location.y, in: height)
                            activeBandIndex = nil
                            commitGain(nextDB, for: idx)
                        }
                )
                .onTapGesture(count: 2) {
                    withAnimation(engine.sliderBarAnimationSpeed.eqAnimation) {
                        commitGain(0, for: idx)
                    }
                }
                .help("\(labels[idx]): \(formattedDB(bandDB)) (double-click to reset)")
            }
        }
    }

    // MARK: - Appearance 2: Real Native macOS Liquid Glass Vertical Sliders (3-Band Basic & 10-Band Advanced)

    @ViewBuilder
    private func nativeSliderStage(width: CGFloat, height: CGFloat) -> some View {
        let labels = bandLabels
        let sliderTopPad: CGFloat = 10
        let sliderBottomPad: CGFloat = 8
        let sliderHeight = max(height - sliderTopPad - sliderBottomPad, 64)
        let sliderCenterY = sliderTopPad + sliderHeight * 0.5
        let columnWidth: CGFloat = mode == .advanced ? min(24, max(18, (width - 56) / 9.5)) : 26

        ZStack {
            ForEach(0..<labels.count, id: \.self) { idx in
                let bandDB = gain(for: idx)
                NativeLiquidGlassVerticalSlider(
                    value: bandDB,
                    range: DropletThreeBandEQ.minDB...DropletThreeBandEQ.maxDB,
                    onDragBegan: {
                        activeBandIndex = idx
                    },
                    onPreview: { nextDB in
                        if activeBandIndex != idx {
                            activeBandIndex = idx
                        }
                        previewGain(nextDB, for: idx)
                    },
                    onCommit: { finalDB in
                        activeBandIndex = nil
                        commitGain(finalDB, for: idx)
                    }
                )
                .id("\(mode.rawValue)-\(idx)")
                .frame(width: columnWidth, height: sliderHeight)
                .position(x: bandX(for: idx, in: width), y: sliderCenterY)
                .help("\(labels[idx]): \(formattedDB(bandDB))")
                .accessibilityLabel("\(labels[idx]) band")
            }
        }
    }

    private static let midZoneGradient = Gradient(stops: [
        .init(color: .white.opacity(0.00), location: 0.00),
        .init(color: .white.opacity(0.05), location: 0.18),
        .init(color: .white.opacity(0.13), location: 0.50),
        .init(color: .white.opacity(0.05), location: 0.82),
        .init(color: .white.opacity(0.00), location: 1.00)
    ])

    private static let dashStyle = StrokeStyle(lineWidth: 1, lineCap: .butt, dash: [2.5, 3.5])
    private static let dashGradient = Gradient(stops: [
        .init(color: .white.opacity(0.00), location: 0.00),
        .init(color: .white.opacity(0.22), location: 0.12),
        .init(color: .white.opacity(0.22), location: 0.88),
        .init(color: .white.opacity(0.00), location: 1.00)
    ])
    private static let advancedDashGradient = Gradient(stops: [
        .init(color: .white.opacity(0.00), location: 0.00),
        .init(color: .white.opacity(0.17), location: 0.12),
        .init(color: .white.opacity(0.17), location: 0.88),
        .init(color: .white.opacity(0.00), location: 1.00)
    ])

    private static let curveGradient = Gradient(stops: [
        .init(color: AudioMixerPalette.eqOrange,  location: 0.00), // #FDB34C
        .init(color: AudioMixerPalette.eqYellow,  location: 0.25), // #EAFF64
        .init(color: AudioMixerPalette.eqMint,    location: 0.50), // #27F999
        .init(color: AudioMixerPalette.eqCyan,    location: 0.75), // #6AF9FF
        .init(color: AudioMixerPalette.eqBlueLow, location: 1.00)  // #00B2FF
    ])

    private static let curveBackingStyle = StrokeStyle(lineWidth: 6.0, lineCap: .round, lineJoin: .round)
    private static let curveStrokeStyle = StrokeStyle(lineWidth: 3.0, lineCap: .round, lineJoin: .round)
    private static let advancedCurveBackingStyle = StrokeStyle(lineWidth: 5.0, lineCap: .round, lineJoin: .round)
    private static let advancedCurveStrokeStyle = StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)

    private func drawEQBackdrop(in ctx: inout GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height

        if mode == .basic {
            let lowX = bandX(for: 0, in: w)
            let midX = bandX(for: 1, in: w)
            let highX = bandX(for: 2, in: w)

            // 1. Subtle Vertical MID Zone Glow Band (Basic / Simple Mode)
            let zoneLeft = (lowX + midX) * 0.5
            let zoneRight = (midX + highX) * 0.5
            let zoneRect = CGRect(x: zoneLeft, y: 0, width: zoneRight - zoneLeft, height: h)
            ctx.fill(
                Path(zoneRect),
                with: .linearGradient(
                    Self.midZoneGradient,
                    startPoint: CGPoint(x: midX, y: 0),
                    endPoint: CGPoint(x: midX, y: h)
                )
            )
        }

        // 2. Vertical Dashed Guide Lines batched into one single stroke call (3 in Basic, 10 in Advanced)
        var dashedLines = Path()
        for idx in 0..<bandCount {
            let xPos = bandX(for: idx, in: w)
            dashedLines.move(to: CGPoint(x: xPos, y: 2))
            dashedLines.addLine(to: CGPoint(x: xPos, y: h - 2))
        }
        ctx.stroke(
            dashedLines,
            with: .linearGradient(
                mode == .advanced ? Self.advancedDashGradient : Self.dashGradient,
                startPoint: CGPoint(x: 0, y: 2),
                endPoint: CGPoint(x: 0, y: h - 2)
            ),
            style: Self.dashStyle
        )
    }

    private func formattedDB(_ db: Double) -> String {
        let rounded = (db * 2).rounded() / 2
        if abs(rounded) < 0.05 { return "0.0 dB" }
        return rounded > 0 ? String(format: "+%.1f dB", rounded) : String(format: "%.1f dB", rounded)
    }
}

/// Zero-allocation VectorArithmetic container for animating all 10 ISO bands simultaneously on GPU.
private struct AnimatableTenBands: VectorArithmetic, Equatable {
    var b0: Double
    var b1: Double
    var b2: Double
    var b3: Double
    var b4: Double
    var b5: Double
    var b6: Double
    var b7: Double
    var b8: Double
    var b9: Double

    static let zero = AnimatableTenBands(b0: 0, b1: 0, b2: 0, b3: 0, b4: 0, b5: 0, b6: 0, b7: 0, b8: 0, b9: 0)

    init(b0: Double, b1: Double, b2: Double, b3: Double, b4: Double, b5: Double, b6: Double, b7: Double, b8: Double, b9: Double) {
        self.b0 = b0; self.b1 = b1; self.b2 = b2; self.b3 = b3; self.b4 = b4
        self.b5 = b5; self.b6 = b6; self.b7 = b7; self.b8 = b8; self.b9 = b9
    }

    init(_ array: [Double]) {
        let b = DropletThreeBandEQ.normalizedTenBands(array)
        self.init(b0: b[0], b1: b[1], b2: b[2], b3: b[3], b4: b[4], b5: b[5], b6: b[6], b7: b[7], b8: b[8], b9: b[9])
    }

    var values: [Double] {
        [b0, b1, b2, b3, b4, b5, b6, b7, b8, b9]
    }

    var magnitudeSquared: Double {
        b0 * b0 + b1 * b1 + b2 * b2 + b3 * b3 + b4 * b4
            + b5 * b5 + b6 * b6 + b7 * b7 + b8 * b8 + b9 * b9
    }

    mutating func scale(by rhs: Double) {
        b0 *= rhs; b1 *= rhs; b2 *= rhs; b3 *= rhs; b4 *= rhs
        b5 *= rhs; b6 *= rhs; b7 *= rhs; b8 *= rhs; b9 *= rhs
    }

    static func + (lhs: Self, rhs: Self) -> Self {
        Self(
            b0: lhs.b0 + rhs.b0, b1: lhs.b1 + rhs.b1, b2: lhs.b2 + rhs.b2, b3: lhs.b3 + rhs.b3, b4: lhs.b4 + rhs.b4,
            b5: lhs.b5 + rhs.b5, b6: lhs.b6 + rhs.b6, b7: lhs.b7 + rhs.b7, b8: lhs.b8 + rhs.b8, b9: lhs.b9 + rhs.b9
        )
    }

    static func - (lhs: Self, rhs: Self) -> Self {
        Self(
            b0: lhs.b0 - rhs.b0, b1: lhs.b1 - rhs.b1, b2: lhs.b2 - rhs.b2, b3: lhs.b3 - rhs.b3, b4: lhs.b4 - rhs.b4,
            b5: lhs.b5 - rhs.b5, b6: lhs.b6 - rhs.b6, b7: lhs.b7 - rhs.b7, b8: lhs.b8 - rhs.b8, b9: lhs.b9 - rhs.b9
        )
    }
}

/// Smooth Fritsch-Carlson monotone cubic Hermite spline passing through all 10 ISO EQ points
/// with zero overshoot between neighboring bands and smooth horizontal lead-in/lead-out.
private struct TenBandEQCurveShape: Shape {
    var bands: AnimatableTenBands
    let plotHorizontalInset: CGFloat
    let leadingBandInset: CGFloat
    let trailingBandInset: CGFloat
    let verticalInset: CGFloat

    var animatableData: AnimatableTenBands {
        get { bands }
        set { bands = newValue }
    }

    private func yPos(forDB db: Double, in height: CGFloat) -> CGFloat {
        let usable = max(height - verticalInset * 2, 1)
        let normalized = (DropletThreeBandEQ.maxDB - db) / (DropletThreeBandEQ.maxDB - DropletThreeBandEQ.minDB)
        return verticalInset + CGFloat(normalized) * usable
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let n = 10
        let span = max(w - leadingBandInset - trailingBandInset, 1)
        let stepX = max(span / CGFloat(n - 1), 0.001)

        // Zero-allocation stack scratch buffer (10 ys + 9 deltas + 10 tangents = 29 CGFloats)
        return withUnsafeTemporaryAllocation(of: CGFloat.self, capacity: 29) { buf in
            let ys = buf.baseAddress!
            let delta = ys.advanced(by: 10)
            let m = delta.advanced(by: 9)

            ys[0] = yPos(forDB: bands.b0, in: h)
            ys[1] = yPos(forDB: bands.b1, in: h)
            ys[2] = yPos(forDB: bands.b2, in: h)
            ys[3] = yPos(forDB: bands.b3, in: h)
            ys[4] = yPos(forDB: bands.b4, in: h)
            ys[5] = yPos(forDB: bands.b5, in: h)
            ys[6] = yPos(forDB: bands.b6, in: h)
            ys[7] = yPos(forDB: bands.b7, in: h)
            ys[8] = yPos(forDB: bands.b8, in: h)
            ys[9] = yPos(forDB: bands.b9, in: h)

            for i in 0..<(n - 1) {
                delta[i] = (ys[i + 1] - ys[i]) / stepX
            }

            // Smooth C1 horizontal endpoints + Fritsch-Carlson interior tangents
            m[0] = 0
            m[n - 1] = 0
            for i in 1..<(n - 1) {
                if delta[i - 1] * delta[i] <= 0 {
                    m[i] = 0
                } else {
                    m[i] = 0.5 * (delta[i - 1] + delta[i])
                }
            }

            // Enforce strict monotonicity so curve never overshoots or bulges between flat/steep bands
            for i in 0..<(n - 1) {
                if abs(delta[i]) < 1e-6 {
                    m[i] = 0
                    m[i + 1] = 0
                } else {
                    let a = m[i] / delta[i]
                    let b = m[i + 1] / delta[i]
                    let h2 = a * a + b * b
                    if h2 > 9.0 {
                        let tau = 3.0 / sqrt(h2)
                        m[i] = tau * a * delta[i]
                        m[i + 1] = tau * b * delta[i]
                    }
                }
            }

            let firstX = leadingBandInset
            let lastX = leadingBandInset + span
            let plotLeft = max(plotHorizontalInset, firstX - 10)
            let plotRight = min(w - plotHorizontalInset, lastX + 10)
            let thirdStep = stepX / 3.0

            var path = Path()
            path.move(to: CGPoint(x: plotLeft, y: ys[0]))
            path.addLine(to: CGPoint(x: firstX, y: ys[0]))

            for i in 0..<(n - 1) {
                let x0 = leadingBandInset + CGFloat(i) * stepX
                let x1 = x0 + stepX
                let p0 = CGPoint(x: x0, y: ys[i])
                let p1 = CGPoint(x: x1, y: ys[i + 1])
                let c1 = CGPoint(x: p0.x + thirdStep, y: p0.y + m[i] * thirdStep)
                let c2 = CGPoint(x: p1.x - thirdStep, y: p1.y - m[i + 1] * thirdStep)
                path.addCurve(to: p1, control1: c1, control2: c2)
            }

            path.addLine(to: CGPoint(x: plotRight, y: ys[n - 1]))
            return path
        }
    }
}

/// Real native AppKit vertical `NSSlider` keeping the standard untouched `NSSliderCell` so macOS 26/27
/// renders its authentic Liquid Glass thumb (`_NSCoreHostingView<SliderWrapper>`) with real vertical
/// mouse tracking, paired with an always-blue lower-track backing layer for Droppy's non-activating panel.
struct NativeLiquidGlassVerticalSlider: NSViewRepresentable {
    let value: Double
    let range: ClosedRange<Double>
    let onDragBegan: @MainActor () -> Void
    let onPreview: @MainActor (Double) -> Void
    let onCommit: @MainActor (Double) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onDragBegan: onDragBegan,
            onPreview: onPreview,
            onCommit: onCommit
        )
    }

    func makeNSView(context: Context) -> EQNativeVerticalNSSlider {
        let slider = EQNativeVerticalNSSlider(frame: NSRect(x: 0, y: 0, width: 22, height: 112))
        slider.minValue = range.lowerBound
        slider.maxValue = range.upperBound
        slider.doubleValue = value
        slider.target = context.coordinator
        slider.action = #selector(Coordinator.valueChanged(_:))
        slider.sendAction(on: [.leftMouseDown, .leftMouseDragged, .leftMouseUp])
        slider.updateBlueFillLayer()
        return slider
    }

    func updateNSView(_ nsView: EQNativeVerticalNSSlider, context: Context) {
        context.coordinator.onDragBegan = onDragBegan
        context.coordinator.onPreview = onPreview
        context.coordinator.onCommit = onCommit

        if nsView.minValue != range.lowerBound { nsView.minValue = range.lowerBound }
        if nsView.maxValue != range.upperBound { nsView.maxValue = range.upperBound }
        if nsView.isUserDragging && (NSEvent.pressedMouseButtons & 1) == 0 {
            nsView.isUserDragging = false
        }
        if !nsView.isUserDragging && abs(nsView.doubleValue - value) > 0.01 {
            nsView.doubleValue = value
        }
        nsView.updateBlueFillLayer()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: EQNativeVerticalNSSlider, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 22
        let height = proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? 112
        return CGSize(width: width, height: height)
    }

    @MainActor
    final class Coordinator: NSObject {
        var onDragBegan: @MainActor () -> Void
        var onPreview: @MainActor (Double) -> Void
        var onCommit: @MainActor (Double) -> Void
        private var releaseWatchTask: Task<Void, Never>?

        init(
            onDragBegan: @escaping @MainActor () -> Void,
            onPreview: @escaping @MainActor (Double) -> Void,
            onCommit: @escaping @MainActor (Double) -> Void
        ) {
            self.onDragBegan = onDragBegan
            self.onPreview = onPreview
            self.onCommit = onCommit
        }

        deinit {
            releaseWatchTask?.cancel()
        }

        @objc func valueChanged(_ sender: EQNativeVerticalNSSlider) {
            let val = sender.doubleValue
            sender.updateBlueFillLayer()

            let eventType = NSApp.currentEvent?.type
            switch eventType {
            case .leftMouseDown, .leftMouseDragged:
                if !sender.isUserDragging {
                    sender.isUserDragging = true
                    onDragBegan()
                }
                onPreview(val)
                armReleaseWatch(for: sender)

            case .leftMouseUp:
                releaseWatchTask?.cancel()
                releaseWatchTask = nil
                sender.isUserDragging = false
                onCommit(val)

            default:
                releaseWatchTask?.cancel()
                releaseWatchTask = nil
                sender.isUserDragging = false
                onCommit(val)
            }
        }

        /// Safety net in case macOS 26/27's hosted slider wrapper finishes mouse tracking without sending
        /// a trailing action on mouse-up when the pointer didn't move on the final frame.
        private func armReleaseWatch(for slider: EQNativeVerticalNSSlider) {
            releaseWatchTask?.cancel()
            releaseWatchTask = Task { @MainActor [weak self, weak slider] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 60_000_000)
                    guard !Task.isCancelled, let self, let slider else { return }
                    guard slider.isUserDragging else { return }
                    if (NSEvent.pressedMouseButtons & 1) == 0 {
                        slider.isUserDragging = false
                        slider.updateBlueFillLayer()
                        self.onCommit(slider.doubleValue)
                        return
                    }
                }
            }
        }
    }
}

final class EQNativeVerticalNSSlider: NSSlider {
    var isUserDragging: Bool = false
    private let blueFillLayer = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        isVertical = true
        sliderType = .linear
        numberOfTickMarks = 0
        isContinuous = true
        controlSize = .small
        appearance = NSAppearance(named: .darkAqua)
        trackFillColor = NSColor(srgbRed: 0.0, green: 0.46, blue: 1.0, alpha: 1.0)
        if #available(macOS 26.0, *) {
            tintProminence = .primary
        }
        wantsLayer = true
        blueFillLayer.backgroundColor = NSColor(srgbRed: 0.0, green: 0.42, blue: 1.0, alpha: 1.0).cgColor
        blueFillLayer.zPosition = -1
        blueFillLayer.actions = [
            "position": NSNull(),
            "bounds": NSNull(),
            "frame": NSNull(),
            "hidden": NSNull(),
            "cornerRadius": NSNull()
        ]
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func layout() {
        super.layout()
        updateBlueFillLayer()
    }

    func updateBlueFillLayer() {
        guard let rootLayer = layer, let sliderCell = cell as? NSSliderCell else { return }
        if blueFillLayer.superlayer == nil {
            rootLayer.insertSublayer(blueFillLayer, at: 0)
        }
        let bar = sliderCell.barRect(flipped: isFlipped)
        let knob = sliderCell.knobRect(flipped: isFlipped)
        let span = max(maxValue - minValue, 0.0001)
        let frac = CGFloat(min(max((doubleValue - minValue) / span, 0), 1))
        let trackW: CGFloat = 4.0
        let x = bar.midX - trackW * 0.5
        // Compute thumb center directly from `doubleValue` instead of stale `knobRect.midY`
        // so programmatic resets snap the blue fill in 0ms lockstep with the native thumb.
        let knobH = max(knob.height, 18.0)
        let travelMinY = bar.minY + knobH * 0.5
        let travelMaxY = max(bar.maxY - knobH * 0.5, travelMinY)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        blueFillLayer.removeAllAnimations()
        if frac <= 0.005 || bar.height <= 0 {
            blueFillLayer.isHidden = true
        } else {
            let fillRect: CGRect
            if isFlipped {
                let topY = travelMaxY - frac * (travelMaxY - travelMinY)
                fillRect = CGRect(x: x, y: topY, width: trackW, height: max(bar.maxY - topY, 0))
            } else {
                let topY = travelMinY + frac * (travelMaxY - travelMinY)
                fillRect = CGRect(x: x, y: bar.minY, width: trackW, height: max(topY - bar.minY, 0))
            }
            blueFillLayer.isHidden = false
            blueFillLayer.frame = fillRect
            blueFillLayer.cornerRadius = trackW * 0.5
        }
        CATransaction.commit()
    }
}

/// Animatable EQ curve shape so the curve and all three handles spring-glide in 100% GPU lockstep.
private struct EQCurveShape: Shape {
    var lowDB: Double
    var midDB: Double
    var highDB: Double
    let plotHorizontalInset: CGFloat
    let verticalInset: CGFloat

    var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { AnimatablePair(lowDB, AnimatablePair(midDB, highDB)) }
        set {
            lowDB = newValue.first
            midDB = newValue.second.first
            highDB = newValue.second.second
        }
    }

    private func yPos(forDB db: Double, in height: CGFloat) -> CGFloat {
        let usable = max(height - verticalInset * 2, 1)
        let normalized = (DropletThreeBandEQ.maxDB - db) / (DropletThreeBandEQ.maxDB - DropletThreeBandEQ.minDB)
        return verticalInset + CGFloat(normalized) * usable
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let plotLeft = plotHorizontalInset
        let plotRight = max(w - plotHorizontalInset, plotLeft + 1)

        let pLow = CGPoint(x: 0.20 * w, y: yPos(forDB: lowDB, in: h))
        let pMid = CGPoint(x: 0.50 * w, y: yPos(forDB: midDB, in: h))
        let pHigh = CGPoint(x: 0.80 * w, y: yPos(forDB: highDB, in: h))

        var curvePath = Path()
        curvePath.move(to: CGPoint(x: plotLeft, y: pLow.y))
        curvePath.addLine(to: pLow)

        let midLM = (pLow.x + pMid.x) * 0.5
        curvePath.addCurve(
            to: pMid,
            control1: CGPoint(x: midLM, y: pLow.y),
            control2: CGPoint(x: midLM, y: pMid.y)
        )

        let midMH = (pMid.x + pHigh.x) * 0.5
        curvePath.addCurve(
            to: pHigh,
            control1: CGPoint(x: midMH, y: pMid.y),
            control2: CGPoint(x: midMH, y: pHigh.y)
        )

        curvePath.addLine(to: CGPoint(x: plotRight, y: pHigh.y))
        return curvePath
    }
}

/// 1:1 Apple AirPods EQ slider handle:
/// - Resting ("Slider not pressed"): crisp solid dot matching the curve height color with #111111 cutout border
/// - Pressed ("When the slider is pressed it turns to a liquid glass slider"): morphs into Apple's actual
///   native macOS 26/27 Liquid Glass optical lens (`NSGlassEffectView`, `.clear` style) that refracts the live
///   waveform and EQ curve underneath in real time.
private struct EQBandHandleThumb: View {
    let color: Color
    let isPressed: Bool
    let isHovered: Bool
    var isCompact: Bool = false

    private var dotDiameter: CGFloat {
        isCompact ? 9.5 : 13
    }

    private var borderWidth: CGFloat {
        isCompact ? 1.8 : 2.2
    }

    private var glassDiameter: CGFloat {
        isCompact ? 22 : 26
    }

    var body: some View {
        ZStack {
            // Resting solid colored dot
            Circle()
                .fill(color)
                .frame(width: dotDiameter, height: dotDiameter)
                .overlay(
                    Circle()
                        .stroke(AudioMixerPalette.eqCardCharcoal, lineWidth: borderWidth)
                )
                .scaleEffect(isPressed ? 0.72 : (isHovered ? 1.12 : 1.0))
                .opacity(isPressed ? 0.0 : 1.0)

            // Actual native macOS 26/27 Liquid Glass slider thumb (only mounted while pressed so idle cost is zero)
            if isPressed {
                NativeLiquidGlassCircleView()
                    .frame(width: glassDiameter, height: glassDiameter)
                    .transition(.scale(scale: 0.84).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.14), value: isPressed)
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

/// Native Apple Liquid Glass circle backed by AppKit's `NSGlassEffectView` (`.clear` optical refraction)
/// on macOS 26+ with `.ultraThinMaterial` fallback on macOS 14–15.
private struct NativeLiquidGlassCircleView: View {
    var body: some View {
        if #available(macOS 26.0, *) {
            NativeGlassCircleRepresentable()
                .allowsHitTesting(false)
        } else {
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(
                    Circle()
                        .strokeBorder(Color.white.opacity(0.38), lineWidth: 0.75)
                )
                .allowsHitTesting(false)
        }
    }
}

@available(macOS 26.0, *)
private struct NativeGlassCircleRepresentable: NSViewRepresentable {
    func makeNSView(context: Context) -> PassiveCircularGlassView {
        let view = PassiveCircularGlassView()
        view.style = .clear
        view.tintColor = nil
        view.cornerRadius = 13
        if #available(macOS 27.0, *) {
            view.effectIsInteractive = true
        }
        return view
    }

    func updateNSView(_ nsView: PassiveCircularGlassView, context: Context) {
        nsView.style = .clear
        nsView.tintColor = nil
        let radius = min(nsView.bounds.width, nsView.bounds.height) * 0.5
        if radius > 0 {
            nsView.cornerRadius = radius
        }
    }
}

@available(macOS 26.0, *)
private final class PassiveCircularGlassView: NSGlassEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func layout() {
        super.layout()
        let radius = min(bounds.width, bounds.height) * 0.5
        if radius > 0 {
            cornerRadius = radius
        }
    }
}

// MARK: - Native AppKit Slider Interaction & Non-IBeam Cursor Surface

/// Native AppKit hit/drag/cursor surface for volume slider pills:
/// - Accepts first mouse click even in non-activating floating panels (`acceptsFirstMouse = true`).
/// - Uses `.activeAlways` cursor tracking so an underlying editor's I-beam cursor never leaks onto a pill.
/// - Excludes compact trailing button bounds (`excludedButtonFrame`) and right-click/Control-click so
///   routing menus, EQ toggles, and `.dropletContextMenu` always work seamlessly.
/// - Forwards trackpad/mouse `scrollWheel(with:)` untouched to any enclosing `ScrollView`.
private struct PillSliderInteractionView: NSViewRepresentable {
    let isInteractive: Bool
    let clickSelectsWhenInactive: Bool
    let excludedButtonFrames: [CGRect]
    let onPreviewRatio: @MainActor (Double) -> Void
    let onCommitRatio: @MainActor (Double) -> Void
    let onClickInactive: @MainActor () -> Void
    var enableDoubleClick: Bool = false
    var onDoubleClick: @MainActor () -> Void = {}

    func makeNSView(context: Context) -> PillSliderInteractionNSView {
        let view = PillSliderInteractionNSView(frame: .zero)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: PillSliderInteractionNSView, context: Context) {
        let cursorRegionChanged = nsView.isInteractive != isInteractive
            || nsView.excludedButtonFrames != excludedButtonFrames
        let excludedEmptyChanged = nsView.excludedButtonFrames.isEmpty != excludedButtonFrames.isEmpty
        nsView.isInteractive = isInteractive
        nsView.clickSelectsWhenInactive = clickSelectsWhenInactive
        nsView.excludedButtonFrames = excludedButtonFrames
        nsView.onPreviewRatio = onPreviewRatio
        nsView.onCommitRatio = onCommitRatio
        nsView.onClickInactive = onClickInactive
        nsView.enableDoubleClick = enableDoubleClick
        nsView.onDoubleClick = onDoubleClick
        if excludedEmptyChanged {
            nsView.updateTrackingAreas()
        }
        if cursorRegionChanged {
            nsView.resetCursorCache()
            nsView.window?.invalidateCursorRects(for: nsView)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PillSliderInteractionNSView, context: Context) -> CGSize? {
        CGSize(
            width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 0,
            height: proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? 0
        )
    }
}

private final class PillSliderInteractionNSView: NSView {
    var isInteractive: Bool = true
    var clickSelectsWhenInactive: Bool = false
    var excludedButtonFrames: [CGRect] = []
    var onPreviewRatio: (@MainActor (Double) -> Void)?
    var onCommitRatio: (@MainActor (Double) -> Void)?
    var onClickInactive: (@MainActor () -> Void)?
    var enableDoubleClick: Bool = false
    var onDoubleClick: (@MainActor () -> Void)?

    private var trackingArea: NSTrackingArea?
    private var isTrackingDrag = false
    private var didStartScrubbing = false
    private var dragStartX: CGFloat = 0
    private var lastRatio: Double?
    private var lastSetCursorWasHand: Bool?

    func resetCursorCache() {
        lastSetCursorWasHand = nil
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        isInteractive
    }

    private func isPointExcluded(_ local: NSPoint) -> Bool {
        excludedButtonFrames.contains(where: { $0.contains(local) })
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isInteractive, !isHidden else { return nil }
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }

        if let event = NSApp.currentEvent {
            switch event.type {
            case .rightMouseDown, .rightMouseUp:
                return nil
            case .leftMouseDown where event.modifierFlags.contains(.control),
                 .leftMouseUp where event.modifierFlags.contains(.control):
                return nil
            default:
                break
            }
        }

        if isPointExcluded(local) {
            return nil
        }

        return self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect]
        if !excludedButtonFrames.isEmpty {
            options.insert(.mouseMoved)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: options,
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard isInteractive, bounds.width > 0, bounds.height > 0 else { return }
        addCursorRect(bounds, cursor: .pointingHand)
        for excluded in excludedButtonFrames {
            let clamped = excluded.intersection(bounds)
            if !clamped.isEmpty {
                addCursorRect(clamped, cursor: .arrow)
            }
        }
    }

    private func setCursor(isHand: Bool, force: Bool = false) {
        guard force || lastSetCursorWasHand != isHand else { return }
        lastSetCursorWasHand = isHand
        if isHand {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    private func updateCursor(for event: NSEvent, force: Bool = false) {
        guard isInteractive else { return }
        if isTrackingDrag {
            setCursor(isHand: true, force: force)
            return
        }
        let local = convert(event.locationInWindow, from: nil)
        setCursor(isHand: !isPointExcluded(local), force: force)
    }

    override func mouseEntered(with event: NSEvent) {
        updateCursor(for: event, force: true)
    }

    override func mouseMoved(with event: NSEvent) {
        updateCursor(for: event)
    }

    override func cursorUpdate(with event: NSEvent) {
        updateCursor(for: event, force: true)
    }

    override func mouseExited(with event: NSEvent) {
        lastSetCursorWasHand = nil
        if !isTrackingDrag {
            NSCursor.arrow.set()
        }
    }

    private func sliderRatio(for x: CGFloat) -> Double {
        let width = max(bounds.width, 1)
        let raw = min(max(Double(x / width), 0), 1)
        if raw < 0.015 { return 0 }
        if raw > 0.985 { return 1 }
        return raw
    }

    override func mouseDown(with event: NSEvent) {
        guard isInteractive else { return }
        if event.modifierFlags.contains(.control) {
            super.mouseDown(with: event)
            return
        }
        if enableDoubleClick, event.clickCount >= 2, let onDoubleClick {
            isTrackingDrag = false
            didStartScrubbing = false
            lastRatio = nil
            Task { @MainActor in
                onDoubleClick()
            }
            return
        }
        let local = convert(event.locationInWindow, from: nil)
        isTrackingDrag = true
        dragStartX = local.x
        NSCursor.pointingHand.set()

        if !clickSelectsWhenInactive {
            didStartScrubbing = true
            let r = sliderRatio(for: local.x)
            lastRatio = r
            onPreviewRatio?(r)
        } else {
            didStartScrubbing = false
            lastRatio = nil
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isTrackingDrag else { return }
        let local = convert(event.locationInWindow, from: nil)
        if !didStartScrubbing {
            guard abs(local.x - dragStartX) > 3 else { return }
            didStartScrubbing = true
        }
        NSCursor.pointingHand.set()
        let r = sliderRatio(for: local.x)
        lastRatio = r
        onPreviewRatio?(r)
    }

    override func mouseUp(with event: NSEvent) {
        guard isTrackingDrag else { return }
        let local = convert(event.locationInWindow, from: nil)
        let wasScrubbing = didStartScrubbing
        let fallbackRatio = lastRatio
        isTrackingDrag = false
        didStartScrubbing = false
        lastRatio = nil

        if wasScrubbing {
            onCommitRatio?(sliderRatio(for: local.x))
        } else if clickSelectsWhenInactive {
            onClickInactive?()
        } else if let fallbackRatio {
            onCommitRatio?(fallbackRatio)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil && isTrackingDrag {
            let pendingRatio = lastRatio
            isTrackingDrag = false
            didStartScrubbing = false
            lastRatio = nil
            if let pendingRatio {
                onCommitRatio?(pendingRatio)
            }
        }
        super.viewWillMove(toWindow: newWindow)
    }
}

/// Passive background cursor shield on the mixer container so an underlying editor's I-beam
/// cursor immediately clears to `.arrow` when entering non-slider areas of the notch panel,
/// without ever overriding `.pointingHand` on slider pills or blocking any clicks.
private struct NonIBeamCursorShield: NSViewRepresentable {
    func makeNSView(context: Context) -> NonIBeamCursorShieldNSView {
        NonIBeamCursorShieldNSView(frame: .zero)
    }

    func updateNSView(_ nsView: NonIBeamCursorShieldNSView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NonIBeamCursorShieldNSView, context: Context) -> CGSize? {
        CGSize(
            width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 0,
            height: proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? 0
        )
    }
}

private final class NonIBeamCursorShieldNSView: NSView {
    private var trackingArea: NSTrackingArea?

    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    private func clearIBeamIfNeeded() {
        let current = NSCursor.current
        if current == NSCursor.iBeam || current == NSCursor.iBeamCursorForVerticalLayout {
            NSCursor.arrow.set()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        clearIBeamIfNeeded()
    }

    override func cursorUpdate(with event: NSEvent) {
        clearIBeamIfNeeded()
    }
}

// MARK: - Zero-GPU Core Animation Live Waveform View (52 Pre-Allocated CALayers + 1 KB Shared Gradient Texture)

/// Renders the 52-bar mirrored multicolor FFT spectrum purely via 52 pre-allocated `CALayer` quads
/// sampling a static 1×256 px shared gradient `CGImage` via `contentsRect`.
/// - Zero SwiftUI `TimelineView` / `Canvas` / `AttributeGraph` / `Observation` ticks
/// - Zero RenderBox (`RBLayer`) or Metal (`MTLCommandBuffer` / `IOGPU`) submissions in Droppy (~0% GPU)
/// - Zero AppKit `NSView` relayout during animation
/// - Smooth 60 fps interpolation while active, drops to 5 Hz zero-commit idle when silent,
///   and stops completely (0 Hz) when occluded, hidden, minimized, or detached from a window.
struct DropletLiveWaveformLayerView: NSViewRepresentable {
    enum LayoutStyle: Equatable {
        case notchEQ(mode: DropletEQMode, plotHorizontalInset: CGFloat)
        case settingsPreview(horizontalInset: CGFloat)
    }

    let engine: DropletAudioEngine
    let target: DropletAudioEngine.EQTarget
    let isPreview: Bool
    let isWidgetVisible: Bool
    let layoutStyle: LayoutStyle
    var onWindowVisibilityChanged: (@MainActor (Bool) -> Void)? = nil

    func makeNSView(context: Context) -> DropletLiveWaveformNSView {
        let view = DropletLiveWaveformNSView(frame: .zero)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: DropletLiveWaveformNSView, context: Context) {
        nsView.configure(
            engine: engine,
            target: target,
            isPreview: isPreview,
            isHostVisible: isWidgetVisible,
            layoutStyle: layoutStyle,
            onWindowVisibilityChanged: onWindowVisibilityChanged
        )
    }

    static func dismantleNSView(_ nsView: DropletLiveWaveformNSView, coordinator: ()) {
        nsView.teardown()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DropletLiveWaveformNSView, context: Context) -> CGSize? {
        CGSize(
            width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 0,
            height: proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? 0
        )
    }
}

final class DropletLiveWaveformNSView: NSView {
    private static let barCount = DropletThreeBandEQ.spectrumBarCount

    private static let disabledActions: [String: CAAction] = [
        "bounds": NSNull(),
        "position": NSNull(),
        "frame": NSNull(),
        "contentsRect": NSNull(),
        "hidden": NSNull(),
        "cornerRadius": NSNull(),
        "opacity": NSNull()
    ]

    /// Static 1×256 px 1D vertical gradient texture (1 KB total, shared across all waveform views).
    private static let sharedGradientImage: CGImage? = {
        let height = 256
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: 1,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }

        let colors: [CGColor] = [
            CGColor(colorSpace: colorSpace, components: [253.0 / 255.0, 179.0 / 255.0,  76.0 / 255.0, 1.0])!, // #FDB34C
            CGColor(colorSpace: colorSpace, components: [234.0 / 255.0, 255.0 / 255.0, 100.0 / 255.0, 1.0])!, // #EAFF64
            CGColor(colorSpace: colorSpace, components: [ 39.0 / 255.0, 249.0 / 255.0, 153.0 / 255.0, 1.0])!, // #27F999
            CGColor(colorSpace: colorSpace, components: [106.0 / 255.0, 249.0 / 255.0, 255.0 / 255.0, 1.0])!, // #6AF9FF
            CGColor(colorSpace: colorSpace, components: [  0.0 / 255.0, 178.0 / 255.0, 255.0 / 255.0, 1.0])!, // #00B2FF
            CGColor(colorSpace: colorSpace, components: [106.0 / 255.0, 249.0 / 255.0, 255.0 / 255.0, 1.0])!, // #6AF9FF
            CGColor(colorSpace: colorSpace, components: [ 39.0 / 255.0, 249.0 / 255.0, 153.0 / 255.0, 1.0])!, // #27F999
            CGColor(colorSpace: colorSpace, components: [234.0 / 255.0, 255.0 / 255.0, 100.0 / 255.0, 1.0])!, // #EAFF64
            CGColor(colorSpace: colorSpace, components: [253.0 / 255.0, 179.0 / 255.0,  76.0 / 255.0, 1.0])!  // #FDB34C
        ]
        let locations: [CGFloat] = [0.000, 0.125, 0.250, 0.375, 0.500, 0.625, 0.750, 0.875, 1.000]
        guard let gradient = CGGradient(
            colorsSpace: colorSpace,
            colors: colors as CFArray,
            locations: locations
        ) else { return nil }

        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0, y: 0),
            end: CGPoint(x: 0, y: CGFloat(height)),
            options: []
        )
        return ctx.makeImage()
    }()

    private weak var engine: DropletAudioEngine?
    private var target: DropletAudioEngine.EQTarget = .master
    private var isPreview: Bool = false
    private var isHostVisible: Bool = true
    private var layoutStyle: DropletLiveWaveformLayerView.LayoutStyle = .notchEQ(mode: .basic, plotHorizontalInset: 12)
    private var onWindowVisibilityChanged: (@MainActor (Bool) -> Void)?

    private var barLayers: [CALayer] = []
    private var lastHeights = [CGFloat](repeating: -1, count: barCount)
    private var lastHidden = [Bool](repeating: true, count: barCount)
    private let scratch = DropletSpectrumScratchBuffer()

    // Cached layout geometry (recomputed only on bounds / style change)
    private var cachedBoundsSize: CGSize = .zero
    private var cachedLayoutStyle: DropletLiveWaveformLayerView.LayoutStyle?
    private var cachedBarWidth: CGFloat = 2.8
    private var cachedMaxBarSpan: CGFloat = 1
    private var cachedMinBarHeight: CGFloat = 3.92

    nonisolated(unsafe) private var timer: Timer?
    private var isIdlePolling = false
    private var lastReportedVisibility: Bool?
    nonisolated(unsafe) private var windowObservers: [NSObjectProtocol] = []

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupLayers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupLayers()
    }

    deinit {
        timer?.invalidate()
        timer = nil
        for obs in windowObservers {
            NotificationCenter.default.removeObserver(obs)
        }
        windowObservers.removeAll()
    }

    func teardown() {
        stopTimer()
        removeWindowObservers()
        reportVisibility(false)
    }

    private func setupLayers() {
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        let root = CALayer()
        root.actions = Self.disabledActions
        self.layer = root

        let gradImg = Self.sharedGradientImage
        barLayers.reserveCapacity(Self.barCount)
        for _ in 0..<Self.barCount {
            let bar = CALayer()
            bar.contents = gradImg
            bar.contentsGravity = .resize
            bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            bar.masksToBounds = true
            bar.isOpaque = false
            bar.allowsEdgeAntialiasing = false
            bar.actions = Self.disabledActions
            bar.isHidden = true
            root.addSublayer(bar)
            barLayers.append(bar)
        }
    }

    func configure(
        engine: DropletAudioEngine,
        target: DropletAudioEngine.EQTarget,
        isPreview: Bool,
        isHostVisible: Bool,
        layoutStyle: DropletLiveWaveformLayerView.LayoutStyle,
        onWindowVisibilityChanged: (@MainActor (Bool) -> Void)?
    ) {
        let styleChanged = self.layoutStyle != layoutStyle
        let previewChanged = self.isPreview != isPreview
        let targetChanged = self.target != target

        self.engine = engine
        self.target = target
        self.isPreview = isPreview
        self.isHostVisible = isHostVisible
        self.layoutStyle = layoutStyle
        self.onWindowVisibilityChanged = onWindowVisibilityChanged

        if styleChanged {
            updateBarGeometry(force: true)
        }
        if isPreview {
            stopTimer()
            renderStaticPreviewIfNeeded()
        } else {
            if previewChanged || targetChanged {
                for i in 0..<Self.barCount {
                    lastHeights[i] = -1
                }
            }
            syncPlaybackState()
        }
    }

    override func layout() {
        super.layout()
        updateBarGeometry(force: false)
        if isPreview {
            renderStaticPreviewIfNeeded()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        removeWindowObservers()
        if newWindow == nil {
            stopTimer()
            reportVisibility(false)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        installWindowObservers()
        if isPreview {
            renderStaticPreviewIfNeeded()
        } else {
            syncPlaybackState()
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        syncPlaybackState()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        syncPlaybackState()
    }

    private func installWindowObservers() {
        removeWindowObservers()
        guard let win = window else { return }
        let nc = NotificationCenter.default
        let names: [NSNotification.Name] = [
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.willCloseNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification
        ]
        windowObservers = names.map { name in
            nc.addObserver(forName: name, object: win, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.syncPlaybackState()
                }
            }
        }
    }

    private func removeWindowObservers() {
        let nc = NotificationCenter.default
        for obs in windowObservers {
            nc.removeObserver(obs)
        }
        windowObservers.removeAll()
    }

    private var isEffectivelyVisible: Bool {
        guard isHostVisible, !isHiddenOrHasHiddenAncestor, let win = window else { return false }
        guard win.isVisible, !win.isMiniaturized else { return false }
        return win.occlusionState.contains(.visible)
    }

    private func reportVisibility(_ visible: Bool) {
        guard lastReportedVisibility != visible else { return }
        lastReportedVisibility = visible
        onWindowVisibilityChanged?(visible)
    }

    private func syncPlaybackState() {
        guard !isPreview else {
            stopTimer()
            return
        }
        let visible = isEffectivelyVisible
        reportVisibility(visible)
        if visible {
            if timer == nil {
                startTimer(idle: false)
                tick()
            }
        } else {
            stopTimer()
        }
    }

    private func startTimer(idle: Bool) {
        timer?.invalidate()
        isIdlePolling = idle
        let interval: TimeInterval = idle ? 0.20 : (1.0 / 60.0)
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        t.tolerance = idle ? 0.05 : 0.002
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
        isIdlePolling = false
    }

    private func updateBarGeometry(force: Bool) {
        let size = bounds.size
        guard size.width > 1, size.height > 1 else { return }
        if !force && cachedBoundsSize == size && cachedLayoutStyle == layoutStyle { return }
        cachedBoundsSize = size
        cachedLayoutStyle = layoutStyle

        let w = size.width
        let h = size.height
        let midY = h * 0.5
        let targetBarWidth: CGFloat = 2.8
        let targetGap: CGFloat = 1.9
        let targetSpan = targetBarWidth * CGFloat(Self.barCount) + targetGap * CGFloat(Self.barCount - 1)

        let barWidth: CGFloat
        let gap: CGFloat
        let startX: CGFloat

        switch layoutStyle {
        case .notchEQ(let mode, let plotHorizontalInset):
            let plotLeft: CGFloat
            let plotRight: CGFloat
            if mode == .advanced {
                let leadingInset = max(20, w * 0.072)
                let trailingInset = max(36, w * 0.122)
                plotLeft = max(plotHorizontalInset, leadingInset - 5)
                plotRight = min(w - plotHorizontalInset, (w - trailingInset) + 5)
            } else {
                plotLeft = plotHorizontalInset
                plotRight = max(w - plotHorizontalInset, plotLeft + 1)
            }
            let plotWidth = max(plotRight - plotLeft, 1)
            let scale = (mode == .advanced || plotWidth < targetSpan) ? (plotWidth / targetSpan) : 1.0
            barWidth = targetBarWidth * scale
            gap = targetGap * scale
            let totalBarsWidth = barWidth * CGFloat(Self.barCount) + gap * CGFloat(Self.barCount - 1)
            startX = mode == .advanced
                ? (plotLeft + (plotWidth - totalBarsWidth) * 0.5)
                : ((w - totalBarsWidth) * 0.5)

        case .settingsPreview(let horizontalInset):
            let plotWidth = max(w - horizontalInset * 2, 1)
            let scale = plotWidth < targetSpan ? (plotWidth / targetSpan) : 1.0
            barWidth = targetBarWidth * scale
            gap = targetGap * scale
            let totalBarsWidth = barWidth * CGFloat(Self.barCount) + gap * CGFloat(Self.barCount - 1)
            startX = (w - totalBarsWidth) * 0.5
        }

        cachedBarWidth = barWidth
        cachedMaxBarSpan = max(h - 10, 1)
        cachedMinBarHeight = barWidth * 1.4
        let stepX = barWidth + gap
        let halfBarW = barWidth * 0.5

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for i in 0..<Self.barCount {
            let bar = barLayers[i]
            bar.position = CGPoint(x: startX + CGFloat(i) * stepX + halfBarW, y: midY)
            bar.cornerRadius = halfBarW
            lastHeights[i] = -1
        }
        CATransaction.commit()
    }

    private func renderStaticPreviewIfNeeded() {
        updateBarGeometry(force: false)
        guard cachedBoundsSize.width > 1, cachedBoundsSize.height > 1 else { return }
        applySpectrum(DropletThreeBandEQ.defaultSpectrumFloat)
    }

    private func tick() {
        guard isEffectivelyVisible else {
            syncPlaybackState()
            return
        }
        guard let engine else { return }
        guard cachedBoundsSize.width > 1, cachedBoundsSize.height > 1 else {
            updateBarGeometry(force: false)
            return
        }

        let hasSignal = engine.copyLiveSpectrum(
            for: target,
            isPreview: false,
            into: &scratch.target
        )
        let anyVisible = scratch.advance(
            at: Date(),
            hasSignal: hasSignal,
            immediate: false
        )

        if anyVisible {
            if isIdlePolling {
                startTimer(idle: false)
            }
            applySpectrum(scratch.display)
        } else {
            hideAllBarsIfNeeded()
            if !isIdlePolling {
                startTimer(idle: true)
            }
        }
    }

    private func hideAllBarsIfNeeded() {
        var needsCommit = false
        for i in 0..<Self.barCount where !lastHidden[i] {
            needsCommit = true
            break
        }
        guard needsCommit else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for i in 0..<Self.barCount where !lastHidden[i] {
            barLayers[i].isHidden = true
            lastHidden[i] = true
            lastHeights[i] = 0
        }
        CATransaction.commit()
    }

    private func applySpectrum(_ spectrum: [Float]) {
        let barW = cachedBarWidth
        let maxSpan = cachedMaxBarSpan
        let minH = cachedMinBarHeight
        let invMaxSpan = 1.0 / maxSpan
        let count = min(spectrum.count, Self.barCount)

        // First pass: check whether any bar actually changed enough to warrant a CATransaction
        var anyDirty = false
        for i in 0..<count {
            let energy = spectrum[i]
            if energy <= 0.014 {
                if !lastHidden[i] { anyDirty = true; break }
            } else {
                let clamped = min(max(energy, 0.0), 1.0)
                let h = max(minH, CGFloat(clamped) * maxSpan)
                if lastHidden[i] || abs(h - lastHeights[i]) >= 0.25 {
                    anyDirty = true
                    break
                }
            }
        }
        guard anyDirty else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for i in 0..<count {
            let energy = spectrum[i]
            let bar = barLayers[i]
            if energy <= 0.014 {
                if !lastHidden[i] {
                    bar.isHidden = true
                    lastHidden[i] = true
                    lastHeights[i] = 0
                }
                continue
            }
            let clamped = min(max(energy, 0.0), 1.0)
            let h = max(minH, CGFloat(clamped) * maxSpan)
            if !lastHidden[i] && abs(h - lastHeights[i]) < 0.25 {
                continue
            }
            let hFrac = min(max(h * invMaxSpan, 0.001), 1.0)
            if lastHidden[i] {
                bar.isHidden = false
                lastHidden[i] = false
            }
            bar.bounds = CGRect(x: 0, y: 0, width: barW, height: h)
            bar.contentsRect = CGRect(x: 0, y: 0.5 - hFrac * 0.5, width: 1.0, height: hFrac)
            lastHeights[i] = h
        }
        CATransaction.commit()
    }
}

// MARK: - Palette

private enum AudioMixerPalette {
    static let boostAmber = Color(red: 0.96, green: 0.58, blue: 0.06)
    static let boostAmberFill = Color(red: 0.84, green: 0.46, blue: 0.07)
    static let boostAmberText = Color(red: 1.0, green: 0.68, blue: 0.18)
    static let boostDarkTrack = Color(red: 0.26, green: 0.16, blue: 0.04)
    static let muteRed = Color(red: 1.0, green: 0.34, blue: 0.34)
    static let eqBlue = Color(red: 0.05, green: 0.48, blue: 1.0)

    // Exact 1:1 Holy Reference PDF palette
    static let eqCardCharcoal = Color(red: 17.0 / 255.0, green: 17.0 / 255.0, blue: 17.0 / 255.0) // #111111
    static let eqOrange  = Color(red: 253.0 / 255.0, green: 179.0 / 255.0, blue:  76.0 / 255.0)  // #FDB34C
    static let eqYellow  = Color(red: 234.0 / 255.0, green: 255.0 / 255.0, blue: 100.0 / 255.0)  // #EAFF64
    static let eqMint    = Color(red:  39.0 / 255.0, green: 249.0 / 255.0, blue: 153.0 / 255.0)  // #27F999
    static let eqCyan    = Color(red: 106.0 / 255.0, green: 249.0 / 255.0, blue: 255.0 / 255.0)  // #6AF9FF
    static let eqBlueLow = Color(red:   0.0 / 255.0, green: 178.0 / 255.0, blue: 255.0 / 255.0)  // #00B2FF
    static let eqMutedLabel = Color.white.opacity(0.38)
}
