#!/bin/bash
# Install claude-code-proxy as a background service plus its menu bar status.
#   com.paris.claude-code-proxy           runs contrib/macos/ccp-serve, at login, kept alive
#   com.paris.claude-code-proxy-menubar   runs ProxyBar (built here from ProxyBar.swift), kept alive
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

loaded() { launchctl print "$domain/$1" >/dev/null 2>&1; }

# (Re)load LABEL. With "if-changed", a loaded agent whose plist is unchanged is
# left running, so reinstalling does not cut requests in flight.
load_agent() { # load_agent LABEL [if-changed]
    local plist="$agents/$1.plist" previous="$agents/.$1.plist.prev"
    if [ "${2:-}" = if-changed ] && loaded "$1" && cmp -s "$plist" "$previous"; then
        return
    fi
    if loaded "$1"; then
        launchctl bootout "$domain/$1" 2>/dev/null || true
        # bootout returns before the job is gone; bootstrap fails until it is.
        for _ in $(seq 50); do loaded "$1" || break; sleep 0.1; done
    fi
    launchctl bootstrap "$domain" "$plist"
    cp "$plist" "$previous"
}

write_agent com.paris.claude-code-proxy "$here/ccp-serve" claude-code-proxy true
write_agent com.paris.claude-code-proxy-menubar "$bin/proxybar" claude-code-proxy-menubar true

load_agent com.paris.claude-code-proxy if-changed
load_agent com.paris.claude-code-proxy-menubar

echo "Installed. The proxy restarts on its own; the menu bar shows CCP."
echo "If another claude-code-proxy holds port 18765 (a terminal tab), quit it:"
echo "the service takes over within 10 seconds."
