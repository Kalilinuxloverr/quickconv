import AppKit
import IOKit
import SwiftUI

enum Feedback {
    private static var on: Bool { UserDefaults.standard.bool(forKey: "sounds") }
    private static func play(_ name: String, _ volume: Float) {
        guard on, let sound = NSSound(named: name)?.copy() as? NSSound else { return }
        sound.volume = volume
        sound.play()
    }
    static func tick() { play("Tink", 0.15) }
    static func success() { play("Glass", 0.5) }
    static func failure() { play("Basso", 0.4) }
}

/// Trackpad taps. Drives the trackpad's actuator directly (private MultitouchSupport, as HapticKey does) so they land
/// mid-drag, when the Finder is the active app and QuickConv never is; NSHapticFeedbackManager is the fallback.
@MainActor
enum Haptics {
    enum Pattern { case snap, open, choose, success, failure }

    private typealias Create = @convention(c) (UInt64) -> Unmanaged<CFTypeRef>?
    private typealias Open = @convention(c) (CFTypeRef) -> Int32
    private typealias Actuate = @convention(c) (CFTypeRef, Int32, UInt32, Float, Float) -> Int32

    private struct Actuators { let refs: [CFTypeRef]; let actuate: Actuate }

    /// Every trackpad that can click by itself (built-in and Magic Trackpad); nil if the framework isn't there.
    private static let actuators = findActuators()

    private static func number(_ service: io_object_t, _ key: String) -> NSNumber? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
    }

    private static func findActuators() -> Actuators? {
        guard let lib = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW),
              let c = dlsym(lib, "MTActuatorCreateFromDeviceID"), let o = dlsym(lib, "MTActuatorOpen"),
              let a = dlsym(lib, "MTActuatorActuate") else { return nil }
        let create = unsafeBitCast(c, to: Create.self), open = unsafeBitCast(o, to: Open.self)
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleMultitouchDevice"), &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }
        var refs: [CFTypeRef] = []
        var service = IOIteratorNext(iterator)
        while service != 0 {
            if number(service, "ActuationSupported")?.boolValue == true, let id = number(service, "Multitouch ID"),
               let ref = create(id.uint64Value)?.takeRetainedValue(), open(ref) == 0 {
                refs.append(ref)
            }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
        return refs.isEmpty ? nil : Actuators(refs: refs, actuate: unsafeBitCast(a, to: Actuate.self))
    }

    static func play(_ pattern: Pattern) {
        guard UserDefaults.standard.bool(forKey: "haptics") else { return }
        // Actuation ids: 3 weak, 4 medium, 6 strong.
        let level = UserDefaults.standard.integer(forKey: "hapticStrength")
        let (soft, firm): (Int32, Int32) = level <= 1 ? (3, 4) : level == 2 ? (4, 6) : (6, 6)
        let taps: [(id: Int32, at: Double)] = switch pattern {
        case .snap: [(soft, 0)]
        case .open: [(firm, 0)]
        case .choose: [(firm, 0), (soft, 0.08)]
        case .success: [(soft, 0), (firm, 0.11)]
        case .failure: [(firm, 0), (firm, 0.13), (firm, 0.26)]
        }
        for tap in taps {
            DispatchQueue.main.asyncAfter(deadline: .now() + tap.at) { MainActor.assumeIsolated { actuate(tap.id) } }
        }
    }

    private static func actuate(_ id: Int32) {
        if let a = actuators {
            for ref in a.refs { _ = a.actuate(ref, id, 0, 0, 0) }
        } else {
            NSHapticFeedbackManager.defaultPerformer.perform(id >= 6 ? .levelChange : .alignment, performanceTime: .now)
        }
    }
}

final class HUDModel: ObservableObject {
    enum State: Equatable { case working, done, failed }
    @Published var state = State.working
    @Published var title = ""
    @Published var detail = ""
    @Published var symbol = "photo"
    @Published var tint = Color.qcAccent
    @Published var progress: Double?
    @Published var shown = false
    @Published var burst = 0
    @Published var clickable = false
}

/// Glass capsule that shows a running job, then celebrates (or reports) the result. Click: show in Finder / details.
@MainActor
final class HUD {
    static let shared = HUD()
    let model = HUDModel()
    private var panel: NSPanel?
    private var current = 0
    private var total = 1
    private var outputs: [URL] = []
    private var failures: [String] = []
    private var message: String?
    private var hideWork: DispatchWorkItem?
    static let size = CGSize(width: 360, height: 130)

    /// Starts showing a job and returns its id; only the newest job drives the HUD.
    func begin(title: String, symbol: String, tint: Color, detail: String, total: Int) -> Int {
        current += 1
        self.total = max(total, 1)
        outputs = []
        failures = []
        message = nil
        hideWork?.cancel()
        model.state = .working
        model.title = title
        model.detail = detail
        model.symbol = symbol
        model.tint = tint
        model.progress = total > 1 ? 0 : nil
        model.clickable = false
        present()
        return current
    }

    func progress(_ id: Int, done: Int) {
        guard id == current, total > 1 else { return }
        model.progress = Double(done) / Double(total)
        model.detail = "\(done) von \(total)"
    }

    func finish(_ id: Int, _ result: Jobs.Result) {
        if result.failures.isEmpty { Feedback.success() } else { Feedback.failure() }
        Haptics.play(result.failures.isEmpty ? .success : .failure)
        // An older job may finish after a newer one (or a flash): show it unless the newest is still running.
        guard id == current || model.state != .working else { return }
        if !model.shown { present() }
        outputs = result.outputs
        failures = result.failures
        message = result.message
        model.progress = 1
        if failures.isEmpty {
            model.state = .done
            model.title = result.title ?? "Fertig!"
            model.detail = result.note ?? (outputs.count == 1 ? outputs[0].lastPathComponent : outputs.isEmpty ? "Erledigt" : "\(outputs.count) neue Dateien")
            model.burst += 1
        } else {
            model.state = .failed
            model.title = failures.count == total ? "Hat nicht geklappt" : "\(failures.count) von \(total) fehlgeschlagen"
            model.detail = "Klicken für Details"
        }
        model.clickable = !failures.isEmpty || message != nil || !outputs.isEmpty
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: "\(model.title) \(model.detail)", .priority: NSAccessibilityPriorityLevel.high.rawValue])
        scheduleHide(after: failures.isEmpty ? (message == nil ? 2.6 : 6) : 8)
    }

    /// Short confirmation for instant actions (copy path, copy image …).
    func flash(title: String, symbol: String, detail: String = "In der Zwischenablage") {
        current += 1
        outputs = []
        failures = []
        message = nil
        model.state = .done
        model.title = title
        model.detail = detail
        model.symbol = symbol
        model.tint = .qcAccent
        model.progress = 1
        model.clickable = false
        present()
        model.burst += 1
        Feedback.success()
        Haptics.play(.success)
        scheduleHide(after: 1.6)
    }

    func tapped() {
        guard model.state != .working else { return } // hiding now would swallow the result
        if !failures.isEmpty {
            Jobs.alert("Nicht alles hat geklappt", failures.joined(separator: "\n"))
        } else if let message {
            Jobs.alert("QuickConv", message)
        } else if !outputs.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(outputs)
        }
        hide()
    }

    private func present() {
        let panel = self.panel ?? makePanel()
        let anchor = Wheel.shared.lastCenter ?? {
            let f = NSScreen.main?.visibleFrame ?? .zero
            return CGPoint(x: f.midX, y: f.maxY - 80)
        }()
        let screen = (NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main)?.visibleFrame ?? .zero
        panel.setFrameOrigin(CGPoint(x: min(max(anchor.x - Self.size.width / 2, screen.minX), screen.maxX - Self.size.width),
                                     y: min(max(anchor.y - Self.size.height / 2, screen.minY), screen.maxY - Self.size.height)))
        panel.orderFrontRegardless()
        if !model.shown { DispatchQueue.main.async { self.model.shown = true } }
    }

    private func scheduleHide(after seconds: Double) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.hide() } }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func hide() {
        hideWork?.cancel()
        model.shown = false
        let id = current
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.current == id, !self.model.shown else { return }
            self.panel?.orderOut(nil)
        }
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.hidesOnDeactivate = false
        p.contentView = NSHostingView(rootView: HUDView(model: model))
        panel = p
        return p
    }
}

struct HUDView: View {
    @ObservedObject var model: HUDModel
    @AppStorage("theme") private var themeName = Theme.formats.rawValue
    @AppStorage("confetti") private var confetti = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var rainbow: Bool { themeName == Theme.rainbow.rawValue }

    var body: some View {
        HStack(spacing: 12) {
            badge
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title)
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .contentTransition(.numericText())
                Text(model.detail)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if model.state != .working && model.clickable {
                Image(systemName: model.state == .done ? "magnifyingglass" : "info.circle")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 16)
        .padding(.vertical, 10)
        .frame(width: 300)
        .qcGlass(Capsule(), interactive: true)
        .contentShape(Capsule())
        .onTapGesture { HUD.shared.tapped() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(model.clickable ? .isButton : [])
        .accessibilityAction { HUD.shared.tapped() }
        .scaleEffect(model.shown ? 1 : 0.5)
        .opacity(model.shown ? 1 : 0)
        .frame(width: HUD.size.width, height: HUD.size.height)
        .animation(.spring(response: 0.42, dampingFraction: 0.68), value: model.shown)
        .animation(.spring(response: 0.38, dampingFraction: 0.6), value: model.state)
        .animation(.easeInOut(duration: 0.25), value: model.progress)
    }

    private var badge: some View {
        ZStack {
            Circle().stroke(model.tint.opacity(0.2), lineWidth: 4)
            switch model.state {
            case .working:
                if let p = model.progress {
                    Circle().trim(from: 0, to: p)
                        .stroke(rainbow ? AnyShapeStyle(Rainbow.angular()) : AnyShapeStyle(model.tint.gradient),
                                style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                } else {
                    TimelineView(.animation) { context in
                        let t = context.date.timeIntervalSinceReferenceDate
                        Circle().trim(from: 0, to: rainbow ? 0.7 : 0.3)
                            .stroke(rainbow ? AnyShapeStyle(Rainbow.angular(t))
                                            : AnyShapeStyle(AngularGradient(colors: [model.tint.opacity(0), model.tint], center: .center)),
                                    style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees((t / 0.9).truncatingRemainder(dividingBy: 1) * 360))
                    }
                }
            case .done:
                Circle().fill(rainbow ? AnyShapeStyle(Rainbow.angular()) : AnyShapeStyle(Color.green.gradient)).transition(.scale)
            case .failed:
                Circle().fill(Color.red.gradient).transition(.scale)
            }
            Image(systemName: model.state == .done ? "checkmark" : model.state == .failed ? "xmark" : model.symbol)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(model.state == .working ? AnyShapeStyle(model.tint) : AnyShapeStyle(.white))
                .shadow(color: .black.opacity(rainbow && model.state == .done ? 0.35 : 0), radius: 2)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: model.state)
        }
        .frame(width: 40, height: 40)
        .overlay { if confetti && !reduceMotion { Confetti(trigger: model.burst, tint: model.tint, rainbow: rainbow) } }
    }
}

/// Little burst of colored dots, fired whenever `trigger` changes; bigger and rainbow-colored in the rainbow theme.
struct Confetti: View {
    var trigger: Int
    var tint: Color
    var rainbow = false
    @State private var t: CGFloat = 1 // 0 = start of burst, 1 = gone

    var body: some View {
        let count = rainbow ? 30 : 16
        ZStack {
            ForEach(0..<count, id: \.self) { i in
                let angle = Double(i) / Double(count) * 2 * .pi + (i.isMultiple(of: 2) ? 0.15 : 0)
                let distance: CGFloat = (i.isMultiple(of: 2) ? 44 : 30) * (rainbow ? 1.2 : 1)
                Circle()
                    .fill(rainbow ? Rainbow.color(Double(i) / Double(count)) : [tint, .white, .yellow, .qcPink][i % 4])
                    .frame(width: i.isMultiple(of: 3) ? 6 : 4, height: i.isMultiple(of: 3) ? 6 : 4)
                    .offset(x: CGFloat(cos(angle)) * distance * t, y: CGFloat(sin(angle)) * distance * t)
                    .opacity(t < 1 ? Double(1 - t) * 1.4 : 0)
            }
        }
        .allowsHitTesting(false)
        .onChange(of: trigger) { _, _ in
            t = 0
            DispatchQueue.main.async { withAnimation(.easeOut(duration: rainbow ? 0.95 : 0.75)) { t = 1 } }
        }
    }
}
