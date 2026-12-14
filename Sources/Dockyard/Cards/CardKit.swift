// Shared pieces for every card: the look, the mini window layout, helpers.
import AppKit
import SwiftUI

// MARK: - Look

/// Frames at a fixed rate from a plain timer. `.animation(minimumInterval:)` still wakes
/// the app on every screen refresh, which cost ~6% CPU for a 5 fps sky; this wakes only
/// when a frame is due. Paused, it draws once and stops.
struct FrameSchedule: TimelineSchedule {
    let fps: Double
    let paused: Bool

    func entries(from start: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        if paused { return AnyIterator([start].makeIterator()) }
        let step = 1 / max(1, fps)
        var next = start
        return AnyIterator {
            defer { next += step }
            return next
        }
    }
}

private struct AnimationsPausedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while nobody can see the bar (hidden, screen asleep or locked): the sky and
    /// scrolling titles stop drawing.
    var cardAnimationsPaused: Bool {
        get { self[AnimationsPausedKey.self] }
        set { self[AnimationsPausedKey.self] = newValue }
    }

    /// True while the pointer is on the bar or a mini window is open: the sky and the music
    /// bars move and long titles scroll. Otherwise they rest, to save battery.
    /// Defaults to true, so the mini window (outside the bar) is always lively.
    var cardsLively: Bool {
        get { self[LivelyKey.self] }
        set { self[LivelyKey.self] = newValue }
    }
}

private struct LivelyKey: EnvironmentKey {
    static let defaultValue = true
}

/// Colours and proportions of the card bar, taken from the reference design:
/// a near-black bar holding rounded dark-grey cards.
enum CardStyle {
    /// Light cards are a soft grey, a step darker than the light bar, so they read as tiles
    /// on it rather than melting into it.
    static let cardFill = LinearGradient(colors: [Color.adaptive(dark: 0.165, light: 0.925), Color.adaptive(dark: 0.13, light: 0.885)],
                                         startPoint: .top, endPoint: .bottom)
    static let stroke = Color.adaptive(dark: NSColor(white: 1, alpha: 0.07), light: NSColor(white: 0, alpha: 0.08))
    /// Labels and quiet numbers. Darker on light cards: the same see-through grey that
    /// reads on dark grey washes out on white.
    static let secondary = Color.adaptive(dark: NSColor(white: 1, alpha: 0.5), light: NSColor(white: 0, alpha: 0.58))
    /// Empty squares in the graphs and boards.
    static let emptyCell = Color.adaptive(dark: NSColor(white: 1, alpha: 0.09), light: NSColor(white: 0, alpha: 0.11))
    static let green = Color(red: 0.19, green: 0.82, blue: 0.35)
    static func radius(_ h: CGFloat) -> CGFloat { (h * 0.22).rounded() }
    /// A font size that scales with the card but never gets too small to read.
    static func text(_ h: CGFloat, _ k: CGFloat, min m: CGFloat = 9) -> CGFloat { max(m, (h * k).rounded()) }
}

/// The rounded card every widget sits on.
struct CardBackground: View {
    let h: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius: CardStyle.radius(h), style: .continuous)
            .fill(CardStyle.cardFill)
            .overlay(RoundedRectangle(cornerRadius: CardStyle.radius(h), style: .continuous).strokeBorder(CardStyle.stroke, lineWidth: 1))
    }
}

/// The mini window's frosted background.
struct Frosted: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        // Takes the app's appearance (Settings → General → Theme), like the text on it.
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

/// Standard layout for a mini window: title row, then content.
struct DetailCard<Content: View>: View {
    let title: String
    var action: (label: String, run: () -> Void)?
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.system(size: 13, weight: .bold)).foregroundStyle(.secondary)
                Spacer()
                if let action {
                    Button(action.label, action: action.run).buttonStyle(.link).font(.system(size: 12))
                }
            }
            content
        }
        .padding(16)
        .frame(width: 300, alignment: .leading)
            }
}

struct Marquee: View {
    let text: String
    let font: Font
    let color: Color
    @State private var textWidth: CGFloat = 0
    @Environment(\.cardAnimationsPaused) private var paused
    @Environment(\.cardsLively) private var lively

    var body: some View {
        Text(text).font(font).lineLimit(1).opacity(0)       // sets the height; width comes from the parent
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                GeometryReader { g in
                    let overflow = max(0, textWidth - g.size.width)
                    if overflow > 0 {
                        // 30 fps is smooth enough for scrolling text, at a fraction of the CPU of display rate.
                        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: paused || !lively)) { ctx in
                            label.offset(x: -Self.offset(overflow, ctx.date.timeIntervalSinceReferenceDate))
                        }
                        .frame(width: g.size.width, height: g.size.height, alignment: .leading)
                        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.06),
                                                     .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                                             startPoint: .leading, endPoint: .trailing))
                    } else {
                        label
                    }
                }
            }
            .clipped()
    }

    private var label: some View {
        Text(text).font(font).foregroundStyle(color).lineLimit(1).fixedSize()
            .background(GeometryReader { t in
                Color.clear.onAppear { textWidth = t.size.width }
                    .onChange(of: t.size.width) { _, w in textWidth = w }
            })
    }

    /// Pause at the start, glide to the end at 25 pt/s, pause, glide back.
    static func offset(_ overflow: CGFloat, _ t: TimeInterval) -> CGFloat {
        let pause = 2.0, glide = Double(overflow) / 25
        let phase = t.truncatingRemainder(dividingBy: 2 * (pause + glide))
        switch phase {
        case ..<pause: return 0
        case ..<(pause + glide): return overflow * CGFloat((phase - pause) / glide)
        case ..<(2 * pause + glide): return overflow
        default: return overflow * CGFloat(1 - (phase - 2 * pause - glide) / glide)
        }
    }
}


// MARK: - Helpers

enum Apps {
    @MainActor static func open(_ bundleID: String) {
        if bundleID == FinderWindow.bundleID, FinderWindow.openHere() { return }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    static func open(url: String) {
        if let u = URL(string: url) { NSWorkspace.shared.open(u) }
    }

    @MainActor private static var icons: [String: NSImage] = [:]

    @MainActor static func icon(_ bundleID: String) -> NSImage? {
        if let cached = icons[bundleID] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        icons[bundleID] = image
        return image
    }

    static func name(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}

extension Int {
    /// 7_384 s → "2h 3m"
    var durationText: String {
        if self < 60 { return "<1m" }
        let h = self / 3600, m = (self % 3600) / 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }
}
