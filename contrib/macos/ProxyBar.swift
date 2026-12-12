// ProxyBar: menu bar status for claude-code-proxy.
// A filled dot when the proxy answers on 127.0.0.1:18765, a hollow one when it
// does not. The menu opens the live dashboard in iTerm, restarts or stops the
// background service (launchd com.paris.claude-code-proxy) and opens the log.
// Build: contrib/macos/install.sh

import AppKit

let label = "com.paris.claude-code-proxy"
let proxyURL = URL(string: "http://127.0.0.1:18765/v1/models")!
let home = FileManager.default.homeDirectoryForCurrentUser.path
let logPath = "\(home)/Library/Logs/claude-code-proxy.log"
let uid = getuid()

func run(_ path: String, _ args: [String]) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = args
    try? process.run()
    process.waitUntilExit()
}

final class ProxyBar: NSObject, NSApplicationDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let statusLine = NSMenuItem(title: "Checking…", action: nil, keyEquivalent: "")
    var running = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        menu.addItem(statusLine)
        menu.addItem(.separator())
        menu.addItem(entry("Open dashboard", #selector(openDashboard), "d"))
        menu.addItem(entry("Restart proxy", #selector(restart), "r"))
        menu.addItem(entry("Stop proxy", #selector(stop), "s"))
        menu.addItem(entry("Open log", #selector(openLog), "l"))
        menu.addItem(.separator())
        menu.addItem(entry("Quit ProxyBar", #selector(quit), "q"))
        item.menu = menu
        render()
        check()
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.check() }
    }

    func entry(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: key)
        menuItem.target = self
        return menuItem
    }

    func check() {
        var request = URLRequest(url: proxyURL, timeoutInterval: 3)
        request.httpMethod = "GET"
        URLSession.shared.dataTask(with: request) { _, response, _ in
            let up = (response as? HTTPURLResponse)?.statusCode == 200
            DispatchQueue.main.async {
                self.running = up
                self.render()
            }
        }.resume()
    }

    func render() {
        let symbol = running ? "circle.fill" : "circle"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "claude-code-proxy")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.imagePosition = .imageLeading
        item.button?.title = " CCP"
        item.button?.toolTip = running ? "claude-code-proxy running" : "claude-code-proxy stopped"
        statusLine.title = running ? "claude-code-proxy: running on :18765" : "claude-code-proxy: stopped"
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.check() }
    }

    @objc func stop() {
        run("/bin/launchctl", ["bootout", "gui/\(uid)/\(label)"])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.check() }
    }

    @objc func openLog() {
        NSWorkspace.shared.open(URL(fileURLWithPath: logPath))
    }

    @objc func quit() {
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = ProxyBar()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
