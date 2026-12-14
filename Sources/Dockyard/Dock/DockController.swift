import AppKit
import SwiftUI
import Combine

/// Borderless, non-activating panel that floats at the Dock's window level on every Space.
final class DockPanel: NSPanel {
    /// Nothing in the bar takes typing. If it could become key, a click on a card or a menu
    /// would keep the keyboard, and ⌘Q would go to Dockyard instead of the app in front.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Tracks UI state shared across the dock (a mini window is open or an item is being
/// dragged), so autohide waits.
@MainActor
final class DockUIState: ObservableObject {
    static let shared = DockUIState()
    @Published var popoverOpen = false
    @Published var dragging = false
    /// Below 1 when the bar at full size would be wider than the screen.
    @Published var fitScale: Double = 1
    /// The bar is auto-hidden, or the screens are asleep or locked.
    @Published var barHidden = false
    @Published var screensAway = CGDisplayIsAsleep(CGMainDisplayID()) != 0   // already asleep at launch
    /// The pointer is on the bar, or a mini window is open.
    @Published var pointerNear = false
    var animationsPaused: Bool { barHidden || screensAway }
}

@MainActor
final class DockController {
    private let panel: DockPanel
    private var contentSize = CGSize(width: 600, height: 90)
    /// False until the bar has reported its real size (`contentSize` is a guess until then).
    private var measured = false
    /// Window width: at least the bar's, and wider while the bar animates smaller.
    private var windowWidth: CGFloat = 0
    private var shrinkWork: DispatchWorkItem?
    private var isHidden = false
    private var manuallyHidden = false
    private var lastInside = Date()
    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()

    init() {
        panel = DockPanel(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 90),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)))
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false

        let root = DockRootView { [weak self] size in
            Task { @MainActor in self?.contentSizeChanged(size) }
        }
        let host = FirstClickHost(rootView: root)
        host.sizingOptions = []
        panel.contentView = host
        DockDrag.shared.panel = panel
        CardPopover.shared.dockPanel = panel

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.layout(animated: false) }
        }

        // Stop animating while nobody can see the bar.
        let ws = NSWorkspace.shared.notificationCenter
        for (name, away) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false),
                             (NSWorkspace.sessionDidResignActiveNotification, true), (NSWorkspace.sessionDidBecomeActiveNotification, false)] {
            ws.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in DockUIState.shared.screensAway = away }
            }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in
            Task { @MainActor in DockUIState.shared.screensAway = true }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { _ in
            Task { @MainActor in DockUIState.shared.screensAway = false }
        }

        scheduleTimer(0.1)
        watchEvents()

        // The strip windows stay out of: the screen's full width, from 6 pt above the bar
        // (its top padding is 9 pt) down to the bottom, in Accessibility's top-left coordinates.
        WindowLimiter.shared.reservedArea = { [weak self] in
            guard let self, self.measured, !self.manuallyHidden, !ConfigStore.shared.config.autohide,
                  let sf = self.screen?.frame else { return nil }
            let mainHeight = NSScreen.screens.first?.frame.height ?? sf.height
            let height = self.contentSize.height - 9 + 6
            return CGRect(x: sf.minX, y: mainHeight - sf.minY - height, width: sf.width, height: height)
        }
        ConfigStore.shared.$config
            .map(\.keepWindowsAboveBar)
            .removeDuplicates()
            .dropFirst()
            .sink { on in Task { @MainActor in if on { WindowLimiter.shared.refresh() } } }
            .store(in: &cancellables)

        ConfigStore.shared.$config
            .map(\.autohide)
            .removeDuplicates()
            .dropFirst()   // only real changes: an animation at launch would fight the first sizing
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.isHidden = false
                    self?.layout(animated: true)
                }
            }
            .store(in: &cancellables)
    }

    func show() {
        layout(animated: false)
        panel.orderFrontRegardless()
    }

    /// Debug aid: `Dockyard --snapshot /path/out.png` renders the dock to a PNG.
    func snapshot(to path: String) {
        guard let view = panel.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    func toggleVisible() {
        manuallyHidden.toggle()
        if manuallyHidden { panel.orderOut(nil) } else { show() }
    }

    private var screen: NSScreen? {
        // The first screen is the one with the menu bar, where the Dock normally lives.
        NSScreen.screens.first ?? NSScreen.main
    }

    /// The bar's natural size changed (an app opened, a card was added…). SwiftUI reports
    /// the final size at once, then animates the bar towards it; the bar is centred in the
    /// window, so the window grows straight away and shrinks only after the animation,
    /// and the bar never gets cut off or jumps.
    private func contentSizeChanged(_ size: CGSize) {
        guard size.width > 0, size.height > 0, size != contentSize else { return }
        measured = true
        contentSize = size
        fitToScreen()
        shrinkWork?.cancel()
        if size.width >= windowWidth || size.height != panel.frame.height {
            windowWidth = max(windowWidth, size.width)
            layout(animated: false)
        }
        if size.width < windowWidth {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.windowWidth = self.contentSize.width
                self.layout(animated: false)
            }
            shrinkWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { CardPopover.shared.position() }
    }

    /// Shrinks everything (or grows it back) so the bar fits the screen width. Sizes scale
    /// linearly, so one step usually lands; the 2% dead band stops it from wobbling.
    private func fitToScreen() {
        guard let sf = screen?.frame, !DockUIState.shared.dragging else { return }
        let state = DockUIState.shared
        let room = sf.width - 16
        let wanted = min(1, state.fitScale * room / contentSize.width)
        if abs(wanted - state.fitScale) > 0.02, contentSize.width > room || state.fitScale < 1 {
            state.fitScale = (wanted * 100).rounded(.down) / 100
        }
    }

    private func targetFrame() -> NSRect {
        guard let sf = screen?.frame else { return panel.frame }
        let width = max(windowWidth, contentSize.width).rounded(.up)
        let x = (sf.midX - width / 2).rounded()
        let y = isHidden ? sf.minY - contentSize.height + 1 : sf.minY
        return NSRect(x: x, y: y, width: width, height: contentSize.height)
    }

    private func layout(animated: Bool) {
        let frame = targetFrame()
        panel.ignoresMouseEvents = isHidden
        if DockUIState.shared.barHidden != isHidden { DockUIState.shared.barHidden = isHidden }
        // Always go through the animator: a zero-length change replaces one still running,
        // where a plain setFrame would be undone when that animation finishes.
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = animated ? 0.18 : 0
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = isHidden ? 0 : 1
        }
    }

    /// The bar's area on screen (the window can be wider while the bar shrinks).
    private var barFrame: NSRect {
        let f = panel.frame
        return NSRect(x: f.midX - contentSize.width / 2, y: f.minY, width: contentSize.width, height: f.height)
    }

    private func tickPointer() {
        CardPopover.shared.watchPointer()
        let state = DockUIState.shared
        let near = !isHidden && (barFrame.insetBy(dx: -8, dy: -8).contains(NSEvent.mouseLocation) || state.popoverOpen || state.dragging)
        if near != state.pointerNear { state.pointerNear = near }
    }

    private var covered = false
    private var lastCoverCheck = Date.distantPast

    /// True when the frontmost app has a window over the bar's spot, like a full-screen or
    /// maximised window. Window bounds don't need Screen Recording permission.
    private func activeWindowCoversBar() -> Bool {
        guard let sf = screen?.frame, let front = AppsModel.shared.front,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        // Window bounds are top-left based, measured from the top of the main screen.
        let mainHeight = NSScreen.screens.first?.frame.height ?? sf.height
        let bar = barFrame
        let spot = CGRect(x: bar.minX, y: mainHeight - (sf.minY + contentSize.height), width: bar.width, height: contentSize.height)
        for w in list {
            guard (w[kCGWindowOwnerPID as String] as? Int32) == front.processIdentifier,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  r.width > 200, r.height > 200 else { continue }
            if r.intersects(spot.insetBy(dx: 0, dy: 4)) { return true }
        }
        return false
    }

    // MARK: Events instead of polling

    private var mouseMonitors: [Any] = []
    private var lastMouseTick = Date.distantPast
    private var coverCheckPending = false

    /// The pointer's moves, app and Space switches and mouse-ups drive the bar: a hidden bar
    /// learns the pointer reached the screen edge from the move itself, and the costly "is a
    /// window over the bar?" check runs when a window may have changed (an app came to the
    /// front, a Space changed, a window was dragged, resized or zoomed) rather than several
    /// times a second. Watching the pointer's moves needs no permission; when it stays
    /// still, nothing runs.
    private func watchEvents() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp]
        let handle: (NSEvent) -> Void = { [weak self] event in
            let up = event.type == .leftMouseUp
            Task { @MainActor in self?.mouseEvent(isUp: up) }
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handle) { mouseMonitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { handle($0); return $0 }) { mouseMonitors.append(m) }

        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.checkCoverSoon(after: 0.25) }
            }
        }
    }

    /// At most 30 times a second while the pointer moves.
    private func mouseEvent(isUp: Bool) {
        if isUp { checkCoverSoon(after: 0.3) }
        guard Date().timeIntervalSince(lastMouseTick) >= 1.0 / 30 else { return }
        lastMouseTick = Date()
        tickAutohide()
    }

    /// Re-checks whether a window covers the bar a moment after something changed (an app
    /// switch, the end of a window drag), once even if several things change at once.
    private func checkCoverSoon(after delay: TimeInterval) {
        guard ConfigStore.shared.config.hideWhenCovered, !coverCheckPending else { return }
        coverCheckPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.coverCheckPending = false
                self.lastCoverCheck = .distantPast
                self.tickAutohide()
            }
        }
    }

    /// 10 times a second only while something needs a quick, time-based answer (a mini window
    /// open, a drag, or the shown bar counting down before it auto-hides); otherwise once a
    /// second, as a safety net: the pointer and window changes arrive as events.
    private func scheduleTimer(_ interval: TimeInterval) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickAutohide() }
        }
        timer?.tolerance = interval * 0.2
    }

    private var needsQuickTimer: Bool {
        let state = DockUIState.shared
        return state.popoverOpen || state.dragging || (!isHidden && ConfigStore.shared.config.autohide)
    }

    private func tickAutohide() {
        defer {
            let want: TimeInterval = needsQuickTimer ? 0.1 : 1
            if timer?.timeInterval != want { scheduleTimer(want) }
        }
        tickPointer()
        guard !manuallyHidden else { return }
        let config = ConfigStore.shared.config
        // Windows changing arrive as events (checkCoverSoon); this only catches what they
        // miss, like a window resized from the keyboard.
        if config.hideWhenCovered, Date().timeIntervalSince(lastCoverCheck) > 2 {
            lastCoverCheck = Date()
            covered = activeWindowCoversBar()
        }
        guard config.autohide || (config.hideWhenCovered && covered) else {
            if isHidden { isHidden = false; layout(animated: true) }
            return
        }
        guard let sf = screen?.frame else { return }
        let mouse = NSEvent.mouseLocation

        if isHidden {
            let nearEdge = mouse.y <= sf.minY + 2 && mouse.x >= sf.minX && mouse.x <= sf.maxX
            if nearEdge {
                isHidden = false
                lastInside = Date()
                layout(animated: true)
            }
        } else {
            let inside = barFrame.insetBy(dx: -8, dy: -8).contains(mouse)
                || DockUIState.shared.popoverOpen || DockUIState.shared.dragging
            if inside {
                lastInside = Date()
            } else if Date().timeIntervalSince(lastInside) > 0.7 {
                isHidden = true
                layout(animated: true)
            }
        }
    }
}
