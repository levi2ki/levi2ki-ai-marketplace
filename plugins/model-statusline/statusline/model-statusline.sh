#!/usr/bin/env bash
# model-statusline: model, directory, branch, live effort, and the model's real
# context window, for Claude Code's status line.
#
# Everything is configured by environment variables; see README.md.
#
#   MODELSTATUS_SOURCES                 local,console,public (default: all, in order)
#   MODELSTATUS_CACHE_DIR               default ${XDG_CACHE_HOME:-$HOME/.cache}/model-statusline
#   MODELSTATUS_TTL_LOCAL               seconds, default 60
#   MODELSTATUS_TTL_CONSOLE             seconds, default 300
#   MODELSTATUS_TTL_PUBLIC              seconds, default 600
#   MODELSTATUS_TTL_MISS                seconds for a model no source knew, default 60
#   MODELSTATUS_OPENCODE_SERVICE_FILE   default ~/.local/state/opencode/service.json
#   MODELSTATUS_OPENCODE_URL            overrides the service file's url
#   MODELSTATUS_OPENCODE_PASSWORD       overrides the service file's password
#   MODELSTATUS_CONSOLE_KEY             the console key itself (not recommended)
#   MODELSTATUS_CONSOLE_KEY_COMMAND     a command printing it, e.g.
#                                         security find-generic-password -s my-key -w
#   MODELSTATUS_CONSOLE_KEY_FILE        a file holding it
#   MODELSTATUS_CONSOLE_URL             default https://opencode.ai/console/api/v1/models
#   MODELSTATUS_PUBLIC_URL              default https://opencode.ai/inference/v1/models
#   MODELSTATUS_SHOW_EFFORT/CTX/RATE    1 or 0, default 1
#   NO_COLOR or MODELSTATUS_COLOR=0     no ANSI colors

input=$(cat)

if ! command -v jq >/dev/null 2>&1; then
  printf 'model-statusline: jq is required\n'
  exit 0
fi

HAVE_CURL=1
command -v curl >/dev/null 2>&1 || HAVE_CURL=0

SOURCES="${MODELSTATUS_SOURCES-local,console,public}"
CACHE_DIR="${MODELSTATUS_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/model-statusline}"
TTL_LOCAL="${MODELSTATUS_TTL_LOCAL:-60}"
TTL_CONSOLE="${MODELSTATUS_TTL_CONSOLE:-300}"
TTL_PUBLIC="${MODELSTATUS_TTL_PUBLIC:-600}"
TTL_MISS="${MODELSTATUS_TTL_MISS:-60}"
ttl_value() {
  case "$1" in
    ''|*[!0-9]*) printf '%s' "$2" ;;
    *) if [ ${#1} -le 6 ] && [ "$1" -le 86400 ]; then printf '%s' "$1"; else printf '%s' "$2"; fi ;;
  esac
}
TTL_LOCAL=$(ttl_value "$TTL_LOCAL" 60)
TTL_CONSOLE=$(ttl_value "$TTL_CONSOLE" 300)
TTL_PUBLIC=$(ttl_value "$TTL_PUBLIC" 600)
TTL_MISS=$(ttl_value "$TTL_MISS" 60)
SERVICE_FILE="${MODELSTATUS_OPENCODE_SERVICE_FILE:-$HOME/.local/state/opencode/service.json}"
OPENCODE_URL="${MODELSTATUS_OPENCODE_URL:-}"
OPENCODE_PASSWORD="${MODELSTATUS_OPENCODE_PASSWORD:-}"
CONSOLE_URL="${MODELSTATUS_CONSOLE_URL:-https://opencode.ai/console/api/v1/models}"
PUBLIC_URL="${MODELSTATUS_PUBLIC_URL:-https://opencode.ai/inference/v1/models}"
SHOW_EFFORT="${MODELSTATUS_SHOW_EFFORT:-1}"
SHOW_CTX="${MODELSTATUS_SHOW_CTX:-1}"
SHOW_RATE="${MODELSTATUS_SHOW_RATE:-1}"

COLOR=1
if [ -n "${NO_COLOR:-}" ] || [ "${MODELSTATUS_COLOR:-1}" = "0" ]; then
  COLOR=0
fi

if [ "$COLOR" = 1 ]; then
  C=$'\033[2;36m'
  G=$'\033[2;90m'
  Y=$'\033[2;33m'
  GR=$'\033[2;32m'
  M=$'\033[2;35m'
  R=$'\033[0m'
  DIM=$'\033[2;90m'
  SEL=$'\033[1;35m'
  OFF=$'\033[1;31m'
  PG=$'\033[2;32m'
  PY=$'\033[2;33m'
  PR=$'\033[2;31m'
else
  C=''; G=''; Y=''; GR=''; M=''; R=''
  DIM=''; SEL=''; OFF=''
  PG=''; PY=''; PR=''
fi

sanitize() {
  printf '%s' "$1" | LC_ALL=C tr -d '\000-\037\177'
}

round_int() {
  LC_ALL=C awk -v n="${1:-0}" 'BEGIN { if (n == "") n = 0; printf "%.0f", n + 0 }' 2>/dev/null
}

# --- the session, as the engine hands it over --------------------------------
IFS=$'\x1f' read -r model_id model_name cwd effort used engine_window tokens five <<EOF
$(printf '%s' "$input" | jq -r '[(try (.model.id) catch null) // "", (try (.model.display_name) catch null) // "", (try (.workspace.current_dir // .cwd) catch null) // "", (try (.effort.level) catch null) // "", (try (.context_window.used_percentage) catch null) // "", (try (.context_window.context_window_size) catch null) // "", (try (.context_window.total_input_tokens) catch null) // "", (try (.rate_limits.five_hour.used_percentage) catch null) // ""] | map(tostring | gsub("[[:cntrl:]]"; " ")) | join("\u001f")' 2>/dev/null)
EOF

model_id=$(sanitize "$model_id")
model_name=$(sanitize "$model_name")
effort=$(sanitize "$effort")

case "$engine_window" in ''|*[!0-9]*) engine_window="" ;; esac
case "$tokens" in ''|*[!0-9]*) tokens="" ;; esac
case "$used" in ''|*[!0-9.]*) used="" ;; esac
case "$five" in
  -*) five=0 ;;
  ''|*[!0-9.]*) five="" ;;
esac

dir_name=$(sanitize "$(basename "$cwd" 2>/dev/null)")

branch=""
if [ -n "$cwd" ] && git -C "$cwd" --no-optional-locks rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  branch=$(git -C "$cwd" --no-optional-locks branch --show-current 2>/dev/null)
  if [ -z "$branch" ]; then
    branch=$(git -C "$cwd" --no-optional-locks rev-parse --short HEAD 2>/dev/null)
  fi
  branch=$(sanitize "$branch")
  branch_clean=$(printf '%s' "$branch" | jq -Rr 'gsub("[[:cntrl:]]"; "")' 2>/dev/null)
  if [ -n "$branch_clean" ]; then
    branch="$branch_clean"
  fi
fi

# --- the model's real figures, cached per model and directory ----------------
now=$(date +%s)
cache_file="${CACHE_DIR}/models.json"
cache_key="${model_id}|${cwd}"

context=""
output=""
efforts="[]"
cached_at=0
cached_checked=0
cached_source=""

if [ -f "$cache_file" ]; then
  IFS=$'\x1f' read -r cached_at cached_checked cached_source context output efforts <<EOF
$(jq -r --arg k "$cache_key" '.[$k] // {} | if type == "object" then . else {} end | [((.at // 0) | tostring), ((.checked // 0) | tostring), (.source // ""), ((.context // "") | tostring), ((.output // "") | tostring), ((.efforts // []) | tojson)] | map(tostring | gsub("[[:cntrl:]]"; " ")) | join("\u001f")' "$cache_file" 2>/dev/null)
EOF
fi

case "$cached_at" in
  ''|*[!0-9]*) cached_at=0 ;;
  *) if [ ${#cached_at} -le 12 ]; then cached_at=$((10#$cached_at)); else cached_at=0; fi ;;
esac
case "$cached_checked" in
  ''|*[!0-9]*) cached_checked=0 ;;
  *) if [ ${#cached_checked} -le 12 ]; then cached_checked=$((10#$cached_checked)); else cached_checked=0; fi ;;
esac
[ "$cached_at" -gt "$now" ] 2>/dev/null && cached_at=0
[ "$cached_checked" -gt "$now" ] 2>/dev/null && cached_checked=0

ttl="$TTL_MISS"
case "$cached_source" in
  local) ttl="$TTL_LOCAL" ;;
  console) ttl="$TTL_CONSOLE" ;;
  public) ttl="$TTL_PUBLIC" ;;
esac

# A miss is cached too: `at` alone says an entry was written. A stale entry
# with data is kept on screen: once a refresh fails, the next try waits
# TTL_MISS, so a dead network does not turn the line into "no data".
fresh=0
if [ -n "$model_id" ] && [ "$cached_at" -gt 0 ]; then
  if [ $((now - cached_at)) -lt "$ttl" ]; then
    fresh=1
  elif [ -n "$cached_source" ] && [ -n "$context" ] && [ "$cached_checked" -gt 0 ] \
    && [ $((now - cached_checked)) -lt "$TTL_MISS" ]; then
    fresh=1
  fi
fi

console_key() {
  if [ -n "${MODELSTATUS_CONSOLE_KEY:-}" ]; then
    printf '%s' "$MODELSTATUS_CONSOLE_KEY"
    return 0
  fi
  if [ -n "${MODELSTATUS_CONSOLE_KEY_COMMAND:-}" ]; then
    sh -c "$MODELSTATUS_CONSOLE_KEY_COMMAND" 2>/dev/null
    return 0
  fi
  if [ -n "${MODELSTATUS_CONSOLE_KEY_FILE:-}" ] && [ -f "$MODELSTATUS_CONSOLE_KEY_FILE" ]; then
    cat "$MODELSTATUS_CONSOLE_KEY_FILE" 2>/dev/null
    return 0
  fi
  return 1
}

# curl reads credentials from stdin, never from argv (they would show in ps).
cfg_escape() {
  printf '%s' "$1" | tr -d '\r\n' | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

if [ -n "$model_id" ] && [ "$fresh" = 0 ]; then
  prev_context="$context"
  prev_output="$output"
  prev_efforts="$efforts"
  prev_source="$cached_source"
  prev_at="$cached_at"

  context=""
  output=""
  efforts="[]"
  source=""
  answered=0

  provider="${model_id%%/*}"
  mid="${model_id#*/}"
  if [ "$provider" = "$model_id" ]; then
    provider=""
  fi

  IFS=',' read -r -a source_list <<EOF
$SOURCES
EOF

  for src in "${source_list[@]}"; do
    src=$(printf '%s' "$src" | LC_ALL=C tr -d '[:space:]')
    [ -n "$context" ] && break
    [ -z "$mid" ] && break

    case "$src" in
      local)
        url="$OPENCODE_URL"
        password="$OPENCODE_PASSWORD"
        if [ -z "$url" ] || [ -z "$password" ]; then
          IFS=$'\x1f' read -r file_url file_password <<EOF
$(jq -r '[.url // "", .password // ""] | join("\u001f")' "$SERVICE_FILE" 2>/dev/null)
EOF
          [ -z "$url" ] && url="$file_url"
          [ -z "$password" ] && password="$file_password"
        fi

        if [ "$HAVE_CURL" = 1 ] && [ -n "$url" ] && [ -n "$password" ]; then
          body=$(printf 'user = "opencode:%s"\n' "$(cfg_escape "$password")" \
            | curl -s -f --connect-timeout 1 --max-time 2 --config - \
              --get --data-urlencode "location[directory]=${cwd}" "${url}/api/model" 2>/dev/null)
          if [ -n "$body" ]; then
            extracted=$(printf '%s' "$body" | jq -r --arg p "$provider" --arg m "$mid" \
  'if (try (.data | type) catch "") == "array" then
     . as $r
     | ([ .data[]? | select((try (.modelID) catch "") == $m) ][0]) as $any
     | (if $p != ""
        then ([ .data[]? | select((try (.modelID) catch "") == $m and ((try (.providerID) catch "") == $p)) ][0]) // $any
        else $any end) as $model
     | [ (if ($model | type) == "object" then "1" else "0" end),
         (try (($model.limit.context // "") | tostring) catch ""),
         (try (($model.limit.output // "") | tostring) catch ""),
         (try (($model.variants // []) | map(try (.id) catch null) | map(select(type == "string")) | tojson) catch "[]") ]
     | join("\u001f")
   else empty end' 2>/dev/null)
            if [ -n "$extracted" ]; then
              IFS=$'\x1f' read -r found context output efforts <<EOF
$extracted
EOF
              if [ "$found" = 1 ]; then
                case "$context" in
                  ''|*[!0-9]*) : ;;
                  *) answered=1; source="local" ;;
                esac
              else
                answered=1
              fi
            fi
          fi
        fi
        ;;

      console)
        key=$(console_key)
        if [ "$HAVE_CURL" = 1 ] && [ -n "$key" ]; then
          body=$(printf 'header = "Authorization: Bearer %s"\n' "$(cfg_escape "$key")" \
            | curl -s -f --connect-timeout 2 --max-time 3 --config - \
              "${CONSOLE_URL}" 2>/dev/null)
          if [ -n "$body" ]; then
            extracted=$(printf '%s' "$body" | jq -r --arg p "$provider" --arg m "$mid" \
  'if (try (type) catch "") == "object" then
     . as $r
     | ([ $r | to_entries[]? | select((.value | type) == "object")
          | (.value.models | if type == "object" then to_entries else [] end)[]
          | select(.key == $m) | .value ][0]) as $any
     | (if $p != ""
        then ([ $r | to_entries[]? | select(.key == $p) | .value
                | (.models | if type == "object" then to_entries else [] end)[]
                | select(.key == $m) | .value ][0]) // $any
        else $any end) as $model
     | [ (if ($model | type) == "object" then "1" else "0" end),
         (try (($model.limit.context // "") | tostring) catch ""),
         (try (($model.limit.output // "") | tostring) catch ""),
         (try (($model.capabilities.reasoning.effort // []) | map(select(type == "string")) | tojson) catch "[]") ]
     | join("\u001f")
   else empty end' 2>/dev/null)
            if [ -n "$extracted" ]; then
              IFS=$'\x1f' read -r found context output efforts <<EOF
$extracted
EOF
              if [ "$found" = 1 ]; then
                case "$context" in
                  ''|*[!0-9]*) : ;;
                  *) answered=1; source="console" ;;
                esac
              else
                answered=1
              fi
            fi
          fi
        fi
        ;;

      public)
        if [ "$HAVE_CURL" = 1 ]; then
          body=$(curl -s -f --connect-timeout 2 --max-time 3 "${PUBLIC_URL}" 2>/dev/null)
          if [ -n "$body" ]; then
            extracted=$(printf '%s' "$body" | jq -r --arg m "$mid" \
  'if (try (.data | type) catch "") == "array" then
     . as $r
     | ([ $r.data[]? | select((try (.id) catch "") == $m) ][0]) as $byId
     | (if $byId != null then $byId
        else ([ $r.data[]? | select((try ((.canonical_id) | if type == "string" then endswith("/" + $m) else false end) catch false)) ][0])
        end) as $model
     | [ (if ($model | type) == "object" then "1" else "0" end),
         (try (($model.limit.context // "") | tostring) catch ""),
         (try (($model.limit.output // "") | tostring) catch ""),
         (try (($model.capabilities.reasoning.effort // []) | map(select(type == "string")) | tojson) catch "[]") ]
     | join("\u001f")
   else empty end' 2>/dev/null)
            if [ -n "$extracted" ]; then
              IFS=$'\x1f' read -r found context output efforts <<EOF
$extracted
EOF
              if [ "$found" = 1 ]; then
                case "$context" in
                  ''|*[!0-9]*) : ;;
                  *) answered=1; source="public" ;;
                esac
              else
                answered=1
              fi
            fi
          fi
        fi
        ;;
    esac
  done

  if ! printf '%s' "$efforts" | jq -e 'type == "array"' >/dev/null 2>&1; then
    efforts="[]"
  fi

  # A failed refresh keeps the last known-good figures and only records the try;
  # a source that answered without the model is a miss, not a failure.
  checked=$now
  if [ -n "$context" ]; then
    write_at="$now"
  elif [ -n "$prev_source" ] && [ -n "$prev_context" ] && [ "$answered" = 0 ]; then
    context="$prev_context"
    output="$prev_output"
    efforts="$prev_efforts"
    source="$prev_source"
    write_at="$prev_at"
  else
    write_at="$now"
  fi

  umask 077
  mkdir -p "$CACHE_DIR" 2>/dev/null

  cache_ok=0
  [ -d "$CACHE_DIR" ] && [ -w "$CACHE_DIR" ] && cache_ok=1

  lock_dir="${cache_file}.lock"
  locked=0
  tmp=""

  if [ "$cache_ok" = 1 ]; then
    tries=0
    while [ "$tries" -lt 10 ]; do
      if mkdir "$lock_dir" 2>/dev/null; then
        printf '%s' "$$" > "$lock_dir/pid" 2>/dev/null
        locked=1
        break
      fi
      if [ -d "$lock_dir" ]; then
        lock_pid=$(cat "$lock_dir/pid" 2>/dev/null)
        lock_live=0
        if [ -n "$lock_pid" ]; then
          kill -0 "$lock_pid" 2>/dev/null && lock_live=1
        else
          lock_at=$(date -r "$lock_dir" +%s 2>/dev/null)
          if [ -n "$lock_at" ] && [ $((now - lock_at)) -le 2 ]; then
            lock_live=1
          fi
        fi
        if [ "$lock_live" = 0 ]; then
          rm -f "$lock_dir/pid" 2>/dev/null
          rmdir "$lock_dir" 2>/dev/null && continue
        fi
      fi
      tries=$((tries + 1))
      sleep 0.03
    done
  fi

  if [ "$locked" = 1 ]; then
    trap 'if [ -f "$lock_dir/pid" ] && [ "$(cat "$lock_dir/pid" 2>/dev/null)" = "$$" ]; then rm -f "$lock_dir/pid" 2>/dev/null; rmdir "$lock_dir" 2>/dev/null; fi; [ -n "$tmp" ] && rm -f "$tmp" 2>/dev/null' EXIT
  fi

  # Only the process holding the lock merges; the others leave the cache be.
  if [ "$locked" = 1 ]; then
    entry=$(jq -cn --arg model "$model_id" --arg cwd "$cwd" --arg source "$source" \
      --argjson at "$write_at" --argjson checked "$checked" \
      --arg context "$context" --arg output "$output" \
      --argjson efforts "$efforts" \
      '{model: $model, cwd: $cwd, source: $source, at: $at, checked: $checked,
        context: ($context | if . == "" then null else (try tonumber catch null) end),
        output: ($output | if . == "" then null else (try tonumber catch null) end),
        efforts: $efforts}' 2>/dev/null)

    if [ -n "$entry" ]; then
      tmp=$(mktemp "${cache_file}.XXXXXX" 2>/dev/null) || tmp="${cache_file}.$$.tmp"
      wrote=0
      merge_jq='(if type == "object"
                then with_entries(select(.value | type == "object"))
                else {} end)
               | .[$k] = $e
               | (to_entries
                  | sort_by((.value | [(.at // 0), (.checked // 0)] | map(tonumber? // 0) | max))
                  | reverse | .[0:64] | from_entries)'
      if [ -f "$cache_file" ] && jq empty "$cache_file" >/dev/null 2>&1; then
        jq --arg k "$cache_key" --argjson e "$entry" "$merge_jq" \
          "$cache_file" > "$tmp" 2>/dev/null && wrote=1
      else
        jq -n --arg k "$cache_key" --argjson e "$entry" '{($k): $e}' > "$tmp" 2>/dev/null && wrote=1
      fi

      if [ "$wrote" = 1 ] && [ -s "$tmp" ] && jq empty "$tmp" >/dev/null 2>&1; then
        mv -f "$tmp" "$cache_file" 2>/dev/null
      fi
      rm -f "$tmp" 2>/dev/null
      tmp=""
    fi
  fi
fi

# --- rendering ---------------------------------------------------------------
fmt_tokens() {
  LC_ALL=C awk -v n="${1:-0}" 'BEGIN {
    if (n >= 1000000) {
      m = n / 1000000
      if (m == int(m)) printf "%dM", m; else printf "%.1fM", m
    } else if (n >= 1000) {
      k = int(n / 1000 + 0.5)
      if (k >= 1000) {
        m = n / 1000000
        if (m == int(m)) printf "%dM", m; else printf "%.1fM", m
      } else {
        printf "%dk", k
      }
    } else {
      printf "%d", n
    }
  }'
}

real_window="$context"
case "$real_window" in ''|*[!0-9]*) real_window="$engine_window" ;; esac
case "$real_window" in ''|*[!0-9]*) real_window="" ;; esac
pct=""
if [ -n "$tokens" ] && [ -n "$real_window" ] && [ "$real_window" != "0" ]; then
  pct=$(LC_ALL=C awk -v t="$tokens" -v w="$real_window" 'BEGIN { printf "%.0f", t * 100 / w }' 2>/dev/null)
elif [ -n "$used" ]; then
  if [ -n "$engine_window" ] && [ "$engine_window" != "0" ] && [ -n "$real_window" ] && [ "$real_window" != "0" ]; then
    pct=$(LC_ALL=C awk -v u="$used" -v e="$engine_window" -v r="$real_window" 'BEGIN { printf "%.0f", u * e / r }' 2>/dev/null)
  else
    pct=$(LC_ALL=C awk -v u="$used" 'BEGIN { printf "%.0f", u }' 2>/dev/null)
  fi
fi

effort_list=$(printf '%s' "$efforts" | jq -r --arg sel "$effort" \
  --arg selc "$SEL" --arg offc "$OFF" --arg dimc "$DIM" --arg reset "$R" \
  --arg sep "${DIM}·${R}" '
  def rank:
    {"minimal":0,"low":1,"medium":2,"high":3,"xhigh":4,"max":5}[.] // 99;
  (if type == "array"
   then map(select(type == "string") | gsub("[[:cntrl:]]"; ""))
   else [] end) as $list
  | (if $sel != "" and (($list | index($sel)) == null)
     then
       ([range(0; ($list | length))
         | select((($list[.] | rank)) > ($sel | rank))] | first) as $at
       | if $at == null then $list + [$sel]
         else $list[0:$at] + [$sel] + $list[$at:] end
     else $list end) as $shown
  | (($list | index($sel)) != null) as $listed
  | $shown
  | map(if . == $sel then
          (if $listed then $selc + . + $reset
           else $offc + . + $reset end)
        else $dimc + . + $reset end)
  | join($sep)' 2>/dev/null)

out=""
append() {
  if [ -z "$out" ]; then
    out="$1"
  else
    out="${out} ${G}|${R} $1"
  fi
}

label="${model_id:-$model_name}"
[ -n "$label" ] && append "${C}${label}${R}"
[ -n "$dir_name" ] && append "${Y}${dir_name}${R}"
[ -n "$branch" ] && append "${GR}${branch}${R}"

if [ "$SHOW_EFFORT" = 1 ]; then
  if [ -n "$effort_list" ]; then
    append "${G}effort${R} ${effort_list}"
  elif [ -n "$effort" ]; then
    append "${M}effort: ${effort}${R}"
  fi
fi

case "$pct" in
  -*) pct=0 ;;
esac

if [ "$SHOW_CTX" = 1 ] && [ -n "$pct" ]; then
  if [ "$pct" -ge 90 ] 2>/dev/null; then
    PC="$PR"
  elif [ "$pct" -ge 70 ] 2>/dev/null; then
    PC="$PY"
  else
    PC="$PG"
  fi

  ctx="${G}ctx:${R} ${PC}${pct}%${R}"

  if [ -n "$real_window" ] && [ "$real_window" != "0" ]; then
    ctx="${ctx} ${G}/${R} $(fmt_tokens "$real_window")"
  fi

  if [ -n "$engine_window" ] && [ "$engine_window" != "0" ] && [ -n "$context" ] && [ "$engine_window" != "$context" ]; then
    ctx="${ctx} ${PY}(claude waits $(fmt_tokens "$engine_window"))${R}"
  fi

  append "$ctx"
fi

if [ "$SHOW_RATE" = 1 ] && [ -n "$five" ]; then
  append "${M}5h: $(round_int "$five")%${R}"
fi

printf '%s' "$out"
