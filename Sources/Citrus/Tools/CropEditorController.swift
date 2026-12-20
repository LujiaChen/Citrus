import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

enum CropAspect: String, CaseIterable, Identifiable {
    case free = "Free"
    case square = "1:1"
    case wide = "16:9"
    case fourThree = "4:3"
    case threeTwo = "3:2"

    var id: String { rawValue }

    var ratio: CGFloat? {
        switch self {
        case .free: return nil
        case .square: return 1.0
        case .wide: return 16.0 / 9.0
        case .fourThree: return 4.0 / 3.0
        case .threeTwo: return 3.0 / 2.0
        }
    }
}

@MainActor
final class CropEditorState: ObservableObject {
    @Published var sourceURL: URL?
    @Published var cgImage: CGImage?
    @Published var nsImage: NSImage?
    /// Normalized crop rectangle in 0...1 image coordinates (top-left origin).
    @Published var cropRect: CGRect = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
    @Published var aspect: CropAspect = .free

    var pixelCropRect: CGRect {
        guard let cg = cgImage else { return .zero }
        let w = CGFloat(cg.width)
        let h = CGFloat(cg.height)
        return CGRect(
            x: (cropRect.origin.x * w).rounded(),
            y: (cropRect.origin.y * h).rounded(),
            width: max(1, (cropRect.size.width * w).rounded()),
            height: max(1, (cropRect.size.height * h).rounded())
        )
    }

    func applyAspect(_ newAspect: CropAspect) {
        aspect = newAspect
        guard let target = newAspect.ratio, let cg = cgImage else { return }
        let imgRatio = CGFloat(cg.width) / max(CGFloat(cg.height), 1)
        let normRatio = target / imgRatio
        var w = cropRect.width
        var h = w / max(normRatio, 0.001)
        if h > 0.9 {
            h = 0.9
            w = h * normRatio
        }
        if w > 0.9 {
            w = 0.9
            h = w / max(normRatio, 0.001)
        }
        let cx = min(max(cropRect.midX, w * 0.5), 1.0 - w * 0.5)
        let cy = min(max(cropRect.midY, h * 0.5), 1.0 - h * 0.5)
        cropRect = CGRect(x: cx - w * 0.5, y: cy - h * 0.5, width: w, height: h)
    }

    func reset() {
        aspect = .free
        cropRect = CGRect(x: 0.05, y: 0.05, width: 0.9, height: 0.9)
    }
}

@MainActor
final class CropEditorController: NSObject, NSWindowDelegate {
    static let shared = CropEditorController()

    private let state = CropEditorState()
    private var window: NSWindow?

    func show(for url: URL) {
        guard let cg = ConversionEngine.loadOrientedCGImage(from: url) else {
            DebugLog.write("Crop: failed to load \(url.lastPathComponent)")
            return
        }
        state.sourceURL = url
        state.cgImage = cg
        state.nsImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        state.reset()

        if window == nil {
            let root = CropEditorView(
                state: state,
                onSave: { [weak self] in self?.saveCropped() },
                onClose: { [weak self] in self?.window?.close() }
            )
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 760, height: 540),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            w.minSize = NSSize(width: 600, height: 420)
            w.title = "Crop"
            w.isReleasedWhenClosed = false
            w.level = .floating
            w.delegate = self
            w.contentView = NSHostingView(rootView: root)
            w.center()
            self.window = w
        }

        window?.title = "Crop — \(url.lastPathComponent)"
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        state.sourceURL = nil
        state.cgImage = nil
        state.nsImage = nil
    }

    private func saveCropped() {
        guard let url = state.sourceURL,
              let cg = state.cgImage,
              let cropped = cg.cropping(to: state.pixelCropRect) else { return }
        let fmt = FileFormat.detect(from: url) ?? .png
        let ext = (fmt == .jpg || fmt == .png || fmt == .heic || fmt == .tiff || fmt == .webp) ? fmt.fileExtension : "png"
        let utType: UTType = {
            switch ext {
            case "jpg": return .jpeg
            case "heic": return .heic
            case "tiff": return .tiff
            case "webp": return .webP
            default: return .png
            }
        }()
        let dest = ToolsEngine.uniqueOutputURL(for: url, suffix: "_cropped", newExtension: ext)
        guard ConversionEngine.supportsImageIODestination(utType.identifier),
              let destination = CGImageDestinationCreateWithURL(dest as CFURL, utType.identifier as CFString, 1, nil) else {
            NativeNotifier.notifyError(title: "Save failed", message: "Unsupported output format: .\(ext)")
            return
        }
        var props: [CFString: Any] = [:]
        if ext == "jpg" || ext == "heic" || ext == "webp" {
            props[kCGImageDestinationLossyCompressionQuality] = AppSettings.shared.jpegQuality
        }
        CGImageDestinationAddImage(destination, cropped, props as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: dest)
            NativeNotifier.notifyError(title: "Save failed", message: "Could not write cropped image.")
            return
        }
        Feedback.success()
        if AppSettings.shared.revealInFinder {
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        }
        window?.close()
    }
}

private struct CropEditorView: View {
    @ObservedObject var state: CropEditorState
    let onSave: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            // Top toolbar
            HStack(spacing: 12) {
                Picker("Aspect", selection: Binding(
                    get: { state.aspect },
                    set: { state.applyAspect($0) }
                )) {
                    ForEach(CropAspect.allCases) { a in
                        Text(a.rawValue).tag(a)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 320)

                Spacer()

                let px = state.pixelCropRect
                Text("\(Int(px.width)) × \(Int(px.height)) px")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)

                Button("Reset") { state.reset() }
                    .buttonStyle(.bordered)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            // Interactive crop canvas
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if let img = state.nsImage {
                    CropCanvasRepresentable(image: img, state: state)
                        .padding(18)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            HStack {
                Text("Drag to draw a new crop area, or drag inside to reposition")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", action: onClose)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("Save Crop", action: onSave)
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 1.0, green: 0.42, blue: 0.16))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }
}

private struct CropCanvasRepresentable: NSViewRepresentable {
    let image: NSImage
    @ObservedObject var state: CropEditorState

    func makeNSView(context: Context) -> CropCanvasView {
        let v = CropCanvasView()
        v.image = image
        v.cropRect = state.cropRect
        v.aspectRatio = state.aspect.ratio
        v.onRectChanged = { rect in
            state.cropRect = rect
        }
        return v
    }

    func updateNSView(_ nsView: CropCanvasView, context: Context) {
        nsView.image = image
        nsView.aspectRatio = state.aspect.ratio
        if !nsView.isDragging {
            nsView.cropRect = state.cropRect
        }
        nsView.needsDisplay = true
    }
}

private final class CropCanvasView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var cropRect: CGRect = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8) { didSet { needsDisplay = true } }
    var aspectRatio: CGFloat? = nil
    var onRectChanged: ((CGRect) -> Void)?
    private(set) var isDragging = false

    private var dragMode: DragMode = .none
    private var dragStart: CGPoint = .zero
    private var initialRect: CGRect = .zero

    private enum DragMode {
        case none, move, drawNew
    }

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

        let cr = normToView(cropRect, in: draw)

        // Dim outside area
        let maskPath = NSBezierPath(rect: draw)
        maskPath.appendRect(cr)
        maskPath.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.50).setFill()
        maskPath.fill()

        // Rule-of-thirds grid
        NSColor.white.withAlphaComponent(0.45).setStroke()
        let grid = NSBezierPath()
        grid.lineWidth = 0.7
        for i in 1...2 {
            let fx = cr.minX + cr.width * CGFloat(i) / 3.0
            let fy = cr.minY + cr.height * CGFloat(i) / 3.0
            grid.move(to: NSPoint(x: fx, y: cr.minY))
            grid.line(to: NSPoint(x: fx, y: cr.maxY))
            grid.move(to: NSPoint(x: cr.minX, y: fy))
            grid.line(to: NSPoint(x: cr.maxX, y: fy))
        }
        grid.stroke()

        // Crisp orange-accent border & corner handles
        NSColor(red: 1.0, green: 0.46, blue: 0.16, alpha: 0.95).setStroke()
        let border = NSBezierPath(rect: cr)
        border.lineWidth = 2.0
        border.stroke()

        let handleSize: CGFloat = 8
        NSColor.white.setFill()
        for pt in [
            CGPoint(x: cr.minX, y: cr.minY),
            CGPoint(x: cr.maxX, y: cr.minY),
            CGPoint(x: cr.minX, y: cr.maxY),
            CGPoint(x: cr.maxX, y: cr.maxY)
        ] {
            let hr = CGRect(x: pt.x - handleSize * 0.5, y: pt.y - handleSize * 0.5, width: handleSize, height: handleSize)
            NSBezierPath(ovalIn: hr).fill()
            NSBezierPath(ovalIn: hr).stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let draw = imageDrawRect()
        let pt = convert(event.locationInWindow, from: nil)
        guard draw.contains(pt) else { return }
        isDragging = true
        dragStart = pt
        initialRect = cropRect
        let cr = normToView(cropRect, in: draw)
        dragMode = cr.contains(pt) ? .move : .drawNew
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let draw = imageDrawRect()
        guard draw.width > 1, draw.height > 1 else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let clampedX = min(max(pt.x, draw.minX), draw.maxX)
        let clampedY = min(max(pt.y, draw.minY), draw.maxY)

        if dragMode == .move {
            let dx = (clampedX - dragStart.x) / draw.width
            let dy = (clampedY - dragStart.y) / draw.height
            let nx = min(max(initialRect.minX + dx, 0), 1.0 - initialRect.width)
            let ny = min(max(initialRect.minY + dy, 0), 1.0 - initialRect.height)
            cropRect = CGRect(x: nx, y: ny, width: initialRect.width, height: initialRect.height)
        } else {
            let dxPx = clampedX - dragStart.x
            let dyPx = clampedY - dragStart.y
            var rectW = max(12.0, abs(dxPx))
            var rectH = max(12.0, abs(dyPx))
            if let ratio = aspectRatio, ratio > 0 {
                if rectW / rectH > ratio {
                    rectH = rectW / ratio
                } else {
                    rectW = rectH * ratio
                }
                let maxW = dxPx >= 0 ? (draw.maxX - dragStart.x) : (dragStart.x - draw.minX)
                let maxH = dyPx >= 0 ? (draw.maxY - dragStart.y) : (dragStart.y - draw.minY)
                if rectW > maxW && maxW > 0 {
                    rectW = maxW
                    rectH = rectW / ratio
                }
                if rectH > maxH && maxH > 0 {
                    rectH = maxH
                    rectW = rectH * ratio
                }
            }
            let originX = dxPx >= 0 ? dragStart.x : dragStart.x - rectW
            let originY = dyPx >= 0 ? dragStart.y : dragStart.y - rectH
            let x0 = (originX - draw.minX) / draw.width
            let y0 = (originY - draw.minY) / draw.height
            let w = max(0.02, rectW / draw.width)
            let h = max(0.02, rectH / draw.height)
            cropRect = CGRect(x: min(max(x0, 0), 1.0 - w), y: min(max(y0, 0), 1.0 - h), width: w, height: h)
        }
        onRectChanged?(cropRect)
    }

    override func mouseUp(with event: NSEvent) {
        isDragging = false
        dragMode = .none
    }
}
