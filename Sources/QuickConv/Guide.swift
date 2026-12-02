import AppKit
import QuickConvCore
import ServiceManagement
import SwiftUI

/// One-time welcome guide (re-openable from the menu).
@MainActor
enum Guide {
    private static var window: NSWindow?

    static func show() {
        if window?.isVisible != true { // fresh view each time, so it starts on the first page again
            let w = NSWindow(contentViewController: NSHostingController(rootView: GuideView()))
            w.title = "Willkommen bei QuickConv"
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

    static func finish() {
        UserDefaults.standard.set(true, forKey: "guideDone")
        window?.close()
    }
}

enum Installer {
    static var isInApplications: Bool { Bundle.main.bundlePath.hasPrefix("/Applications/") }

    /// Copies the running app into /Applications (an older copy goes to the Trash), clears the download
    /// quarantine so macOS doesn't ask again, then relaunches from there.
    static func moveToApplications() throws {
        let fm = FileManager.default
        let dest = URL(fileURLWithPath: "/Applications/QuickConv.app")
        if fm.fileExists(atPath: dest.path) { try fm.trashItem(at: dest, resultingItemURL: nil) }
        try fm.copyItem(at: Bundle.main.bundleURL, to: dest)
        try? Tools.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", dest.path])
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: dest, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

/// Desktop, Documents, Downloads and iCloud Drive are privacy-protected: macOS asks once per folder and app build.
/// Asking up front (in the guide, and right after an update, since every build is signed anew) keeps that
/// prompt from popping up in the middle of a conversion.
enum FolderAccess {
    struct Folder: Identifiable { let id: String; let symbol: String; let path: String }

    static let folders: [Folder] = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            Folder(id: "Schreibtisch", symbol: "menubar.dock.rectangle", path: home + "/Desktop"),
            Folder(id: "Dokumente", symbol: "doc.fill", path: home + "/Documents"),
            Folder(id: "Downloads", symbol: "arrow.down.circle.fill", path: home + "/Downloads"),
            Folder(id: "iCloud Drive", symbol: "icloud.fill", path: home + "/Library/Mobile Documents/com~apple~CloudDocs"),
        ].filter { FileManager.default.fileExists(atPath: $0.path) }
    }()

    private static var build: String? { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String }

    /// Lists every folder once, which makes macOS show its prompt; reports the readable ones on the main thread.
    static func request(_ done: @escaping @MainActor (Set<String>) -> Void) {
        let build = build
        DispatchQueue.global(qos: .userInitiated).async {
            let granted = Set(folders.filter { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) != nil }.map(\.id))
            UserDefaults.standard.set(build, forKey: "accessBuild")
            DispatchQueue.main.async { MainActor.assumeIsolated { done(granted) } }
        }
    }

    static func askAfterUpdate() {
        if UserDefaults.standard.string(forKey: "accessBuild") != build { request { _ in } }
    }

    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!)
    }
}

struct GuideView: View {
    enum Page { case welcome, install, access, convert, more, finish }

    @State private var index = 0
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled || !UserDefaults.standard.bool(forKey: "guideDone")
    @State private var installError: String?
    @State private var access: Set<String>?
    @State private var asking = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let pages: [Page] = Installer.isInApplications
        ? [.welcome, .access, .convert, .more, .finish]
        : [.welcome, .install, .access, .convert, .more, .finish]

    var body: some View {
        let page = pages[index]
        VStack(spacing: 0) {
            ZStack {
                content(page)
                    .id(index)
                    .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                                                     removal: .move(edge: .leading).combined(with: .opacity)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer(page)
        }
        .frame(width: 600, height: 520)
        .background(GuideBackground().ignoresSafeArea())
    }

    @ViewBuilder
    private func content(_ page: Page) -> some View {
        switch page {
        case .welcome:
            VStack(spacing: 18) {
                Image(nsImage: AppIcon.image)
                    .resizable()
                    .frame(width: 136, height: 136)
                    .shadow(color: .qcAccent.opacity(0.45), radius: 24, y: 10)
                    .phaseAnimator([false, true]) { icon, up in
                        icon.offset(y: reduceMotion ? 0 : up ? -7 : 5).rotationEffect(.degrees(reduceMotion ? 0 : up ? 2 : -2))
                    } animation: { _ in .easeInOut(duration: 1.8) }
                Text("Willkommen bei QuickConv")
                    .font(.system(size: 32, weight: .heavy, design: .rounded))
                Text("Bilder, Videos, Musik, PDFs und Dokumente umwandeln,\nmit einer einzigen Handbewegung. Ohne Limit.")
                    .font(.title3)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.primary.opacity(0.72))
            }
        case .install:
            VStack(spacing: 16) {
                Image(systemName: "arrow.down.app.fill")
                    .font(.system(size: 70))
                    .foregroundStyle(LinearGradient(colors: [.qcAccent, .qcPink], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .symbolEffect(.bounce, options: .repeat(2), value: index)
                title("Ab in den Programme-Ordner")
                text("Damit QuickConv immer da ist und von selbst startet, gehört es in den Ordner „Programme“. Ein Klick genügt, danach startet QuickConv kurz neu.")
                PrimaryButton(title: "In Programme verschieben", symbol: "folder.fill") {
                    do { try Installer.moveToApplications() } catch {
                        installError = "Das hat nicht geklappt. Zieh QuickConv bitte selbst in den Ordner „Programme“."
                    }
                }
                .padding(.top, 6)
                if let installError { Text(installError).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center) }
            }
            .padding(.horizontal, 60)
        case .access:
            VStack(spacing: 14) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 62))
                    .foregroundStyle(LinearGradient(colors: [.qcAccent, .qcViolet], startPoint: .top, endPoint: .bottom))
                    .symbolEffect(.bounce, value: access)
                title("Ordner freigeben")
                text("macOS fragt einmal pro Ordner, ob QuickConv dort Dateien öffnen darf. Erledige das am besten jetzt, dann stört dich beim Umwandeln kein Fenster mehr.")
                HStack(spacing: 10) {
                    ForEach(FolderAccess.folders) { folder in
                        let state = access.map { $0.contains(folder.id) }
                        VStack(spacing: 6) {
                            Image(systemName: folder.symbol).font(.system(size: 22)).foregroundStyle(Color.qcAccent).frame(height: 28)
                            Text(folder.id).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                            Image(systemName: state == nil ? (asking ? "hourglass" : "circle.dashed")
                                                           : state == true ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(state == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(state == true ? Color.green : Color.red))
                                .contentTransition(.symbolEffect(.replace))
                        }
                        .frame(width: 104, height: 92)
                        .qcGlass(RoundedRectangle(cornerRadius: 16))
                    }
                }
                if let access, access.count < FolderAccess.folders.count {
                    Button("In den Systemeinstellungen erlauben") { FolderAccess.openSettings() }
                    text("Dort unter „Dateien und Ordner“ bei QuickConv die fehlenden Ordner einschalten.").font(.callout)
                } else if access == nil {
                    PrimaryButton(title: asking ? "Warte auf macOS …" : "Zugriff erlauben", symbol: "checkmark.shield.fill") {
                        guard !asking else { return }
                        asking = true
                        FolderAccess.request { granted in
                            withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) {
                                access = granted
                                asking = false
                            }
                        }
                    }
                } else {
                    Label("Alles freigegeben", systemImage: "checkmark.seal.fill").font(.headline).foregroundStyle(.green)
                }
            }
            .padding(.horizontal, 40)
        case .convert:
            VStack(spacing: 12) {
                title("So einfach geht's")
                DemoView(key: Modifiers.name(for: .convert))
                    .frame(width: 380, height: 200)
                VStack(alignment: .leading, spacing: 9) {
                    step(1) { Text("Datei im Finder anklicken und **ziehen**") }
                    step(2) { HStack(spacing: 6) { Text("Beim Ziehen kurz"); KeyCap(text: Modifiers.name(for: .convert)); Text("drücken") } }
                    step(3) { Text("Über dem Format **loslassen**. Fertig!") }
                }
                text("Die neue Datei liegt neben dem Original. Doch nicht? Kurz warten oder weit wegziehen, dann verschwindet das Rad.")
                    .font(.callout)
            }
        case .more:
            VStack(spacing: 14) {
                title("Drei Räder, eine Handbewegung")
                card(.convert, "Konvertieren", "JPG, PNG, HEIC, WebP, MP4, MP3, PDF, Word …", ["photo", "film", "waveform", "doc.richtext"], .qcAccent)
                card(.actions, "Aktionen", "Komprimieren, ZIP & Entpacken, Infos, AirDrop, Mail, QR-Code lesen …",
                     ["arrow.down.right.and.arrow.up.left", "archivebox", "info.circle", "envelope"], .qcPink)
                card(.tools, "Werkzeuge", "Hintergrund entfernen, Text erkennen, Spiegeln, Zeitlupe, Rückwärts …",
                     ["wand.and.stars", "text.viewfinder", "tortoise.fill", "backward.fill"], .qcViolet)
                text("Ohne Ziehen geht's auch: oben in der Menüleiste auf das QuickConv-Symbol klicken.")
                    .font(.callout)
            }
            .padding(.horizontal, 44)
        case .finish:
            VStack(spacing: 14) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 58))
                    .foregroundStyle(.white, LinearGradient(colors: [.green, .mint], startPoint: .top, endPoint: .bottom))
                    .symbolEffect(.bounce, value: index)
                title("Alles bereit!")
                Toggle("QuickConv automatisch starten, wenn der Mac hochfährt", isOn: $launchAtLogin)
                    .toggleStyle(.switch)
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .qcGlass(RoundedRectangle(cornerRadius: 16))
                VStack(spacing: 10) {
                    Text("Such dir eine Farbe aus").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary.opacity(0.72))
                    ThemePicker()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(width: 500)
                .qcGlass(RoundedRectangle(cornerRadius: 16))
                HStack(spacing: 8) {
                    Text("QuickConv findest du oben in der Menüleiste:").foregroundStyle(.primary.opacity(0.72))
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 13, weight: .bold))
                        .padding(7)
                        .qcGlass(Circle())
                }
            }
        }
    }

    private func footer(_ page: Page) -> some View {
        ZStack {
            HStack(spacing: 7) {
                ForEach(pages.indices, id: \.self) { i in
                    Capsule()
                        .fill(i == index ? AnyShapeStyle(Color.qcAccent) : AnyShapeStyle(.secondary.opacity(0.35)))
                        .frame(width: i == index ? 20 : 7, height: 7)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Seite \(index + 1) von \(pages.count)")
            HStack {
                if index > 0 {
                    Button { go(-1) } label: { Text("Zurück").padding(8).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.primary.opacity(0.7))
                        .padding(.leading, -8)
                }
                Spacer()
                PrimaryButton(title: page == .finish ? "Los geht's!" : "Weiter", symbol: page == .finish ? "sparkles" : "arrow.right") {
                    if page == .finish {
                        try? launchAtLogin ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                        Guide.finish()
                    } else {
                        go(1)
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 30)
        .padding(.bottom, 26)
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: index)
    }

    private func go(_ delta: Int) {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) { index = max(0, min(pages.count - 1, index + delta)) }
    }

    private func title(_ s: String) -> some View {
        Text(s).font(.system(size: 26, weight: .heavy, design: .rounded))
    }

    private func text(_ s: String) -> some View {
        Text(s).multilineTextAlignment(.center).foregroundStyle(.primary.opacity(0.72)).fixedSize(horizontal: false, vertical: true)
    }

    private func step<Content: View>(_ n: Int, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text("\(n)")
                .font(.system(size: 13, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(LinearGradient(colors: [.qcAccent, .qcViolet], startPoint: .top, endPoint: .bottom)))
            content()
        }
        .font(.system(size: 14))
    }

    private func card(_ kind: WheelKind, _ name: String, _ detail: String, _ symbols: [String], _ tint: Color) -> some View {
        HStack(spacing: 14) {
            KeyCap(text: Modifiers.name(for: kind)).frame(width: 96)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.system(size: 15, weight: .bold, design: .rounded))
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack(spacing: -6) {
                ForEach(symbols, id: \.self) { s in
                    Image(systemName: s)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(tint.gradient))
                        .overlay(Circle().stroke(.background, lineWidth: 2))
                }
            }
        }
        .padding(14)
        .qcGlass(RoundedRectangle(cornerRadius: 18))
    }
}

struct PrimaryButton: View {
    var title: String
    var symbol: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                Image(systemName: symbol)
            }
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(Capsule().fill(LinearGradient(colors: [.qcAccent, .qcViolet], startPoint: .leading, endPoint: .trailing)))
            .shadow(color: .qcAccent.opacity(0.4), radius: 10, y: 4)
            .contentShape(Capsule())
        }
        .buttonStyle(Pressable())
    }
}

private struct Pressable: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Slowly drifting color blobs behind the guide.
struct GuideBackground: View {
    @State private var drift = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Rectangle().fill(.background)
            blob(.qcAccent, 380, drift ? CGSize(width: -170, height: -150) : CGSize(width: -60, height: -70))
            blob(.qcPink, 340, drift ? CGSize(width: 180, height: 160) : CGSize(width: 90, height: 70))
            blob(.qcViolet, 300, drift ? CGSize(width: 70, height: -180) : CGSize(width: 170, height: -90))
        }
        .clipped()
        .onAppear { if !reduceMotion { withAnimation(.easeInOut(duration: 7).repeatForever(autoreverses: true)) { drift = true } } }
    }

    private func blob(_ color: Color, _ size: CGFloat, _ offset: CGSize) -> some View {
        Circle().fill(color.opacity(0.32)).frame(width: size, height: size).blur(radius: 90).offset(offset)
    }
}

/// Looping mini movie: a file is dragged, the key is tapped, the wheel opens, the file lands on JPG, done.
struct DemoView: View {
    enum Step: CaseIterable { case idle, drag, key, wheel, hover, drop, done }
    var key: String
    private let formats = ["JPG", "PNG", "PDF", "HEIC", "WEBP", "GIF"]

    var body: some View {
        PhaseAnimator(Step.allCases) { step in
            scene(step)
        } animation: { step in
            switch step {
            case .idle: .easeInOut(duration: 0.5).delay(1.3)
            case .drag: .spring(response: 0.7, dampingFraction: 0.8).delay(0.3)
            case .key: .spring(response: 0.3, dampingFraction: 0.55).delay(0.25)
            case .wheel: .spring(response: 0.45, dampingFraction: 0.65).delay(0.2)
            case .hover: .spring(response: 0.45, dampingFraction: 0.7).delay(0.35)
            case .drop: .spring(response: 0.35, dampingFraction: 0.8).delay(0.45)
            case .done: .spring(response: 0.4, dampingFraction: 0.55).delay(0.1)
            }
        }
    }

    private func scene(_ step: Step) -> some View {
        let lifted = [.drag, .key, .wheel, .hover].contains(step)
        let open = [.wheel, .hover, .drop].contains(step)
        let center = CGSize(width: 0, height: 18), ring: CGFloat = 60
        let file: CGSize = switch step {
        case .idle: CGSize(width: -130, height: center.height)
        case .hover, .drop: CGSize(width: 0, height: center.height - ring)
        default: center
        }
        return ZStack {
            ForEach(0..<formats.count, id: \.self) { i in
                let angle = Double(i) / Double(formats.count) * 2 * .pi
                let on = (step == .hover || step == .drop) && i == 0
                Text(formats[i])
                    .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                    .foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                    .frame(width: 42, height: 42)
                    .background(Circle().fill(Color.qcAccent.gradient).opacity(on ? 1 : 0))
                    .qcGlass(Circle())
                    .scaleEffect(open ? (on ? 1.2 : 1) : 0.3)
                    .opacity(open ? 1 : 0)
                    .offset(x: open ? ring * sin(angle) : 0, y: center.height + (open ? -ring * cos(angle) : 0))
            }
            VStack(spacing: 3) {
                ZStack(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 9)
                        .fill(LinearGradient(colors: [.orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 46, height: 54)
                        .overlay(Image(systemName: "photo").font(.system(size: 20, weight: .semibold)).foregroundStyle(.white))
                    if step == .done {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(.white, .green)
                            .offset(x: 8, y: 8)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                Text(step == .done ? "Urlaub.jpg" : "Urlaub.png").font(.system(size: 10, weight: .semibold))
            }
            .scaleEffect(lifted ? 1.08 : step == .drop ? 0.55 : 1)
            .rotationEffect(.degrees(lifted ? -6 : 0))
            .opacity(step == .drop ? 0.5 : 1)
            .offset(file)
            Image(systemName: "cursorarrow")
                .font(.system(size: 22))
                .foregroundStyle(.primary)
                .shadow(color: .black.opacity(0.25), radius: 2)
                .offset(x: file.width + 30, y: file.height + 6)
                .opacity(step == .done ? 0 : 1)
            KeyCap(text: key)
                .scaleEffect(step == .key ? 1.25 : 1)
                .offset(x: 130, y: step == .key ? -60 : -64)
                .opacity(step == .key || step == .wheel ? 1 : 0)
        }
        .frame(width: 380, height: 200)
    }
}
