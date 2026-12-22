import AppKit
import SwiftUI
import AVFoundation

@MainActor
final class TrimEditorState: ObservableObject {
    @Published var sourceURL: URL?
    @Published var duration: Double = 0
    @Published var startTime: Double = 0
    @Published var endTime: Double = 0
    @Published var isDurationLoaded: Bool = false
    @Published var accurateCut: Bool = false
    @Published var isProcessing: Bool = false
    @Published var errorMessage: String?

    var clipDuration: Double { max(0.1, endTime - startTime) }
}

@MainActor
final class TrimEditorController: NSObject, NSWindowDelegate {
    static let shared = TrimEditorController()

    private let state = TrimEditorState()
    private var window: NSWindow?
    private var loadGeneration: Int = 0
    private var activeProcess: Process?

    func show(for url: URL) {
        cancelActiveProcess()
        loadGeneration += 1
        let gen = loadGeneration

        state.sourceURL = url
        state.duration = 0
        state.startTime = 0
        state.endTime = 0
        state.isDurationLoaded = false
        state.isProcessing = false
        state.errorMessage = nil

        let asset = AVURLAsset(url: url)
        Task.detached(priority: .userInitiated) {
            var resolvedDuration: Double?
            if let cmDur = try? await asset.load(.duration) {
                let dur = CMTimeGetSeconds(cmDur)
                if dur.isFinite && dur > 0.1 {
                    resolvedDuration = dur
                }
            }
            if resolvedDuration == nil {
                if let probed = ToolsEngine.probeDurationSeconds(source: url), probed.isFinite, probed > 0.1 {
                    resolvedDuration = probed
                }
            }
            let finalDuration = resolvedDuration
            await MainActor.run {
                guard self.loadGeneration == gen, self.state.sourceURL == url else { return }
                if let dur = finalDuration {
                    self.state.duration = dur
                    self.state.startTime = 0
                    self.state.endTime = dur
                    self.state.isDurationLoaded = true
                } else {
                    self.state.errorMessage = "Could not determine media duration"
                }
            }
        }

        if window == nil {
            let root = TrimEditorView(
                state: state,
                onSave: { [weak self] in self?.performTrim() },
                onClose: { [weak self] in self?.window?.close() }
            )
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 460, height: 280),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            w.title = "Trim"
            w.isReleasedWhenClosed = false
            w.level = .floating
            w.delegate = self
            w.contentView = NSHostingView(rootView: root)
            w.center()
            self.window = w
        }

        window?.title = "Trim — \(url.lastPathComponent)"
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        cancelActiveProcess()
        loadGeneration += 1
        state.sourceURL = nil
        state.isProcessing = false
        state.isDurationLoaded = false
    }

    private func cancelActiveProcess() {
        if let proc = activeProcess, proc.isRunning {
            proc.terminate()
        }
        activeProcess = nil
    }

    private func performTrim() {
        guard let url = state.sourceURL, state.isDurationLoaded, !state.isProcessing else { return }
        guard let ffmpeg = ToolLocator.ffmpeg else {
            state.errorMessage = "Missing ffmpeg (install via: brew install ffmpeg)"
            return
        }
        let gen = loadGeneration
        let start = max(0, state.startTime)
        let end = max(start + 0.1, min(state.duration, state.endTime))
        let ext = url.pathExtension.isEmpty ? "mp4" : url.pathExtension
        let accurate = state.accurateCut

        state.isProcessing = true
        state.errorMessage = nil

        let startStr = String(format: "%.3f", start)
        let durStr = String(format: "%.3f", end - start)
        let clipSeconds = end - start

        // Keep every audio and subtitle track; 0:V skips cover art, which cannot be re-encoded into M4A.
        let tracks = ["-map", "0:V?", "-map", "0:a?", "-map", "0:s?"]
        let codecs = accurate ? ["-c:s", "copy"] : ["-c", "copy"]
        let args = ["-nostdin", "-loglevel", "error", "-y", "-ss", startStr, "-i", url.path, "-t", durStr] + tracks + codecs

        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let dest = try OutputFile.create(for: url, suffix: "_trimmed", newExtension: ext) { partial in
                    try ConversionEngine.runFFmpegWithProgress(
                        executable: ffmpeg,
                        arguments: args + [partial.path],
                        durationSeconds: clipSeconds,
                        onProcessStart: { [weak self] proc in
                            Task { @MainActor in
                                guard let self else { return }
                                if self.loadGeneration == gen {
                                    self.activeProcess = proc
                                } else if proc.isRunning {
                                    proc.terminate()
                                }
                            }
                        },
                        onProgress: { _ in }
                    )
                }
                await MainActor.run { [weak self] in
                    guard let self, self.loadGeneration == gen, self.state.sourceURL == url else { return }
                    self.activeProcess = nil
                    self.state.isProcessing = false
                    Feedback.success()
                    if AppSettings.shared.revealInFinder {
                        NSWorkspace.shared.activateFileViewerSelecting([dest])
                    }
                    self.window?.close()
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.loadGeneration == gen, self.state.sourceURL == url else { return }
                    self.activeProcess = nil
                    self.state.isProcessing = false
                    self.state.errorMessage = error.localizedDescription
                }
            }
        }
    }
}

private struct TrimEditorView: View {
    @ObservedObject var state: TrimEditorState
    let onSave: () -> Void
    let onClose: () -> Void

    private func fmt(_ secs: Double) -> String {
        let total = max(0, secs)
        let mins = Int(total) / 60
        let rem = total - Double(mins * 60)
        return String(format: "%02d:%05.2f", mins, rem)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let url = state.sourceURL {
                HStack {
                    Image(systemName: "scissors")
                        .foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.16))
                    Text(url.lastPathComponent)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    if state.isDurationLoaded {
                        Text("Total \(fmt(state.duration))")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    } else if state.errorMessage == nil {
                        ProgressView().controlSize(.small)
                    }
                }
            }

            Divider()

            VStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Start")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        Text(fmt(state.startTime))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: Binding(
                        get: { state.startTime },
                        set: { state.startTime = min($0, max(0, state.endTime - 0.1)) }
                    ), in: 0...max(0.2, state.duration))
                    .disabled(!state.isDurationLoaded)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("End")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        Text(fmt(state.endTime))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: Binding(
                        get: { state.endTime },
                        set: { state.endTime = max($0, min(state.duration, state.startTime + 0.1)) }
                    ), in: 0...max(0.2, state.duration))
                    .disabled(!state.isDurationLoaded)
                }

                Toggle("Frame-accurate cut (re-encodes)", isOn: $state.accurateCut)
                    .font(.system(size: 11.5))
                    .toggleStyle(.checkbox)
            }

            if let err = state.errorMessage {
                Text(err)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }

            HStack {
                Text(state.isDurationLoaded ? "Clip: \(fmt(state.clipDuration))" : "Loading duration…")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", action: onClose)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button(action: onSave) {
                    if state.isProcessing {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Save Trim")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 1.0, green: 0.42, blue: 0.16))
                .disabled(!state.isDurationLoaded || state.isProcessing)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 460)
    }
}
