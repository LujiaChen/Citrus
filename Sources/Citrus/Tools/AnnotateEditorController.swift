import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

enum AnnotateTool: String, CaseIterable, Identifiable {
    case pen = "Pen"
    case arrow = "Arrow"
    case rect = "Rect"
    case text = "Text"
    var id: String { rawValue }
}

enum AnnotateItem: Identifiable {
    case stroke(id: UUID, points: [CGPoint], color: NSColor, width: CGFloat)
    case arrow(id: UUID, start: CGPoint, end: CGPoint, color: NSColor, width: CGFloat)
    case rect(id: UUID, rect: CGRect, color: NSColor, width: CGFloat)
    case text(id: UUID, origin: CGPoint, text: String, color: NSColor, fontSize: CGFloat)

    var id: UUID {
        switch self {
        case .stroke(let id, _, _, _): return id
        case .arrow(let id, _, _, _, _): return id
        case .rect(let id, _, _, _): return id
        case .text(let id, _, _, _, _): return id
        }
    }
}

@MainActor
final class AnnotateState: ObservableObject {
    @Published var sourceURL: URL?
    @Published var cgImage: CGImage?
    @Published var nsImage: NSImage?
    @Published var tool: AnnotateTool = .arrow
    @Published var selectedColorIndex: Int = 0
    @Published var lineWidth: Double = 4.0
    @Published var textInput: String = "Note"
    @Published var items: [AnnotateItem] = []

    static let palette: [(name: String, ns: NSColor, swiftUI: Color)] = [
        ("Orange", NSColor(red: 1.0, green: 0.38, blue: 0.12, alpha: 1), Color(red: 1.0, green: 0.38, blue: 0.12)),
        ("Red", NSColor.systemRed, .red),
        ("Blue", NSColor.systemBlue, .blue),
        ("Green", NSColor.systemGreen, .green),
        ("Yellow", NSColor.systemYellow, .yellow),
        ("Black", NSColor.black, .black),
        ("White", NSColor.white, .white)
    ]

    var currentNSColor: NSColor {
        Self.palette[min(max(selectedColorIndex, 0), Self.palette.count - 1)].ns
    }
}

@MainActor
final class AnnotateEditorController: NSObject, NSWindowDelegate {
    static let shared = AnnotateEditorController()

    private let state = AnnotateState()
    private var window: NSWindow?

    func show(for url: URL) {
        guard let cg = ConversionEngine.loadOrientedCGImage(from: url) else {
            DebugLog.write("Annotate: failed to load \(url.lastPathComponent)")
            return
        }
        state.sourceURL = url
        state.cgImage = cg
        state.nsImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        state.items = []

        if window == nil {
            let root = AnnotateEditorView(
                state: state,
                onCopy: { [weak self] in self?.copyOutput() },
                onSave: { [weak self] in self?.saveOutput() },
                onClose: { [weak self] in self?.window?.close() }
            )
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 820, height: 560),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            w.minSize = NSSize(width: 660, height: 440)
            w.title = "Annotate"
            w.isReleasedWhenClosed = false
            w.level = .floating
            w.delegate = self
            w.contentView = NSHostingView(rootView: root)
            w.center()
            self.window = w
        }

        window?.title = "Annotate — \(url.lastPathComponent)"
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        state.sourceURL = nil
        state.cgImage = nil
        state.nsImage = nil
        state.items = []
    }

    private func renderAnnotated() -> CGImage? {
        guard let cg = state.cgImage else { return nil }
        let w = cg.width
        let h = cg.height
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: w,
            pixelsHigh: h,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let rep, let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        let ctx = nsCtx.cgContext
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Flip into top-left coordinates and wrap in a flipped NSGraphicsContext so text draws right-side up.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)

        let scaleFactor = max(0.5, CGFloat(w) / 600.0)
        for item in state.items {
            AnnotateRenderer.draw(item: item, in: CGRect(x: 0, y: 0, width: w, height: h), scaleFactor: scaleFactor)
        }

        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }

    private func copyOutput() {
        guard let cg = renderAnnotated() else { return }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([img])
        Feedback.success()
    }

    private func saveOutput() {
        guard let url = state.sourceURL, let cg = renderAnnotated() else { return }
        let dest = ToolsEngine.uniqueOutputURL(for: url, suffix: "_annotated", newExtension: "png")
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

private enum AnnotateRenderer {
    static func draw(item: AnnotateItem, in rect: CGRect, scaleFactor: CGFloat) {
        func denorm(_ pt: CGPoint) -> CGPoint {
            CGPoint(x: rect.minX + pt.x * rect.width, y: rect.minY + pt.y * rect.height)
        }

        switch item {
        case .stroke(_, let points, let color, let width):
            guard points.count >= 2 else { return }
            let path = NSBezierPath()
            path.lineWidth = width * scaleFactor
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: denorm(points[0]))
            for p in points.dropFirst() { path.line(to: denorm(p)) }
            color.setStroke()
            path.stroke()

        case .arrow(_, let start, let end, let color, let width):
            let s = denorm(start)
            let e = denorm(end)
            let lw = width * scaleFactor
            color.setStroke()
            color.setFill()
            let line = NSBezierPath()
            line.lineWidth = lw
            line.lineCapStyle = .round
            line.move(to: s)
            line.line(to: e)
            line.stroke()

            let angle = atan2(e.y - s.y, e.x - s.x)
            let headLen = max(12, lw * 4.0)
            let spread: CGFloat = 0.45
            let p1 = CGPoint(x: e.x - headLen * cos(angle - spread), y: e.y - headLen * sin(angle - spread))
            let p2 = CGPoint(x: e.x - headLen * cos(angle + spread), y: e.y - headLen * sin(angle + spread))
            let head = NSBezierPath()
            head.move(to: e)
            head.line(to: p1)
            head.line(to: p2)
            head.close()
            head.fill()

        case .rect(_, let normRect, let color, let width):
            let r = CGRect(
                x: rect.minX + normRect.minX * rect.width,
                y: rect.minY + normRect.minY * rect.height,
                width: normRect.width * rect.width,
                height: normRect.height * rect.height
            )
            let path = NSBezierPath(roundedRect: r, xRadius: 4 * scaleFactor, yRadius: 4 * scaleFactor)
            path.lineWidth = width * scaleFactor
            color.setStroke()
            path.stroke()

        case .text(_, let origin, let text, let color, let fontSize):
            let pt = denorm(origin)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize * scaleFactor, weight: .bold),
                .foregroundColor: color
            ]
            (text as NSString).draw(at: pt, withAttributes: attrs)
        }
    }
}

private struct AnnotateEditorView: View {
    @ObservedObject var state: AnnotateState
    let onCopy: () -> Void
    let onSave: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("Tool", selection: $state.tool) {
                    ForEach(AnnotateTool.allCases) { t in
                        Text(t.rawValue).tag(t)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 240)

                HStack(spacing: 5) {
                    ForEach(0..<AnnotateState.palette.count, id: \.self) { i in
                        Circle()
                            .fill(AnnotateState.palette[i].swiftUI)
                            .frame(width: 18, height: 18)
                            .overlay(
                                Circle()
                                    .strokeBorder(state.selectedColorIndex == i ? Color.primary : Color.black.opacity(0.2), lineWidth: state.selectedColorIndex == i ? 2.0 : 0.7)
                            )
                            .contentShape(Circle())
                            .onTapGesture { state.selectedColorIndex = i }
                    }
                }

                Slider(value: $state.lineWidth, in: 1.5...12.0)
                    .frame(width: 80)

                if state.tool == .text {
                    TextField("Text", text: $state.textInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)
                }

                Spacer()

                Button("Undo") {
                    if !state.items.isEmpty { state.items.removeLast() }
                }
                .buttonStyle(.bordered)
                .disabled(state.items.isEmpty)

                Button("Clear") { state.items.removeAll() }
                    .buttonStyle(.bordered)
                    .disabled(state.items.isEmpty)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if let img = state.nsImage {
                    AnnotateCanvasRepresentable(image: img, state: state)
                        .padding(16)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            HStack {
                Text(state.tool == .text ? "Click anywhere on the image to place text" : "Drag on the image to draw")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Copy", action: onCopy)
                    .buttonStyle(.bordered)
                Button("Cancel", action: onClose)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("Save PNG", action: onSave)
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 1.0, green: 0.42, blue: 0.16))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }
}

private struct AnnotateCanvasRepresentable: NSViewRepresentable {
    let image: NSImage
    @ObservedObject var state: AnnotateState

    func makeNSView(context: Context) -> AnnotateCanvasView {
        let v = AnnotateCanvasView()
        v.image = image
        v.state = state
        return v
    }

    func updateNSView(_ nsView: AnnotateCanvasView, context: Context) {
        nsView.image = image
        nsView.items = state.items
        nsView.needsDisplay = true
    }
}

private final class AnnotateCanvasView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var items: [AnnotateItem] = [] { didSet { needsDisplay = true } }
    weak var state: AnnotateState?

    private var activeItem: AnnotateItem?
    private var strokePoints: [CGPoint] = []
    private var strokeColor: NSColor = .black
    private var strokeWidth: CGFloat = 4.0
    private var startPoint: CGPoint?

    override var isFlipped: Bool { true }

    private func imageDrawRect() -> CGRect {
        guard let image, image.size.width > 0, image.size.height > 0 else { return .zero }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let w = image.size.width * scale
        let h = image.size.height * scale
        return CGRect(x: (bounds.width - w) * 0.5, y: (bounds.height - h) * 0.5, width: w, height: h)
    }

    private func normPoint(_ pt: CGPoint, in draw: CGRect) -> CGPoint {
        CGPoint(
            x: min(max((pt.x - draw.minX) / max(draw.width, 1), 0), 1),
            y: min(max((pt.y - draw.minY) / max(draw.height, 1), 0), 1)
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let image else { return }
        let draw = imageDrawRect()
        guard draw.width > 1, draw.height > 1 else { return }
        image.draw(in: draw)

        let sf = max(0.5, draw.width / 600.0)
        for item in items {
            AnnotateRenderer.draw(item: item, in: draw, scaleFactor: sf)
        }
        if strokePoints.count >= 2 {
            let path = NSBezierPath()
            path.lineWidth = strokeWidth * sf
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: CGPoint(x: draw.minX + strokePoints[0].x * draw.width, y: draw.minY + strokePoints[0].y * draw.height))
            for pt in strokePoints.dropFirst() {
                path.line(to: CGPoint(x: draw.minX + pt.x * draw.width, y: draw.minY + pt.y * draw.height))
            }
            strokeColor.setStroke()
            path.stroke()
        } else if let active = activeItem {
            AnnotateRenderer.draw(item: active, in: draw, scaleFactor: sf)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let state else { return }
        let draw = imageDrawRect()
        let pt = convert(event.locationInWindow, from: nil)
        guard draw.contains(pt) else { return }
        let np = normPoint(pt, in: draw)

        if state.tool == .text {
            let txt = state.textInput.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !txt.isEmpty else { return }
            state.items.append(.text(
                id: UUID(),
                origin: np,
                text: txt,
                color: state.currentNSColor,
                fontSize: CGFloat(14 + state.lineWidth * 2.0)
            ))
            return
        }

        startPoint = np
        if state.tool == .pen {
            strokePoints = [np]
            strokeColor = state.currentNSColor
            strokeWidth = CGFloat(state.lineWidth)
            activeItem = nil
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let state, let start = startPoint else { return }
        let draw = imageDrawRect()
        let np = normPoint(convert(event.locationInWindow, from: nil), in: draw)

        switch state.tool {
        case .pen:
            strokePoints.append(np)
        case .arrow:
            activeItem = .arrow(id: UUID(), start: start, end: np, color: state.currentNSColor, width: CGFloat(state.lineWidth))
        case .rect:
            let r = CGRect(x: min(start.x, np.x), y: min(start.y, np.y), width: abs(np.x - start.x), height: abs(np.y - start.y))
            activeItem = .rect(id: UUID(), rect: r, color: state.currentNSColor, width: CGFloat(state.lineWidth))
        case .text:
            break
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if strokePoints.count >= 2 {
            state?.items.append(.stroke(id: UUID(), points: strokePoints, color: strokeColor, width: strokeWidth))
        } else if let active = activeItem {
            state?.items.append(active)
        }
        activeItem = nil
        strokePoints = []
        startPoint = nil
        needsDisplay = true
    }
}
