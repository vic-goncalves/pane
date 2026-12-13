import AppKit
import Carbon.HIToolbox
import Combine
import ServiceManagement

struct KeyCombo: Codable, Equatable {
    var keyCode: UInt32
    /// Carbon modifier mask (cmdKey, shiftKey, optionKey, controlKey).
    var modifiers: UInt32

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        // Global shortcuts need Command, Control, or Option so they can't swallow typing.
        guard m & UInt32(cmdKey | optionKey | controlKey) != 0 else { return nil }
        self.init(keyCode: UInt32(event.keyCode), modifiers: m)
    }

    var displayString: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + Self.keyName(keyCode)
    }

    var menuKeyEquivalent: (String, NSEvent.ModifierFlags) {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        return (Self.keyName(keyCode).lowercased(), flags)
    }

    /// macOS screenshot shortcuts we must never take over.
    var systemConflict: String? {
        let sc = UInt32(shiftKey | cmdKey)
        let csc = UInt32(controlKey | shiftKey | cmdKey)
        let reserved: [UInt32: String] = [
            UInt32(kVK_ANSI_3): "⇧⌘3", UInt32(kVK_ANSI_4): "⇧⌘4", UInt32(kVK_ANSI_5): "⇧⌘5", UInt32(kVK_ANSI_6): "⇧⌘6",
        ]
        if let name = reserved[keyCode], modifiers == sc || modifiers == csc {
            return "\(name) is a macOS screenshot shortcut. Choose another combination."
        }
        return nil
    }

    static func keyName(_ code: UInt32) -> String {
        let table: [Int: String] = [
            kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E", kVK_ANSI_F: "F",
            kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
            kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R",
            kVK_ANSI_S: "S", kVK_ANSI_T: "T", kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
            kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z", kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
            kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
            kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_Space: "Space",
            kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
            kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'", kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/",
            kVK_ANSI_Backslash: "\\", kVK_ANSI_Grave: "`",
        ]
        return table[Int(code)] ?? "Key \(code)"
    }
}

enum AfterCapture: String, CaseIterable {
    case preview, editor

    var title: String { self == .preview ? "Show floating preview" : "Open the editor" }
}

enum CopyAfterCapture: String, CaseIterable {
    case original, styled, none

    var title: String {
        switch self {
        case .original: "Copy the screenshot"
        case .styled: "Copy with default style"
        case .none: "Don't copy"
        }
    }
}

enum CaptureMode: String, CaseIterable, Codable {
    case area, window, display

    var title: String {
        switch self {
        case .area: "Capture Area"
        case .window: "Capture Window"
        case .display: "Capture Display"
        }
    }

    var shortTitle: String {
        switch self {
        case .area: "Area"
        case .window: "Window"
        case .display: "Screen"
        }
    }

    var symbol: String {
        switch self {
        case .area: "rectangle.dashed"
        case .window: "macwindow"
        case .display: "display"
        }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let defaults = UserDefaults.standard

    @Published var captureDelay: Int { didSet { defaults.set(captureDelay, forKey: "captureDelay") } }
    @Published var includeCursor: Bool { didSet { defaults.set(includeCursor, forKey: "includeCursor") } }
    @Published var includeWindowShadow: Bool { didSet { defaults.set(includeWindowShadow, forKey: "includeWindowShadow") } }
    /// Maximum screenshots kept in the library; 0 keeps everything.
    @Published var libraryLimit: Int { didSet { defaults.set(libraryLimit, forKey: "libraryLimit") } }
    @Published var afterCapture: AfterCapture { didSet { defaults.set(afterCapture.rawValue, forKey: "afterCapture") } }
    @Published var copyAfterCapture: CopyAfterCapture { didSet { defaults.set(copyAfterCapture.rawValue, forKey: "copyAfterCapture") } }
    @Published private(set) var shortcuts: [CaptureMode: KeyCombo] = [:]

    private init() {
        captureDelay = defaults.integer(forKey: "captureDelay")
        includeCursor = defaults.bool(forKey: "includeCursor")
        includeWindowShadow = defaults.object(forKey: "includeWindowShadow") as? Bool ?? true
        libraryLimit = defaults.object(forKey: "libraryLimit") as? Int ?? 0
        afterCapture = defaults.string(forKey: "afterCapture").flatMap(AfterCapture.init) ?? .preview
        copyAfterCapture = defaults.string(forKey: "copyAfterCapture").flatMap(CopyAfterCapture.init) ?? .original
        if let data = defaults.data(forKey: "shortcuts"), let s = try? JSONDecoder().decode([CaptureMode: KeyCombo].self, from: data) {
            shortcuts = s
        } else {
            shortcuts = [.area: KeyCombo(keyCode: UInt32(kVK_ANSI_2), modifiers: UInt32(shiftKey | cmdKey))]
        }
    }

    var openAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                loginItemError = nil
            } catch {
                loginItemError = "macOS didn't allow this: \(error.localizedDescription) Moving the app to Applications usually fixes it."
            }
        }
    }

    @Published var loginItemError: String?

    func setShortcut(_ combo: KeyCombo?, for mode: CaptureMode) {
        shortcuts[mode] = combo
        defaults.set(try? JSONEncoder().encode(shortcuts), forKey: "shortcuts")
    }
}

/// System-wide hotkeys via Carbon. Registration fails cleanly if another app owns the combination.
@MainActor
final class HotKeyCenter {
    static let shared = HotKeyCenter()
    private var refs: [CaptureMode: EventHotKeyRef] = [:]
    private var transient: [UInt32: (ref: EventHotKeyRef, action: () -> Void)] = [:]
    private static let transientBase: UInt32 = 100
    private var handlerInstalled = false
    var onTrigger: ((CaptureMode) -> Void)?
    /// Modes whose shortcut couldn't be registered, with a reason.
    private(set) var failures: [CaptureMode: String] = [:]

    func apply(_ shortcuts: [CaptureMode: KeyCombo]) {
        installHandler()
        for (_, ref) in refs { UnregisterEventHotKey(ref) }
        refs = [:]
        failures = [:]
        for (i, mode) in CaptureMode.allCases.enumerated() {
            guard let combo = shortcuts[mode] else { continue }
            if let conflict = combo.systemConflict {
                failures[mode] = conflict
                continue
            }
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x5353_5444), id: UInt32(i + 1))
            let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs[mode] = ref
            } else {
                failures[mode] = "\(combo.displayString) is already used by another app. Choose another combination."
            }
        }
    }

    /// Keys that only matter while the capture overlay is up (Esc, Space). They're registered as hotkeys
    /// because the overlay never activates the app, so ordinary key events go to the app in front.
    func registerTransient(keyCode: Int, action: @escaping () -> Void) {
        installHandler()
        let id = Self.transientBase + UInt32(transient.count)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(keyCode), 0, EventHotKeyID(signature: OSType(0x5353_5444), id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref { transient[id] = (ref, action) }
    }

    func unregisterTransient() {
        for (_, entry) in transient { UnregisterEventHotKey(entry.ref) }
        transient = [:]
    }

    fileprivate func trigger(_ id: UInt32) {
        if id >= Self.transientBase {
            transient[id]?.action()
        } else if CaptureMode.allCases.indices.contains(Int(id) - 1) {
            onTrigger?(CaptureMode.allCases[Int(id) - 1])
        }
    }

    private func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            let id = hotKeyID.id
            DispatchQueue.main.async { MainActor.assumeIsolated { HotKeyCenter.shared.trigger(id) } }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
