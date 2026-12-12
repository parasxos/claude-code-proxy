// ProxyBar: menu bar status for claude-code-proxy.
// Green dot: the proxy answers on 127.0.0.1:18765. Red ring: it does not.
// Spinning green dot: requests in flight (or one just finished), with the
// number in flight next to "CCP". The menu opens the live dashboard in iTerm,
// starts Claude (plain, --astra, --cern, agents) in iTerm,
// restarts or stops the background service (launchd com.paris.claude-code-proxy)
// and opens the log. launchd keeps ProxyBar itself running, so it has no Quit.
// Build: contrib/macos/install.sh

import AppKit

let label = "com.paris.claude-code-proxy"
let monitorURL = URL(string: "http://127.0.0.1:18765/monitor")!
let home = FileManager.default.homeDirectoryForCurrentUser.path
let logPath = "\(home)/Library/Logs/claude-code-proxy.log"
let uid = getuid()

/// Frames of the activity spinner: a half-filled circle turning clockwise.
let spinner = [
    "circle.tophalf.filled", "circle.righthalf.filled",
    "circle.bottomhalf.filled", "circle.lefthalf.filled",
]

func run(_ path: String, _ args: [String]) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = args
    try? process.run()
    process.waitUntilExit()
}

func symbol(_ name: String, _ color: NSColor) -> NSImage? {
    let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
    let image = NSImage(systemSymbolName: name, accessibilityDescription: "claude-code-proxy")?
        .withSymbolConfiguration(config)
    image?.isTemplate = false
    return image
}

final class ProxyBar: NSObject, NSApplicationDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let statusLine = NSMenuItem(title: "Checking…", action: nil, keyEquivalent: "")
    var running = false
    var inFlight = 0
    var uptime = 0
    var lastRecent = ""
    var flashUntil = Date.distantPast
    var frame = 0
    let folderItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    /// Working folder for Claude, Claude Astra and Claude agents, remembered.
    var folder: String {
        get { UserDefaults.standard.string(forKey: "folder") ?? "\(home)/code/parasxos/paris-os" }
        set { UserDefaults.standard.set(newValue, forKey: "folder"); showFolder() }
    }

    var busy: Bool { running && (inFlight > 0 || Date() < flashUntil) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        menu.addItem(statusLine)
        menu.addItem(.separator())
        menu.addItem(entry("Claude", #selector(startClaude), "c"))
        menu.addItem(entry("Claude Astra", #selector(startAstra), "a"))
        menu.addItem(entry("Claude CERN…", #selector(startCern), "e"))
        menu.addItem(entry("Claude agents", #selector(startAgents), "g"))
        folderItem.target = self
        folderItem.action = #selector(chooseFolder)
        menu.addItem(folderItem)
        menu.addItem(.separator())
        menu.addItem(entry("Open dashboard", #selector(openDashboard), "d"))
        menu.addItem(entry("Restart proxy", #selector(restart), "r"))
        menu.addItem(entry("Stop proxy", #selector(stop), "s"))
        menu.addItem(entry("Open log", #selector(openLog), "l"))
        item.menu = menu
        item.button?.imagePosition = .imageLeading
        showFolder()
        render()
        poll()
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.poll() }
        Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in self?.tick() }
    }

    func entry(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: key)
        menuItem.target = self
        return menuItem
    }

    func poll() {
        URLSession.shared.dataTask(with: URLRequest(url: monitorURL, timeoutInterval: 2)) { data, response, _ in
            var up = false, active = 0, seconds = 0, recent = ""
            if (response as? HTTPURLResponse)?.statusCode == 200,
               let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let snapshot = json["snapshot"] as? [String: Any] {
                up = true
                active = (snapshot["active"] as? [Any])?.count ?? 0
                seconds = (snapshot["uptime"] as? [String: Any])?["secs"] as? Int ?? 0
                if let first = (snapshot["recent"] as? [Any])?.first,
                   let bytes = try? JSONSerialization.data(withJSONObject: first, options: .sortedKeys) {
                    recent = String(decoding: bytes, as: UTF8.self)
                }
            }
            DispatchQueue.main.async { self.update(up: up, active: active, uptime: seconds, recent: recent) }
        }.resume()
    }

    func update(up: Bool, active: Int, uptime seconds: Int, recent: String) {
        // A new finished request since the last poll: flash even if it was short.
        if up && !recent.isEmpty && recent != lastRecent && !lastRecent.isEmpty {
            flashUntil = Date().addingTimeInterval(1.5)
        }
        if up { lastRecent = recent }
        running = up
        inFlight = active
        uptime = seconds
        render()
    }

    func tick() {
        guard busy else { return }
        frame = (frame + 1) % spinner.count
        render()
    }

    func render() {
        let image: NSImage?
        if !running {
            image = symbol("circle", .systemRed)
        } else if busy {
            image = symbol(spinner[frame], .systemGreen)
        } else {
            image = symbol("circle.fill", .systemGreen)
        }
        item.button?.image = image
        item.button?.title = inFlight > 0 && running ? " CCP \(inFlight)" : " CCP"
        let state: String
        if running {
            let hours = uptime / 3600, minutes = (uptime % 3600) / 60
            state = "claude-code-proxy: running · \(inFlight) in flight · up \(hours)h\(String(format: "%02d", minutes))m"
        } else {
            state = "claude-code-proxy: stopped"
        }
        statusLine.title = state
        item.button?.toolTip = state
    }

    func showFolder() {
        let name = (folder as NSString).abbreviatingWithTildeInPath
        folderItem.title = "    in \(name)  (change…)"
    }

    /// A new iTerm window running `command` in an interactive zsh, so the dotfiles
    /// `claude` function and its modes exist. The window stays open afterwards.
    /// The command goes through a temporary script, because iTerm's own parsing
    /// of a command line mangles quoted paths; the script deletes itself.
    func iterm(_ command: String) {
        let script = FileManager.default.temporaryDirectory
            .appendingPathComponent("proxybar-\(UUID().uuidString).zsh")
        let body = "rm -f -- \"$0\"\n\(command)\nexec /bin/zsh -i\n"
        guard (try? body.write(to: script, atomically: true, encoding: .utf8)) != nil else { return }
        let apple = """
        tell application "iTerm"
            activate
            create window with default profile command "/bin/zsh -i \(script.path)"
        end tell
        """
        NSAppleScript(source: apple)?.executeAndReturnError(nil)
    }

    func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    func startIn(_ dir: String, _ command: String) {
        iterm("cd \(shellQuote(dir)) && \(command)")
    }

    @objc func startClaude() { startIn(folder, "claude") }
    @objc func startAstra() { startIn(folder, "claude --astra") }
    @objc func startAgents() { startIn(folder, "claude agents") }

    @objc func chooseFolder() {
        if let picked = pickFolders(title: "Working folder for Claude, Claude Astra and Claude agents", multiple: false)?.first {
            folder = picked
        }
    }

    /// The first folder picked is where the session starts; the rest are opened
    /// read-write with --add-dir. Nothing else under home is reachable.
    @objc func startCern() {
        guard let picked = pickFolders(title: "Folders for the CERN sandbox: the first is where it starts", multiple: true),
              let first = picked.first else { return }
        let extra = picked.dropFirst().map { "--add-dir \(shellQuote($0))" }.joined(separator: " ")
        startIn(first, "claude --cern \(extra)")
    }

    func pickFolders(title: String, multiple: Bool) -> [String]? {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.message = title
        panel.prompt = "Open"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = multiple
        panel.directoryURL = URL(fileURLWithPath: folder)
        guard panel.runModal() == .OK else { return nil }
        return panel.urls.map { $0.path }
    }

    @objc func openDashboard() {
        iterm("\(home)/.local/bin/claude-code-proxy monitor")
    }

    @objc func restart() {
        let domain = "gui/\(uid)"
        let plist = "\(home)/Library/LaunchAgents/\(label).plist"
        // Load the service if it was stopped, then restart it.
        run("/bin/launchctl", ["bootstrap", domain, plist])
        run("/bin/launchctl", ["kickstart", "-k", "\(domain)/\(label)"])
    }

    @objc func stop() {
        run("/bin/launchctl", ["bootout", "gui/\(uid)/\(label)"])
    }

    @objc func openLog() {
        NSWorkspace.shared.open(URL(fileURLWithPath: logPath))
    }
}

let app = NSApplication.shared
let delegate = ProxyBar()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
