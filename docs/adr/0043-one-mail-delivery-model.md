# ADR-0043: One mail delivery model

**Date**: 2026-12-06
**Status**: accepted in part (step 1 of 4 built)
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
