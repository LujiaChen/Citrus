import AppKit
import Vision
import ImageIO

@MainActor
enum ActionExecutor {
    static func runAction(_ action: ActionID, on urls: [URL]) {
        guard !urls.isEmpty else { return }

        switch action {
        case .float:
            FloatShelfManager.shared.showFloat(with: urls)

        case .airDrop:
            guard let service = NSSharingService(named: .sendViaAirDrop) else {
                DebugLog.write("AirDrop service unavailable")
                return
            }
            if service.canPerform(withItems: urls) {
                service.perform(withItems: urls)
            } else {
                DebugLog.write("AirDrop rejected items: \(urls.map(\.lastPathComponent))")
            }

        case .copy:
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects(urls as [NSURL])
            Feedback.success()

        case .copyPath:
            let joined = urls.map { $0.path }.joined(separator: "\n")
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(joined, forType: .string)
            Feedback.success()

        case .move:
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "Move Here"
            panel.message = "Choose destination folder for \(urls.count) file\(urls.count == 1 ? "" : "s")"
            NSApp.activate(ignoringOtherApps: true)
            guard panel.runModal() == .OK, let destDir = panel.url else { return }
            let revealInFinder = AppSettings.shared.revealInFinder
            Task.detached(priority: .userInitiated) {
                var moved: [URL] = []
                for url in urls {
                    let target = ConversionEngine.uniqueDestination(dir: destDir, fileName: url.lastPathComponent)
                    do {
                        try FileManager.default.moveItem(at: url, to: target)
                        moved.append(target)
                    } catch {
                        DebugLog.write("Move failed: \(error.localizedDescription)")
                        return
                    }
                }
                let finalMoved = moved
                await MainActor.run {
                    Feedback.success()
                    if revealInFinder && !finalMoved.isEmpty {
                        NSWorkspace.shared.activateFileViewerSelecting(finalMoved)
                    }
                }
            }

        case .terminal:
            guard let first = urls.first else { return }
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: first.path, isDirectory: &isDir)
            let folder = isDir.boolValue ? first : first.deletingLastPathComponent()
            let appName = AppSettings.shared.terminalApp
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            proc.arguments = ["-a", appName, folder.path]
            try? proc.run()
            Feedback.success()
        }
    }

    static func runTool(_ tool: ToolID, on urls: [URL]) {
        guard let first = urls.first else { return }
        switch tool {
        case .qr:
            readQRCode(from: first)
        case .metadata:
            MetadataPanelController.shared.show(for: first)
        case .addBG:
            AddBGEditorController.shared.show(for: first)
        case .crop:
            CropEditorController.shared.show(for: first)
        case .redact:
            RedactEditorController.shared.show(for: first)
        case .annotate:
            AnnotateEditorController.shared.show(for: first)
        case .trim:
            TrimEditorController.shared.show(for: first)
        case .watermark:
            WatermarkEditorController.shared.show(for: first)
        case .signature:
            SignPDFEditorController.shared.show(for: first)
        case .compress:
            runBackgroundTool(urls: urls, label: "COMPRESS") { url in
                [try ToolsEngine.compress(source: url)]
            }
        case .toGIF:
            runBackgroundTool(urls: urls, label: "TO GIF") { url in
                [try ToolsEngine.videoToGIF(source: url)]
            }
        case .snapshot:
            runBackgroundTool(urls: urls, label: "SNAPSHOT") { url in
                [try await ToolsEngine.videoSnapshot(source: url)]
            }
        case .mergePDF:
            ProgressHUD.shared.show(title: "Merging PDFs", subtitle: "\(urls.count) file\(urls.count == 1 ? "" : "s")", progress: 0.2)
            Task.detached(priority: .userInitiated) {
                do {
                    let out = try ToolsEngine.mergePDFs(sources: urls)
                    await MainActor.run {
                        ProgressHUD.shared.finish(title: "Merged PDF", subtitle: out.lastPathComponent)
                        Feedback.success()
                        if AppSettings.shared.revealInFinder {
                            NSWorkspace.shared.activateFileViewerSelecting([out])
                        }
                    }
                } catch {
                    DebugLog.write("MERGE failed: \(error.localizedDescription)")
                    await MainActor.run {
                        ProgressHUD.shared.finish(title: "Merge failed", subtitle: error.localizedDescription, isError: true, autoHideAfter: 4.0)
                    }
                }
            }
        case .splitPDF:
            runBackgroundTool(urls: urls, label: "SPLIT") { url in
                try ToolsEngine.splitPDF(source: url)
            }
        }
    }

    private static func runBackgroundTool(
        urls: [URL],
        label: String,
        work: @Sendable @escaping (URL) async throws -> [URL]
    ) {
        let total = urls.count
        let revealInFinder = AppSettings.shared.revealInFinder
        ProgressHUD.shared.show(
            title: label.capitalized,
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
                    produced.append(contentsOf: try await work(url))
                } catch {
                    failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                    DebugLog.write("\(label) failed for \(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            let finalProduced = produced
            let finalFailures = failures
            await MainActor.run {
                if finalFailures.isEmpty && !finalProduced.isEmpty {
                    ProgressHUD.shared.finish(
                        title: "\(label.capitalized) done",
                        subtitle: finalProduced.count == 1 ? finalProduced[0].lastPathComponent : "\(finalProduced.count) files ready"
                    )
                    Feedback.success()
                    if revealInFinder {
                        NSWorkspace.shared.activateFileViewerSelecting(finalProduced)
                    }
                } else if !finalFailures.isEmpty {
                    ProgressHUD.shared.finish(
                        title: "\(label.capitalized) failed",
                        subtitle: finalFailures.first ?? "Unknown error",
                        isError: true,
                        autoHideAfter: 4.0
                    )
                    DebugLog.write("\(label) completed with errors: \(finalFailures.joined(separator: "; "))")
                }
            }
        }
    }

    private static func readQRCode(from url: URL) {
        Task.detached(priority: .userInitiated) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return }
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048
            ]
            let firstImage = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(src, 0, nil)
            guard let initial = firstImage else { return }

            func detect(in image: CGImage) throws -> [String] {
                let request = VNDetectBarcodesRequest()
                request.symbologies = [.qr]
                let handler = VNImageRequestHandler(cgImage: image, options: [:])
                try handler.perform([request])
                return (request.results ?? []).compactMap { $0.payloadStringValue }
            }

            do {
                var payloads = try detect(in: initial)
                if payloads.isEmpty, let fullImage = CGImageSourceCreateImageAtIndex(src, 0, nil),
                   fullImage.width > initial.width || fullImage.height > initial.height {
                    payloads = try detect(in: fullImage)
                }
                if !payloads.isEmpty {
                    let text = payloads.joined(separator: "\n")
                    await MainActor.run {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(text, forType: .string)
                        Feedback.success()
                    }
                }
            } catch {
                DebugLog.write("QR scan error: \(error.localizedDescription)")
            }
        }
    }
}
