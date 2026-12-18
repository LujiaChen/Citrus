import AppKit

// If another instance of Citrus is already running, tell it to reopen its main window and exit.
let myBundleID = Bundle.main.bundleIdentifier ?? "com.lukechen.citrus"
let others = NSRunningApplication.runningApplications(withBundleIdentifier: myBundleID)
    .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }

if !others.isEmpty {
    DistributedNotificationCenter.default().postNotificationName(
        Notification.Name("com.lukechen.citrus.reopenMainWindow"),
        object: nil,
        userInfo: nil,
        deliverImmediately: true
    )
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory) // No Dock icon, no menu bar icon; runs in background.
    app.run()
}
