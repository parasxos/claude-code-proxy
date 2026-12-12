# parasxos fork

Fork of [raine/claude-code-proxy](https://github.com/raine/claude-code-proxy)
with one addition: an `aigw` provider for the
[CERN AI Gateway](https://ml.docs.cern.ch/aigw/gettingstarted/).

## CERN AI Gateway provider

The gateway (LiteLLM) accepts the Anthropic Messages API, so requests pass
through unchanged to `https://aigw.cern.ch/v1/messages`. Only the model id is
rewritten and `max_tokens` is capped at each model's output limit.

| Variable | Meaning |
|---|---|
| `CCP_AIGW_API_KEY` or `AIGW_KEY` | API key from <https://aigw.cern.ch/ui> (team, then Models: All Team Models) |
| `CCP_AIGW_BASE_URL` | Default `https://aigw.cern.ch/v1` |
| `CCP_AIGW_MODELS` | Comma list of extra gateway model ids, for models added after this build |
| `CCP_AIGW_PROXY` | Unset: the CERN SOCKS tunnel on `127.0.0.1:8080` whenever it listens, else direct. `direct`: never a proxy. Any URL (e.g. `socks5h://127.0.0.1:1080`): always that proxy |

The gateway answers only inside CERN. Off-site, requests go through the SOCKS
tunnel (`ssh -D 8080` to lxplus, kept up by the `ch.cern.socks-proxy` launchd
daemon in dotfiles, `socks status`), so neither the VPN nor a restart is
needed when moving between networks. If the gateway cannot be reached, the
error names the route that was tried.

```sh
export ANTHROPIC_BASE_URL=http://127.0.0.1:18765
export ANTHROPIC_AUTH_TOKEN=anything
export ANTHROPIC_MODEL=aigw/glm-5.3-flash-int4
export ANTHROPIC_DEFAULT_HAIKU_MODEL=aigw/gpt-oss-20b
claude
```

Models (bare or `aigw/` prefixed): `glm-5.3-flash-int4`,
`qwen3.8-flash-next-int4`, `qwen3.8-27b-fp16`, `gemma-4-12b-it-qat-w4a16-ct`,
`gpt-oss-20b`, `hf-qwen3-32b-awq`. The code lives in `src/providers/aigw/`.

## Launchers

Three ways to start Claude Code, chosen by a `claude` shell function in
dotfiles (`scripts/aliases.sh`):

| Command | Launcher | Models | Setup |
|---|---|---|---|
| `claude` | Claude Code itself | Anthropic | `~/.claude`, everything |
| `claude --astra` | `contrib/claude-astra` | Astra 6.3 (max effort), 6.2 | `~/.claude`, everything |
| `claude --cern` | `contrib/claude-cern` | CERN gateway only, GLM 5.3 Flash at max effort by default | sandboxed, see below; `-h` lists the sandbox |

All three run with bypass permissions. `--astra` and `--cern` need
`claude-code-proxy serve` running. Local install, so a rebuild updates them in
place:

```sh
ln -sfn "$PWD/target/release/claude-code-proxy" ~/.local/bin/claude-code-proxy
ln -sfn "$PWD/contrib/claude-astra" ~/.local/bin/claude-astra
ln -sfn "$PWD/contrib/claude-cern" ~/.local/bin/claude-cern
```

Claude Code does not know these models and would assume a 1M-token context.
Each `/model` row sets `behavesAs: claude-sonnet-4-6` (200k window, no
warning); `modelSettings.autoCompactWindow` lowers it to 110k for the two 131k
CERN models. `effortLevel` in a `--settings` file is ignored, so `claude-astra`
passes `--effort max`. Codex's `ultra` effort is not accepted through the
Responses API (only none to max), so max is the ceiling.

`claude-astra` sets no token, so Claude Code keeps the claude.ai login and its
connectors; the token only reaches the local proxy, which uses its own
upstream credentials. In its `/model`, Enter saves the pick into
`~/.claude/settings.json`, the default of plain `claude` too; use `s` for the
session only. gpt-oss-20b (32k) and hf-qwen3-32b-awq (16k) are too small for
Claude Code's prompt and are left out of the pickers.

## Contained sessions on CERN models: `claude-cern`

`contrib/claude-cern` (linked as `~/.local/bin/claude-cern`) starts Claude
Code on CERN models only, contained to the folder it is started in:

- **macOS sandbox** (`contrib/cern-sandbox.sb`, via `sandbox-exec`) around the
  whole Claude Code process, so every tool, hook and subprocess: the home
  folder is closed (no reads, no listings, no writes) except the current
  folder, `~/.claude-cern`, the Claude Code binary and `~/.gitconfig`. Paths
  outside home (`/opt/homebrew`, `/tmp`) and the network stay open. File
  metadata (existence, size) stays readable so paths resolve.
- **Separate config** `~/.claude-cern` (`CLAUDE_CONFIG_DIR`): none of the
  personal `CLAUDE.md`, memory, MCP servers, hooks or plugins of `~/.claude`.
  Its `settings.json` is copied from `contrib/cern-settings.json` on every start.
- **Token instead of the claude.ai login**, so claude.ai connectors stay off.
- **Bypass permissions by default**, as in `~/.claude`: the sandbox is the boundary.
- `/model` lists CERN models only (`replaceBuiltInOptions`); background tasks
  use `aigw/gpt-oss-20b`, so no request leaves for OpenAI or Anthropic.

More folders, each closed by default:

```sh
claude-cern --add-dir ../other-repo        # read and write
claude-cern --read-dir ~/code/reference    # read only
export CLAUDE_CERN_DIRS=/path/a:/path/b    # always read and write
export CLAUDE_CERN_READ_DIRS=/path/c       # always read only
```

Each folder is opened in the sandbox and passed to Claude Code as
`--add-dir`. It refuses to start in, or open, `$HOME` or `/`. SSH keys are closed, so `git push`
from inside a session fails; push from a normal shell.

## Background service and menu bar

`contrib/macos/install.sh` sets up two launchd agents:

- `com.paris.claude-code-proxy` runs `contrib/macos/ccp-serve`: `claude-code-proxy
  serve` at login, restarted if it stops, with `AIGW_KEY` read from
  `~/.secrets/cern_secrets.sh` (launchd has no shell environment). Log:
  `~/Library/Logs/claude-code-proxy.log`.
- `com.paris.claude-code-proxy-menubar` runs ProxyBar (`contrib/macos/ProxyBar.swift`,
  built by the installer into `~/.local/bin/proxybar`), kept alive by launchd:
  "CCP" in the menu bar with a green dot while the proxy answers on :18765, a
  red ring when it does not, and a spinning green dot plus the in-flight count
  ("CCP 2") while requests run or for 1.5 s after one finishes (from
  `/monitor`, polled every second). Its menu starts Claude, Claude Astra,
  Claude CERN and Claude agents in new iTerm windows (the first three in a
  remembered folder, CERN in folders picked each time: the first is where it
  starts, the rest are added with `--add-dir`), shows uptime, opens the live
  dashboard (`claude-code-proxy monitor`) in iTerm, restarts or stops the
  service, and opens the log.

Both start at login. Re-running `install.sh` rebuilds ProxyBar and restarts
it, but leaves the proxy running unless its launchd plist changed.

After a rebuild of the proxy, restart it from the menu (or
`launchctl kickstart -k gui/$(id -u)/com.paris.claude-code-proxy`).

## Keeping up with upstream

```sh
git fetch upstream
git rebase upstream/main      # or merge
cargo build --release
```

Build: `cargo build --release`, binary at `target/release/claude-code-proxy`.
