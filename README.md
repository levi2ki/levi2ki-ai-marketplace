# levi2ki-ai-marketplace

A personal marketplace of plugins and skills for different AI harnesses.

## Structure

```
.claude-plugin/marketplace.json   # catalog for Claude Code
plugins/                          # Claude Code plugins (.claude-plugin/plugin.json)
  model-statusline/
skills/                           # shared skills (coming later)
```

A catalog for another harness is a separate manifest that points at the same sources. Logic and content are shared; only the manifests differ, so, for example, Codex does not see mods written for Claude.

## Plugins

| Plugin | What it does |
|---|---|
| `model-statusline` | A Claude Code status line: the real context window and fill of the selected OpenCode model, the live effort level, and the levels the model takes. |

See each plugin's README for details and installation.

## Install the marketplace

```
/plugin marketplace add levi2ki/levi2ki-ai-marketplace
```

Then:

```
/plugin install model-statusline@levi2ki-ai-marketplace
```

## License

MIT — see [LICENSE](./LICENSE).
