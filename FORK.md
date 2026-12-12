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

## Launcher and /model picker

`contrib/claude-proxy` starts Claude Code through the proxy (default
`http://127.0.0.1:18765`, model `gpt-6.3-astra`, background model
`gpt-6-luna`) with `contrib/model-picker.json`, which adds Astra and the
CERN models to `/model`. In the picker, `s` switches for the session only and
Enter saves the pick as the default.

Local install, so a rebuild updates both in place:

```sh
ln -sfn "$PWD/target/release/claude-code-proxy" ~/.local/bin/claude-code-proxy
ln -sfn "$PWD/contrib/claude-proxy" ~/.local/bin/claude-proxy
```

Claude Code does not know these models and would assume a 1M-token context.
Each picker row sets `behavesAs: claude-sonnet-4-6`, which gives a 200k window
and silences the warning. The launcher sets no token, so Claude Code keeps the
claude.ai login and its connectors; the token only reaches the local proxy,
which uses its own upstream credentials. For Qwen 3.8 27B or Gemma (131k),
start with
`CLAUDE_CODE_AUTO_COMPACT_WINDOW=110000 claude-proxy`. gpt-oss-20b (32k) and
hf-qwen3-32b-awq (16k) are too small for Claude Code's prompt and are left out
of the picker.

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

## Keeping up with upstream

```sh
git fetch upstream
git rebase upstream/main      # or merge
cargo build --release
```

Build: `cargo build --release`, binary at `target/release/claude-code-proxy`.
