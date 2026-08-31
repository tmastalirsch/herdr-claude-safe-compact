#!/usr/bin/env bash
# herdr startup hook: sends /compact to idle Claude panes — but only once the
# reasoning is safely on disk, or once auto-compaction is imminent anyway.
#   safe-compact.sh          loop, as long as the herdr server lives
#   safe-compact.sh --once   a single tick, logging to stdout (testable)
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib/decide.sh" || exit 1

load_conf() {
  local conf="${HERDR_PLUGIN_CONFIG_DIR:-$HOME/.config/claude-safe-compact}/config"
  [[ -f "$conf" ]] && source "$conf"
  HERDR="${HERDR_BIN_PATH:-herdr}"
  AGENT_LIST_CMD="${SC_AGENT_LIST_CMD:-$HERDR agent list}"
  PROMPT_CMD="${SC_PROMPT_CMD:-$HERDR agent prompt}"
  METER_DIR="${CLAUDE_CONTEXT_METER_DIR:-$HOME/.local/state/claude-context-meter}/sessions"
  HANDOFFS="${HANDOFF_DIR:-$HOME/.local/state/claude-compact-handoff}"
  STATE="${HERDR_PLUGIN_STATE_DIR:-$HOME/.local/state/claude-safe-compact}"
  THRESHOLD="${SC_THRESHOLD:-80}"
  HARD_THRESHOLD="${SC_HARD_THRESHOLD:-96}"
  HANDOFF_MAX_AGE="${SC_HANDOFF_MAX_AGE:-3600}"
  INTERVAL="${SC_INTERVAL:-15}"
  STALE="${SC_STALE:-180}"
  EXCLUDE_PANES="${SC_EXCLUDE_PANES:-}"
  DRY_RUN="${SC_DRY_RUN:-0}"
  mkdir -p "$STATE" 2>/dev/null
}

log() { printf '%s %s\n' "$(date '+%H:%M:%S')" "$*"; }

# Newest agent-written handoff for a project directory, as an age in seconds.
# Empty when there is none. The epoch lives in the file name.
handoff_age() {
  local proj="$1" now="$2" sid="$3" dir newest="" slug=""
  # The status line reports the git root; the handoff hooks see the actual cwd.
  # In a git worktree those differ, so the pointer the handoff plugin writes per
  # session wins over deriving the directory from the path.
  [[ -n "$sid" && -f "$HANDOFFS/.by-session/$sid" ]] && slug="$(cat "$HANDOFFS/.by-session/$sid" 2>/dev/null)"
  [[ -n "$slug" ]] || { [[ -n "$proj" ]] || return 0; slug="$(slug_for "$proj")"; }
  dir="$HANDOFFS/$slug"
  [[ -d "$dir" ]] || return 0
  local f
  for f in "$dir"/[0-9]*-agent-*.md; do
    [[ -f "$f" ]] || continue
    [[ -z "$newest" || "$(basename "$f")" > "$(basename "$newest")" ]] && newest="$f"
  done
  [[ -n "$newest" ]] || return 0
  local epoch="${newest##*/}"; epoch="${epoch%%-*}"
  [[ "$epoch" =~ ^[0-9]+$ ]] || return 0
  local age=$(( now - epoch ))
  (( age < 0 )) && age=0
  printf '%s' "$age"
}

tick() {
  local now; now="$(date +%s)"
  local agents
  agents="$($AGENT_LIST_CMD 2>/dev/null)" || { log "herdr unreachable"; return 0; }
  [[ -n "$agents" ]] || { log "herdr unreachable"; return 0; }
  local rows
  rows="$(printf '%s' "$agents" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    agents = (d.get("result") or {}).get("agents")
    if agents is None: raise ValueError
except Exception:
    sys.exit(1)
for a in agents:
    if a.get("agent") != "claude": continue
    sid = (a.get("agent_session") or {}).get("value") or ""
    if not sid: continue
    print("\t".join((a.get("pane_id") or "?", sid, a.get("agent_status") or "unknown")))
' 2>/dev/null)" || { log "unreadable agent list"; return 0; }

  local pane sid status
  while IFS=$'\t' read -r pane sid status; do
    [[ -n "$pane" ]] || continue
    if [[ " $EXCLUDE_PANES " == *" $pane "* ]]; then log "$pane excluded"; continue; fi
    local sf="$METER_DIR/$sid.json"
    if [[ ! -f "$sf" ]]; then log "$pane no metrics"; continue; fi
    local usable ts proj
    read -r usable ts proj < <(python3 -c '
import json, sys
try: d = json.load(open(sys.argv[1]))
except Exception: raise SystemExit
print(d.get("usable", ""), d.get("ts", 0), d.get("dir", ""))' "$sf" 2>/dev/null)
    if (( now - ${ts:-0} > STALE )); then log "$pane stale metrics"; continue; fi

    local marker="$STATE/sent-$sid" m=0
    [[ -f "$marker" ]] && m=1
    local age; age="$(handoff_age "$proj" "$now" "$sid")"
    local verdict
    verdict="$(decide "$usable" "$THRESHOLD" "$HARD_THRESHOLD" "$status" "$age" "$HANDOFF_MAX_AGE" "$m")"
    log "$pane $verdict (usable=${usable}% status=$status handoff=${age:-none})"

    case "$verdict" in
      send|send-blind)
        if [[ "$DRY_RUN" == 1 ]]; then log "$pane dry run, nothing sent"; continue; fi
        if $PROMPT_CMD "$pane" "/compact" >/dev/null 2>&1; then touch "$marker"
        else log "$pane prompt failed"; fi ;;
      reset) rm -f "$marker" ;;
    esac
  done <<< "$rows"
  return 0
}

load_conf
if [[ "${1:-}" == "--once" ]]; then tick; exit 0; fi

# Single instance. A hand-started loop and the herdr startup hook must not both
# run — two loops would each send /compact for the same fill.
# Fixed path on purpose: herdr may hand the startup hook a different
# HERDR_PLUGIN_STATE_DIR than a hand-started loop uses, and a lock the two
# instances cannot both see is no lock at all.
LOCK="$HOME/.local/state/claude-safe-compact/safe-compact.pid"
mkdir -p "$(dirname "$LOCK")" 2>/dev/null
if [[ -f "$LOCK" ]] && kill -0 "$(cat "$LOCK" 2>/dev/null)" 2>/dev/null; then
  printf 'safe-compact already running (pid %s)\n' "$(cat "$LOCK")" >&2
  exit 0
fi
printf '%s' "$$" > "$LOCK"
trap 'rm -f "$LOCK"' EXIT

LOGFILE="$STATE/safe-compact.log"
log "started (pid $$)" >> "$LOGFILE"
while :; do load_conf; tick >> "$LOGFILE" 2>&1; sleep "$INTERVAL"; done
