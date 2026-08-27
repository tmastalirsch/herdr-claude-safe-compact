# Claude Safe Compact

A [herdr](https://herdr.dev) plugin that compacts idle Claude Code panes — but
never blindly.

Claude Code compacts on its own once the window is nearly full, and that can land
in the middle of a task with nothing saved. Compacting a little earlier, while the
agent is idle, is gentler. Compacting earlier *without knowing whether anything was
preserved* just loses state sooner.

So this plugin waits for the reasoning to be on disk:

| Condition | What happens |
|---|---|
| usable context ≥ `SC_THRESHOLD` (80%), agent idle, a fresh handoff exists | `/compact` |
| same, but no fresh handoff | **nothing** — it waits |
| usable context ≥ `SC_HARD_THRESHOLD` (96%), agent idle | `/compact` anyway |
| agent working or blocked | nothing, at any level |

The hard threshold exists because past that point the choice is not "compact or
not" — Claude Code is about to do it regardless. The only question left is whether
it happens now, while the agent is idle, or a moment later mid-task. The log
distinguishes the two cases as `send` and `send-blind`, so you can see which one
you got.

## It only presses the button

This plugin is one of three parts, and deliberately the dumbest:

```
claude-context-meter   (herdr)        writes usable %, tokens, project dir per session
claude-compact-handoff (Claude Code)  writes the handoff notes, hooked into compaction
claude-safe-compact    (herdr)        reads both, decides, types /compact
```

Hooks inside Claude Code cannot trigger compaction — that is documented and
verified. herdr can, because it types into the pane from outside. That is the whole
reason this plugin is separate from the handoff plugin rather than part of it.

- [claude-context-meter](https://github.com/tmastalirsch/herdr-claude-context-meter) — required, it supplies the metrics
- [claude-compact-handoff](https://github.com/tmastalirsch/claude-compact-handoff) — required for the normal path; without it only the hard threshold ever fires

## Installation

```bash
herdr plugin install tmastalirsch/herdr-claude-safe-compact
```

The startup hook begins with the next herdr server start. Before that, see what it
would decide without sending anything:

```bash
herdr plugin action invoke tlv.claude-safe-compact.check
# or: bash safe-compact.sh --once   (with SC_DRY_RUN=1)
```

**If you already run an unconditional auto-compact plugin, disable it.** Two
processes typing `/compact` into the same pane is the small problem; the real one is
that an unconditional one fires when this plugin has deliberately decided to wait,
which defeats the point of installing this.

## Configuration

`$(herdr plugin config-dir tlv.claude-safe-compact)/config` — see `config.example`.
Changes take effect on the next tick.

| Variable | Default | Meaning |
|---|---|---|
| `SC_THRESHOLD` | `80` | usable context % at which to compact, once a handoff exists |
| `SC_HARD_THRESHOLD` | `96` | usable context % at which to compact even without one |
| `SC_HANDOFF_MAX_AGE` | `3600` | a handoff older than this many seconds does not count |
| `SC_INTERVAL` | `15` | seconds between ticks |
| `SC_STALE` | `180` | ignore context metrics older than this — the session may be gone |
| `SC_EXCLUDE_PANES` | — | e.g. `"w1:p2 w3:p1"` |
| `SC_DRY_RUN` | `0` | `1` = decide and log, send nothing |

The threshold is in **usable** percent — the window minus Claude Code's
auto-compaction buffer, where 100% means compaction is due. That is the right unit
here because the decision is about distance to that point. The handoff plugin
counts tokens instead, because hooks are never given percentages.

## Layout

| File | Purpose |
|---|---|
| `lib/decide.sh` | pure logic — `decide`, `slug_for`; no herdr calls, no IO |
| `safe-compact.sh` | the loop; `--once` runs a single tick to stdout |
| `dry-run.sh` | herdr action: one tick, nothing sent |

`slug_for` **must** stay identical to the handoff plugin's copy — it is how this
plugin finds that plugin's notes. Both test suites pin the same expected values, so
a divergence fails a build instead of silently finding no notes and never compacting.

## Tests

```bash
bash test.sh          # every suite
bash test-decide.sh   # pure decision logic
bash test-loop.sh     # fixture agent list + state -> which panes get /compact
```

42 assertions. The herdr call is stubbed throughout, so tests never touch a real
pane.

## Limitations

- **Only as good as herdr's session mapping.** The plugin joins panes to sessions
  via `herdr agent list`. If that mapping is wrong or stale — running a nested
  `claude -p` inside a pane will overwrite it, for instance — the plugin finds no
  metrics for that pane and does nothing. It fails safe in every such case: no
  metrics, no action.
- **Metrics arrive only when Claude Code renders its status line.** A session that
  has been idle for hours carries stale numbers, and stale numbers are ignored
  rather than acted on.
- **It cannot make Claude write a handoff.** That is the handoff plugin's job, at
  turn boundaries. This one only reads the result.
- `/compact` remains lossy. Nothing here changes what a summary keeps — it only
  changes whether something better exists alongside it.

## License

MIT — see [LICENSE](LICENSE).
