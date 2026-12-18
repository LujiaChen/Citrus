import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let reopenNotificationName = Notification.Name("com.lukechen.citrus.reopenMainWindow")

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Listen for reopen signals when the user launches Citrus again via Spotlight.
        DistributedNotificationCenter.default().addObserver(
            forName: reopenNotificationName,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                SettingsWindowController.shared.show()
            }
        }

        // Start silent background drag monitoring immediately (no menu bar icon!).
        DragMonitor.shared.start()

        // Show main settings window on initial launch so the user sees it immediately.
        SettingsWindowController.shared.show()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsWindowController.shared.show()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running silently in the background when the main window is closed.
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        DragMonitor.shared.stop()
    }
}
