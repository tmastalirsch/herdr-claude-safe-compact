#!/usr/bin/env bash
# Tests for the loop: fixture agent list + fixture state -> which panes get /compact.
# The herdr call is stubbed, so nothing is ever sent to a real pane.
cd "$(dirname "$0")"; ROOT="$PWD"
fail=0
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

export CLAUDE_CONTEXT_METER_DIR="$TMP/meter"
export HANDOFF_DIR="$TMP/handoff"
export HERDR_PLUGIN_STATE_DIR="$TMP/state"
export SC_AGENT_LIST_CMD="cat fixtures/agent-list.json"
export SC_PROMPT_CMD="bash $TMP/stub-prompt.sh"
export SC_THRESHOLD=80 SC_HARD_THRESHOLD=96 SC_HANDOFF_MAX_AGE=3600 SC_STALE=180
mkdir -p "$TMP/meter/sessions" "$TMP/handoff" "$TMP/state"
printf '#!/usr/bin/env bash\nprintf "%%s %%s\\n" "$1" "$2" >> "%s/sent.log"\n' "$TMP" > "$TMP/stub-prompt.sh"

now=$(date +%s)
# meter state: <sid> <usable> <age of the metric> <project dir>
meter() { printf '{"session_id":"%s","usable":%d,"raw":0,"used_tokens":0,"window":1000000,"model":"Opus","dir":"%s","ts":%d}\n' \
  "$1" "$2" "$4" "$(( now - $3 ))" > "$CLAUDE_CONTEXT_METER_DIR/sessions/$1.json"; }
# a handoff note for a project dir, <age> seconds old
handoff() { local d; d="$HANDOFF_DIR/$(bash -c "source $ROOT/lib/decide.sh; slug_for '$1'")"
  mkdir -p "$d"; printf 'note\n' > "$d/$(( now - $2 ))-agent-500.md"; }

meter sid-a 85 10  /proj/alpha   ; handoff /proj/alpha 60      # idle, fresh handoff  -> send
meter sid-b 85 10  /proj/beta    ; handoff /proj/beta  60      # working              -> nothing
meter sid-c 85 10  /proj/gamma                                 # idle, no handoff     -> nothing
meter sid-d 98 10  /proj/delta                                 # idle, desperate      -> send-blind
meter sid-e 85 900 /proj/epsilon ; handoff /proj/epsilon 60    # metrics stale        -> nothing
meter sid-f 20 10  /proj/zeta    ; handoff /proj/zeta  60      # below threshold      -> nothing

log="$(bash safe-compact.sh --once 2>&1)"
sent="$(sort "$TMP/sent.log" 2>/dev/null)"

t() { if [[ "$3" == "$2" ]]; then echo "ok   $1"
      else echo "FAIL $1"; echo "       want '$2'"; echo "        got '$3'"; fail=1; fi; }
has() { if [[ "$3" == *"$2"* ]]; then echo "ok   $1"
        else echo "FAIL $1"; echo "       '$2' missing from log"; fail=1; fi; }
hasnt() { if [[ "$3" != *"$2"* ]]; then echo "ok   $1"
          else echo "FAIL $1"; echo "       '$2' should not appear"; fail=1; fi; }

echo "── exactly the two panes that should be compacted, and no others"
t "sent list" "$(printf 'w1:p1 /compact\nw2:p2 /compact')" "$sent"

echo "── and the log says why for each"
has "fresh handoff -> send"        "w1:p1 send"          "$log"
has "desperate -> send-blind"      "w2:p2 send-blind"    "$log"
has "working -> wait-busy"         "w1:p2 wait-busy"     "$log"
has "no handoff -> wait-handoff"   "w2:p1 wait-handoff"  "$log"
has "stale metrics are skipped"    "w3:p1 stale"         "$log"
has "below threshold -> skip"      "w3:p2 skip"          "$log"
hasnt "codex is ignored"           "w9:p1"               "$log"

echo "── one compaction per fill: a second tick sends nothing more"
: > "$TMP/sent.log"
log2="$(bash safe-compact.sh --once 2>&1)"
t "nothing sent again" "" "$(cat "$TMP/sent.log" 2>/dev/null)"
has "marker respected" "w1:p1 wait" "$log2"

echo "── once usage drops the marker is cleared, so the next fill may compact again"
meter sid-a 20 10 /proj/alpha
log3="$(bash safe-compact.sh --once 2>&1)"
has "marker reset" "w1:p1 reset" "$log3"
meter sid-a 85 10 /proj/alpha
: > "$TMP/sent.log"
bash safe-compact.sh --once >/dev/null 2>&1
t "compacts again after the reset" "w1:p1 /compact" "$(cat "$TMP/sent.log" 2>/dev/null)"

echo "── safety valves"
t "dry run sends nothing" "" \
  "$(: > "$TMP/sent.log"; meter sid-a 85 10 /proj/alpha; rm -f "$HERDR_PLUGIN_STATE_DIR"/sent-*; \
     SC_DRY_RUN=1 bash safe-compact.sh --once >/dev/null 2>&1; cat "$TMP/sent.log" 2>/dev/null)"
t "excluded pane is left alone" "" \
  "$(: > "$TMP/sent.log"; rm -f "$HERDR_PLUGIN_STATE_DIR"/sent-*; \
     SC_EXCLUDE_PANES="w1:p1 w2:p2" bash safe-compact.sh --once >/dev/null 2>&1; cat "$TMP/sent.log" 2>/dev/null)"
t "herdr unreachable exits 0" "0" \
  "$(SC_AGENT_LIST_CMD=false bash safe-compact.sh --once >/dev/null 2>&1; echo $?)"
t "garbage agent list exits 0" "0" \
  "$(SC_AGENT_LIST_CMD='echo broken' bash safe-compact.sh --once >/dev/null 2>&1; echo $?)"

echo "── the session pointer wins over the project dir"
# The status line reports the git root, the handoff hooks see the worktree. Without
# the pointer safe-compact looks in a directory that will never hold a note.
: > "$TMP/sent.log"; rm -f "$HERDR_PLUGIN_STATE_DIR"/sent-*
for q in a b c d f; do meter "sid-$q" 20 10 /proj/quiet; done   # only sid-e is in range
meter sid-e 85 10 /proj/git-root                                # metric says git root...
handoff /proj/git-root/.worktrees/feature 60                    # ...note lives in the worktree
mkdir -p "$HANDOFF_DIR/.by-session"
bash -c "source $ROOT/lib/decide.sh; slug_for '/proj/git-root/.worktrees/feature'" \
  > "$HANDOFF_DIR/.by-session/sid-e"
bash safe-compact.sh --once >/dev/null 2>&1
t "pointer finds the note the path would miss" "w3:p1 /compact" "$(cat "$TMP/sent.log" 2>/dev/null)"

echo "── without the pointer the same setup finds nothing"
: > "$TMP/sent.log"; rm -f "$HERDR_PLUGIN_STATE_DIR"/sent-* "$HANDOFF_DIR/.by-session/sid-e"
log5="$(bash safe-compact.sh --once 2>&1)"
t "no pointer, no note" "" "$(cat "$TMP/sent.log" 2>/dev/null)"
has "and it says so" "w3:p1 wait-handoff" "$log5"

if (( fail )); then echo; echo "FAILED"; else echo; echo "all tests green"; fi
exit $fail
