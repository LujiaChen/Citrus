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

        let maxConcurrency: Int
        if target.category == .image {
            maxConcurrency = min(3, total)
        } else if target == .mp4 || target == .mov {
            maxConcurrency = ConversionEngine.ffmpegCapabilities.hasH264VT ? min(2, total) : 1
        } else {
            maxConcurrency = 1
        }

        Task.detached(priority: .userInitiated) {
            var produced: [URL] = []
            var failures: [String] = []

            let reservedPairs: [(source: URL, reserved: URL?)] = urls.map { url in
                let sourceFormat = FileFormat.detect(from: url)
                let skipPreReserve = (sourceFormat == .pdf && (target == .jpg || target == .png)) || target == .gif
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
                                    try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
                                }
                                return (result.outputURLs, nil)
                            } catch {
                                DebugLog.write("Convert failed for \(url.lastPathComponent) -> \(target.label): \(error.localizedDescription)")
                                return ([], "\(url.lastPathComponent): \(error.localizedDescription)")
                            }
                        }
                    }
                }

                while active < maxConcurrency {
                    guard let pair = iterator.next() else { break }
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
                                    try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
                                }
                                return (result.outputURLs, nil)
                            } catch {
                                DebugLog.write("Convert failed for \(url.lastPathComponent) -> \(target.label): \(error.localizedDescription)")
                                return ([], "\(url.lastPathComponent): \(error.localizedDescription)")
                            }
                        }
                    }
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
                    NativeNotifier.notifyError(
                        title: "Conversion failed",
                        message: finalFailures.first ?? "Unknown error"
                    )
                }
            }
        }
    }
}
