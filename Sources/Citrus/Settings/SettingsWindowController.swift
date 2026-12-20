import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private var window: NSWindow?

    func show() {
        // Switch to .regular while the main window is visible so WindowServer
        // schedules it like a normal macOS window (z-order, Cmd+Tab, Mission Control).
        NSApp.setActivationPolicy(.regular)

        if window == nil {
            let view = NSHostingView(rootView: SettingsView())
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 456, height: 560),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            w.title = "Citrus Settings"
            w.titlebarAppearsTransparent = false
            w.level = .normal
            w.hidesOnDeactivate = false
            w.collectionBehavior = [.managed, .participatesInCycle]
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.contentView = view
            w.initialFirstResponder = nil
            w.center()
            self.window = w
        }

        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(nil)
        if let root = window?.contentView {
            Self.disableFocusRingsRecursively(in: root)
            DispatchQueue.main.async {
                self.window?.makeFirstResponder(nil)
                Self.disableFocusRingsRecursively(in: root)
            }
        }
    }

    private static func disableFocusRingsRecursively(in view: NSView) {
        view.focusRingType = .none
        for sub in view.subviews {
            disableFocusRingsRecursively(in: sub)
        }
    }

    func windowWillClose(_ notification: Notification) {
        // Return to silent background accessory mode when the user closes the window.
        DispatchQueue.main.async {
            let hasVisibleStandardWindow = NSApp.windows.contains { w in
                w.isVisible && !(w is NSPanel) && w.canBecomeMain
            }
            if !hasVisibleStandardWindow {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }
}
