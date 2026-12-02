import AppKit
import QuickConvCore
import ServiceManagement
import SwiftUI

@main
struct QuickConvApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var jobs = Jobs.shared

    var body: some Scene {
        MenuBarExtra {
            if jobs.running > 0 {
                Text("Arbeitet … (\(jobs.running))")
                Divider()
            }
            Button("Dateien konvertieren …") { pick(.convert) }
            Button("Aktionen …") { pick(.actions) }
            Button("Werkzeuge …") { pick(.tools) }
            if !jobs.recent.isEmpty {
                Divider()
                Section("Zuletzt erstellt") {
                    ForEach(jobs.recent, id: \.self) { url in
                        Button(url.lastPathComponent) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                }
            }
            Divider()
            Button("Einführung anzeigen") { Guide.show() }
            Button("Einstellungen …") { SettingsWindow.show() }.keyboardShortcut(",")
            Divider()
            Button("QuickConv beenden") { NSApp.terminate(nil) }.keyboardShortcut("q")
        } label: {
            Image(systemName: jobs.running > 0 ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.triangle.2.circlepath")
                .accessibilityLabel("QuickConv")
        }
    }

    private func pick(_ kind: WheelKind) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.begin { if $0 == .OK { Wheel.shared.show(kind, files: panel.urls, mode: .click) } }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let monitor = DragMonitor()

    func applicationDidFinishLaunching(_ notification: Notification) {
        var defaults: [String: Any] = Dictionary(uniqueKeysWithValues: WheelKind.allCases.map { ($0.defaultsKey, $0.defaultModifier) })
        defaults.merge(["sounds": true, "haptics": true, "hapticStrength": 2, "autoHide": 3.0, "hideOnDragAway": true, "confetti": true,
                        "theme": Theme.formats.rawValue, "outputFolder": "next", "imageQuality": 0.85] as [String: Any]) { $1 }
        UserDefaults.standard.register(defaults: defaults)
        let me = ProcessInfo.processInfo.processIdentifier
        NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.processIdentifier != me }.forEach { $0.terminate() } // newest launch wins: one wheel, one menu icon
        // A downloaded copy keeps the quarantine flag on the bundled ffmpeg; clear it so it starts without a Gatekeeper prompt.
        if let ffmpeg = Tools.bundled("ffmpeg") { removexattr(ffmpeg, "com.apple.quarantine", 0) }
        monitor.start()
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else { return event }
            let key = event.charactersIgnoringModifiers
            let handled = MainActor.assumeIsolated {
                switch key {
                case "w": guard let w = NSApp.keyWindow, w.styleMask.contains(.closable) else { return false }; w.performClose(nil)
                case ",": SettingsWindow.show()
                case "q": NSApp.terminate(nil)
                default: return false
                }
                return true
            }
            return handled ? nil : event
        }
        if UserDefaults.standard.bool(forKey: "guideDone") { FolderAccess.askAfterUpdate() } else { Guide.show() }
    }
}

/// Watches file drags in other apps; tapping a configured modifier mid-drag opens the matching wheel, tapping it again closes it.
/// Needs no Accessibility permission: mouse-drag monitoring and NSEvent.modifierFlags polling are both unprivileged.
@MainActor
final class DragMonitor {
    private static let watched: NSEvent.ModifierFlags = [.control, .option, .shift, .command, .function]
    private var monitor: Any?
    private var timer: Timer?
    private var changeCount = NSPasteboard(name: .drag).changeCount
    private var files: [URL] = []
    private var lastFlags: NSEvent.ModifierFlags = []

    func start() {
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
            MainActor.assumeIsolated { self?.dragged() }
        }
    }

    private func dragged() {
        guard timer == nil else { return }
        files = []
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    // ponytail: 30 Hz polling only while the mouse button is held; an event tap would need Accessibility permission.
    private func poll() {
        guard NSEvent.pressedMouseButtons & 1 != 0 else {
            timer?.invalidate()
            timer = nil
            changeCount = NSPasteboard(name: .drag).changeCount
            if !files.isEmpty { Wheel.shared.dragEnded() }
            return
        }
        let flags = NSEvent.modifierFlags.intersection(Self.watched)
        defer { lastFlags = flags }
        if files.isEmpty {
            // A new drag-pasteboard generation with file URLs means a file drag has started.
            let pasteboard = NSPasteboard(name: .drag)
            guard pasteboard.changeCount != changeCount else { return }
            files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            if !files.isEmpty { changeCount = pasteboard.changeCount }
            return // a key already held when the drag starts is not a tap
        }
        Wheel.shared.track(NSEvent.mouseLocation)
        guard flags != lastFlags, !flags.isEmpty,
              let kind = WheelKind.allCases.first(where: { $0.modifier == flags }) else { return }
        if Wheel.shared.isShowing(kind) { Wheel.shared.hide() } else { Wheel.shared.show(kind, files: files, mode: .drag) }
    }
}

/// Runs jobs off the main thread and drives the progress HUD.
@MainActor
final class Jobs: ObservableObject {
    static let shared = Jobs()
    @Published private(set) var running = 0
    /// Newest first, for the menu bar.
    @Published private(set) var recent: [URL] = []

    struct Result {
        var outputs: [URL] = []
        var failures: [String] = []
        /// Shown in the HUD instead of "Fertig!".
        var title: String?
        /// Shown in the HUD instead of the file name.
        var note: String?
        /// Shown in an alert when the HUD is clicked.
        var message: String?
    }

    /// One job per file; a failing file doesn't stop the others.
    func each(_ files: [URL], title: String, symbol: String, tint: Color = .qcAccent, _ work: @escaping (URL) throws -> URL) {
        start(files, title: title, symbol: symbol, tint: tint) { step in
            var result = Result()
            for (i, file) in files.enumerated() {
                do { result.outputs.append(try work(file)) } catch {
                    result.failures.append("\(file.lastPathComponent): \(error.localizedDescription)")
                }
                step(i + 1)
            }
            return result
        }
    }

    /// One job for all files together.
    func once(_ files: [URL], title: String, symbol: String, tint: Color = .qcAccent, _ work: @escaping () throws -> Result) {
        start(files, title: title, symbol: symbol, tint: tint) { _ in
            do { return try work() } catch { return Result(failures: [error.localizedDescription]) }
        }
    }

    private func start(_ files: [URL], title: String, symbol: String, tint: Color,
                       _ body: @escaping (@escaping (Int) -> Void) -> Result) {
        running += 1
        let detail = files.count == 1 ? files[0].lastPathComponent : "\(files.count) Dateien"
        let id = HUD.shared.begin(title: title, symbol: symbol, tint: tint, detail: detail, total: files.count)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = body { done in
                DispatchQueue.main.async { MainActor.assumeIsolated { HUD.shared.progress(id, done: done) } }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.running -= 1
                    let fresh = Array(result.outputs.reversed())
                    self.recent = Array((fresh + self.recent.filter { !fresh.contains($0) }).prefix(6))
                    HUD.shared.finish(id, result)
                }
            }
        }
    }

    static func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}

enum Modifiers {
    static let choices: [(name: String, flags: NSEvent.ModifierFlags)] = [
        ("⌃ control", .control), ("⌥ option", .option), ("⇧ shift", .shift), ("⌘ command", .command), ("fn", .function),
        ("⌃⌥", [.control, .option]), ("⌃⇧", [.control, .shift]), ("⌥⇧", [.option, .shift]),
    ]

    static func name(_ raw: Int) -> String {
        choices.first { Int($0.flags.rawValue) == raw }?.name ?? "die Taste"
    }

    static func name(for kind: WheelKind) -> String { name(UserDefaults.standard.integer(forKey: kind.defaultsKey)) }
}

@MainActor
enum SettingsWindow {
    private static var window: NSWindow?

    static func show() {
        if window?.isVisible != true { // fresh view each time, so "Beim Anmelden starten" reflects System Settings
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.title = "QuickConv"
            w.styleMask = [.titled, .closable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @AppStorage(WheelKind.convert.defaultsKey) private var convertKey = WheelKind.convert.defaultModifier
    @AppStorage(WheelKind.actions.defaultsKey) private var actionsKey = WheelKind.actions.defaultModifier
    @AppStorage(WheelKind.tools.defaultsKey) private var toolsKey = WheelKind.tools.defaultModifier
    @AppStorage("autoHide") private var autoHide = 3.0
    @AppStorage("hideOnDragAway") private var hideOnDragAway = true
    @AppStorage("theme") private var theme = Theme.formats.rawValue
    @AppStorage("confetti") private var confetti = true
    @AppStorage("haptics") private var haptics = true
    @AppStorage("hapticStrength") private var hapticStrength = 2
    @AppStorage("sounds") private var sounds = true
    @AppStorage("outputFolder") private var outputFolder = "next"
    @AppStorage("imageQuality") private var imageQuality = 0.85
    @AppStorage("trashOriginals") private var trashOriginals = false
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(nsImage: AppIcon.image)
                    .resizable()
                    .frame(width: 52, height: 52)
                    .shadow(color: Color.qcAccent.opacity(0.45), radius: 10, y: 4)
                VStack(alignment: .leading, spacing: 1) {
                    Text("QuickConv").font(.system(size: 20, weight: .heavy, design: .rounded))
                    Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 28)
            .padding(.top, 30)
            form
        }
        .frame(width: 480, height: 700)
        .background(LinearGradient(colors: [Color.qcAccent.opacity(0.22), Color.qcPink.opacity(0.08), .clear],
                                   startPoint: .top, endPoint: .center).ignoresSafeArea())
        .animation(.easeInOut(duration: 0.3), value: theme)
    }

    private var form: some View {
        Form {
            Section("Taste beim Ziehen") {
                picker("Konvertieren", $convertKey)
                picker("Aktionen", $actionsKey)
                picker("Werkzeuge", $toolsKey)
            }
            Section("Rad") {
                Picker("Ausblenden, wenn nichts passiert", selection: $autoHide) {
                    Text("nach 2 s").tag(2.0)
                    Text("nach 3 s").tag(3.0)
                    Text("nach 5 s").tag(5.0)
                    Text("nie").tag(0.0)
                }
                Toggle("Ausblenden, wenn du weit wegziehst", isOn: $hideOnDragAway)
            }
            Section("Aussehen") {
                ThemePicker().padding(.vertical, 4)
                Toggle("Konfetti, wenn etwas fertig ist", isOn: $confetti)
            }
            Section("Gefühl") {
                Toggle("Trackpad-Haptik", isOn: $haptics)
                if haptics {
                    HStack {
                        Picker("Stärke", selection: $hapticStrength) {
                            Text("Leicht").tag(1)
                            Text("Mittel").tag(2)
                            Text("Stark").tag(3)
                        }
                        .pickerStyle(.segmented)
                        Button("Testen") { Haptics.play(.success) }
                    }
                    .onChange(of: hapticStrength) { _, _ in Haptics.play(.choose) }
                }
                Toggle("Töne", isOn: $sounds)
            }
            Section("Dateien") {
                Picker("Neue Dateien speichern", selection: $outputFolder) {
                    Text("Neben dem Original").tag("next")
                    Text("Auf dem Schreibtisch").tag("desktop")
                    Text("In Downloads").tag("downloads")
                }
                LabeledContent("Bildqualität (JPG, HEIC, WebP)") {
                    HStack {
                        Slider(value: $imageQuality, in: 0.5...1, step: 0.05).frame(width: 130)
                        Text("\(Int((imageQuality * 100).rounded())) %").monospacedDigit().frame(width: 42, alignment: .trailing)
                    }
                }
                Toggle("Original nach dem Umwandeln in den Papierkorb", isOn: $trashOriginals)
            }
            Section("Allgemein") {
                Toggle("Beim Anmelden starten", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
                        catch { launchAtLogin = SMAppService.mainApp.status == .enabled }
                    }
                Button("Ordnerzugriff erlauben …") {
                    FolderAccess.request { granted in if granted.count < FolderAccess.folders.count { FolderAccess.openSettings() } }
                }
                Button("Einführung noch mal zeigen") { Guide.show() }
            }
            Section("Video & Audio") {
                LabeledContent("ffmpeg", value: Tools.bundled("ffmpeg") != nil ? "eingebaut" : Tools.path("ffmpeg") ?? "fehlt")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private func picker(_ title: String, _ selection: Binding<Int>) -> some View {
        Picker(title, selection: Binding(get: { selection.wrappedValue }, set: { new in
            for other in [$convertKey, $actionsKey, $toolsKey] where other.wrappedValue == new { other.wrappedValue = selection.wrappedValue }
            selection.wrappedValue = new
        })) {
            ForEach(Modifiers.choices, id: \.name) { Text($0.name).tag(Int($0.flags.rawValue)) }
        }
    }
}
