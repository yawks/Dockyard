// The mini window above a card: it opens when the pointer rests on a card and closes
// when it leaves (unless it moves into the mini window). A click on a card keeps it
// open until you click the card again or anywhere else.
import AppKit
import SwiftUI

@MainActor
final class CardPopover {
    static let shared = CardPopover()

    weak var dockPanel: NSPanel?
    private(set) var kind: WidgetKind?
    private var pinned = false
    private var overCard: WidgetKind?
    private var overWindow = false
    private var pending: DispatchWorkItem?
    private var lastNear = Date()
    private var openedAt = Date()
    private var clickMonitor: Any?
    /// True while the "Add a task" box is open: the mini window then takes the keyboard.
    private(set) var editing = false

    private let panel: KeyPanel = {
        let p = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 3)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        // Its appearance is the app's (Settings → General → Theme).
        return p
    }()

    // MARK: Events from cards

    func hover(_ kind: WidgetKind, _ inside: Bool) {
        if inside { overCard = kind } else if overCard == kind { overCard = nil }
        guard !DockUIState.shared.dragging else { return }
        if inside {
            // Don't pop up under a pointer that's just resting there while you type.
            if self.kind != kind, !pinned, !Self.typing { schedule(0.35) { if !Self.typing { $0.show(kind) } } }
            else { pending?.cancel() }
        } else {
            schedule(0.3) { $0.hideIfLeft() }
        }
    }

    func click(_ kind: WidgetKind) {
        if self.kind == kind, pinned { hide(force: true); return }
        show(kind)
        pinned = true
    }

    // MARK: Show / hide

    private func schedule(_ delay: Double, _ work: @escaping @MainActor (CardPopover) -> Void) {
        pending?.cancel()
        let item = DispatchWorkItem { Task { @MainActor in work(CardPopover.shared) } }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func hideIfLeft() {
        if overCard == nil, !overWindow, !pinned { hide(force: true) }
    }

    private func show(_ kind: WidgetKind) {
        pending?.cancel()
        pinned = false
        let content = CardDetail(kind: kind)
            .background(Frosted().overlay(Color.adaptive(dark: NSColor(white: 0.05, alpha: 0.6), light: NSColor(white: 1, alpha: 0.45))))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.ink.opacity(0.12), lineWidth: 1))
            .onHover { inside in
                Task { @MainActor in
                    let p = CardPopover.shared
                    p.overWindow = inside
                    if !inside { p.schedule(0.3) { $0.hideIfLeft() } }
                }
            }
        let host = FirstClickHost(rootView: AnyView(content))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        self.kind = kind
        openedAt = Date()
        lastNear = openedAt
        position()
        panel.orderFrontRegardless()
        DockUIState.shared.popoverOpen = true

        if clickMonitor == nil {
            // A click in another app closes the mini window.
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in
                Task { @MainActor in CardPopover.shared.hide(force: true) }
            }
        }
    }

    /// Centres the mini window above its card, kept on screen. Called again when the bar moves.
    func position() {
        guard let kind, let dock = dockPanel, let host = panel.contentView,
              let card = DockDrag.shared.frames[.card(kind)] else { return }
        let size = host.fittingSize
        let screen = dock.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let midX = dock.frame.minX + card.midX
        let x = min(max(midX - size.width / 2, screen.minX + 8), screen.maxX - size.width - 8)
        let cardTop = dock.frame.maxY - card.minY
        // Tall mini windows (a year of habits) slide down over the bar rather than under the menu bar.
        let y = min(cardTop + 12, screen.maxY - size.height - 8)
        panel.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height), display: true)
    }

    /// Seconds since any key was pressed anywhere. Reading the idle time needs no
    /// permission, unlike watching the keys themselves. macOS updates it up to a second
    /// late and in half-second steps, so it can't be expected to get close to 0.
    private static var sinceLastKey: Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
    }

    private static var typing: Bool { sinceLastKey < 1.5 }

    /// Safety net, run by the dock's 0.1 s timer: hover events can go missing (for example
    /// when Apple's Dock window sits over the bar), so an unpinned mini window also closes
    /// once the pointer has been off both the card and the mini window for 0.4 s.
    func watchPointer() {
        // Typing closes the mini window (pinned ones too), so it never sits over your text.
        // "Since it opened" rather than "just now", because the idle time lags.
        // Not while the "Add a task" box is open: that typing is meant for the mini window.
        if kind != nil, !editing, Self.sinceLastKey < Date().timeIntervalSince(openedAt) { hide(force: true); return }
        // Content that loads after opening (habits, battery health, reminders) can grow the
        // mini window; follow it so nothing gets clipped.
        if kind != nil, let host = panel.contentView {
            let fit = host.fittingSize, now = panel.frame.size
            if abs(fit.width - now.width) > 0.5 || abs(fit.height - now.height) > 0.5 { position() }
        }
        guard let kind, !pinned, let dock = dockPanel else { return }
        let m = NSEvent.mouseLocation
        var near = panel.frame.insetBy(dx: -6, dy: -6).contains(m)
        if let card = DockDrag.shared.frames[.card(kind)] {
            let rect = CGRect(x: dock.frame.minX + card.minX, y: dock.frame.maxY - card.maxY, width: card.width, height: card.height)
            // Include the gap between the card and the mini window.
            near = near || rect.union(CGRect(x: rect.minX, y: rect.maxY, width: rect.width, height: panel.frame.minY - rect.maxY)).contains(m)
        }
        if near { lastNear = Date() } else if Date().timeIntervalSince(lastNear) > 0.4 { hide(force: true) }
    }

    /// Debug aid: renders the open mini window to a PNG (the frost renders flat).
    func snapshot(to path: String) {
        guard let view = panel.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    // MARK: Typing in the mini window

    /// Lets the mini window take the keyboard, without bringing Dockyard to the front, and
    /// keeps it open until the box closes.
    func beginEditing() {
        guard kind != nil else { return }
        pending?.cancel()
        editing = true
        pinned = true
        panel.allowsKey = true
        // On the next turn, so it also works when the box opens with the mini window.
        DispatchQueue.main.async { [panel] in
            if self.editing, panel.isVisible { panel.makeKeyAndOrderFront(nil) }
        }
    }

    /// Gives the keyboard back to the app you were in. Esc is itself a key press, and the
    /// key idle time lags, so typing doesn't close the mini window for the next 2 s.
    func endEditing() {
        guard editing else { return }
        editing = false
        panel.allowsKey = false
        openedAt = Date().addingTimeInterval(2)
        if panel.isVisible {
            panel.orderOut(nil)          // dropping the key window hands the keyboard back
            panel.orderFrontRegardless()
        }
    }

    func hide(force: Bool = false) {
        pending?.cancel()
        guard kind != nil, force || (!overWindow && overCard == nil) else { return }
        editing = false
        panel.allowsKey = false
        panel.orderOut(nil)
        panel.contentView = nil
        kind = nil
        pinned = false
        overWindow = false
        DockUIState.shared.popoverOpen = false
        if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
    }
}

/// The mini window's panel. It takes the keyboard only while `allowsKey` is set, so ticking a
/// task or a habit never pulls typing away from the app you're in.
final class KeyPanel: NSPanel {
    var allowsKey = false
    override var canBecomeKey: Bool { allowsKey }
}

/// Lets the first click on a button in the mini window work without activating Dockyard first.
final class FirstClickHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
