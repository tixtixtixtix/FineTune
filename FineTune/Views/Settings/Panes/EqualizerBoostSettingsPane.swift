// FineTune/Views/Settings/Panes/EqualizerBoostSettingsPane.swift
import SwiftUI

@MainActor
struct EqualizerBoostSettingsPane: View {
    @Bindable var settings: SettingsManager
    @Bindable var audioEngine: AudioEngine
    let onSelectPreset: (UUID) -> Void

    @State private var previewEQ = ThreeBandEQSettings(lowDB: 3.0, midDB: -1.5, highDB: 4.5, isEnabled: true)
    @State private var newPresetName = ""

    private var unifiedLoudnessBinding: Binding<Bool> {
        Binding(
            get: {
                settings.appSettings.loudnessCompensationEnabled
                    && settings.appSettings.loudnessEqualizationEnabled
            },
            set: { enabled in
                settings.appSettings.setUnifiedLoudnessEnabled(enabled)
                audioEngine.setLoudnessCompensationEnabled(enabled)
                audioEngine.setLoudnessEqualizationEnabled(enabled)
            }
        )
    }

    var body: some View {
        SettingsPageHeader(pane: .equalizerBoost)

        // Untitled visual preview section directly beneath SettingsPageHeader
        Section {
            VStack(spacing: 10) {
                InteractiveThreeBandEQCanvas(
                    eq: $previewEQ,
                    spectrumBars: Self.sampleSpectrumBars
                )
                .frame(height: 156)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color(red: 17.0 / 255.0, green: 17.0 / 255.0, blue: 17.0 / 255.0))
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                HStack(spacing: 10) {
                    Text(
                        String(
                            format: "LOW %+.1f dB · MID %+.1f dB · HIGH %+.1f dB",
                            previewEQ.lowDB,
                            previewEQ.midDB,
                            previewEQ.highDB
                        )
                    )
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                    Spacer()

                    Button("Reset") {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            previewEQ = .flat
                        }
                    }
                    .buttonStyle(.bordered)
                    .pillButton()
                    .controlSize(.small)

                    Button("Save Preset") {
                        let name = newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let created = settings.createUserPreset(
                            name: name.isEmpty ? "Custom Curve" : name,
                            settings: previewEQ.toTenBandEQ()
                        )
                        newPresetName = ""
                        onSelectPreset(created.id)
                    }
                    .buttonStyle(.borderedProminent)
                    .pillButton()
                    .controlSize(.small)
                }
            }
            .padding(.vertical, 4)
        }

        Section("Boost Mode") {
            Toggle(isOn: $settings.appSettings.boostModeEnabled) {
                SettingsRowLabel("Enable 200% Boost Mode", systemImage: "bolt.fill")
            }
            .help("Extends volume sliders from 0–100% to 0–200% with an amber 100% midpoint indicator and RT-safe soft-knee limiting.")

            Toggle(isOn: unifiedLoudnessBinding) {
                SettingsRowLabel("Loudness compensation", systemImage: "ear.and.waveform")
            }
            .help("Applies ISO 226 equal-loudness contour compensation and gentle loudness leveling at low volumes.")

            Toggle(
                isOn: Binding(
                    get: { audioEngine.autoEQPreampEnabled },
                    set: { audioEngine.setAutoEQPreampEnabled($0) }
                )
            ) {
                SettingsRowLabel("AutoEQ headroom preamp", systemImage: "sparkles")
            }
            .help("Applies negative preamp headroom when AutoEQ headphone correction is active.")
        }

        Section("3-Band Equalizer") {
            LabeledContent {
                HStack(spacing: 8) {
                    Slider(
                        value: Binding(
                            get: { Double(previewEQ.lowDB) },
                            set: { previewEQ.lowDB = Float($0) }
                        ),
                        in: -12...12
                    )
                    .frame(maxWidth: 180)
                    SettingsValueText(String(format: "%+.0f dB", previewEQ.lowDB), width: 56)
                }
            } label: {
                SettingsRowLabel("Low band", systemImage: "dial.medium")
            }
            .help("Adjust bass frequencies (31 Hz – 250 Hz).")

            LabeledContent {
                HStack(spacing: 8) {
                    Slider(
                        value: Binding(
                            get: { Double(previewEQ.midDB) },
                            set: { previewEQ.midDB = Float($0) }
                        ),
                        in: -12...12
                    )
                    .frame(maxWidth: 180)
                    SettingsValueText(String(format: "%+.0f dB", previewEQ.midDB), width: 56)
                }
            } label: {
                SettingsRowLabel("Mid band", systemImage: "slider.vertical.3")
            }
            .help("Adjust vocal and midrange clarity (500 Hz – 2 kHz).")

            LabeledContent {
                HStack(spacing: 8) {
                    Slider(
                        value: Binding(
                            get: { Double(previewEQ.highDB) },
                            set: { previewEQ.highDB = Float($0) }
                        ),
                        in: -12...12
                    )
                    .frame(maxWidth: 180)
                    SettingsValueText(String(format: "%+.0f dB", previewEQ.highDB), width: 56)
                }
            } label: {
                SettingsRowLabel("High band", systemImage: "waveform")
            }
            .help("Adjust treble brilliance and air (4 kHz – 16 kHz).")
        }
    }

    private static let sampleSpectrumBars: [Double] = [
        0.94, 0.88, 0.78, 0.68, 0.56, 0.42, 0.30, 0.24, 0.34, 0.26,
        0.20, 0.28, 0.40, 0.32, 0.26, 0.44, 0.54, 0.46, 0.36, 0.42,
        0.58, 0.68, 0.50, 0.44, 0.76, 0.86, 0.70, 0.52, 0.60, 0.48,
        0.38, 0.54, 0.42, 0.34, 0.46, 0.52, 0.40, 0.32, 0.28, 0.36,
        0.30, 0.24, 0.28, 0.22, 0.26, 0.20, 0.24, 0.18, 0.22, 0.16,
        0.18, 0.14
    ]
}

/// Interactive native Apple AirPods-style 3-band Equalizer canvas shared with Settings preview.
struct InteractiveThreeBandEQCanvas: View {
    @Binding var eq: ThreeBandEQSettings
    var spectrumBars: [Double]

    @State private var activeBandIndex: Int?
    @State private var hoveredBandIndex: Int?

    private let controlXs: [CGFloat] = [0.20, 0.50, 0.80]
    private let labels: [String] = ["LOW", "MID", "HIGH"]
    private let plotHorizontalInset: CGFloat = 14
    private let verticalInset: CGFloat = 16

    private let backingDark = Color(red: 17.0 / 255.0, green: 17.0 / 255.0, blue: 17.0 / 255.0) // #111111
    private let eqOrange  = Color(red: 253.0 / 255.0, green: 179.0 / 255.0, blue:  76.0 / 255.0) // #FDB34C
    private let eqYellow  = Color(red: 234.0 / 255.0, green: 255.0 / 255.0, blue: 100.0 / 255.0) // #EAFF64
    private let eqMint    = Color(red:  39.0 / 255.0, green: 249.0 / 255.0, blue: 153.0 / 255.0) // #27F999
    private let eqCyan    = Color(red: 106.0 / 255.0, green: 249.0 / 255.0, blue: 255.0 / 255.0) // #6AF9FF
    private let eqBlueLow = Color(red:   0.0 / 255.0, green: 178.0 / 255.0, blue: 255.0 / 255.0) // #00B2FF
    private let mutedLabel = Color.white.opacity(0.38)

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                let height = max(geo.size.height, 1)

                ZStack {
                    Canvas { ctx, size in
                        let w = size.width
                        let h = size.height
                        let midY = h * 0.5
                        let plotLeft = plotHorizontalInset
                        let plotRight = max(w - plotHorizontalInset, plotLeft + 1)

                        let lowX = controlXs[0] * w
                        let midX = controlXs[1] * w
                        let highX = controlXs[2] * w

                        let pLow = CGPoint(x: lowX, y: yForGain(Double(eq.lowDB), height: h))
                        let pMid = CGPoint(x: midX, y: yForGain(Double(eq.midDB), height: h))
                        let pHigh = CGPoint(x: highX, y: yForGain(Double(eq.highDB), height: h))

                        // Subtle vertical MID zone backdrop
                        let zoneLeft = (lowX + midX) * 0.5
                        let zoneRight = (midX + highX) * 0.5
                        ctx.fill(
                            Path(CGRect(x: zoneLeft, y: 0, width: zoneRight - zoneLeft, height: h)),
                            with: .linearGradient(
                                Gradient(stops: [
                                    .init(color: .white.opacity(0.00), location: 0.00),
                                    .init(color: .white.opacity(0.05), location: 0.18),
                                    .init(color: .white.opacity(0.13), location: 0.50),
                                    .init(color: .white.opacity(0.05), location: 0.82),
                                    .init(color: .white.opacity(0.00), location: 1.00)
                                ]),
                                startPoint: CGPoint(x: midX, y: 0),
                                endPoint: CGPoint(x: midX, y: h)
                            )
                        )

                        // Three vertical dashed guide lines
                        let dashStyle = StrokeStyle(lineWidth: 1, lineCap: .butt, dash: [2.5, 3.5])
                        let dashGrad = Gradient(stops: [
                            .init(color: .white.opacity(0.00), location: 0.00),
                            .init(color: .white.opacity(0.22), location: 0.12),
                            .init(color: .white.opacity(0.22), location: 0.88),
                            .init(color: .white.opacity(0.00), location: 1.00)
                        ])
                        for xPos in [lowX, midX, highX] {
                            var dashed = Path()
                            dashed.move(to: CGPoint(x: xPos, y: 2))
                            dashed.addLine(to: CGPoint(x: xPos, y: h - 2))
                            ctx.stroke(
                                dashed,
                                with: .linearGradient(
                                    dashGrad,
                                    startPoint: CGPoint(x: xPos, y: 2),
                                    endPoint: CGPoint(x: xPos, y: h - 2)
                                ),
                                style: dashStyle
                            )
                        }

                        // High-density symmetric 9-stop multicolor capsule waveform bars
                        let count = max(spectrumBars.count, 52)
                        let plotW = max(plotRight - plotLeft, 1)
                        let gap: CGFloat = 1.9
                        let barW = min(max((plotW - gap * CGFloat(count - 1)) / CGFloat(count), 2.0), 2.8)
                        let totalW = barW * CGFloat(count) + gap * CGFloat(count - 1)
                        let startX = (w - totalW) * 0.5
                        let maxBarSpan = max(h - 10, 1)
                        let gradTopY = midY - maxBarSpan * 0.5
                        let gradBotY = midY + maxBarSpan * 0.5
                        let barGrad = Gradient(stops: [
                            .init(color: eqOrange,  location: 0.000),
                            .init(color: eqYellow,  location: 0.125),
                            .init(color: eqMint,    location: 0.250),
                            .init(color: eqCyan,    location: 0.375),
                            .init(color: eqBlueLow, location: 0.500),
                            .init(color: eqCyan,    location: 0.625),
                            .init(color: eqMint,    location: 0.750),
                            .init(color: eqYellow,  location: 0.875),
                            .init(color: eqOrange,  location: 1.000)
                        ])

                        for i in 0..<count {
                            let energy = i < spectrumBars.count ? spectrumBars[i] : 0.0
                            guard energy > 0.014 else { continue }
                            let x = startX + CGFloat(i) * (barW + gap)
                            let barH = max(barW * 1.4, CGFloat(min(energy, 1.0)) * maxBarSpan)
                            let rect = CGRect(x: x, y: midY - barH * 0.5, width: barW, height: barH)
                            ctx.fill(
                                Path(roundedRect: rect, cornerRadius: barW * 0.5),
                                with: .linearGradient(
                                    barGrad,
                                    startPoint: CGPoint(x: rect.midX, y: gradTopY),
                                    endPoint: CGPoint(x: rect.midX, y: gradBotY)
                                )
                            )
                        }

                        // Exact dot-intersecting curve with inset flat shelves and horizontal-tangent cubics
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

                        ctx.stroke(
                            curvePath,
                            with: .color(backingDark.opacity(0.92)),
                            style: StrokeStyle(lineWidth: 6.0, lineCap: .round, lineJoin: .round)
                        )
                        ctx.stroke(
                            curvePath,
                            with: .linearGradient(
                                Gradient(stops: [
                                    .init(color: eqOrange,  location: 0.00),
                                    .init(color: eqYellow,  location: 0.25),
                                    .init(color: eqMint,    location: 0.50),
                                    .init(color: eqCyan,    location: 0.75),
                                    .init(color: eqBlueLow, location: 1.00)
                                ]),
                                startPoint: CGPoint(x: 0, y: verticalInset),
                                endPoint: CGPoint(x: 0, y: h - verticalInset)
                            ),
                            style: StrokeStyle(lineWidth: 3.0, lineCap: .round, lineJoin: .round)
                        )
                    }

                    // Three AirPods-style control dots (morph to Liquid Glass orb on press)
                    ForEach(0..<3, id: \.self) { bandIndex in
                        let db = Double(gain(for: bandIndex))
                        let xPos = controlXs[bandIndex] * width
                        let yPos = yForGain(db, height: height)
                        let isPressed = activeBandIndex == bandIndex
                        let isHovered = hoveredBandIndex == bandIndex
                        let color = dotColor(forDB: db)

                        ZStack {
                            Circle()
                                .fill(color)
                                .frame(width: 13, height: 13)
                                .overlay(Circle().stroke(backingDark, lineWidth: 2.2))
                                .scaleEffect(isPressed ? 0.72 : (isHovered ? 1.12 : 1.0))
                                .opacity(isPressed ? 0.0 : 1.0)

                            if isPressed {
                                Group {
                                    if #available(macOS 26.0, *) {
                                        Color.clear
                                            .glassEffect(.clear.interactive(), in: Circle())
                                    } else {
                                        Circle()
                                            .fill(.ultraThinMaterial)
                                            .overlay(Circle().strokeBorder(Color.white.opacity(0.38), lineWidth: 0.75))
                                    }
                                }
                                .frame(width: 26, height: 26)
                                .allowsHitTesting(false)
                                .transition(.scale(scale: 0.52).combined(with: .opacity))
                            }
                        }
                        .animation(.spring(response: 0.22, dampingFraction: 0.74), value: isPressed)
                        .animation(.easeOut(duration: 0.14), value: isHovered)
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                        .position(x: xPos, y: yPos)
                        .onHover { hovering in
                            hoveredBandIndex = hovering ? bandIndex : (hoveredBandIndex == bandIndex ? nil : hoveredBandIndex)
                        }
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    activeBandIndex = bandIndex
                                    let clampedY = min(max(value.location.y, verticalInset), height - verticalInset)
                                    setGain(Float(gainForY(clampedY, height: height)), for: bandIndex)
                                }
                                .onEnded { _ in
                                    activeBandIndex = nil
                                }
                        )
                        .accessibilityLabel("\(labels[bandIndex]) EQ band")
                        .accessibilityValue(String(format: "%+.1f dB", db))
                    }
                }
            }
            .padding(.top, 8)

            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                ZStack {
                    ForEach(0..<3, id: \.self) { idx in
                        Text(labels[idx])
                            .font(.system(size: 10.5, weight: .medium))
                            .tracking(0.6)
                            .foregroundStyle(mutedLabel)
                            .position(x: controlXs[idx] * width, y: geo.size.height * 0.5)
                    }
                }
            }
            .frame(height: 18)
            .padding(.bottom, 8)
        }
    }

    private func dotColor(forDB db: Double) -> Color {
        let t = min(max((12.0 - db) / 24.0, 0), 1)
        let stops: [(Double, Double, Double)] = [
            (253.0 / 255.0, 179.0 / 255.0,  76.0 / 255.0),
            (234.0 / 255.0, 255.0 / 255.0, 100.0 / 255.0),
            ( 39.0 / 255.0, 249.0 / 255.0, 153.0 / 255.0),
            (106.0 / 255.0, 249.0 / 255.0, 255.0 / 255.0),
            (  0.0 / 255.0, 178.0 / 255.0, 255.0 / 255.0)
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

    private func yForGain(_ db: Double, height: CGFloat) -> CGFloat {
        let usable = max(height - verticalInset * 2, 1)
        let normalized = (12.0 - db) / 24.0
        return verticalInset + CGFloat(normalized) * usable
    }

    private func gainForY(_ y: CGFloat, height: CGFloat) -> Double {
        let usable = max(height - verticalInset * 2, 1)
        let normalized = Double((y - verticalInset) / usable)
        return min(max(12.0 - normalized * 24.0, -12.0), 12.0)
    }

    private func gain(for index: Int) -> Float {
        switch index {
        case 0: return eq.lowDB
        case 1: return eq.midDB
        default: return eq.highDB
        }
    }

    private func setGain(_ value: Float, for index: Int) {
        let clamped = ThreeBandEQSettings.clamp(value)
        switch index {
        case 0: eq.lowDB = clamped
        case 1: eq.midDB = clamped
        default: eq.highDB = clamped
        }
    }
}

/// Detail pane for a user-created dynamic EQ preset selected in the sidebar.
@MainActor
struct EQPresetDetailPane: View {
    @Bindable var settings: SettingsManager
    let preset: UserEQPreset
    let onDuplicate: () -> Void
    let onDelete: () -> Void

    @State private var editableName: String = ""

    private var threeBand: ThreeBandEQSettings {
        ThreeBandEQSettings.fromTenBandEQ(preset.settings)
    }

    var body: some View {
        SettingsPageHeader(
            pane: .eqPreset(preset.id),
            titleOverride: preset.name,
            subtitleOverride: "Saved equalizer curve"
        )

        Section("Preset") {
            LabeledContent {
                TextField("Preset name", text: $editableName)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
                    .onSubmit {
                        settings.updateUserPreset(id: preset.id, name: editableName)
                    }
            } label: {
                SettingsRowLabel("Name", systemImage: "waveform")
            }

            LabeledContent {
                Text(
                    String(
                        format: "LOW %+.1f · MID %+.1f · HIGH %+.1f dB",
                        threeBand.lowDB,
                        threeBand.midDB,
                        threeBand.highDB
                    )
                )
                .monospacedDigit()
                .foregroundStyle(.secondary)
            } label: {
                SettingsRowLabel("Curve summary", systemImage: "slider.vertical.3")
            }
        }

        Section("Actions") {
            LabeledContent {
                HStack(spacing: 8) {
                    Button("Duplicate", action: onDuplicate)
                        .buttonStyle(.bordered)
                        .pillButton()
                        .controlSize(.small)
                    Button("Remove", role: .destructive, action: onDelete)
                        .buttonStyle(.bordered)
                        .pillButton()
                        .controlSize(.small)
                        .tint(.red)
                }
            } label: {
                SettingsRowLabel("Manage preset", systemImage: "dial.medium")
            }
        }
        .onAppear { editableName = preset.name }
        .onChange(of: preset.id) { _, _ in editableName = preset.name }
    }
}
