import AppKit
import SwiftUI
import CoreImage
import ImageIO
import PDFKit
import Vision
import UniformTypeIdentifiers

enum RedactStyle: String, CaseIterable, Identifiable {
    case black = "Blackout"
    case pixelate = "Pixelate"
    case blur = "Blur"
    var id: String { rawValue }
}

struct RedactBox: Identifiable, Equatable {
    let id = UUID()
    /// Normalized 0...1 coordinates with top-left origin.
    let rect: CGRect
}

@MainActor
final class RedactEditorState: ObservableObject {
    @Published var sourceURL: URL?
    @Published var cgImage: CGImage?
    @Published var nsImage: NSImage?
    @Published var boxes: [RedactBox] = []
    @Published var detectedTextBoxes: [CGRect] = []
    @Published var style: RedactStyle = .black
    @Published var isScanningOCR: Bool = false
    @Published var statusMessage: String?
}

@MainActor
final class RedactEditorController: NSObject, NSWindowDelegate {
    static let shared = RedactEditorController()
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    private let state = RedactEditorState()
    private var window: NSWindow?
    private var scanGeneration: Int = 0

    func show(for url: URL) {
        let loadedCG: CGImage?
        if url.pathExtension.lowercased() == "pdf" {
            guard let doc = PDFDocument(url: url), !doc.isLocked, doc.pageCount > 0 else {
                NativeNotifier.notifyError(title: "Redact unavailable", message: "Could not open PDF or it is password-protected.")
                return
            }
            if doc.pageCount > 1 {
                NativeNotifier.notifyError(
                    title: "Multipage PDF not supported",
                    message: "Redact currently exports a single PNG and cannot safely edit a \(doc.pageCount)-page PDF. Split the PDF first."
                )
                return
            }
            guard let page = doc.page(at: 0) else { return }
            let bounds = page.bounds(for: .mediaBox)
            let thumb = page.thumbnail(of: NSSize(width: bounds.width * 2.0, height: bounds.height * 2.0), for: .mediaBox)
            var rect = CGRect(origin: .zero, size: thumb.size)
            loadedCG = thumb.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        } else {
            loadedCG = ConversionEngine.loadOrientedCGImage(from: url)
        }

        guard let cg = loadedCG else {
            DebugLog.write("Redact: failed to load \(url.lastPathComponent)")
            return
        }

        state.sourceURL = url
        state.cgImage = cg
        state.nsImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        state.boxes = []
        state.detectedTextBoxes = []
        state.isScanningOCR = false
        state.statusMessage = nil

        if window == nil {
            let root = RedactEditorView(
                state: state,
                onScanOCR: { [weak self] in self?.scanOCR() },
                onSave: { [weak self] in self?.saveRedacted() },
                onClose: { [weak self] in self?.window?.close() }
            )
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 780, height: 550),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            w.minSize = NSSize(width: 620, height: 430)
            w.title = "Redact"
            w.isReleasedWhenClosed = false
            w.level = .floating
            w.delegate = self
            w.contentView = NSHostingView(rootView: root)
            w.center()
            self.window = w
        }

        window?.title = "Redact — \(url.lastPathComponent)"
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        state.sourceURL = nil
        state.cgImage = nil
        state.nsImage = nil
        state.boxes = []
        state.detectedTextBoxes = []
        state.isScanningOCR = false
        state.statusMessage = nil
    }

    private func scanOCR() {
        guard let targetURL = state.sourceURL, let cg = state.cgImage, !state.isScanningOCR else { return }
        scanGeneration += 1
        let gen = scanGeneration
        state.isScanningOCR = true
        state.statusMessage = "Scanning text with Vision..."

        Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            let handler = VNImageRequestHandler(cgImage: cg, options: [:])
            do {
                try handler.perform([request])
                let rects: [CGRect] = (request.results ?? []).map { obs in
                    // Vision returns bottom-left normalized coords -> flip to top-left normalized coords.
                    let bb = obs.boundingBox
                    return CGRect(
                        x: bb.origin.x,
                        y: 1.0 - bb.origin.y - bb.size.height,
                        width: bb.size.width,
                        height: bb.size.height
                    ).insetBy(dx: -0.004, dy: -0.003)
                }
                await MainActor.run {
                    guard self.scanGeneration == gen, self.state.sourceURL == targetURL else { return }
                    self.state.isScanningOCR = false
                    self.state.detectedTextBoxes = rects
                    self.state.statusMessage = rects.isEmpty ? "No text detected" : "Found \(rects.count) text regions — click any to redact"
                }
            } catch {
                await MainActor.run {
                    guard self.scanGeneration == gen, self.state.sourceURL == targetURL else { return }
                    self.state.isScanningOCR = false
                    self.state.statusMessage = "OCR failed: \(error.localizedDescription)"
                }
            }
        }
    }

    private func renderRedacted() -> CGImage? {
        guard let cg = state.cgImage else { return nil }
        let w = cg.width
        let h = cg.height
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let fullRect = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.draw(cg, in: fullRect)

        let ciInput = state.style == .black ? nil : CIImage(cgImage: cg)
        let pixScale = max(12.0, Double(min(w, h)) / 36.0)
        let blurRadius = max(14.0, Double(min(w, h)) / 42.0)

        for box in state.boxes {
            let r = box.rect
            // Flip from top-left normalized coords to CoreGraphics bottom-left coords.
            let pxRect = CGRect(
                x: r.origin.x * CGFloat(w),
                y: (1.0 - r.origin.y - r.size.height) * CGFloat(h),
                width: r.size.width * CGFloat(w),
                height: r.size.height * CGFloat(h)
            ).intersection(fullRect).integral
            guard !pxRect.isEmpty else { continue }

            if state.style == .black || ciInput == nil {
                ctx.setFillColor(CGColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 1.0))
                ctx.fill(pxRect)
            } else if let input = ciInput {
                let pad = CGFloat(state.style == .pixelate ? ceil(pixScale) : ceil(blurRadius * 3.0))
                let sourceRegion = pxRect.insetBy(dx: -pad, dy: -pad).intersection(fullRect)
                let croppedInput = input.cropped(to: sourceRegion).clampedToExtent()
                let filtered: CIImage
                if state.style == .pixelate {
                    filtered = croppedInput.applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: pixScale])
                } else {
                    filtered = croppedInput.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blurRadius])
                }
                let finalRegion = filtered.cropped(to: pxRect)
                if let patch = Self.ciContext.createCGImage(finalRegion, from: pxRect) {
                    ctx.draw(patch, in: pxRect)
                } else {
                    // Fail closed: never leave unredacted source pixels visible if filter rendering fails.
                    DebugLog.write("Redact: filter render failed for \(pxRect); falling back to solid blackout")
                    ctx.setFillColor(CGColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 1.0))
                    ctx.fill(pxRect)
                }
            }
        }

        return ctx.makeImage()
    }

    private func saveRedacted() {
        guard let url = state.sourceURL, let cg = renderRedacted() else { return }
        let dest = ToolsEngine.uniqueOutputURL(for: url, suffix: "_redacted", newExtension: "png")
        guard let destination = CGImageDestinationCreateWithURL(dest as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return
        }
        CGImageDestinationAddImage(destination, cg, nil)
        guard CGImageDestinationFinalize(destination) else { return }
        Feedback.success()
        if AppSettings.shared.revealInFinder {
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        }
        window?.close()
    }
}

private struct RedactEditorView: View {
    @ObservedObject var state: RedactEditorState
    let onScanOCR: () -> Void
    let onSave: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("Style", selection: $state.style) {
                    ForEach(RedactStyle.allCases) { s in
                        Text(s.rawValue).tag(s)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 240)

                Button(action: onScanOCR) {
                    if state.isScanningOCR {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Detect Text", systemImage: "text.viewfinder")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(state.isScanningOCR)

                Spacer()

                Button("Undo") {
                    if !state.boxes.isEmpty { state.boxes.removeLast() }
                }
                .buttonStyle(.bordered)
                .disabled(state.boxes.isEmpty)

                Button("Clear") {
                    state.boxes.removeAll()
                }
                .buttonStyle(.bordered)
                .disabled(state.boxes.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if let img = state.nsImage {
                    RedactCanvasRepresentable(image: img, state: state)
                        .padding(16)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            HStack {
                Text(state.statusMessage ?? "Drag over sensitive areas to mask them")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("Cancel", action: onClose)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("Save PNG", action: onSave)
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 1.0, green: 0.42, blue: 0.16))
                    .disabled(state.boxes.isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }
}

private struct RedactCanvasRepresentable: NSViewRepresentable {
    let image: NSImage
    @ObservedObject var state: RedactEditorState

    func makeNSView(context: Context) -> RedactCanvasView {
        let v = RedactCanvasView()
        v.image = image
        v.boxes = state.boxes
        v.detectedTextBoxes = state.detectedTextBoxes
        v.style = state.style
        v.onAddBox = { rect in
            state.boxes.append(RedactBox(rect: rect))
        }
        v.onToggleOCRBox = { rect in
            if let idx = state.boxes.firstIndex(where: { $0.rect.intersects(rect) && $0.rect == rect }) {
                state.boxes.remove(at: idx)
            } else {
                state.boxes.append(RedactBox(rect: rect))
            }
        }
        return v
    }

    func updateNSView(_ nsView: RedactCanvasView, context: Context) {
        nsView.image = image
        nsView.boxes = state.boxes
        nsView.detectedTextBoxes = state.detectedTextBoxes
        nsView.style = state.style
        nsView.needsDisplay = true
    }
}

private final class RedactCanvasView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var boxes: [RedactBox] = [] { didSet { needsDisplay = true } }
    var detectedTextBoxes: [CGRect] = [] { didSet { needsDisplay = true } }
    var style: RedactStyle = .pixelate { didSet { needsDisplay = true } }
    var onAddBox: ((CGRect) -> Void)?
    var onToggleOCRBox: ((CGRect) -> Void)?

    private var dragStart: CGPoint?
    private var currentDragRect: CGRect?

    override var isFlipped: Bool { true }

    private func imageDrawRect() -> CGRect {
        guard let image, image.size.width > 0, image.size.height > 0 else { return .zero }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let w = image.size.width * scale
        let h = image.size.height * scale
        return CGRect(x: (bounds.width - w) * 0.5, y: (bounds.height - h) * 0.5, width: w, height: h)
    }

    private func normToView(_ r: CGRect, in draw: CGRect) -> CGRect {
        CGRect(
            x: draw.minX + r.minX * draw.width,
            y: draw.minY + r.minY * draw.height,
            width: r.width * draw.width,
            height: r.height * draw.height
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let image else { return }
        let draw = imageDrawRect()
        guard draw.width > 1, draw.height > 1 else { return }

        image.draw(in: draw)

        // Draw OCR candidate outlines
        for ocr in detectedTextBoxes {
            let vr = normToView(ocr, in: draw)
            let p = NSBezierPath(roundedRect: vr, xRadius: 3, yRadius: 3)
            p.setLineDash([3, 2], count: 2, phase: 0)
            p.lineWidth = 1.0
            NSColor(red: 1.0, green: 0.46, blue: 0.16, alpha: 0.55).setStroke()
            p.stroke()
        }

        // Draw active redaction masks
        for box in boxes {
            let vr = normToView(box.rect, in: draw)
            switch style {
            case .black:
                NSColor.black.withAlphaComponent(0.95).setFill()
            case .pixelate:
                NSColor(white: 0.18, alpha: 0.72).setFill()
            case .blur:
                NSColor(white: 0.45, alpha: 0.65).setFill()
            }
            NSBezierPath(roundedRect: vr, xRadius: 2, yRadius: 2).fill()
            NSColor.white.withAlphaComponent(0.55).setStroke()
            let b = NSBezierPath(roundedRect: vr, xRadius: 2, yRadius: 2)
            b.lineWidth = 1.0
            b.stroke()
        }

        // Draw in-progress drag box
        if let active = currentDragRect {
            let vr = normToView(active, in: draw)
            NSColor(red: 1.0, green: 0.42, blue: 0.16, alpha: 0.25).setFill()
            NSBezierPath(rect: vr).fill()
            NSColor(red: 1.0, green: 0.42, blue: 0.16, alpha: 0.95).setStroke()
            let b = NSBezierPath(rect: vr)
            b.lineWidth = 1.5
            b.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let draw = imageDrawRect()
        let pt = convert(event.locationInWindow, from: nil)
        guard draw.contains(pt) else { return }
        dragStart = pt
        currentDragRect = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let draw = imageDrawRect()
        guard draw.width > 1, draw.height > 1 else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let cx = min(max(pt.x, draw.minX), draw.maxX)
        let cy = min(max(pt.y, draw.minY), draw.maxY)
        let x = (min(start.x, cx) - draw.minX) / draw.width
        let y = (min(start.y, cy) - draw.minY) / draw.height
        let w = abs(cx - start.x) / draw.width
        let h = abs(cy - start.y) / draw.height
        currentDragRect = CGRect(x: x, y: y, width: w, height: h)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let draw = imageDrawRect()
        let pt = convert(event.locationInWindow, from: nil)
        let dragDistance = dragStart.map { hypot(pt.x - $0.x, pt.y - $0.y) } ?? 0
        if let active = currentDragRect, active.width > 0.01, active.height > 0.01 {
            onAddBox?(active)
        } else if dragDistance < 4.0, draw.contains(pt) {
            let normPt = CGPoint(x: (pt.x - draw.minX) / draw.width, y: (pt.y - draw.minY) / draw.height)
            if let hit = detectedTextBoxes.first(where: { $0.contains(normPt) }) {
                onToggleOCRBox?(hit)
            }
        }
        dragStart = nil
        currentDragRect = nil
        needsDisplay = true
    }
}
