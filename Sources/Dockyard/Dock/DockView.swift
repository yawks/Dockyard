import SwiftUI
import UniformTypeIdentifiers

private struct SizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let n = nextValue()
        if n != .zero { value = n }
    }
}

/// Fills the panel; measures the bar's natural size and reports it so the panel can
/// shrink-wrap around it.
struct DockRootView: View {
    var onSize: (CGSize) -> Void
    @ObservedObject private var ui = DockUIState.shared

    var body: some View {
        DockBar()
            .environment(\.cardAnimationsPaused, ui.animationsPaused)
            .environment(\.cardsLively, ui.pointerNear)
            .fixedSize()
            .padding(.horizontal, 16)
            .padding(.top, 9)
            .padding(.bottom, 4)
            .background(GeometryReader { g in
                Color.clear
                    .preference(key: SizeKey.self, value: g.size)
                    .onAppear { DockDrag.shared.barRect = g.frame(in: .global) }
                    .onChange(of: g.frame(in: .global)) { _, r in DockDrag.shared.barRect = r }
            })
            .onPreferenceChange(SizeKey.self) { onSize($0) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}

/// A dark rounded bar: pinned apps, running apps, a thin separator, then the cards.
struct DockBar: View {
    @ObservedObject private var store = ConfigStore.shared
    @ObservedObject private var apps = AppsModel.shared
    @ObservedObject private var drag = DockDrag.shared
    @ObservedObject private var ui = DockUIState.shared

    var body: some View {
        let config = store.config
        let h = (config.cardHeight * ui.fitScale).rounded()
        let gap = (h * 0.1).rounded()
        // Below the icons is where the running dots go.
        let vpad = max(6, (h * 0.16).rounded())
        let pinned = apps.pinnedApps(config.pinnedApps).filter { !apps.coveredByCard($0.id) }
        let extraRunning = config.showRunningApps ? apps.unpinnedApps(config.pinnedApps) : []
        let cards = config.widgets.filter(\.enabled).map(\.kind)

        let appIDs = drag.arranged(pinned.map { DockItemID.app($0.id) })
        let cardIDs = drag.arranged(cards.map { DockItemID.card($0) })

        HStack(alignment: .center, spacing: 0) {
            if Sandbox.isOn {
                Text("SANDBOX")
                    .font(.system(size: 9, weight: .heavy))
                    .rotationEffect(.degrees(-90))
                    .fixedSize()
                    .frame(width: 14)
                    .foregroundStyle(.orange)
                    .padding(.trailing, gap / 2)
                    .help("Dockyard Sandbox: isolated data, no system changes")
            }
            ForEach(appIDs, id: \.self) { id in
                if case .app(let bundleID) = id, let app = pinned.first(where: { $0.id == bundleID }) {
                    slot(id, gap: gap) { AppIconView(app: app, pinned: true) }
                }
            }
            if !extraRunning.isEmpty {
                DockDivider(h: h).padding(.horizontal, gap / 2)
                    .transition(.opacity)
                ForEach(extraRunning) { app in
                    AppIconView(app: app, pinned: false).padding(.horizontal, gap / 2)
                        .transition(.scale(scale: 0.2, anchor: .bottom).combined(with: .opacity))
                }
            }
            if !cards.isEmpty {
                DockDivider(h: h).padding(.horizontal, gap / 2)
                ForEach(cardIDs, id: \.self) { id in
                    if case .card(let kind) = id {
                        slot(id, gap: gap) { CardTile(kind: kind, h: h) }
                    }
                }
            }
        }
        .padding(.horizontal, gap / 2)
        .padding(.horizontal, gap)
        .padding(.vertical, vpad)
        .background(BarBackground(radius: CardStyle.radius(h) + vpad))
        .onPreferenceChange(ItemFramesKey.self) { DockDrag.shared.frames = $0 }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: config.widgets)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: config.pinnedApps)
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: config.showRunningApps)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in AppsModel.shared.pin(appAt: url) }
                }
            }
            return true
        }
        .contextMenu { barMenu }
    }

    /// An item with its share of the gap on each side. While it's dragged off the bar
    /// the slot closes up (it stays in the view tree so the drag keeps going).
    @ViewBuilder
    private func slot<Content: View>(_ id: DockItemID, gap: CGFloat, @ViewBuilder _ content: () -> Content) -> some View {
        let collapsed = drag.isCollapsed(id)
        content()
            .padding(.horizontal, collapsed ? 0 : gap / 2)
            .frame(width: collapsed ? 0 : nil)
            // Clip only a closed slot: the running dot, hover growth and launch bounce
            // all reach outside the icon's frame.
            .clipShape(Rectangle().inset(by: collapsed ? 0 : -40))
    }

    @ViewBuilder
    private var barMenu: some View {
        let off = store.config.widgets.filter { !$0.enabled }
        if !off.isEmpty {
            Menu("Add Widget") {
                ForEach(off) { w in
                    Button { DockActions.addCard(w.kind) } label: { Label(w.kind.title, systemImage: w.kind.symbol) }
                }
            }
        }
        Toggle("Show Running Apps", isOn: $store.config.showRunningApps)
        Menu("Icon Colour for All Apps") {
            IconColorChoices(current: store.config.iconColor) { AppsModel.shared.setColorForAll($0 ?? "") }
        }
        Divider()
        Button("Dockyard Settings…") { SettingsWindowController.shared.show() }
    }
}

/// Near-black glass, like the reference bar.
struct BarBackground: View {
    let radius: CGFloat
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape
            .fill(.ultraThinMaterial)
            .overlay(shape.fill(Color.adaptive(dark: NSColor(white: 0.04, alpha: 0.78), light: NSColor(white: 0.97, alpha: 0.72))))
            .overlay(shape.strokeBorder(Color.adaptive(dark: NSColor(white: 1, alpha: 0.1), light: NSColor(white: 0, alpha: 0.1)), lineWidth: 1))
            // Small enough to fade out inside the window's 9 pt margin: a bigger shadow gets
            // cut off at the window's edge and shows as a grey band over light windows.
            .shadow(color: .black.opacity(0.3), radius: 4, y: 1)
    }
}

/// The thin line between apps and cards, like Apple's Dock separator.
struct DockDivider: View {
    let h: CGFloat
    var body: some View {
        Capsule().fill(Color.ink.opacity(0.18)).frame(width: 1, height: h * 0.62)
    }
}

/// A card in the bar: hover or click for its mini window, drag to move or remove.
struct CardTile: View {
    let kind: WidgetKind
    let h: CGFloat
    @State private var hovering = false
    @State private var sheen: CGFloat = -1

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CardStyle.radius(h), style: .continuous)
        CardFace(kind: kind, h: h)
            .overlay(shape.strokeBorder(Color.ink.opacity(hovering ? 0.16 : 0), lineWidth: 1))
            // A soft light sweeps across the card when the pointer arrives.
            .overlay {
                GeometryReader { g in
                    LinearGradient(colors: [.clear, .white.opacity(0.14), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: max(h, g.size.width * 0.35), height: g.size.height * 2)
                        .rotationEffect(.degrees(18))
                        .offset(x: sheen * (g.size.width + h), y: -g.size.height / 2)
                }
                .clipShape(shape)
                .allowsHitTesting(false)
            }
            .brightness(hovering ? 0.03 : 0)
            .animation(.easeOut(duration: 0.15), value: hovering)
            .contentShape(RoundedRectangle(cornerRadius: CardStyle.radius(h), style: .continuous))
            .onHover { inside in
                hovering = inside
                CardPopover.shared.hover(kind, inside)
                if inside {
                    sheen = -1
                    withAnimation(.easeOut(duration: 0.75)) { sheen = 1.2 }
                }
            }
            .onTapGesture { CardPopover.shared.click(kind) }
            .dockItem(.card(kind)) { AnyView(CardFace(kind: kind, h: h)) }
            .contextMenu {
                Text(kind.title)
                Divider()
                // The card replaces Spotify's icon while it's open, so it has the icon's basics.
                if kind == .nowplaying {
                    Button("Open Spotify") { Apps.open(NowPlaying.bundleID) }
                    if AppsModel.shared.runningIDs.contains(NowPlaying.bundleID) {
                        Button("Quit Spotify") {
                            NSRunningApplication.runningApplications(withBundleIdentifier: NowPlaying.bundleID).forEach { $0.terminate() }
                        }
                    }
                    Divider()
                }
                Button("Refresh") { Cards.shared.refresh(kind) }
                Button("Widget Settings…") { SettingsWindowController.shared.show(tab: settingsTab) }
                Divider()
                Button("Remove from Dock") { DockActions.removeCard(kind) }
            }
            .help(kind.title)
    }

    private var settingsTab: SettingsTab {
        switch kind {
        case .github, .habits, .jira, .youtrack: .accounts
        case .weather: .weather
        default: .widgets
        }
    }
}
