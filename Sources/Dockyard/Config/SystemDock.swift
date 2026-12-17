import Foundation

/// Hides/restores Apple's Dock. macOS gives no API to remove it, so this uses the
/// same trick as other dock replacements: auto-hide with a very long reveal delay.
/// Before the first change it saves a full copy of the Dock's settings
/// (see scripts/reset.sh to put it back). Does nothing in Sandbox mode.
enum SystemDock {
    private static let prevAutohideKey = "systemDockPreviousAutohide"

    static var backupURL: URL { Sandbox.dataDirectory.appendingPathComponent("com.apple.dock.backup.plist") }

    static var isHidden: Bool {
        let delay = CFPreferencesCopyAppValue("autohide-delay" as CFString, "com.apple.dock" as CFString) as? Double
        return (delay ?? 0) > 100
    }

    /// Mission Control always shows Apple's Dock, hidden or not, so Dockyard also makes it
    /// as small as it goes, and puts it at the bottom (where minimised windows then fly,
    /// towards the bar) or at the left edge (out of the bar's way in Mission Control), as
    /// set in Settings. These keys are saved first and put back on quit.
    private static let tuckedKey = "systemDockTucked"
    private static var edge: String {
        UserDefaults.standard.object(forKey: edgeKey) as? Bool ?? true ? "bottom" : "left"
    }
    /// Mirrors `DockConfig.hiddenDockAtBottom` here, where the config isn't reachable.
    static let edgeKey = "systemDockAtBottom"
    private static var tuckSettings: [(key: String, type: String, value: String)] {
        [("tilesize", "-int", "16"), ("orientation", "-string", edge), ("magnification", "-bool", "false")]
    }

    /// Moves the hidden Dock to the chosen edge now, if Dockyard is hiding it.
    static func setEdge(bottom: Bool) {
        UserDefaults.standard.set(bottom, forKey: edgeKey)
        let want = bottom ? "bottom" : "left"
        let now = CFPreferencesCopyAppValue("orientation" as CFString, "com.apple.dock" as CFString) as? String
        // Restarting the Dock flashes the screen edge: only when it isn't there already.
        guard !Sandbox.isOn, UserDefaults.standard.bool(forKey: tuckedKey), now != want else { return }
        run("/usr/bin/defaults", ["write", "com.apple.dock", "orientation", "-string", want])
        run("/usr/bin/killall", ["Dock"])
    }
    private static func prevKey(_ key: String) -> String { "systemDockPrevious-\(key)" }

    static func hide() {
        guard !Sandbox.isOn else { return }
        var changed = false
        if !isHidden {
            backupIfNeeded()
            let prev = CFPreferencesCopyAppValue("autohide" as CFString, "com.apple.dock" as CFString) as? Bool ?? false
            UserDefaults.standard.set(prev, forKey: prevAutohideKey)
            run("/usr/bin/defaults", ["write", "com.apple.dock", "autohide", "-bool", "true"])
            run("/usr/bin/defaults", ["write", "com.apple.dock", "autohide-delay", "-float", "1000"])
            changed = true
        }
        if !UserDefaults.standard.bool(forKey: tuckedKey) {
            backupIfNeeded()
            for s in tuckSettings {
                // Remember the old value, or that there was none (so restore deletes the key).
                let old = CFPreferencesCopyAppValue(s.key as CFString, "com.apple.dock" as CFString)
                UserDefaults.standard.set(old.map { ["value": $0] } ?? [:], forKey: prevKey(s.key))
                run("/usr/bin/defaults", ["write", "com.apple.dock", s.key, s.type, s.value])
            }
            UserDefaults.standard.set(true, forKey: tuckedKey)
            changed = true
        }
        if changed { run("/usr/bin/killall", ["Dock"]) }
    }

    static func restore() {
        guard !Sandbox.isOn else { return }
        var changed = false
        if isHidden {
            let prev = UserDefaults.standard.bool(forKey: prevAutohideKey)
            run("/usr/bin/defaults", ["delete", "com.apple.dock", "autohide-delay"])
            run("/usr/bin/defaults", ["write", "com.apple.dock", "autohide", "-bool", prev ? "true" : "false"])
            changed = true
        }
        if UserDefaults.standard.bool(forKey: tuckedKey) {
            for s in tuckSettings {
                let saved = UserDefaults.standard.dictionary(forKey: prevKey(s.key))?["value"]
                switch saved {
                case let v as String: run("/usr/bin/defaults", ["write", "com.apple.dock", s.key, "-string", v])
                case let v as NSNumber where s.type == "-bool": run("/usr/bin/defaults", ["write", "com.apple.dock", s.key, "-bool", v.boolValue ? "true" : "false"])
                case let v as NSNumber: run("/usr/bin/defaults", ["write", "com.apple.dock", s.key, "-float", v.stringValue])
                default: run("/usr/bin/defaults", ["delete", "com.apple.dock", s.key])
                }
            }
            UserDefaults.standard.set(false, forKey: tuckedKey)
            changed = true
        }
        if changed { run("/usr/bin/killall", ["Dock"]) }
    }

    /// Keeps the first backup forever: it's the state from before Dockyard ever changed anything.
    private static func backupIfNeeded() {
        guard !FileManager.default.fileExists(atPath: backupURL.path) else { return }
        run("/usr/bin/defaults", ["export", "com.apple.dock", backupURL.path])
    }

    private static func run(_ tool: String, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try? p.run()
        p.waitUntilExit()
    }
}
