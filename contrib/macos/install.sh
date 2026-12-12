#!/bin/bash
# Install claude-code-proxy as a background service plus its menu bar status.
#   com.paris.claude-code-proxy           runs contrib/macos/ccp-serve, at login, kept alive
#   com.paris.claude-code-proxy-menubar   runs ProxyBar (built here from ProxyBar.swift)
# Re-run after changing ProxyBar.swift. Logs: ~/Library/Logs/claude-code-proxy*.log
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd -P)"
agents="$HOME/Library/LaunchAgents"
bin="$HOME/.local/bin"
domain="gui/$(id -u)"

mkdir -p "$agents" "$bin" "$HOME/Library/Logs"
chmod +x "$here/ccp-serve"

swiftc -O -o "$bin/proxybar" "$here/ProxyBar.swift"

write_agent() { # write_agent LABEL PROGRAM LOG KEEPALIVE
    cat > "$agents/$1.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$1</string>
    <key>ProgramArguments</key>
    <array>
        <string>$2</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <$4/>
    <key>ThrottleInterval</key>
    <integer>10</integer>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>StandardOutPath</key>
    <string>$HOME/Library/Logs/$3.log</string>
    <key>StandardErrorPath</key>
    <string>$HOME/Library/Logs/$3.log</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>HOME</key>
        <string>$HOME</string>
        <key>PATH</key>
        <string>$bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    </dict>
</dict>
</plist>
EOF
}

write_agent com.paris.claude-code-proxy "$here/ccp-serve" claude-code-proxy true
write_agent com.paris.claude-code-proxy-menubar "$bin/proxybar" claude-code-proxy-menubar false

for label in com.paris.claude-code-proxy com.paris.claude-code-proxy-menubar; do
    launchctl bootout "$domain/$label" 2>/dev/null || true
    launchctl bootstrap "$domain" "$agents/$label.plist"
done

echo "Installed. The proxy restarts on its own; the menu bar shows CCP."
echo "If another claude-code-proxy holds port 18765 (a terminal tab), quit it:"
echo "the service takes over within 10 seconds."
