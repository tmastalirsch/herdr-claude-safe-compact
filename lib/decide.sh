#!/usr/bin/env bash
# Pure decision logic: no herdr calls, no filesystem, no side effects.

# decide <usable_pct> <threshold> <hard_threshold> <agent_status> <handoff_age> <max_age> <marker>
#   handoff_age : seconds since the newest agent-written handoff, "" if none
#   marker      : 1 when /compact was already sent for this fill
# Prints one of: send | send-blind | wait | wait-busy | wait-handoff | reset | skip
#
# Two rules, deliberately separate:
#   threshold      — compact only once the reasoning is on disk (the normal case)
#   hard_threshold — compact anyway, because auto-compaction is imminent and doing
#                    it while the agent is idle still beats being cut off mid-task
# The two verdicts are distinct so the log says which one happened.
decide() {
  local usable="$1" threshold="$2" hard="$3" status="$4" age="$5" max_age="$6" marker="$7"
  [[ "$usable" =~ ^[0-9]+$ ]] || { printf 'skip'; return; }
  if (( usable < threshold )); then
    (( marker == 1 )) && printf 'reset' || printf 'skip'
    return
  fi
  (( marker == 1 )) && { printf 'wait'; return; }        # one compaction per fill
  case "$status" in
    idle|done) ;;
    *) printf 'wait-busy'; return ;;                     # never interrupt work
  esac
  # Normal path: no compaction without the reasoning on disk.
  if [[ "$age" =~ ^[0-9]+$ ]] && (( age <= max_age )); then printf 'send'; return; fi
  # Last resort: past the hard threshold the choice is not "compact or not" but
  # "compact now while idle, or get compacted mid-task a moment later".
  [[ "$hard" =~ ^[0-9]+$ ]] && (( usable >= hard )) && { printf 'send-blind'; return; }
  printf 'wait-handoff'
}

# slug_for <path> — MUST stay identical to the handoff plugin's function, since
# it is how this plugin locates that plugin's notes. Pinned by tests on both
# sides: a divergence fails the suite instead of silently finding nothing.
slug_for() {
  local p="$1"
  [[ -n "$p" ]] || { printf 'unknown'; return; }
  local clean="${p%/}"
  [[ -z "$clean" ]] && clean="/"
  local base
  if [[ "$clean" == "/" ]]; then base="root"; else base="$(basename "$clean")"; fi
  printf '%s-%s' "$base" "$(printf '%s' "$clean" | shasum | cut -c1-6)"
}
