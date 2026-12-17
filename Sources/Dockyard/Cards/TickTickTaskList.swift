// Reads TickTick's open-tasks response. Kept apart from the network code so it can be
// tested on its own.
import Foundation

struct TickTickTask: Identifiable, Equatable {
    let id: String
    let projectId: String
    let title: String
    /// Due date, or the start date when a task only has that; nil for an undated task.
    let due: Date?
    let allDay: Bool
    /// TickTick's priority: 0 none, 1 low, 3 medium, 5 high.
    let priority: Int
    /// TickTick's own list order (sortOrder), used for undated tasks.
    let order: Int
    /// The task's note (TickTick's content, OpenTodo's Markdown description).
    let notes: String
    /// OpenTodo label ids (TickTick's tags are not shown).
    let labels: [String]
    /// When it was completed, for a task done today (OpenTodo); nil while open.
    var doneAt: Date? = nil
    /// One occurrence of a repeating task (OpenTodo's record with `series_id`): it can't be
    /// reopened from the card.
    var isOccurrence = false

    init(id: String, projectId: String, title: String, due: Date?, allDay: Bool = false, priority: Int = 0, order: Int = 0,
         notes: String = "", labels: [String] = [], doneAt: Date? = nil, isOccurrence: Bool = false) {
        self.id = id; self.projectId = projectId; self.title = title
        self.due = due; self.allDay = allDay; self.priority = priority; self.order = order; self.notes = notes
        self.labels = labels; self.doneAt = doneAt; self.isOccurrence = isOccurrence
    }

    var overdue: Bool { due.map { $0 < Calendar.current.startOfDay(for: Date()) } ?? false }
}

enum TickTickTaskList {
    /// Open tasks that aren't for a later day: overdue ones first, then today's by time, then
    /// undated ones by priority and TickTick's list order.
    static func parse(_ json: Any, now: Date) -> [TickTickTask] {
        guard let list = json as? [[String: Any]] else { return [] }
        let cal = Calendar.current
        let endOfDay = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))!
        let tasks: [TickTickTask] = list.compactMap { t in
            guard let id = t["id"] as? String, let projectId = t["projectId"] as? String,
                  (t["status"] as? Int ?? 0) == 0 else { return nil }
            let due = date(t["dueDate"]) ?? date(t["startDate"])
            if let due, due >= endOfDay { return nil }
            let title = (t["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return TickTickTask(id: id, projectId: projectId, title: title.isEmpty ? "Untitled" : title,
                                due: due, allDay: t["isAllDay"] as? Bool ?? false,
                                priority: (t["priority"] as? NSNumber)?.intValue ?? 0,
                                order: (t["sortOrder"] as? NSNumber)?.intValue ?? 0,
                                notes: (t["content"] as? String) ?? (t["desc"] as? String) ?? "")
        }
        return sorted(tasks, now: now)
    }

    /// Overdue first, then today's by time, then undated by priority and TickTick's list order.
    static func sorted(_ tasks: [TickTickTask], now: Date) -> [TickTickTask] {
        let startOfDay = Calendar.current.startOfDay(for: now)
        func rank(_ t: TickTickTask) -> Int { t.due.map { $0 < startOfDay ? 0 : 1 } ?? 2 }
        return tasks.sorted { a, b in
            let ra = rank(a), rb = rank(b)
            if ra != rb { return ra < rb }
            if let da = a.due, let db = b.due { return da < db }
            return a.priority != b.priority ? a.priority > b.priority : a.order < b.order
        }
    }

    /// The body for adding an undated task to the Inbox, or nil for a blank title. TickTick
    /// needs a project id: the Inbox's real id when a listed task shows it, else the alias.
    /// `priority` is TickTick's 1 low, 3 medium or 5 high; anything else means none.
    static func newTaskBody(title: String, priority: Int = 0, tasks: [TickTickTask]) -> [String: Any]? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let inbox = tasks.first { $0.projectId.hasPrefix("inbox") }?.projectId ?? "inbox"
        var body: [String: Any] = ["title": title, "projectId": inbox]
        if [1, 3, 5].contains(priority) { body["priority"] = priority }
        return body
    }

    /// TickTick writes dates as "2019-11-13T03:00:00+0000", sometimes with milliseconds.
    static func date(_ value: Any?) -> Date? {
        guard let s = value as? String else { return nil }
        for f in formatters { if let d = f.date(from: s) { return d } }
        return nil
    }

    private static let formatters: [DateFormatter] = ["yyyy-MM-dd'T'HH:mm:ssZ", "yyyy-MM-dd'T'HH:mm:ss.SSSZ"].map {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = $0
        return f
    }
}
