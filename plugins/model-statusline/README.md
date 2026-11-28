# model-statusline

A status line for Claude Code: the selected OpenCode model, its **real** context window and fill, the live effort level, and the levels the model takes.

```
opencode-go/deepseek-v4.1-flash | my-app | main | effort low·high·max | ctx: 47% / 1M | 5h: 12%
```

- `ctx: 47% / 1M` — the percentage is computed from the model's actual window (not from Claude Code's table); when the engine thinks otherwise, `(claude waits …)` is appended. A value above 100% means the real window is exceeded.
- `effort low·high·max` — the session level from the status line input: the chosen one is highlighted; a level the model does not list is inserted in scale order and shown in red.
- `5h` — the five-hour limit. Segments can be turned off (`MODELSTATUS_SHOW_*`); colors with `NO_COLOR`.

## Installation

The plugin ships the script and this guide; a plugin cannot set `statusLine.command` — that is one line in `settings.json`.

### 1. Get the script

From the repository:

```sh
git clone https://github.com/levi2ki/levi2ki-ai-marketplace
bash levi2ki-ai-marketplace/plugins/model-statusline/install.sh
```

The script is copied to `~/.local/bin/model-statusline.sh`.

Or through the Claude Code marketplace:

```
/plugin marketplace add levi2ki/levi2ki-ai-marketplace
/plugin install model-statusline@levi2ki-ai-marketplace
```

Then run `bash <plugin dir>/install.sh` (copies the script to `~/.local/bin`; change the destination with `MODELSTATUS_BIN_DIR`): the plugin install path changes on updates, so `statusLine.command` must not point into it.

### 2. Wire it up

`${CLAUDE_CONFIG_DIR:-~/.claude}/settings.json`:

```json
"statusLine": {
  "command": "bash /Users/<you>/.local/bin/model-statusline.sh"
}
```

### 3. Set the variables

Everything is configured with `MODELSTATUS_`-prefixed variables; keep them in `~/.zshrc` or a launch wrapper. A literal key value (`MODELSTATUS_CONSOLE_KEY`) is supported but not recommended: prefer a Keychain command so the secret never reaches the environment.

| Variable | Default | Purpose |
|---|---|---|
| `MODELSTATUS_SOURCES` | `local,console,public` | source order and set; the default applies only while the variable is unset, an empty value means no sources |
| `MODELSTATUS_CACHE_DIR` | `${XDG_CACHE_HOME:-~/.cache}/model-statusline` | `models.json` cache, key `model\|cwd` |
| `MODELSTATUS_TTL_LOCAL` | `60` | local server TTL |
| `MODELSTATUS_TTL_CONSOLE` | `300` | console TTL |
| `MODELSTATUS_TTL_PUBLIC` | `600` | public catalog TTL |
| `MODELSTATUS_TTL_MISS` | `60` | how often to retry when the model was not found |
| `MODELSTATUS_OPENCODE_SERVICE_FILE` | `~/.local/state/opencode/service.json` | local server `url` + `password` |
| `MODELSTATUS_OPENCODE_URL` / `_PASSWORD` | — | override the file |
| `MODELSTATUS_CONSOLE_KEY` / `_KEY_COMMAND` / `_KEY_FILE` | — | console key: literal, command or file |
| `MODELSTATUS_CONSOLE_URL` / `_PUBLIC_URL` | OpenCode APIs | API addresses |
| `MODELSTATUS_SHOW_EFFORT` / `_CTX` / `_RATE` | `1` | enable or disable segments |
| `NO_COLOR` / `MODELSTATUS_COLOR=0` | — | no ANSI |

Example `~/.zshrc`:

```sh
export MODELSTATUS_CONSOLE_KEY_COMMAND='security find-generic-password -s opencode-console-models-key -w'
export MODELSTATUS_SOURCES='local,console,public'
# export MODELSTATUS_CACHE_DIR="$HOME/.cache/model-statusline"
# export MODELSTATUS_SHOW_RATE=0
```

## Sources (in priority order)

1. **Local OpenCode server** — what a request will actually carry: `GET /api/model?location[directory]=<cwd>`, Basic auth `opencode:<password>`; the window is `limit.context`, the levels are `variants[].id`.
2. **Console** — `GET https://opencode.ai/console/api/v1/models` with a key (Bearer): it sees custom providers and console-side edits.
3. **Public catalog** — `https://opencode.ai/inference/v1/models`, no key; it does not distinguish providers (the first entry with a matching id wins).

If a source is unavailable, the next one is used. The network is touched only when the TTL expires.

## Console key (optional)

Keep it in Keychain and pass a command through the variable:

```sh
security add-generic-password -a opencode -s opencode-console-models-key -w
export MODELSTATUS_CONSOLE_KEY_COMMAND='security find-generic-password -s opencode-console-models-key -w'
```

`Models: Read` is enough. Without a key the chain is local → public.

## Cache

`${MODELSTATUS_CACHE_DIR}` → `models.json`, multi-model: `model|cwd` → `{ model, cwd, source, at, checked, context, output, efforts }`. Writes are serialized by a lock: only the owner writes, the losers skip the update, so the cache is never corrupted; the swap is atomic and up to 64 entries are kept. A miss is cached for `MODELSTATUS_TTL_MISS` (the same value is the pause between retries after a failure). When a scheduled refresh fails, the last known figures stay on screen and the next attempt waits `MODELSTATUS_TTL_MISS`.

## Dependencies and license

Requires `bash`, `jq`, `awk`, `sed`, and (for the sources) `curl`; without `jq` the line prints a message and exits. Licensed under MIT (see `LICENSE` in the repository root).

## Known limitations

- Launched from a GUI/IDE, `~/.zshrc` variables may not be inherited — set them in the launch wrapper.
- The OpenCode setup CLI may overwrite `statusLine.command` — keep a backed-up copy.
- In headless/desktop sessions the status line does not run: the line exists only where it is rendered.
- A plugin cannot set `statusLine.command` itself — that is a Claude Code limitation.
- `MODELSTATUS_OPENCODE_SERVICE_FILE` is the only name for the service.json path; the former `OPENCODE_SERVICE_FILE` is no longer read.
