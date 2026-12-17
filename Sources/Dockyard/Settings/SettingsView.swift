import SwiftUI
import AppKit
import ServiceManagement
import UniformTypeIdentifiers

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, apps, widgets, accounts, weather
    var id: String { rawValue }
}

@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?
    private let selection = SettingsSelection()

    func show(tab: SettingsTab? = nil) {
        if let tab { selection.tab = tab }
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(selection: selection)))
            w.title = "Dockyard Settings"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.setContentSize(NSSize(width: 680, height: 540))
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

final class SettingsSelection: ObservableObject {
    @Published var tab: SettingsTab = .general
}

struct SettingsView: View {
    @ObservedObject var selection: SettingsSelection

    var body: some View {
        TabView(selection: $selection.tab) {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }.tag(SettingsTab.general)
            AppsSettings().tabItem { Label("Apps", systemImage: "square.grid.2x2") }.tag(SettingsTab.apps)
            WidgetsSettings().tabItem { Label("Widgets", systemImage: "square.stack.3d.up") }.tag(SettingsTab.widgets)
            AccountsSettings().tabItem { Label("Accounts", systemImage: "person.crop.circle") }.tag(SettingsTab.accounts)
            WeatherSettings().tabItem { Label("Weather", systemImage: "cloud.sun") }.tag(SettingsTab.weather)
        }
        .padding()
        .frame(minWidth: 620, minHeight: 480)
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @ObservedObject private var store = ConfigStore.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var systemDockHidden = SystemDock.isHidden
    @State private var loginError: String?

    var body: some View {
        Form {
            if Sandbox.isOn {
                Section {
                    Label("Sandbox mode: settings and tokens stay in ~/Library/Application Support/Dockyard-Sandbox. Dockyard won't touch the macOS Dock, your Keychain or login items here. Run scripts/reset.sh to wipe it.", systemImage: "shippingbox")
                        .font(.callout)
                }
            }
            Section("Dock") {
                LabeledContent("Size") {
                    HStack {
                        Slider(value: $store.config.iconSize, in: 32...80, step: 2)
                        Text("\(Int(store.config.iconSize)) pt").monospacedDigit().frame(width: 44)
                    }
                }
                Text("App icons are this size; cards are \(Int(store.config.cardHeight)) pt tall.").font(.caption).foregroundStyle(.secondary)
                Toggle("Keep windows above the dock", isOn: $store.config.keepWindowsAboveBar)
                    .help("Windows stop at the top of the dock and snap to it, like with Apple's Dock.")
                if store.config.keepWindowsAboveBar && !Sandbox.isOn {
                    AccessibilityStatus()
                }
                Toggle("Automatically hide and show the dock", isOn: $store.config.autohide)
                Toggle("Hide when a window covers the dock", isOn: $store.config.hideWhenCovered)
                    .help("Full-screen and maximised windows get the whole screen; touch the bottom edge to bring the dock back.")
                Toggle("Show running apps that aren't pinned", isOn: $store.config.showRunningApps)
            }

            Section {
                Toggle("Hide the macOS Dock while Dockyard is running", isOn: Binding(
                    get: { store.config.hideSystemDock },
                    set: { on in
                        store.config.hideSystemDock = on
                        if on { SystemDock.hide() } else { SystemDock.restore() }
                        systemDockHidden = SystemDock.isHidden
                    }
                ))
                .disabled(Sandbox.isOn)
                if Sandbox.isOn { Text(Sandbox.disabledNote).font(.caption).foregroundStyle(.orange) }
                if store.config.hideSystemDock {
                    Picker("Hidden Dock sits", selection: Binding(
                        get: { store.config.hiddenDockAtBottom },
                        set: { bottom in
                            store.config.hiddenDockAtBottom = bottom
                            SystemDock.setEdge(bottom: bottom)
                        })) {
                        Text("At the bottom").tag(true)
                        Text("At the left edge").tag(false)
                    }
                    .disabled(Sandbox.isOn)
                    Text("macOS sends minimised windows to its own Dock, even hidden. At the bottom they fly down towards Dockyard; at the left edge they fly left, but Mission Control (which always shows the Dock) keeps it away from the bar.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Dockyard first saves a backup of your Dock settings. It then sets the macOS Dock to auto-hide with a very long delay, and puts your setting back when you quit. If Dockyard ever crashes, use “Restore macOS Dock” in its menu bar icon, or run scripts/reset.sh --restore-dock.")
                    .font(.caption).foregroundStyle(.secondary)
                if systemDockHidden && !store.config.hideSystemDock {
                    Button("Restore macOS Dock now") {
                        SystemDock.restore()
                        systemDockHidden = SystemDock.isHidden
                    }
                }
            } header: {
                Text("Replace the macOS Dock")
            }

            Section("Appearance") {
                Picker("Theme", selection: $store.config.theme) {
                    ForEach(ThemeChoice.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                Text("System follows macOS, switching between light and dark with it.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Menu bar") {
                Toggle("Show Dockyard in the menu bar", isOn: $store.config.showMenuBarIcon)
                Text("When hidden, open Settings by right-clicking the bar, or by opening Dockyard again from Applications or Spotlight.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Startup") {
                Toggle("Open Dockyard at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            loginError = nil
                        } catch {
                            loginError = "Move Dockyard to /Applications first. (\(error.localizedDescription))"
                        }
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }
                ))
                .disabled(Sandbox.isOn)
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
            }

        }
        .formStyle(.grouped)
    }
}

// MARK: - Apps

private struct AppsSettings: View {
    @ObservedObject private var store = ConfigStore.shared
    @ObservedObject private var apps = AppsModel.shared

    var body: some View {
        VStack(alignment: .leading) {
            Text("Pinned apps (drag to reorder). You can also drop an app from Finder onto the dock.")
                .font(.callout).foregroundStyle(.secondary)
            List {
                ForEach(store.config.pinnedApps, id: \.self) { id in
                    HStack {
                        if let app = apps.app(for: id) {
                            Image(nsImage: apps.icon(for: app)).resizable().frame(width: 24, height: 24)
                            Text(app.name)
                        } else {
                            Image(systemName: "questionmark.app").frame(width: 24, height: 24)
                            Text(id).foregroundStyle(.secondary)
                            Text("not installed").font(.caption).foregroundStyle(.tertiary)
                        }
                        Spacer()
                        Button { apps.unpin(id) } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.red) }
                            .buttonStyle(.borderless)
                    }
                }
                .onMove { store.config.pinnedApps.move(fromOffsets: $0, toOffset: $1) }
            }
            HStack {
                Button("Add App…", action: addApp)
                Spacer()
                Button("Reset to Defaults") { store.config.pinnedApps = DockConfig.defaultPinned }
            }
        }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK {
            panel.urls.forEach { apps.pin(appAt: $0) }
        }
    }
}

// MARK: - Widgets

private struct WidgetsSettings: View {
    @ObservedObject private var store = ConfigStore.shared

    var body: some View {
        Form {
            Section {
                List {
                    ForEach($store.config.widgets) { $w in
                        Toggle(isOn: $w.enabled) {
                            Label(w.kind.title, systemImage: w.kind.symbol)
                        }
                    }
                    .onMove { store.config.widgets.move(fromOffsets: $0, toOffset: $1) }
                }
                .frame(minHeight: 230)
            } header: {
                Text("Cards")
            } footer: {
                Text("Drag to reorder. In the dock you can also drag cards around, drag one off the bar to remove it, and right-click the bar to add it back.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("App folder") {
                ForEach(store.config.folderApps, id: \.self) { id in
                    HStack {
                        if let icon = Apps.icon(id) { Image(nsImage: icon).resizable().frame(width: 20, height: 20) }
                        Text(Apps.name(id))
                        Spacer()
                        Button { store.config.folderApps.removeAll { $0 == id } } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                        }
                        .buttonStyle(.borderless)
                    }
                }
                Button("Add App…", action: addFolderApp)
                Text("The first four show on the card; the mini window shows them all.").font(.caption).foregroundStyle(.secondary)
            }

            Section("Screen time") {
                Stepper("Daily goal: \(store.config.screenTimeGoalHours.formatted()) h", value: $store.config.screenTimeGoalHours, in: 0.5...16, step: 0.5)
                Text("The ring fills up as you near the goal. Dockyard counts time in the app you're using while it runs.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func addFolderApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier, !store.config.folderApps.contains(id) {
                store.config.folderApps.append(id)
            }
        }
    }
}

// MARK: - Accounts

private struct AccountsSettings: View {
    @ObservedObject private var store = ConfigStore.shared
    @ObservedObject private var tick = TickTickAuth.shared
    @ObservedObject private var gh = Cards.shared.github
    @ObservedObject private var tasks = Cards.shared.tasks
    @ObservedObject private var habits = Cards.shared.habits
    @State private var hasGitHubToken = Keychain.get(.github) != nil
    @State private var githubToken = ""
    @State private var githubMessage: String?
    @State private var tickSecret = Keychain.get(.tickTickSecret) ?? ""
    @State private var tickToken = ""
    @State private var openTodoToken = ""
    @State private var jiraToken = ""
    @State private var hasJiraToken = Keychain.get(.jira) != nil
    @State private var youtrackToken = ""
    @State private var hasYouTrackToken = Keychain.get(.youtrack) != nil
    @ObservedObject private var jira = Cards.shared.jira
    @ObservedObject private var youtrack = Cards.shared.youtrack
    @State private var hasOpenTodoToken = Keychain.get(.opentodo) != nil

    /// A secret field with Save, and a Status line with Remove once a token is saved.
    @ViewBuilder
    private func tokenRow(saved: Binding<Bool>, text: Binding<String>, account: Keychain.Account, prompt: String,
                          status: String?, refresh: @escaping () -> Void) -> some View {
        if saved.wrappedValue {
            LabeledContent("Status") {
                HStack {
                    Text(status ?? "Token saved").foregroundStyle(status == nil ? Color.secondary : Color.orange)
                    Spacer()
                    Button("Remove") {
                        Keychain.set(nil, for: account)
                        saved.wrappedValue = false
                        refresh()
                    }
                }
            }
        }
        HStack {
            SecureField(saved.wrappedValue ? "Replace token" : "API token", text: text, prompt: Text(prompt))
            Button("Save") {
                Keychain.set(text.wrappedValue, for: account)
                text.wrappedValue = ""
                saved.wrappedValue = Keychain.get(account) != nil
                refresh()
            }
            .disabled(text.wrappedValue.isEmpty)
        }
    }

    /// Turns a card on (it shows in the dock) and reads it.
    private func enable(_ kind: WidgetKind) {
        if let i = store.config.widgets.firstIndex(where: { $0.kind == kind }) { store.config.widgets[i].enabled = true }
        Cards.shared.refresh(kind)
    }

    private var projectSummary: String {
        let chosen = store.config.openTodoProjects
        if chosen.isEmpty { return "all" }
        let names = chosen.map { id in id == "inbox" ? "Inbox" : tasks.projects.first { $0.id == id }?.name ?? "…" }
        return names.count <= 2 ? names.joined(separator: ", ") : "\(names.count) projects"
    }

    /// A tick box for one project; ticking the last one off shows every project again.
    private func projectToggle(_ id: String, _ name: String, depth: Int) -> some View {
        Toggle(name, isOn: Binding(
            get: { store.config.openTodoProjects.contains(id) },
            set: { on in
                var list = store.config.openTodoProjects.filter { $0 != id }
                if on { list.append(id) }
                store.config.openTodoProjects = list
                refreshOpenTodo()
            }))
        .padding(.leading, CGFloat(depth) * 16)
    }

    private func refreshOpenTodo() {
        guard store.config.taskService == .opentodo else { return }
        DispatchQueue.main.async { Cards.shared.habits.refresh(); Cards.shared.tasks.refresh() }
    }

    var body: some View {
        Form {
            Section("GitHub") {
                TextField("Username", text: $store.config.githubUser, prompt: Text("ksgix"))
                    .onSubmit { gh.refresh() }
                Text("Without a token the card shows this user's public contributions.")
                    .font(.caption).foregroundStyle(.secondary)
                if hasGitHubToken {
                    LabeledContent("Status") {
                        HStack {
                            Text(gh.login.isEmpty ? "Token saved" : "Connected as @\(gh.login)")
                            Spacer()
                            Button("Remove") {
                                Keychain.set(nil, for: .github)
                                hasGitHubToken = false
                                gh.refresh()
                            }
                        }
                    }
                }
                SecureField("Personal access token", text: $githubToken)
                HStack {
                    Button("Save Token") {
                        Keychain.set(githubToken, for: .github)
                        githubToken = ""
                        hasGitHubToken = Keychain.get(.github) != nil
                        gh.refresh()
                    }
                    .disabled(githubToken.isEmpty)
                    Button("Use GitHub CLI Login") {
                        if let t = GitHub.tokenFromGHCLI() {
                            Keychain.set(t, for: .github)
                            githubMessage = "Imported token from gh."
                            hasGitHubToken = true
                            gh.refresh()
                        } else {
                            githubMessage = "Couldn't read a token. Run `gh auth login` first."
                        }
                    }
                    Button("Create Token…") {
                        Links.open("https://github.com/settings/tokens/new?scopes=notifications,read:user&description=Dockyard")
                    }
                    .buttonStyle(.link)
                }
                if let githubMessage { Text(githubMessage).font(.caption).foregroundStyle(.secondary) }
                Text("Optional: adds private contributions and unread notifications. Needs the notifications and read:user scopes. Stored in your Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Tasks & Habits card") {
                Picker("Read tasks and habits from", selection: $store.config.taskService) {
                    ForEach(TaskService.allCases) { Text($0.name).tag($0) }
                }
                .onChange(of: store.config.taskService) { _, _ in
                    DispatchQueue.main.async { Cards.shared.habits.refresh(); Cards.shared.tasks.refresh() }
                }
            }

            Section("OpenTodo") {
                TextField("Server address", text: $store.config.openTodoURL, prompt: Text("https://todo.example.com"))
                    .onSubmit { refreshOpenTodo() }
                if hasOpenTodoToken {
                    LabeledContent("Status") {
                        HStack {
                            Text(tasks.problem ?? habits.error ?? "Token saved")
                                .foregroundStyle(tasks.problem == nil && habits.error == nil ? Color.secondary : Color.orange)
                            Spacer()
                            Button("Remove") {
                                Keychain.set(nil, for: .opentodo)
                                hasOpenTodoToken = false
                                refreshOpenTodo()
                            }
                        }
                    }
                }
                HStack {
                    SecureField(hasOpenTodoToken ? "Replace token" : "API token", text: $openTodoToken, prompt: Text("ot_…"))
                    Button("Save") {
                        Keychain.set(openTodoToken, for: .opentodo)
                        openTodoToken = ""
                        hasOpenTodoToken = Keychain.get(.opentodo) != nil
                        refreshOpenTodo()
                    }
                    .disabled(openTodoToken.isEmpty)
                }
                if hasOpenTodoToken {
                    DisclosureGroup("Projects shown: \(projectSummary)") {
                        Toggle("All projects", isOn: Binding(
                            get: { store.config.openTodoProjects.isEmpty },
                            set: { if $0 { store.config.openTodoProjects = []; refreshOpenTodo() } }))
                        projectToggle("inbox", "Inbox", depth: 0)
                        ForEach(tasks.projects) { p in projectToggle(p.id, p.name, depth: p.depth) }
                        if tasks.projects.isEmpty {
                            Text("Loading projects…").font(.caption).foregroundStyle(.secondary)
                        }
                        Text("The card shows the tasks of the ticked projects (sub-projects are ticked one by one). New tasks go to the Inbox, or to the first ticked project when the Inbox isn't ticked.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .onAppear { tasks.refreshProjects() }
                }
                Text("One token is enough. In OpenTodo, open Settings → Integrations → API tokens and create one with the full scope (a read-only token can't complete or add tasks). Paste the secret shown once at creation. Stored in your Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("TickTick") {
                if tick.hasToken {
                    LabeledContent("Status") {
                        HStack {
                            Text("Connected")
                            Spacer()
                            Button("Disconnect") { tick.disconnect() }
                        }
                    }
                }
                HStack {
                    SecureField("API token", text: $tickToken, prompt: Text("tp_…"))
                    Button("Save") {
                        tick.saveToken(tickToken)
                        tickToken = ""
                    }
                    .disabled(tickToken.isEmpty)
                }
                Text("In TickTick, open Settings → Account → API Token and paste the token here. Stored in your Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("Or connect with a developer app") {
                    TextField("Client ID", text: $store.config.tickTickClientID)
                    SecureField("Client Secret", text: $tickSecret)
                    HStack {
                        Button(tick.connecting ? "Waiting for browser…" : "Connect TickTick") {
                            tick.connect(clientID: store.config.tickTickClientID, clientSecret: tickSecret)
                        }
                        .disabled(store.config.tickTickClientID.isEmpty || tickSecret.isEmpty || tick.connecting)
                        Button("Register an App…") { Links.open("https://developer.ticktick.com/manage") }
                            .buttonStyle(.link)
                    }
                    Text("Register an app at developer.ticktick.com with the redirect URL \(TickTickAuth.redirectURI), then paste its Client ID and Secret here.")
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if let e = tick.error { Text(e).font(.caption).foregroundStyle(.red) }
            }

            Section("Jira") {
                TextField("Site", text: $store.config.jiraSite, prompt: Text("https://example.atlassian.net"))
                    .onSubmit { jira.refresh() }
                TextField("Email", text: $store.config.jiraEmail, prompt: Text("you@example.com"))
                    .onSubmit { jira.refresh() }
                tokenRow(saved: $hasJiraToken, text: $jiraToken, account: .jira, prompt: "ATATT…", status: jira.error) { jira.refresh() }
                Toggle("Scoped API token", isOn: $store.config.jiraScoped)
                    .onChange(of: store.config.jiraScoped) { _, _ in DispatchQueue.main.async { jira.refresh() } }
                TextField("JQL", text: $store.config.jiraJQL, prompt: Text(JiraAPI.defaultJQL), axis: .vertical)
                    .lineLimit(1...3)
                    .onSubmit { jira.refresh() }
                HStack {
                    Text("Create an API token at id.atlassian.com (Security → API tokens). Tick Scoped if you made it with scopes (read:jira-work). Leave JQL empty for your open issues.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Create Token…") { Links.open("https://id.atlassian.com/manage-profile/security/api-tokens") }
                        .buttonStyle(.link).font(.caption)
                }
                if !store.isEnabled(.jira), hasJiraToken {
                    Button("Add the Jira card to the dock") { enable(.jira) }
                }
            }

            Section("YouTrack") {
                TextField("Address", text: $store.config.youtrackURL, prompt: Text("https://example.youtrack.cloud"))
                    .onSubmit { youtrack.refresh() }
                tokenRow(saved: $hasYouTrackToken, text: $youtrackToken, account: .youtrack, prompt: "perm:…", status: youtrack.error) { youtrack.refresh() }
                TextField("Query", text: $store.config.youtrackQuery, prompt: Text(YouTrackAPI.defaultQuery))
                    .onSubmit { youtrack.refresh() }
                Text("In YouTrack, open your profile → Account Security → Tokens and create a permanent token (perm:…). A full Authorization value (\"Bearer …\") works too. Leave the query empty for your unresolved issues.")
                    .font(.caption).foregroundStyle(.secondary)
                if !store.isEnabled(.youtrack), hasYouTrackToken {
                    Button("Add the YouTrack card to the dock") { enable(.youtrack) }
                }
            }

            Section("Now Playing & Reminders") {
                Text("Now Playing follows Spotify; macOS asks once for permission to control it. Reminders asks for access the first time the card loads.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Weather

private struct WeatherSettings: View {
    @ObservedObject private var store = ConfigStore.shared
    @State private var query = ""
    @State private var results: [Weather.Place] = []
    @State private var searching = false

    var body: some View {
        Form {
            Section("Location") {
                LabeledContent("Current", value: store.config.weatherCity.isEmpty ? "Your time zone's city" : store.config.weatherCity)
                HStack {
                    TextField("Search for a city", text: $query).onSubmit(search)
                    Button("Search", action: search).disabled(query.isEmpty || searching)
                }
                ForEach(results) { place in
                    Button {
                        store.config.weatherCity = place.label
                        store.config.weatherLat = place.latitude
                        store.config.weatherLon = place.longitude
                        results = []
                        query = ""
                        Cards.shared.weather.refresh()
                    } label: {
                        Text(place.label).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            Section("Units") {
                Picker("Temperature", selection: $store.config.useFahrenheit) {
                    Text("Celsius").tag(false)
                    Text("Fahrenheit").tag(true)
                }
                .onChange(of: store.config.useFahrenheit) { _, _ in Cards.shared.weather.refresh() }
            }
            Text("Weather data from Open-Meteo.com.").font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }

    private func search() {
        searching = true
        Task {
            results = await Weather.search(query)
            searching = false
        }
    }
}

/// Whether Dockyard may resize other apps' windows, with a way to allow it.
private struct AccessibilityStatus: View {
    @State private var trusted = AXIsProcessTrusted()
    private let poll = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack {
            if trusted {
                Label("Accessibility allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).font(.caption)
            } else {
                Label("Needs Accessibility permission to resize windows", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.caption)
                Spacer()
                Button("Allow…") {
                    WindowLimiter.shared.requestTrust()
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                }
            }
        }
        .onReceive(poll) { _ in trusted = AXIsProcessTrusted() }
    }
}
