import AppKit
import SwiftUI

@MainActor
final class RadialWheelPanel {
    static let shared = RadialWheelPanel()

    private let state = RadialWheelState()
    private var panel: NSPanel?
    private(set) var isVisible: Bool = false
    private var centerPoint: NSPoint = .zero
    private var captureGeneration: Int = 0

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
        let canvas = size + 36
        let outerR = size * 0.455
        let innerR = size * 0.18
        let frame = NSRect(x: screenPoint.x - canvas / 2, y: screenPoint.y - canvas / 2, width: canvas, height: canvas)
        self.centerPoint = screenPoint

        captureGeneration += 1
        let gen = captureGeneration

        state.items = items
        state.hoveredIndex = nil
        state.centerTitle = centerTitle
        state.centerSubtitle = centerSubtitle
        state.wheelStyle = AppSettings.shared.wheelStyle
        state.diameter = size
        state.isConversionWheel = isConversionWheel
        state.isPresented = false
        state.refractedRingImage = nil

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
            p.ignoresMouseEvents = true
            // Stay ABOVE normal Finder windows, but BELOW macOS's system drag preview window
            // so the dragged file thumbnail always floats cleanly ON TOP of the wheel!
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.contentView = NSHostingView(rootView: RadialWheelView(state: state))
            self.panel = p
        }

        panel?.setFrame(frame, display: true)
        panel?.orderFrontRegardless()
        isVisible = true

        DispatchQueue.main.async {
            self.state.isPresented = true
        }
        Feedback.wheelOpened()

        // Asynchronously capture & refract the live backdrop using ScreenCaptureKit
        // (excluding Citrus's own windows) for true thick-crystal hollow-ring optics.
        if AppSettings.shared.wheelStyle == .glass {
            let screenScale = NSScreen.screens.first(where: { $0.frame.contains(screenPoint) })?.backingScaleFactor
                ?? NSScreen.main?.backingScaleFactor
                ?? 2.0
            Task { @MainActor in
                let img = await GlassRingRenderer.captureAndRefract(
                    centerPoint: screenPoint,
                    outerRadius: outerR,
                    innerRadius: innerR,
                    scale: screenScale
                )
                guard self.captureGeneration == gen, self.isVisible, let img else { return }
                self.state.refractedRingImage = img
            }
        }
    }

    func updatePointer(_ screenPoint: NSPoint) {
        guard isVisible, !state.items.isEmpty else { return }

        let dx = screenPoint.x - centerPoint.x
        let dy = screenPoint.y - centerPoint.y
        let distance = hypot(dx, dy)
        let innerR = state.diameter * 0.165
        let outerR = state.diameter * 0.65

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
        guard isVisible, let idx = state.hoveredIndex, idx >= 0, idx < state.items.count else {
            return nil
        }
        return state.items[idx]
    }

    func hide() {
        guard isVisible else { return }
        isVisible = false
        captureGeneration += 1
        state.hoveredIndex = nil
        state.isPresented = false
        state.refractedRingImage = nil
        panel?.orderOut(nil)
    }
}
