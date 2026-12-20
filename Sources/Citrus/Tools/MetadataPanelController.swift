import AppKit
import SwiftUI

@MainActor
final class MetadataPanelState: ObservableObject {
    @Published var report: FileMetadataReport?
    @Published var isStripping: Bool = false
    @Published var statusMessage: String?
    @Published var statusIsError: Bool = false
}

@MainActor
final class MetadataPanelController: NSObject, NSWindowDelegate {
    static let shared = MetadataPanelController()

    private let state = MetadataPanelState()
    private var window: NSWindow?
    private var loadGeneration: Int = 0
    private var stripGeneration: Int = 0

    func show(for url: URL) {
        loadGeneration += 1
        stripGeneration += 1
        let gen = loadGeneration
        state.isStripping = false
        state.statusMessage = nil
        state.statusIsError = false

        if window == nil {
            let root = MetadataInspectorView(
                state: state,
                onStrip: { [weak self] in self?.stripMetadata() },
                onCopy: { [weak self] in self?.copyInfo() },
                onClose: { [weak self] in self?.window?.close() }
            )
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 420, height: 340),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            w.title = "Metadata"
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.level = .floating
            w.delegate = self
            w.contentView = NSHostingView(rootView: root)
            w.center()
            self.window = w
        }

        window?.title = url.lastPathComponent
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        Task.detached(priority: .userInitiated) {
            let report = ToolsEngine.inspectMetadata(url: url)
            await MainActor.run {
                guard self.loadGeneration == gen else { return }
                self.state.report = report
                self.window?.title = report.fileName
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        loadGeneration += 1
        stripGeneration += 1
        state.report = nil
        state.isStripping = false
        state.statusMessage = nil
    }

    private func stripMetadata() {
        guard let url = state.report?.url, !state.isStripping else { return }
        stripGeneration += 1
        let gen = stripGeneration
        state.isStripping = true
        state.statusMessage = nil
        state.statusIsError = false

        let quality = AppSettings.shared.jpegQuality
        Task.detached(priority: .userInitiated) {
            do {
                let cleanURL = try ToolsEngine.stripMetadata(source: url, jpegQuality: quality)
                let newReport = ToolsEngine.inspectMetadata(url: cleanURL)
                await MainActor.run {
                    guard self.stripGeneration == gen else { return }
                    self.state.isStripping = false
                    guard self.state.report?.url == url else { return }
                    self.state.report = newReport
                    if newReport.hasSensitiveMetadata {
                        self.state.statusMessage = "Saved copy, but some embedded metadata (e.g. XMP) could not be removed."
                        self.state.statusIsError = true
                    } else {
                        self.state.statusMessage = "Saved clean copy: \(cleanURL.lastPathComponent)"
                        self.state.statusIsError = false
                    }
                    Feedback.success()
                    if AppSettings.shared.revealInFinder {
                        NSWorkspace.shared.activateFileViewerSelecting([cleanURL])
                    }
                }
            } catch {
                await MainActor.run {
                    guard self.stripGeneration == gen else { return }
                    self.state.isStripping = false
                    guard self.state.report?.url == url else { return }
                    self.state.statusMessage = error.localizedDescription
                    self.state.statusIsError = true
                }
            }
        }
    }

    private func copyInfo() {
        guard let report = state.report else { return }
        var lines = [report.fileName, report.summaryLine]
        for field in report.fields {
            lines.append("\(field.label): \(field.value)")
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(lines.joined(separator: "\n"), forType: .string)
        state.statusMessage = "Copied metadata to clipboard"
        state.statusIsError = false
        Feedback.success()
    }
}

private struct MetadataInspectorView: View {
    @ObservedObject var state: MetadataPanelState
    let onStrip: () -> Void
    let onCopy: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let report = state.report {
                HStack(spacing: 12) {
                    if let thumb = report.thumbnail {
                        Image(nsImage: thumb)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 48, height: 48)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(report.fileName)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                        Text(report.summaryLine)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        if report.hasSensitiveMetadata {
                            Label("Contains privacy metadata (EXIF / GPS / Author)", systemImage: "exclamationmark.shield.fill")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.orange)
                        } else {
                            Label("No sensitive metadata detected", systemImage: "checkmark.shield.fill")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.green)
                        }
                    }
                    Spacer()
                }

                Divider()

                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(report.fields) { field in
                            HStack(alignment: .top) {
                                Text(field.label)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 118, alignment: .leading)
                                Text(field.value)
                                    .font(.system(size: 12))
                                    .foregroundStyle(field.isSensitive ? Color.orange : Color.primary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                .frame(minHeight: 110, maxHeight: .infinity)

                if let msg = state.statusMessage {
                    Text(msg)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(state.statusIsError ? .red : .green)
                        .lineLimit(2)
                }

                HStack {
                    Button("Copy Info", action: onCopy)
                        .buttonStyle(.bordered)
                    Spacer()
                    Button("Close", action: onClose)
                        .buttonStyle(.bordered)
                        .keyboardShortcut(.cancelAction)
                    Button(action: onStrip) {
                        if state.isStripping {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("Remove Metadata")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 1.0, green: 0.42, blue: 0.16))
                    .disabled(state.isStripping)
                }
            } else {
                Spacer()
                HStack {
                    Spacer()
                    ProgressView()
                        .controlSize(.small)
                    Spacer()
                }
                Spacer()
            }
        }
        .padding(.top, 30)
        .padding([.horizontal, .bottom], 18)
        .frame(width: 420, height: 340)
    }
}
