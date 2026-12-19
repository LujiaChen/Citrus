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
                        .fill(configuration.isOn ? accent : Color.primary.opacity(0.11))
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
    }
}

struct SettingsView: View {
    @ObservedObject var settings = AppSettings.shared
    @StateObject private var ui = SettingsUIState()

    private let accent = Color(red: 1.0, green: 0.36, blue: 0.0)
    private let cardFill = Color.primary.opacity(0.038)
    private let borderSubtle = Color.primary.opacity(0.07)

    var body: some View {
        VStack(spacing: 0) {
            // Compact native segmented tab bar matching Tangerine Settings
            HStack(spacing: 2) {
                ForEach(SettingsTab.allCases) { tab in
                    let isSelected = ui.selectedTab == tab
                    Button {
                        withAnimation(.easeOut(duration: 0.12)) {
                            ui.selectedTab = tab
                        }
                    } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 5)
                            .background(
                                Group {
                                    if isSelected {
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(Color(nsColor: .controlBackgroundColor))
                                            .shadow(color: .black.opacity(0.08), radius: 1.5, y: 0.5)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                    .strokeBorder(accent.opacity(0.55), lineWidth: 1)
                                            )
                                    }
                                }
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .padding(.top, 36) // room for transparent-free titlebar traffic lights
            .padding(.bottom, 10)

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
        .frame(width: 510, height: 590)
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(accent)
    }

    // MARK: - General Tab (fits cleanly without cutoff)

    private var generalTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader("Appearance")
                card {
                    HStack {
                        Text("Style")
                            .font(.system(size: 12.5))
                        Spacer()
                        HStack(spacing: 2) {
                            ForEach(WheelStyle.allCases) { style in
                                let active = settings.wheelStyle == style
                                Button {
                                    settings.wheelStyle = style
                                } label: {
                                    Text(style.rawValue)
                                        .font(.system(size: 12, weight: active ? .semibold : .regular))
                                        .foregroundStyle(active ? Color.white : Color.primary.opacity(0.8))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 3.5)
                                        .background(
                                            active ? accent : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(2)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }

                    HStack(spacing: 8) {
                        Text("Wheel Size")
                            .font(.system(size: 12.5))
                        Image(systemName: "circle")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                        Slider(value: $settings.wheelSize, in: 0.75...1.4, step: 0.05)
                            .controlSize(.small)
                            .tint(accent)
                        Image(systemName: "circle")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                        Text("\(Int(settings.wheelSize * 100))%")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                }

                sectionHeader("General")
                card(spacing: 8) {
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

                    Divider().opacity(0.45).padding(.vertical, 2)

                    Text("Drag Modifiers")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.85))
                    modifierRow("Conversion wheel", selection: $settings.conversionModifier)
                    modifierRow("Tools wheel", selection: $settings.toolsModifier)
                    modifierRow("Actions wheel", selection: $settings.actionsModifier)
                    Text("Tap the chosen modifier combination while dragging files.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)

                    Divider().opacity(0.45).padding(.vertical, 2)

                    HStack {
                        Text("Float Behaviour")
                            .font(.system(size: 12.5))
                        Spacer()
                        Menu {
                            ForEach(FloatBehavior.allCases) { b in
                                Button {
                                    settings.floatBehavior = b
                                } label: {
                                    HStack {
                                        Text(b.rawValue)
                                        if settings.floatBehavior == b {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(settings.floatBehavior.rawValue)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(accent)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(accent)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4.5)
                            .frame(width: 190)
                            .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                    }
                    HStack {
                        Text("Terminal app")
                            .font(.system(size: 12.5))
                        Spacer()
                        Text(settings.terminalApp)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Button("Choose…") {
                            chooseTerminalApp()
                        }
                        .controlSize(.small)
                    }
                }

                HStack {
                    Text("Background mode · Search \"Citrus\" in Spotlight to reopen.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Quit Citrus") {
                        NSApp.terminate(nil)
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 2)
                .padding(.top, 2)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
    }

    private func card<Content: View>(spacing: CGFloat = 10, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            content()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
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
                .font(.system(size: 12.5))
        }
        .toggleStyle(CitrusCheckboxToggleStyle(accent: accent))
    }

    private func modifierRow(_ title: String, selection: Binding<ModifierChoice>) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12.5))
            Spacer()
            Menu {
                ForEach(ModifierChoice.allCases) { choice in
                    Button {
                        selection.wrappedValue = choice
                    } label: {
                        HStack {
                            Text(choice.symbol)
                            if selection.wrappedValue == choice {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(selection.wrappedValue.symbol)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(accent)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(accent)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .frame(width: 145)
                .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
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

    // MARK: - Formats Tab (custom tangerine pill sidebar, zero default blue!)

    private var formatsTab: some View {
        HStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("Search", text: $ui.searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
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
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 12)
                                    .padding(.top, 8)
                                    .padding(.bottom, 2)
                                ForEach(items) { fmt in
                                    let isSelected = ui.selectedFormat == fmt
                                    Button {
                                        ui.selectedFormat = fmt
                                    } label: {
                                        HStack {
                                            Text(fmt.label)
                                                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                                                .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.82))
                                            Spacer()
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(
                                            isSelected ? accent.opacity(0.20) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .padding(.horizontal, 6)
                                }
                            }
                        }
                    }
                    .padding(.bottom, 12)
                }
            }
            .frame(width: 158)
            .background(Color.primary.opacity(0.025))

            Divider().opacity(0.5)

            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(ui.selectedFormat.label) Settings")
                        .font(.system(size: 17, weight: .bold))

                    let targets = ConversionMatrix.targets(for: ui.selectedFormat)
                    if targets.isEmpty {
                        Text("Input format ready for Phase 3 (LibreOffice / Pandoc / unar).")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Converts to \(targets.map(\.label).joined(separator: ", ")).")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }

                if [.jpg, .heic, .webp, .avif].contains(ui.selectedFormat) {
                    card {
                        Text("Conversion Settings")
                            .font(.system(size: 12, weight: .semibold))
                        HStack {
                            Text("Quality")
                                .font(.system(size: 12.5))
                            Slider(value: $settings.jpegQuality, in: 0.4...1.0, step: 0.05)
                                .controlSize(.small)
                                .tint(accent)
                            Text("\(Int(settings.jpegQuality * 100))%")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 36, alignment: .trailing)
                        }
                        toggleRow("Preserve metadata", isOn: $settings.preserveMetadata)
                        HStack {
                            Spacer()
                            Button("Restore Defaults") {
                                settings.jpegQuality = 0.85
                                settings.preserveMetadata = true
                            }
                            .controlSize(.small)
                        }
                    }
                } else if [.png, .tiff].contains(ui.selectedFormat) {
                    card {
                        Text("Conversion Settings")
                            .font(.system(size: 12, weight: .semibold))
                        toggleRow("Preserve metadata", isOn: $settings.preserveMetadata)
                    }
                } else {
                    let ready = !ConversionMatrix.targets(for: ui.selectedFormat).isEmpty
                    card {
                        HStack(spacing: 8) {
                            Image(systemName: ready ? "checkmark.circle.fill" : "clock")
                                .foregroundStyle(ready ? .green : .secondary)
                            Text(ready ? "Active in Phase 1" : "Queued for Phase 3")
                                .font(.system(size: 12.5))
                        }
                    }
                }

                Spacer()
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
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
        HStack {
            Text(name)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
            Spacer()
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
            .padding(.top, 6)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
