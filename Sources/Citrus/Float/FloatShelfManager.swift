import AppKit
import ImageIO
import SwiftUI

@MainActor
private final class ThumbnailCache: ObservableObject {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()
    private var inFlight: Set<String> = []
    @Published private(set) var revision: Int = 0

    private init() {
        cache.countLimit = 128
    }

    func image(for url: URL, maxPixelSize: Int) -> NSImage? {
        cache.object(forKey: Self.key(for: url, maxPixelSize: maxPixelSize))
    }

    func requestLoad(url: URL, maxPixelSize: Int) {
        let keyStr = Self.key(for: url, maxPixelSize: maxPixelSize) as String
        let key = keyStr as NSString
        guard cache.object(forKey: key) == nil, !inFlight.contains(keyStr) else { return }
        inFlight.insert(keyStr)

        Task.detached(priority: .userInitiated) {
            let loaded: NSImage? = {
                guard let fmt = FileFormat.detect(from: url), fmt.category == .image else { return nil }
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
                ]
                guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
                    return nil
                }
                return NSImage(cgImage: cgThumb, size: NSSize(width: cgThumb.width, height: cgThumb.height))
            }()
            await MainActor.run {
                self.inFlight.remove(keyStr)
                if let loaded {
                    self.cache.setObject(loaded, forKey: key)
                    self.revision &+= 1
                }
            }
        }
    }

    private static func key(for url: URL, maxPixelSize: Int) -> NSString {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs?[.size] as? Int64) ?? 0
        return "\(url.path)@\(maxPixelSize)@\(mtime)@\(size)" as NSString
    }
}

@MainActor
final class FloatShelfModel: ObservableObject {
    @Published var urls: [URL] = []
    @Published var isExpanded: Bool = false
    @Published var isHovered: Bool = false
    @Published var isDropTargeted: Bool = false
    @Published var isPresented: Bool = false

    func add(_ newURLs: [URL]) {
        for url in newURLs where !urls.contains(url) {
            urls.append(url)
        }
    }

    func remove(_ url: URL) {
        urls.removeAll { $0 == url }
    }
}

@MainActor
final class FloatShelfManager {
    static let shared = FloatShelfManager()

    private var shelves: [FloatShelfController] = []

    func showFloat(with urls: [URL]) {
        if AppSettings.shared.floatBehavior == .addToExisting, let existing = shelves.last {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                existing.model.add(urls)
            }
            existing.panel.orderFrontRegardless()
            return
        }

        // Stack newly created Float pills gracefully along the right edge near cursor height on the active display.
        let mouseLocation = NSEvent.mouseLocation
        let screen = (NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let minTopY = screen.minY + FloatShelfController.canvasHeight
        let maxTopY = max(minTopY, screen.maxY - 16)
        let clampedY = max(screen.minY + 180, min(screen.maxY - 110, mouseLocation.y))
        let offsetY = CGFloat(shelves.count) * 116.0
        let anchorTopY = min(maxTopY, max(minTopY, clampedY + 46 - offsetY))

        let controller = FloatShelfController(urls: urls, anchorRightX: screen.maxX - 18, anchorTopY: anchorTopY) { [weak self] closed in
            self?.shelves.removeAll { $0 === closed }
        }
        shelves.append(controller)
        controller.panel.orderFrontRegardless()
        DispatchQueue.main.async {
            controller.model.isPresented = true
        }
    }
}

@MainActor
final class FloatShelfController {
    let model = FloatShelfModel()
    let panel: NSPanel
    private var isClosing: Bool = false

    // Keep a generous transparent canvas so the pill can smoothly spring-expand downward
    // without resizing the NSWindow frame mid-animation (which causes jitter!).
    static let canvasWidth: CGFloat = 112
    static let canvasHeight: CGFloat = 420

    init(urls: [URL], anchorRightX: CGFloat, anchorTopY: CGFloat, onClose: @escaping (FloatShelfController) -> Void) {
        model.add(urls)

        let frame = NSRect(
            x: anchorRightX - Self.canvasWidth,
            y: anchorTopY - Self.canvasHeight,
            width: Self.canvasWidth,
            height: Self.canvasHeight
        )

        let p = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isMovableByWindowBackground = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.panel = p

        let root = FloatShelfView(model: model) { [weak self] in
            guard let self, !self.isClosing else { return }
            self.isClosing = true
            self.model.isPresented = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                self.panel.orderOut(nil)
                onClose(self)
            }
        }
        p.contentView = NSHostingView(rootView: root)
    }
}

private struct FloatShelfView: View {
    @ObservedObject var model: FloatShelfModel
    let onClose: () -> Void

    private var showExpanded: Bool {
        model.isExpanded || model.isDropTargeted
    }

    var body: some View {
        VStack {
            ZStack(alignment: .topLeading) {
                // Main morphing Liquid Glass pill / vertical thumbnail tray
                glassContainer {
                    VStack(spacing: 8) {
                        if showExpanded {
                            expandedContent
                                .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
                        } else {
                            collapsedContent
                                .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 12)
                }
                .frame(width: showExpanded ? 96 : 82)
                .animation(.spring(response: 0.28, dampingFraction: 0.78), value: showExpanded)
                .animation(.spring(response: 0.28, dampingFraction: 0.76), value: model.urls.count)

                // Crisp circular dismiss button tucked at top-left when hovered
                if model.isHovered || showExpanded {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.primary.opacity(0.75))
                            .frame(width: 20, height: 20)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.65), lineWidth: 0.8))
                            .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .offset(x: -5, y: -5)
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
                }
            }
            .padding(.top, 10)
            .padding(.trailing, 8)
            .onHover { hovering in
                withAnimation(.spring(response: 0.26, dampingFraction: 0.80)) {
                    model.isHovered = hovering
                    model.isExpanded = hovering && !model.urls.isEmpty
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $model.isDropTargeted) { providers in
                for provider in providers {
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in
                        guard let url, url.isFileURL else { return }
                        Task { @MainActor in
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                                model.add([url])
                            }
                        }
                    }
                }
                return true
            }
            .scaleEffect(model.isPresented ? 1.0 : 0.78, anchor: .topTrailing)
            .opacity(model.isPresented ? 1.0 : 0.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.76), value: model.isPresented)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }

    @ViewBuilder
    private func glassContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        if #available(macOS 26.0, *) {
            content()
                .glassEffect(.clear, in: shape)
                .overlay(
                    shape.stroke(
                        LinearGradient(
                            colors: [
                                model.isDropTargeted ? Color(red: 1.0, green: 0.48, blue: 0.18) : .white.opacity(0.75),
                                .white.opacity(0.22),
                                .black.opacity(0.10)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: model.isDropTargeted ? 1.8 : 0.9
                    )
                )
                .shadow(color: .black.opacity(0.16), radius: 14, x: 0, y: 6)
        } else {
            content()
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Color.white.opacity(0.55), lineWidth: 0.9))
                .shadow(color: .black.opacity(0.16), radius: 14, x: 0, y: 6)
        }
    }

    private var collapsedContent: some View {
        VStack(spacing: 6) {
            ZStack {
                let preview = Array(model.urls.prefix(3).reversed())
                ForEach(Array(preview.enumerated()), id: \.element) { idx, url in
                    let reverseIdx = preview.count - 1 - idx
                    let angle = reverseIdx == 0 ? 0.0 : (reverseIdx == 1 ? -10.0 : 9.0)
                    let dx = reverseIdx == 0 ? 0.0 : (reverseIdx == 1 ? -5.0 : 5.0)
                    let dy = CGFloat(reverseIdx) * -2.0
                    ThumbnailView(url: url, size: 44)
                        .rotationEffect(.degrees(angle))
                        .offset(x: dx, y: dy)
                        .shadow(color: .black.opacity(0.22), radius: 4, y: 2)
                }
            }
            .frame(width: 56, height: 50)
            .onDrag {
                if let first = model.urls.first {
                    return NSItemProvider(contentsOf: first) ?? NSItemProvider(object: first as NSURL)
                }
                return NSItemProvider()
            }

            Text(model.urls.count == 1 ? "1 item" : "\(model.urls.count) items")
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(.primary.opacity(0.78))
                .lineLimit(1)
        }
    }

    private var expandedContent: some View {
        VStack(spacing: 10) {
            ForEach(model.urls.prefix(5), id: \.self) { url in
                VStack(spacing: 3) {
                    ZStack(alignment: .topTrailing) {
                        ThumbnailView(url: url, size: 50)
                            .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
                        Button {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.8)) {
                                model.remove(url)
                                if model.urls.isEmpty { onClose() }
                            }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(.white, .black.opacity(0.55))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .offset(x: 5, y: -5)
                    }
                    Text(url.lastPathComponent)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.80))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 68)
                }
                .onDrag {
                    NSItemProvider(contentsOf: url) ?? NSItemProvider(object: url as NSURL)
                }
            }
            if model.urls.count > 5 {
                Text("+\(model.urls.count - 5) more")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct ThumbnailView: View {
    let url: URL
    let size: CGFloat
    @ObservedObject private var cache = ThumbnailCache.shared

    private var maxPixelSize: Int {
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        return Int((size * scale).rounded(.up))
    }

    var body: some View {
        let _ = cache.revision
        let cached = cache.image(for: url, maxPixelSize: maxPixelSize)
        Group {
            if let img = cached {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.6), lineWidth: 0.7)
                    )
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
            }
        }
        .onAppear {
            cache.requestLoad(url: url, maxPixelSize: maxPixelSize)
        }
    }
}
