// GitHub contributions as a heatmap, plus unread notifications.
//
// With a token (Settings → Accounts) it uses the GraphQL and notifications APIs.
// Without one, it reads the public contribution graph of the username in Settings.
import AppKit
import SwiftUI

enum GitHubError: Error { case badToken }

@MainActor
final class GitHub: ObservableObject {
    struct Day { let date: String; let count: Int; let level: Int }

    @Published var login = ""
    @Published var days: [Day] = []
    @Published var notifications: Int?
    @Published var error: String?
    private var lastFetch = Date.distantPast

    var today: Int { days.last?.count ?? 0 }
    var total: Int { days.reduce(0) { $0 + $1.count } }
    var streak: Int {
        var d = days[...]
        if d.last?.level == 0 { d = d.dropLast() }   // today isn't over yet
        return d.reversed().prefix { $0.level > 0 }.count
    }

    func tick() {
        if Date().timeIntervalSince(lastFetch) >= 10 * 60 { refresh() }
    }

    func refresh() {
        guard !Demo.isOn else { return }
        lastFetch = Date()
        Task {
            do {
                if let token = Keychain.get(.github) {
                    try await loadWithToken(token)
                } else if let user = Optional(ConfigStore.shared.config.githubUser), !user.isEmpty {
                    login = user
                    notifications = nil
                    try await loadPublic(user)
                } else {
                    error = "Add your GitHub username"
                    return
                }
                error = nil
            } catch GitHubError.badToken {
                self.error = "GitHub token not accepted: check it in Settings → Accounts"
            } catch {
                self.error = "GitHub offline"
                lastFetch = Date().addingTimeInterval(-9 * 60)
            }
        }
    }

    /// Pulls a token from the GitHub CLI if you're signed in there.
    nonisolated static func tokenFromGHCLI() -> String? {
        for path in ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"] where FileManager.default.fileExists(atPath: path) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = ["auth", "token"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = Pipe()
            guard (try? p.run()) != nil else { continue }
            p.waitUntilExit()
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if p.terminationStatus == 0, let out, !out.isEmpty { return out }
        }
        return nil
    }

    private func loadWithToken(_ token: String) async throws {
        let query = """
        { viewer { login contributionsCollection { contributionCalendar { weeks { contributionDays {
          date contributionCount contributionLevel } } } } } }
        """
        var req = URLRequest(url: URL(string: "https://api.github.com/graphql")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["query": query])
        let (data, response) = try await URLSession.shared.data(for: req)
        if [401, 403].contains((response as? HTTPURLResponse)?.statusCode) { throw GitHubError.badToken }
        struct R: Decodable {
            struct D: Decodable { let viewer: V }
            struct V: Decodable { let login: String; let contributionsCollection: C }
            struct C: Decodable { let contributionCalendar: Cal }
            struct Cal: Decodable { let weeks: [W] }
            struct W: Decodable { let contributionDays: [Day] }
            struct Day: Decodable { let date: String; let contributionCount: Int; let contributionLevel: String }
            let data: D
        }
        let r = try JSONDecoder().decode(R.self, from: data)
        let levels = ["NONE": 0, "FIRST_QUARTILE": 1, "SECOND_QUARTILE": 2, "THIRD_QUARTILE": 3, "FOURTH_QUARTILE": 4]
        login = r.data.viewer.login
        days = r.data.viewer.contributionsCollection.contributionCalendar.weeks.flatMap(\.contributionDays).map {
            Day(date: $0.date, count: $0.contributionCount, level: levels[$0.contributionLevel] ?? 0)
        }

        var n = URLRequest(url: URL(string: "https://api.github.com/notifications?per_page=50")!)
        n.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (nd, _) = try await URLSession.shared.data(for: n)
        notifications = (try? JSONSerialization.jsonObject(with: nd) as? [Any])?.count
    }

    /// The public profile graph: <td data-date=… data-level=…> cells and <tool-tip> counts.
    private func loadPublic(_ user: String) async throws {
        guard let url = URL(string: "https://github.com/users/\(user)/contributions") else { return }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let html = String(decoding: data, as: UTF8.self)

        var counts: [String: Int] = [:]
        for m in html.matches(of: #/<tool-tip[^>]*for="([^"]+)"[^>]*>([^<]*)<\/tool-tip>/#) {
            counts[String(m.1)] = Int(m.2.prefix { $0.isNumber }) ?? 0
        }
        var out: [Day] = []
        for m in html.matches(of: #/<td[^>]*ContributionCalendar-day[^>]*>/#) {
            let tag = String(m.0)
            guard let date = tag.firstMatch(of: #/data-date="([0-9-]+)"/#)?.1,
                  let level = tag.firstMatch(of: #/data-level="(\d)"/#)?.1 else { continue }
            let id = tag.firstMatch(of: #/id="([^"]+)"/#).map { String($0.1) } ?? ""
            out.append(Day(date: String(date), count: counts[id] ?? 0, level: Int(level) ?? 0))
        }
        days = out.sorted { $0.date < $1.date }
    }
}

/// Contribution squares on a card, newest week on the right: as many weeks as fit, up to
/// about three months.
struct Heatmap: View {
    let days: [GitHub.Day]
    let rows: Int = 7
    static let maxWeeks = 13

    var body: some View {
        Canvas { g, size in
            let gap = max(1, size.height / 26)
            let cell = (size.height - gap * CGFloat(rows - 1)) / CGFloat(rows)
            let columns = min(Self.maxWeeks, Int((size.width + gap) / (cell + gap)))
            guard !days.isEmpty, columns > 0 else { return }
            // Align weeks so the last column ends on today (weeks start on Sunday).
            let lastWeekday = Self.weekday(days.last!.date)
            let total = (columns - 1) * rows + lastWeekday + 1
            let shown = days.suffix(total)
            let start = total - shown.count
            let x0 = size.width - CGFloat(columns) * (cell + gap) + gap
            for (i, day) in shown.enumerated() {
                let k = i + start
                let rect = CGRect(x: x0 + CGFloat(k / rows) * (cell + gap), y: CGFloat(k % rows) * (cell + gap), width: cell, height: cell)
                let path = Path(roundedRect: rect, cornerRadius: cell * 0.25)
                if i == shown.count - 1, day.level > 0 {
                    // Today glows when there's something on it.
                    var glow = g
                    glow.addFilter(.shadow(color: Self.color(4).opacity(0.9), radius: cell * 0.8))
                    glow.fill(path, with: .color(Self.color(day.level)))
                } else {
                    g.fill(path, with: .color(Self.color(day.level)))
                }
                if i == shown.count - 1 {
                    g.stroke(Path(roundedRect: rect.insetBy(dx: -0.5, dy: -0.5), cornerRadius: cell * 0.3),
                             with: .color(Color.ink.opacity(0.55)), lineWidth: max(0.5, cell * 0.12))
                }
            }
        }
    }

    static func color(_ level: Int) -> Color {
        switch level {
        case 1: Color(red: 0.05, green: 0.27, blue: 0.16)
        case 2: Color(red: 0.0, green: 0.43, blue: 0.2)
        case 3: Color(red: 0.15, green: 0.65, blue: 0.25)
        case 4: Color(red: 0.22, green: 0.83, blue: 0.33)
        default: CardStyle.emptyCell
        }
    }

    static func weekday(_ date: String) -> Int {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        df.timeZone = TimeZone(identifier: "UTC")
        guard let d = df.date(from: date) else { return 6 }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.component(.weekday, from: d) - 1   // Sunday = 0
    }
}

struct GitHubDetail: View {
    @ObservedObject var gh: GitHub
    var body: some View {
        DetailCard(title: gh.login.isEmpty ? "GitHub" : "GitHub · \(gh.login)",
                   action: ("Open GitHub", { Apps.open(url: gh.notifications != nil ? "https://github.com/notifications" : "https://github.com/\(gh.login)") })) {
            if let e = gh.error {
                Text(e == "Add your GitHub username" ? "Add your GitHub username or a token in Dockyard Settings → Accounts." : e)
                    .fixedSize(horizontal: false, vertical: true)
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            HStack(spacing: 18) {
                stat("\(gh.today)", "today")
                stat("\(gh.streak)", gh.streak == 1 ? "day streak" : "days streak")
                stat("\(gh.total)", "past year")
                if let n = gh.notifications { stat("\(n)", "unread") }
            }
            ContributionGraph(days: gh.days, key: "graphYear.github")
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.system(size: 18, weight: .bold, design: .rounded))
            Text(label).font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}

/// The graph in a mini window: the last three months, or the past year when expanded
/// (two rows of half a year, so the squares stay big enough to read). The choice is kept.
struct ContributionGraph: View {
    let days: [GitHub.Day]
    @AppStorage private var year: Bool
    /// The mini window's content width (DetailCard is 300 pt with 16 pt padding).
    private let width: CGFloat = 268

    init(days: [GitHub.Day], key: String) {
        self.days = days
        _year = AppStorage(wrappedValue: false, key)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(year ? "Past year" : "Last 3 months")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { year.toggle() }
                } label: {
                    HStack(spacing: 3) {
                        Text(year ? "Show 3 months" : "Show year")
                        Image(systemName: year ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .bold))
                    }
                }
                .buttonStyle(.link).font(.system(size: 11))
            }
            if year {
                let weeks = Self.columns(days, count: 54)
                grid(Array(weeks[..<27]), gap: 2)
                grid(Array(weeks[27...]), gap: 2)
            } else {
                grid(Self.columns(days, count: Heatmap.maxWeeks), gap: 3)
            }
        }
    }

    private static let labelHeight: CGFloat = 13

    private func grid(_ columns: [[GitHub.Day?]], gap: CGFloat) -> some View {
        let n = CGFloat(max(1, columns.count))
        let cell = ((width - gap * (n - 1)) / n).rounded(.down)
        let today = days.last?.date
        return Canvas { g, _ in
            var lastLabelX = -CGFloat.infinity
            var lastMonth = ""
            for (c, column) in columns.enumerated() {
                let x = CGFloat(c) * (cell + gap)
                // Month name over the first week of each month.
                if let first = column.first(where: { $0 != nil }) ?? nil {
                    let month = String(first.date.dropFirst(5).prefix(2))
                    if month != lastMonth {
                        if !lastMonth.isEmpty || c == 0, x - lastLabelX >= 26, x + 20 <= width, let name = Self.monthName(month) {
                            g.draw(Text(name).font(.system(size: 9, weight: .medium)).foregroundColor(.secondary),
                                   at: CGPoint(x: x, y: 0), anchor: .topLeading)
                            lastLabelX = x
                        }
                        lastMonth = month
                    }
                }
                for (r, day) in column.enumerated() {
                    guard let day else { continue }
                    let rect = CGRect(x: x, y: Self.labelHeight + CGFloat(r) * (cell + gap), width: cell, height: cell)
                    let path = Path(roundedRect: rect, cornerRadius: cell * 0.25)
                    if day.date == today {
                        if day.level > 0 {
                            var glow = g
                            glow.addFilter(.shadow(color: Heatmap.color(4).opacity(0.9), radius: cell * 0.6))
                            glow.fill(path, with: .color(Heatmap.color(day.level)))
                        } else {
                            g.fill(path, with: .color(Heatmap.color(0)))
                        }
                        g.stroke(Path(roundedRect: rect.insetBy(dx: -0.5, dy: -0.5), cornerRadius: cell * 0.3),
                                 with: .color(Color.ink.opacity(0.55)), lineWidth: max(0.75, cell * 0.1))
                    } else {
                        g.fill(path, with: .color(Heatmap.color(day.level)))
                    }
                }
            }
        }
        .frame(width: width, height: Self.labelHeight + cell * 7 + gap * 6)
    }

    /// The last `count` weeks as columns of seven days (Sunday first), ending with today's
    /// week; days before the data starts or after today are nil.
    static func columns(_ days: [GitHub.Day], count: Int) -> [[GitHub.Day?]] {
        var out = Array(repeating: [GitHub.Day?](repeating: nil, count: 7), count: count)
        guard let last = days.last else { return out }
        let total = (count - 1) * 7 + Heatmap.weekday(last.date) + 1
        let shown = days.suffix(total)
        let start = total - shown.count
        for (i, day) in shown.enumerated() { out[(i + start) / 7][(i + start) % 7] = day }
        return out
    }

    private static func monthName(_ mm: String) -> String? {
        guard let m = Int(mm), (1...12).contains(m) else { return nil }
        return DateFormatter().shortMonthSymbols[m - 1]
    }
}
