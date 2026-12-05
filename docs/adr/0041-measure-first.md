# ADR-0041: Measure first: status events by trigger, tokens counted only when asked

**Date**: 2026-12-05
**Status**: accepted
**Deciders**: the owner (design approved 2026-12-04), the lead

## Context

The delivery loop (design of 2026-12-04) will change how agents work. Without numbers from
before, nobody can say whether a change helped. The store did not keep when a task changed
status, which task a message was about, or what the agents used.

## Decision

Release 1 records and reports, and changes no behaviour. The native store goes to schema 2
and SQLite triggers write one event for every task status change. Tokens are computed from
transcripts when somebody asks for the numbers, never inside an agent's command. Only the
native store is measured.

## Alternatives Considered

### Change behaviour first
- **Pros**: any benefit arrives sooner.
- **Cons**: no baseline.
- **Why not**: we could not tell a good change from a bad one.

### Each command writes its own status event
- **Pros**: no triggers; the code that writes is easy to find.
- **Cons**: every caller must remember, now and in the future.
- **Why not**: a trigger cannot be forgotten, and it also records writes by version 1.27.0.

### Count tokens in a hook or at `teamctl done`
- **Pros**: the number is ready when asked, and the transcript is surely still there.
- **Cons**: an agent waits for it, and a fault in it reaches the agent.
- **Why not**: measuring must not slow or stop an agent. The PostToolUse hot path stays as it was.

### Measure Beads projects too
- **Pros**: every project gets numbers.
- **Cons**: a second implementation on a store we cannot add triggers to.
- **Why not**: native is the default. A Beads project gets one plain line.

## Consequences

### Positive
- A baseline exists before any behaviour changes.
- The upgrade happens by itself at the first call that needs it. Going back to 1.27.0 is safe.

### Negative
- Numbers start at the upgrade. There is no older history.
- Token numbers are an estimate. A task is left out when its agent is on Codex, its time
  overlaps another task of the same agent, its assignee changed, no transcript covers it, or
  its provider reports zeros.
- A measured closed task's tokens are cached as a `task_tokens` event, the one write the
  report makes.

### Risks
- Claude Code may change how it writes transcripts. The report then says `not measured yet`.
- A message to the human that names no task cannot be tied to one. The report shows how many.
