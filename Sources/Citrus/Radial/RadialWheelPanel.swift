import AppKit
import SwiftUI

private final class WheelDropInterceptView: NSView {
    var onDragMove: ((NSPoint) -> Void)?
    var onDropComplete: (() -> Void)?
    var onDragCancelled: (() -> Void)?
    var wheelDiameter: CGFloat = 236

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL])
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // Near-invisible alpha fill inside the wheel circle so macOS WindowServer
        // routes drag motion & drop events here instead of passing through to Finder.
        let r = wheelDiameter * 0.56
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let circle = NSBezierPath(ovalIn: NSRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        NSColor(white: 0.0, alpha: 0.004).setFill()
        circle.fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let r = wheelDiameter * 0.56
        let dx = local.x - bounds.midX
        let dy = local.y - bounds.midY
        return hypot(dx, dy) <= r ? self : nil
    }

    private func preferredOp(for sender: NSDraggingInfo) -> NSDragOperation {
        let mask = sender.draggingSourceOperationMask
        if mask.contains(.copy) { return .copy }
        if mask.contains(.generic) { return .generic }
        return .move
    }

    /// Set once a drag has reached the wheel, so a later release can tell "still over us" from "gone".
    private(set) var hasSeenDrag = false
    private(set) var isDragInside = false
    private var didDrop = false

    func resetDragTracking() {
        hasSeenDrag = false
        isDragInside = false
        didDrop = false
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDragInside = false
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        // A session that ends while the button is still down was cancelled with Esc.
        guard !didDrop, (NSEvent.pressedMouseButtons & 1) != 0 else { return }
        isDragInside = false
        onDragCancelled?()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        hasSeenDrag = true
        isDragInside = true
        onDragMove?(NSEvent.mouseLocation)
        return preferredOp(for: sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        hasSeenDrag = true
        isDragInside = true
        onDragMove?(NSEvent.mouseLocation)
        return preferredOp(for: sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        didDrop = true
        onDropComplete?()
        return true
    }

    override func wantsPeriodicDraggingUpdates() -> Bool {
        false
    }
}

@MainActor
final class RadialWheelPanel {
    static let shared = RadialWheelPanel()

    private let state = RadialWheelState()
    private var panel: NSPanel?
    private var interceptView: WheelDropInterceptView?
    private(set) var isVisible: Bool = false
    private var centerPoint: NSPoint = .zero
    /// The wheel is clamped on-screen, so the pointer may start on a slice. Nothing is
    /// selectable until it has moved this far from where the wheel opened.
    private static let armingDistance: CGFloat = 8
    private var openPoint: NSPoint = .zero
    private var isArmed = false

    private var diameter: CGFloat {
        CGFloat(236.0 * AppSettings.shared.wheelSize)
    }

    func show(
        at screenPoint: NSPoint,
        items: [WheelItem],
        centerTitle: String,
        centerSubtitle: String,
        isConversionWheel: Bool
    ) {
        guard !items.isEmpty else {
            hide()
            return
        }

        let size = diameter
        let canvas = ceil(size * 1.14) + 12
        var originX = screenPoint.x - canvas / 2
        var originY = screenPoint.y - canvas / 2
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(screenPoint) }) ?? NSScreen.main {
            let vf = screen.visibleFrame
            originX = min(max(originX, vf.minX), max(vf.minX, vf.maxX - canvas))
            originY = min(max(originY, vf.minY), max(vf.minY, vf.maxY - canvas))
        }
        let frame = NSRect(x: originX, y: originY, width: canvas, height: canvas)
        self.centerPoint = NSPoint(x: frame.midX, y: frame.midY)

        openPoint = screenPoint
        isArmed = false
        interceptView?.resetDragTracking()

        state.items = items
        state.hoveredIndex = nil
        state.centerTitle = centerTitle
        state.centerSubtitle = centerSubtitle
        state.wheelStyle = AppSettings.shared.wheelStyle
        state.diameter = size
        state.isConversionWheel = isConversionWheel
        state.isPresented = false

        if panel == nil {
            let p = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            // Intercept drag/drop events inside the wheel circle so Finder underneath
            // stops highlighting folders, spring-loading, or moving the dragged file.
            p.ignoresMouseEvents = false
            // Stay ABOVE normal Finder windows, but BELOW macOS's system drag preview window
            // so the dragged file thumbnail always floats cleanly ON TOP of the wheel!
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

            let container = WheelDropInterceptView(frame: NSRect(origin: .zero, size: frame.size))
            container.autoresizingMask = [.width, .height]
            container.onDragMove = { [weak self] loc in
                self?.updatePointer(loc)
            }
            container.onDropComplete = {
                DragMonitor.shared.completeDropFromWheel()
            }
            container.onDragCancelled = {
                DragMonitor.shared.cancelDrag()
            }

            let hosting = NSHostingView(rootView: RadialWheelView(state: state))
            hosting.frame = container.bounds
            hosting.autoresizingMask = [.width, .height]
            container.addSubview(hosting)

            p.contentView = container
            self.interceptView = container
            self.panel = p
        }

        interceptView?.wheelDiameter = size
        interceptView?.needsDisplay = true
        panel?.setFrame(frame, display: true)
        panel?.orderFrontRegardless()
        isVisible = true

        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible else { return }
            self.state.isPresented = true
        }
        Feedback.wheelOpened()
    }

    func updatePointer(_ screenPoint: NSPoint) {
        guard isVisible, !state.items.isEmpty else { return }
        if !isArmed {
            guard hypot(screenPoint.x - openPoint.x, screenPoint.y - openPoint.y) >= Self.armingDistance else { return }
            isArmed = true
        }

        let dx = screenPoint.x - centerPoint.x
        let dy = screenPoint.y - centerPoint.y
        let distance = hypot(dx, dy)
        let innerR = state.diameter * 0.165
        let outerR = state.diameter * 0.56

        let newHover: Int?
        if distance < innerR || distance > outerR {
            newHover = nil
        } else {
            let angleFromEast = atan2(dy, dx) * 180.0 / .pi
            var clockwiseFromNorth = 90.0 - angleFromEast
            while clockwiseFromNorth < 0 { clockwiseFromNorth += 360.0 }
            while clockwiseFromNorth >= 360.0 { clockwiseFromNorth -= 360.0 }

            let sliceAngle = 360.0 / Double(state.items.count)
            let shifted = (clockwiseFromNorth + sliceAngle / 2.0).truncatingRemainder(dividingBy: 360.0)
            let idx = Int(shifted / sliceAngle)
            newHover = min(max(idx, 0), state.items.count - 1)
        }

        if newHover != state.hoveredIndex {
            state.hoveredIndex = newHover
            if newHover != nil {
                Feedback.sliceChanged()
            }
        }
    }

    func selectedItem() -> WheelItem? {
        // If the drag reached the wheel and is no longer there (Esc, or moved away), select nothing.
        let abandoned = interceptView.map { $0.hasSeenDrag && !$0.isDragInside } ?? false
        guard isVisible, !abandoned, let idx = state.hoveredIndex, idx >= 0, idx < state.items.count else {
            return nil
        }
        return state.items[idx]
    }

    func hide() {
        guard isVisible else { return }
        isVisible = false
        state.hoveredIndex = nil
        state.isPresented = false
        panel?.orderOut(nil)
    }
}
