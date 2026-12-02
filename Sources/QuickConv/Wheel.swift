import AppKit
import QuickConvCore
import QuickLookThumbnailing
import SwiftUI

enum WheelKind: String, CaseIterable {
    case convert, actions, tools

    var defaultsKey: String { rawValue + "Modifier" }
    var defaultModifier: Int {
        let flags: NSEvent.ModifierFlags = switch self {
        case .convert: .control
        case .actions: .shift
        case .tools: .option
        }
        return Int(flags.rawValue)
    }
    var modifier: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: UInt(UserDefaults.standard.integer(forKey: defaultsKey))) }
}

struct WheelItem {
    let title: String
    let symbol: String
    var tint: Color = .qcAccent
    /// Marked with a dot: the format picked last time for this kind of file.
    var recent = false
    let run: ([URL]) -> Void
}

final class WheelModel: ObservableObject {
    enum Phase: Equatable { case hidden, open, chosen(Int) }
    @Published var items: [WheelItem] = []
    @Published var highlighted: Int?
    @Published var caption = ""
    @Published var count = 0
    @Published var thumbnail: NSImage?
    @Published var phase = Phase.hidden
    @Published var dragging = true
    /// Bumped on every show; fires the shock wave.
    @Published var opens = 0
}

/// The radial menu: appears under the cursor while files are dragged (or after picking files from the menu).
@MainActor
final class Wheel {
    static let shared = Wheel()
    enum Mode { case drag, click }
    /// Window size, center hole radius, bubble diameter.
    static let size: CGFloat = 540, inner: CGFloat = 56, bubble: CGFloat = 70
    /// Ring radius that keeps `n` bubbles 18 pt apart. Closer, their glass melts together and the colors sit off-center.
    static func ring(_ n: Int) -> CGFloat { max(128, (bubble + 18) / (2 * sin(.pi / CGFloat(max(n, 3))))) }
    /// Hit-test radius: pointer beyond it selects nothing.
    static func outer(_ n: Int) -> CGFloat { ring(n) + bubble / 2 + 22 }

    let model = WheelModel()
    private(set) var mode = Mode.drag
    private(set) var kind: WheelKind?
    /// Screen point where the wheel last opened; the progress HUD grows out of it.
    private(set) var lastCenter: CGPoint?
    private var panel: NSPanel?
    private var files: [URL] = []
    private var generation = 0
    private var monitors: [Any] = []
    private var lastMouse = CGPoint.zero
    private var lastActivity = Date()
    private var openOffset: CGFloat = 0

    func show(_ kind: WheelKind, files: [URL], mode: Mode) {
        let items = switch kind {
        case .convert: convertItems(files)
        case .actions: actionItems(files)
        case .tools: toolItems(files)
        }
        generation += 1
        self.kind = kind
        self.files = files
        self.mode = mode
        model.items = items
        model.highlighted = nil
        model.count = files.count
        model.dragging = mode == .drag
        model.caption = items.isEmpty ? "Hierfür gibt es nichts" : files.count == 1 ? files[0].lastPathComponent : "\(files.count) Dateien"
        model.thumbnail = files.first.map { NSWorkspace.shared.icon(forFile: $0.path) }
        loadThumbnail(files.first, generation: generation)

        let panel = self.panel ?? makePanel()
        let mouse = NSEvent.mouseLocation
        let screen = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let origin = CGPoint(x: min(max(mouse.x - Self.size / 2, screen.minX), screen.maxX - Self.size),
                             y: min(max(mouse.y - Self.size / 2, screen.minY), screen.maxY - Self.size))
        panel.setFrameOrigin(origin)
        lastCenter = CGPoint(x: origin.x + Self.size / 2, y: origin.y + Self.size / 2)
        lastMouse = mouse
        lastActivity = Date()
        openOffset = hypot(mouse.x - origin.x - Self.size / 2, mouse.y - origin.y - Self.size / 2)
        model.phase = .hidden
        panel.orderFrontRegardless()
        model.opens += 1
        DispatchQueue.main.async { self.model.phase = .open } // separate transaction so the bubbles flow out
        Haptics.play(.open)

        removeMonitors()
        if mode == .click { installClickMonitors() }
    }

    func isShowing(_ kind: WheelKind) -> Bool { self.kind == kind && model.phase == .open }

    /// Called ~30×/s during a file drag: the wheel goes away after a few idle seconds or when the file is dragged far off.
    func track(_ mouse: CGPoint) {
        guard mode == .drag, model.phase == .open, let center = lastCenter else { return }
        if hypot(mouse.x - lastMouse.x, mouse.y - lastMouse.y) > 3 {
            lastMouse = mouse
            lastActivity = Date()
        }
        let defaults = UserDefaults.standard
        let farOff = hypot(mouse.x - center.x, mouse.y - center.y) > Self.outer(model.items.count) + 60 + openOffset
        let idleLimit = defaults.double(forKey: "autoHide")
        let idle = idleLimit > 0 && model.highlighted == nil && Date().timeIntervalSince(lastActivity) > idleLimit
        if (farOff && defaults.bool(forKey: "hideOnDragAway")) || idle { hide() }
    }

    /// Real Quick Look preview of the first file in the center bubble (the Finder icon until it's ready).
    private func loadThumbnail(_ url: URL?, generation g: Int) {
        guard let url else { return }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 96, height: 96), scale: 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
            guard let image = representation?.nsImage else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { if self.generation == g { self.model.thumbnail = image } }
            }
        }
    }

    func highlight(_ index: Int?) {
        guard model.phase == .open, model.highlighted != index else { return }
        model.highlighted = index
        lastActivity = Date()
        if index != nil {
            Haptics.play(.snap)
            Feedback.tick()
        }
    }

    func choose(_ index: Int, dropped: [URL]?) {
        guard model.phase == .open, model.items.indices.contains(index) else { return }
        let item = model.items[index]
        let urls = dropped.flatMap { $0.isEmpty ? nil : $0 } ?? files
        removeMonitors()
        model.highlighted = index
        model.phase = .chosen(index) // the chosen bubble swallows the others
        Haptics.play(.choose)
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in
            item.run(urls)
            guard let self, self.generation == g else { return }
            self.panel?.orderOut(nil)
            self.model.phase = .hidden
        }
    }

    /// Mouse released somewhere: close unless a drop on the wheel is about to arrive.
    func dragEnded() {
        guard mode == .drag, model.phase == .open else { return }
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            if self?.generation == g, self?.model.phase == .open { self?.hide() }
        }
    }

    /// Bubbles flow back into the center, then the panel goes away (unless a new show() came in meanwhile).
    func hide() {
        removeMonitors()
        model.highlighted = nil
        model.phase = .hidden
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            if self?.generation == g { self?.panel?.orderOut(nil) }
        }
    }

    private func installClickMonitors() {
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown], handler: { [weak self] event in
            guard let self else { return event }
            nonisolated(unsafe) let event = event // monitors run on the main thread
            return MainActor.assumeIsolated { self.handleLocal(event) } ? nil : event
        }) { monitors.append(m) }
    }

    /// Click mode: a click elsewhere or Esc closes, arrow keys walk around the ring, Return picks. True = key consumed.
    private func handleLocal(_ event: NSEvent) -> Bool {
        if event.type == .leftMouseDown {
            if event.window?.contentView?.subviews.contains(where: { $0 is WheelHitView }) != true { hide() }
            return false
        }
        let n = model.items.count
        switch event.keyCode {
        case 53: hide()
        case 123, 126: if n > 0 { highlight(((model.highlighted ?? 0) - 1 + n) % n) } // left, up
        case 124, 125: if n > 0 { highlight(((model.highlighted ?? -1) + 1) % n) }    // right, down
        case 36, 76: if let i = model.highlighted { choose(i, dropped: nil) }        // return, enter
        default: return false
        }
        return true
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    private func makePanel() -> NSPanel {
        let rect = NSRect(x: 0, y: 0, width: Self.size, height: Self.size)
        let p = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.hidesOnDeactivate = false
        p.acceptsMouseMovedEvents = true
        let root = NSView(frame: rect)
        let host = NSHostingView(rootView: WheelView(model: model))
        host.frame = rect
        let hit = WheelHitView(frame: rect)
        hit.wheel = self
        root.addSubview(host)
        root.addSubview(hit)
        p.contentView = root
        panel = p
        return p
    }

    // MARK: Items

    private func convertItems(_ files: [URL]) -> [WheelItem] {
        let recentKey = files.first.flatMap(Formats.kind).map { "lastTarget.\($0)" }
        let recent = recentKey.flatMap { UserDefaults.standard.string(forKey: $0) }
        return Formats.targets(for: files).map { ext in
            let title = ext.uppercased(), symbol = Self.symbol(for: ext), tint = Tint.for(ext)
            return WheelItem(title: title, symbol: symbol, tint: tint, recent: ext == recent) { urls in
                if let recentKey { UserDefaults.standard.set(ext, forKey: recentKey) }
                let trash = UserDefaults.standard.bool(forKey: "trashOriginals")
                Jobs.shared.each(urls, title: "Zu \(title)", symbol: symbol, tint: tint) { src in
                    let out = try Converter.convert(src, to: ext)
                    if trash { try? FileManager.default.trashItem(at: src, resultingItemURL: nil) }
                    return out
                }
            }
        }
    }

    static func symbol(for ext: String) -> String {
        switch ext {
        case "pdf": return "doc.richtext"
        case "gif": return "photo.stack"
        case "txt": return "text.alignleft"
        case "docx", "doc", "odt", "rtf", "html": return "doc.text"
        case _ where Formats.audioTargets.contains(ext): return "waveform"
        case _ where Formats.videoTargets.contains(ext): return "film"
        default: return "photo"
        }
    }

    private func actionItems(_ files: [URL]) -> [WheelItem] {
        let kinds = files.map(Formats.kind)
        func all(_ allowed: Set<FileKind>) -> Bool { kinds.allSatisfy { $0.map(allowed.contains) ?? false } }
        var items: [WheelItem] = []
        if files.allSatisfy(Actions.isArchive) {
            items.append(.init(title: "Entpacken", symbol: "archivebox") { urls in
                Jobs.shared.each(urls, title: "Entpacken", symbol: "archivebox") { try Actions.unpack($0) }
            })
        }
        if files.allSatisfy(Actions.canCompress) {
            items.append(.init(title: "Komprimieren", symbol: "arrow.down.right.and.arrow.up.left") { urls in
                Jobs.shared.each(urls, title: "Komprimieren", symbol: "arrow.down.right.and.arrow.up.left") { try Actions.compress($0) }
            })
        }
        if all([.image, .video, .audio, .pdf]) {
            items.append(.init(title: "Metadaten", symbol: "eye.slash") { urls in
                Jobs.shared.each(urls, title: "Metadaten entfernen", symbol: "eye.slash") { try Actions.stripMetadata($0) }
            })
        }
        if all([.image, .pdf]) {
            items.append(.init(title: "Zu PDF", symbol: "doc.on.doc") { urls in
                Jobs.shared.once(urls, title: "PDF zusammenfügen", symbol: "doc.on.doc") { .init(outputs: [try Actions.mergeToPDF(urls)]) }
            })
            items.append(.init(title: "QR lesen", symbol: "qrcode.viewfinder") { urls in
                Jobs.shared.once(urls, title: "QR-Code lesen", symbol: "qrcode.viewfinder") {
                    let codes = try Actions.readQRCodes(urls)
                    guard !codes.isEmpty else { throw QCError("Keine QR-Codes gefunden.") }
                    DispatchQueue.main.sync { Self.copy(codes.joined(separator: "\n")) }
                    return .init(note: "In der Zwischenablage", message: codes.joined(separator: "\n"))
                }
            })
        }
        items += [
            .init(title: "Infos", symbol: "info.circle") { urls in
                Jobs.shared.once(urls, title: "Infos", symbol: "info.circle") {
                    let lines = urls.map { ($0.lastPathComponent, Actions.info($0)) }
                    return .init(title: urls.count == 1 ? lines[0].0 : "\(urls.count) Dateien",
                                 note: urls.count == 1 ? lines[0].1 : "Klicken für Details",
                                 message: lines.map { "\($0.0)\n\($0.1)" }.joined(separator: "\n\n"))
                }
            },
            .init(title: "ZIP", symbol: "doc.zipper") { urls in
                Jobs.shared.once(urls, title: "ZIP erstellen", symbol: "doc.zipper") { .init(outputs: [try Actions.zip(urls)]) }
            },
            .init(title: "Pfad", symbol: "link") { urls in
                Self.copy(urls.map(\.path).joined(separator: "\n"))
                HUD.shared.flash(title: urls.count == 1 ? "Pfad kopiert" : "\(urls.count) Pfade kopiert", symbol: "link")
            },
            .init(title: "AirDrop", symbol: "dot.radiowaves.up.forward") { urls in
                NSApp.activate(ignoringOtherApps: true)
                NSSharingService(named: .sendViaAirDrop)?.perform(withItems: urls)
            },
            .init(title: "Per Mail", symbol: "envelope") { urls in
                NSApp.activate(ignoringOtherApps: true)
                NSSharingService(named: .composeEmail)?.perform(withItems: urls)
            },
            .init(title: "Terminal", symbol: "terminal") { urls in
                let folders = Set(urls.map { url in
                    (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? url : url.deletingLastPathComponent()
                })
                NSWorkspace.shared.open(Array(folders), withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                        configuration: NSWorkspace.OpenConfiguration())
            },
            .init(title: "Verschieben", symbol: "folder") { urls in
                NSApp.activate(ignoringOtherApps: true)
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.canCreateDirectories = true
                panel.prompt = "Hierher verschieben"
                panel.begin { response in
                    guard response == .OK, let dir = panel.url else { return }
                    Jobs.shared.once(urls, title: "Verschieben", symbol: "folder") { .init(outputs: try Actions.move(urls, to: dir)) }
                }
            },
        ]
        return items
    }

    private func toolItems(_ files: [URL]) -> [WheelItem] {
        let kinds = files.map(Formats.kind)
        func all(_ allowed: Set<FileKind>) -> Bool { !kinds.isEmpty && kinds.allSatisfy { $0.map(allowed.contains) ?? false } }
        let tools: [(title: String, symbol: String, kinds: Set<FileKind>, run: (URL) throws -> URL)] = [
            ("Freistellen", "wand.and.stars", [.image], Effects.removeBackground),
            ("Drehen", "rotate.right", [.image, .video, .pdf], Effects.rotate),
            ("Spiegeln", "arrow.left.and.right.righttriangle.left.righttriangle.right", [.image, .video], Effects.mirror),
            ("½ Größe", "arrow.down.forward.and.arrow.up.backward", [.image, .video], Effects.halfSize),
            ("Quadrat", "square.dashed", [.image], Effects.square),
            ("Schwarzweiß", "circle.lefthalf.filled", [.image, .video], Effects.grayscale),
            ("Ohne Ton", "speaker.slash.fill", [.video], Effects.mute),
            ("2× Tempo", "hare.fill", [.video, .audio], Effects.speedUp),
            ("Zeitlupe", "tortoise.fill", [.video, .audio], Effects.slowDown),
            ("Rückwärts", "backward.fill", [.video, .audio], Effects.reverse),
            ("Lauter", "speaker.wave.3.fill", [.video, .audio], Effects.normalize),
            ("Standbild", "camera.fill", [.video], Effects.snapshot),
            ("Seiten", "square.split.2x1", [.pdf], Effects.splitPages),
        ]
        var items = tools.filter { all($0.kinds) }.map { tool in
            WheelItem(title: tool.title, symbol: tool.symbol, tint: .qcViolet) { urls in
                Jobs.shared.each(urls, title: tool.title, symbol: tool.symbol, tint: .qcViolet, tool.run)
            }
        }
        if all([.image, .pdf]) {
            items.append(WheelItem(title: "Text lesen", symbol: "text.viewfinder", tint: .qcViolet) { urls in
                Jobs.shared.once(urls, title: "Text erkennen", symbol: "text.viewfinder", tint: .qcViolet) {
                    let text = try Effects.recognizeText(urls)
                    DispatchQueue.main.sync { Self.copy(text) }
                    return .init(note: "Text ist in der Zwischenablage")
                }
            })
        }
        if all([.image]) {
            items.append(WheelItem(title: "Kopieren", symbol: "doc.on.clipboard", tint: .qcViolet) { urls in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects(urls.compactMap { NSImage(contentsOf: $0) })
                HUD.shared.flash(title: "Bild kopiert", symbol: "doc.on.clipboard")
            })
        }
        return items
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Transparent layer on top of the wheel that receives the file drop (or the click) and maps it to a bubble.
final class WheelHitView: NSView {
    weak var wheel: Wheel?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { nil }

    private func index(_ windowPoint: NSPoint) -> Int? {
        let p = convert(windowPoint, from: nil)
        let n = wheel?.model.items.count ?? 0
        return WheelGeometry.index(dx: p.x - bounds.midX, dy: p.y - bounds.midY, count: n, inner: Wheel.inner, outer: Wheel.outer(n))
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let i = index(sender.draggingLocation)
        wheel?.highlight(i)
        guard i != nil else { return [] }
        let preferred: [NSDragOperation] = [.copy, .generic, .link, .move]
        return preferred.first { sender.draggingSourceOperationMask.contains($0) } ?? []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { wheel?.highlight(nil) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let i = index(sender.draggingLocation) else { return false }
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        wheel?.choose(i, dropped: urls)
        return true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseMoved(with event: NSEvent) {
        if wheel?.mode == .click { wheel?.highlight(index(event.locationInWindow)) }
    }

    override func mouseDown(with event: NSEvent) {
        if let i = index(event.locationInWindow) { wheel?.choose(i, dropped: nil) } else { wheel?.hide() }
    }
}

/// Glass bubbles around a glass center. They swirl out of the center behind a shock wave when the wheel opens,
/// pop and glow under the pointer, and get swallowed by the chosen one on drop. The rainbow theme keeps them shimmering.
struct WheelView: View {
    @ObservedObject var model: WheelModel
    @AppStorage("theme") private var themeName = Theme.formats.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let theme = Theme(rawValue: themeName) ?? .formats
        TimelineView(.animation(paused: theme != .rainbow || model.phase == .hidden || reduceMotion)) { context in
            wheel(theme, t: context.date.timeIntervalSinceReferenceDate)
        }
        .opacity(model.phase == .hidden ? 0 : 1)
        .animation(.easeOut(duration: 0.2), value: model.phase)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: model.highlighted)
    }

    private func wheel(_ theme: Theme, t: Double) -> some View {
        let n = model.items.count
        let ring = Wheel.ring(n)
        let tints = model.items.indices.map { theme.tint(model.items[$0].tint, $0, of: n, at: t) }
        return ZStack {
            if !reduceMotion { shockwave(theme, ring: ring, t: t) }
            // Glow and rainbow halo live outside the glass: inside it, blur gets cropped to a visible square.
            ForEach(model.items.indices, id: \.self) { i in
                Circle()
                    .fill(tints[i])
                    .frame(width: Wheel.bubble, height: Wheel.bubble)
                    .blur(radius: 16)
                    .opacity(model.highlighted == i && model.phase == .open ? 0.7 : 0)
                    .offset(position(i, ring: ring))
            }
            if theme == .rainbow {
                Circle()
                    .fill(Rainbow.angular(-t * 0.3))
                    .frame(width: Wheel.inner * 2 + 14, height: Wheel.inner * 2 + 14)
                    .blur(radius: 18)
                    .opacity(model.phase == .open ? 0.55 : 0)
            }
            GlassGroup(spacing: 10) {
                ZStack {
                    ZStack {
                        ForEach(Array(model.items.enumerated()), id: \.offset) { i, item in
                            bubble(item, index: i, tint: tints[i], theme: theme, t: t)
                                .offset(position(i, ring: ring))
                                .animation(model.phase == .open ? .spring(response: 0.42, dampingFraction: 0.66).delay(Double(i) * 0.018)
                                                                : .spring(response: 0.28, dampingFraction: 0.85), value: model.phase)
                        }
                    }
                    .rotationEffect(.degrees(model.phase == .hidden && !reduceMotion ? -40 : 0)) // bubbles swirl out instead of just sliding
                    center(theme, t: t)
                }
                .frame(width: Wheel.size, height: Wheel.size)
            }
        }
        .frame(width: Wheel.size, height: Wheel.size)
    }

    private func position(_ i: Int, ring: CGFloat) -> CGSize {
        let radius: CGFloat = model.phase == .open ? ring + (model.highlighted == i ? 14 : 0) : 0
        let angle = Double(i) * 2 * .pi / Double(max(model.items.count, 1))
        return CGSize(width: radius * sin(angle), height: -radius * cos(angle))
    }

    /// Ring that bursts out of the center whenever the wheel opens.
    private func shockwave(_ theme: Theme, ring: CGFloat, t: Double) -> some View {
        Circle()
            .strokeBorder(theme == .rainbow ? AnyShapeStyle(Rainbow.angular(t)) : AnyShapeStyle(Color.qcAccent.opacity(0.75)), lineWidth: 3)
            .frame(width: Wheel.inner * 2, height: Wheel.inner * 2)
            .phaseAnimator([0, 1, 2], trigger: model.opens) { wave, step in
                wave.scaleEffect(step == 2 ? (ring + Wheel.bubble / 2) / Wheel.inner : 1)
                    .opacity(step == 1 ? 1 : 0)
            } animation: { step in
                step == 2 ? .easeOut(duration: 0.6) : step == 1 ? .linear(duration: 0.01) : nil
            }
    }

    private func bubble(_ item: WheelItem, index i: Int, tint: Color, theme: Theme, t: Double) -> some View {
        let on = model.highlighted == i
        let chosen = model.phase == .chosen(i)
        let open = model.phase == .open
        let othersDim = model.highlighted != nil && !on
        let scale: CGFloat = chosen ? 1.4 : open ? (on ? 1.15 : othersDim ? 0.92 : 1) : 0.3
        return VStack(spacing: 3) {
            Image(systemName: item.symbol)
                .font(.system(size: 20, weight: .semibold))
                .symbolEffect(.bounce, value: on)
            Text(item.title)
                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .foregroundStyle(on || chosen ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .shadow(color: .black.opacity(on || chosen ? 0.45 : 0), radius: 1.5) // white stays readable on light tints
        .padding(.horizontal, 5)
        .frame(width: Wheel.bubble, height: Wheel.bubble)
        .background { fill(tint, lit: on || chosen, theme: theme, t: t) }
        .overlay(alignment: .top) {
            if item.recent {
                Circle().fill(on || chosen ? Color.white : tint).frame(width: 5, height: 5).padding(.top, 7)
            }
        }
        .qcGlass(Circle())
        .scaleEffect(scale)
        .opacity(open || chosen ? (othersDim ? 0.85 : 1) : 0)
    }

    @ViewBuilder
    private func fill(_ tint: Color, lit: Bool, theme: Theme, t: Double) -> some View {
        if theme == .rainbow && lit {
            Circle().fill(Rainbow.angular(t * 0.8)).overlay(Circle().fill(.black.opacity(0.15)))
        } else {
            Circle().fill(tint.gradient).opacity(lit ? 0.92 : theme == .rainbow ? 0.3 : 0)
        }
    }

    private func center(_ theme: Theme, t: Double) -> some View {
        ZStack {
            if let i = model.highlighted, model.items.indices.contains(i) {
                VStack(spacing: 2) {
                    Text(model.items[i].title)
                        .font(.system(size: 15, weight: .heavy, design: .rounded))
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                    Text(model.dragging ? "loslassen" : "klicken")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.7))
                }
                .id(i)
                .transition(.scale(scale: 0.5).combined(with: .opacity))
            } else {
                VStack(spacing: 4) {
                    ZStack(alignment: .topTrailing) {
                        if let thumb = model.thumbnail {
                            Image(nsImage: thumb).resizable().scaledToFit()
                                .frame(width: 46, height: 46)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        if model.count > 1 {
                            Text("\(model.count)")
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Capsule().fill(Color.qcAccent))
                                .offset(x: 8, y: -6)
                        }
                    }
                    Text(model.caption)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.primary.opacity(0.7))
                }
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .padding(12)
        .frame(width: Wheel.inner * 2, height: Wheel.inner * 2)
        .qcGlass(Circle())
        .overlay {
            if theme == .rainbow {
                Circle().strokeBorder(Rainbow.angular(t * 0.5), lineWidth: 2.5)
            }
        }
        .scaleEffect(model.phase == .open ? 1 : 0.6)
    }
}
