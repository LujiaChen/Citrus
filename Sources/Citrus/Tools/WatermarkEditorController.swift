import AppKit
import SwiftUI
import PDFKit

@MainActor
final class WatermarkState: ObservableObject {
    @Published var sourceURL: URL?
    @Published var pagePreview: NSImage?
    @Published var pageCount: Int = 0
    @Published var text: String = "CONFIDENTIAL"
    @Published var opacity: Double = 0.25
    @Published var fontSize: Double = 52
    @Published var angle: Double = -35
    @Published var colorIndex: Int = 0

    static let colors: [(name: String, ns: NSColor, swiftUI: Color)] = [
        ("Gray", .darkGray, .gray),
        ("Red", .systemRed, .red),
        ("Blue", .systemBlue, .blue),
        ("Orange", NSColor(red: 0.95, green: 0.40, blue: 0.12, alpha: 1), .orange),
        ("Black", .black, .black)
    ]

    var currentNSColor: NSColor {
        Self.colors[min(max(colorIndex, 0), Self.colors.count - 1)].ns.withAlphaComponent(CGFloat(opacity))
    }
}

@MainActor
final class WatermarkEditorController: NSObject, NSWindowDelegate {
    static let shared = WatermarkEditorController()

    private let state = WatermarkState()
    private var window: NSWindow?

    func show(for url: URL) {
        guard let doc = PDFDocument(url: url), let page = doc.page(at: 0) else {
            DebugLog.write("Watermark: could not open PDF \(url.lastPathComponent)")
            NativeNotifier.notifyError(title: "Cannot open PDF", message: "Could not open \(url.lastPathComponent).")
            return
        }
        guard !doc.isLocked else {
            NativeNotifier.notifyError(title: "PDF is locked", message: "\(url.lastPathComponent) is password-protected.")
            return
        }
        state.sourceURL = url
        state.pageCount = doc.pageCount
        state.pagePreview = page.thumbnail(of: ConversionEngine.orientedPDFPageSize(page), for: .cropBox)

        if window == nil {
            let root = WatermarkEditorView(
                state: state,
                onSave: { [weak self] in self?.saveWatermarked() },
                onClose: { [weak self] in self?.window?.close() }
            )
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            w.minSize = NSSize(width: 600, height: 420)
            w.title = "Watermark PDF"
            w.isReleasedWhenClosed = false
            w.level = .floating
            w.delegate = self
            w.contentView = NSHostingView(rootView: root)
            w.center()
            self.window = w
        }

        window?.title = "Watermark — \(url.lastPathComponent)"
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        state.sourceURL = nil
        state.pagePreview = nil
    }

    private func saveWatermarked() {
        guard let url = state.sourceURL else { return }
        let wmText = state.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wmText.isEmpty else { return }

        let fontSize = CGFloat(state.fontSize)
        let color = state.currentNSColor
        let radians = CGFloat(state.angle) * .pi / 180.0
        let revealInFinder = AppSettings.shared.revealInFinder

        window?.close()

        Task.detached(priority: .userInitiated) {
            guard let doc = PDFDocument(url: url), !doc.isLocked else {
                await MainActor.run {
                    NativeNotifier.notifyError(title: "Watermark failed", message: "Could not open PDF")
                }
                return
            }

            var mediaBox = CGRect(origin: .zero, size: doc.page(at: 0).map { ConversionEngine.orientedPDFPageSize($0) } ?? CGSize(width: 612, height: 792))
            let dest: URL
            do {
                dest = try OutputFile.create(for: url, suffix: "_watermarked", newExtension: "pdf") { partial in
                    guard let pdfCtx = CGContext(partial as CFURL, mediaBox: &mediaBox, nil) else {
                        throw ConversionError.ioFailed("Could not create output PDF")
                    }

                    let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: font,
                        .foregroundColor: color
                    ]
                    let str = wmText as NSString
                    let textSize = str.size(withAttributes: attrs)

                    for i in 0..<doc.pageCount {
                        autoreleasepool {
                            guard let page = doc.page(at: i) else { return }
                            let displaySize = ConversionEngine.orientedPDFPageSize(page)
                            let box = CGRect(origin: .zero, size: displaySize)
                            pdfCtx.beginPDFPage(ConversionEngine.pdfMediaBoxDictionary(box))
                            page.draw(with: .cropBox, to: pdfCtx)

                            let nsCtx = NSGraphicsContext(cgContext: pdfCtx, flipped: false)
                            NSGraphicsContext.saveGraphicsState()
                            NSGraphicsContext.current = nsCtx
                            pdfCtx.saveGState()
                            pdfCtx.translateBy(x: box.midX, y: box.midY)
                            pdfCtx.rotate(by: radians)
                            str.draw(at: NSPoint(x: -textSize.width * 0.5, y: -textSize.height * 0.5), withAttributes: attrs)
                            pdfCtx.restoreGState()
                            NSGraphicsContext.restoreGraphicsState()

                            pdfCtx.endPDFPage()
                        }
                    }
                    pdfCtx.closePDF()
                }
            } catch {
                await MainActor.run {
                    NativeNotifier.notifyError(title: "Watermark failed", message: error.localizedDescription)
                }
                return
            }

            await MainActor.run {
                Feedback.success()
                if revealInFinder {
                    NSWorkspace.shared.activateFileViewerSelecting([dest])
                }
            }
        }
    }
}

private struct WatermarkEditorView: View {
    @ObservedObject var state: WatermarkState
    let onSave: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if let preview = state.pagePreview {
                    Image(nsImage: preview)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .background(Color.white)
                        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                        .overlay(
                            Text(state.text)
                                .font(.system(size: CGFloat(state.fontSize) * 0.65, weight: .bold))
                                .foregroundStyle(WatermarkState.colors[state.colorIndex].swiftUI.opacity(state.opacity))
                                .rotationEffect(.degrees(-state.angle))
                                .lineLimit(1)
                        )
                        .padding(28)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            VStack(alignment: .leading, spacing: 14) {
                Text("Watermark Text")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                TextField("Text", text: $state.text)
                    .textFieldStyle(.roundedBorder)

                HStack(spacing: 8) {
                    ForEach(0..<WatermarkState.colors.count, id: \.self) { i in
                        Circle()
                            .fill(WatermarkState.colors[i].swiftUI)
                            .frame(width: 20, height: 20)
                            .overlay(
                                Circle()
                                    .strokeBorder(state.colorIndex == i ? Color.primary : Color.black.opacity(0.18), lineWidth: state.colorIndex == i ? 2.0 : 0.7)
                            )
                            .contentShape(Circle())
                            .onTapGesture { state.colorIndex = i }
                    }
                }

                Divider()

                sliderRow("Opacity", $state.opacity, 0.05...0.9, isPercent: true)
                sliderRow("Size", $state.fontSize, 20...110, unit: "pt")
                sliderRow("Angle", $state.angle, -90...90, unit: "°")

                Text("Applies to all \(state.pageCount) page\(state.pageCount == 1 ? "" : "s")")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)

                Spacer()

                VStack(spacing: 8) {
                    Button(action: onSave) {
                        Text("Save PDF")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 1.0, green: 0.42, blue: 0.16))
                    .disabled(state.text.trimmingCharacters(in: .whitespaces).isEmpty)
                    .keyboardShortcut(.defaultAction)

                    Button("Cancel", action: onClose)
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                        .keyboardShortcut(.cancelAction)
                }
            }
            .padding(18)
            .frame(width: 230)
        }
    }

    private func sliderRow(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, unit: String = "", isPercent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.system(size: 12, weight: .medium))
                Spacer()
                Text(isPercent ? "\(Int((value.wrappedValue * 100).rounded()))%" : "\(Int(value.wrappedValue.rounded()))\(unit)")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
        }
    }
}
