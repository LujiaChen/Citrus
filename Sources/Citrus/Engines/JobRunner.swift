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

        ProgressHUD.shared.show(
            title: "Converting to \(target.label)",
            subtitle: total == 1 ? urls[0].lastPathComponent : "0 / \(total)",
            progress: 0
        )

        Task.detached(priority: .userInitiated) {
            var produced: [URL] = []
            var failures: [String] = []

            for (index, url) in urls.enumerated() {
                await MainActor.run {
                    ProgressHUD.shared.update(
                        subtitle: total == 1 ? url.lastPathComponent : "\(index + 1) / \(total): \(url.lastPathComponent)",
                        progress: Double(index) / Double(total)
                    )
                }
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
                    ProgressHUD.shared.finish(
                        title: "Converted to \(target.label)",
                        subtitle: finalProduced.count == 1 ? finalProduced[0].lastPathComponent : "\(finalProduced.count) files ready"
                    )
                    Feedback.success()
                    if revealInFinder && !finalProduced.isEmpty {
                        NSWorkspace.shared.activateFileViewerSelecting(finalProduced)
                    }
                } else {
                    ProgressHUD.shared.finish(
                        title: "Conversion failed",
                        subtitle: finalFailures.first ?? "Unknown error",
                        isError: true,
                        autoHideAfter: 4.0
                    )
                    DebugLog.write("Batch finished with errors: \(finalFailures.joined(separator: "; "))")
                }
            }
        }
    }
}
