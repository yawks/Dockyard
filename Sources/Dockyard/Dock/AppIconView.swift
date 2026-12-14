import SwiftUI

struct AppIconView: View {
    let app: DockApp
    let pinned: Bool

    @ObservedObject private var apps = AppsModel.shared
    @ObservedObject private var store = ConfigStore.shared
    @ObservedObject private var ui = DockUIState.shared
    @State private var hovering = false
    @State private var bounce = false

    var body: some View {
        let size = (store.config.iconSize * ui.fitScale).rounded()
        let isRunning = apps.runningIDs.contains(app.id)

        let icon = Image(nsImage: apps.icon(for: app)).resizable().interpolation(.high)
        icon
            .frame(width: size, height: size)
            .scaleEffect(hovering ? 1.1 : 1, anchor: .bottom)
            .offset(y: bounce ? -12 : 0)
            // The running dot sits under the icon, in the bar's bottom margin.
            .overlay(alignment: .bottom) {
                Circle()
                    .fill(Color.ink.opacity(isRunning ? 0.8 : apps.isLingering(app.id) ? 0.35 : 0))
                    .frame(width: 3.5, height: 3.5)
                    .offset(y: 5)
            }
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: hovering)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .help(app.name)
            .onTapGesture {
                if !isRunning {
                    withAnimation(.easeOut(duration: 0.2)) { bounce = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.5)) { bounce = false }
                    }
                }
                apps.open(app)
            }
            .modifier(PinnedDrag(app: app, pinned: pinned, image: icon, size: size))
            .contextMenu { menu(isRunning: isRunning) }
    }

    @ViewBuilder
    private func menu(isRunning: Bool) -> some View {
        Text(app.name)
        Divider()
        if apps.isPinned(app.id) {
            Button("Move Left") { apps.move(app.id, by: -1) }
            Button("Move Right") { apps.move(app.id, by: 1) }
            Button("Remove from Dock") { apps.unpin(app.id) }
        } else {
            Button("Keep in Dock") { apps.pin(app.id) }
        }
        Button("Show in Finder") { apps.reveal(app) }
        Divider()
        Menu("Icon Colour") {
            let own = store.config.appIconColors[app.id]
            IconColorChoices(current: own ?? "", followsAll: own == nil) { apps.setColor($0, for: app.id) }
            Divider()
            Button("Custom Image…") { apps.chooseIcon(for: app) }
            if apps.hasCustomIcon(app.id) {
                Button("Remove Custom Image") { apps.resetIcon(for: app) }
            }
        }
        if isRunning {
            Divider()
            Button("Hide") { apps.hide(app) }
            Button("Quit") { apps.quit(app) }
        } else if apps.isLingering(app.id) {
            Divider()
            Button("Quit") { apps.quitLingering(app) }
            if apps.askedToQuit.contains(app.id) {
                Button("Force Quit") { apps.quitLingering(app, force: true) }
            }
        }
    }
}

/// Pinned apps can be dragged to a new place, or off the bar to unpin them.
private struct PinnedDrag: ViewModifier {
    let app: DockApp
    let pinned: Bool
    let image: Image
    let size: CGFloat

    func body(content: Content) -> some View {
        if pinned {
            content.dockItem(.app(app.id)) { AnyView(image.frame(width: size, height: size)) }
        } else {
            content
        }
    }
}

/// The colour choices in the icon menus. `pick(nil)` means "same as all apps".
struct IconColorChoices: View {
    let current: String
    /// Show and tick the "Same as All Apps" item (per-app menus only).
    var followsAll: Bool? = nil
    let pick: (String?) -> Void

    var body: some View {
        if let followsAll {
            item("Same as All Apps", on: followsAll) { pick(nil) }
            Divider()
        }
        item("Original", on: followsAll != true && current.isEmpty) { pick("") }
        item("Monochrome", on: followsAll != true && current == "mono") { pick("mono") }
        Divider()
        ForEach(AppsModel.tints, id: \.hex) { t in
            item(t.name, on: followsAll != true && current == t.hex) { pick(t.hex) }
        }
    }

    private func item(_ title: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if on { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}
