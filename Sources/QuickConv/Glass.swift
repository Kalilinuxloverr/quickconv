import QuickConvCore
import SwiftUI

extension Color {
    static var qcAccent: Color { Theme.current.accent }
    static let qcViolet = Color(red: 0.56, green: 0.32, blue: 0.96)
    static let qcPink = Color(red: 0.90, green: 0.32, blue: 0.62)
}

/// Color themes from the settings. "Bunt" colors the wheel by file type, "Regenbogen" makes everything shimmer.
enum Theme: String, CaseIterable {
    case formats, indigo, ocean, sunset, forest, graphite, rainbow

    static var current: Theme { Theme(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? .formats }

    var name: String {
        switch self {
        case .formats: "Bunt"
        case .indigo: "Indigo"
        case .ocean: "Ozean"
        case .sunset: "Abendrot"
        case .forest: "Wald"
        case .graphite: "Graphit"
        case .rainbow: "Regenbogen"
        }
    }

    var accent: Color {
        switch self {
        case .formats, .indigo, .rainbow: Color(red: 0.33, green: 0.36, blue: 0.98)
        case .ocean: Color(red: 0.0, green: 0.58, blue: 0.86)
        case .sunset: Color(red: 1.0, green: 0.42, blue: 0.24)
        case .forest: Color(red: 0.13, green: 0.66, blue: 0.42)
        case .graphite: Color(red: 0.42, green: 0.44, blue: 0.5)
        }
    }

    /// Bubble color for item `i` of `n` at time `t` in seconds (only the rainbow moves).
    func tint(_ own: Color, _ i: Int, of n: Int, at t: Double) -> Color {
        switch self {
        case .formats: own
        case .rainbow: Rainbow.color(Double(i) / Double(max(n, 1)) + t * 0.08)
        default: accent
        }
    }

    var swatch: AnyShapeStyle {
        switch self {
        case .formats:
            AnyShapeStyle(AngularGradient(colors: [Tint.for("jpg"), .qcPink, .qcViolet, Tint.for("pdf"), Tint.for("txt"), Tint.for("jpg")],
                                          center: .center))
        case .rainbow: AnyShapeStyle(Rainbow.angular())
        default: AnyShapeStyle(accent.gradient)
        }
    }
}

enum Rainbow {
    static func color(_ x: Double) -> Color { Color(hue: x - x.rounded(.down), saturation: 0.75, brightness: 1) }

    /// The full color wheel, turned by `turns`. Only the fraction is used: callers pass seconds since 2001, and an
    /// angle that large loses all precision on the GPU (the gradient collapses to one color).
    static func angular(_ turns: Double = 0) -> AngularGradient {
        AngularGradient(colors: (0...12).map { color(Double($0) / 12) }, center: .center, angle: .degrees((turns - turns.rounded(.down)) * 360))
    }
}

/// Highlight colors per kind of target, so the wheel tells formats apart at a glance.
enum Tint {
    static func `for`(_ ext: String) -> Color {
        switch ext {
        case "pdf": return Color(red: 1.0, green: 0.38, blue: 0.32)
        case "txt", "docx", "doc", "odt", "rtf", "html": return Color(red: 0.12, green: 0.72, blue: 0.62)
        case _ where Formats.audioTargets.contains(ext): return .qcPink
        case _ where Formats.videoTargets.contains(ext): return .qcViolet
        default: return Color(red: 0.22, green: 0.52, blue: 1.0)
        }
    }
}

extension View {
    /// Liquid Glass on macOS 26+, frosted material on older systems (e.g. an Intel MacBook on macOS 14/15).
    @ViewBuilder
    func qcGlass<S: Shape>(_ shape: S, interactive: Bool = false) -> some View {
        if #available(macOS 26, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Color.white.opacity(0.22), lineWidth: 0.8))
                .shadow(color: .black.opacity(0.22), radius: 10, y: 5)
        }
    }
}

/// GlassEffectContainer where available, so neighboring glass shapes melt into each other.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing, content: content)
        } else {
            content()
        }
    }
}

/// The app icon straight from the bundle (NSApp.applicationIconImage can be a stale Launch Services copy).
enum AppIcon {
    static let image: NSImage = Bundle.main.image(forResource: "AppIcon") ?? NSApp.applicationIconImage
}

/// Small key cap like "⌃ control", used in the guide and settings.
struct KeyCap: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(.background))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(.secondary.opacity(0.4), lineWidth: 1))
            .shadow(color: .black.opacity(0.18), radius: 0, y: 2)
    }
}

/// Row of color swatches for the theme (settings and the guide's last page). The rainbow one turns.
struct ThemePicker: View {
    @AppStorage("theme") private var selection = Theme.formats.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Theme.allCases, id: \.self) { theme in
                let on = selection == theme.rawValue
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) { selection = theme.rawValue }
                    Haptics.play(.snap)
                } label: {
                    VStack(spacing: 9) {
                        swatch(theme)
                            .frame(width: 28, height: 28)
                            .overlay(Circle().stroke(.primary.opacity(on ? 0.85 : 0), lineWidth: 2).padding(-4))
                            .scaleEffect(on ? 1.12 : 1)
                        Text(theme.name)
                            .font(.system(size: 10, weight: on ? .bold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Farbe \(theme.name)")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    @ViewBuilder
    private func swatch(_ theme: Theme) -> some View {
        if theme == .rainbow {
            TimelineView(.animation(paused: reduceMotion)) { context in
                Circle().fill(Rainbow.angular(context.date.timeIntervalSinceReferenceDate * 0.25))
            }
        } else {
            Circle().fill(theme.swatch)
        }
    }
}
