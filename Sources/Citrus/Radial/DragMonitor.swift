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
    private let dragPasteboard = NSPasteboard(name: .drag)
    private var draggedURLs: [URL] = []
    private var currentMode: WheelMode? = nil
    private var lastChangeCount: Int = -1
    private var lastPolledLocation: NSPoint = .zero
    private var isDragging: Bool = false

    func start() {
        guard globalMonitor == nil else { return }
        DebugLog.write("DragMonitor.start()")
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .flagsChanged]

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handle(event: event)
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated {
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
            lastChangeCount = dragPasteboard.changeCount

        case .leftMouseDragged:
            isDragging = true
            if draggedURLs.isEmpty {
                refreshDraggedFilesIfNeeded()
            }
            guard !draggedURLs.isEmpty else { return }
            updateWheelForFlags(event.modifierFlags, mouseLocation: NSEvent.mouseLocation)

        case .flagsChanged:
            guard isDragging || (NSEvent.pressedMouseButtons & 1) != 0 else { return }
            if draggedURLs.isEmpty {
                refreshDraggedFilesIfNeeded()
            }
            guard !draggedURLs.isEmpty else { return }
            updateWheelForFlags(event.modifierFlags, mouseLocation: NSEvent.mouseLocation)

        case .leftMouseUp:
            if RadialWheelPanel.shared.isVisible || !draggedURLs.isEmpty {
                DebugLog.write("event.leftMouseUp wheelVisible=\(RadialWheelPanel.shared.isVisible) urls=\(draggedURLs.count)")
            }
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
        lastPolledLocation = .zero
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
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
        if loc != lastPolledLocation {
            lastPolledLocation = loc
            RadialWheelPanel.shared.updatePointer(loc)
        }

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

    func completeDropFromWheel() {
        finishDragIfActive(reason: "wheelDrop")
    }

    /// Esc ends the system drag while the button is still held, so forget it entirely.
    func cancelDrag() {
        DebugLog.write("drag cancelled")
        stopTrackingTimer()
        RadialWheelPanel.shared.hide()
        isDragging = false
        draggedURLs = []
        currentMode = nil
    }

    private func finishDragIfActive(reason: String) {
        stopTrackingTimer()
        if RadialWheelPanel.shared.isVisible {
            // Refresh pointer one final time on release so quick flick-and-drop picks the right slice.
            RadialWheelPanel.shared.updatePointer(NSEvent.mouseLocation)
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
        let count = dragPasteboard.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count

        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true
        ]
        if let urls = dragPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty {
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

            DebugLog.write("showWheel mode=\(mode) items=\(items.map(\.label))")
            RadialWheelPanel.shared.show(
                at: mouseLocation,
                items: items,
                centerTitle: totalSize(of: draggedURLs),
                centerSubtitle: mode == .conversion ? "" : modeName(mode),
                isConversionWheel: mode == .conversion
            )
            startTrackingTimer()
        } else {
            RadialWheelPanel.shared.updatePointer(mouseLocation)
        }
    }

    /// Empty when a folder is involved, since its own size says nothing about its contents.
    private func totalSize(of urls: [URL]) -> String {
        var total: Int64 = 0
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey]),
                  values.isDirectory != true, let size = values.fileSize else { return "" }
            total += Int64(size)
        }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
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
