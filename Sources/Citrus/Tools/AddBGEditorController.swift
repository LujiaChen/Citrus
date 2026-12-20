import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

enum BackgroundPreset: String, CaseIterable, Identifiable {
    case sunset = "Sunset"
    case ocean = "Ocean"
    case aurora = "Aurora"
    case midnight = "Midnight"
    case citrus = "Citrus"
    case silver = "Silver"

    var id: String { rawValue }

    var colors: [Color] {
        switch self {
        case .sunset: return [Color(red: 1.0, green: 0.48, blue: 0.32), Color(red: 0.72, green: 0.24, blue: 0.62)]
        case .ocean: return [Color(red: 0.14, green: 0.56, blue: 0.96), Color(red: 0.12, green: 0.80, blue: 0.76)]
        case .aurora: return [Color(red: 0.36, green: 0.32, blue: 0.95), Color(red: 0.20, green: 0.84, blue: 0.72)]
        case .midnight: return [Color(red: 0.10, green: 0.11, blue: 0.16), Color(red: 0.24, green: 0.26, blue: 0.34)]
        case .citrus: return [Color(red: 1.0, green: 0.68, blue: 0.20), Color(red: 0.96, green: 0.32, blue: 0.12)]
        case .silver: return [Color(red: 0.90, green: 0.92, blue: 0.95), Color(red: 0.76, green: 0.80, blue: 0.86)]
        }
    }

    var cgColors: [CGColor] {
        switch self {
        case .sunset: return [CGColor(red: 1.0, green: 0.48, blue: 0.32, alpha: 1), CGColor(red: 0.72, green: 0.24, blue: 0.62, alpha: 1)]
        case .ocean: return [CGColor(red: 0.14, green: 0.56, blue: 0.96, alpha: 1), CGColor(red: 0.12, green: 0.80, blue: 0.76, alpha: 1)]
        case .aurora: return [CGColor(red: 0.36, green: 0.32, blue: 0.95, alpha: 1), CGColor(red: 0.20, green: 0.84, blue: 0.72, alpha: 1)]
        case .midnight: return [CGColor(red: 0.10, green: 0.11, blue: 0.16, alpha: 1), CGColor(red: 0.24, green: 0.26, blue: 0.34, alpha: 1)]
        case .citrus: return [CGColor(red: 1.0, green: 0.68, blue: 0.20, alpha: 1), CGColor(red: 0.96, green: 0.32, blue: 0.12, alpha: 1)]
        case .silver: return [CGColor(red: 0.90, green: 0.92, blue: 0.95, alpha: 1), CGColor(red: 0.76, green: 0.80, blue: 0.86, alpha: 1)]
        }
    }
}

enum AspectPreset: String, CaseIterable, Identifiable {
    case auto = "Auto"
    case square = "1:1"
    case wide = "16:9"
    case fourThree = "4:3"

    var id: String { rawValue }

    var ratio: CGFloat? {
        switch self {
        case .auto: return nil
        case .square: return 1.0
        case .wide: return 16.0 / 9.0
        case .fourThree: return 4.0 / 3.0
        }
    }
}

@MainActor
final class AddBGState: ObservableObject {
    @Published var sourceURL: URL?
    @Published var sourceImage: NSImage?
    @Published var cgImage: CGImage?
    @Published var preset: BackgroundPreset = .citrus
    @Published var aspect: AspectPreset = .auto
    @Published var padding: Double = 64
    @Published var cornerRadius: Double = 18
    @Published var shadowStrength: Double = 0.45
    @Published var statusMessage: String?
}

@MainActor
final class AddBGEditorController: NSObject, NSWindowDelegate {
    static let shared = AddBGEditorController()

    private let state = AddBGState()
    private var window: NSWindow?

    func show(for url: URL) {
        guard let cg = ConversionEngine.loadOrientedCGImage(from: url) else {
            DebugLog.write("AddBG: failed to load image \(url.lastPathComponent)")
            return
        }
        state.sourceURL = url
        state.cgImage = cg
        state.sourceImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        state.statusMessage = nil

        if window == nil {
            let root = AddBGEditorView(
                state: state,
                onCopy: { [weak self] in self?.copyRendered() },
                onSave: { [weak self] in self?.saveRendered() },
                onClose: { [weak self] in self?.window?.close() }
            )
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 780, height: 540),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            w.minSize = NSSize(width: 660, height: 460)
            w.title = "Add Background"
            w.isReleasedWhenClosed = false
            w.level = .floating
            w.delegate = self
            w.contentView = NSHostingView(rootView: root)
            w.center()
            self.window = w
        }

        window?.title = "Add Background — \(url.lastPathComponent)"
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        state.sourceURL = nil
        state.cgImage = nil
        state.sourceImage = nil
        state.statusMessage = nil
    }

    private func renderComposite() -> CGImage? {
        guard let cg = state.cgImage else { return nil }
        let imgW = CGFloat(cg.width)
        let imgH = CGFloat(cg.height)
        let pad = CGFloat(state.padding) * max(1.0, min(imgW, imgH) / 700.0)
        var canvasW = imgW + pad * 2
        var canvasH = imgH + pad * 2

        if let targetRatio = state.aspect.ratio {
            let currentRatio = canvasW / max(canvasH, 1)
            if currentRatio < targetRatio {
                canvasW = canvasH * targetRatio
            } else {
                canvasH = canvasW / targetRatio
            }
        }

        let w = max(1, Int(canvasW.rounded()))
        let h = max(1, Int(canvasH.rounded()))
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

        // Background gradient
        if let gradient = CGGradient(
            colorsSpace: cs,
            colors: state.preset.cgColors as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: canvasH),
                end: CGPoint(x: canvasW, y: 0),
                options: []
            )
        }

        let imgRect = CGRect(
            x: (canvasW - imgW) * 0.5,
            y: (canvasH - imgH) * 0.5,
            width: imgW,
            height: imgH
        )
        let scaleFactor = max(1.0, min(imgW, imgH) / 700.0)
        let cr = CGFloat(state.cornerRadius) * scaleFactor
        let roundedPath = CGPath(roundedRect: imgRect, cornerWidth: cr, cornerHeight: cr, transform: nil)

        // Drop shadow (clipped outside roundedPath so transparent images never get a white backing)
        if state.shadowStrength > 0.01 {
            ctx.saveGState()
            ctx.addRect(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))
            ctx.addPath(roundedPath)
            ctx.clip(using: .evenOdd)
            ctx.setShadow(
                offset: CGSize(width: 0, height: -14 * scaleFactor),
                blur: 36 * scaleFactor * CGFloat(state.shadowStrength + 0.35),
                color: CGColor(red: 0, green: 0, blue: 0, alpha: CGFloat(state.shadowStrength * 0.72))
            )
            ctx.addPath(roundedPath)
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            ctx.fillPath()
            ctx.restoreGState()
        }

        // Clipped rounded image
        ctx.saveGState()
        ctx.addPath(roundedPath)
        ctx.clip()
        ctx.draw(cg, in: imgRect)
        ctx.restoreGState()

        return ctx.makeImage()
    }

    private func copyRendered() {
        guard let cg = renderComposite() else { return }
        let nsImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([nsImage])
        state.statusMessage = "Copied to clipboard"
        Feedback.success()
    }

    private func saveRendered() {
        guard let url = state.sourceURL, let cg = renderComposite() else { return }
        let dest = ToolsEngine.uniqueOutputURL(for: url, suffix: "_framed", newExtension: "png")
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

private struct AddBGEditorView: View {
    @ObservedObject var state: AddBGState
    let onCopy: () -> Void
    let onSave: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            // Live preview canvas
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if let img = state.sourceImage {
                    previewCard(img)
                        .padding(24)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            // Inspector controls
            VStack(alignment: .leading, spacing: 16) {
                Text("Background")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 8)], spacing: 8) {
                    ForEach(BackgroundPreset.allCases) { p in
                        Button(action: { state.preset = p }) {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(LinearGradient(colors: p.colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(height: 34)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(state.preset == p ? Color.white : Color.black.opacity(0.12), lineWidth: state.preset == p ? 2.2 : 0.7)
                                )
                                .shadow(color: state.preset == p ? Color.accentColor.opacity(0.45) : .clear, radius: 4)
                                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help(p.rawValue)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 12) {
                    sliderRow(title: "Padding", value: $state.padding, range: 16...140, unit: "px")
                    sliderRow(title: "Corners", value: $state.cornerRadius, range: 0...40, unit: "px")
                    sliderRow(title: "Shadow", value: $state.shadowStrength, range: 0...1.0, isPercent: true)
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text("Aspect Ratio")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $state.aspect) {
                        ForEach(AspectPreset.allCases) { a in
                            Text(a.rawValue).tag(a)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                if let msg = state.statusMessage {
                    Text(msg)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.green)
                }

                Spacer()

                VStack(spacing: 8) {
                    Button(action: onSave) {
                        Text("Save PNG")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 1.0, green: 0.42, blue: 0.16))
                    .keyboardShortcut(.defaultAction)

                    HStack(spacing: 8) {
                        Button("Copy", action: onCopy)
                            .buttonStyle(.bordered)
                            .frame(maxWidth: .infinity)
                        Button("Cancel", action: onClose)
                            .buttonStyle(.bordered)
                            .frame(maxWidth: .infinity)
                            .keyboardShortcut(.cancelAction)
                    }
                }
            }
            .padding(18)
            .frame(width: 240)
        }
    }

    @ViewBuilder
    private func previewCard(_ img: NSImage) -> some View {
        let ratio = state.aspect.ratio
        let padScaled = CGFloat(state.padding) * 0.42
        let crScaled = CGFloat(state.cornerRadius) * 0.48
        let card = Image(nsImage: img)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: crScaled, style: .continuous))
            .shadow(color: .black.opacity(state.shadowStrength * 0.55), radius: CGFloat(state.shadowStrength * 18 + 2), y: 6)
            .padding(padScaled)
            .background(
                LinearGradient(colors: state.preset.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

        if let ratio {
            Color.clear
                .aspectRatio(ratio, contentMode: .fit)
                .overlay(card)
                .clipped()
        } else {
            card
        }
    }

    private func sliderRow(title: String, value: Binding<Double>, range: ClosedRange<Double>, unit: String = "", isPercent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Text(isPercent ? "\(Int((value.wrappedValue * 100).rounded()))%" : "\(Int(value.wrappedValue.rounded()))\(unit)")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
        }
    }
}
