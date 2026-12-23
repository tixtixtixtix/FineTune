// FineTune/Views/Settings/SettingsWindowCoordinator.swift
import AppKit
import SwiftUI

/// Singleton window coordinator managing the dedicated `Window("Audio Control Settings", id: "settings")`
/// scene, supporting programmatic deep-linking, accessory-mode activation, and macOS 14 unsolicited
/// launch-window suppression.
@MainActor
@Observable
final class SettingsWindowCoordinator {
    static let shared = SettingsWindowCoordinator()

    static let windowID = "settings"

    /// Weak reference to the live Settings `NSWindow`.
    weak var window: NSWindow?

    /// Deep-link target pane queued by `openSettings(to:using:)` until consumed by `SettingsRootView`.
    private(set) var requestedPane: SettingsPane?

    /// Tracks whether the user (or app code) explicitly asked to open Settings in this session.
    /// Used on macOS 14 where `.defaultLaunchBehavior(.suppressed)` is unavailable.
    private(set) var hasUserRequestedOpen: Bool = false

    init() {}

    /// Attaches a live `NSWindow` and configures first-party macOS System Settings window chrome.
    func attach(window: NSWindow, suppressUnsolicitedLaunch: Bool = true) {
        self.window = window
        window.isRestorable = false
        window.titleVisibility = .hidden

        // On macOS 14 (before `.defaultLaunchBehavior(.suppressed)` existed), hide unsolicited
        // launch windows that SwiftUI opened automatically at startup.
        if suppressUnsolicitedLaunch, !hasUserRequestedOpen {
            if #unavailable(macOS 15.0) {
                window.orderOut(nil)
            }
        }
    }

    /// Opens (or brings forward) the Settings window, optionally deep-linking to `pane`.
    func openSettings(
        to pane: SettingsPane? = nil,
        using openWindow: OpenWindowAction? = nil
    ) {
        hasUserRequestedOpen = true
        if let pane {
            requestedPane = pane
        }

        if let existingWindow = window {
            existingWindow.isRestorable = false
            existingWindow.titleVisibility = .hidden
            NSApp.activate(ignoringOtherApps: true)
            existingWindow.makeKeyAndOrderFront(nil)
            DispatchQueue.main.async { [weak existingWindow] in
                NSApp.activate(ignoringOtherApps: true)
                existingWindow?.makeKeyAndOrderFront(nil)
            }
            return
        }

        openWindow?(id: Self.windowID)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            NSApp.activate(ignoringOtherApps: true)
            self.window?.makeKeyAndOrderFront(nil)
        }
    }

    /// Marks Settings as user-requested (for menu commands or test harnesses).
    func markUserRequestedOpen() {
        hasUserRequestedOpen = true
    }

    /// Consumes and clears any queued deep-link pane request.
    func consumeRequestedPane() -> SettingsPane? {
        defer { requestedPane = nil }
        return requestedPane
    }

    /// Resets transient test state.
    func resetForTesting() {
        window = nil
        requestedPane = nil
        hasUserRequestedOpen = false
    }
}

/// Passive AppKit bridge that attaches the enclosing `NSWindow` to `SettingsWindowCoordinator`
/// without ever intercepting mouse or keyboard input (`hitTest(_:)` returns `nil`).
struct SettingsWindowBridge: NSViewRepresentable {
    var coordinator: SettingsWindowCoordinator = .shared
    var suppressUnsolicitedLaunch: Bool = true

    func makeNSView(context: Context) -> SettingsWindowAnchorView {
        let view = SettingsWindowAnchorView()
        view.coordinator = coordinator
        view.suppressUnsolicitedLaunch = suppressUnsolicitedLaunch
        return view
    }

    func updateNSView(_ nsView: SettingsWindowAnchorView, context: Context) {
        nsView.coordinator = coordinator
        nsView.suppressUnsolicitedLaunch = suppressUnsolicitedLaunch
        nsView.attachIfReady()
    }
}

/// Passive `NSView` whose `hitTest(_:)` returns `nil` so it never blocks pointer events.
final class SettingsWindowAnchorView: NSView {
    weak var coordinator: SettingsWindowCoordinator?
    var suppressUnsolicitedLaunch: Bool = true

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachIfReady()
    }

    func attachIfReady() {
        guard let window, let coordinator else { return }
        coordinator.attach(window: window, suppressUnsolicitedLaunch: suppressUnsolicitedLaunch)
    }
}
