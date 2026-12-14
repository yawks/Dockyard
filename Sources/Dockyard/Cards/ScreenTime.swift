// Screen time for today, by app.
//
// macOS has no public API for its own Screen Time numbers, so Dockyard keeps its
// own: every 5 s while you're active (input in the last 2 minutes, screen unlocked) it
// adds the time to the frontmost app. Totals are saved per day in
// ~/Library/Application Support/Dockyard/ScreenTime/screentime-YYYY-MM-DD.json, so they
// survive restarts, but time while Dockyard isn't running isn't counted.
import AppKit
import SwiftUI

@MainActor
final class ScreenTime: ObservableObject {
    /// Bundle ID → seconds today, as shown. Published once a minute at most: the card shows
    /// minutes, and every update redraws (and animates) the ring, so publishing on each
    /// 5-second tick kept the bar busy for nothing.
    @Published var seconds: [String: Int] = [:]
    /// The running count, updated every tick; `seconds` follows it when a minute is reached.
    private var live: [String: Int] = [:]
    private var day = ScreenTime.dayKey()
    private var lastTick = Date()
    private var lastSave = Date.distantPast

    var total: Int { seconds.values.reduce(0, +) }
    var top: [(id: String, seconds: Int)] { seconds.sorted { $0.value > $1.value }.map { ($0.key, $0.value) } }

    init() {
        live = Self.load(day)
        seconds = live
    }

    /// Shows the latest count now (for the mini window, which lists every app).
    func publish() {
        if seconds != live { seconds = live }
    }

    func tick() {
        let now = Date()
        let elapsed = Int(now.timeIntervalSince(lastTick).rounded())
        guard elapsed >= 5 else { return }
        lastTick = now

        if Self.dayKey() != day {   // midnight: start a new day
            save()
            day = Self.dayKey()
            live = [:]
            seconds = [:]
        }
        let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
        let locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
        // Only real apps: background agents (permission prompts, menu-bar helpers) don't count.
        if idle < 120, !locked, let front = AppsModel.shared.front, front.activationPolicy == .regular,
           let app = front.bundleIdentifier {
            live[app, default: 0] += min(elapsed, 30)
            // Publish when the total crosses a minute, which is what the card shows.
            if live.values.reduce(0, +) / 60 != seconds.values.reduce(0, +) / 60 { seconds = live }
        }
        if now.timeIntervalSince(lastSave) >= 60 { save() }
    }

    private static func dayKey() -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: Date())
    }

    private static func url(_ day: String) -> URL {
        let dir = Sandbox.dataDirectory.appendingPathComponent("ScreenTime")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("screentime-\(day).json")
    }

    private static func load(_ day: String) -> [String: Int] {
        guard let data = try? Data(contentsOf: url(day)) else { return [:] }
        return (try? JSONDecoder().decode([String: Int].self, from: data)) ?? [:]
    }

    func save() {
        guard !Demo.isOn else { return }
        lastSave = Date()
        if let data = try? JSONEncoder().encode(live) { try? data.write(to: Self.url(day), options: .atomic) }
    }

    static let palette: [Color] = [.blue, .purple, .pink, .orange, .teal, .gray]

    /// The top five apps' seconds, then everything else in one part.
    static func parts(_ top: [(id: String, seconds: Int)]) -> [Int] {
        let head = top.prefix(5).map(\.seconds)
        let rest = top.dropFirst(5).reduce(0) { $0 + $1.seconds }
        return rest > 0 ? head + [rest] : head
    }
}

/// One bar split into the top apps' shares.
struct UsageBar: View {
    let parts: [Int]
    var body: some View {
        GeometryReader { g in
            let total = max(1, parts.reduce(0, +))
            HStack(spacing: 1) {
                ForEach(Array(parts.enumerated()), id: \.offset) { i, v in
                    Rectangle().fill(ScreenTime.palette[min(i, ScreenTime.palette.count - 1)])
                        .frame(width: max(1, g.size.width * CGFloat(v) / CGFloat(total) - 1))
                }
            }
            .clipShape(Capsule())
        }
    }
}

struct ScreenTimeDetail: View {
    @ObservedObject var st: ScreenTime
    var body: some View {
        let top = st.top
        DetailCard(title: "Battery") {
            BatterySection(battery: Battery.shared)
            Divider().opacity(0.5)
            Text("Screen Time · Today").font(.system(size: 13, weight: .bold)).foregroundStyle(.secondary)
            Text(st.total.durationText).font(.system(size: 30, weight: .bold, design: .rounded))
            UsageBar(parts: ScreenTime.parts(top)).frame(height: 7)
            VStack(spacing: 7) {
                ForEach(Array(top.prefix(6).enumerated()), id: \.offset) { i, app in
                    HStack(spacing: 8) {
                        Circle().fill(ScreenTime.palette[min(i, 5)]).frame(width: 7, height: 7)
                        if let icon = Apps.icon(app.id) { Image(nsImage: icon).resizable().frame(width: 18, height: 18) }
                        Text(Apps.name(app.id)).font(.system(size: 12)).lineLimit(1)
                        Spacer()
                        Text(app.seconds.durationText).font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            Text("Counted by Dockyard while it runs (macOS doesn't share its own Screen Time).")
                .font(.system(size: 10)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { st.publish() }   // every app's latest minutes
    }
}

/// Level, what's next, and the battery's condition, in the Screen Time mini window.
private struct BatterySection: View {
    @ObservedObject var battery: Battery
    @State private var health = Battery.health()

    var body: some View {
        if battery.present {
            HStack(spacing: 14) {
                BatteryGlyph(level: battery.level, color: battery.color, plugged: battery.pluggedIn)
                    .frame(width: 70, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(battery.percentText).font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
                        .contentTransition(.numericText(value: battery.level))
                    Text(battery.statusText).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            if battery.low {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(battery.color)
                    Text(battery.lowPowerMode ? "Low battery. Plug in soon." : "Low battery. Plug in, or turn on Low Power Mode.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(battery.color.opacity(0.18)))
            }
            VStack(spacing: 6) {
                row("Power source", battery.pluggedIn ? "Power adapter" : "Battery")
                if let p = health.percent { row("Maximum capacity", "\(p)%") }
                if let c = health.cycles { row("Cycle count", "\(c)") }
                row("Low Power Mode", battery.lowPowerMode ? "On" : "Off")
            }
        } else {
            Text("This Mac runs on a power adapter.").font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.system(size: 12))
    }
}
