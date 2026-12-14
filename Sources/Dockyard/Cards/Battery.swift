// The Mac's battery, for the Screen Time card. Level and charging come from IOKit's
// power-source notifications (no polling); health and cycle count are read from the
// battery's registry entry when the mini window asks.
import IOKit
import IOKit.ps
import SwiftUI

@MainActor
final class Battery: ObservableObject {
    static let shared = Battery()

    /// False on Macs without a battery (iMac, mini, Studio).
    @Published private(set) var present = false
    /// 0...1
    @Published private(set) var level: Double = 0
    @Published private(set) var charging = false
    @Published private(set) var pluggedIn = false
    @Published private(set) var full = false
    /// macOS's estimate in minutes: to empty on battery, to full while charging. Nil while it works it out.
    @Published private(set) var minutesLeft: Int?
    @Published private(set) var lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled

    private var source: CFRunLoopSource?

    private init() {
        read()
        if let s = IOPSNotificationCreateRunLoopSource({ _ in
            MainActor.assumeIsolated { Battery.shared.read() }
        }, nil)?.takeRetainedValue() {
            source = s
            CFRunLoopAddSource(CFRunLoopGetMain(), s, .defaultMode)
        }
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Battery.shared.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled }
        }
    }

    func read() {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            let current = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = Swift.max(1, d[kIOPSMaxCapacityKey] as? Int ?? 100)
            present = true
            level = Double(current) / Double(max)
            charging = d[kIOPSIsChargingKey] as? Bool ?? false
            pluggedIn = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            full = (d[kIOPSIsChargedKey] as? Bool ?? false) || (pluggedIn && !charging && current >= max)
            lastRead = Date()
            let valid = { (m: Int?) -> Int? in m.flatMap { $0 > 0 && $0 < 60 * 24 ? $0 : nil } }
            // 1. macOS's estimate ("Calculating…" for a while after unplugging).
            // 2. The battery's own running average, which is usually ready sooner.
            // 3. Dockyard's forecast from how fast the level has been falling.
            minutesLeft = valid((charging ? d[kIOPSTimeToFullChargeKey] : d[kIOPSTimeToEmptyKey]) as? Int)
                ?? valid(Self.registryMinutes(charging ? ["AvgTimeToFull"] : ["AvgTimeToEmpty", "TimeRemaining"]))
                ?? (charging || pluggedIn ? nil : forecast())
            // Debug aid: `--fake-battery 15` shows the card as if at 15% on battery.
            if let i = CommandLine.arguments.firstIndex(of: "--fake-battery"), i + 1 < CommandLine.arguments.count,
               let pct = Double(CommandLine.arguments[i + 1]) {
                level = pct / 100; pluggedIn = false; charging = false; full = false; minutesLeft = Int(pct * 4)
            }
            if Demo.isOn { present = true; level = 0.82; pluggedIn = false; charging = false; full = false; minutesLeft = 6 * 60 + 12 }
            return
        }
        present = false
    }

    private var lastRead = Date.distantPast
    /// Level samples while on battery, for the forecast.
    private var samples: [(date: Date, level: Double)] = []

    /// Called every second with the cards; re-reads often while there's no estimate yet.
    func tick() {
        guard present else { return }
        if pluggedIn { samples.removeAll() } else if samples.last.map({ Date().timeIntervalSince($0.date) >= 60 }) ?? true {
            samples.append((Date(), level))
            samples.removeAll { Date().timeIntervalSince($0.date) > 30 * 60 }   // the last half hour
        }
        if Date().timeIntervalSince(lastRead) >= (minutesLeft == nil ? 15 : 60) { read() }
    }

    /// Minutes to empty at the rate the level fell over the last few minutes.
    private func forecast() -> Int? {
        guard let first = samples.first, let last = samples.last else { return nil }
        let minutes = last.date.timeIntervalSince(first.date) / 60
        let drop = first.level - last.level
        guard minutes >= 3, drop > 0 else { return nil }
        return Int((last.level / (drop / minutes)).rounded())
    }

    private static func registryMinutes(_ keys: [String]) -> Int? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        for key in keys {
            if let v = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int,
               v > 0, v < 65535 { return v }   // 65535 means "don't know"
        }
        return nil
    }

    /// Battery wear and cycles, from the registry (cheap, read on demand).
    struct Health {
        var percent: Int?
        var cycles: Int?
    }

    static func health() -> Health {
        if Demo.isOn { return Health(percent: 96, cycles: 112) }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return Health() }
        defer { IOObjectRelease(service) }
        func prop(_ key: String) -> Any? {
            IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        var h = Health()
        h.cycles = prop("CycleCount") as? Int
        // Apple silicon keeps the mAh figures inside BatteryData; Intel Macs at the top level.
        let data = prop("BatteryData") as? [String: Any] ?? [:]
        let fullCharge = (prop("AppleRawMaxCapacity") as? Int) ?? (data["FullChargeCapacity"] as? Int) ?? (data["AppleRawMaxCapacity"] as? Int)
        let design = (prop("DesignCapacity") as? Int) ?? (data["DesignCapacity"] as? Int)
        if let fullCharge, let design, design > 0 {
            h.percent = min(100, Int((Double(fullCharge) / Double(design) * 100).rounded()))
        }
        return h
    }

    /// Under 20% and not plugged in: the card gets marked.
    var low: Bool { present && !pluggedIn && level < 0.2 }
    /// 10% or less: the mark turns red.
    var critical: Bool { low && level <= 0.1 }

    static let orange = Color(red: 1, green: 0.62, blue: 0.04)
    static let red = Color(red: 1, green: 0.27, blue: 0.23)

    var color: Color {
        if charging || full { return Color(red: 0.2, green: 0.84, blue: 0.4) }
        if critical { return Self.red }
        if low { return Self.orange }
        if lowPowerMode { return Color(red: 1, green: 0.8, blue: 0) }
        return .ink
    }

    var percentText: String { "\(Int((level * 100).rounded()))%" }

    /// "Charging · 45m to full", "3h 20m left", "Charged", "Not charging".
    var statusText: String {
        if full { return "Charged" }
        if charging { return minutesLeft.map { "\(Self.minutes($0)) to full" } ?? "Charging" }
        if pluggedIn { return "Not charging" }
        return minutesLeft.map { "\(Self.minutes($0)) left" } ?? "On battery"
    }

    static func minutes(_ m: Int) -> String { m < 60 ? "\(m)m" : "\(m / 60)h \(m % 60)m" }
}

/// A battery outline filled to the level, with a bolt while plugged in.
struct BatteryGlyph: View {
    let level: Double
    let color: Color
    let plugged: Bool

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let nub = w * 0.07
            let body = w - nub - 1
            let line = max(1, h * 0.09)
            let inset = line + max(1, h * 0.07)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: h * 0.3, style: .continuous)
                    .strokeBorder(Color.ink.opacity(0.4), lineWidth: line)
                    .frame(width: body)
                RoundedRectangle(cornerRadius: h * 0.18, style: .continuous)
                    .fill(color)
                    .frame(width: max(h * 0.2, (body - inset * 2) * min(1, max(0, level))), height: h - inset * 2)
                    .offset(x: inset)
                    .shadow(color: color.opacity(plugged ? 0.7 : 0), radius: 3)
                    .animation(.spring(response: 0.6, dampingFraction: 0.85), value: level)
                UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0, bottomTrailingRadius: nub, topTrailingRadius: nub)
                    .fill(Color.ink.opacity(0.4))
                    .frame(width: nub, height: h * 0.36)
                    .offset(x: body + 1)
                if plugged {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: h * 0.62, weight: .black))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 1.5)
                        .frame(width: body)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: w, height: h, alignment: .leading)
            .animation(.spring(response: 0.35, dampingFraction: 0.6), value: plugged)
        }
    }
}
