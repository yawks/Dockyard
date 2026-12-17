// OpenTodo (https://github.com/OpenTodoApp/OpenTodo), a self-hosted to-do app, as an
// alternative to TickTick for the Tasks & Habits card. Its REST API (docs/api.md) covers
// everything the card does: open tasks, complete, add, delete (to the Trash), and habits
// with their day-by-day history and check-ins. The token is a `full` API token, kept in
// the Keychain like the others.
import Foundation
import SwiftUI

/// Where the Tasks & Habits card reads from.
enum TaskService: String, Codable, CaseIterable, Identifiable {
    case ticktick, opentodo
    var id: String { rawValue }
    var name: String { self == .opentodo ? "OpenTodo" : "TickTick" }
}

enum OpenTodo {
    @MainActor static var isOn: Bool { ConfigStore.shared.config.taskService == .opentodo }

    /// The service the card uses now, for messages.
    @MainActor static var serviceName: String { ConfigStore.shared.config.taskService.name }

    /// The server address without a trailing slash ("https://todo.example.com"), or nil.
    @MainActor static var baseURL: String? {
        var s = ConfigStore.shared.config.openTodoURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        guard !s.isEmpty else { return nil }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") { s = "https://" + s }
        return s
    }

    @MainActor static var isConfigured: Bool { baseURL != nil && Keychain.get(.opentodo) != nil }

    /// A request to `/api/v1<path>` with the token, or nil when OpenTodo isn't set up.
    @MainActor static func request(_ method: String, _ path: String, body: Any? = nil) -> URLRequest? {
        guard let base = baseURL, let token = Keychain.get(.opentodo),
              let url = URL(string: base + "/api/v1" + path) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 15
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        return req
    }

    /// What a failed call means, in a few words for the card: 0 is no answer at all.
    static func problem(_ status: Int) -> String {
        switch status {
        case 0: "OpenTodo offline"
        case 401: "OpenTodo refused the token"
        case 403: "OpenTodo token is read-only"
        case 404: "No OpenTodo API at this address"
        default: "OpenTodo error \(status)"
        }
    }

    /// Your time zone, which OpenTodo uses to decide what "today" is for habits.
    static var timeZone: String { TimeZone.current.identifier }

    /// "yyyy-MM-dd" in the local calendar.
    static func day(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    // MARK: Priority

    /// OpenTodo's 1 (highest) to 4 (none) as TickTick's 5 high, 3 medium, 1 low, 0 none,
    /// which the card's colours and flags use.
    static func cardPriority(_ p: Int) -> Int {
        switch p { case 1: 5; case 2: 3; case 3: 1; default: 0 }
    }

    /// The card's 5/3/1 as OpenTodo's 1/2/3; nil leaves OpenTodo's default (4, none).
    static func serverPriority(_ p: Int) -> Int? {
        switch p { case 5: 1; case 3: 2; case 1: 3; default: nil }
    }
}

/// Reads OpenTodo tasks into the card's task rows. Kept apart from the network code.
enum OpenTodoTaskList {
    /// Open tasks for the card, like TickTick's: overdue, today's and undated ones. Parked
    /// (someday) and deferred tasks are left out, and so are the habits in `shownHabits`
    /// (they show under Habits); a habit the habits list didn't give stays a task, so it
    /// shows somewhere.
    static func parse(_ json: Any, now: Date, shownHabits: Set<String> = []) -> [TickTickTask] {
        let list = (json as? [String: Any])?["tasks"] as? [[String: Any]] ?? (json as? [[String: Any]] ?? [])
        let cal = Calendar.current
        let endOfDay = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))!
        let today = OpenTodo.day(now)
        let tasks: [TickTickTask] = list.compactMap { t in
            // An open record with `series_id` is one occurrence of a repeating task that was
            // moved or edited on its own: still to do, so it shows like any task.
            guard isNull(t["completed_at"]), isNull(t["deleted_at"]),
                  !(t["habit"] as? Bool == true && shownHabits.contains(t["id"] as? String ?? "")),
                  t["skipped"] as? Bool != true else { return nil }
            if let start = t["start"] as? String {
                if start == "someday" { return nil }
                if start.count == 10, start > today { return nil }   // deferred to a later day
            }
            guard let task = task(t) else { return nil }
            if let due = task.due, due >= endOfDay { return nil }
            return task
        }
        return TickTickTaskList.sorted(tasks, now: now)
    }

    /// The card's two lists: `now` (overdue and today's tasks) and `upcoming` (tasks for a
    /// later day by date, then the undated ones by priority and OpenTodo's order). Deferred
    /// tasks go to upcoming; parked (someday) ones and shown habits are left out.
    static func split(_ json: Any, now: Date, shownHabits: Set<String> = []) -> (now: [TickTickTask], upcoming: [TickTickTask]) {
        let list = (json as? [String: Any])?["tasks"] as? [[String: Any]] ?? (json as? [[String: Any]] ?? [])
        let cal = Calendar.current
        let endOfDay = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))!
        let today = OpenTodo.day(now)
        var current: [TickTickTask] = [], later: [TickTickTask] = [], undated: [TickTickTask] = []
        for t in list {
            guard isNull(t["completed_at"]), isNull(t["deleted_at"]),
                  !(t["habit"] as? Bool == true && shownHabits.contains(t["id"] as? String ?? "")),
                  t["skipped"] as? Bool != true, (t["start"] as? String) != "someday",
                  let entry = task(t) else { continue }
            let deferred = (t["start"] as? String).map { $0.count == 10 && $0 > today } ?? false
            if let due = entry.due {
                if due >= endOfDay || deferred { later.append(entry) } else { current.append(entry) }
            } else {
                undated.append(entry)
            }
        }
        later.sort { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
        undated.sort { $0.priority != $1.priority ? $0.priority > $1.priority : $0.order < $1.order }
        return (TickTickTaskList.sorted(current, now: now), later + undated)
    }

    /// Why `parse` leaves a task out, for `--opentodo-check`.
    static func whyHidden(_ t: [String: Any], now: Date) -> String {
        if !isNull(t["completed_at"]) { return "hidden: completed" }
        if !isNull(t["deleted_at"]) { return "hidden: in the Trash" }
        if t["skipped"] as? Bool == true { return "hidden: skipped" }
        if let start = t["start"] as? String {
            if start == "someday" { return "hidden: someday" }
            if start.count == 10, start > OpenTodo.day(now) { return "hidden: deferred to \(start)" }
        }
        let endOfDay = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now))!
        if let due = task(t)?.due, due >= endOfDay { return "hidden: due on a later day" }
        return "hidden: not in the chosen projects (or not read yet)"
    }

    /// One task (also the reply to a create), whatever its date.
    static func task(_ t: [String: Any]) -> TickTickTask? {
        guard let id = t["id"] as? String else { return nil }
        let title = (t["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let (due, allDay) = date(t["due"] as? [String: Any])
        let position = (t["position"] as? NSNumber)?.doubleValue ?? 0
        return TickTickTask(id: id, projectId: t["project_id"] as? String ?? "inbox",
                            title: title.isEmpty ? "Untitled" : title, due: due, allDay: allDay,
                            priority: OpenTodo.cardPriority((t["priority"] as? NSNumber)?.intValue ?? 4),
                            order: Int(max(min(position, Double(Int.max / 2)), Double(Int.min / 2))),
                            notes: (t["description"] as? String) ?? "",
                            labels: (t["labels"] as? [String]) ?? [])
    }

    /// Tasks completed today, oldest first, from the answer to `completed_after`: not skipped,
    /// not deleted, and not habit check-ins (they show under Habits).
    static func completedToday(_ json: Any, projects: Set<String> = [], habits: Set<String> = [], now: Date) -> [TickTickTask] {
        let list = (json as? [String: Any])?["tasks"] as? [[String: Any]] ?? []
        let start = Calendar.current.startOfDay(for: now)
        return list.compactMap { t -> TickTickTask? in
            guard t["skipped"] as? Bool != true, isNull(t["deleted_at"]), t["habit"] as? Bool != true,
                  let ms = (t["completed_at"] as? NSNumber)?.doubleValue else { return nil }
            let at = Date(timeIntervalSince1970: ms / 1000)
            guard at >= start else { return nil }
            let series = t["series_id"] as? String
            if let series, habits.contains(series) { return nil }
            if !projects.isEmpty, !projects.contains(t["project_id"] as? String ?? "inbox") { return nil }
            guard var entry = task(t) else { return nil }
            entry.doneAt = at
            entry.isOccurrence = series != nil
            return entry
        }
        .sorted { ($0.doneAt ?? .distantPast) < ($1.doneAt ?? .distantPast) }
    }

    /// Tasks completed on each local day, from the answer to `completed_after`. Skipped habit
    /// days and deleted tasks don't count.
    static func completedPerDay(_ json: Any, projects: Set<String> = []) -> [Int: Int] {
        let list = (json as? [String: Any])?["tasks"] as? [[String: Any]] ?? []
        var out: [Int: Int] = [:]
        for t in list where t["skipped"] as? Bool != true && isNull(t["deleted_at"]) {
            if !projects.isEmpty, !projects.contains(t["project_id"] as? String ?? "inbox") { continue }
            guard let ms = (t["completed_at"] as? NSNumber)?.doubleValue else { continue }
            let c = Calendar.current.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: ms / 1000))
            out[c.year! * 10000 + c.month! * 100 + c.day!, default: 0] += 1
        }
        return out
    }

    /// `{date, time?, tz?}`: a floating date or time is read in the local zone.
    static func date(_ due: [String: Any]?) -> (Date?, Bool) {
        guard let d = due?["date"] as? String, !d.isEmpty else { return (nil, false) }
        let time = due?["time"] as? String
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        if let time, !time.isEmpty {
            if let tz = due?["tz"] as? String, let zone = TimeZone(identifier: tz) { f.timeZone = zone }
            f.dateFormat = "yyyy-MM-dd HH:mm"
            return (f.date(from: d + " " + time), false)
        }
        f.dateFormat = "yyyy-MM-dd"
        return (f.date(from: d), true)
    }

    private static func isNull(_ v: Any?) -> Bool { v == nil || v is NSNull }
}

/// An OpenTodo project, for choosing which ones the card shows.
struct OpenTodoProject: Identifiable, Equatable {
    let id: String
    let name: String
    /// How deep it sits under other projects (0 at the top), for indenting.
    let depth: Int
    /// Its colour as OpenTodo stores it (a CSS colour), or nil.
    var color: String? = nil

    /// The project's colour for drawing, grey when it has none.
    var swiftColor: Color { OpenTodoProject.cssColor(color) ?? .gray }

    /// "#RRGGBB" (or "#RGB"), or a few common CSS colour names.
    static func cssColor(_ css: String?) -> Color? {
        guard var s = css?.trimmingCharacters(in: .whitespaces).lowercased(), !s.isEmpty else { return nil }
        if s.hasPrefix("#"), s.count == 4 { s = "#" + s.dropFirst().map { "\($0)\($0)" }.joined() }
        if s.hasPrefix("#"), s.count == 9 { s = String(s.prefix(7)) }   // #RRGGBBAA
        if let c = Color(hex: s) { return c }
        let names: [String: Color] = ["red": .red, "orange": .orange, "yellow": .yellow, "green": .green, "teal": .teal,
                                      "cyan": .cyan, "blue": .blue, "indigo": .indigo, "purple": .purple, "pink": .pink,
                                      "brown": .brown, "gray": .gray, "grey": .gray, "black": .black, "white": .white]
        return names[s]
    }

    /// Live, unarchived projects in OpenTodo's order, each followed by its sub-projects.
    static func parse(_ json: Any) -> [OpenTodoProject] {
        let list = ((json as? [String: Any])?["projects"] as? [[String: Any]] ?? []).filter {
            ($0["deleted_at"] == nil || $0["deleted_at"] is NSNull) && $0["archived"] as? Bool != true
        }
        let ids = Set(list.compactMap { $0["id"] as? String })
        func children(of parent: String?) -> [[String: Any]] {
            list.filter { p in
                let pid = p["parent_id"] as? String
                // A project whose parent is gone or archived shows at the top.
                return parent == nil ? (pid == nil || !ids.contains(pid!)) : pid == parent
            }
            .sorted { (($0["position"] as? NSNumber)?.doubleValue ?? 0) < (($1["position"] as? NSNumber)?.doubleValue ?? 0) }
        }
        var out: [OpenTodoProject] = []
        func walk(_ parent: String?, _ depth: Int) {
            for p in children(of: parent) {
                guard let id = p["id"] as? String, !out.contains(where: { $0.id == id }) else { continue }
                let name = (p["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                out.append(OpenTodoProject(id: id, name: name.isEmpty ? "Untitled" : name, depth: depth,
                                           color: p["color"] as? String))
                if depth < 8 { walk(id, depth + 1) }
            }
        }
        walk(nil, 0)
        return out
    }
}

/// An OpenTodo label, shown as a coloured tag under a task's title.
struct OpenTodoLabel: Equatable {
    let id: String
    let name: String
    /// "#RRGGBB", or nil when the label has no colour.
    let color: String?

    /// Live labels by id, in OpenTodo's order (`position`).
    static func parse(_ json: Any) -> [String: OpenTodoLabel] {
        let list = (json as? [String: Any])?["labels"] as? [[String: Any]] ?? []
        var out: [String: OpenTodoLabel] = [:]
        for l in list where l["deleted_at"] == nil || l["deleted_at"] is NSNull {
            guard let id = l["id"] as? String else { continue }
            let name = (l["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty, !name.hasPrefix("enc:") else { continue }   // encrypted names can't be shown
            let color = (l["color"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            out[id] = OpenTodoLabel(id: id, name: name, color: color)
        }
        return out
    }
}

/// The habits in a `/habits` answer: `{habits: […]}`, or a bare list.
enum OpenTodoHabitList {
    static func items(_ json: Any) -> [[String: Any]] {
        if let list = json as? [[String: Any]] { return list }
        let dict = json as? [String: Any]
        return dict?["habits"] as? [[String: Any]] ?? dict?["items"] as? [[String: Any]] ?? []
    }
}

/// Colours for OpenTodo habits, which have none of their own.
enum OpenTodoHabitColors {
    static let palette: [Color] = [
        Color(red: 0.25, green: 0.78, blue: 0.42), Color(red: 0.30, green: 0.60, blue: 1.0),
        Color(red: 1.0, green: 0.62, blue: 0.20), Color(red: 0.75, green: 0.45, blue: 1.0),
        Color(red: 1.0, green: 0.40, blue: 0.55), Color(red: 0.20, green: 0.80, blue: 0.80),
    ]
    static func color(_ index: Int) -> Color { palette[index % palette.count] }
}
