import Foundation
import AppKit
import Combine
import ServiceManagement

enum WheelStyle: String, CaseIterable, Identifiable {
    case glass = "Glass"
    case solid = "Solid"
    var id: String { rawValue }
}

enum ModifierChoice: String, CaseIterable, Identifiable {
    case shift = "Shift"
    case command = "Cmd"
    case control = "Ctrl"
    case optionShift = "Opt+Shift"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .shift: return "⇧ Shift"
        case .command: return "⌘ Cmd"
        case .control: return "⌃ Ctrl"
        case .optionShift: return "⌥⇧ Opt+Shift"
        }
    }

    func matches(_ flags: NSEvent.ModifierFlags) -> Bool {
        let relevant = flags.intersection([.shift, .command, .control, .option])
        switch self {
        case .shift:
            return relevant == .shift
        case .command:
            return relevant == .command
        case .control:
            return relevant == .control
        case .optionShift:
            return relevant == [.option, .shift]
        }
    }
}

enum FloatBehavior: String, CaseIterable, Identifiable {
    case newFloat = "Create a New Float"
    case addToExisting = "Add to Existing Float"
    var id: String { rawValue }
}

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @Published var wheelStyle: WheelStyle {
        didSet { defaults.set(wheelStyle.rawValue, forKey: "wheelStyle") }
    }
    @Published var wheelSize: Double {
        didSet { defaults.set(wheelSize, forKey: "wheelSize") }
    }
    @Published var launchAtLogin: Bool {
        didSet {
            defaults.set(launchAtLogin, forKey: "launchAtLogin")
            updateLoginItem()
        }
    }
    @Published var soundFeedback: Bool {
        didSet { defaults.set(soundFeedback, forKey: "soundFeedback") }
    }
    @Published var hapticFeedback: Bool {
        didSet { defaults.set(hapticFeedback, forKey: "hapticFeedback") }
    }
    @Published var revealInFinder: Bool {
        didSet { defaults.set(revealInFinder, forKey: "revealInFinder") }
    }
    @Published var replaceOriginal: Bool {
        didSet { defaults.set(replaceOriginal, forKey: "replaceOriginal") }
    }
    @Published var conversionModifier: ModifierChoice {
        didSet { defaults.set(conversionModifier.rawValue, forKey: "conversionModifier") }
    }
    @Published var toolsModifier: ModifierChoice {
        didSet { defaults.set(toolsModifier.rawValue, forKey: "toolsModifier") }
    }
    @Published var actionsModifier: ModifierChoice {
        didSet { defaults.set(actionsModifier.rawValue, forKey: "actionsModifier") }
    }
    @Published var floatBehavior: FloatBehavior {
        didSet { defaults.set(floatBehavior.rawValue, forKey: "floatBehavior") }
    }
    @Published var terminalApp: String {
        didSet { defaults.set(terminalApp, forKey: "terminalApp") }
    }
    @Published var jpegQuality: Double {
        didSet { defaults.set(jpegQuality, forKey: "jpegQuality") }
    }
    @Published var preserveMetadata: Bool {
        didSet { defaults.set(preserveMetadata, forKey: "preserveMetadata") }
    }
    @Published var compressionStrong: Bool {
        didSet { defaults.set(compressionStrong, forKey: "compressionStrong") }
    }
    @Published var imageSizeMaxDim: Int {
        didSet { defaults.set(imageSizeMaxDim, forKey: "imageSizeMaxDim") }
    }

    private let defaults = UserDefaults.standard

    private init() {
        self.wheelStyle = WheelStyle(rawValue: defaults.string(forKey: "wheelStyle") ?? "") ?? .glass
        let savedSize = defaults.double(forKey: "wheelSize")
        self.wheelSize = savedSize == 0 ? 1.0 : max(0.75, min(2.0, savedSize))
        if #available(macOS 13.0, *) {
            self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } else {
            self.launchAtLogin = defaults.bool(forKey: "launchAtLogin")
        }
        self.soundFeedback = defaults.object(forKey: "soundFeedback") as? Bool ?? true
        self.hapticFeedback = defaults.object(forKey: "hapticFeedback") as? Bool ?? true
        self.revealInFinder = defaults.object(forKey: "revealInFinder") as? Bool ?? true
        self.replaceOriginal = defaults.bool(forKey: "replaceOriginal")
        self.conversionModifier = ModifierChoice(rawValue: defaults.string(forKey: "conversionModifier") ?? "") ?? .shift
        self.toolsModifier = ModifierChoice(rawValue: defaults.string(forKey: "toolsModifier") ?? "") ?? .command
        self.actionsModifier = ModifierChoice(rawValue: defaults.string(forKey: "actionsModifier") ?? "") ?? .control
        self.floatBehavior = FloatBehavior(rawValue: defaults.string(forKey: "floatBehavior") ?? "") ?? .newFloat
        self.terminalApp = defaults.string(forKey: "terminalApp") ?? "Terminal"
        let savedQ = defaults.double(forKey: "jpegQuality")
        self.jpegQuality = savedQ == 0 ? 0.85 : max(0.1, min(1.0, savedQ))
        self.preserveMetadata = defaults.object(forKey: "preserveMetadata") as? Bool ?? true
        self.compressionStrong = defaults.bool(forKey: "compressionStrong")
        self.imageSizeMaxDim = defaults.object(forKey: "imageSizeMaxDim") as? Int ?? 0
    }

    private func updateLoginItem() {
        if #available(macOS 13.0, *) {
            do {
                if launchAtLogin {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                // Login item registration may fail during unsigned local dev runs.
            }
        }
    }
}
