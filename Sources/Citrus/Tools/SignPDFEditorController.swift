import AppKit
import SwiftUI
import PDFKit

@MainActor
final class SignPDFState: ObservableObject {
    @Published var sourceURL: URL?
    @Published var pageCount: Int = 1
    @Published var selectedPageIndex: Int = 0
    @Published var pagePreview: NSImage?
    @Published var strokes: [[CGPoint]] = []
    /// Normalized signature placement center in 0...1 top-left page coordinates.
    @Published var signatureCenter: CGPoint = CGPoint(x: 0.72, y: 0.84)
    @Published var signatureScale: Double = 0.28
}

@MainActor
final class SignPDFEditorController: NSObject, NSWindowDelegate {
    static let shared = SignPDFEditorController()

    private let state = SignPDFState()
    private var pdfDoc: PDFDocument?
    private var window: NSWindow?

    func show(for url: URL) {
        guard let doc = PDFDocument(url: url), doc.pageCount > 0 else {
            DebugLog.write("SignPDF: could not open PDF \(url.lastPathComponent)")
            NativeNotifier.notifyError(title: "Cannot open PDF", message: "Could not open \(url.lastPathComponent).")
            return
        }
        guard !doc.isLocked else {
            NativeNotifier.notifyError(title: "PDF is locked", message: "\(url.lastPathComponent) is password-protected.")
            return
        }
        self.pdfDoc = doc
        state.sourceURL = url
        state.pageCount = doc.pageCount
        state.selectedPageIndex = max(0, doc.pageCount - 1)
        state.strokes = []
        state.signatureCenter = CGPoint(x: 0.72, y: 0.84)
        updatePreview()

        if window == nil {
            let root = SignPDFEditorView(
                state: state,
                onPageChanged: { [weak self] in self?.updatePreview() },
                onSave: { [weak self] in self?.saveSignedPDF() },
                onClose: { [weak self] in self?.window?.close() }
            )
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            w.minSize = NSSize(width: 640, height: 460)
            w.title = "Sign PDF"
            w.isReleasedWhenClosed = false
            w.level = .floating
            w.delegate = self
            w.contentView = NSHostingView(rootView: root)
            w.center()
            self.window = w
        }

        window?.title = "Sign — \(url.lastPathComponent)"
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        pdfDoc = nil
        state.sourceURL = nil
        state.pagePreview = nil
        state.strokes = []
    }

    private func updatePreview() {
        guard let doc = pdfDoc,
              let page = doc.page(at: min(max(state.selectedPageIndex, 0), doc.pageCount - 1)) else { return }
        let size = ConversionEngine.orientedPDFPageSize(page)
        state.pagePreview = page.thumbnail(of: NSSize(width: size.width * 1.5, height: size.height * 1.5), for: .cropBox)
    }

    private func saveSignedPDF() {
        guard let url = state.sourceURL, !state.strokes.isEmpty else { return }
        let targetPageIdx = state.selectedPageIndex
        let strokes = state.strokes
        let sigCenter = state.signatureCenter
        let sigScale = CGFloat(state.signatureScale)
        let revealInFinder = AppSettings.shared.revealInFinder

        window?.close()

        Task.detached(priority: .userInitiated) {
            guard let doc = PDFDocument(url: url), !doc.isLocked, doc.pageCount > 0 else {
                await MainActor.run {
                    NativeNotifier.notifyError(title: "Sign PDF failed", message: "Could not open \(url.lastPathComponent)")
                }
                return
            }

            let clampedIdx = min(max(targetPageIdx, 0), doc.pageCount - 1)
            var mediaBox = CGRect(origin: .zero, size: doc.page(at: 0).map { ConversionEngine.orientedPDFPageSize($0) } ?? CGSize(width: 612, height: 792))
            let dest: URL
            do {
                dest = try OutputFile.create(for: url, suffix: "_signed", newExtension: "pdf") { partial in
                    guard let pdfCtx = CGContext(partial as CFURL, mediaBox: &mediaBox, nil) else {
                        throw ConversionError.ioFailed("Could not create output PDF")
                    }

                    for i in 0..<doc.pageCount {
                        autoreleasepool {
                            guard let page = doc.page(at: i) else { return }
                            let displaySize = ConversionEngine.orientedPDFPageSize(page)
                            let box = CGRect(origin: .zero, size: displaySize)
                            pdfCtx.beginPDFPage(ConversionEngine.pdfMediaBoxDictionary(box))
                            page.draw(with: .cropBox, to: pdfCtx)

                            if i == clampedIdx {
                                let sigW = box.width * sigScale
                                let sigH = sigW * 0.5
                                let cx = box.minX + sigCenter.x * box.width
                                let cy = box.minY + (1.0 - sigCenter.y) * box.height
                                let sigRect = CGRect(x: cx - sigW * 0.5, y: cy - sigH * 0.5, width: sigW, height: sigH)

                                pdfCtx.saveGState()
                                pdfCtx.setStrokeColor(CGColor(red: 0.05, green: 0.12, blue: 0.35, alpha: 1.0))
                                pdfCtx.setLineWidth(2.2)
                                pdfCtx.setLineCap(.round)
                                pdfCtx.setLineJoin(.round)

                                for stroke in strokes where stroke.count >= 2 {
                                    pdfCtx.move(to: CGPoint(
                                        x: sigRect.minX + stroke[0].x * sigRect.width,
                                        y: sigRect.minY + (1.0 - stroke[0].y) * sigRect.height
                                    ))
                                    for pt in stroke.dropFirst() {
                                        pdfCtx.addLine(to: CGPoint(
                                            x: sigRect.minX + pt.x * sigRect.width,
                                            y: sigRect.minY + (1.0 - pt.y) * sigRect.height
                                        ))
                                    }
                                    pdfCtx.strokePath()
                                }
                                pdfCtx.restoreGState()
                            }

                            pdfCtx.endPDFPage()
                        }
                    }
                    pdfCtx.closePDF()
                }
            } catch {
                await MainActor.run {
                    NativeNotifier.notifyError(title: "Sign PDF failed", message: error.localizedDescription)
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

private struct SignPDFEditorView: View {
    @ObservedObject var state: SignPDFState
    let onPageChanged: () -> Void
    let onSave: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            // Live page placement preview (click/drag to move signature)
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if let preview = state.pagePreview {
                    SignPagePlacementView(image: preview, state: state)
                        .padding(20)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            // Right sidebar: signature pad + controls
            VStack(alignment: .leading, spacing: 12) {
                Text("Draw Signature")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)

                SignaturePadRepresentable(state: state)
                    .frame(height: 112)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.black.opacity(0.18), lineWidth: 0.8)
                    )

                HStack {
                    Button("Clear Signature") { state.strokes.removeAll() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Spacer()
                }

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Size").font(.system(size: 12, weight: .medium))
                        Spacer()
                        Text("\(Int((state.signatureScale * 100).rounded()))%")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $state.signatureScale, in: 0.14...0.50)
                }

                if state.pageCount > 1 {
                    HStack {
                        Text("Page").font(.system(size: 12, weight: .medium))
                        Spacer()
                        Stepper(
                            "\(state.selectedPageIndex + 1) / \(state.pageCount)",
                            value: Binding(
                                get: { state.selectedPageIndex },
                                set: {
                                    state.selectedPageIndex = min(max($0, 0), state.pageCount - 1)
                                    onPageChanged()
                                }
                            ),
                            in: 0...(state.pageCount - 1)
                        )
                    }
                }

                Text("Click or drag on the page to position your signature.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                Spacer()

                VStack(spacing: 8) {
                    Button(action: onSave) {
                        Text("Save Signed PDF")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 1.0, green: 0.42, blue: 0.16))
                    .disabled(state.strokes.isEmpty)
                    .keyboardShortcut(.defaultAction)

                    Button("Cancel", action: onClose)
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                        .keyboardShortcut(.cancelAction)
                }
            }
            .padding(18)
            .frame(width: 260)
        }
    }
}

private struct SignaturePadRepresentable: NSViewRepresentable {
    @ObservedObject var state: SignPDFState

    func makeNSView(context: Context) -> SignaturePadView {
        let v = SignaturePadView()
        v.state = state
        return v
    }

    func updateNSView(_ nsView: SignaturePadView, context: Context) {
        nsView.strokes = state.strokes
        nsView.needsDisplay = true
    }
}

private final class SignaturePadView: NSView {
    weak var state: SignPDFState?
    var strokes: [[CGPoint]] = [] { didSet { needsDisplay = true } }
    private var activeStroke: [CGPoint] = []

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor.white.setFill()
        bounds.fill()

        // Subtle baseline
        NSColor.black.withAlphaComponent(0.12).setStroke()
        let line = NSBezierPath()
        line.move(to: NSPoint(x: 12, y: bounds.height * 0.78))
        line.line(to: NSPoint(x: bounds.width - 12, y: bounds.height * 0.78))
        line.lineWidth = 0.8
        line.stroke()

        NSColor(red: 0.05, green: 0.12, blue: 0.35, alpha: 1.0).setStroke()
        for stroke in strokes + (activeStroke.isEmpty ? [] : [activeStroke]) where stroke.count >= 2 {
            let p = NSBezierPath()
            p.lineWidth = 2.4
            p.lineCapStyle = .round
            p.lineJoinStyle = .round
            p.move(to: NSPoint(x: stroke[0].x * bounds.width, y: stroke[0].y * bounds.height))
            for pt in stroke.dropFirst() {
                p.line(to: NSPoint(x: pt.x * bounds.width, y: pt.y * bounds.height))
            }
            p.stroke()
        }
    }

    private func norm(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return CGPoint(
            x: min(max(p.x / max(bounds.width, 1), 0), 1),
            y: min(max(p.y / max(bounds.height, 1), 0), 1)
        )
    }

    override func mouseDown(with event: NSEvent) {
        activeStroke = [norm(event)]
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        activeStroke.append(norm(event))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if activeStroke.count >= 2 {
            state?.strokes.append(activeStroke)
        }
        activeStroke = []
        needsDisplay = true
    }
}

private struct SignPagePlacementView: NSViewRepresentable {
    let image: NSImage
    @ObservedObject var state: SignPDFState

    func makeNSView(context: Context) -> SignPageCanvasView {
        let v = SignPageCanvasView()
        v.state = state
        return v
    }

    func updateNSView(_ nsView: SignPageCanvasView, context: Context) {
        nsView.image = image
        nsView.strokes = state.strokes
        nsView.signatureCenter = state.signatureCenter
        nsView.signatureScale = CGFloat(state.signatureScale)
        nsView.needsDisplay = true
    }
}

private final class SignPageCanvasView: NSView {
    weak var state: SignPDFState?
    var image: NSImage?
    var strokes: [[CGPoint]] = []
    var signatureCenter: CGPoint = CGPoint(x: 0.72, y: 0.84)
    var signatureScale: CGFloat = 0.28

    override var isFlipped: Bool { true }

    private func pageRect() -> CGRect {
        guard let image, image.size.width > 0, image.size.height > 0 else { return .zero }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let w = image.size.width * scale
        let h = image.size.height * scale
        return CGRect(x: (bounds.width - w) * 0.5, y: (bounds.height - h) * 0.5, width: w, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let image else { return }
        let pr = pageRect()
        NSColor.white.setFill()
        pr.fill()
        image.draw(in: pr)
        NSColor.black.withAlphaComponent(0.18).setStroke()
        NSBezierPath(rect: pr).stroke()

        let sigW = pr.width * signatureScale
        let sigH = sigW * 0.5
        let cx = pr.minX + signatureCenter.x * pr.width
        let cy = pr.minY + signatureCenter.y * pr.height
        let sigRect = CGRect(x: cx - sigW * 0.5, y: cy - sigH * 0.5, width: sigW, height: sigH)

        // Subtle dashed placement frame
        let frame = NSBezierPath(roundedRect: sigRect, xRadius: 4, yRadius: 4)
        frame.setLineDash([4, 3], count: 2, phase: 0)
        NSColor(red: 1.0, green: 0.42, blue: 0.16, alpha: 0.75).setStroke()
        frame.stroke()

        NSColor(red: 0.05, green: 0.12, blue: 0.35, alpha: 1.0).setStroke()
        for stroke in strokes where stroke.count >= 2 {
            let p = NSBezierPath()
            p.lineWidth = 2.0
            p.lineCapStyle = .round
            p.lineJoinStyle = .round
            p.move(to: NSPoint(x: sigRect.minX + stroke[0].x * sigRect.width, y: sigRect.minY + stroke[0].y * sigRect.height))
            for pt in stroke.dropFirst() {
                p.line(to: NSPoint(x: sigRect.minX + pt.x * sigRect.width, y: sigRect.minY + pt.y * sigRect.height))
            }
            p.stroke()
        }
    }

    private func updateCenter(with event: NSEvent) {
        let pr = pageRect()
        guard pr.width > 1, pr.height > 1 else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let nx = min(max((pt.x - pr.minX) / pr.width, 0.08), 0.92)
        let ny = min(max((pt.y - pr.minY) / pr.height, 0.06), 0.94)
        state?.signatureCenter = CGPoint(x: nx, y: ny)
    }

    override func mouseDown(with event: NSEvent) { updateCenter(with: event) }
    override func mouseDragged(with event: NSEvent) { updateCenter(with: event) }
}
