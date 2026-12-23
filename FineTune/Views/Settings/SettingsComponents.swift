// FineTune/Views/Settings/SettingsComponents.swift
import AppKit
import SwiftUI

// MARK: - Custom Icon Composer Icon View

/// Renders a bespoke Icon Composer asset from the bundle (`SettingsIcon<Pane>`), falling back
/// cleanly to a verified macOS 14+ SF Symbol when compiled assets are absent (e.g., headless tests).
struct SettingsCustomIconView: View {
    let assetName: String
    let fallbackSymbol: String
    let size: CGFloat
    var dimmed: Bool = false

    init(
        assetName: String,
        fallbackSymbol: String,
        size: CGFloat,
        dimmed: Bool = false
    ) {
        self.assetName = assetName
        self.fallbackSymbol = fallbackSymbol
        self.size = size
        self.dimmed = dimmed
    }

    init(pane: SettingsPane, size: CGFloat, dimmed: Bool = false) {
        self.assetName = pane.iconAssetName
        self.fallbackSymbol = pane.fallbackSymbolName
        self.size = size
        self.dimmed = dimmed
    }

    private func resolvedImage() -> NSImage? {
        if let image = NSImage(named: assetName) {
            return image
        }
        if let image = Bundle.main.image(forResource: assetName) {
            return image
        }
        return nil
    }

    var body: some View {
        Group {
            if let image = resolvedImage() {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.56, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: size, height: size)
            }
        }
        .frame(width: size, height: size)
        .saturation(dimmed ? 0.15 : 1.0)
        .opacity(dimmed ? 0.48 : 1.0)
        .accessibilityHidden(true)
    }
}

// MARK: - Sidebar Row

/// Standard sidebar row: 22x22 Liquid Glass icon + 13pt medium single-line title.
struct SettingsSidebarRow: View {
    let title: String
    let assetName: String
    let fallbackSymbol: String
    var dimmed: Bool = false

    init(pane: SettingsPane, titleOverride: String? = nil, dimmed: Bool = false) {
        self.title = titleOverride ?? pane.title
        self.assetName = pane.iconAssetName
        self.fallbackSymbol = pane.fallbackSymbolName
        self.dimmed = dimmed
    }

    var body: some View {
        HStack(spacing: 9) {
            SettingsCustomIconView(
                assetName: assetName,
                fallbackSymbol: fallbackSymbol,
                size: 22,
                dimmed: dimmed
            )
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(dimmed ? .secondary : .primary)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Page Header

/// Centered header placed as the first `Section` of every Settings detail pane.
struct SettingsPageHeader: View {
    let title: String
    let subtitle: String?
    let assetName: String
    let fallbackSymbol: String
    var dimmed: Bool = false

    init(
        pane: SettingsPane,
        titleOverride: String? = nil,
        subtitleOverride: String? = nil,
        dimmed: Bool = false
    ) {
        self.title = titleOverride ?? pane.title
        self.subtitle = subtitleOverride ?? pane.subtitle
        self.assetName = pane.iconAssetName
        self.fallbackSymbol = pane.fallbackSymbolName
        self.dimmed = dimmed
    }

    var body: some View {
        Section {
            VStack(spacing: 8) {
                SettingsCustomIconView(
                    assetName: assetName,
                    fallbackSymbol: fallbackSymbol,
                    size: 48,
                    dimmed: dimmed
                )
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.black.opacity(0.001))
                        .shadow(color: .black.opacity(0.28), radius: 6, y: 2)
                )

                Text(title)
                    .font(.title3.bold())
                    .foregroundStyle(dimmed ? .secondary : .primary)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
    }
}

// MARK: - Row Label

/// Standard label for every `Toggle` and `LabeledContent` row across Settings panes.
struct SettingsRowLabel: View {
    let title: String
    let systemImage: String
    var tint: Color = .secondary

    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, systemImage: String, tint: Color = .secondary) {
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(isEnabled ? tint : .secondary)
                .frame(width: 20, alignment: .center)
                .accessibilityHidden(true)

            Text(title)
                .foregroundStyle(.primary)
        }
        .opacity(isEnabled ? 1.0 : 0.45)
    }
}

// MARK: - Right-Aligned Value Readout

/// Monospaced right-aligned readout for sliders and numeric settings rows.
struct SettingsValueText: View {
    let text: String
    var width: CGFloat = 48

    @Environment(\.isEnabled) private var isEnabled

    init(_ text: String, width: CGFloat = 48) {
        self.text = text
        self.width = width
    }

    var body: some View {
        Text(text)
            .monospacedDigit()
            .foregroundStyle(isEnabled ? .secondary : .tertiary)
            .frame(width: width, alignment: .trailing)
    }
}

// MARK: - Info Tooltip Affordance

/// Compact `(i)` info glyph that reveals a concise tooltip on hover or click.
struct SettingsInfoBadge: View {
    let tooltip: String
    @State private var isPresented = false
    @State private var isHovered = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Image(systemName: isHovered ? "info.circle.fill" : "info.circle")
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(isHovered ? .secondary : .tertiary)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .help(tooltip)
        .popover(isPresented: $isPresented, arrowEdge: .trailing) {
            Text(tooltip)
                .font(.caption)
                .foregroundStyle(.primary)
                .frame(width: 240, alignment: .leading)
                .padding(12)
        }
        .accessibilityLabel("Info")
        .accessibilityHint(tooltip)
    }
}

// MARK: - Liquid Glass Tabs & Pill Button Modifiers

struct NativeLiquidGlassTabsModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 27.0, *) {
            content
                .pickerStyle(.tabs)
                .buttonBorderShape(.capsule)
        } else {
            content
                .pickerStyle(.segmented)
                .buttonBorderShape(.capsule)
        }
    }
}

extension View {
    /// Applies native macOS 27 Liquid Glass `.tabs` picker style when available, falling back
    /// cleanly to `.segmented` with `.buttonBorderShape(.capsule)` on macOS 14–26.
    func nativeLiquidGlassTabs() -> some View {
        modifier(NativeLiquidGlassTabsModifier())
    }

    /// Shorthand for `.buttonBorderShape(.capsule)`.
    func pillButton() -> some View {
        buttonBorderShape(.capsule)
    }
}
