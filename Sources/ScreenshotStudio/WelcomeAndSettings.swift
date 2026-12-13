import AppKit
import StudioCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            ShortcutSettings().tabItem { Label("Shortcuts", systemImage: "keyboard") }
            LibrarySettings().tabItem { Label("Library", systemImage: "photo.on.rectangle") }
        }
        .frame(width: 480)
        .padding(.vertical, 8)
    }
}

struct GeneralSettings: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                Picker("After capturing", selection: $settings.afterCapture) {
                    ForEach(AfterCapture.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Clipboard", selection: $settings.copyAfterCapture) {
                    ForEach(CopyAfterCapture.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } footer: {
                Text("Every capture is also saved to the library.").font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Open at login and keep running in the menu bar", isOn: Binding(get: { settings.openAtLogin }, set: { settings.openAtLogin = $0 }))
            if let error = settings.loginItemError {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
            Picker("Capture delay", selection: $settings.captureDelay) {
                Text("None").tag(0)
                Text("3 seconds").tag(3)
                Text("5 seconds").tag(5)
            }
            Toggle("Include the pointer in captures", isOn: $settings.includeCursor)
            Toggle("Include window shadow in window captures", isOn: $settings.includeWindowShadow)
            LabeledContent("Screen Recording") {
                HStack {
                    Text(CGPreflightScreenCaptureAccess() ? "Allowed" : "Not allowed")
                        .foregroundStyle(.secondary)
                    Button("Open System Settings…") { AppController.openScreenRecordingSettings() }
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct ShortcutSettings: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                ForEach(CaptureMode.allCases, id: \.self) { mode in
                    LabeledContent(mode.title) {
                        ShortcutRecorder(mode: mode)
                    }
                }
            } footer: {
                Text("Shortcuts work from any app. macOS screenshot shortcuts (⇧⌘3, ⇧⌘4, ⇧⌘5) are never replaced.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct ShortcutRecorder: View {
    let mode: CaptureMode
    @ObservedObject private var settings = AppSettings.shared
    @State private var recording = false
    @State private var monitor: Any?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 6) {
                Button(recording ? "Type shortcut…" : settings.shortcuts[mode]?.displayString ?? "Record Shortcut") {
                    recording ? stop() : start()
                }
                .frame(minWidth: 130)
                .accessibilityLabel("\(mode.title) shortcut, \(settings.shortcuts[mode]?.displayString ?? "none")")
                if settings.shortcuts[mode] != nil {
                    Button { settings.setShortcut(nil, for: mode) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Clear \(mode.title) shortcut")
                }
            }
            if let error = message ?? HotKeyCenter.shared.failures[mode] {
                Text(error).font(.caption).foregroundStyle(.orange).multilineTextAlignment(.trailing)
            }
        }
        .onDisappear { stop() }
    }

    private func start() {
        message = nil
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                stop()
                return nil
            }
            guard let combo = KeyCombo(event: event) else {
                message = "Include ⌘, ⌥, or ⌃ in the shortcut."
                return nil
            }
            if let conflict = combo.systemConflict {
                message = conflict
                return nil
            }
            if let other = settings.shortcuts.first(where: { $0.key != mode && $0.value == combo }) {
                message = "Already used for \(other.key.title)."
                return nil
            }
            settings.setShortcut(combo, for: mode)
            stop()
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

struct LibrarySettings: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var library = LibraryStore.shared

    var body: some View {
        Form {
            Picker("Keep", selection: $settings.libraryLimit) {
                Text("All screenshots").tag(0)
                Text("Last 50").tag(50)
                Text("Last 200").tag(200)
                Text("Last 1,000").tag(1000)
            }
            .onChange(of: settings.libraryLimit) { LibraryStore.shared.applyLimit() }
            LabeledContent("Stored") {
                HStack {
                    Text("\(library.items.count) screenshot\(library.items.count == 1 ? "" : "s")").monospacedDigit()
                    Button("Delete All…") { confirmClear() }
                        .disabled(library.items.isEmpty)
                }
            }
            if let error = library.loadError {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
            Text("The library is a local SQLite database. It keeps each original screenshot, including anything hidden by redactions, so you can edit it later. Copied and exported images never contain the original or hidden content.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }

    private func confirmClear() {
        let alert = NSAlert()
        alert.messageText = "Delete all screenshots from the library?"
        alert.informativeText = "Screenshots open in an editor are kept. This can't be undone."
        alert.addButton(withTitle: "Delete All")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn { LibraryStore.shared.deleteAll() }
    }
}
