// ProxyBar: menu bar status for claude-code-proxy.
// Green dot: the proxy answers on 127.0.0.1:18765. Red ring: it does not.
// Spinning green dot: requests in flight (or one just finished), with the
// number in flight next to "CCP". The menu opens the live dashboard in iTerm,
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

    var busy: Bool { running && (inFlight > 0 || Date() < flashUntil) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        menu.addItem(statusLine)
        menu.addItem(.separator())
        menu.addItem(entry("Open dashboard", #selector(openDashboard), "d"))
        menu.addItem(entry("Restart proxy", #selector(restart), "r"))
        menu.addItem(entry("Stop proxy", #selector(stop), "s"))
        menu.addItem(entry("Open log", #selector(openLog), "l"))
        item.menu = menu
        item.button?.imagePosition = .imageLeading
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

    @objc func openDashboard() {
        let script = """
        tell application "iTerm"
            activate
            create window with default profile command "\(home)/.local/bin/claude-code-proxy monitor"
        end tell
        """
        NSAppleScript(source: script)?.executeAndReturnError(nil)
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
