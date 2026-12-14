// Tickets from Jira Cloud and YouTrack: the issues a query finds (by default, yours that
// are still open). The card draws them as a tiny kanban board, one column per status and
// one square per ticket in the status colour; the mini window lists them by status.
import AppKit
import SwiftUI

enum TicketSource: String {
    case jira, youtrack
    var name: String { self == .jira ? "Jira" : "YouTrack" }
}

struct Ticket: Identifiable, Equatable {
    struct Tag: Equatable { let name: String; let color: Color }

    var id: String { key }
    let key: String
    let summary: String
    let url: URL?
    let status: String
    let statusColor: Color
    /// Where the status sits on the board, left to right (to-do states first, done last).
    let statusOrder: Double
    let type: String
    let tags: [Tag]
    let updated: Date?

    var isBug: Bool { ["bug", "defect", "anomalie", "incident"].contains { type.lowercased().contains($0) } }
    var recentlyUpdated: Bool { updated.map { Date().timeIntervalSince($0) < 24 * 3600 } ?? false }

    /// An SF Symbol and colour for the issue type.
    var typeIcon: (String, Color) {
        let t = type.lowercased()
        if isBug { return ("ladybug.fill", .red) }
        if t.contains("epic") { return ("bolt.fill", .purple) }
        if t.contains("story") || t.contains("récit") { return ("bookmark.fill", .green) }
        if t.contains("feature") || t.contains("enhancement") || t.contains("amélioration") { return ("sparkles", .yellow) }
        if t.contains("sub") { return ("square.on.square", .blue) }
        return ("checkmark.square.fill", .blue)
    }
}

/// The open issues of one tracker, read every five minutes.
@MainActor
final class Tickets: ObservableObject {
    let source: TicketSource
    @Published private(set) var items: [Ticket] = []
    @Published private(set) var error: String?
    @Published private(set) var loaded = false
    private var lastFetch = Date.distantPast
    private var failures = 0
    /// Jira Cloud's site id, for scoped tokens (which go through api.atlassian.com).
    private var jiraCloudID: (site: String, id: String)?

    init(source: TicketSource) { self.source = source }

    var bugCount: Int { items.filter(\.isBug).count }

    /// The board's columns: tickets grouped by status, in board order.
    var columns: [TicketColumn] {
        var groups: [String: [Ticket]] = [:]
        for t in items { groups[t.status, default: []].append(t) }
        return groups.values
            .sorted { ($0[0].statusOrder, $0[0].status) < ($1[0].statusOrder, $1[0].status) }
            .map { TicketColumn(status: $0[0].status, color: $0[0].statusColor, tickets: $0) }
    }

    /// The tracker's own list of the same issues, for "Open Jira".
    var filterURL: URL? {
        switch source {
        case .jira:
            guard let site = JiraAPI.site else { return nil }
            var c = URLComponents(string: site + "/issues/")
            c?.queryItems = [.init(name: "jql", value: JiraAPI.jql)]
            return c?.url
        case .youtrack:
            guard let base = YouTrackAPI.base else { return nil }
            var c = URLComponents(string: base + "/issues")
            c?.queryItems = [.init(name: "q", value: YouTrackAPI.query)]
            return c?.url
        }
    }

    func tick() {
        if Date().timeIntervalSince(lastFetch) >= 5 * 60 { refresh() }
    }

    func refresh() {
        guard !Demo.isOn else { return }
        lastFetch = Date()
        Task {
            do {
                let list: [Ticket]
                switch source {
                case .jira: list = try await fetchJira()
                case .youtrack: list = try await YouTrackAPI.fetch()
                }
                failures = 0
                error = nil
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    items = list.sorted {
                        $0.statusOrder != $1.statusOrder ? $0.statusOrder < $1.statusOrder
                            : ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast)
                    }
                }
                loaded = true
            } catch let e as TicketError {
                error = e.message
                if case .offline(_) = e {
                    failures += 1
                    lastFetch = Date().addingTimeInterval(-5 * 60 + min(30, 4 * Double(failures)))
                }
            } catch {
                self.error = "\(source.name) offline"
            }
        }
    }

    private func fetchJira() async throws -> [Ticket] {
        guard let site = JiraAPI.site else { throw TicketError.notSet("Connect Jira") }
        var api = site
        if ConfigStore.shared.config.jiraScoped {
            if jiraCloudID?.site != site { jiraCloudID = (site, try await JiraAPI.cloudID(site)) }
            api = "https://api.atlassian.com/ex/jira/" + jiraCloudID!.id
        }
        return try await JiraAPI.fetch(api: api, site: site)
    }
}

struct TicketColumn: Identifiable {
    let status: String
    let color: Color
    let tickets: [Ticket]
    var id: String { status }
}

enum TicketError: Error {
    case notSet(String), refused(String), offline(String)
    var message: String {
        switch self { case .notSet(let m), .refused(let m), .offline(let m): m }
    }
}

/// Colours like the dashboard's tags: a stable colour per name.
enum TicketColors {
    static let palette: [Color] = [.blue, .green, .yellow, .purple, .red, .orange, .pink, .cyan]
    static func forName(_ name: String) -> Color {
        var hash = 0
        for u in name.unicodeScalars { hash = Int(u.value) &+ ((hash << 5) &- hash) }
        return palette[abs(hash % palette.count)]
    }
}

// MARK: - Jira Cloud

@MainActor
enum JiraAPI {
    static let defaultJQL = "assignee = currentUser() AND statusCategory != Done ORDER BY updated DESC"

    /// "https://example.atlassian.net", or nil.
    static var site: String? {
        var s = ConfigStore.shared.config.jiraSite.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if s.isEmpty { return nil }
        if !s.lowercased().hasPrefix("http") { s = "https://" + s }
        return s
    }

    static var jql: String {
        let q = ConfigStore.shared.config.jiraJQL.trimmingCharacters(in: .whitespacesAndNewlines)
        return q.isEmpty ? defaultJQL : q
    }

    static var isConfigured: Bool {
        site != nil && !ConfigStore.shared.config.jiraEmail.isEmpty && Keychain.get(.jira) != nil
    }

    /// The site's cloud id, which scoped API tokens need.
    static func cloudID(_ site: String) async throws -> String {
        guard let url = URL(string: site + "/_edge/tenant_info") else { throw TicketError.notSet("Check the Jira site") }
        guard let (data, response) = try? await URLSession.shared.data(from: url) else { throw TicketError.offline("Jira offline") }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let id = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["cloudId"] as? String
        else { throw TicketError.refused("Not a Jira Cloud site") }
        return id
    }

    static func fetch(api: String, site: String) async throws -> [Ticket] {
        let email = ConfigStore.shared.config.jiraEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty, let token = Keychain.get(.jira) else { throw TicketError.notSet("Connect Jira") }
        var c = URLComponents(string: api + "/rest/api/3/search/jql")!
        c.queryItems = [
            .init(name: "jql", value: jql),
            .init(name: "fields", value: "summary,updated,status,issuetype,labels"),
            .init(name: "maxResults", value: "60"),
        ]
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var req = URLRequest(url: c.url!)
        req.timeoutInterval = 20
        req.setValue("Basic " + Data("\(email):\(token)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: req) else { throw TicketError.offline("Jira offline") }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        switch code {
        case 200: break
        case 401, 403: throw TicketError.refused("Jira refused the token")
        case 400:
            let msg = (json?["errorMessages"] as? [String])?.joined(separator: " ") ?? ""
            throw TicketError.refused(msg.isEmpty ? "Jira refused the JQL" : "JQL: " + msg)
        default: throw TicketError.refused("Jira error \(code)")
        }
        return (json?["issues"] as? [[String: Any]] ?? []).compactMap { issue(from: $0, site: site) }
    }

    static func issue(from i: [String: Any], site: String) -> Ticket? {
        guard let key = i["key"] as? String, let f = i["fields"] as? [String: Any] else { return nil }
        let status = f["status"] as? [String: Any]
        let category = status?["statusCategory"] as? [String: Any]
        let catKey = category?["key"] as? String ?? "new"
        let order: Double = catKey == "new" ? 0 : catKey == "done" ? 2 : 1
        return Ticket(key: key, summary: (f["summary"] as? String) ?? "",
                      url: URL(string: site + "/browse/" + key),
                      status: (status?["name"] as? String) ?? "—",
                      statusColor: color(category?["colorName"] as? String, catKey),
                      statusOrder: order,
                      type: ((f["issuetype"] as? [String: Any])?["name"] as? String) ?? "",
                      tags: (f["labels"] as? [String] ?? []).map { .init(name: $0, color: TicketColors.forName($0)) },
                      updated: date(f["updated"] as? String))
    }

    /// Jira's status category colours, brighter for the dark card.
    private static func color(_ name: String?, _ category: String) -> Color {
        switch name ?? "" {
        case "yellow": return Color(red: 1.0, green: 0.76, blue: 0.22)
        case "green": return CardStyle.green
        case "blue": return Color(red: 0.35, green: 0.6, blue: 1.0)
        case "warm-red": return .red
        case "brown": return .brown
        case "blue-gray", "medium-gray": return Color(red: 0.55, green: 0.63, blue: 0.75)
        default: return category == "done" ? CardStyle.green : category == "indeterminate" ? .yellow : .gray
        }
    }

    /// "2026-12-13T10:32:01.123+0100"
    static func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSSZ", "yyyy-MM-dd'T'HH:mm:ssZ"] {
            f.dateFormat = format
            if let d = f.date(from: s) { return d }
        }
        return nil
    }
}

// MARK: - YouTrack

@MainActor
enum YouTrackAPI {
    static let defaultQuery = "for: me #Unresolved"
    private static let fields = "id,idReadable,summary,updated,tags(name,color(background,foreground)),"
        + "customFields(name,value(name,ordinal,isResolved,color(background,foreground)))"

    /// "https://example.youtrack.cloud", or nil.
    static var base: String? {
        var s = ConfigStore.shared.config.youtrackURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix("/api") { s.removeLast(4) }
        if s.isEmpty { return nil }
        if !s.lowercased().hasPrefix("http") { s = "https://" + s }
        return s
    }

    static var query: String {
        let q = ConfigStore.shared.config.youtrackQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return q.isEmpty ? defaultQuery : q
    }

    static var isConfigured: Bool { base != nil && Keychain.get(.youtrack) != nil }

    static func fetch() async throws -> [Ticket] {
        guard let base, let token = Keychain.get(.youtrack) else { throw TicketError.notSet("Connect YouTrack") }
        var c = URLComponents(string: base + "/api/issues")!
        c.queryItems = [.init(name: "fields", value: fields), .init(name: "$top", value: "60"), .init(name: "query", value: query)]
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var req = URLRequest(url: c.url!)
        req.timeoutInterval = 20
        // A permanent token ("perm:…"), or a whole Authorization value ("Bearer …", "Basic …").
        req.setValue(token.contains(" ") ? token : "Bearer " + token, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: req) else { throw TicketError.offline("YouTrack offline") }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = try? JSONSerialization.jsonObject(with: data)
        switch code {
        case 200: break
        case 401, 403: throw TicketError.refused("YouTrack refused the token")
        case 400:
            let msg = ((json as? [String: Any])?["error_description"] as? String) ?? ""
            throw TicketError.refused(msg.isEmpty ? "YouTrack refused the query" : "Query: " + msg)
        case 404: throw TicketError.refused("No YouTrack at this address")
        default: throw TicketError.refused("YouTrack error \(code)")
        }
        return (json as? [[String: Any]] ?? []).compactMap { issue(from: $0, base: base) }
    }

    static func issue(from i: [String: Any], base: String) -> Ticket? {
        guard let key = (i["idReadable"] as? String) ?? (i["id"] as? String) else { return nil }
        let fields = i["customFields"] as? [[String: Any]] ?? []
        func field(_ names: [String]) -> [String: Any]? {
            fields.first { f in names.contains((f["name"] as? String ?? "").lowercased()) }?["value"] as? [String: Any]
        }
        // The state: the field named State (or Stage/Status), else any value that says whether it's resolved.
        let state = field(["state", "stage", "status", "état"])
            ?? fields.compactMap { $0["value"] as? [String: Any] }.first { $0["isResolved"] != nil }
        let resolved = state?["isResolved"] as? Bool ?? false
        let ordinal = (state?["ordinal"] as? NSNumber)?.doubleValue ?? 0
        let stateName = state?["name"] as? String ?? "No state"
        let type = field(["type", "issue type", "kind"])?["name"] as? String ?? ""
        let tags: [Ticket.Tag] = (i["tags"] as? [[String: Any]] ?? []).compactMap { t in
            guard let name = t["name"] as? String, !name.isEmpty else { return nil }
            return .init(name: name, color: color(t["color"] as? [String: Any]) ?? TicketColors.forName(name))
        }
        return Ticket(key: key, summary: (i["summary"] as? String) ?? "",
                      url: URL(string: base + "/issue/" + key),
                      status: stateName,
                      statusColor: color(state?["color"] as? [String: Any]) ?? TicketColors.forName(stateName),
                      statusOrder: (resolved ? 1000 : 0) + ordinal,
                      type: type, tags: tags,
                      updated: (i["updated"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) })
    }

    /// A YouTrack colour `{background, foreground}`: the background, unless it is so pale
    /// (YouTrack's "no colour") that the foreground says more on a dark card.
    private static func color(_ c: [String: Any]?) -> Color? {
        guard let bg = c?["background"] as? String else { return nil }
        let hex = bg.hasPrefix("#") ? String(bg.dropFirst()) : bg
        if hex.count == 6, let v = Int(hex, radix: 16) {
            let r = (v >> 16) & 0xff, g = (v >> 8) & 0xff, b = v & 0xff
            if r + g + b > 690 { return Color(hex: c?["foreground"] as? String) }   // near white
        }
        return Color(hex: bg)
    }
}

// MARK: - Card

/// Open tickets: how many, bugs in red, and the board.
struct TicketsCard: View {
    @ObservedObject var model: Tickets
    let h: CGFloat

    var body: some View {
        if let e = model.error, model.items.isEmpty {
            NoticeCard(symbol: "ticket", text: e.hasPrefix("Connect ") ? model.source.name : e, h: h)
                .frame(width: (h * 2.9).rounded())
        } else if model.loaded, model.items.isEmpty {
            NoticeCard(symbol: "checkmark.seal", text: "\(model.source.name): all clear", h: h)
                .frame(width: (h * 2.4).rounded())
        } else {
            let board = model.columns.map { col -> (Color, [Bool]) in (col.color, col.tickets.map(\.recentlyUpdated)) }
            HStack(spacing: h * 0.14) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(model.items.count)").font(.system(size: h * 0.4, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(Color.ink).minimumScaleFactor(0.6)
                    HStack(spacing: 3) {
                        Text(model.source.name).foregroundStyle(CardStyle.secondary)
                        if model.bugCount > 0 {
                            Label("\(model.bugCount)", systemImage: "ladybug.fill").foregroundStyle(Color.red)
                        }
                    }
                    .font(.system(size: CardStyle.text(h, 0.2, min: 8.5), weight: .medium))
                }
                .lineLimit(1)
                .fixedSize()
                // Exactly as wide as its columns, so the card holds no empty space; a very
                // long board stops at 4 card heights.
                TicketBoard(columns: board)
                    .frame(width: min(h * 4, TicketBoard.width(board, height: h * 0.72)))
            }
            .padding(.horizontal, h * 0.16)
            .padding(.vertical, h * 0.14)
            .fixedSize(horizontal: true, vertical: false)
            .frame(minWidth: (h * 1.6).rounded())
        }
    }
}

/// A tiny kanban board: one column of squares per status, left to right in workflow order.
/// A status with many tickets takes several columns; empty slots are faintly drawn so the
/// columns read as lanes. Tickets updated in the last day glow, like today in the graphs.
struct TicketBoard: View {
    /// Per status: its colour, and per ticket whether it was updated recently.
    let columns: [(Color, [Bool])]
    var rows = 6

    /// Squares and gaps for a board this tall.
    private static func metrics(_ height: CGFloat, rows: Int) -> (gap: CGFloat, cell: CGFloat, laneGap: CGFloat) {
        let gap = max(1, height / 26)
        return (gap, (height - gap * CGFloat(rows - 1)) / CGFloat(rows), gap * 2.5)
    }

    private static func lanes(_ count: Int, rows: Int) -> Int { max(1, Int((Double(count) / Double(rows)).rounded(.up))) }

    /// The width the board needs to draw every column at this height.
    static func width(_ columns: [(Color, [Bool])], height: CGFloat, rows: Int = 6) -> CGFloat {
        guard !columns.isEmpty else { return 0 }
        let m = metrics(height, rows: rows)
        let lanes = columns.reduce(0) { $0 + Self.lanes($1.1.count, rows: rows) }
        return CGFloat(lanes) * m.cell + CGFloat(lanes - columns.count) * m.gap + CGFloat(columns.count - 1) * m.laneGap
    }

    var body: some View {
        Canvas { g, size in
            let (gap, cell, laneGap) = Self.metrics(size.height, rows: rows)
            var x: CGFloat = 0
            for (color, tickets) in columns {
                let lanes = Self.lanes(tickets.count, rows: rows)
                for lane in 0..<lanes {
                    guard x + cell <= size.width + 0.5 else { return }   // rounding slack
                    for row in 0..<rows {
                        let i = lane * rows + row
                        let rect = CGRect(x: x, y: CGFloat(row) * (cell + gap), width: cell, height: cell)
                        let path = Path(roundedRect: rect, cornerRadius: cell * 0.25)
                        if i < tickets.count {
                            if tickets[i] {
                                var glow = g
                                glow.addFilter(.shadow(color: color.opacity(0.9), radius: cell * 0.7))
                                glow.fill(path, with: .color(color))
                            } else {
                                g.fill(path, with: .color(color.opacity(0.85)))
                            }
                        } else {
                            g.fill(path, with: .color(CardStyle.emptyCell))
                        }
                    }
                    x += cell + gap
                }
                x += laneGap - gap
            }
        }
    }
}

// MARK: - Mini window

struct TicketsDetail: View {
    @ObservedObject var model: Tickets
    /// The status picked in the chips, or nil for every ticket.
    @State private var status: String?
    @State private var showAll = false
    private let shown = 8

    private var openAction: (label: String, run: () -> Void)? {
        guard let url = model.filterURL else { return nil }
        return (label: "Open \(model.source.name)", run: { _ = NSWorkspace.shared.open(url) })
    }

    var body: some View {
        let columns = model.columns
        let list = model.items.filter { status == nil || $0.status == status }
        DetailCard(title: model.source.name + (model.items.isEmpty ? "" : " · \(model.items.count) open"),
                   action: openAction) {
            if let e = model.error {
                Text(e.hasPrefix("Connect ") ? "\(e) in Dockyard Settings → Accounts." : e)
                    .font(.system(size: 12)).foregroundStyle(e.hasPrefix("Connect ") ? Color.secondary : Color.orange)
            }
            if model.loaded, model.items.isEmpty, model.error == nil {
                Label("Nothing open", systemImage: "checkmark.seal.fill").font(.system(size: 12)).foregroundStyle(.green)
            }
            if !columns.isEmpty {
                // The board's statuses: click one to see only its tickets.
                FlowLayout(spacing: 5) {
                    ForEach(columns) { col in
                        Button {
                            withAnimation(.easeOut(duration: 0.15)) { status = status == col.status ? nil : col.status }
                        } label: {
                            HStack(spacing: 4) {
                                Text(col.status)
                                Text("\(col.tickets.count)").monospacedDigit().opacity(0.7)
                            }
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(col.color)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Capsule().fill(col.color.opacity(status == col.status ? 0.35 : 0.16)))
                            .overlay(Capsule().strokeBorder(col.color.opacity(status == col.status ? 0.8 : 0), lineWidth: 1))
                            .opacity(status == nil || status == col.status ? 1 : 0.45)
                        }
                        .buttonStyle(.plain)
                        .help(status == col.status ? "Show every ticket" : "Show only \(col.status)")
                    }
                }
                Divider().opacity(0.5)
            }
            ForEach(list.prefix(showAll ? list.count : shown)) { t in
                TicketRow(ticket: t, showStatus: status == nil)
            }
            if list.count > shown {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { showAll.toggle() }
                } label: {
                    Text(showAll ? "Show less" : "+\(list.count - shown) more")
                        .font(.system(size: 11)).foregroundStyle(.secondary).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// One ticket: type icon, key, how long ago it changed, summary, then status and tags.
/// Click to open it in the browser.
private struct TicketRow: View {
    let ticket: Ticket
    let showStatus: Bool
    @State private var hover = false

    var body: some View {
        Button {
            if let url = ticket.url { NSWorkspace.shared.open(url) }
        } label: {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: ticket.typeIcon.0).font(.system(size: 12)).foregroundStyle(ticket.typeIcon.1)
                    .frame(width: 16).padding(.top, 1)
                    .help(ticket.type)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(ticket.key).font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        if let updated = ticket.updated {
                            Text(updated, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                                .font(.system(size: 10)).foregroundStyle(ticket.recentlyUpdated ? Color.primary.opacity(0.8) : Color.secondary)
                        }
                    }
                    Text(ticket.summary).font(.system(size: 12.5)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if showStatus || !ticket.tags.isEmpty {
                        HStack(spacing: 4) {
                            if showStatus { TicketChip(name: ticket.status, color: ticket.statusColor, strong: true) }
                            ForEach(ticket.tags, id: \.name) { TicketChip(name: $0.name, color: $0.color) }
                        }
                        .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.ink.opacity(hover ? 0.07 : 0)))
            .padding(.horizontal, -6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Open \(ticket.key)")
    }
}

/// A status or tag in its colour: a tinted capsule with the name.
private struct TicketChip: View {
    let name: String
    let color: Color
    var strong = false
    var body: some View {
        Text(name)
            .font(.system(size: 9.5, weight: strong ? .semibold : .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(strong ? 0.24 : 0.16)))
            .layoutPriority(strong ? 1 : -1)
    }
}

/// Lays its children out in rows, wrapping to the next row when one is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 268
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += row + spacing; row = 0 }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            row = max(row, size.height)
        }
        return CGSize(width: min(width, maxX), height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}
