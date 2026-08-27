#!/usr/bin/env bash
# herdr action: one tick with nothing sent, so you can see what it would decide.
cd "$(dirname "$0")"
SC_DRY_RUN=1 exec bash safe-compact.sh --once
