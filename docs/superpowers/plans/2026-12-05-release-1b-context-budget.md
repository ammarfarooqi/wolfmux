# Release 1b (Spend less): build plan

> **For agentic workers:** REQUIRED SUB-SKILL: use superpowers:subagent-driven-development (recommended) or
> superpowers:executing-plans to do this plan task by task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Make the tokens per call smaller: swap a lead's conversation when it grows past a budget, send
reading to a cheap model, and cap the memory card. Everything is off until a policy turns it on, except the
card limit and the new numbers.

**Tech:** Bash 3.2, `/usr/bin/sqlite3`, jq, tmux, Python 3 (`bin/mem`). Version 1.29.0.

**Design:** `docs/superpowers/specs/2026-12-04-delegation-loop-and-cto-team-design.md`, 5.9, 6 (1b), 8a.13-15.

**Needs:** release 1 merged (store schema 2, `lib/metrics.sh`, `lib/tokens.sh`).

**Line numbers** are for `release/v1.28.0` as merged on 2026-12-05. `lib/store.sh` will have changed by the
time this is built (release 1 task 1 is being built now), and release 1 also changes `lib/tasks.sh`,
`lib/doctor.sh` and `bin/teamctl`. Find functions by name. `lib/` means `config/wolfmux/lib/`. Most numbers
here come from a read-only code search and were not each checked by hand.

## Rules for every task

- Policy off means no change at all: same output, same hooks, same files.
- A failure keeps the lead's old conversation. When in doubt, do not rotate.
- Hooks never fail the agent: every new hook path returns 0.
- Do not touch `bin/teamctl` lines 16-45 (the PostToolUse hot path).
- New tests are standalone: own temp directory, own tmux socket, stub agents, native store, no `bd`, no
  model calls. Follow `tests/rotate.sh` for tmux and stubs. `tests/recall.sh` needs `bd`; do not add there.
- `check` runs with `eval`: never `exit` inside it. Mutation-check new tests against the old library.

## Order and parallel work

| Task | What | Files | Needs |
|---|---|---|---|
| A | Policy keys | `lib/policy.sh`, `tests/policy-1b.sh` | release 1 |
| B | Lead state and the fresh start | `lib/ledger.sh`, `lib/recall.sh`, `lib/mail.sh`, `tests/lead-state.sh` | A |
| C | Lead rotation | `lib/rotate.sh`, `lib/inbox.sh`, `tests/lead-rotate.sh` | A, B |
| D | Reader model | `lib/agents.sh`, `tests/reader.sh` | A |
| E | Card limit | `config/wolfmux/memory-skeleton/bin/mem`, `tests/memory-skeleton.sh` | nothing |
| F | New numbers | `lib/metrics.sh`, `lib/tokens.sh`, `lib/recall.sh`, `tests/metrics.sh` | B, C |
| G | Docs and release | `README.md`, `docs/*`, `config/wolfmux/README.md`, `lib/completion.sh`, `lib/common.sh`, `bin/teamctl` | all |

E can start at once. After A: B, D and E run in parallel. Then C. Then F (it shares `lib/recall.sh` with B).
G is last.

## Shared contract

- Policy `lead-rotation`: `off` (default) or `auto`. Policy `context-budget`: a whole number of tokens,
  default 150000. Policy `reader-model`: `off` (default, means unset) or a model key.
- Event rows (release 1's `event` table): kind `lead_rotated`, ref `lead`, detail
  `{"team":"","tokens":0,"from":"<id>","to":"<id>","result":"ok|failed","why":""}`. Kind `turn_usage`, actor the
  identity, detail `{"role":"lead|worker","model":"<id>","calls":0,"input":0,"output":0,"cache_read":0,"cache_write":0}`.
- `lead_state_text <team>` (task B) prints the state and returns 1 when it cannot list every id.
- `lead_rotation_blockers` (task C) prints one reason and returns 0 when a rotation must not happen.

## Task A: policy keys

**Where (`lib/policy.sh`):** header comment; `POLICY_KEYS` (108); `policy_default` (110-); `policy_valid`
(155-208); `policy_choices` (210-229); `policy_get` (250-318); `policy_set` (320-355); `cmd_policy` listing
(899-1033, one hand-written line per key).

- [ ] Write `tests/policy-1b.sh`: defaults; set and read back; bad values refused (`context-budget` zero,
  text, under 60000; `lead-rotation ask`; unknown reader model); a broken stored value falls back to the
  default; same permission rules as `worker-rotation`.
- [ ] Run it, see it fail. Add the three keys. Run `bash tests/policy-1b.sh`. It passes.
- [ ] Commit `policy: lead-rotation, context-budget, reader-model`.

`bash tests/docs.sh` fails from here until task G, because the keys are not documented yet.

## Task B: what the tool writes, and what the new conversation gets

**Where:** `ledger_text` (`lib/ledger.sh:338-389`, cap 4000), `ledger_session_start` (426-448),
`_memory_session_start` (`lib/recall.sh:114-158`), `cmd_checkpoint` (591-), `_mail_hook_session_start`
(`lib/mail.sh:511-544`). The hook answer is capped at 9000 characters in total, and later parts are cut
first (`_hook_emit`, `lib/hooks.sh`). Module order is `recall mail tasks ledger` (`lib/hooks.sh:49`).

**State text, at most 4500 characters (proposed limit), in this order:**

1. Pending approvals: id, worker, tool (from `$STATE_DIR/approvals/A<n>.json`, `lib/approvals.sh:28-50`).
2. Unread messages: id, sender, subject.
3. Tasks in review: rows with status `review`. None exist until release 2.
4. Open tasks: id, status, assignee, title.
5. Recently done tasks and decisions, as `ledger_text` has them today.

When it does not fit: drop section 5, then cut titles and subjects to nothing. **Every id in sections 1 to 4
is always printed.** If the ids alone do not fit, return 1 and the rotation does not happen.

**Fresh start of a rotated lead** (a marker from task C says so): the card comes from `mem boot`, which the
first prompt already asks for (`lib/agents.sh:1220-1245`; only a lead with team memory has a card). The hook
then gives, in this order: state text, checkpoint (at most ten lines, 1200 characters), unread mail with
bodies within what is left of 9000. No team notes, nothing else. Because the order differs from
`lib/hooks.sh:49`, one function builds the whole answer for this case and the three modules stay silent.

**Ten lines:** at the rotate point the lead's last turn may not have written a checkpoint. The tool takes the
first ten lines of the newest checkpoint and shows its age. It does not ask the lead for one (that would
start a new turn).

Mail marked read before the swap does not come back on the native store (`_mail_mark_shown`,
`lib/mail.sh:334-345`). So section 2 is built before anything marks mail, and the new conversation marks only
what it was really shown.

- [ ] Write `tests/lead-state.sh`: with 3 open tasks, 1 done, 3 unread messages (one with a 300 KB body) and
  2 pending approvals, **every open task id, every unread message id and every pending approval id is in the
  answer of the rotated start**; the order is state, checkpoint, mail; the whole answer is at most 9000; with
  200 tasks every id is still there; with ids that cannot fit, exit 1; a message not shown in full stays
  unread; team notes are absent; a normal startup, resume and compaction give byte for byte what they gave
  before.
- [ ] Run it, see it fail. Write the code. `bash tests/lead-state.sh` passes; `bash tests/ledger.sh` has no
  new failure.
- [ ] Commit `ledger: state for a rotated lead`.

## Task C: the lead rotation

**Where (`lib/rotate.sh`):** `rotate_at_stop` (267-312, refuses the lead at 270); `_rotate_internal_gate`
(232-246, line 235); `rotate_will_follow` (154-168, line 156); `_rotate_auto_body` (447-472);
`_rotate_switch` (485-497); `rotate_run` (500-549, lead at 503, Codex at 505, failure undo 528-533);
`_rotate_guarded` (142-147); lock (189-223). `cmd_rotate` (336-387, line 354) keeps refusing a manual lead
rotation. `cmd_restart` and `restart_undone` are in `lib/agents.sh:1364-1488`; do not change them.

**When.** At a turn end only, all true: role is the lead; family is not Codex; `lead-rotation` is `auto`; the
context (`_ctx_of_transcript`, `lib/agents.sh`) is over `context-budget`; the loop guard allows it. For this
lead the 80 percent threshold (`WOLFMUX_CONTEXT_ROTATE`) is not used. Workers, and leads with the policy
off, behave as today. No task in progress is needed.

**Refused (checked in the detached run, again just before the swap):**

- a permission request of this team is `pending` (`lib/approvals.sh`);
- the lead's pane is in use: `tm_pane_in_use <pane>` returns 0 (`lib/tmuxctl.sh:382-`; it fails closed);
- the turn did not stay ended (`rotate_run` already waits for `state=idle`);
- `lead_state_text` returns 1.

A refused rotation must not set `rotate-fired`, so the next turn end tries again.

**Other Stop hooks run at the same time** (`lib/agents.sh:1054-1058`): notify, `_inbox-stop`, `_hook Stop`
and the lead wake waiter. While the rotation lock of the lead is held, the waiter in `lib/inbox.sh` (1162-)
and `_inbox-stop` give nothing to the old conversation and mark nothing read.

**Half-way failure.** `tm_respawn` is `respawn-pane -k`: it ends the old process and starts the new one in one
step. `restart_undone` restores the stored conversation only when that call fails. Nothing is restored when a
later step fails, or when the new process dies at start. So the rotation:

1. remembers the old `session_id` and `lead_session`;
2. after `cmd_restart`, waits up to 90 seconds for the new conversation's SessionStart marker;
3. if `cmd_restart` failed, or the marker never comes, restores both ids and, when the pane no longer runs
   the old conversation, restarts the lead with `--resume <old id>`;
4. removes the hand-over markers, writes `lead_rotated` with `result: failed`, and sends the lead a notice
   that the rotation failed.

The old transcript is never deleted.

**The human's line.** On success, one message to the lead's own record says "conversation swapped at <time>".
The digest of the design comes with release 5. See open question 4.

- [ ] Write `tests/lead-rotate.sh`:
  - off by default: a turn end far over budget changes nothing;
  - over budget with `auto`: new conversation id, same pane, same role, `lead_session` updated;
  - under budget, Codex lead, worker: no lead rotation;
  - pending approval: refused; after it is answered, the next turn end rotates;
  - an approval and a message created between the check and the swap are in the new conversation's state;
  - pane in use (the seam used by `tests/rotate.sh` or `WOLFMUX_INBOX_WATCHED`): refused;
  - **every open task, unread message and pending approval comes back** after a real swap with a stub agent;
  - **half-way failures, each leaves the old conversation recorded and running:** respawn fails; a step after
    respawn fails; the new stub exits at start; the new stub never reports a start. In all four, no mail is
    marked read and the old transcript file is unchanged;
  - loop guard: a new conversation that starts over budget does not rotate again;
  - two turn ends at once: one rotation.
- [ ] Run it, see it fail. Write the code. `bash tests/lead-rotate.sh` passes; `bash tests/rotate.sh` and
  `bash tests/inbox.sh` have no new failure.
- [ ] Commit `rotate: a lead over its context budget`.

## Task D: reader model

**What was checked.** Only the official documentation, fetched on 2026-12-05
(`code.claude.com/docs/en/sub-agents`, `.../env-vars`, `learn.chatgpt.com/docs/config-file/config-reference`).
Nothing was run. This machine has Claude Code 2.1.337 and codex-cli 0.174.0.

- Claude Code: order is the model on the call, then the agent definition, then `CLAUDE_CODE_SUBAGENT_MODEL`,
  then the parent's model. So the variable is a default. Explore ignores it; an agent named `Explore` with
  `model: haiku` replaces it. `CLAUDE_CODE_SUBAGENT_MODEL_FORCE` is not used.
- Codex: `agents.default_subagent_model` in `config.toml`. A `-c` override is not documented.

**Where:** `write_agent_settings` (`lib/agents.sh:997-1081`), protocol assembly (905-924), `cmd_run_agent`
(1083-; Codex args 1154-1170, Claude args 1172-1218). `wolfmux_scrub_claude_env` removes an inherited
variable (`lib/provider-env.sh:97,205`). `bin/claude-glm:194` sets it to the provider's main model.

- [ ] **First, try it for real** (one small paid-plan run, ask the lead before it): does the `env` block of the
  generated settings reach a subagent after the launcher scrubbed the environment; does it beat the export in
  `claude-glm`; does `--agents` with an `Explore` entry replace the built-in one and what tools it then has;
  does `codex -c agents.default_subagent_model=...` take effect. Write the answers in the ADR notes. Where a
  way does not work, that CLI gets the protocol sentence only.
- [ ] Write `tests/reader.sh`: policy `off` gives settings, arguments and protocol text identical to before;
  set gives the env entry and the Explore definition (read-only tools) for a Claude lead and worker; the
  sentence appears only when set; Codex gets only what the real run proved.
- [ ] Run it, see it fail. Write the code. The sentence, printed like the lines at 905-907:
  "Reading to find (search, files, logs, diffs): use a helper and ask for file and line numbers; do not read
  whole files or whole diffs yourself. Judge on the lines it returns."
- [ ] `bash tests/reader.sh` passes. Commit `agents: reader-model`.

It takes effect at an agent's next start.

## Task E: card limit of 8000 bytes

**Where (`memory-skeleton/bin/mem`):** `CARD_MAX = 2000` (61), `build_card` (1051-), `card_text` (1094-),
`write_card` (1109-1112), writers `cmd_add` (1628), `cmd_set` (1750), `cmd_decide` (1812), `cmd_ask` (1892),
`cmd_check` (1492-). `BOOT_MAX` is a different limit; leave it.

Today the card is rebuilt from entries and silently shrunk. The writers do not rebuild it.

- [ ] Add failing checks in `tests/memory-skeleton.sh`: a write that would make the unshrunk card longer than
  8000 bytes exits non-zero, names the size and the limit, and changes no file; exactly 8000 is accepted; a
  folder that is already over can still remove or shorten entries; non-ASCII is counted in bytes.
- [ ] Run, see them fail. Set `CARD_MAX = 8000`; in each writer, build the card with the new entry before
  writing, and refuse when over.
- [ ] `bash tests/memory-skeleton.sh` and `bash tests/memory.sh` pass (see the team notes about
  `memory.sh` in a worker shell). Run once with `/usr/bin/python3` first on `PATH` too.
- [ ] Commit `mem: card limit 8000 bytes, refused when over`.

**Existing folders keep their old `bin/mem`** (`memory_copy_skeleton`, `lib/memory.sh:138-153`, runs only for a
new folder). So this change reaches new folders only, until open question 1 is answered.

## Task F: the new numbers

At each turn end, for a Claude agent, record one `turn_usage` row: the calls since the last mark, from the
hook's own transcript (`HOOK_TRANSCRIPT`), each `message.id` once, with the reader of `lib/tokens.sh`. Keep the
mark in the agent's run directory. Call it from `recall_hook` at Stop. It never changes the hook's answer.

`teamctl metrics` adds:

| Line | How |
|---|---|
| tokens per call, by role | sum of input, output and cache tokens divided by calls, lead and worker apart |
| share of calls by model | calls per model id divided by all calls |
| lead rotations per week | `lead_rotated` rows, `ok` and `failed` apart |
| card size | bytes of `core/card.md` per team with memory; the size only, never the text |

All say "Claude only". No rows: `not measured yet`.

- [ ] Add failing checks to `tests/metrics.sh` (fixture rows and a fixture transcript: repeated ids, two turns,
  a mark past a new conversation, Codex records nothing).
- [ ] Run, see them fail. Write the code. Time the Stop hook on a 20 MB transcript; over 1 second, tell the
  lead.
- [ ] `bash tests/metrics.sh` passes. Commit `metrics: calls by role and model, rotations, card size`.

## Task G: docs and release

- [ ] `bash tests/docs.sh` fails and names what is missing.
- [ ] Name the three policy keys in `teamctl help`, `README.md`, `docs/USAGE.md`, `config/wolfmux/README.md`
  and completion. Say: Claude only; off by default; what a rotation keeps and does not keep.
- [ ] ADR (next free number after release 1's): rotating a lead, which reverses the v1.26.0 refusal; the
  reader model; the card limit.
- [ ] BUILD-LOG, VERIFICATION, `WOLFMUX_VERSION="1.29.0"`.
- [ ] Run all new suites, `docs.sh`, `rotate.sh`, `ledger.sh`, `inbox.sh`, `memory.sh`, `memory-skeleton.sh`,
  `metrics.sh`, `smoke.sh`, `migration.sh`. Compare failures with the base.
- [ ] One real trial in a throwaway project with `context-budget` set low, before the release.
- [ ] Commit `v1.29.0: spend less (release 1b)`.

## Open questions

1. **Old memory folders.** An installed folder is never overwritten. How should it get the new `bin/mem`: at
   the next lead start, by a new command, or by hand? The owner may have changed his copy.
2. **Tasks in review** do not exist until release 2. The section is empty in 1b. Is that accepted?
3. **Pending questions with defaults** come with `teamctl ask` (release 3), and running clocks too. 1b has no
   data for them. The plan leaves both out.
4. **The line for the human** ("conversation swapped"). The digest is release 5, and only the comms lead may
   write to the human today. Where should the line go in 1b? The plan keeps it inside the team.
5. **A half-typed line.** `tm_pane_in_use` looks at focus and recent keys. A draft left for longer could be
   lost by the swap. Should an unsent draft also refuse? The code for detecting one was not checked.
6. **A permission dialog of the lead itself** is recorded nowhere. It happens mid-turn, so a turn-end rule
   should cover it. Is that enough?
7. **Approvals that stay pending** block every rotation for up to 600 seconds each. A busy team may rarely
   rotate. Should the budget have a second, harder limit?
8. **Smallest budget.** The plan refuses values under 60000 so a fresh conversation can fit. This number is a
   proposal, not measured.
9. **State text size.** 4500 characters and the 9000 total are proposals. With very many open tasks the lead
   would never rotate. Accept that?
10. **Reader model for Codex.** `haiku` means nothing to Codex. Which GPT model should `delivery` and the CTO
    team use, if the `-c` way works?
11. **Reader model on third-party providers.** Is their fast model good enough as the reader?
12. **Subagent calls** may not be in the main transcript. If so, the per-model share misses exactly the
    reader's calls. Task F must check and say so in the output.
13. **The CTO team's `auto`.** No CTO team exists before release 5. Release 5 must set the policies.
