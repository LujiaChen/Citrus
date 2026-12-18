import AppKit

@MainActor
final class DragMonitor {
    static let shared = DragMonitor()

    enum WheelMode: Equatable {
        case conversion
        case tools
        case actions
    }

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var trackingTimer: Timer?
    private var draggedURLs: [URL] = []
    private var currentMode: WheelMode? = nil
    private var lastChangeCount: Int = -1
    private var isDragging: Bool = false

    func start() {
        guard globalMonitor == nil else { return }
        DebugLog.write("DragMonitor.start()")
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .flagsChanged]

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            Task { @MainActor in
                self?.handle(event: event)
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            Task { @MainActor in
                self?.handle(event: event)
            }
            return event
        }
    }

    func stop() {
        stopTrackingTimer()
        if let g = globalMonitor { NSEvent.removeMonitor(g); globalMonitor = nil }
        if let l = localMonitor { NSEvent.removeMonitor(l); localMonitor = nil }
    }

    private func handle(event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            stopTrackingTimer()
            isDragging = false
            draggedURLs = []
            currentMode = nil
            lastChangeCount = NSPasteboard(name: .drag).changeCount

        case .leftMouseDragged:
            isDragging = true
            refreshDraggedFilesIfNeeded()
            guard !draggedURLs.isEmpty else { return }
            updateWheelForFlags(event.modifierFlags, mouseLocation: NSEvent.mouseLocation)

        case .flagsChanged:
            guard isDragging || (NSEvent.pressedMouseButtons & 1) != 0 else { return }
            refreshDraggedFilesIfNeeded()
            guard !draggedURLs.isEmpty else { return }
            updateWheelForFlags(event.modifierFlags, mouseLocation: NSEvent.mouseLocation)

        case .leftMouseUp:
            DebugLog.write("event.leftMouseUp wheelVisible=\(RadialWheelPanel.shared.isVisible) urls=\(draggedURLs.count)")
            finishDragIfActive(reason: "leftMouseUp")

        default:
            break
        }
    }

    /// 60 Hz polling timer running while the wheel is open.
    /// Keeps pointer tracking silky smooth and reliably catches mouse release even if Finder
    /// swallows global drag events.
    private func startTrackingTimer() {
        guard trackingTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollActiveDrag()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        trackingTimer = timer
        DebugLog.write("trackingTimer started")
    }

    private func stopTrackingTimer() {
        trackingTimer?.invalidate()
        trackingTimer = nil
    }

    private func pollActiveDrag() {
        guard RadialWheelPanel.shared.isVisible else {
            stopTrackingTimer()
            return
        }

        let loc = NSEvent.mouseLocation
        RadialWheelPanel.shared.updatePointer(loc)

        // Mouse button released? Execute hovered action immediately!
        if (NSEvent.pressedMouseButtons & 1) == 0 {
            DebugLog.write("pollActiveDrag detected mouse release! pressedMouseButtons=\(NSEvent.pressedMouseButtons)")
            finishDragIfActive(reason: "pollMouseUp")
            return
        }

        // Allow switching between wheels (e.g. Shift -> Cmd -> Ctrl) while dragging,
        // but DO NOT dismiss if the user taps and releases the modifier key ("tap Shift" gesture!).
        if let newMode = desiredMode(for: NSEvent.modifierFlags), newMode != currentMode {
            updateWheelForFlags(NSEvent.modifierFlags, mouseLocation: loc)
        }
    }

    private func finishDragIfActive(reason: String) {
        stopTrackingTimer()
        if RadialWheelPanel.shared.isVisible {
            let chosen = RadialWheelPanel.shared.selectedItem()
            let urls = draggedURLs
            DebugLog.write("finishDrag(\(reason)) chosen=\(chosen?.label ?? "nil") urls=\(urls.map(\.lastPathComponent))")
            RadialWheelPanel.shared.hide()
            if let chosen, !urls.isEmpty {
                execute(chosen, on: urls)
            }
        }
        isDragging = false
        draggedURLs = []
        currentMode = nil
    }

    private func refreshDraggedFilesIfNeeded() {
        let pb = NSPasteboard(name: .drag)
        guard pb.changeCount != lastChangeCount else { return }
        lastChangeCount = pb.changeCount

        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true
        ]
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty {
            draggedURLs = urls
            DebugLog.write("draggedURLs detected: \(urls.map(\.lastPathComponent))")
        } else {
            draggedURLs = []
        }
    }

    private func desiredMode(for flags: NSEvent.ModifierFlags) -> WheelMode? {
        let settings = AppSettings.shared
        let ordered: [(ModifierChoice, WheelMode)] = [
            (settings.toolsModifier, .tools),
            (settings.conversionModifier, .conversion),
            (settings.actionsModifier, .actions)
        ].sorted { lhs, rhs in
            (lhs.0 == .optionShift ? 1 : 0) > (rhs.0 == .optionShift ? 1 : 0)
        }
        for (mod, mode) in ordered where mod.matches(flags) {
            return mode
        }
        return nil
    }

    private func updateWheelForFlags(_ flags: NSEvent.ModifierFlags, mouseLocation: NSPoint) {
        guard let mode = desiredMode(for: flags) else {
            return
        }

        if currentMode != mode || !RadialWheelPanel.shared.isVisible {
            currentMode = mode
            let items = buildItems(for: mode, urls: draggedURLs)
            guard !items.isEmpty else {
                RadialWheelPanel.shared.hide()
                stopTrackingTimer()
                return
            }

            let center = centerLabels(for: mode, urls: draggedURLs)
            DebugLog.write("showWheel mode=\(mode) items=\(items.map(\.label))")
            RadialWheelPanel.shared.show(
                at: mouseLocation,
                items: items,
                centerTitle: center.title,
                centerSubtitle: center.subtitle,
                isConversionWheel: mode == .conversion
            )
            startTrackingTimer()
        } else {
            RadialWheelPanel.shared.updatePointer(mouseLocation)
        }
    }

    private func centerLabels(for mode: WheelMode, urls: [URL]) -> (title: String, subtitle: String) {
        if urls.count > 1 {
            return ("\(urls.count) items", mode == .conversion ? "" : modeName(mode))
        }
        let url = urls[0]
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let bytes = attrs[.size] as? Int64 {
            let formatted = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            return (formatted, mode == .conversion ? "" : modeName(mode))
        }
        return (url.pathExtension.uppercased(), modeName(mode))
    }

    private func modeName(_ mode: WheelMode) -> String {
        switch mode {
        case .conversion: return ""
        case .tools: return "TOOLS"
        case .actions: return "ACTIONS"
        }
    }

    private func buildItems(for mode: WheelMode, urls: [URL]) -> [WheelItem] {
        switch mode {
        case .conversion:
            return ConversionMatrix.commonTargets(for: urls).map { fmt in
                WheelItem(id: "fmt-\(fmt.rawValue)", label: fmt.label, iconName: fmt.iconName, payload: .convert(fmt))
            }
        case .tools:
            return ToolID.tools(for: urls).map { tool in
                WheelItem(id: "tool-\(tool.rawValue)", label: tool.label, iconName: tool.iconName, payload: .tool(tool))
            }
        case .actions:
            return ActionID.allCases.map { act in
                WheelItem(id: "act-\(act.rawValue)", label: act.label, iconName: act.iconName, payload: .action(act))
            }
        }
    }

    private func execute(_ item: WheelItem, on urls: [URL]) {
        DebugLog.write("execute \(item.label) on \(urls.map(\.path))")
        switch item.payload {
        case .convert(let target):
            JobRunner.shared.convert(urls: urls, to: target)
        case .tool(let tool):
            ActionExecutor.runTool(tool, on: urls)
        case .action(let action):
            ActionExecutor.runAction(action, on: urls)
        }
    }
}
