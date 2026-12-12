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

The gateway is reachable only from the CERN network or VPN.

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

## Keeping up with upstream

```sh
git fetch upstream
git rebase upstream/main      # or merge
cargo build --release
```

Build: `cargo build --release`, binary at `target/release/claude-code-proxy`.
