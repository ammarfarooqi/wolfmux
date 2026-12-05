# ADR-0042: The delivery loop first, the CTO team on top, both off by default

**Date**: 2026-12-05
**Status**: accepted
**Deciders**: the owner (design approved 2026-12-04), the lead

## Context

Work stalled in chat. The agent that did the work also decided it was done, and nothing outside
that agent kept a clock. The owner also wanted one team that manages the others and is the only
voice to them. Wolfmux has no daemon, every agent runs as the same macOS user, and releases must
not change what an existing team sees.

## Decision

The closing rules ship inside every team (task contract, checks at `done`, review and acceptance,
clocks, questions with defaults, a stop gate, authority tiers), and one optional CTO team per
machine sits on top of them. Everything is off until switched on, by key or by
`teamctl policy preset delivery`. Measuring came first ([ADR-0041](0041-measure-first.md)).

## Alternatives Considered

### The CTO team first, the loop as written rules
- **Pros**: the structure shows up fast.
- **Cons**: nothing enforces the loop.
- **Why not**: the owner's problem is closing work, not structure.

### Rules only, no code
- **Pros**: fastest.
- **Cons**: written rules drift.
- **Why not**: a rule the code does not enforce was already seen to drift.

### On by default
- **Pros**: every team gets the benefit at once.
- **Cons**: running teams change behaviour without anyone asking.
- **Why not**: an upgrade must not change how an existing team works.

### A separate macOS user for agents
- **Pros**: the human-only commands would be a real wall.
- **Cons**: setup, file ownership and credentials all become harder.
- **Why not**: the guards are meant to stop mistakes. The limit is written down instead.

## Consequences

### Positive
- "Done" and "accepted" are two different things, with a check outside the worker's say-so.
- Waits have an owner and go one step up by themselves.
- Without a CTO team, and with the keys off, nothing changes.

### Negative
- Most of the loop needs the native store.
- Clocks have no daemon: after downtime, overdue ones fire at the next look.
- The stop gate does nothing for Codex agents. The clocks cover them.

### Risks
- An agent that tampers on purpose is not stopped by the operating system. Tampering with the CTO
  registry fails closed and `teamctl doctor` reports it.
- Checks run commands from the task. They run with the same rights as the agent.
- The stronger human test (own terminal, typed word) applies to `autonomy` and the CTO commands
  always, and to the older human-only settings only once a CTO exists, so a machine without a CTO
  behaves as in 1.28.0.
- No real CTO team was started on the build machine, and the lead conversation swap was not run
  against a real lead. Both were tested with stand-ins.
