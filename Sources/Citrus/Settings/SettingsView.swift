import SwiftUI
import AppKit

private enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General"
    case formats = "Formats"
    case compatibility = "Compatibility"
    case about = "About"
    var id: String { rawValue }
}

@MainActor
private final class SettingsUIState: ObservableObject {
    @Published var selectedTab: SettingsTab = .general
    @Published var selectedFormat: FileFormat = .jpg
    @Published var searchText: String = ""
    // Compression settings are persisted in AppSettings.shared.
    @Published var hoveredMatrixID: String?
    @Published var hoveredRow: Int?
    @Published var hoveredCol: Int?

    func selectTab(_ tab: SettingsTab) {
        guard tab != selectedTab else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            selectedTab = tab
        }
    }
}

private struct CitrusCheckboxToggleStyle: ToggleStyle {
    let accent: Color
    let isWindowActive: Bool

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                        .fill(
                            configuration.isOn
                                ? (isWindowActive ? accent : Color(nsColor: .tertiaryLabelColor))
                                : Color.primary.opacity(isWindowActive ? 0.11 : 0.09)
                        )
                        .frame(width: 15, height: 15)
                    if configuration.isOn {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                configuration.label
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }
}

private struct SettingsTabSlider: View {
    @Binding var selectedTab: SettingsTab
    var onSelect: (SettingsTab) -> Void
    var namespace: Namespace.ID

    private let tabs = SettingsTab.allCases

    var body: some View {
        GeometryReader { geo in
            let segW = max(1, (geo.size.width - 4) / CGFloat(tabs.count))
            let idx = tabs.firstIndex(of: selectedTab) ?? 0

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.075))

                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .shadow(color: .black.opacity(0.10), radius: 2, x: 0, y: 1)
                    .frame(width: segW, height: geo.size.height - 4)
                    .offset(x: 2 + CGFloat(idx) * segW)
                    .matchedGeometryEffect(id: "settingsTabSliderThumb", in: namespace)

                HStack(spacing: 0) {
                    ForEach(tabs) { tab in
                        let active = selectedTab == tab
                        Text(tab.rawValue)
                            .font(.system(size: 13, weight: active ? .medium : .regular))
                            .foregroundStyle(active ? Color.primary : Color.primary.opacity(0.78))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                    }
                }
                .padding(.horizontal, 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let clampedX = min(max(value.location.x - 2, 0), geo.size.width - 5)
                        let newIdx = min(max(Int(clampedX / segW), 0), tabs.count - 1)
                        let target = tabs[newIdx]
                        if target != selectedTab {
                            onSelect(target)
                        }
                    }
            )
            .focusEffectDisabled()
        }
        .frame(height: 24)
    }
}

private enum QualityPreset: String, CaseIterable, Identifiable {
    case low = "Low"
    case balanced = "Balanced"
    case high = "High"
    var id: String { rawValue }

    var jpegValue: Double {
        switch self {
        case .low: return 0.65
        case .balanced: return 0.85
        case .high: return 0.95
        }
    }

    static func from(quality: Double) -> QualityPreset {
        if quality <= 0.72 { return .low }
        if quality >= 0.92 { return .high }
        return .balanced
    }
}

private enum ImageSizeOption: String, CaseIterable, Identifiable {
    case original = "Keep original dimensions"
    case max2400 = "Max 2400 px"
    case max1600 = "Max 1600 px"
    case max1280 = "Max 1280 px"
    var id: String { rawValue }

    var maxDim: Int {
        switch self {
        case .original: return 0
        case .max2400: return 2400
        case .max1600: return 1600
        case .max1280: return 1280
        }
    }

    static func from(maxDim: Int) -> ImageSizeOption {
        switch maxDim {
        case 2400: return .max2400
        case 1600: return .max1600
        case 1280: return .max1280
        default: return .original
        }
    }
}

private struct OrangeTintButtonStyle: ButtonStyle {
    let accent: Color
    let isWindowActive: Bool

    func makeBody(configuration: Configuration) -> some View {
        let fg = isWindowActive ? accent : Color.secondary
        let bg = isWindowActive
            ? accent.opacity(configuration.isPressed ? 0.22 : 0.11)
            : Color.primary.opacity(configuration.isPressed ? 0.13 : 0.07)

        return configuration.label
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(fg)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(bg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

private struct OrangeMenuHitView: NSViewRepresentable {
    let titles: [String]
    let selectedIndex: Int
    let onSelect: (Int) -> Void

    func makeNSView(context: Context) -> HitNSView {
        let view = HitNSView()
        view.onMouseDown = { host in
            let menu = NSMenu()
            for (index, title) in context.coordinator.titles.enumerated() {
                let item = NSMenuItem(title: title, action: #selector(Coordinator.handleSelect(_:)), keyEquivalent: "")
                item.target = context.coordinator
                item.tag = index
                item.state = (index == context.coordinator.selectedIndex) ? .on : .off
                menu.addItem(item)
            }
            menu.minimumWidth = max(host.bounds.width, 120)
            let selectedItem = (context.coordinator.selectedIndex >= 0 && context.coordinator.selectedIndex < menu.items.count)
                ? menu.items[context.coordinator.selectedIndex]
                : nil
            menu.popUp(positioning: selectedItem, at: NSPoint(x: 0, y: host.bounds.height + 4), in: host)
        }
        return view
    }

    func updateNSView(_ nsView: HitNSView, context: Context) {
        context.coordinator.titles = titles
        context.coordinator.selectedIndex = selectedIndex
        context.coordinator.onSelect = onSelect
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(titles: titles, selectedIndex: selectedIndex, onSelect: onSelect)
    }

    final class Coordinator: NSObject {
        var titles: [String]
        var selectedIndex: Int
        var onSelect: (Int) -> Void

        init(titles: [String], selectedIndex: Int, onSelect: @escaping (Int) -> Void) {
            self.titles = titles
            self.selectedIndex = selectedIndex
            self.onSelect = onSelect
        }

        @objc func handleSelect(_ sender: NSMenuItem) {
            onSelect(sender.tag)
        }
    }

    final class HitNSView: NSView {
        var onMouseDown: ((NSView) -> Void)?
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            onMouseDown?(self)
        }
    }
}

private struct OrangeMenuPicker<Option: Identifiable & Hashable>: View {
    let selection: Binding<Option>
    let options: [Option]
    let label: (Option) -> String
    let accent: Color
    let isWindowActive: Bool
    var expands: Bool = false

    var body: some View {
        let fg = isWindowActive ? accent : Color.secondary
        let bg = isWindowActive ? accent.opacity(0.11) : Color.primary.opacity(0.07)
        let selectedIndex = options.firstIndex(of: selection.wrappedValue) ?? -1

        HStack(spacing: 8) {
            Text(label(selection.wrappedValue))
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(fg)
                .lineLimit(1)
                .fixedSize(horizontal: !expands, vertical: false)
            if expands {
                Spacer(minLength: 6)
            }
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(fg.opacity(0.9))
        }
        .padding(.horizontal, expands ? 11 : 9)
        .frame(maxWidth: expands ? .infinity : nil, minHeight: expands ? 26 : 24, alignment: .leading)
        .background(bg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            OrangeMenuHitView(
                titles: options.map(label),
                selectedIndex: selectedIndex,
                onSelect: { index in
                    guard index >= 0, index < options.count else { return }
                    selection.wrappedValue = options[index]
                }
            )
        }
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

struct SettingsView: View {
    @ObservedObject var settings = AppSettings.shared
    @StateObject private var ui = SettingsUIState()
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var tabNamespace

    private let brandAccent = Color(red: 247/255, green: 69/255, blue: 1/255) // #F74501
    private let cardFill = Color.primary.opacity(0.042)
    private let cardBorder = Color.primary.opacity(0.065)
    private let gridLine = Color.primary.opacity(0.08)

    private var isWindowActive: Bool {
        controlActiveState == .key || controlActiveState == .active
    }

    private var effectiveAccent: Color {
        isWindowActive ? brandAccent : Color(nsColor: .tertiaryLabelColor)
    }

    private var segmentedActiveFill: Color {
        isWindowActive ? brandAccent : Color.primary.opacity(0.24)
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsTabSlider(
                selectedTab: $ui.selectedTab,
                onSelect: { ui.selectTab($0) },
                namespace: tabNamespace
            )
            .padding(.horizontal, 27)
            .padding(.top, 8.5)
            .padding(.bottom, 10)

            ZStack {
                switch ui.selectedTab {
                case .general:
                    generalTab.transition(.identity)
                case .formats:
                    formatsTab.transition(.identity)
                case .compatibility:
                    compatibilityTab.transition(.identity)
                case .about:
                    aboutTab.transition(.identity)
                }
            }
            .animation(nil, value: ui.selectedTab)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 456, height: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(effectiveAccent)
        .focusEffectDisabled()
    }

    // MARK: - General Tab (1:1 Tangerine order: Appearance top, General below, ScrollView)

    private var generalTab: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 14) {
                // Appearance section (top, matching Tangerine)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Appearance")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            Text("Style")
                                .font(.system(size: 13))
                            HStack(spacing: 0) {
                                ForEach(WheelStyle.allCases) { style in
                                    let active = settings.wheelStyle == style
                                    Button {
                                        settings.wheelStyle = style
                                    } label: {
                                        Text(style.rawValue)
                                            .font(.system(size: 12, weight: active ? .semibold : .regular))
                                            .foregroundStyle(active ? Color.white : Color.primary.opacity(0.85))
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 4)
                                            .background(
                                                active ? segmentedActiveFill : Color.clear,
                                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            )
                                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                    .focusEffectDisabled()
                                }
                            }
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            Spacer()
                        }

                        HStack(spacing: 10) {
                            Text("Wheel Size")
                                .font(.system(size: 13))
                            Image(systemName: "circle")
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                            Slider(value: $settings.wheelSize, in: 0.75...2.0, step: 0.05)
                                .tint(effectiveAccent)
                                .focusEffectDisabled()
                            Image(systemName: "circle")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                            Text("\(Int((settings.wheelSize * 100).rounded()))%")
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 38, alignment: .trailing)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(cardBorder, lineWidth: 0.5)
                    )
                }

                // General section (below Appearance, single continuous rounded card)
                VStack(alignment: .leading, spacing: 6) {
                    Text("General")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)

                    VStack(alignment: .leading, spacing: 8) {
                        toggleRow("Launch at login", isOn: $settings.launchAtLogin)

                        cardDivider

                        toggleRow("Sound feedback", isOn: $settings.soundFeedback)
                        toggleRow("Haptic feedback", isOn: $settings.hapticFeedback)
                        toggleRow("Show results in Finder", isOn: $settings.revealInFinder)
                        VStack(alignment: .leading, spacing: 2) {
                            toggleRow("Replace original files", isOn: $settings.replaceOriginal)
                            Text("The original moves to the Trash, but is kept if the new file can't hold everything in it.")
                                .fixedSize(horizontal: false, vertical: true)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .padding(.leading, 23)
                        }

                        cardDivider

                        Text("Drag Modifiers")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                            .padding(.bottom, 2)

                        modifierRow("Conversion wheel", selection: $settings.conversionModifier)
                        modifierRow("Tools wheel", selection: $settings.toolsModifier)
                        modifierRow("Actions wheel", selection: $settings.actionsModifier)

                        Text("Tap the chosen modifier combination while dragging files.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)

                        cardDivider

                        HStack(spacing: 12) {
                            Text("Float Behaviour")
                                .font(.system(size: 13))
                            OrangeMenuPicker(
                                selection: $settings.floatBehavior,
                                options: FloatBehavior.allCases,
                                label: { $0.rawValue },
                                accent: brandAccent,
                                isWindowActive: isWindowActive,
                                expands: false
                            )
                            Spacer()
                        }

                        cardDivider

                        HStack(spacing: 10) {
                            Text("Terminal app")
                                .font(.system(size: 13))
                            Spacer()
                            Text(settings.terminalApp)
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                            Button("Choose…") {
                                chooseTerminalApp()
                            }
                            .buttonStyle(OrangeTintButtonStyle(accent: brandAccent, isWindowActive: isWindowActive))
                            .focusEffectDisabled()
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(cardBorder, lineWidth: 0.5)
                    )
                }

                HStack {
                    Spacer()
                    Button("Quit Citrus") {
                        NSApp.terminate(nil)
                    }
                    .buttonStyle(OrangeTintButtonStyle(accent: brandAccent, isWindowActive: isWindowActive))
                    .focusEffectDisabled()
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 16)
        }
    }

    private var cardDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.11))
            .frame(height: 0.5)
            .padding(.vertical, 6)
    }

    private func toggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
                .font(.system(size: 13))
        }
        .toggleStyle(CitrusCheckboxToggleStyle(accent: brandAccent, isWindowActive: isWindowActive))
        .focusEffectDisabled()
    }

    private func modifierRow(_ title: String, selection: Binding<ModifierChoice>) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 13))
                .frame(width: 135, alignment: .leading)
            OrangeMenuPicker(
                selection: selection,
                options: ModifierChoice.allCases,
                label: { $0.symbol },
                accent: brandAccent,
                isWindowActive: isWindowActive,
                expands: true
            )
        }
    }

    private func chooseTerminalApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/System/Applications/Utilities")
        panel.allowedContentTypes = [.application]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            settings.terminalApp = url.deletingPathExtension().lastPathComponent
        }
    }

    // MARK: - Formats Tab (1:1 Tangerine inset rounded container)

    private var formatsTab: some View {
        HStack(spacing: 0) {
            // Left format list sidebar (125pt matching Tangerine)
            VStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("Search", text: $ui.searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .focusEffectDisabled()
                }
                .padding(.horizontal, 7)
                .frame(height: 24)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8)
                )
                .padding(.horizontal, 8)
                .padding(.top, 9)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(FileCategory.allCases.filter { $0 != .unknown }) { cat in
                            let items = FileFormat.allCases.filter {
                                $0.category == cat && (ui.searchText.isEmpty || $0.label.localizedCaseInsensitiveContains(ui.searchText))
                            }
                            if !items.isEmpty {
                                Text(cat.rawValue)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.primary.opacity(0.5))
                                    .padding(.horizontal, 12)
                                    .padding(.top, 8)
                                    .padding(.bottom, 2)
                                ForEach(items) { fmt in
                                    let isSelected = ui.selectedFormat == fmt
                                    let selectedFill = isWindowActive ? brandAccent.opacity(0.18) : Color.primary.opacity(0.10)
                                    Button {
                                        ui.selectedFormat = fmt
                                    } label: {
                                        HStack {
                                            Text(fmt.label)
                                                .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                                                .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.80))
                                            Spacer()
                                        }
                                        .padding(.horizontal, 9)
                                        .frame(height: 26)
                                        .background(
                                            isSelected ? selectedFill : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        )
                                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                    .focusEffectDisabled()
                                    .padding(.horizontal, 6)
                                }
                            }
                        }
                    }
                    .padding(.bottom, 10)
                }
            }
            .frame(width: 125)

            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(width: 0.5)

            // Right detail pane
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(ui.selectedFormat.label) Settings")
                        .font(.system(size: 16, weight: .bold))

                    let targets = ConversionMatrix.availableTargets(for: ui.selectedFormat)
                    if targets.isEmpty {
                        Text("Output format only.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Input and output format. Converts to \(targets.map(\.label).joined(separator: ", ")).")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }

                let isLossy = [.jpg, .heic, .webp, .avif].contains(ui.selectedFormat)
                let isRasterWithCompression = isLossy || [.png, .tiff].contains(ui.selectedFormat)

                if isRasterWithCompression {
                    VStack(alignment: .leading, spacing: 11) {
                        Text("Conversion Settings")
                            .font(.system(size: 13, weight: .semibold))

                        if isLossy {
                            HStack(spacing: 12) {
                                Text("Quality")
                                    .font(.system(size: 13))
                                OrangeMenuPicker(
                                    selection: Binding(
                                        get: { QualityPreset.from(quality: settings.jpegQuality) },
                                        set: { settings.jpegQuality = $0.jpegValue }
                                    ),
                                    options: QualityPreset.allCases,
                                    label: { $0.rawValue },
                                    accent: brandAccent,
                                    isWindowActive: isWindowActive
                                )
                                Spacer()
                            }
                        }

                        toggleRow("Preserve metadata", isOn: $settings.preserveMetadata)

                        HStack {
                            Spacer()
                            Button("Restore Defaults") {
                                if isLossy {
                                    settings.jpegQuality = 0.85
                                }
                                settings.preserveMetadata = true
                            }
                            .buttonStyle(OrangeTintButtonStyle(accent: brandAccent, isWindowActive: isWindowActive))
                            .focusEffectDisabled()
                        }
                    }

                    Rectangle()
                        .fill(Color.primary.opacity(0.11))
                        .frame(height: 0.5)
                        .padding(.vertical, 2)

                    imageCompressionSection
                } else {
                    let ready = !ConversionMatrix.targets(for: ui.selectedFormat).isEmpty
                    HStack(spacing: 8) {
                        Image(systemName: ready ? "checkmark.circle.fill" : "minus.circle")
                            .foregroundStyle(ready ? .green : .secondary)
                        Text(ready ? "Active" : "Output format only")
                            .font(.system(size: 12.5))
                    }
                }

                Spacer()
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(cardBorder, lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    private var imageCompressionSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Image Compression")
                .font(.system(size: 13, weight: .semibold))

            HStack(spacing: 12) {
                Text("Compression")
                    .font(.system(size: 13))
                HStack(spacing: 0) {
                    Button {
                        settings.compressionStrong = false
                    } label: {
                        Text("Balanced")
                            .font(.system(size: 12, weight: !settings.compressionStrong ? .semibold : .regular))
                            .foregroundStyle(!settings.compressionStrong ? Color.white : Color.primary.opacity(0.85))
                            .padding(.horizontal, 12)
                            .frame(height: 22)
                            .background(
                                !settings.compressionStrong ? segmentedActiveFill : Color.clear,
                                in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()

                    Button {
                        settings.compressionStrong = true
                    } label: {
                        Text("Strong")
                            .font(.system(size: 12, weight: settings.compressionStrong ? .semibold : .regular))
                            .foregroundStyle(settings.compressionStrong ? Color.white : Color.primary.opacity(0.85))
                            .padding(.horizontal, 12)
                            .frame(height: 22)
                            .background(
                                settings.compressionStrong ? segmentedActiveFill : Color.clear,
                                in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                }
                .background(Color.primary.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Spacer()
            }

            HStack(spacing: 8) {
                Text("Image size")
                    .font(.system(size: 13))
                    .fixedSize()
                OrangeMenuPicker(
                    selection: Binding(
                        get: { ImageSizeOption.from(maxDim: settings.imageSizeMaxDim) },
                        set: { settings.imageSizeMaxDim = $0.maxDim }
                    ),
                    options: ImageSizeOption.allCases,
                    label: { $0.rawValue },
                    accent: brandAccent,
                    isWindowActive: isWindowActive
                )
                Spacer(minLength: 0)
            }

            HStack {
                Spacer()
                Button("Restore Compression Defaults") {
                    settings.compressionStrong = false
                    settings.imageSizeMaxDim = 0
                }
                .buttonStyle(OrangeTintButtonStyle(accent: brandAccent, isWindowActive: isWindowActive))
                .focusEffectDisabled()
            }
        }
    }

    // MARK: - Compatibility Tab (subtle Tangerine header-only crosshair highlight)

    private var compatibilityTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "tablecells")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.85))
                Text("Format Compatibility")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 20)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    matrixTable("Images", icon: "photo.on.rectangle", sources: [.jpg, .png, .webp, .heic, .tiff, .svg, .avif, .gif], targets: [.jpg, .png, .webp, .heic, .tiff, .avif, .gif, .pdf])
                    matrixTable("Documents", icon: "doc.text", sources: [.pdf, .docx, .pages, .pptx, .txt, .md, .html, .epub], targets: [.pdf, .docx, .txt, .md, .html, .epub, .jpg, .png])
                    matrixTable("Spreadsheets", icon: "tablecells", sources: [.xlsx, .csv], targets: [.xlsx, .csv, .pdf])
                    matrixTable("Video", icon: "film", sources: [.mp4, .mov, .mkv, .webm], targets: [.mp4, .mov, .mkv, .webm, .gif, .mp3])
                    matrixTable("Audio", icon: "waveform", sources: [.mp3, .m4a, .wav, .flac, .ogg, .opus], targets: [.mp3, .m4a, .wav, .flac, .ogg, .opus])
                    matrixTable("Subtitles", icon: "captions.bubble", sources: [.srt, .vtt], targets: [.srt, .vtt, .txt])

                    Rectangle()
                        .fill(Color.primary.opacity(0.11))
                        .frame(height: 0.5)

                    VStack(alignment: .leading, spacing: 5) {
                        Text("Local Engines")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        engineRow("ffmpeg", path: ToolLocator.ffmpeg)
                        engineRow("ffprobe", path: ToolLocator.ffprobe)
                        engineRow("exiftool", path: ToolLocator.exiftool)
                        engineRow("unar", path: ToolLocator.unar)
                        engineRow("pandoc", path: ToolLocator.pandoc)
                        engineRow("LibreOffice", path: ToolLocator.libreOffice)
                        engineRow("Pages.app", path: ToolLocator.pagesApp)

                        let unavailable = FileFormat.allCases.filter { !ConversionEngine.canProduce($0) }
                        if !unavailable.isEmpty {
                            Text("No encoder for \(unavailable.map(\.label).joined(separator: ", ")), so \(unavailable.count == 1 ? "it is" : "they are") hidden from the wheel.")
                                .font(.system(size: 10))
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(14)
            }
            .background(cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(cardBorder, lineWidth: 0.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
    }

    private func engineRow(_ name: String, path: String?) -> some View {
        HStack(spacing: 16) {
            Text(name)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .fixedSize()
            Spacer(minLength: 16)
            if let path {
                Label(path, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.green)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text("Not installed")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func matrixTable(_ title: String, icon: String, sources: [FileFormat], targets: [FileFormat]) -> some View {
        let isTableHovered = ui.hoveredMatrixID == title

        return VStack(alignment: .leading, spacing: 7) {
            Label {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            } icon: {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(.primary)
            .padding(.leading, 2)

            VStack(spacing: 0) {
                // Header row
                HStack(spacing: 0) {
                    Image(systemName: "arrow.turn.up.right")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 25)
                        .background(Color.primary.opacity(0.03))

                    ForEach(Array(targets.enumerated()), id: \.element.id) { colIdx, t in
                        let colActive = isTableHovered && ui.hoveredCol == colIdx
                        Rectangle()
                            .fill(gridLine)
                            .frame(width: 0.5, height: 25)
                        Text(t.label)
                            .font(.system(size: 10, weight: colActive ? .semibold : .medium))
                            .foregroundStyle(colActive ? (isWindowActive ? brandAccent : Color.primary.opacity(0.75)) : Color.secondary)
                            .frame(maxWidth: .infinity, minHeight: 25)
                            .background(colActive ? brandAccent.opacity(0.14) : Color.primary.opacity(0.03))
                    }
                }

                // Data rows — clean body matching Tangerine (highlight ONLY row/col headers)
                ForEach(Array(sources.enumerated()), id: \.element.id) { rowIdx, s in
                    Rectangle()
                        .fill(gridLine)
                        .frame(height: 0.5)

                    let rowActive = isTableHovered && ui.hoveredRow == rowIdx

                    HStack(spacing: 0) {
                        Text(s.label)
                            .font(.system(size: 10, weight: rowActive ? .semibold : .medium))
                            .foregroundStyle(rowActive ? (isWindowActive ? brandAccent : Color.primary.opacity(0.75)) : Color.secondary)
                            .frame(width: 44, height: 23)
                            .background(rowActive ? brandAccent.opacity(0.14) : Color.primary.opacity(0.025))

                        ForEach(Array(targets.enumerated()), id: \.element.id) { colIdx, t in
                            Rectangle()
                                .fill(gridLine)
                                .frame(width: 0.5, height: 23)

                            Group {
                                if s == t {
                                    Text("–")
                                        .font(.system(size: 10))
                                        .foregroundStyle(Color.primary.opacity(0.20))
                                } else if ConversionMatrix.isImplemented(from: s, to: t) && !ConversionEngine.canProduce(t) {
                                    Image(systemName: "exclamationmark.triangle")
                                        .font(.system(size: 9, weight: .medium))
                                        .foregroundStyle(.orange)
                                        .help("The installed ffmpeg has no \(t.label) encoder")
                                } else if ConversionMatrix.isImplemented(from: s, to: t) {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(Color.primary.opacity(0.65))
                                } else {
                                    Text("–")
                                        .font(.system(size: 10))
                                        .foregroundStyle(Color.primary.opacity(0.20))
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 23)
                            .contentShape(Rectangle())
                            .onHover { hovering in
                                if hovering {
                                    ui.hoveredMatrixID = title
                                    ui.hoveredRow = rowIdx
                                    ui.hoveredCol = colIdx
                                }
                            }
                        }
                    }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.60))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8)
            )
            .onHover { hovering in
                if !hovering && ui.hoveredMatrixID == title {
                    ui.hoveredMatrixID = nil
                    ui.hoveredRow = nil
                    ui.hoveredCol = nil
                }
            }
        }
    }

    // MARK: - About Tab

    private static let cachedAboutIcons: [String: NSImage] = {
        var dict: [String: NSImage] = [:]
        for name in ["CitrusDark", "CitrusLight"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Icons"),
               let img = NSImage(contentsOf: url) {
                dict[name] = img
            }
        }
        return dict
    }()

    private var aboutIconImage: Image {
        let name = colorScheme == .dark ? "CitrusDark" : "CitrusLight"
        if let nsImg = Self.cachedAboutIcons[name] {
            return Image(nsImage: nsImg)
        }
        return Image(nsImage: NSApp.applicationIconImage)
    }

    private var aboutTab: some View {
        VStack(spacing: 0) {
            Spacer()
            aboutIconImage
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 88, height: 88)
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.14), radius: 10, y: 4)

            Text("Citrus")
                .font(.system(size: 16, weight: .semibold))
                .padding(.top, 10)
            Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.2")")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .padding(.top, 5)
            Text("Silent background file converter.\nReopen anytime from Spotlight.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 16)
            Button("Quit Citrus") {
                NSApp.terminate(nil)
            }
            .buttonStyle(OrangeTintButtonStyle(accent: brandAccent, isWindowActive: isWindowActive))
            .focusEffectDisabled()
            .padding(.top, 14)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
