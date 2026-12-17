import Foundation
import Combine

/// The cards that sit next to the apps, in the order of the reference design.
enum WidgetKind: String, Codable, CaseIterable, Identifiable {
    case weather, folder, habits, nowplaying, github, reminders, screentime, jira, youtrack

    var id: String { rawValue }

    var title: String {
        switch self {
        case .weather: "Weather"
        case .folder: "App Folder"
        case .habits: "Tasks & Habits"
        case .nowplaying: "Now Playing"
        case .github: "GitHub"
        case .reminders: "Reminders"
        case .screentime: "Screen Time & Battery"
        case .jira: "Jira"
        case .youtrack: "YouTrack"
        }
    }

    var symbol: String {
        switch self {
        case .weather: "cloud.sun.fill"
        case .folder: "square.grid.2x2"
        case .habits: "square.grid.3x3.square"
        case .nowplaying: "play.circle"
        case .github: "square.grid.3x3.fill"
        case .reminders: "checklist"
        case .screentime: "battery.75percent"
        case .jira: "ticket"
        case .youtrack: "ticket.fill"
        }
    }

    /// Cards that size themselves to what they show (the ticket boards); the others take
    /// `aspect`.
    var fitsContent: Bool { self == .jira || self == .youtrack }

    /// Card width as a multiple of the card height.
    var aspect: Double {
        switch self {
        case .weather: 3.1
        case .folder: 1
        case .screentime: 2.3
        case .nowplaying: 3.7
        case .github: 2.9
        case .habits: 3.2   // room for what's left, overdue and today's habits beside the grid
        case .reminders: 2.9
        case .jira, .youtrack: 2.9
        }
    }
}

struct WidgetEntry: Codable, Equatable, Identifiable {
    var kind: WidgetKind
    var enabled: Bool
    var id: String { kind.rawValue }
}

struct DockConfig: Codable, Equatable {
    var pinnedApps: [String] = DockConfig.defaultPinned
    /// Ticket cards start off: they need an account first.
    var widgets: [WidgetEntry] = WidgetKind.allCases.map { WidgetEntry(kind: $0, enabled: $0 != .jira && $0 != .youtrack) }
    var iconSize: Double = 52
    var autohide = false
    /// Slide away while the active window reaches down to where the bar sits (full-screen
    /// and maximised windows), and come back when the pointer touches the bottom edge.
    var hideWhenCovered = true
    /// Icon colour for every app: "" original, "mono", or a tint colour as "#RRGGBB".
    var iconColor = ""
    /// Per-app icon colours (bundle ID → same values), overriding `iconColor`.
    var appIconColors: [String: String] = [:]
    /// Windows stop at the top of the bar, like with Apple's Dock: resizing and tiling
    /// can't reach under it, and windows dropped just over it snap up to its edge
    /// (needs Accessibility permission).
    var keepWindowsAboveBar = true
    var showRunningApps = true
    var hideSystemDock = false
    /// Where the hidden macOS Dock sits: at the bottom (minimised windows fly down towards
    /// the bar, since macOS always aims them at its own Dock) or at the left edge (out of
    /// the bar's way in Mission Control, which always shows it).
    var hiddenDockAtBottom = true
    /// Show Dockyard's icon in the menu bar. Without it, Settings is in the bar's right-click
    /// menu, or opens when you open Dockyard again (from Applications or Spotlight).
    var showMenuBarIcon = true
    /// Dark, light, or following macOS.
    var theme: ThemeChoice = .dark

    var weatherCity = ""
    var weatherLat: Double?
    var weatherLon: Double?
    var useFahrenheit = false

    /// Public contribution graph to show when no GitHub token is saved.
    var githubUser = ""
    var tickTickClientID = ""
    /// Where the Tasks & Habits card reads from: TickTick or an OpenTodo server.
    var taskService: TaskService = .ticktick
    /// The OpenTodo server address, e.g. "https://todo.example.com".
    var openTodoURL = ""
    /// OpenTodo projects whose tasks the card shows ("inbox" for the Inbox); empty shows them all.
    var openTodoProjects: [String] = []

    /// Jira Cloud site ("https://example.atlassian.net"), Atlassian account email, whether
    /// the API token is a scoped one (it then goes through api.atlassian.com), and the JQL
    /// of the issues to show (empty: yours that aren't done).
    var jiraSite = ""
    var jiraEmail = ""
    var jiraScoped = false
    var jiraJQL = ""
    /// YouTrack address ("https://example.youtrack.cloud") and search query (empty: yours, unresolved).
    var youtrackURL = ""
    var youtrackQuery = ""
    /// Bundle IDs in the app folder card (the first four show on the card).
    var folderApps = ["com.apple.finder", "com.apple.Music", "com.apple.Photos", "com.apple.mail",
                      "com.apple.FaceTime", "com.apple.Maps", "com.apple.AddressBook", "com.apple.TV"]
    /// Daily screen time goal in hours: the ring is full when you reach it.
    var screenTimeGoalHours = 4.0

    /// Cards are as tall as the app icons and grow sideways, so the bar stays low like Apple's Dock.
    var cardHeight: Double { iconSize.rounded() }

    static let defaultPinned = [
        "com.apple.finder",
        "com.apple.Safari",
        "com.google.Chrome",
        "com.anthropic.claudefordesktop",
        "com.spotify.client",
        "com.TickTick.task.mac",
        "com.microsoft.VSCode",
        "com.apple.Terminal",
        "com.apple.systempreferences",
    ]

    /// Decodes saved JSON on top of the defaults, so new settings added in later
    /// versions don't wipe the user's existing config.
    static func load(from data: Data) -> DockConfig {
        let defaults = DockConfig()
        guard
            let defaultData = try? JSONEncoder().encode(defaults),
            var base = try? JSONSerialization.jsonObject(with: defaultData) as? [String: Any],
            let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return defaults }

        for (k, v) in saved { base[k] = v }
        // A build that briefly offered "tududi" for this server (which runs OpenTodo) saved
        // that value and `tududiURL`: read them as OpenTodo rather than failing to decode.
        if let service = base["taskService"] as? String, TaskService(rawValue: service) == nil {
            base["taskService"] = TaskService.opentodo.rawValue
        }
        if (base["openTodoURL"] as? String ?? "").isEmpty, let other = saved["tududiURL"] as? String {
            base["openTodoURL"] = other
        }
        base["tududiURL"] = nil
        if var widgets = base["widgets"] as? [[String: Any]] {
            // Configs from before the card bar list other widgets: start over with the new set.
            if !widgets.contains(where: { $0["kind"] as? String == WidgetKind.nowplaying.rawValue }) {
                base["widgets"] = defaultData.isEmpty ? nil : (try? JSONSerialization.jsonObject(with: defaultData) as? [String: Any])?["widgets"]
            } else {
                widgets.removeAll { WidgetKind(rawValue: $0["kind"] as? String ?? "") == nil }
                base["widgets"] = widgets
            }
        }

        guard
            let merged = try? JSONSerialization.data(withJSONObject: base),
            var cfg = try? JSONDecoder().decode(DockConfig.self, from: merged)
        else { return defaults }

        for kind in WidgetKind.allCases where !cfg.widgets.contains(where: { $0.kind == kind }) {
            cfg.widgets.append(WidgetEntry(kind: kind, enabled: false))
        }
        return cfg
    }
}

@MainActor
final class ConfigStore: ObservableObject {
    static let shared = ConfigStore()

    @Published var config: DockConfig {
        didSet { if config != oldValue { scheduleSave() } }
    }
    let isFirstLaunch: Bool

    static var directory: URL { Sandbox.dataDirectory }

    private let fileURL = ConfigStore.directory.appendingPathComponent("config.json")
    private var saveWork: DispatchWorkItem?

    private init() {
        if Demo.isOn {
            config = Demo.config
            isFirstLaunch = false
        } else if let data = try? Data(contentsOf: fileURL) {
            config = DockConfig.load(from: data)
            isFirstLaunch = false
        } else {
            config = DockConfig()
            isFirstLaunch = true
            saveNow()
        }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.saveNow() }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func saveNow() {
        guard !Demo.isOn else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(config) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    func isEnabled(_ kind: WidgetKind) -> Bool {
        config.widgets.first { $0.kind == kind }?.enabled ?? false
    }
}
