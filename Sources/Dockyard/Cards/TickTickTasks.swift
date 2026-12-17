// Open TickTick tasks (overdue, today's and undated ones), shown in the TickTick card. Uses the same Open API
// token as the habits; it already allows reading and writing tasks.
import Foundation
import SwiftUI

@MainActor
final class TickTickTasks: ObservableObject {
    @Published private(set) var items: [TickTickTask] = []
    /// OpenTodo: tasks for a later day, then the undated ones (shown under "Upcoming").
    /// TickTick keeps its undated tasks in `items` and has nothing here.
    @Published private(set) var upcoming: [TickTickTask] = []
    /// Shown for a few seconds under the list when completing a task fails.
    @Published var saveError: String?
    @Published private(set) var loaded = false
    private var lastFetch = Date.distantPast
    private var failures = 0
    /// Tasks completed here, kept hidden until TickTick confirms or refuses.
    private var completing: Set<String> = []
    /// The task just deleted here. TickTick is told after 4 s, so Undo can bring it back.
    @Published private(set) var deleted: TickTickTask?
    private var deleteWork: DispatchWorkItem?
    /// Deleted tasks, kept hidden until TickTick confirms or refuses.
    private var deleting: Set<String> = []
    private let base = "https://api.ticktick.com/open/v1"
    /// The service the list was read from, so switching services starts from an empty list.
    private var service: TaskService = .ticktick

    func tick() {
        if Date().timeIntervalSince(lastFetch) >= 5 * 60 { refresh() }
    }

    func refresh() {
        guard !Demo.isOn else { return }
        lastFetch = Date()
        if service != ConfigStore.shared.config.taskService {
            service = ConfigStore.shared.config.taskService
            items = []; upcoming = []; loaded = false; doneDays = []; labels = [:]; doneTodayItems = []
        }
        if OpenTodo.isOn { refreshOpenTodo(); return }
        guard let token = Keychain.get(.ticktick) else { items = []; return }
        Task {
            // Every open task, dated or not (up to 200); the parser drops those for later days.
            var req = URLRequest(url: URL(string: base + "/task/filter")!)
            req.httpMethod = "POST"
            req.timeoutInterval = 15
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["status": [0]])
            do {
                let (data, response) = try await URLSession.shared.data(for: req)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                let list = TickTickTaskList.parse(try JSONSerialization.jsonObject(with: data), now: Date())
                failures = 0
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    items = list.filter { !completing.contains($0.id) && !deleting.contains($0.id) }
                }
                loaded = true
            } catch {
                // Keep what we had and try again soon, as the habits do.
                failures += 1
                lastFetch = Date().addingTimeInterval(-5 * 60 + min(30, 4 * Double(failures)))
            }
        }
    }

    /// Completes a task in TickTick or OpenTodo. The row goes at once, and comes back if the server refuses.
    func complete(_ task: TickTickTask) {
        // A just-added row has no real id until the server answers.
        guard !task.id.hasPrefix("new-"), !completing.contains(task.id) else { return }
        let request: URLRequest
        if OpenTodo.isOn {
            // A repeating task moves on to its next date and stays open.
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            guard let r = OpenTodo.request("PATCH", "/tasks/\(task.id)", body: ["completed_at": now]) else { return }
            request = r
        } else {
            guard let token = Keychain.get(.ticktick) else { return }
            var req = URLRequest(url: URL(string: base + "/project/\(task.projectId)/task/\(task.id)/complete")!)
            req.httpMethod = "POST"
            req.timeoutInterval = 15
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request = req
        }
        let name = OpenTodo.serviceName
        completing.insert(task.id)
        unplace(task)
        Task {
            let req = request
            let status = ((try? await URLSession.shared.data(for: req))?.1 as? HTTPURLResponse)?.statusCode ?? 0
            completing.remove(task.id)
            if (200..<300).contains(status) {
                lastFetch = Date().addingTimeInterval(-5 * 60 + 20)   // re-read soon, not on every click
                if OpenTodo.isOn {
                    // It stays in view, struck through, until the next read brings OpenTodo's own record.
                    var done = task
                    done.doneAt = Date()
                    done.isOccurrence = true   // a repeating task's record has another id; don't reopen this copy
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { doneTodayItems.append(done) }
                }
            } else {
                place(task)
                flash(status == 0 ? "\(name) offline: not completed" : "\(name) refused (\(status))")
            }
        }
    }

    /// Adds an undated task to the Inbox, with TickTick's importance (1 low, 3 medium, 5 high,
    /// 0 none). Its row shows at once; if TickTick can't be reached or refuses, the row goes
    /// and `onFail` gets the text back so it isn't lost.
    /// With OpenTodo, `project` (nil: the Inbox) and `labels` (ids) go with it.
    func add(_ title: String, priority: Int = 0, project: String? = nil, labels: [String] = [],
             onFail: @escaping (String) -> Void) {
        guard let body = TickTickTaskList.newTaskBody(title: title, priority: priority, tasks: items),
              let clean = body["title"] as? String, let tickProject = body["projectId"] as? String else { return }
        // First among the undated tasks with no priority, as TickTick puts new ones at the top.
        let temp = TickTickTask(id: "new-\(UUID().uuidString)", projectId: OpenTodo.isOn ? (project ?? "inbox") : tickProject,
                                title: clean, due: nil, priority: body["priority"] as? Int ?? 0,
                                order: ((items + upcoming).map(\.order).min() ?? 0) - 1, labels: OpenTodo.isOn ? labels : [])
        place(temp)
        guard !Demo.isOn else { return }
        if OpenTodo.isOn { addOpenTodo(temp, priority: priority, onFail: onFail); return }
        guard let token = Keychain.get(.ticktick) else { unplace(temp); onFail(clean); return }
        Task {
            var req = URLRequest(url: URL(string: base + "/task")!)
            req.httpMethod = "POST"
            req.timeoutInterval = 15
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            let result = try? await URLSession.shared.data(for: req)
            let status = (result?.1 as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) {
                // The reply is the new task; swap in its real id so it can be completed.
                let created = result.flatMap { try? JSONSerialization.jsonObject(with: $0.0) }
                    .map { TickTickTaskList.parse([$0], now: Date()) }?.first
                unplace(temp)
                if let created { place(created) } else { place(temp) }
                lastFetch = Date().addingTimeInterval(-5 * 60 + 20)   // re-read soon
            } else {
                unplace(temp)
                onFail(clean)
                flash(status == 0 ? "TickTick offline: not added" : "TickTick refused (\(status)): not added")
            }
        }
    }

    /// Deletes a task: the row goes at once, and TickTick is told 4 s later unless you press
    /// Undo. Deleting another task first sends the earlier one straight away.
    func delete(_ task: TickTickTask) {
        guard !task.id.hasPrefix("new-") else { return }   // no real id yet
        commitDelete()
        deleting.insert(task.id)
        unplace(task)
        withAnimation(.easeOut(duration: 0.2)) { deleted = task }
        let work = DispatchWorkItem { [weak self] in Task { @MainActor in self?.commitDelete() } }
        deleteWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    func undoDelete() {
        guard let task = deleted else { return }
        deleteWork?.cancel()
        deleteWork = nil
        withAnimation(.easeOut(duration: 0.2)) { deleted = nil }
        deleting.remove(task.id)
        place(task)
    }

    private func commitDelete() {
        deleteWork?.cancel()
        deleteWork = nil
        guard let task = deleted else { return }
        withAnimation(.easeOut(duration: 0.2)) { deleted = nil }
        if Demo.isOn { deleting.remove(task.id); return }
        let request: URLRequest
        if OpenTodo.isOn {
            // OpenTodo moves it to its Trash, where it can still be restored.
            guard let r = OpenTodo.request("DELETE", "/tasks/\(task.id)") else { deleting.remove(task.id); place(task); return }
            request = r
        } else {
            guard let token = Keychain.get(.ticktick) else { deleting.remove(task.id); place(task); return }
            var req = URLRequest(url: URL(string: base + "/project/\(task.projectId)/task/\(task.id)")!)
            req.httpMethod = "DELETE"
            req.timeoutInterval = 15
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request = req
        }
        let name = OpenTodo.serviceName
        Task {
            let req = request
            let status = ((try? await URLSession.shared.data(for: req))?.1 as? HTTPURLResponse)?.statusCode ?? 0
            deleting.remove(task.id)
            if (200..<300).contains(status) {
                lastFetch = Date().addingTimeInterval(-5 * 60 + 20)   // re-read soon
            } else {
                place(task)
                flash(status == 0 ? "\(name) offline: not deleted" : "\(name) refused (\(status)): not deleted")
            }
        }
    }

    // MARK: OpenTodo

    /// Why the last read of OpenTodo's tasks failed ("OpenTodo refused the token"…), shown
    /// in the mini window; nil once a read works.
    @Published private(set) var problem: String?
    /// Tasks completed each day over the last year, for the card's grid when there are no
    /// habits to show (OpenTodo only); oldest first, ending today.
    @Published private(set) var doneDays: [GitHub.Day] = []
    var doneToday: Int { doneDays.last?.count ?? 0 }
    /// OpenTodo's projects, for the settings and for naming where new tasks go.
    @Published private(set) var projects: [OpenTodoProject] = []

    /// The projects chosen in the settings; empty means every project.
    var chosenProjects: Set<String> { OpenTodo.isOn ? Set(ConfigStore.shared.config.openTodoProjects) : [] }

    /// Where "Add a task" puts a new task: the Inbox, unless only projects without the Inbox
    /// are shown, then the first of those.
    var addTarget: (id: String?, name: String) {
        // When the card shows chosen projects, the first of them; otherwise the Inbox.
        let chosen = ConfigStore.shared.config.openTodoProjects
        guard OpenTodo.isOn, let first = chosen.first(where: { $0 != "inbox" }) else { return (nil, "Inbox") }
        return (first, projectName(first))
    }

    /// A project's name; nil (or "inbox") is the Inbox.
    func projectName(_ id: String?) -> String {
        guard let id, id != "inbox" else { return "Inbox" }
        return projects.first { $0.id == id }?.name ?? "Project"
    }

    /// Every label, by name, for the tag picker.
    var labelList: [OpenTodoLabel] {
        labels.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Whether the projects chosen in Settings let a task in this project show.
    private func shownProject(_ projectId: String) -> Bool {
        let chosen = chosenProjects
        return chosen.isEmpty || chosen.contains(projectId)
    }

    /// OpenTodo's labels by id, for the coloured tags on task rows.
    @Published private(set) var labels: [String: OpenTodoLabel] = [:]

    private func refreshLabels() {
        guard OpenTodo.isOn, let req = OpenTodo.request("GET", "/labels") else { return }
        Task {
            guard let (data, response) = try? await URLSession.shared.data(for: req),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data), OpenTodo.isOn else { return }
            let parsed = OpenTodoLabel.parse(json)
            if parsed != labels { labels = parsed }
        }
    }

    /// Reads OpenTodo's projects (for the settings list).
    func refreshProjects() {
        guard OpenTodo.isOn, let req = OpenTodo.request("GET", "/projects") else { return }
        Task {
            guard let (data, response) = try? await URLSession.shared.data(for: req),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) else { return }
            projects = OpenTodoProject.parse(json)
        }
    }

    /// OpenTodo tasks completed today, shown struck through under the open ones.
    @Published private(set) var doneTodayItems: [TickTickTask] = []
    /// Done tasks hidden for the day ("Hide until tomorrow"), by id. Kept in the user
    /// defaults with the day they belong to, so tomorrow starts clean.
    @Published private(set) var dismissed: Set<String> = TickTickTasks.loadDismissed()
    /// Done today and not hidden.
    var visibleDone: [TickTickTask] { doneTodayItems.filter { !dismissed.contains($0.id) } }

    private static let dismissedKey = "openTodo.dismissedDone"

    private static func loadDismissed() -> Set<String> {
        guard let saved = UserDefaults.standard.dictionary(forKey: dismissedKey),
              saved["day"] as? String == OpenTodo.day(Date()) else { return [] }
        return Set(saved["ids"] as? [String] ?? [])
    }

    /// Hides a done task until tomorrow.
    func dismiss(_ task: TickTickTask) {
        if (UserDefaults.standard.dictionary(forKey: Self.dismissedKey)?["day"] as? String) != OpenTodo.day(Date()) { dismissed = [] }
        withAnimation(.easeOut(duration: 0.2)) { _ = dismissed.insert(task.id) }
        UserDefaults.standard.set(["day": OpenTodo.day(Date()), "ids": Array(dismissed)], forKey: Self.dismissedKey)
    }

    /// Reopens a task completed by mistake (not an occurrence of a repeating task).
    func reopen(_ task: TickTickTask) {
        guard canEdit, !task.isOccurrence,
              let request = OpenTodo.request("PATCH", "/tasks/\(task.id)", body: ["completed_at": NSNull()]) else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { doneTodayItems.removeAll { $0.id == task.id } }
        var open = task
        open.doneAt = nil
        place(open)
        Task {
            let status = ((try? await URLSession.shared.data(for: request))?.1 as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) {
                lastFetch = Date().addingTimeInterval(-5 * 60 + 20)
            } else {
                unplace(open)
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { doneTodayItems.append(task) }
                flash(status == 0 ? "OpenTodo offline: not reopened" : "OpenTodo refused (\(status)): not reopened")
            }
        }
    }

    /// Only OpenTodo tasks can be edited from the card for now.
    var canEdit: Bool { OpenTodo.isOn && !Demo.isOn }

    /// Changes a task's title, note and date. The row changes at once (and leaves the list
    /// when it moves to a later day); if OpenTodo refuses, it comes back as it was.
    func update(_ task: TickTickTask, title: String, notes: String, due: Date?, allDay: Bool,
                project: String?, labels: [String]) {
        guard canEdit, !task.id.hasPrefix("new-") else { return }
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var body: [String: Any] = ["title": clean, "description": notes,
                                   "project_id": project.map { $0 as Any } ?? NSNull(), "labels": labels]
        if let due {
            var d: [String: Any] = ["date": OpenTodo.day(due)]
            if !allDay {
                let c = Calendar.current.dateComponents([.hour, .minute], from: due)
                d["time"] = String(format: "%02d:%02d", c.hour!, c.minute!)
            }
            body["due"] = d
        } else {
            body["due"] = NSNull()
        }
        guard let request = OpenTodo.request("PATCH", "/tasks/\(task.id)", body: body) else { return }
        let changed = TickTickTask(id: task.id, projectId: project ?? "inbox", title: clean, due: due,
                                   allDay: due == nil ? false : allDay, priority: task.priority, order: task.order,
                                   notes: notes, labels: labels)
        unplace(task)
        // To the list its new date belongs to; moved to a project the card doesn't show, it goes.
        if shownProject(changed.projectId) { place(changed) }
        Task {
            let status = ((try? await URLSession.shared.data(for: request))?.1 as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) {
                lastFetch = Date().addingTimeInterval(-5 * 60 + 20)
            } else {
                unplace(changed)
                place(task)
                flash(status == 0 ? "OpenTodo offline: not saved" : "OpenTodo refused (\(status)): not saved")
            }
        }
    }

    /// The last year of completed tasks, for the grid.
    private func refreshDoneDays() {
        let tz = OpenTodo.timeZone.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let days = Habits.lastDays(Habits.weeks * 7)
        guard let req = OpenTodo.request("GET", "/tasks?completed_after=\(OpenTodo.day(days.first!))&timezone=\(tz)") else { return }
        Task {
            guard let (data, response) = try? await URLSession.shared.data(for: req),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data), OpenTodo.isOn else { return }
            let perDay = OpenTodoTaskList.completedPerDay(json, projects: chosenProjects)
            let done = OpenTodoTaskList.completedToday(json, projects: chosenProjects,
                                                       habits: Set(Cards.shared.habits.habits.map(\.id)), now: Date())
            if done != doneTodayItems {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { doneTodayItems = done }
            }
            if (UserDefaults.standard.dictionary(forKey: Self.dismissedKey)?["day"] as? String) != OpenTodo.day(Date()), !dismissed.isEmpty {
                dismissed = []   // a new day
            }
            doneDays = days.map { date in
                let n = perDay[Habits.stamp(date)] ?? 0
                let level = n == 0 ? 0 : n == 1 ? 1 : n <= 3 ? 2 : n <= 5 ? 3 : 4
                return GitHub.Day(date: OpenTodo.day(date), count: n, level: level)
            }
        }
    }

    private func refreshOpenTodo() {
        guard let req = OpenTodo.request("GET", "/tasks") else { items = []; problem = nil; return }
        Task {
            do {
                let (data, response) = try await URLSession.shared.data(for: req)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else {
                    problem = OpenTodo.problem(code)
                    throw URLError(.badServerResponse)
                }
                guard OpenTodo.isOn else { return }   // switched back while waiting
                refreshDoneDays()
                refreshLabels()
                if projects.isEmpty { refreshProjects() }
                let chosen = chosenProjects
                let lists = OpenTodoTaskList.split(try JSONSerialization.jsonObject(with: data), now: Date(),
                                                   shownHabits: Set(Cards.shared.habits.habits.map(\.id)))
                let keep: (TickTickTask) -> Bool = { t in
                    (chosen.isEmpty || chosen.contains(t.projectId)) && !self.completing.contains(t.id) && !self.deleting.contains(t.id)
                }
                failures = 0
                problem = nil
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    items = lists.now.filter(keep)
                    upcoming = lists.upcoming.filter(keep)
                }
                loaded = true
            } catch {
                if (error as? URLError)?.code != .badServerResponse { problem = OpenTodo.problem(0) }
                failures += 1
                lastFetch = Date().addingTimeInterval(-5 * 60 + min(30, 4 * Double(failures)))
            }
        }
    }

    /// Adds an undated task to OpenTodo's Inbox (no project).
    private func addOpenTodo(_ temp: TickTickTask, priority: Int, onFail: @escaping (String) -> Void) {
        var body: [String: Any] = ["title": temp.title]
        if let p = OpenTodo.serverPriority(priority) { body["priority"] = p }
        if temp.projectId != "inbox" { body["project_id"] = temp.projectId }
        if !temp.labels.isEmpty { body["labels"] = temp.labels }
        guard var req = OpenTodo.request("POST", "/tasks", body: body) else { unplace(temp); onFail(temp.title); return }
        // Safe to retry: the same key never makes a second task.
        req.setValue("dockyard-" + String(temp.id.dropFirst(4)), forHTTPHeaderField: "Idempotency-Key")
        let request = req
        Task {
            let result = try? await URLSession.shared.data(for: request)
            let status = (result?.1 as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) {
                let created = result.flatMap { try? JSONSerialization.jsonObject(with: $0.0) as? [String: Any] }
                    .flatMap { ($0["task"] as? [String: Any]) ?? $0 }
                    .flatMap(OpenTodoTaskList.task)
                unplace(temp)
                // Keep it first among the undated tasks until the next read puts it in OpenTodo's order.
                if let created {
                    place(TickTickTask(id: created.id, projectId: created.projectId, title: created.title, due: created.due,
                                       allDay: created.allDay, priority: created.priority, order: temp.order,
                                       labels: created.labels.isEmpty ? temp.labels : created.labels))
                } else { place(temp) }
                lastFetch = Date().addingTimeInterval(-5 * 60 + 20)
            } else {
                unplace(temp)
                onFail(temp.title)
                flash(status == 0 ? "OpenTodo offline: not added" : "OpenTodo refused (\(status)): not added")
            }
        }
    }

    /// OpenTodo tasks for a later day, and undated ones, belong under Upcoming.
    private func isUpcoming(_ task: TickTickTask) -> Bool {
        guard OpenTodo.isOn else { return false }
        guard let due = task.due else { return true }
        return due >= Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))!
    }

    /// Puts a task in the list its date belongs to.
    private func place(_ task: TickTickTask) {
        guard !items.contains(where: { $0.id == task.id }), !upcoming.contains(where: { $0.id == task.id }) else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            if isUpcoming(task) {
                let dated = (upcoming + [task]).filter { $0.due != nil }.sorted { $0.due! < $1.due! }
                let undated = (upcoming + [task]).filter { $0.due == nil }
                    .sorted { $0.priority != $1.priority ? $0.priority > $1.priority : $0.order < $1.order }
                upcoming = dated + undated
            } else {
                items = TickTickTaskList.sorted(items + [task], now: Date())
            }
        }
    }

    private func unplace(_ task: TickTickTask) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            items.removeAll { $0.id == task.id }
            upcoming.removeAll { $0.id == task.id }
        }
    }

    /// Made-up tasks for `--demo`.
    func loadDemo(_ tasks: [TickTickTask]) {
        items = tasks
        loaded = true
    }

    private func flash(_ message: String) {
        saveError = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.saveError == message { self?.saveError = nil }
        }
    }
}
