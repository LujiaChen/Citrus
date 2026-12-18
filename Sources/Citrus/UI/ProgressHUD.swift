import Foundation
import AppKit
import SwiftUI

@MainActor
final class ProgressHUDState: ObservableObject {
    @Published var title: String = ""
    @Published var subtitle: String = ""
    @Published var progress: Double = 0
    @Published var isDone: Bool = false
    @Published var isError: Bool = false
}

@MainActor
final class ProgressHUD {
    static let shared = ProgressHUD()

    private let state = ProgressHUDState()
    private var panel: NSPanel?
    private var hideWorkItem: DispatchWorkItem?

    func show(title: String, subtitle: String = "", progress: Double = 0, isDone: Bool = false, isError: Bool = false) {
        hideWorkItem?.cancel()
        state.title = title
        state.subtitle = subtitle
        state.progress = progress
        state.isDone = isDone
        state.isError = isError

        ensurePanel()
        repositionTopRight()
        panel?.orderFrontRegardless()
    }

    func update(subtitle: String, progress: Double) {
        state.subtitle = subtitle
        state.progress = progress
    }

    func finish(title: String, subtitle: String, isError: Bool = false, autoHideAfter seconds: TimeInterval = 2.4) {
        state.title = title
        state.subtitle = subtitle
        state.progress = isError ? state.progress : 1.0
        state.isDone = !isError
        state.isError = isError

        ensurePanel()
        repositionTopRight()
        panel?.orderFrontRegardless()

        hideWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.panel?.orderOut(nil)
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func ensurePanel() {
        if panel != nil { return }
        let view = NSHostingView(rootView: ProgressHUDView(state: state))
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 290, height: 68),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.contentView = view
        self.panel = p
    }

    private func repositionTopRight() {
        guard let panel, let screen = NSScreen.main?.visibleFrame else { return }
        let x = screen.maxX - panel.frame.width - 18
        let y = screen.maxY - panel.frame.height - 18
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

private struct ProgressHUDView: View {
    @ObservedObject var state: ProgressHUDState

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(statusColor.opacity(0.18))
                    .frame(width: 34, height: 34)
                Image(systemName: statusIcon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(statusColor)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(state.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                if !state.subtitle.isEmpty {
                    Text(state.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if !state.isDone && !state.isError {
                    ProgressView(value: state.progress)
                        .progressViewStyle(.linear)
                        .tint(Color(red: 1.0, green: 0.42, blue: 0.17))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 290, height: 68)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.25), lineWidth: 0.8)
        )
    }

    private var statusColor: Color {
        if state.isError { return .red }
        if state.isDone { return .green }
        return Color(red: 1.0, green: 0.42, blue: 0.17)
    }

    private var statusIcon: String {
        if state.isError { return "exclamationmark.triangle.fill" }
        if state.isDone { return "checkmark" }
        return "arrow.triangle.2.circlepath"
    }
}
