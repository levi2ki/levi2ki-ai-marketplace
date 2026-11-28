#!/usr/bin/env bash
# Installs the status line script to a stable path and prints what to set.
set -e

: "${HOME:?HOME is not set}"

here=$(cd "$(dirname "$0")" && pwd)
bin_dir="${MODELSTATUS_BIN_DIR:-$HOME/.local/bin}"
dest="${bin_dir}/model-statusline.sh"
config_dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"

mkdir -p "$bin_dir"

if [ -L "$dest" ]; then
  echo "Refusing: ${dest} is a symlink; remove it first." >&2
  exit 1
fi

cp "${here}/statusline/model-statusline.sh" "$dest"
chmod 0755 "$dest"

echo "Installed: ${dest}"
echo
echo "Add to ${config_dir}/settings.json:"
if command -v jq >/dev/null 2>&1; then
  cmd_json=$(jq -cn --arg c "bash \"${dest}\"" '$c')
else
  dest_json=$(printf '%s' "$dest" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')
  cmd_json="\"bash \\\"${dest_json}\\\"\""
fi
printf '  "statusLine": { "command": %s }\n' "$cmd_json"
echo
echo "Optional, in ~/.zshrc (the console fallback; keeps the key in Keychain):"
echo "  export MODELSTATUS_CONSOLE_KEY_COMMAND='security find-generic-password -s opencode-console-models-key -w'"
