import AppKit
import SwiftUI

/// Direct wrapper around Apple's native AppKit `NSGlassEffectView` (macOS 26+/27+).
/// Renders true GPU-composited Liquid Glass refraction, lensing, and specular rim
/// over whatever content lies behind the NSPanel (Finder, desktop, apps).
@available(macOS 26.0, *)
struct NativeGlassView: NSViewRepresentable {
    var style: NSGlassEffectView.Style = .clear
    var cornerRadius: CGFloat = 0
    var tintColor: NSColor? = nil
    var interactive: Bool = false

    func makeNSView(context: Context) -> NSGlassEffectView {
        let view = NSGlassEffectView()
        view.style = style
        view.cornerRadius = cornerRadius
        view.tintColor = tintColor
        if #available(macOS 27.0, *) {
            view.effectIsInteractive = interactive
        }
        return view
    }

    func updateNSView(_ nsView: NSGlassEffectView, context: Context) {
        if nsView.style != style {
            nsView.style = style
        }
        if abs(nsView.cornerRadius - cornerRadius) > 0.1 {
            nsView.cornerRadius = cornerRadius
        }
        if nsView.tintColor != tintColor {
            nsView.tintColor = tintColor
        }
        if #available(macOS 27.0, *) {
            if nsView.effectIsInteractive != interactive {
                nsView.effectIsInteractive = interactive
            }
        }
    }
}
