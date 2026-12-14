// The cards in the bar, drawn after the reference design: big numbers, quiet grey
// labels, rounded dark cards. Each card has a mini window (its *Detail view) that
// opens on hover or click.
import AppKit
import SwiftUI

/// Owns every card's data and ticks only the cards that are in the bar.
@MainActor
final class Cards: ObservableObject {
    static let shared = Cards()

    let nowPlaying = NowPlaying()
    let weather = Weather()
    let github = GitHub()
    let habits = Habits()
    let tasks = TickTickTasks()
    let reminders = RemindersStore()
    let screenTime = ScreenTime()
    let jira = Tickets(source: .jira)
    let youtrack = Tickets(source: .youtrack)
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        if Demo.isOn { Demo.fill(); return }
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Task { @MainActor in Cards.shared.tick() }
        }
    }

    private func tick() {
        let store = ConfigStore.shared
        if store.isEnabled(.nowplaying) { nowPlaying.tick() }
        if store.isEnabled(.weather) { weather.tick() }
        if store.isEnabled(.github) { github.tick() }
        if store.isEnabled(.habits) { habits.tick(); tasks.tick() }
        if store.isEnabled(.reminders) { reminders.tick() }
        if store.isEnabled(.screentime) { screenTime.tick(); Battery.shared.tick() }
        if store.isEnabled(.jira) { jira.tick() }
        if store.isEnabled(.youtrack) { youtrack.tick() }
    }

    /// Re-fetches everything, e.g. after a setting changed.
    func refresh(_ kind: WidgetKind? = nil) {
        guard !Demo.isOn else { return }
        if kind == nil || kind == .weather { weather.refresh() }
        if kind == nil || kind == .github { github.refresh() }
        if kind == nil || kind == .habits { habits.refresh(); tasks.refresh() }
        if kind == nil || kind == .reminders { reminders.refresh() }
        if kind == nil || kind == .nowplaying { nowPlaying.poll() }
        if kind == nil || kind == .jira { jira.refresh() }
        if kind == nil || kind == .youtrack { youtrack.refresh() }
    }
}

/// The card face for a kind, at card height h.
struct CardFace: View {
    let kind: WidgetKind
    let h: CGFloat
    private var cards: Cards { .shared }

    var body: some View {
        Group {
            switch kind {
            case .weather: WeatherCard(w: cards.weather, h: h)
            case .folder: FolderCard(h: h)
            case .habits: HabitsCard(model: cards.habits, tasks: cards.tasks, h: h)
            case .nowplaying: NowPlayingCard(np: cards.nowPlaying, h: h)
            case .github: GitHubCard(gh: cards.github, h: h)
            case .reminders: RemindersCard(r: cards.reminders, h: h)
            case .screentime: ScreenTimeCard(st: cards.screenTime, h: h)
            case .jira: TicketsCard(model: cards.jira, h: h)
            case .youtrack: TicketsCard(model: cards.youtrack, h: h)
            }
        }
        .frame(width: kind.fitsContent ? nil : (h * kind.aspect).rounded(), height: h)
        .background(CardBackground(h: h))
        .clipShape(RoundedRectangle(cornerRadius: CardStyle.radius(h), style: .continuous))
            }
}

/// The mini window for a kind.
struct CardDetail: View {
    let kind: WidgetKind
    private var cards: Cards { .shared }

    var body: some View {
        switch kind {
        case .weather: WeatherDetail(w: cards.weather)
        case .folder: FolderDetail()
        case .habits: HabitsDetail(h: cards.habits, tasks: cards.tasks)
        case .nowplaying: NowPlayingDetail(np: cards.nowPlaying)
        case .github: GitHubDetail(gh: cards.github)
        case .reminders: RemindersDetail(r: cards.reminders)
        case .screentime: ScreenTimeDetail(st: cards.screenTime)
        case .jira: TicketsDetail(model: cards.jira)
        case .youtrack: TicketsDetail(model: cards.youtrack)
        }
    }
}

// MARK: - Weather

/// Cards are as tall as the app icons and grow sideways, so everything sits on one row.

/// Today's temperature over the live sky, then the next three days.
struct WeatherCard: View {
    @ObservedObject var w: Weather
    let h: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            today.frame(width: (h * 1.1).rounded())
            HStack(spacing: 0) {
                ForEach(w.days.dropFirst().prefix(3)) { d in
                    VStack(spacing: 0) {
                        Text(d.date.formatted(.dateTime.weekday(.abbreviated)))
                            .font(.system(size: CardStyle.text(h, 0.2, min: 8.5), weight: .medium)).foregroundStyle(CardStyle.secondary)
                        Image(systemName: d.sky.symbol(isDay: true)).symbolRenderingMode(.multicolor)
                            .font(.system(size: CardStyle.text(h, 0.26, min: 10))).frame(height: h * 0.32)
                        Text("\(Int(d.high.rounded()))°")
                            .font(.system(size: CardStyle.text(h, 0.24, min: 9.5), weight: .semibold)).monospacedDigit().foregroundStyle(Color.ink)
                    }
                    .frame(maxWidth: .infinity)
                }
                if w.days.count < 2 {
                    Text(w.error ?? "Loading…").font(.system(size: CardStyle.text(h, 0.2))).foregroundStyle(CardStyle.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.trailing, h * 0.08)
        }
        .lineLimit(1)
    }

    /// Today's sky as its own little tile, with the temperature on it.
    private var today: some View {
        let inset = (h * 0.09).rounded()
        return ZStack(alignment: .bottomLeading) {
            SkyScene(sky: w.sky, isDay: w.isDay, sunX: 0.7, corner: CardStyle.radius(h) - inset)
            // A faint shade at the bottom keeps the number readable on bright clouds.
            LinearGradient(colors: [.clear, .black.opacity(0.22)], startPoint: .center, endPoint: .bottom)
                .clipShape(RoundedRectangle(cornerRadius: CardStyle.radius(h) - inset, style: .continuous))
            Text(w.temp.map { "\(Int($0.rounded()))°" } ?? "--")
                .font(.system(size: h * 0.4, weight: .semibold)).monospacedDigit()
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
                .padding(.leading, h * 0.1)
                .padding(.bottom, h * 0.06)
        }
        .padding([.leading, .top, .bottom], inset)
        .help("\(w.sky.label)\(w.city.isEmpty ? "" : " in \(w.city)")")
    }
}

// MARK: - App folder

struct FolderCard: View {
    let h: CGFloat
    @ObservedObject private var store = ConfigStore.shared

    var body: some View {
        let apps = Array(Folder.apps.prefix(4))
        let pad = (h * 0.12).rounded(), gap = max(2, (h * 0.06).rounded())
        let cell = (h - 2 * pad - gap) / 2
        LazyVGrid(columns: [GridItem(.fixed(cell), spacing: gap), GridItem(.fixed(cell), spacing: gap)], spacing: gap) {
            ForEach(apps, id: \.self) { id in
                // Plain pictures, so a click anywhere on the card opens the mini window.
                if let icon = Apps.icon(id) {
                    Image(nsImage: icon).resizable().interpolation(.high).frame(width: cell, height: cell)
                }
            }
        }
        .frame(width: h, height: h)
    }
}

// MARK: - Screen time

/// A number in a progress ring.
struct RingCard: View {
    let progress: Double
    let value: String
    let color: Color
    let h: CGFloat

    var body: some View {
        let line = max(2.5, h * 0.08)
        ZStack {
            Circle().stroke(Color.ink.opacity(0.1), lineWidth: line)
            Circle().trim(from: 0, to: min(1, progress))
                .stroke(AngularGradient(colors: [color.opacity(0.55), color], center: .center,
                                        startAngle: .degrees(0), endAngle: .degrees(360 * max(0.05, min(1, progress)))),
                        style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: color.opacity(0.65), radius: line * 0.9)
                .opacity(progress > 0.005 ? 1 : 0)   // no lone dot at zero
                .animation(.easeOut(duration: 0.6), value: progress)
            Text(value).font(.system(size: CardStyle.text(h, 0.24, min: 9), weight: .semibold)).monospacedDigit()
                .foregroundStyle(Color.ink).minimumScaleFactor(0.6).lineLimit(1)
                .padding(.horizontal, line * 1.4)
        }
        .padding(h * 0.12)
    }
}

struct ScreenTimeCard: View {
    @ObservedObject var st: ScreenTime
    @ObservedObject private var store = ConfigStore.shared
    let h: CGFloat
    var body: some View {
        let goal = max(0.25, store.config.screenTimeGoalHours) * 3600
        let total = st.total
        let value = total < 3600 ? "\(total / 60)m" : String(format: "%.1fh", Double(total) / 3600)
        HStack(spacing: 0) {
            RingCard(progress: Double(total) / goal, value: value,
                     color: Double(total) > goal ? .orange : Color(red: 0.25, green: 0.6, blue: 1), h: h)
                .frame(width: h)
            BatteryPart(battery: battery, h: h)
            Spacer(minLength: 0)
        }
        .background(alignment: .trailing) {
            // Low battery: the battery half glows orange (red at 10%) and the card is outlined.
            if battery.low {
                LinearGradient(colors: [.clear, battery.color.opacity(0.28)], startPoint: .leading, endPoint: .trailing)
                    .transition(.opacity)
            }
        }
        .overlay {
            if battery.low {
                RoundedRectangle(cornerRadius: CardStyle.radius(h), style: .continuous)
                    .strokeBorder(battery.color.opacity(0.85), lineWidth: 1.5)
                    .shadow(color: battery.color.opacity(0.6), radius: 4)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.5), value: battery.low)
        .animation(.easeInOut(duration: 0.5), value: battery.critical)
    }
    @ObservedObject private var battery = Battery.shared
}

/// The battery half of the Screen Time card: level, a battery that fills, and what's next.
private struct BatteryPart: View {
    @ObservedObject var battery: Battery
    let h: CGFloat
    var body: some View {
        VStack(alignment: .leading, spacing: h * 0.04) {
            if battery.present {
                HStack(spacing: h * 0.05) {
                    Text(battery.percentText)
                        .font(.system(size: CardStyle.text(h, 0.27, min: 10), weight: .semibold)).monospacedDigit()
                        .foregroundStyle(battery.low ? battery.color : Color.ink)
                        .contentTransition(.numericText(value: battery.level))
                        .animation(.easeOut(duration: 0.4), value: battery.level)
                    if battery.low {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: CardStyle.text(h, 0.2, min: 9), weight: .bold))
                            .foregroundStyle(battery.color)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                BatteryGlyph(level: battery.level, color: battery.color, plugged: battery.pluggedIn)
                    .frame(width: h * 0.62, height: h * 0.25)
                Text(battery.full ? "Charged" : battery.charging ? (battery.minutesLeft.map { Battery.minutes($0) + " to full" } ?? "Charging")
                     : battery.minutesLeft.map { Battery.minutes($0) + " left" } ?? (battery.pluggedIn ? "Plugged in" : "On battery"))
                    .font(.system(size: CardStyle.text(h, 0.17, min: 8), weight: .medium))
                    .foregroundStyle(CardStyle.secondary).lineLimit(1).minimumScaleFactor(0.7)
            } else {
                Image(systemName: "powerplug.fill").font(.system(size: h * 0.3)).foregroundStyle(CardStyle.secondary)
                Text("Power adapter").font(.system(size: CardStyle.text(h, 0.17, min: 8))).foregroundStyle(CardStyle.secondary)
            }
        }
        .padding(.leading, h * 0.02)
        .padding(.trailing, h * 0.14)
    }
}

// MARK: - Contribution cards (GitHub, habits)

/// A big number with a short label, beside a contribution graph.
struct GraphCard<Badge: View>: View {
    let value: String
    let label: String
    var valueColor: Color = .ink
    let days: [GitHub.Day]
    let h: CGFloat
    @ViewBuilder var badge: Badge

    var body: some View {
        HStack(spacing: h * 0.14) {
            VStack(alignment: .leading, spacing: 0) {
                Text(value).font(.system(size: h * 0.4, weight: .semibold)).monospacedDigit().foregroundStyle(valueColor)
                    .minimumScaleFactor(0.6)
                HStack(spacing: 3) {
                    Text(label).foregroundStyle(CardStyle.secondary)
                    badge
                }
                .font(.system(size: CardStyle.text(h, 0.2, min: 8.5), weight: .medium))
            }
            .lineLimit(1)
            .fixedSize()
            Heatmap(days: days)
        }
        .padding(.horizontal, h * 0.16)
        .padding(.vertical, h * 0.14)
    }
}

struct GitHubCard: View {
    @ObservedObject var gh: GitHub
    let h: CGFloat

    var body: some View {
        if let e = gh.error, gh.days.isEmpty {
            NoticeCard(symbol: "square.grid.3x3.fill", text: e, h: h)
        } else {
            GraphCard(value: "\(gh.today)", label: "today", days: gh.days, h: h) {
                if let n = gh.notifications, n > 0 {
                    Label("\(n)", systemImage: "bell.fill").labelStyle(.titleAndIcon).foregroundStyle(.orange)
                } else if gh.streak > 0 {
                    Label("\(gh.streak)", systemImage: "flame.fill").foregroundStyle(CardStyle.green)
                }
            }
        }
    }
}

/// TickTick habits as a contribution graph: how many of your habits you did each day.
struct HabitsCard: View {
    @ObservedObject var model: Habits
    @ObservedObject var tasks: TickTickTasks
    let h: CGFloat

    var body: some View {
        if let e = model.error, model.habits.isEmpty {
            NoticeCard(symbol: "square.grid.3x3.square", text: e.hasPrefix("Connect ") ? String(e.dropFirst(8)) : e, h: h)
        } else if !tasks.doneDays.isEmpty {
            // OpenTodo: what's left today (tasks and today's habits), overdue tasks in red,
            // today's habits under a leaf, and a grid of everything done each day.
            let overdue = tasks.items.filter(\.overdue).count
            let todays = model.todays
            GraphCard(value: "\(tasks.items.count + model.leftToday)", label: "left", days: tasks.doneDays, h: h) {
                if overdue > 0 {
                    TinyBadge(symbol: "exclamationmark.circle.fill", text: "\(overdue)", color: .red)
                }
                if !todays.isEmpty {
                    TinyBadge(symbol: "leaf.fill", text: "\(todays.count - model.leftToday)/\(todays.count)",
                              color: model.leftToday == 0 ? CardStyle.green : CardStyle.secondary)
                } else if overdue == 0, tasks.doneToday > 0 {
                    Label("\(tasks.doneToday)", systemImage: "checkmark").foregroundStyle(CardStyle.green)
                }
            }
        } else {
            GraphCard(value: "\(model.doneCount)/\(model.habits.count)", label: "today", days: model.days, h: h) {
                // Tasks left today (red when some are overdue) take the streak's place: both don't fit.
                if !tasks.items.isEmpty {
                    Label("\(tasks.items.count)", systemImage: "checklist")
                        .foregroundStyle(tasks.items.contains(where: \.overdue) ? Color.red : CardStyle.secondary)
                } else if model.streak > 0 {
                    Label("\(model.streak)", systemImage: "flame.fill").foregroundStyle(CardStyle.green)
                }
            }
        }
    }
}

/// An icon and a number packed tight (a Label leaves a wide gap), for the line under a
/// card's big number where every point counts.
struct TinyBadge: View {
    let symbol: String
    let text: String
    let color: Color
    var body: some View {
        HStack(spacing: 1.5) {
            Image(systemName: symbol).imageScale(.small)
            Text(text).monospacedDigit()
        }
        .foregroundStyle(color)
    }
}

/// A card that has nothing to show yet: an icon and a word or two.
struct NoticeCard: View {
    let symbol: String
    let text: String
    let h: CGFloat
    var body: some View {
        Label(text, systemImage: symbol)
            .font(.system(size: CardStyle.text(h, 0.24, min: 10), weight: .semibold))
            .foregroundStyle(CardStyle.secondary)
            .lineLimit(2)
            .padding(.horizontal, h * 0.16)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Now playing

/// Album art at full height, title and artist over a thin progress line, and play/pause.
/// The card glows with the cover's colour, and little bars bounce while it plays.
struct NowPlayingCard: View {
    @ObservedObject var np: NowPlaying
    let h: CGFloat
    @ObservedObject private var volume = SystemVolume.shared
    /// True for a moment after the volume changes: the progress bar becomes a level meter.
    @State private var showVolume = false
    @State private var hideVolume: DispatchWorkItem?

    var body: some View {
        HStack(spacing: h * 0.18) {
            art
            VStack(alignment: .leading, spacing: 1) {
                let title = np.title.isEmpty ? (np.error ?? (np.running ? "Not Playing" : "Spotify")) : np.title
                Marquee(text: title, font: .system(size: CardStyle.text(h, 0.25, min: 10), weight: .semibold), color: .ink).id(title)
                HStack(spacing: 4) {
                    if np.running && !np.title.isEmpty {
                        EqualizerBars(playing: np.playing, color: NSColor(np.tint ?? CardStyle.green))
                            .frame(width: 9, height: 8)
                    }
                    Marquee(text: np.artist.isEmpty ? (np.running ? "Spotify" : "Press play") : np.artist,
                            font: .system(size: CardStyle.text(h, 0.21, min: 9), weight: .medium), color: CardStyle.secondary).id(np.artist)
                }
                GeometryReader { g in
                    Capsule().fill(Color.ink.opacity(0.15))
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color.ink.opacity(0.85)).frame(width: max(0, g.size.width * np.progress))
                        }
                }
                .frame(height: 2.5)
                .opacity(showVolume ? 0 : 1)
                .overlay(alignment: .leading) {
                    if showVolume { volumeMeter.transition(.opacity.combined(with: .scale(scale: 0.6, anchor: .leading))) }
                }
                .padding(.top, 2)
            }
            playButton
        }
        .padding(.trailing, h * 0.16)
        .background(alignment: .leading) {
            // The cover's colour spills into the card, and glows brighter while the volume moves.
            let tint = np.tint ?? (showVolume ? Color.ink : .clear)
            LinearGradient(colors: [tint.opacity(showVolume ? 0.75 : 0.5), tint.opacity(showVolume ? 0.3 : 0.12), .clear],
                           startPoint: .leading, endPoint: .trailing)
                .animation(.easeInOut(duration: 0.8), value: np.tint)
        }
        .onChange(of: volume.changes) { volumeChanged() }
    }

    /// A speaker and a bar that fills to the new volume, in the cover's colour.
    private var volumeMeter: some View {
        let level = volume.muted ? 0 : CGFloat(volume.level)
        let symbol = level == 0 ? "speaker.slash.fill"
            : level < 0.34 ? "speaker.wave.1.fill" : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        let color = np.tint.map { Color(nsColor: NSColor($0).blended(withFraction: 0.35, of: .white) ?? .white) } ?? Color.ink
        return HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: CardStyle.text(h, 0.17, min: 8), weight: .bold))
                .foregroundStyle(Color.ink)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: CardStyle.text(h, 0.26, min: 12), alignment: .leading)
            GeometryReader { g in
                Capsule().fill(Color.ink.opacity(0.18))
                    .overlay(alignment: .leading) {
                        Capsule().fill(color)
                            .frame(width: max(4, g.size.width * level))
                            .shadow(color: color.opacity(0.9), radius: 4)
                    }
            }
            .frame(height: 4)
        }
        .frame(height: 10)
        .animation(.spring(response: 0.28, dampingFraction: 0.72), value: level)
    }

    private func volumeChanged() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { showVolume = true }
        hideVolume?.cancel()
        let work = DispatchWorkItem { withAnimation(.easeOut(duration: 0.4)) { showVolume = false } }
        hideVolume = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    private var art: some View {
        ZStack {
            SpotifyArt.gradient
            if let image = np.artwork {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else {
                Image(systemName: "music.note").font(.system(size: h * 0.4, weight: .bold)).foregroundStyle(.white)
            }
        }
        .frame(width: h, height: h)
        .clipped()
        .animation(.easeInOut(duration: 0.4), value: np.artwork)
    }

    private var playButton: some View {
        let d = (h * 0.6).rounded()
        return Button { np.playPause() } label: {
            Image(systemName: np.playing ? "pause.fill" : "play.fill")
                .font(.system(size: d * 0.42, weight: .bold))
                .foregroundStyle(Color.paper)
                .frame(width: d, height: d)
                .background(Circle().fill(Color.ink))
                .shadow(color: (np.tint ?? .white).opacity(np.playing ? 0.7 : 0), radius: 6)
                .contentShape(Circle())
        }
        .buttonStyle(PressScale())
        .animation(.easeInOut(duration: 0.3), value: np.playing)
    }
}

/// Buttons on cards shrink a little while pressed.
struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.9 : 1).opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Reminders

/// Today's date, like the Calendar icon, beside what's due.
struct RemindersCard: View {
    @ObservedObject var r: RemindersStore
    let h: CGFloat

    var body: some View {
        HStack(spacing: h * 0.16) {
            TimelineView(.everyMinute) { ctx in
                VStack(spacing: -h * 0.04) {
                    Text(ctx.date.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                        .font(.system(size: CardStyle.text(h, 0.18, min: 8), weight: .bold)).foregroundStyle(Color(red: 1, green: 0.3, blue: 0.27))
                    Text(ctx.date.formatted(.dateTime.day()))
                        .font(.system(size: h * 0.46, weight: .light)).monospacedDigit().foregroundStyle(Color.ink)
                }
                .fixedSize()
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("\(r.items.count)").font(.system(size: CardStyle.text(h, 0.3, min: 11), weight: .semibold)).monospacedDigit()
                        .foregroundStyle(r.items.contains(where: \.overdue) ? Color.red : Color.ink)
                    Text("to do").font(.system(size: CardStyle.text(h, 0.2, min: 8.5), weight: .medium)).foregroundStyle(CardStyle.secondary)
                }
                Group {
                    if let e = r.error {
                        Text(e).foregroundStyle(CardStyle.secondary)
                    } else if let item = r.items.first {
                        HStack(spacing: 4) {
                            Button { r.complete(item) } label: {
                                Circle().strokeBorder(item.color, lineWidth: 1.2).frame(width: 9, height: 9).contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            Text(item.title).foregroundStyle(Color.ink.opacity(0.9))
                        }
                    } else {
                        Label("All done", systemImage: "checkmark.circle.fill").foregroundStyle(CardStyle.green)
                    }
                }
                .font(.system(size: CardStyle.text(h, 0.22, min: 9), weight: .medium))
                .lineLimit(1)
            }
        }
        .padding(.horizontal, h * 0.16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
