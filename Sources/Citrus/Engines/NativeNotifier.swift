import AppKit
import Foundation
@preconcurrency import UserNotifications

@MainActor
enum NativeNotifier {
    static func notifyError(title: String, message: String) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            let authorized = settings.authorizationStatus == .authorized
                || settings.authorizationStatus == .provisional
            if authorized {
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = message
                content.sound = .default
                let request = UNNotificationRequest(
                    identifier: "citrus.err.\(UUID().uuidString)",
                    content: content,
                    trigger: nil
                )
                center.add(request, withCompletionHandler: nil)
            } else {
                Task { @MainActor in
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = title
                    alert.informativeText = message
                    alert.addButton(withTitle: "OK")
                    NSApp.activate(ignoringOtherApps: true)
                    alert.runModal()
                }
            }
        }
    }
}

final class FinderFileProgress: @unchecked Sendable {
    private let progress: Progress
    private var isPublished = false

    init(fileURL: URL, totalUnits: Int64 = 1000) {
        let p = Progress(totalUnitCount: totalUnits)
        p.kind = .file
        p.fileOperationKind = .downloading
        p.fileURL = fileURL
        p.completedUnitCount = 0
        self.progress = p
    }

    func publish() {
        guard !isPublished else { return }
        isPublished = true
        progress.publish()
    }

    func update(fraction: Double) {
        let clamped = min(max(fraction, 0.0), 1.0)
        progress.completedUnitCount = Int64((clamped * Double(progress.totalUnitCount)).rounded())
    }

    func finish() {
        progress.completedUnitCount = progress.totalUnitCount
        if isPublished {
            isPublished = false
            progress.unpublish()
        }
    }
}
