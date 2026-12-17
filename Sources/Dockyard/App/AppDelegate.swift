import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var dock: DockController!
    private var statusItem: NSStatusItem!
    private var signalSources: [DispatchSourceSignal] = []
    private var menuBarIconWatch: AnyCancellable?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // `printf %s TOKEN | Dockyard --import-ticktick-token` saves a TickTick API token to
        // the Keychain as Dockyard itself (so reading it later never prompts) and quits.
        // `Dockyard --set-icon <bundle id> <image or .app>` sets a custom Dock icon and quits.
        if let i = CommandLine.arguments.firstIndex(of: "--set-icon"), i + 2 < CommandLine.arguments.count {
            let ok = AppsModel.shared.setIcon(for: CommandLine.arguments[i + 1], from: URL(fileURLWithPath: CommandLine.arguments[i + 2]))
            print(ok ? "icon set" : "icon not set")
            exit(0)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--icon-sheet"), i + 1 < CommandLine.arguments.count {
            let cell = i + 2 < CommandLine.arguments.count ? Double(CommandLine.arguments[i + 2]) : nil
            AppsModel.writeIconSheet(to: CommandLine.arguments[i + 1], cell: CGFloat(cell ?? 64))
            exit(0)
        }
        // `Dockyard --ax-check` prints whether Dockyard may use Accessibility (no prompt).
        if CommandLine.arguments.contains("--ax-check") {
            print(AXIsProcessTrusted() ? "trusted" : "not trusted")
            exit(0)
        }
        // `Dockyard --ticktick-check` prints the HTTP status of the habit and task calls (never the token).
        if CommandLine.arguments.contains("--ticktick-check") {
            guard let token = Keychain.get(.ticktick) else { print("no token"); exit(0) }
            let sem = DispatchSemaphore(value: 0)
            let from = Habits.stamp(Habits.lastDays(Habits.weeks * 7).first!), to = Habits.stamp(Date())
            Task.detached {
                var paths = ["/habit"]
                var hr = URLRequest(url: URL(string: "https://api.ticktick.com/open/v1/habit")!)
                hr.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                if let (d, _) = try? await URLSession.shared.data(for: hr),
                   let list = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] {
                    let ids = list.compactMap { $0["id"] as? String }.joined(separator: ",")
                    paths.append("/habit/checkins?habitIds=\(ids)&from=\(from)&to=\(to)")
                }
                for path in paths {
                    var req = URLRequest(url: URL(string: "https://api.ticktick.com/open/v1" + path)!)
                    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                    do {
                        let (data, r) = try await URLSession.shared.data(for: req)
                        print(path, (r as? HTTPURLResponse)?.statusCode ?? 0, data.count, "bytes", String(decoding: data.prefix(120), as: UTF8.self).contains("error") ? String(decoding: data.prefix(200), as: UTF8.self) : "")
                    } catch { print(path, "failed:", error.localizedDescription) }
                }
                // Tasks: status and count only, never their contents.
                var tr = URLRequest(url: URL(string: "https://api.ticktick.com/open/v1/task/filter")!)
                tr.httpMethod = "POST"
                tr.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                tr.setValue("application/json", forHTTPHeaderField: "Content-Type")
                tr.httpBody = try? JSONSerialization.data(withJSONObject: ["status": [0]])
                if let (d, r) = try? await URLSession.shared.data(for: tr) {
                    let raw = (try? JSONSerialization.jsonObject(with: d) as? [Any])?.count ?? -1
                    let shown = TickTickTaskList.parse((try? JSONSerialization.jsonObject(with: d)) ?? [], now: Date())
                    print("/task/filter", (r as? HTTPURLResponse)?.statusCode ?? 0, "open tasks:", raw, "shown:", shown.count, "undated:", shown.filter { $0.due == nil }.count, "overdue:", shown.filter(\.overdue).count)
                } else { print("/task/filter failed") }
                sem.signal()
            }
            sem.wait()
            exit(0)
        }
        // `Dockyard --opentodo-check` prints the HTTP status and counts of the OpenTodo task
        // and habit calls, and the server's error if any (never the token or task contents).
        if CommandLine.arguments.contains("--opentodo-check") {
            print("service:", ConfigStore.shared.config.taskService.rawValue, "server:", OpenTodo.baseURL ?? "none",
                  "token:", Keychain.get(.opentodo).map { "saved, starts with \($0.prefix(3))" } ?? "none")
            guard let tasksReq = OpenTodo.request("GET", "/tasks"),
                  let habitsReq = OpenTodo.request("GET", "/habits?timezone=" + (OpenTodo.timeZone.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")) else {
                print("no server address or no token"); exit(0)
            }
            // Read here: the main thread waits below, so the task can't ask it later.
            let chosen = ConfigStore.shared.config.openTodoProjects.map { String($0.prefix(8)) }
            let sem = DispatchSemaphore(value: 0)
            Task.detached {
                func errorText(_ d: Data) -> String {
                    let e = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["error"] as? [String: Any]
                    return e.map { "error: \($0["code"] ?? "") \($0["message"] ?? "")" } ?? ""
                }
                do {
                    let (d, r) = try await URLSession.shared.data(for: tasksReq)
                    let json = try? JSONSerialization.jsonObject(with: d)
                    let raw = ((json as? [String: Any])?["tasks"] as? [Any])?.count ?? -1
                    let shown = OpenTodoTaskList.parse(json ?? [String: Any](), now: Date())
                    print("/tasks", (r as? HTTPURLResponse)?.statusCode ?? 0, "tasks:", raw, "shown:", shown.count,
                          "undated:", shown.filter { $0.due == nil }.count, "overdue:", shown.filter(\.overdue).count, errorText(d))
                    // Every repeating task, and why the card leaves it out if it does (ids are
                    // shortened; no titles).
                    let shownIDs = Set(shown.map(\.id))
                    for t in (json as? [String: Any])?["tasks"] as? [[String: Any]] ?? [] {
                        guard let rule = t["recurrence"] as? String, !rule.isEmpty else { continue }
                        let id = (t["id"] as? String) ?? "?"
                        let due = t["due"] as? [String: Any]
                        print("  repeating", id.prefix(8), "rule:", rule,
                              "due:", (due?["date"] as? String) ?? "none", (due?["time"] as? String) ?? "",
                              "start:", (t["start"] as? String) ?? "none",
                              "project:", ((t["project_id"] as? String)?.prefix(8)).map(String.init) ?? "inbox",
                              "→", shownIDs.contains(id) ? "shown" : OpenTodoTaskList.whyHidden(t, now: Date()))
                    }
                    print("  projects chosen in Settings:", chosen.isEmpty ? "all" : chosen.joined(separator: ", "))
                } catch { print("/tasks failed:", error.localizedDescription) }
                do {
                    let (d, r) = try await URLSession.shared.data(for: habitsReq)
                    let hj = try? JSONSerialization.jsonObject(with: d)
                    let count = hj.map { OpenTodoHabitList.items($0).count } ?? -1
                    let keys = (hj as? [String: Any]).map { $0.keys.sorted().joined(separator: ",") } ?? (hj is [Any] ? "a list" : "not JSON")
                    print("/habits", (r as? HTTPURLResponse)?.statusCode ?? 0, "habits:", count, "answer:", keys, errorText(d))
                } catch { print("/habits failed:", error.localizedDescription) }
                sem.signal()
            }
            sem.wait()
            exit(0)
        }
        if CommandLine.arguments.contains("--import-ticktick-token") {
            let token = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
            Keychain.set(token, for: .ticktick)
            print(Keychain.get(.ticktick) == nil ? "not saved" : "saved")
            exit(0)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let config = ConfigStore.shared
        quitCleanlyOnSignals()
        Theme.start()
        Cards.shared.start()
        dock = DockController()
        dock.show()
        if !Demo.isOn { WindowLimiter.shared.start() }
        if !Demo.isOn { setupStatusItem() }

        if config.config.hideSystemDock && !Demo.isOn {
            UserDefaults.standard.set(config.config.hiddenDockAtBottom, forKey: SystemDock.edgeKey)
            SystemDock.hide()
            SystemDock.setEdge(bottom: config.config.hiddenDockAtBottom)
        }
        if config.isFirstLaunch {
            SettingsWindowController.shared.show()
        }

        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            let path = args[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                self?.dock.snapshot(to: path)
            }
        }
        if args.contains("--fake-volume-change") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { SystemVolume.shared.fakeChange() }
        }
        // Debug aid: `Dockyard --sky-snapshot out.png` renders every weather sky to one sheet.
        if let i = args.firstIndex(of: "--sky-snapshot"), i + 1 < args.count {
            SkySnapshots.write(to: args[i + 1])
        }
        // Debug aid: `Dockyard --open-card weather` opens that card's mini window, pinned.
        if let i = args.firstIndex(of: "--open-card"), i + 1 < args.count, let kind = WidgetKind(rawValue: args[i + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                CardPopover.shared.click(kind)
                if let j = args.firstIndex(of: "--card-snapshot"), j + 1 < args.count {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { CardPopover.shared.snapshot(to: args[j + 1]) }
                }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard !Demo.isOn else { return }
        ConfigStore.shared.saveNow()
        Cards.shared.screenTime.save()
        if ConfigStore.shared.config.hideSystemDock {
            SystemDock.restore()
        }
    }

    /// `kill`, Activity Monitor's Quit and logging out send signals that would end the
    /// app without applicationWillTerminate, leaving Apple's Dock hidden. Route them
    /// through a normal quit so the Dock always comes back.
    private func quitCleanlyOnSignals() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(
            systemSymbolName: Sandbox.isOn ? "shippingbox" : "dock.rectangle",
            accessibilityDescription: Sandbox.isOn ? "Dockyard Sandbox" : "Dockyard"
        )

        let menu = NSMenu()
        menu.addItem(item("Settings…", #selector(openSettings), ","))
        menu.addItem(item("Toggle Dock Visibility", #selector(toggleDock), "d"))
        menu.addItem(.separator())
        if !Sandbox.isOn {
            menu.addItem(item("Restore macOS Dock", #selector(restoreSystemDock), ""))
            menu.addItem(.separator())
        }
        menu.addItem(item("Quit Dockyard", #selector(quit), "q"))
        statusItem.menu = menu
        // Settings → General can hide the icon; it follows the setting while Dockyard runs.
        menuBarIconWatch = ConfigStore.shared.$config
            .map(\.showMenuBarIcon)
            .removeDuplicates()
            .sink { [weak self] show in self?.statusItem.isVisible = show }
    }

    /// Opening Dockyard again while it runs (from Applications, Spotlight or Launchpad)
    /// opens Settings: the way back when the menu bar icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsWindowController.shared.show()
        return false
    }

    private func item(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    @objc private func openSettings() { SettingsWindowController.shared.show() }
    @objc private func toggleDock() { dock.toggleVisible() }
    @objc private func restoreSystemDock() {
        ConfigStore.shared.config.hideSystemDock = false
        SystemDock.restore()
    }
    @objc private func quit() { NSApp.terminate(nil) }
}
