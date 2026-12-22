import Foundation
import AppKit

@MainActor
final class JobRunner {
    static let shared = JobRunner()

    func convert(urls: [URL], to target: FileFormat) {
        var seen = Set<String>()
        let uniqueURLs = urls.filter { seen.insert($0.standardizedFileURL.path).inserted }
        let total = uniqueURLs.count
        guard total > 0 else { return }

        let jpegQuality = AppSettings.shared.jpegQuality
        let preserveMetadata = AppSettings.shared.preserveMetadata
        let replaceOriginal = AppSettings.shared.replaceOriginal
        let revealInFinder = AppSettings.shared.revealInFinder

        let maxConcurrency: Int
        if target.category == .image {
            maxConcurrency = min(3, total)
        } else if target == .mp4 || target == .mov {
            maxConcurrency = min(2, total)
        } else {
            maxConcurrency = 1
        }

        Task.detached(priority: .userInitiated) {
            var produced: [URL] = []
            var failures: [String] = []

            let effectiveConcurrency: Int
            if target == .mp4 || target == .mov {
                effectiveConcurrency = ConversionEngine.currentFFmpegCapabilities().hasH264VT ? maxConcurrency : 1
            } else {
                effectiveConcurrency = maxConcurrency
            }

            let reservedPairs: [(source: URL, reserved: URL?)] = uniqueURLs.map { url in
                let sourceFormat = FileFormat.detect(from: url)
                // Multipage PDFs write into a folder, so they allocate their own names.
                let skipPreReserve = sourceFormat == .pdf && (target == .jpg || target == .png)
                if skipPreReserve {
                    return (url, nil)
                }
                let reserved = try? ConversionEngine.reserveUniqueOutputURL(for: url, newExtension: target.fileExtension)
                return (url, reserved)
            }

            func outputsAreValid(_ outputURLs: [URL]) -> Bool {
                guard !outputURLs.isEmpty else { return false }
                let fm = FileManager.default
                for out in outputURLs {
                    guard fm.fileExists(atPath: out.path),
                          let attrs = try? fm.attributesOfItem(atPath: out.path),
                          let size = attrs[.size] as? UInt64,
                          size > 0 else {
                        return false
                    }
                    if out.pathExtension.lowercased() == "txt" {
                        guard let text = try? String(contentsOf: out, encoding: .utf8),
                              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            return false
                        }
                    }
                }
                return true
            }

            await withTaskGroup(of: (output: [URL], failure: String?).self) { group in
                var iterator = reservedPairs.makeIterator()
                var active = 0

                func submitNext() {
                    guard let pair = iterator.next() else { return }
                    let url = pair.source
                    let reserved = pair.reserved
                    active += 1
                    group.addTask {
                        autoreleasepool {
                            do {
                                let result = try ConversionEngine.convert(
                                    source: url,
                                    to: target,
                                    jpegQuality: jpegQuality,
                                    preserveMetadata: preserveMetadata,
                                    reservedDestination: reserved
                                )
                                if replaceOriginal && outputsAreValid(result.outputURLs) {
                                    if ReplacePolicy.canReplace(source: url, target: target, outputs: result.outputURLs) {
                                        do {
                                            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                                        } catch {
                                            return (result.outputURLs, "\(url.lastPathComponent): converted, but the original could not be moved to the Trash (\(error.localizedDescription))")
                                        }
                                    } else {
                                        DebugLog.write("Kept original \(url.lastPathComponent): \(target.label) does not carry all of its content")
                                    }
                                }
                                return (result.outputURLs, nil)
                            } catch {
                                DebugLog.write("Convert failed for \(url.lastPathComponent) -> \(target.label): \(error.localizedDescription)")
                                return ([], "\(url.lastPathComponent): \(error.localizedDescription)")
                            }
                        }
                    }
                }

                while active < effectiveConcurrency {
                    let prev = active
                    submitNext()
                    if active == prev { break }
                }

                while let item = await group.next() {
                    active -= 1
                    produced.append(contentsOf: item.output)
                    if let failure = item.failure {
                        failures.append(failure)
                    }
                    submitNext()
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
                    if revealInFinder && !finalProduced.isEmpty {
                        NSWorkspace.shared.activateFileViewerSelecting(finalProduced)
                    }
                    let summary: String
                    if finalFailures.count == 1 {
                        summary = finalFailures[0]
                    } else {
                        summary = "\(finalFailures.count) failed (\(finalProduced.count) succeeded). First: \(finalFailures[0])"
                    }
                    NativeNotifier.notifyError(
                        title: finalProduced.count == total ? "Conversion finished with problems" : "Conversion failed",
                        message: summary
                    )
                }
            }
        }
    }
}
