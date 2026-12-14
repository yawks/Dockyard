// Light, dark, or following macOS. The choice sets the app's appearance, so every
// Dockyard window (bar, mini windows, settings) follows it, and colours built with
// `Color.adaptive` / `Color.ink` resolve for whichever appearance they're drawn in.
import AppKit
import Combine
import SwiftUI

enum ThemeChoice: String, Codable, CaseIterable, Identifiable {
    case system, dark, light
    var id: String { rawValue }
    var name: String {
        switch self { case .system: "System"; case .dark: "Dark"; case .light: "Light" }
    }
}

@MainActor
enum Theme {
    private static var watch: AnyCancellable?

    /// Applies the setting now and whenever it changes.
    static func start() {
        watch = ConfigStore.shared.$config
            .map(\.theme)
            .removeDuplicates()
            .sink { apply($0) }
    }

    private static func apply(_ choice: ThemeChoice) {
        switch choice {
        case .system: NSApp.appearance = nil          // follows macOS, light and dark as it switches
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        }
    }
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}

extension Color {
    /// One colour for dark appearances, another for light ones.
    static func adaptive(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.isDark ? dark : light })
    }

    /// A grey for each appearance (0 black … 1 white).
    static func adaptive(dark: CGFloat, light: CGFloat) -> Color {
        adaptive(dark: NSColor(white: dark, alpha: 1), light: NSColor(white: light, alpha: 1))
    }

    /// The text colour on cards and mini windows: white on dark, near-black on light.
    /// Fainter shades are `ink.opacity(…)`.
    static let ink = adaptive(dark: .white, light: NSColor(white: 0.08, alpha: 1))
    /// The opposite of `ink`, for a symbol on an ink-filled shape.
    static let paper = adaptive(dark: .black, light: .white)
}
