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
    @Published var compressionStrong: Bool = false
    @Published var imageSize: ImageSizeOption = .original
}

private struct CitrusCheckboxToggleStyle: ToggleStyle {
    let accent: Color

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                        .fill(configuration.isOn ? accent : Color.primary.opacity(0.12))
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
    var namespace: Namespace.ID

    private let tabs = SettingsTab.allCases

    var body: some View {
        GeometryReader { geo in
            let segW = max(1, (geo.size.width - 4) / CGFloat(tabs.count))
            let idx = tabs.firstIndex(of: selectedTab) ?? 0

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.06))

                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .shadow(color: .black.opacity(0.09), radius: 1.5, y: 0.5)
                    .frame(width: segW, height: geo.size.height - 4)
                    .offset(x: 2 + CGFloat(idx) * segW)
                    .matchedGeometryEffect(id: "settingsTabSliderThumb", in: namespace)

                HStack(spacing: 0) {
                    ForEach(tabs) { tab in
                        let active = selectedTab == tab
                        Text(tab.rawValue)
                            .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? Color.primary : Color.primary.opacity(0.75))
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
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                                selectedTab = target
                            }
                        }
                    }
            )
            .focusEffectDisabled()
        }
        .frame(height: 28)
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
}

private struct OrangeTintButtonStyle: ButtonStyle {
    let accent: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                accent.opacity(configuration.isPressed ? 0.22 : 0.12),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

private struct OrangeMenuPicker<Option: Identifiable & Hashable>: View {
    let selection: Binding<Option>
    let options: [Option]
    let label: (Option) -> String
    let accent: Color

    var body: some View {
        Menu {
            ForEach(options) { opt in
                Button {
                    selection.wrappedValue = opt
                } label: {
                    if selection.wrappedValue == opt {
                        Label(label(opt), systemImage: "checkmark")
                    } else {
                        Text(label(opt))
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(label(selection.wrappedValue))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(accent)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(accent.opacity(0.9))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .focusEffectDisabled()
    }
}

struct SettingsView: View {
    @ObservedObject var settings = AppSettings.shared
    @StateObject private var ui = SettingsUIState()
    @Namespace private var tabNamespace

    private let accent = Color(red: 1.0, green: 0.36, blue: 0.0)
    private let cardFill = Color.primary.opacity(0.05)
    private let borderSubtle = Color.primary.opacity(0.07)

    var body: some View {
        VStack(spacing: 0) {
            // Sliding Liquid Glass tab bar (click or drag across tabs, zero focus border)
            SettingsTabSlider(
                selectedTab: $ui.selectedTab,
                namespace: tabNamespace
            )
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Group {
                switch ui.selectedTab {
                case .general: generalTab
                case .formats: formatsTab
                case .compatibility: compatibilityTab
                case .about: aboutTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 520, height: 624)
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(accent)
        .focusEffectDisabled()
    }

    // MARK: - General Tab (fits cleanly without scrolling)

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Appearance")
            card(spacing: 9) {
                    HStack(spacing: 12) {
                        Text("Style")
                            .font(.system(size: 13))
                        HStack(spacing: 2) {
                            ForEach(WheelStyle.allCases) { style in
                                let active = settings.wheelStyle == style
                                Button {
                                    withAnimation(.easeOut(duration: 0.14)) {
                                        settings.wheelStyle = style
                                    }
                                } label: {
                                    Text(style.rawValue)
                                        .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                                        .foregroundStyle(active ? Color.white : Color.primary.opacity(0.85))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 4)
                                        .background(
                                            active ? accent : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        )
                                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .focusEffectDisabled()
                            }
                        }
                        .padding(2)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        Spacer()
                    }

                    HStack(spacing: 10) {
                        Text("Wheel Size")
                            .font(.system(size: 13))
                        Image(systemName: "circle")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                        Slider(value: $settings.wheelSize, in: 0.75...2.0, step: 0.05)
                            .tint(accent)
                            .focusEffectDisabled()
                        Image(systemName: "circle")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                        Text("\(Int((settings.wheelSize * 100).rounded()))%")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 42, alignment: .trailing)
                    }
                }

                sectionHeader("General")
                card(spacing: 7) {
                    toggleRow("Launch at login", isOn: $settings.launchAtLogin)
                    Divider().opacity(0.45)
                    toggleRow("Sound feedback", isOn: $settings.soundFeedback)
                    toggleRow("Haptic feedback", isOn: $settings.hapticFeedback)
                    toggleRow("Show results in Finder", isOn: $settings.revealInFinder)
                    VStack(alignment: .leading, spacing: 2) {
                        toggleRow("Replace original files", isOn: $settings.replaceOriginal)
                        Text("When turned on, the original moves to the Trash.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 23)
                    }

                    Divider().opacity(0.45).padding(.vertical, 1)

                    Text("Drag Modifiers")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.9))
                    modifierRow("Conversion wheel", selection: $settings.conversionModifier)
                    modifierRow("Tools wheel", selection: $settings.toolsModifier)
                    modifierRow("Actions wheel", selection: $settings.actionsModifier)
                    Text("Tap the chosen modifier combination while dragging files.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)

                    Divider().opacity(0.45).padding(.vertical, 1)

                    HStack(spacing: 12) {
                        Text("Float Behaviour")
                            .font(.system(size: 13))
                            .frame(width: 155, alignment: .leading)
                        Picker("", selection: $settings.floatBehavior) {
                            ForEach(FloatBehavior.allCases) { b in
                                Text(b.rawValue).tag(b)
                            }
                        }
                        .labelsHidden()
                        .tint(accent)
                        .frame(maxWidth: .infinity)
                        .focusEffectDisabled()
                    }
                    HStack(spacing: 12) {
                        Text("Terminal app")
                            .font(.system(size: 13))
                            .frame(width: 155, alignment: .leading)
                        Text(settings.terminalApp)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Choose…") {
                            chooseTerminalApp()
                        }
                        .controlSize(.small)
                        .focusEffectDisabled()
                    }
                }

                Spacer(minLength: 0)

                HStack {
                    Text("Background mode · Search \"Citrus\" in Spotlight to reopen.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Quit Citrus") {
                        NSApp.terminate(nil)
                    }
                    .controlSize(.small)
                    .focusEffectDisabled()
                }
                .padding(.horizontal, 2)
        }
        .padding(.horizontal, 18)
        .padding(.top, 2)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.primary.opacity(0.85))
            .padding(.leading, 4)
            .padding(.top, 2)
    }

    private func card<Content: View>(spacing: CGFloat = 10, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            content()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(borderSubtle, lineWidth: 0.7)
        )
    }

    private func toggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
                .font(.system(size: 13))
        }
        .toggleStyle(CitrusCheckboxToggleStyle(accent: accent))
        .focusEffectDisabled()
    }

    private func modifierRow(_ title: String, selection: Binding<ModifierChoice>) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 13))
                .frame(width: 155, alignment: .leading)
            Picker("", selection: selection) {
                ForEach(ModifierChoice.allCases) { choice in
                    Text(choice.symbol).tag(choice)
                }
            }
            .labelsHidden()
            .tint(accent)
            .frame(maxWidth: .infinity)
            .focusEffectDisabled()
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

    // MARK: - Formats Tab (1:1 Tangerine inset rounded container, clean divider-separated detail pane)

    private var formatsTab: some View {
        HStack(spacing: 0) {
            // Left format list sidebar
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    TextField("Search", text: $ui.searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .focusEffectDisabled()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.8)
                )
                .padding(.horizontal, 10)
                .padding(.top, 10)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(FileCategory.allCases.filter { $0 != .unknown }) { cat in
                            let items = FileFormat.allCases.filter {
                                $0.category == cat && (ui.searchText.isEmpty || $0.label.localizedCaseInsensitiveContains(ui.searchText))
                            }
                            if !items.isEmpty {
                                Text(cat.rawValue)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 14)
                                    .padding(.top, 8)
                                    .padding(.bottom, 2)
                                ForEach(items) { fmt in
                                    let isSelected = ui.selectedFormat == fmt
                                    Button {
                                        ui.selectedFormat = fmt
                                    } label: {
                                        HStack {
                                            Text(fmt.label)
                                                .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                                                .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.84))
                                            Spacer()
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(
                                            isSelected ? accent.opacity(0.20) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        )
                                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                    .focusEffectDisabled()
                                    .padding(.horizontal, 8)
                                }
                            }
                        }
                    }
                    .padding(.bottom, 10)
                }
            }
            .frame(width: 132)

            Divider().opacity(0.55)

            // Right detail pane (flat divider-separated layout matching Tangerine)
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(ui.selectedFormat.label) Settings")
                        .font(.system(size: 17.5, weight: .bold))

                    let targets = ConversionMatrix.targets(for: ui.selectedFormat)
                    if targets.isEmpty {
                        Text("Input format ready for Phase 3 (LibreOffice / Pandoc / unar).")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Input and output format. Converts to \(targets.map(\.label).joined(separator: ", ")).")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }

                if [.jpg, .heic, .webp, .avif].contains(ui.selectedFormat) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Conversion Settings")
                            .font(.system(size: 13, weight: .semibold))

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
                                accent: accent
                            )
                            Spacer()
                        }

                        toggleRow("Preserve metadata", isOn: $settings.preserveMetadata)

                        HStack {
                            Spacer()
                            Button("Restore Defaults") {
                                settings.jpegQuality = 0.85
                                settings.preserveMetadata = true
                            }
                            .buttonStyle(OrangeTintButtonStyle(accent: accent))
                            .focusEffectDisabled()
                        }
                    }

                    Divider().opacity(0.55)

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Image Compression")
                            .font(.system(size: 13, weight: .semibold))

                        HStack(spacing: 12) {
                            Text("Compression")
                                .font(.system(size: 13))
                            HStack(spacing: 0) {
                                Button {
                                    ui.compressionStrong = false
                                } label: {
                                    Text("Balanced")
                                        .font(.system(size: 12.5, weight: !ui.compressionStrong ? .semibold : .regular))
                                        .foregroundStyle(!ui.compressionStrong ? Color.white : Color.primary.opacity(0.85))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 5)
                                        .background(
                                            !ui.compressionStrong ? accent : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        )
                                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .focusEffectDisabled()

                                Button {
                                    ui.compressionStrong = true
                                } label: {
                                    Text("Strong")
                                        .font(.system(size: 12.5, weight: ui.compressionStrong ? .semibold : .regular))
                                        .foregroundStyle(ui.compressionStrong ? Color.white : Color.primary.opacity(0.85))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 5)
                                        .background(
                                            ui.compressionStrong ? accent : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        )
                                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .focusEffectDisabled()
                            }
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            Spacer()
                        }

                        HStack(spacing: 12) {
                            Text("Image size")
                                .font(.system(size: 13))
                            OrangeMenuPicker(
                                selection: $ui.imageSize,
                                options: ImageSizeOption.allCases,
                                label: { $0.rawValue },
                                accent: accent
                            )
                            Spacer()
                        }

                        HStack {
                            Spacer()
                            Button("Restore Compression Defaults") {
                                ui.compressionStrong = false
                                ui.imageSize = .original
                            }
                            .buttonStyle(OrangeTintButtonStyle(accent: accent))
                            .focusEffectDisabled()
                        }
                    }
                } else if [.png, .tiff].contains(ui.selectedFormat) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Conversion Settings")
                            .font(.system(size: 13, weight: .semibold))
                        toggleRow("Preserve metadata", isOn: $settings.preserveMetadata)
                    }
                } else {
                    let ready = !ConversionMatrix.targets(for: ui.selectedFormat).isEmpty
                    HStack(spacing: 8) {
                        Image(systemName: ready ? "checkmark.circle.fill" : "clock")
                            .foregroundStyle(ready ? .green : .secondary)
                        Text(ready ? "Active" : "Queued for Phase 3")
                            .font(.system(size: 12.5))
                    }
                }

                Spacer()
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 2)
        .padding(.bottom, 16)
    }

    // MARK: - Compatibility Tab (crisp bordered matrix tables matching Tangerine)

    private var compatibilityTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                sectionHeader("Local Engines")
                card(spacing: 6) {
                    engineRow("ffmpeg", path: ToolLocator.ffmpeg)
                    engineRow("ffprobe", path: ToolLocator.ffprobe)
                    engineRow("exiftool", path: ToolLocator.exiftool)
                    engineRow("unar", path: ToolLocator.unar)
                    engineRow("pandoc", path: ToolLocator.pandoc)
                    engineRow("LibreOffice", path: ToolLocator.libreOffice)
                }

                matrixTable("Images", icon: "photo", sources: [.jpg, .png, .webp, .heic, .tiff, .svg, .avif, .gif], targets: [.jpg, .png, .webp, .heic, .tiff, .avif, .gif, .pdf])
                matrixTable("Video", icon: "film", sources: [.mp4, .mov, .mkv, .webm], targets: [.mp4, .mov, .mkv, .webm, .gif, .mp3])
                matrixTable("Audio", icon: "waveform", sources: [.mp3, .m4a, .wav, .flac, .ogg, .opus], targets: [.mp3, .m4a, .wav, .flac, .ogg, .opus])
                matrixTable("Subtitles", icon: "captions.bubble", sources: [.srt, .vtt], targets: [.srt, .vtt, .txt])
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
    }

    private func engineRow(_ name: String, path: String?) -> some View {
        HStack(spacing: 16) {
            Text(name)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .fixedSize()
            Spacer(minLength: 16)
            if let path {
                Label(path, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.green)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text("Not installed")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func matrixTable(_ title: String, icon: String, sources: [FileFormat], targets: [FileFormat]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Image(systemName: "arrow.turn.right.down")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                        .frame(width: 48, height: 24)
                    ForEach(targets) { t in
                        Text(t.label)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 24)
                    }
                }
                .background(Color.primary.opacity(0.035))

                ForEach(Array(sources.enumerated()), id: \.element.id) { idx, s in
                    Divider().opacity(0.35)
                    HStack(spacing: 0) {
                        Text(s.label)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 48, height: 24)
                            .background(Color.primary.opacity(0.02))
                        ForEach(targets) { t in
                            Group {
                                if s == t {
                                    Text("–").font(.system(size: 10)).foregroundStyle(.quaternary)
                                } else if ConversionMatrix.isImplemented(from: s, to: t) {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(.primary.opacity(0.7))
                                } else {
                                    Text("–").font(.system(size: 10)).foregroundStyle(.quaternary)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 24)
                        }
                    }
                    .background(idx % 2 == 1 ? Color.primary.opacity(0.015) : Color.clear)
                }
            }
            .background(cardFill)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(borderSubtle, lineWidth: 0.7)
            )
        }
    }

    // MARK: - About Tab

    private var aboutTab: some View {
        VStack(spacing: 12) {
            Spacer()
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 1.0, green: 0.50, blue: 0.22), Color(red: 0.92, green: 0.34, blue: 0.12)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 72, height: 72)
                Image(systemName: "circle.hexagongrid.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(.white)
            }
            .shadow(color: accent.opacity(0.28), radius: 12, y: 5)

            Text("Citrus")
                .font(.system(size: 20, weight: .bold, design: .rounded))
            Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.2")")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Text("Silent background file converter.\nReopen anytime from Spotlight.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 2)
            Button("Quit Citrus") {
                NSApp.terminate(nil)
            }
            .controlSize(.small)
            .focusEffectDisabled()
            .padding(.top, 6)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
