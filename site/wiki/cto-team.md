---
title: "The CTO team: one team across your projects"
description: What the Wolfmux CTO team is, its three agents, the cto commands, cross-project addresses, its four memory layers, and the limits of its human-only checks.
order: 60
---

The CTO team is one team for the whole machine that looks after your projects. You create it once, and after that it is only brought back, never rebuilt. Without it, nothing changes in how your other teams run.

## The three agents

- **lead**: plans across projects.
- **comms**: the only one that writes to you.
- **checker**: runs `teamctl verify` for the CTO. See [the delivery loop](/wiki/delivery-loop/).

## The commands

```bash
teamctl cto start                          # you, once; later it brings the team back
teamctl cto grant ~/code/shop-fe           # you: let the CTO act on a project
teamctl cto grant --all --preset delivery  # every project, with the delivery loop on
teamctl cto revoke ~/code/shop-fe          # take it back
teamctl cto projects                       # what is granted
teamctl cto request ~/code/api "the bug spans fe and api"   # the CTO lead asks you
teamctl cto ledger                         # one line per team
teamctl cto digest --send                  # what happened, as one message to you
teamctl cto page shop-fe                   # a project's memory page
teamctl cto tidy --dry-run                 # what the daily memory tidy would move
```

Who may run what:

| Command | Who |
|---|---|
| `cto start [<model>]`, `cto grant`, `cto grant --reseal`, `cto revoke` | you |
| `cto request <path> "<why>"` | the CTO lead |
| `cto projects [--json]` | anyone |
| `cto ledger` | the CTO team or you |
| `cto digest [--send]` | the CTO team or you; `--send` is for `cto.comms` or you |
| `cto page <name> --set <file>`, `cto page --find <words>`, `cto tidy` | the CTO lead or you |

`cto grant --reseal` accepts a registry that was changed by hand. `cto revoke` takes `--force`.

## Addresses

`<project>:<team>.<role>` names an agent in another project:

```bash
teamctl task shop-fe:tagging.lead "Fix tags" -d "..."
```

`--project <name>` runs a command in that project (CTO team only). Any agent of a granted project writes up to the CTO with `teamctl send cto "t12 done"`. `--parent <t-id>` links a task to the CTO's task.

## One voice to you

While the CTO lead runs, `teamctl send human` from an agent of a granted project is refused. The agent is told to send to `cto` instead. If the CTO lead does not run, messages reach you as before. The clocks in the delivery loop follow the same rule: when the CTO team has the project, "you" means the CTO lead while it runs.

## Memory in four layers

1. A **card**, always read.
2. A **ledger**: open work, and one line per team, read at each start.
3. One **page per project**, read when that project comes up.
4. An **archive**, searched and never read whole.

A daily tidy pass moves old lines down. Nothing is deleted. You turn the CTO's memory folder on with `teamctl memory enable cto`, which only you can run.

## Running the human-only commands

Some commands are yours alone. To run one:

1. Open Terminal or iTerm. Not a tmux pane, and not the terminal inside an editor such as VS Code.
2. Run the command there, for example `teamctl cto grant ~/code/shop-fe`.
3. When asked, type back the word shown on the screen.

The word is random and new each time. `yes` does not work, and a pipe or a script cannot answer it. The first `cto start`, `cto grant` and `cto revoke` ask for it. Once a CTO exists, so do `policy human-pane-typing`, `lead-wake`, `orphan-steward` and `lead-model`. `policy autonomy` checks the terminal but asks for no word.

Terminals that work: Terminal, iTerm2, Ghostty, Alacritty. Refused: VS Code, Warp, WezTerm, kitty, and any shell inside tmux or screen, your own included. The refusal says so and names the command to run again.

## What is not a hard lock

Agents run as the same macOS user as you. These checks guard against mistakes. They are not walls.

- **The human proof** asks one thing: is this your own terminal? It always applies to `cto start`, `cto grant`, `cto grant --reseal`, `cto revoke` and `policy autonomy`. The other human-only commands use it once a CTO exists or a delivery policy is on.
- **An agent's role** is proven from the record written when it was spawned (pane id, process id, start time), not from a tmux option. An agent with an older record must be restarted once with `teamctl restart <role> --continue`.
- **No role is not enough.** When any team of a project has a delivery policy on, or a CTO exists, a caller with no agent role must pass the human proof for commands that change something. `send` is one of them.
- **Check commands** run under the macOS sandbox (`sandbox-exec`). They cannot write to the Wolfmux install, its config or `~/.wolfmux`, and cannot reach the tmux sockets. There is no opt-out. Where `sandbox-exec` is missing, the check runs without it and says so. They can still read everything and write elsewhere as your user.
- **A broken seal fails closed.** A hand change to the CTO registry that breaks its seal means nothing is granted. `teamctl doctor` and `teamctl cto projects` say so.

Known limits: an agent that sets out to tamper on purpose is not stopped. For example, it can drive your Terminal app through automation (`osascript`), forge the CTO registry, its checksum and its log together, or edit the installed library files outside a check. A real wall needs a separate macOS user for the agents. Wolfmux does not do that.

Not tried live: no real CTO team was started on the build machine, and the lead conversation swap was not run against a real lead. Both were tested with stand-ins.

## Related pages

- [The delivery loop](/wiki/delivery-loop/)
- [Security and billing isolation](/wiki/security-and-billing/)
- [Teams and worktrees](/wiki/teams-and-worktrees/)
- [Mail, tasks and memory](/wiki/mail-tasks-and-memory/)
- [Commands](/wiki/commands/)
- [Usage reference](/docs/usage/)
- [ADR-0042: the delivery loop and the CTO team](/docs/adr/0042-the-delivery-loop-and-the-cto-team/)
