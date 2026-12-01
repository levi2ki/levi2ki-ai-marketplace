# glm-usage

A Claude Code mod that monitors a Z.ai **GLM Coding Plan** subscription: quota windows, per-model token and credit spend, subscription terms and manual quota resets.

A colored band above the prompt shows the live quota usage:

```
GLM 5h 45% · resets 14:32 · wk 30%
```

- Quota color: green below 50%, yellow 50–79%, red at 80%+; the 5-hour window shows its reset time (device timezone, 24-hour format).
- `/glm-usage` opens a pane with the details: quota bars with reset times (`2026-12-01 at 14:32`), a 7-day token chart (`28.56M`-style numbers), per-model tokens and credits, credit totals with the cache hit rate and off-peak usage rate, subscription product/terms/price and manual reset counts.
- The band and pane refresh on every turn completion and on a timer (default 5 minutes).

Data comes from the undocumented Z.ai console API (`/api/monitor/usage/*`, `/api/biz/subscription`, `/api/biz/customer-package-reset`), authorized with the Coding Plan key as `Authorization: Bearer`.

## Key handling

The key never has to sit in `settings.json` in plain text. Three sources, highest priority first, configured in `/config` → `glm-usage`:

- **Command that prints the key** — any shell command writing the key to stdout (`security find-generic-password -s glm-key -w`, `op read ...`, `cat ~/.glm-key`); run on every refresh, nothing is stored.
- **Environment variable name** — read from the engine process environment (`printenv`).
- **API key** — the literal key; works, but stays readable in the settings file.

## Installation

```
/plugin install glm-usage --marketplace levi2ki/levi2ki-ai-marketplace
```
