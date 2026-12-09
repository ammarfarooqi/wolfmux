# ADR-0044: Who acts for a team whose lead is not running

**Date**: 2026-12-06
**Status**: accepted
**Deciders**: repository owner (GitHub issues #98, #99, #100, #116); lead (security design review of t73); Claude (implementer, t80)

## Context

[ADR-0023](0023-founder-recovers-an-orphaned-team.md) let a founder restart, stop or delete a team whose lead
is not running, and the orphan steward look after the teams the human founded. Four gaps were left. Nobody but
the human could prune or reclaim such a team (#99). A granted CTO lead could finish only the teams it founded
(#116). `policy orphan-steward` asked for the confirm word before it checked the value, and could not name the
CTO (#98). A lead could not hand work to a new team in one step, and `send`, `ask` and `tasks` from the human's
terminal refused a `<team>.<role>` address in a project of several teams (#100).

The review found two deeper problems. "The lead is not running" was read from the first pane tagged
`@ai_role lead`, which any agent can set on a dead pane. And a finish by somebody else closes every pane,
ends the session and deletes the lead's record, so it must never hit a team that is only restarting.

## Decision

**Running is read from the lead's record.** A team's lead runs when the pane its record names (pane id, pid,
start time) is alive, or when any pane tagged as its lead is alive, or (review round 1, #4) when any live pane of
the team's session runs a process started as that lead: `TEAM_ROLE=lead` and `BEADS_ACTOR=<team>.lead` in its
environment, read with one `ps -E`. A dead pane tagged `lead` no longer makes a live team look orphaned, and
neither does clearing the record's pane fields AND retagging the live pane. **Unanswered** means: the lead is not running, and the founder is the human, or is not
running either. Anything we cannot prove is treated as "someone answers" (refuse).

**Who may act on such a team, as built:**

| command | the team's own lead | the human | founder (lead not running) | orphan steward (human-founded team) | granted CTO lead | workers, other leads |
|---|---|---|---|---|---|---|
| restart lead, model lead, stop | yes | yes | yes | yes | human-founded and unanswered, or founded by `cto.lead` | no |
| prune, reclaim (one team) | yes | yes | **yes** | **yes** | **unanswered** (or founded by `cto.lead`) | no |
| finish | yes | yes | yes, **with the finish rules** | no | **unanswered, with the finish rules** (or founded by `cto.lead`) | no |
| remove, destroy | yes | yes | yes | no | founded by `cto.lead` only | no |
| prune/reclaim `--all-teams --dry-run` | **its own project** | every project | **its own project** | **its own project** | **its granted projects** | no (nor a check run) |
| prune/reclaim `--all-teams` (deletes) | no | yes | no | no | no | no |

Lists in the code: `FOUNDER_COMMANDS` and `steward_command` in `lib/policy.sh`, `CTO_HUMAN_FOUNDED_COMMANDS`
and `CTO_LEAD_FOUNDED_COMMANDS` in `lib/cto-address.sh`. The CTO has its own lists, so a new power of the
steward does not reach the CTO by itself.

**The finish rules** (anyone who is not the team's own lead and not the human): no pane of the team's session
is alive; a dry run finds nothing that holds the team; the lead has been down at least 10 minutes
(a fixed constant, `FINISH_QUIET_MIN` in `lib/finish.sh`: no environment variable lowers it; the stop time is `lead-end.json`, written by stop, destroy and finish, else the
first time a finish found the lead down, `lead-down.json`); the lead's conversation id is written to
`steward.jsonl` before anything is deleted. Each attempt checks every rule again: a first attempt that
started the clock waives nothing for a later one (no live pane and a clean dry run are asked every time).
The founder is held to these rules too; only the human and the team's own lead are exempt.

**Asked twice.** Every right of a founder, steward or CTO is asked again under the team's lock, so a restart,
a rotation or a crash between the check and the act is not taken for an orphan.

**Logged first.** A steward act writes a `steward.jsonl` line before it runs; a CTO act writes its own line
(kind `cto`, `CTO_ACTING`), never the founder's "which it founded". The human is told each time.

**Refusals have no side effects.** The text that says who may act (`team_may_act_list`, `team_orphaned_note`,
`status`, `teams`) only reads; it never writes `steward.jsonl` or sets an acting kind.

**Policy.** `cmd_policy` checks who asks, then the value, then asks for the word, then checks the value again
before it writes (orphan-steward, lead-model, lead-wake, human-pane-typing). `orphan-steward cto` writes
nothing and exits 64: in a granted project the CTO lead already looks after the human's orphans; in another
project it says the project is not granted. Only the grant registry is trusted for this.

**Addresses (#100).** With no `--team` and no team of the caller's own, `send`, `ask` and `tasks` load the team
a `<team>.<role>` address names, which must exist (64 otherwise). A bare role still asks which team. The
general address resolution (`mail_address`) belongs to the delivery work; this is only the load order.

**`start --handover-file <path>`.** Only for a team that does not exist yet (64 otherwise, asked again under the
lock), never with `--continue`, `--resume` or `--handover`. The file is read once. Its text becomes a message
from the proven caller (never "the founder", which is "operator" in a steward recovery and would write as the
human) to `<team>.lead`, written under the lock and named in the lead's record. If the start rolls back, the
message is deleted.

## Alternatives Considered

### Alternative 1: trust the `@ai_role lead` tag, as before
- **Pros**: no change, one tmux call.
- **Cons**: an agent can tag a dead pane `lead` in another team's session and make a live team look orphaned.
- **Why not**: security round 3 had already stopped trusting that tag for the caller; the same holds here.

### Alternative 2: let the CTO finish an unanswered team with no extra rules
- **Pros**: simple, matches what the founder had.
- **Cons**: finish closes workers, ends the session and deletes the lead's record and conversation id.
- **Why not**: a team between a crash and a restart would lose live work. The rules also bind the founder:
  the same act, the same risk.

### Alternative 3: `--all-teams --dry-run` for every proven caller, like the dashboard
- **Pros**: one rule for everyone; the dashboard already shows every project's teams to anyone.
- **Cons**: the dry run is not only a read: it runs `bd` per project, `git status` per lane (which rewrites the
  index) and `gh` per lane, and prints other projects' paths and branches.
- **Why not**: the dashboard only reads files and the process table (checked: `cmd_dashboard` has no caller
  check and runs no git, bd or gh). The dry run does more, so it is scoped.

## Consequences

### Positive
- An orphaned team can be cleaned up without the human, by the agents that already answer for it.
- A live team can no longer be made to look orphaned by a tag.
- The human can address any team's agent from a plain terminal without `--team`.

### Negative
- A finish by another waits at least 10 minutes after the lead went down.
- `--all-teams --dry-run` shows a lead only its own project.

### Risks
- As ADR-0023 says, this is cooperative: every agent runs as the same macOS user. These checks stop mistakes,
  not an adversary with a shell.
- The "running" check is a cooperative one too. A same-user process can still make a live lead look gone by
  killing it (then it is gone), and can make a dead team look alive (the safe side). The process check reads the
  environment macOS shows for the user's own processes: it does for node (Claude Code) and Codex, not for macOS's
  own system binaries, so a lead launched through one of those would not be seen by this check (the record and
  tag checks still are). A `ps` that cannot be read counts as running. So does a `ps` that gives a table but
  hides the environments (a sandbox does, review round 2 C): "not running" needs a process inside the
  session's live panes whose environment `ps` shows, and a caller cannot make one of those visible from its
  own tree. The price: a session whose live panes run only system binaries (a plain `/bin/zsh`) reads as
  running, so nobody but its lead and the human can act on it until those panes close.
- A founder name such as `x.lead` carries no project. Since review round 1 (#6) the session the founding lead ran
  in is kept in the team's `meta.json` (`founder_session`). `x.lead` counts as this project's team `x` only when
  that team's session is that one; otherwise the founder answers while that session is alive. Teams founded
  before this have no `founder_session` and keep the old reading.
- A lead that crashed leaves no stop time; the first refused finish writes `lead-down.json`, so the 10 minutes
  start then, not at the crash.
