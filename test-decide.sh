#!/usr/bin/env bash
# Tests for the pure decision logic. No herdr calls, no filesystem.
cd "$(dirname "$0")"; source ./lib/decide.sh
fail=0
t() { local d="$1" w="$2"; shift 2; local g; g=$("$@")
      if [[ "$g" == "$w" ]]; then echo "ok   $d"
      else echo "FAIL $d"; echo "       want '$w'"; echo "        got '$g'"; fail=1; fi; }

# decide <usable> <threshold> <hard_threshold> <status> <handoff_age> <max_age> <marker>
# handoff_age: seconds since the newest agent note, or "" when there is none.
THR=80; HARD=96; MAX=3600
echo "── below the threshold nothing happens"
t "far below"              "skip"   decide 20 $THR $HARD idle    60 $MAX 0
t "just below"             "skip"   decide 79 $THR $HARD idle    60 $MAX 0
t "below, marker set"      "reset"  decide 20 $THR $HARD idle    60 $MAX 1

echo "── at or above the threshold, everything else in order"
t "at the threshold"       "send"   decide 80 $THR $HARD idle    60 $MAX 0
t "well above"             "send"   decide 95 $THR $HARD idle    60 $MAX 0
t "done counts as idle"    "send"   decide 90 $THR $HARD done    60 $MAX 0
t "handoff at the age cap" "send"   decide 90 $THR $HARD idle  3600 $MAX 0

echo "── never compact blind: no fresh handoff means wait"
t "no handoff at all"      "wait-handoff"  decide 90 $THR $HARD idle ""   $MAX 0
t "handoff too old"        "wait-handoff"  decide 90 $THR $HARD idle 3601 $MAX 0

echo "── never interrupt work"
t "working"                "wait-busy"  decide 90 $THR $HARD working 60 $MAX 0
t "blocked"                "wait-busy"  decide 90 $THR $HARD blocked 60 $MAX 0
t "unknown status"         "wait-busy"  decide 90 $THR $HARD unknown 60 $MAX 0

echo "── one compaction per fill"
t "already sent"           "wait"  decide 90 $THR $HARD idle 60 $MAX 1
t "sent, still working"    "wait"  decide 90 $THR $HARD working 60 $MAX 1

echo "── the hard threshold: above it, compact even without a handoff"
t "at the hard threshold"    "send-blind"    decide 96 $THR $HARD idle ""   $MAX 0
t "above it"                 "send-blind"    decide 99 $THR $HARD idle 9999 $MAX 0
t "just below it"            "wait-handoff"  decide 95 $THR $HARD idle ""   $MAX 0
t "hard threshold, working"  "wait-busy"     decide 99 $THR $HARD working "" $MAX 0
t "hard threshold, sent"     "wait"          decide 99 $THR $HARD idle ""   $MAX 1
t "fresh handoff wins"       "send"          decide 99 $THR $HARD idle 60   $MAX 0

echo "── rubbish never acts"
t "usable is text"         "skip"  decide abc $THR $HARD idle 60 $MAX 0
t "usable is empty"        "skip"  decide ""  $THR idle 60 $MAX 0

echo "── slug_for is PINNED to the handoff plugin's algorithm."
echo "   If either side changes, these break instead of silently finding no notes."
t "project directory"      "demo-app-b08912"  slug_for /Users/dev/projects/demo-app
t "trailing slash"         "demo-app-b08912"  slug_for /Users/dev/projects/demo-app/
t "root"                   "root-42099b"      slug_for /
t "empty"                  "unknown"          slug_for ""

if (( fail )); then echo; echo "FAILED"; else echo; echo "all tests green"; fi
exit $fail
