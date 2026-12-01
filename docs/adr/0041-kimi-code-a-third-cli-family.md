# ADR-0041: Kimi Code, a third CLI family, on the membership's own login

**Date**: 2026-12-01
**Status**: accepted
**Deciders**: repository owner; Claude (implementer)

## Context

Every agent ran one of two CLIs: Claude Code (the Claude subscription, and every provider of the
table through its Anthropic endpoint) or Codex (the ChatGPT subscription). The existing `kimi` key is
Claude Code pointed at Kimi's Anthropic endpoint with a membership API key in the Keychain. The owner
also has the Kimi Code CLI itself (`kimi`, 2.8.1) signed in with the Kimi Code membership by OAuth
(`kimi login`), no API key at all, and wanted a teammate to run it the way Codex agents run.
The CLI differs from Codex where wolfmux plugs in: its TUI takes no first prompt on its command line
(`-p` is print mode), a role prompt is an agent definition file (`--agent-file`, Markdown with YAML
frontmatter, `${base_prompt}` keeps its own system prompt), it takes no conversation id (`--continue`
resumes the newest one of the folder, and refuses `--agent-file` beside it), and its hooks are
configured only in the user's global `~/.kimi-code/config.toml`.

## Decision

A third family, `kimi-code`: the key `kimicode` (`kimi-code/k3.1-pro`, label "Kimi K3.1 Pro (Kimi
Code)", plan billing, 1M) and `kimicode:<alias>` for any other alias, pinned with
`WOLFMUX_KIMICODE_MODEL`, started through the launcher `bin/kimi-code`, which holds no credential,
removes Kimi's, Anthropic's and OpenAI's provider variables from its own process, sets
`KIMI_CODE_TRUST_WORKSPACE`, `KIMI_CODE_NO_AUTO_UPDATE` and `KIMI_DISABLE_TELEMETRY`, and runs
`kimi -m <alias>`. Everywhere wolfmux treated Codex as "not Claude Code" it now asks
`cli_without_hooks` (lib/common.sh), which is true for both. The `kimi` key is unchanged.

- Role prompt: `<state>/settings/<role>.kimi.md` (mode 600), `${base_prompt}` then the wolfmux role
  prompt; removed with the agent's record.
- Permissions: `skip` is `--auto` (Never Ask), `ask` is no flag (Always Ask); `lead` runs as `ask`,
  as for Codex, because no hook reaches the lead.
- Resume: `--continue`, without `--agent-file`. `--resume <id>` is refused (exit 64), as for Codex;
  a `kimi-code` conversation is not continued on a model of another family.
- First prompt (kickoff, handover, memory boot): typed into the pane in the background once the TUI
  is up, i.e. the screen changed from what it was before the launcher ran and then held still for
  1.5 s, or after `WOLFMUX_KIMI_CODE_READY_MAX` seconds (default 60) anyway. The kickoff is the Codex
  one: fetch your inbox with `teamctl mail`.
- Hooks are deferred: no worktree guard, no approval in the lead, no finished-turn notification, no
  mail spool, no rotation, no context number. Notices are typed, as for a Codex pane.
- `teamctl doctor` has a Kimi Code section: launcher, binary and version, and whether
  `credentials/` under `KIMI_CODE_HOME` (default `~/.kimi-code`) holds a non-empty login file, by
  name and size only; no credential file is read.

## Alternatives Considered

### Alternative 1: only the existing `kimi` key (Claude Code + Kimi's Anthropic endpoint)
- **Pros**: hooks, guard, approvals, notifications all work; nothing new to maintain.
- **Cons**: needs a membership API key in the Keychain; it runs Claude Code's agent loop, not Kimi's.
- **Why not**: the owner asked for the Kimi Code CLI itself on its OAuth login. Both now exist.

### Alternative 2: wire the CLI's hooks
- **Pros**: the guard, lead approval and notifications would work as for Claude Code.
- **Cons**: Kimi Code reads hooks only from the user's global `config.toml`; wolfmux would have to
  edit a file it does not own, for every Kimi session on the machine, team or not.
- **Why not**: deferred until the CLI takes hooks per launch or per project.

### Alternative 3: the kickoff as a "first task" line in the agent file
- **Pros**: no typing into a pane, no readiness guess.
- **Cons**: a system prompt starts nothing: the TUI waits for a first message whatever it says.
- **Why not**: the agent would sit idle until somebody typed.

## Consequences

### Positive
- A Kimi Code membership is usable as a teammate with no API key on the machine.
- The places that skip Claude-only machinery name one predicate instead of the string `codex`.

### Negative
- A `kimicode` worker is held to its worktree by its role prompt only, like a Codex worker.
- `--continue` opens the newest conversation of the folder: two Kimi Code leads of one project share it.
- `teamctl status` shows no context number for it: its session files are not read.

### Risks
- The readiness test is not measured against the real TUI: one that keeps redrawing while idle gets
  its kickoff only after `WOLFMUX_KIMI_CODE_READY_MAX` seconds; one that draws before it reads input
  could drop the line. `teamctl nudge` or the lead re-sends.
- The role prompt's text is rendered as the CLI's template: a `${name}` in it that matches one of the
  CLI's variables is substituted (unknown ones stay as written).
