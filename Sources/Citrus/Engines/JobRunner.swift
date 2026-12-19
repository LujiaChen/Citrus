import Foundation
import AppKit

@MainActor
final class JobRunner {
    static let shared = JobRunner()

    func convert(urls: [URL], to target: FileFormat) {
        let total = urls.count
        guard total > 0 else { return }

        let jpegQuality = AppSettings.shared.jpegQuality
        let preserveMetadata = AppSettings.shared.preserveMetadata
        let replaceOriginal = AppSettings.shared.replaceOriginal
        let revealInFinder = AppSettings.shared.revealInFinder

        Task.detached(priority: .userInitiated) {
            var produced: [URL] = []
            var failures: [String] = []

            for url in urls {
                do {
                    let result = try ConversionEngine.convert(
                        source: url,
                        to: target,
                        jpegQuality: jpegQuality,
                        preserveMetadata: preserveMetadata
                    )
                    produced.append(contentsOf: result.outputURLs)
                    if replaceOriginal && !result.outputURLs.isEmpty {
                        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    }
                } catch {
                    failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                    DebugLog.write("Convert failed for \(url.lastPathComponent) -> \(target.label): \(error.localizedDescription)")
                }
            }

            let finalProduced = produced
            let finalFailures = failures

            await MainActor.run {
                if finalFailures.isEmpty {
                    Feedback.success()
                    if revealInFinder && !finalProduced.isEmpty {
                        NSWorkspace.shared.activateFileViewerSelecting(finalProduced)
                    }
                } else {
                    DebugLog.write("Batch finished with errors: \(finalFailures.joined(separator: "; "))")
                    NativeNotifier.notifyError(
                        title: "Conversion failed",
                        message: finalFailures.first ?? "Unknown error"
                    )
                }
            }
        }
    }
}
