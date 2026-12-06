# ADR-0043: One mail delivery model

**Date**: 2026-12-06
**Status**: accepted in part (steps 1 and 3 of 4 built; step 2 waits for the lead)
**Deciders**: the lead (design t72, review and build order t79)

## Context

Four faults have one root: who gets a notice, in which project and session, and when, was
decided in several places that did not agree.

- #59: mail sent across projects (the CTO team, `--project`, `-C`) was stored in the right
  project, but its notice was filed in the sender's. `mail_quiet_route` found the project again
  from `$PWD`, and `_cto_announce` hid the failure with `|| true`.
- #35: the lead's waiter was armed on Stop and SessionStart only. After Esc no Stop runs, so an
  interrupted lead never woke again.
- #60: a lead a human is attached to was never woken; its mail waited for the human's next
  prompt.
- #61: mail from outside a team had nowhere to go but the lead.

The build is done in four steps, in this order. Each step adds its section below.

## Decision

### Step 1 (#59): the recipient's project is passed in, never found again

1. `mail_quiet_route <role> [<root>]` takes the recipient's project root. `mail_announce` passes
   the root loaded now (`$ROOT`): after `cto_enter` that is the recipient's project, not the
   folder the sender stands in. Only `cmd_deliver` (the hook that runs inside an agent's own
   folder) still finds the project from where it runs.
2. A bare store identity (`lead`, `wake`) is a role of the **default team** of the recipient's
   project. The sender's `WOLFMUX_TEAM_ARG` (its `--team`) no longer decides it: that word
   names a team of the sender's project, not the recipient's.
3. `WOLFMUX_ROOT` is never exported by the CTO path. A caller's own value is what it gets back
   after `cto_leave`.
4. A send that **stored** its message but could not file the notice says so on stderr
   (`teamctl: <project>:<id> is stored, but no notice was filed for <recipient> (<why>); it reads
   it with teamctl mail`), logs the event `mail-notice-failed`, and exits **0**. The clock does
   the same (`_clock_announce`, event `mail-notice-failed`, actor `wolfmux`). A failure exit
   would make the clock unmark its dedupe key and store the escalation a second time.
5. "The team is not running" is not an error: the agent reads its mail when it starts. Only a
   recipient that names no team on record in that project is reported.

`cto-registry.sh` (`_cto_request_msg`) already runs in the loaded home project and writes to
the human, who gets no pane notice; it needed no change.

### Step 2 (#35): armed at the prompt — waiting for the lead's decision

The measurement that step 2 relied on did not hold; the lead decides the rule. See
"Measurements" below.

### Step 3 (#60): `lead-wake on`, a key gate instead of a focus gate

1. `lead-wake` takes a third value, `on`. The default stays `unwatched`; the owner decides the
   default. Only the human sets it, as before (`require_operator`).
2. Under `on` the waiter holds a notice only while an attached client that shows the lead's pane
   saw a key in the last `WOLFMUX_WAKE_KEY_QUIET` seconds (30), focused or not
   (`inbox_keys_recent`). An unreadable client list counts as a key. An Esc is a key to tmux, so
   a lead the human just stopped is not woken for 30 s (review change 8, for the attached case).
3. Nothing is typed under any value. The Stop hook of a Claude lead stays silent while a human
   is attached. The wake prints its one line and the lead's turn.
4. **How `on` changes ADR-0031 decision 1.** ADR-0031 says a pane is "in use" when a client
   shows it AND its terminal has focus or saw a key within 120 s, and a lead in use is never
   woken. Under `on`, focus no longer counts, and the key window is 30 s instead of 120 s, for
   the wake only. Typing into panes (ADR-0028/0029, `human-pane-typing`) still uses decision 1
   unchanged.
5. **A Codex lead is not fixed.** Codex CLI 0.174.0 (installed here) has hooks now:
   `codex-rs/protocol/src/hooks.rs` lists `SessionStart`, `UserPromptSubmit`, `Stop`,
   `Interrupt` and others, and a command hook may set `async` ("run in the background without
   blocking"). A Stop hook that blocks continues the turn it ends (`core/src/session/turn.rs`).
   No hook starts a turn in an idle session. Only the SDK's `ExternalMessage` does ("It starts
   a turn when the thread is idle", `sdk/python/docs/api-reference.md`), and Wolfmux runs the
   TUI, not the SDK. `teamctl status` says under a Codex lead with held notices: "a Codex lead
   has no hooks, so nothing wakes it".

### Measurements (Claude Code 2.1.337, this Mac, 2026-12-06)

Command: `python3 /tmp/wk/live/drive2.py <idle|midturn|gen|escgen> <tag>`. It runs
`claude --model haiku --settings <file>` in a pty. The settings carry one UserPromptSubmit hook,
`asyncRewake: true`, that sleeps N s and exits 2 with a line. It samples the session
transcript's age every 2 s.

| Question | Runs | Seen | Holds? |
|---|---|---|---|
| UserPromptSubmit accepts `asyncRewake` | i1, i2, i3 (+ the t72 run) | exit 2 at +25 s, 13 s after the turn ended: the idle session woke and answered, 3 of 3 | yes |
| a mid-turn exit 2 is queued, not lost | m3 | exit 2 at +10 s of a 45 s tool call: delivered when the tool ended, answered 2 s later | yes |
| a half-typed draft survives a wake | i1, i2, i3 | `DRAFTXYZ` typed without Enter 10 s before the wake: still on the input line after it, 3 of 3 | yes |
| transcript age tracks a long tool call | m3 | nothing written for the whole 45 s call (age 2 … 34.9 s) | **no** |
| transcript age tracks a long answer | g1, e1 | nothing written for 16 s (g1) and 8 s (e1) while the answer streamed | **no** |

Notes: runs m1 and m2 tested nothing, because this version's Bash tool refuses a bare
`sleep 45`. A normal turn ends with a `system` / `turn_duration` line. An Esc writes a user line
`[Request interrupted by user]` (or `... for tool use]`) at once, and no `turn_duration`.

Docs (code.claude.com/docs/en/hooks, read 2026-12-06): "`asyncRewake` … If `true`, runs in the
background and wakes Claude on exit code 2"; "an `asyncRewake` hook that exits with code 2 wakes
Claude immediately even when the session is idle"; "When an event fires, its matching hooks run
in parallel." The docs do not list which events accept `asyncRewake`, and say nothing about a
mid-turn exit 2 or the input line.

## Alternatives Considered

### Export `WOLFMUX_ROOT` inside `_cto_enter_root`
- **Pros**: one line; every later lookup would see the recipient's project.
- **Cons**: it leaks to every child the sender starts afterwards, and overwrites a value the
  caller set itself (`--project`).
- **Why not**: `tests/wake.sh` has a check ("WOLFMUX_ROOT is the caller's own value") that fails
  for exactly this change.

### Return a failure when the notice could not be filed
- **Pros**: the sender's exit code tells the truth about the notice.
- **Cons**: the message IS stored. The clock treats a failure as "not sent" and stores it again.
- **Why not**: a duplicate escalation is worse than a notice that waits for `teamctl mail`.

## Consequences

### Positive
- Cross-project mail lands in the recipient's session (`tests/wake.sh` checks which session).
- A lost notice is visible: on stderr and in `events.jsonl`.

### Negative
- A sender that relied on `--team` to pick the recipient's team in another project must now
  write `<project>:<team>.<role>`.

### Risks
- A caller that switches projects without `cto_enter` and without updating `$ROOT` would still
  route by the old root. All such callers today go through `cto_enter`.
