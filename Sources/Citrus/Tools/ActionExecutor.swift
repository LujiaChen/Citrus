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
            var moved: [URL] = []
            for url in urls {
                let target = uniqueDestination(dir: destDir, fileName: url.lastPathComponent)
                do {
                    try FileManager.default.moveItem(at: url, to: target)
                    moved.append(target)
                } catch {
                    DebugLog.write("Move failed: \(error.localizedDescription)")
                    return
                }
            }
            Feedback.success()
            if AppSettings.shared.revealInFinder {
                NSWorkspace.shared.activateFileViewerSelecting(moved)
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
            showQuickMetadata(for: first)
        default:
            DebugLog.write("Tool \(tool.label) queued for Phase 2")
        }
    }

    private static func readQRCode(from url: URL) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            let payloads = (request.results ?? []).compactMap { $0.payloadStringValue }
            if !payloads.isEmpty {
                let text = payloads.joined(separator: "\n")
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                Feedback.success()
            }
        } catch {
            DebugLog.write("QR scan error: \(error.localizedDescription)")
        }
    }

    private static func showQuickMetadata(for url: URL) {
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] {
            let alert = NSAlert()
            alert.messageText = url.lastPathComponent
            let w = props[kCGImagePropertyPixelWidth as String] ?? "?"
            let h = props[kCGImagePropertyPixelHeight as String] ?? "?"
            alert.informativeText = "\(w)×\(h) px • \(props.count) metadata keys"
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    private static func uniqueDestination(dir: URL, fileName: String) -> URL {
        let fm = FileManager.default
        var candidate = dir.appendingPathComponent(fileName)
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var count = 2
        while fm.fileExists(atPath: candidate.path) {
            let next = ext.isEmpty ? "\(base) (\(count))" : "\(base) (\(count)).\(ext)"
            candidate = dir.appendingPathComponent(next)
            count += 1
        }
        return candidate
    }
}
