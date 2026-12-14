// TickTick habits as a contribution graph (like GitHub's): each day's square is greener
// the more of your habits you did. Check in from the mini window.
// Uses the official Open API (developer.ticktick.com) with the token Dockyard saved
// when you connected TickTick (Settings → Accounts).
import AppKit
import SwiftUI

@MainActor
final class Habits: ObservableObject {
    struct Habit: Identifiable {
        let id: String
        let name: String
        let color: Color
        let goal: Double
        let unit: String
        var value: Double
        /// Due today (or overdue). OpenTodo says so; TickTick's habits are taken as daily.
        var dueToday: Bool = true
        var done: Bool { value >= goal }
    }

    /// Today's habits: the ones due today and the ones already done.
    var todays: [Habit] { habits.filter { $0.done || $0.dueToday } }
    /// Habits still to do today.
    var leftToday: Int { todays.filter { !$0.done }.count }

    @Published var habits: [Habit] = []
    @Published var error: String?
    /// One entry per day for the graph, oldest first, ending today.
    @Published var days: [GitHub.Day] = []
    /// Days in a row (up to today or yesterday) with at least one habit done.
    @Published var streak = 0
    /// Habit id → date stamp (yyyymmdd) → value checked in.
    @Published private(set) var history: [String: [Int: Double]] = [:]
    /// How far back check-ins are read: a year, for the mini window's year view.
    static let weeks = 54
    private var lastFetch = Date.distantPast
    private var failures = 0
    private let base = "https://api.ticktick.com/open/v1"
    /// The service the habits were read from, so switching services starts afresh.
    private var service: TaskService = .ticktick
    /// OpenTodo amount habits ("8 glasses"): checked in with an amount rather than done.
    private var amountHabits: Set<String> = []

    var doneCount: Int { habits.filter(\.done).count }

    func tick() {
        if Date().timeIntervalSince(lastFetch) >= 5 * 60 { refresh() }
    }

    static var todayStamp: Int { stamp(Date()) }

    static func stamp(_ date: Date) -> Int {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return c.year! * 10000 + c.month! * 100 + c.day!
    }

    /// The last `n` days, oldest first.
    static func lastDays(_ n: Int) -> [Date] {
        let today = Calendar.current.startOfDay(for: Date())
        return (0..<n).reversed().compactMap { Calendar.current.date(byAdding: .day, value: -$0, to: today) }
    }

    func value(_ habit: Habit, on date: Date) -> Double { history[habit.id]?[Self.stamp(date)] ?? 0 }

    func refresh() {
        guard !Demo.isOn else { return }
        lastFetch = Date()
        if service != ConfigStore.shared.config.taskService {
            service = ConfigStore.shared.config.taskService
            habits = []; history = [:]; error = nil; failures = 0; rebuildGraph()
        }
        if OpenTodo.isOn { refreshOpenTodo(); return }
        guard let token = Keychain.get(.ticktick) else { error = "Connect TickTick"; habits = []; return }
        Task {
            do {
                let list = try await get("/habit", token) as? [[String: Any]] ?? []
                var habits: [Habit] = list.compactMap { h in
                    guard let id = h["id"] as? String, let name = h["name"] as? String else { return nil }
                    if let status = h["status"] as? Int, status != 0 { return nil }   // archived
                    return Habit(id: id, name: name, color: Color(hex: h["color"] as? String) ?? .green,
                                 goal: (h["goal"] as? Double) ?? 1, unit: (h["unit"] as? String) ?? "", value: 0)
                }
                var history: [String: [Int: Double]] = [:]
                if !habits.isEmpty {
                    let ids = habits.map(\.id).joined(separator: ",")
                    let from = Self.stamp(Self.lastDays(Self.weeks * 7).first!), to = Self.todayStamp
                    let checkins = try await get("/habit/checkins?habitIds=\(ids)&from=\(from)&to=\(to)", token)
                    history = Self.history(in: checkins)
                    for i in habits.indices { habits[i].value = history[habits[i].id]?[to] ?? 0 }
                }
                failures = 0
                self.habits = habits
                self.history = history
                rebuildGraph()
                error = nil
            } catch {
                // Right after launch or wake macOS can report "offline" for a moment. Keep
                // what we had, retry in a few seconds, and only say offline if it keeps failing.
                failures += 1
                if self.habits.isEmpty && failures >= 3 { self.error = "TickTick offline" }
                lastFetch = Date().addingTimeInterval(-5 * 60 + min(30, 4 * Double(failures)))
            }
        }
    }

    /// Sample habits and check-ins for `--demo`.
    func loadDemo(_ habits: [Habit], history: [String: [Int: Double]]) {
        self.habits = habits
        self.history = history
        error = nil
        rebuildGraph()
    }

    private func rebuildGraph() {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let total = habits.count
        days = Self.lastDays(Self.weeks * 7).map { date in
            let done = habits.filter { value($0, on: date) >= $0.goal }.count
            let level = done == 0 || total == 0 ? 0 : max(1, min(4, Int((4 * Double(done) / Double(total)).rounded(.up))))
            return GitHub.Day(date: df.string(from: date), count: done, level: level)
        }
        var run = 0
        for (i, d) in days.reversed().enumerated() {
            if d.count > 0 { run += 1 } else if i > 0 { break }   // today can still be empty
        }
        streak = run
    }

    /// Stamps (habit id + day) with a check-in still on its way to TickTick.
    @Published private(set) var pending: Set<String> = []

    func isDone(_ habit: Habit, on date: Date) -> Bool { value(habit, on: date) >= habit.goal }

    /// Check in (or undo) a habit for a day, today by default. The square changes at once;
    /// if TickTick refuses, it goes back and the error shows for a few seconds.
    func toggle(_ habit: Habit, on date: Date = Date()) {
        let stamp = Self.stamp(date)
        let key = "\(habit.id)@\(stamp)"
        guard !pending.contains(key), date <= Date() else { return }
        let old = value(habit, on: date)
        let newValue = old >= habit.goal ? 0 : habit.goal
        let request: URLRequest
        if OpenTodo.isOn {
            // OpenTodo logs a day as done or clears it; an amount habit gets its day's total.
            var body: [String: Any] = ["date": OpenTodo.day(date), "timezone": OpenTodo.timeZone]
            if amountHabits.contains(habit.id) { body["set_amount"] = newValue }
            else { body["state"] = newValue > 0 ? "done" : "clear" }
            guard let r = OpenTodo.request("POST", "/habits/\(habit.id)/log", body: body) else { error = "Connect OpenTodo"; return }
            request = r
        } else {
            guard let token = Keychain.get(.ticktick) else { error = "Connect TickTick"; return }
            var req = URLRequest(url: URL(string: base + "/habit/\(habit.id)/checkin")!)
            req.httpMethod = "POST"
            req.timeoutInterval = 15
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["stamp": stamp, "value": newValue, "goal": habit.goal])
            request = req
        }
        let name = OpenTodo.serviceName
        set(habit.id, stamp, newValue)
        pending.insert(key)
        Task {
            let req = request
            let status = ((try? await URLSession.shared.data(for: req))?.1 as? HTTPURLResponse)?.statusCode ?? 0
            pending.remove(key)
            if (200..<300).contains(status) {
                lastFetch = Date().addingTimeInterval(-5 * 60 + 20)   // re-read soon, not on every click
                // The check-in is a completed task in OpenTodo: the Done grid counts it.
                if OpenTodo.isOn { Cards.shared.tasks.refresh() }
            } else {
                set(habit.id, stamp, old)
                flash(status == 0 ? "\(name) offline: not saved" : "\(name) refused the check-in (\(status))")
            }
        }
    }

    /// Error text shown in the mini window under the habits.
    @Published var saveError: String?

    private func flash(_ message: String) {
        saveError = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.saveError == message { self?.saveError = nil }
        }
    }

    private func set(_ id: String, _ stamp: Int, _ v: Double) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            history[id, default: [:]][stamp] = v
            if stamp == Self.todayStamp, let i = habits.firstIndex(where: { $0.id == id }) { habits[i].value = v }
            rebuildGraph()
        }
    }

    // MARK: OpenTodo

    /// OpenTodo habits and a year of their days. A habit is a repeating task there; each
    /// day is done, tiny (counts as done), partial (an amount below the goal), skipped,
    /// missed, rest, pending or upcoming. A server without the habits API (404) just shows
    /// no habits, so the tasks still show.
    private func refreshOpenTodo() {
        guard OpenTodo.isConfigured else { error = "Connect OpenTodo"; habits = []; return }
        let tz = OpenTodo.timeZone.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let from = OpenTodo.day(Self.lastDays(Self.weeks * 7).first!), to = OpenTodo.day(Date())
        Task {
            do {
                let first: Any
                do { first = try await openTodoGet("/habits?timezone=\(tz)") }
                catch let e as NSError where e.domain == "OpenTodo" && e.code == 404 { first = ["habits": []] }
                let list = OpenTodoHabitList.items(first)
                var habits: [Habit] = []
                var history: [String: [Int: Double]] = [:]
                var amounts: Set<String> = []
                for (i, h) in list.enumerated() {
                    guard let id = h["id"] as? String else { continue }
                    let text = h["untrusted_text"] as? [String: Any] ?? [:]
                    let goalAmount = (h["amount"] as? NSNumber)?.doubleValue ?? 0
                    if goalAmount > 0 { amounts.insert(id) }
                    let goal = goalAmount > 0 ? goalAmount : 1
                    let title = (text["title"] as? String) ?? ""
                    // `current_date` is the day it's next due: today or earlier means it's for today.
                    let due = (h["current_date"] as? String).map { $0 <= OpenTodo.day(Date()) } ?? true
                    habits.append(Habit(id: id, name: title.isEmpty ? "Untitled" : title, color: OpenTodoHabitColors.color(i),
                                        goal: goal, unit: text["unit"] as? String ?? "", value: 0, dueToday: due))
                    let detail = try await openTodoGet("/habits/\(id)?from=\(from)&to=\(to)&timezone=\(tz)") as? [String: Any]
                    for d in detail?["days"] as? [[String: Any]] ?? [] {
                        guard let date = d["date"] as? String, let stamp = Int(date.replacingOccurrences(of: "-", with: "")) else { continue }
                        let amount = (d["amount"] as? NSNumber)?.doubleValue ?? 0
                        switch d["state"] as? String {
                        case "done", "tiny": history[id, default: [:]][stamp] = max(goal, amount)
                        case "partial": history[id, default: [:]][stamp] = amount
                        default: break
                        }
                    }
                }
                guard OpenTodo.isOn else { return }   // switched back while waiting
                let today = Self.todayStamp
                for i in habits.indices { habits[i].value = history[habits[i].id]?[today] ?? 0 }
                failures = 0
                amountHabits = amounts
                let changed = Set(self.habits.map(\.id)) != Set(habits.map(\.id))
                self.habits = habits
                self.history = history
                rebuildGraph()
                // Habits now shown (or gone) leave (or join) the task list.
                if changed { Cards.shared.tasks.refresh() }
                error = nil
            } catch {
                failures += 1
                let code = (error as NSError).domain == "OpenTodo" ? (error as NSError).code : 0
                // A refusal (bad token, wrong address) shows at once; no answer only after a few tries.
                if code != 0 || (self.habits.isEmpty && failures >= 3) { self.error = OpenTodo.problem(code) }
                lastFetch = Date().addingTimeInterval(-5 * 60 + min(30, 4 * Double(failures)))
            }
        }
    }

    private func openTodoGet(_ path: String) async throws -> Any {
        guard let req = OpenTodo.request("GET", path) else { throw URLError(.userAuthenticationRequired) }
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw NSError(domain: "OpenTodo", code: code, userInfo: [NSLocalizedDescriptionKey: "HTTP \(code)"]) }
        return try JSONSerialization.jsonObject(with: data)
    }

    private func get(_ path: String, _ token: String) async throws -> Any {
        var req = URLRequest(url: URL(string: base + path)!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw NSError(domain: "TickTick", code: code, userInfo: [NSLocalizedDescriptionKey: "HTTP \(code) for \(path.prefix(20))"]) }
        return try JSONSerialization.jsonObject(with: data)
    }

    /// The check-ins response is read loosely: `[{habitId, checkins}]`, `{habitId: [checkin]}`
    /// or `[checkin with habitId]`.
    private static func history(in json: Any) -> [String: [Int: Double]] {
        var out: [String: [Int: Double]] = [:]
        func take(_ c: [String: Any], _ habitId: String?) {
            guard let id = habitId ?? c["habitId"] as? String,
                  let s = (c["stamp"] as? Int) ?? Int(c["stamp"] as? String ?? "") else { return }
            let status = c["status"] as? Int
            let v = (c["value"] as? Double) ?? (status == 2 ? 1 : 0)
            out[id, default: [:]][s] = max(out[id]?[s] ?? 0, v)
        }
        if let dict = json as? [String: Any] {
            for (key, v) in dict {
                if let list = v as? [[String: Any]] { list.forEach { take($0, key) } }
                else if let inner = v as? [String: Any] { take(inner, key) }
            }
        } else if let list = json as? [[String: Any]] {
            for entry in list {
                // `[{habitId, checkins: [checkin]}]`, which is what the Open API returns today.
                if let nested = entry["checkins"] as? [[String: Any]] {
                    nested.forEach { take($0, entry["habitId"] as? String) }
                } else {
                    take(entry, nil)
                }
            }
        }
        return out
    }
}

extension Color {
    init?(hex: String?) {
        guard var h = hex?.trimmingCharacters(in: .whitespaces), !h.isEmpty else { return nil }
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6, let v = Int(h, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }
}

struct HabitRing: View {
    let progress: Double
    let color: Color
    let width: CGFloat
    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.22), lineWidth: width)
            Circle().trim(from: 0, to: min(1, progress)).stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if progress >= 1 {
                Image(systemName: "checkmark").font(.system(size: width * 1.6, weight: .heavy)).foregroundStyle(color)
            }
        }
    }
}

struct HabitsDetail: View {
    @ObservedObject var h: Habits
    @ObservedObject var tasks: TickTickTasks
    var body: some View {
        DetailCard(title: OpenTodo.serviceName, action: ("Open \(OpenTodo.serviceName)", {
            if OpenTodo.isOn, let url = OpenTodo.baseURL { Links.open(url) } else { Apps.open("com.TickTick.task.mac") }
        })) {
            if let p = tasks.problem, OpenTodo.isOn {
                Text(p).font(.system(size: 12)).foregroundStyle(.orange)
            }
            if !tasks.doneDays.isEmpty, h.error == nil {
                combined
            } else {
                separate
            }
        }
    }

    /// OpenTodo: today's tasks, today's habits, then everything done (completing a habit
    /// day writes a completed task there, so the grid counts both).
    @ViewBuilder private var combined: some View {
        if tasks.loaded { TaskList(tasks: tasks) }
        if !h.habits.isEmpty {
            Divider().opacity(0.5)
            HStack(spacing: 6) {
                Text("Habits").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                if !h.todays.isEmpty {
                    Text("\(h.todays.count - h.leftToday)/\(h.todays.count) today")
                        .font(.system(size: 11)).foregroundStyle(h.leftToday == 0 ? Color.green : Color.secondary)
                }
            }
            let week = Habits.lastDays(7)
            ForEach(h.habits) { habit in HabitRow(h: h, habit: habit, week: week) }
            if let e = h.saveError {
                Text(e).font(.system(size: 11)).foregroundStyle(.orange).transition(.opacity)
            }
        }
        Divider().opacity(0.5)
        Text("Done").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
        let days = tasks.doneDays
        HStack(spacing: 18) {
            stat("\(tasks.doneToday)", "done today")
            stat("\(days.suffix(7).reduce(0) { $0 + $1.count })", "last 7 days")
            stat("\(Self.streak(days))", Self.streak(days) == 1 ? "day streak" : "days streak")
        }
        ContributionGraph(days: days, key: "graphYear.tasks")
    }

    /// TickTick (and OpenTodo before its first read): tasks, then the habits' own graph.
    @ViewBuilder private var separate: some View {
            if h.error == nil, tasks.loaded {
                TaskList(tasks: tasks)
                Divider().opacity(0.5)
                Text(h.habits.isEmpty && !tasks.doneDays.isEmpty ? "Completed" : "Habits")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            }
            if let e = h.error {
                Text(e.hasPrefix("Connect ") ? "\(e) in Dockyard Settings → Accounts to see your habits." : e)
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            } else if h.habits.isEmpty, !tasks.doneDays.isEmpty {
                // No habits: what got done, like the habits' graph.
                let days = tasks.doneDays
                HStack(spacing: 18) {
                    stat("\(tasks.doneToday)", "done today")
                    stat("\(days.suffix(7).reduce(0) { $0 + $1.count })", "last 7 days")
                    stat("\(Self.streak(days))", Self.streak(days) == 1 ? "day streak" : "days streak")
                }
                ContributionGraph(days: days, key: "graphYear.tasks")
            } else if h.habits.isEmpty {
                Text("No active habits.").font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 18) {
                    stat("\(h.doneCount)/\(h.habits.count)", "today")
                    stat("\(h.streak)", h.streak == 1 ? "day streak" : "days streak")
                    stat("\(h.days.filter { $0.count > 0 }.count)", "active days")
                }
                ContributionGraph(days: h.days, key: "graphYear.habits")
            }
            let week = Habits.lastDays(7)
            ForEach(h.habits) { habit in
                HabitRow(h: h, habit: habit, week: week)
            }
            if let e = h.saveError {
                Text(e).font(.system(size: 11)).foregroundStyle(.orange).transition(.opacity)
            }
    }

    /// Days in a row (up to today, or yesterday while today is still empty) with something done.
    private static func streak(_ days: [GitHub.Day]) -> Int {
        var run = 0
        for (i, d) in days.reversed().enumerated() {
            if d.count > 0 { run += 1 } else if i > 0 { break }
        }
        return run
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.system(size: 18, weight: .bold, design: .rounded))
            Text(label).font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}

/// Today's and overdue tasks: click a circle to complete one.
private struct TaskList: View {
    @ObservedObject var tasks: TickTickTasks
    private let shown = 6
    /// The task open in the editor, if any.
    @State private var open: String?
    /// "+N more" was clicked: every task shows.
    @State private var showAll = false

    var body: some View {
        let items = tasks.items
        Text("Tasks").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
        if items.isEmpty {
            Label("All done", systemImage: "checkmark.circle.fill")
                .font(.system(size: 12)).foregroundStyle(.green)
        }
        ForEach(items.prefix(showAll ? items.count : shown)) { task in
            VStack(alignment: .leading, spacing: 6) {
                TaskRow(tasks: tasks, task: task, isOpen: open == task.id) {
                    withAnimation(.easeOut(duration: 0.15)) { open = open == task.id ? nil : task.id }
                }
                if open == task.id {
                    TaskEditor(tasks: tasks, task: task) {
                        withAnimation(.easeOut(duration: 0.15)) { open = nil }
                    }
                    .transition(.opacity)
                }
            }
            .transition(.opacity.combined(with: .move(edge: .leading)))
        }
        if items.count > shown {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { showAll.toggle() }
            } label: {
                Text(showAll ? "Show less" : "+\(items.count - shown) more")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(showAll ? "Show the first \(shown) tasks only" : "Show every task")
        }
        AddTaskRow(tasks: tasks)
        if let gone = tasks.deleted {
            HStack(spacing: 6) {
                Text("Deleted \u{201C}\(gone.title)\u{201D}").lineLimit(1).foregroundStyle(.secondary)
                Button("Undo") { tasks.undoDelete() }.buttonStyle(.plain).foregroundStyle(.blue)
            }
            .font(.system(size: 11))
            .transition(.opacity)
        }
        if let e = tasks.saveError {
            Text(e).font(.system(size: 11)).foregroundStyle(.orange).transition(.opacity)
        }
    }
}

/// One task: the circle completes it; on hover a trash icon deletes it (with Undo).
private struct TaskRow: View {
    @ObservedObject var tasks: TickTickTasks
    let task: TickTickTask
    var isOpen = false
    /// Opens or closes the task's note and editor.
    var onOpen: () -> Void = {}
    @State private var hover = false

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Button { tasks.complete(task) } label: {
                Image(systemName: "circle").font(.system(size: 15)).foregroundStyle(taskColor(task.priority))
            }
            .buttonStyle(.plain)
            .padding(.top, 0.5)
            .help("Complete")
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 2) {
                    // Two lines, four once open: the row is the title's, nothing sits beside it.
                    Text(task.title).font(.system(size: 13)).lineLimit(isOpen ? 4 : 2)
                        .fixedSize(horizontal: false, vertical: true)
                    let tags = task.labels.compactMap { tasks.labels[$0] }
                    let hasNote = !task.notes.isEmpty && !isOpen
                    if when(task) != nil || !tags.isEmpty || hasNote {
                        HStack(spacing: 4) {
                            if let when = when(task) {
                                Text(when).font(.system(size: 10)).foregroundStyle(task.overdue ? .red : .secondary)
                                    .fixedSize()
                            }
                            if hasNote {
                                Image(systemName: "note.text").font(.system(size: 9.5)).foregroundStyle(.secondary)
                                    .help("Has a note")
                            }
                            ForEach(tags, id: \.id) { TagChip(label: $0) }
                        }
                        .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isOpen ? "Close" : (tasks.canEdit ? "Show and edit" : "Show the note"))
        }
        // The trash shows over the row's end on hover, so it takes no width the rest of the time.
        .overlay(alignment: .topTrailing) {
            if hover {
                Button { tasks.delete(task) } label: {
                    Image(systemName: "trash").font(.system(size: 12)).foregroundStyle(.secondary)
                        .frame(width: 22, height: 20)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.adaptive(dark: 0.16, light: 0.97)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Delete")
                .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }

    /// "Overdue · 8 Dec", a time, or "Today"; nothing for an undated task.
    private func when(_ task: TickTickTask) -> String? {
        guard let due = task.due else { return nil }
        if task.overdue { return "Overdue · " + due.formatted(.dateTime.day().month(.abbreviated)) }
        return task.allDay ? "Today" : due.formatted(date: .omitted, time: .shortened)
    }

}

/// An OpenTodo label in its own colour: a tinted capsule with the name.
private struct TagChip: View {
    let label: OpenTodoLabel
    var body: some View {
        let color = Color(hex: label.color) ?? .secondary
        Text(label.name)
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.18)))
            .layoutPriority(-1)
    }
}

/// An open task: its note, and (with OpenTodo) its title, note and date to change.
private struct TaskEditor: View {
    @ObservedObject var tasks: TickTickTasks
    let task: TickTickTask
    let close: () -> Void
    @State private var editing = false
    @State private var title = ""
    @State private var notes = ""
    @State private var hasDate = false
    @State private var hasTime = false
    @State private var date = Date()

    var body: some View {
        if editing {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Title", text: $title)
                    .textFieldStyle(.roundedBorder).font(.system(size: 12))
                TextEditor(text: $notes)
                    .font(.system(size: 12))
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .frame(height: 80)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.ink.opacity(0.07)))
                    .overlay(alignment: .topLeading) {
                        if notes.isEmpty {
                            Text("Note").font(.system(size: 12)).foregroundStyle(.tertiary).padding(.horizontal, 9).padding(.vertical, 4)
                                .allowsHitTesting(false)
                        }
                    }
                HStack(spacing: 4) {
                    chip("Today") { setDay(0) }
                    chip("Tomorrow") { setDay(1) }
                    chip("Next week") { setDay(7) }
                    chip("No date") { hasDate = false }
                }
                if hasDate {
                    HStack(spacing: 8) {
                        DatePicker("", selection: $date, displayedComponents: hasTime ? [.date, .hourAndMinute] : [.date])
                            .labelsHidden().datePickerStyle(.field).font(.system(size: 12))
                        Toggle("Time", isOn: $hasTime).toggleStyle(.checkbox).font(.system(size: 11))
                        Spacer(minLength: 0)
                    }
                } else {
                    Text("No date").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Cancel") { finish() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Save") {
                        tasks.update(task, title: title, notes: notes, due: hasDate ? date : nil, allDay: !hasTime)
                        finish()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .font(.system(size: 12))
            }
            .padding(.leading, 25)
            .onAppear { CardPopover.shared.beginEditing() }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if task.notes.isEmpty {
                    Text("No note").font(.system(size: 11)).foregroundStyle(.tertiary)
                } else {
                    Text((try? AttributedString(markdown: task.notes,
                                                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(task.notes))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineLimit(12)
                }
                if tasks.canEdit {
                    Button { start() } label: {
                        Label("Edit", systemImage: "pencil").font(.system(size: 11))
                    }
                    .buttonStyle(.plain).foregroundStyle(.blue)
                }
            }
            .padding(.leading, 25)
        }
    }

    private func chip(_ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(name).font(.system(size: 10.5))
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(Capsule().fill(Color.ink.opacity(0.1)))
        }
        .buttonStyle(.plain)
    }

    private func setDay(_ offset: Int) {
        let cal = Calendar.current
        let base = cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: Date()))!
        if hasTime, hasDate {
            let c = cal.dateComponents([.hour, .minute], from: date)
            date = cal.date(bySettingHour: c.hour ?? 9, minute: c.minute ?? 0, second: 0, of: base) ?? base
        } else {
            date = base
        }
        hasDate = true
    }

    private func start() {
        title = task.title
        notes = task.notes
        hasDate = task.due != nil
        hasTime = task.due != nil && !task.allDay
        date = task.due ?? Calendar.current.startOfDay(for: Date())
        editing = true
    }

    private func finish() {
        editing = false
        CardPopover.shared.endEditing()
        close()
    }
}

/// TickTick's priority colours: high red, medium orange, low blue, none grey.
private func taskColor(_ priority: Int) -> Color {
    switch priority {
    case 5...: return .red
    case 3..<5: return .orange
    case 1..<3: return .blue
    default: return .secondary
    }
}

/// One habit: click the row to check in today, or a square to check in that day.
private struct HabitRow: View {
    @ObservedObject var h: Habits
    let habit: Habits.Habit
    let week: [Date]
    @State private var hover = false

    private static let weekday: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEEE d MMM"
        return f
    }()

    var body: some View {
        HStack(spacing: 10) {
            Button { h.toggle(habit) } label: {
                HStack(spacing: 10) {
                    HabitRing(progress: habit.value / max(habit.goal, 0.001), color: habit.color, width: 3)
                        .frame(width: 20, height: 20)
                        .opacity(h.pending.contains("\(habit.id)@\(Habits.todayStamp)") ? 0.5 : 1)
                    Text(habit.name).font(.system(size: 13, weight: .medium)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .strikethrough(habit.done, color: .secondary)
                        .foregroundStyle(habit.done ? .secondary : .primary)
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScale())
            .help(habit.done ? "Undo today's check-in" : "Check in for today")

            // The last seven days, today on the right. Each square is a button.
            HStack(spacing: 3) {
                ForEach(week, id: \.self) { day in
                    DaySquare(done: h.isDone(habit, on: day), color: habit.color,
                              pending: h.pending.contains("\(habit.id)@\(Habits.stamp(day))"),
                              today: Calendar.current.isDateInToday(day)) { h.toggle(habit, on: day) }
                        .help("\(Self.weekday.string(from: day)): \(h.isDone(habit, on: day) ? "done (click to undo)" : "click to check in")")
                }
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.ink.opacity(hover ? 0.07 : 0)))
        .padding(.horizontal, -6)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }
}

private struct DaySquare: View {
    let done: Bool
    let color: Color
    let pending: Bool
    let today: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(done ? color : (hover ? Color.ink.opacity(0.22) : CardStyle.emptyCell))
                .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(Color.ink.opacity(today ? 0.45 : (hover ? 0.3 : 0)), lineWidth: 1))
                .frame(width: 13, height: 13)
                .opacity(pending ? 0.5 : 1)
                .scaleEffect(hover ? 1.15 : 1)
                .contentShape(Rectangle().inset(by: -1.5))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: hover)
    }
}

/// "+ Add a task": a box that adds an undated task to the Inbox, with flags for TickTick's
/// high, medium and low importance. While it's open the mini window takes the keyboard;
/// Enter adds and keeps the box for the next one, Esc closes it.
private struct AddTaskRow: View {
    @ObservedObject var tasks: TickTickTasks
    @State private var open = false
    @State private var text = ""
    /// TickTick's 5 high, 3 medium, 1 low, or 0 none.
    @State private var priority = 0
    @FocusState private var focused: Bool

    var body: some View {
        if open {
            HStack(spacing: 10) {
                Image(systemName: "plus.circle").font(.system(size: 15)).foregroundStyle(taskColor(priority))
                TextField("New task in \(tasks.addTarget.name)", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($focused)
                    .onSubmit(add)
                    .onExitCommand(perform: close)
                HStack(spacing: 2) {
                    ForEach([(5, "High"), (3, "Medium"), (1, "Low")], id: \.0) { level, name in
                        Button {
                            priority = priority == level ? 0 : level
                            focused = true
                        } label: {
                            Image(systemName: priority == level ? "flag.fill" : "flag")
                                .font(.system(size: 11))
                                .foregroundStyle(taskColor(level))
                                .opacity(priority == 0 || priority == level ? 1 : 0.4)
                                .frame(width: 20, height: 20)
                                .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(Color.ink.opacity(priority == level ? 0.12 : 0)))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(priority == level ? "\(name) importance (click to clear)" : "\(name) importance")
                    }
                }
            }
            .onAppear {
                CardPopover.shared.beginEditing()
                DispatchQueue.main.async { focused = true }
            }
        } else {
            Button { open = true } label: {
                Label("Add a task", systemImage: "plus")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func add() {
        let title = text, level = priority
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        text = ""
        priority = 0
        focused = true
        tasks.add(title, priority: level) { back in
            if text.isEmpty { text = back; priority = level }
        }
    }

    private func close() {
        open = false
        text = ""
        priority = 0
        CardPopover.shared.endEditing()
    }
}
