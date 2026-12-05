# Release 4 (Stop gate): build plan

> **For agentic workers:** REQUIRED SUB-SKILL: use superpowers:subagent-driven-development (recommended) or
> superpowers:executing-plans to do this plan task by task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** A Claude agent does not end its turn while it owes work and is not waiting. At most 3 times per
task, then the turn ends and somebody is told. Plus `teamctl policy preset delivery|classic`.

**Architecture:** Two new libraries. `lib/stopgate.sh` is a feature module of `lib/hooks.sh`
(`stopgate_hook Stop`). `lib/preset.sh` sets a group of policies. Nothing else changes behaviour.

**Tech:** Bash 3.2, `/usr/bin/sqlite3`, jq. Design:
`docs/superpowers/specs/2026-12-04-delegation-loop-and-cto-team-design.md` (5.4, 5.10, 5.11, 6.4, 7, 8a.1).

Line numbers are for `release/v1.29.0` at `ed462ef`. `lib/` means `config/wolfmux/lib/`. Store names are from
`docs/superpowers/plans/2026-12-05-schema-3-contract.md` ("the contract"); its rule holds: no SQL outside the store.

## Why this is safe against what v1.22.1 avoided

v1.22.1 stopped answering a Stop with `{"decision":"block","reason":…}` (`lib/inbox.sh:995-1010`; recorded in
ADR-0032, "Amended in v1.24.0", and `docs/ARCHITECTURE.md:401`). Claude Code labels a block
"Stop hook error", prints it in the pane, and the owner saw that on a pane they watch. A repeating answer can
also keep an agent from ever stopping.

The design says this release reverses that decision. It does not have to reverse the whole of it:

| Problem | Guard here |
|---|---|
| "Stop hook error" label | No `decision: "block"`. The gate uses `hook_context`, so `_hook_emit` (`lib/hooks.sh:~140`) sends `hookSpecificOutput.additionalContext`. The docs (read 2026-12-05, https://code.claude.com/docs/en/hooks) say it keeps the conversation going and is shown as hook feedback, not a hook error. |
| Text printed in a watched pane | The gate asks `_inbox_hook_ready` and `_inbox_stop_watched` first. Watched: it says nothing and counts nothing. `cmd_hook` also drops the text there. |
| Endless loop | Its own cap of 3 per task (`task.stop_blocks`, reset by the store on a status change). The counter is raised before the answer; if that fails, the gate stays quiet. Claude Code's own cap (8 continuations in a row with no tool call) stays; the gate never sets `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP`. |
| A reason that never goes away | Any error, unreadable store, missing function or Beads backend means "let the turn end". |
| Cannot be turned off | The policy is read at every Stop (no restart). `WOLFMUX_STOP_GATE=off` in the config file also kills it. |

The ADR (lead's docs task) must say: Stop now continues a turn for owed work; why (design section 1: nothing
outside the agent keeps it going); that the answer shape of v1.22.1 is kept; and the guards above.

Words: "block" in the design and in event names means "the gate continued the turn".

## What the docs say about Stop (checked 2026-12-05)

- Input: `stop_hook_active`, `background_tasks`, `session_crons`, `last_assistant_message`.
- Stop does not run after a user interrupt. An API error fires `StopFailure`, not Stop.
- The 8-continuation cap resets on every tool call. So the cap alone does not bound the gate: ours does.
- Hooks of one event run in parallel. How a combined answer is merged was not confirmed. Task 4 checks it live.

## Rules for every task

- Bash 3.2, macOS. No daemon. State is structured, never scraped from a pane.
- A hook never fails, never exits non-zero, and when in doubt says nothing.
- Policy off (the default): no output, no file written, no `tmux` call, no `sqlite3` call.
- Do not touch `bin/teamctl` lines 16-45 (PostToolUse hot path).
- Do not edit shared files (see "Hook points"). Call other releases' functions only behind `declare -F`.
- Native store only.
- Tests are standalone scripts like `tests/metrics.sh`: own temp directory, own `WOLFMUX_DATA`, `check`.
  Never `exit` inside `check`. `A && B; [ $? ... ]` hides a failed `A`. Use a `mktemp -d` under `TMPDIR`.
- Unset `BEADS_DIR` in the shell that runs a suite.
- Commit after the first failing test and after the implementation.

## Order and parallel work

| Task | What | Files (only this task edits them) | Model | Needs |
|---|---|---|---|---|
| 1 | Worker gate | `lib/stopgate.sh`, `tests/stopgate.sh` | opus | schema 3 merged |
| 2 | Lead gate (`all`), cap report, metrics lines | same two files | opus | 1 |
| 3 | `policy preset` | `lib/preset.sh`, `tests/preset.sh` | sonnet | nothing |
| 4 | End to end through `_hook Stop`, plus one live check | `tests/stopgate-hook.sh` | opus | 2, 3, integrator done |

Tasks 1 and 3 run together. Task 2 is the same worker as task 1. Tasks 1 to 3 source their library in the
test, so they do not need the hook points.

## Contracts used from other releases

| Function / value | Owner | Use here | If missing |
|---|---|---|---|
| `ask_task_pending <t-id> <asker-identity>`, 0 = open ask | release 3 (agreed with plan3) | an agent with an open ask is not gated | treated as no ask |
| `contract_checks_summary <t-id>`, prints one line per check not passed | release 2 (**name proposed by this plan; the integrator maps it**) | added to the reason text | reason has no check lines |
| status `review` | release 2 / schema 3 | not gated for a worker; gated for the lead under `all` | no review tasks exist |
| policy `clocks` | release 3 | at the cap, the quiet clock reports | gate reports itself |

## Task 1: the worker gate

**Files:** create `lib/stopgate.sh`, `tests/stopgate.sh`.

**Functions:**

```bash
# stopgate_hook <Event>: module contract of lib/hooks.sh. Stop only.
stopgate_hook() {
  STOPGATE_SPOKE=""
  [ "$1" = "Stop" ] || return 0
  [ "${WOLFMUX_STOP_GATE:-}" != "off" ] || return 0
  [ -z "$(hook_input .agent_id)" ] || return 0
  local mode STATE_DIR="${HOOK_RUN%/run/*}"      # no tmux call for a team with the gate off
  mode="$(policy_get stop-gate 2>/dev/null || true)"
  case "$mode" in workers | all) ;; *) return 0 ;; esac
  ...
}
```

(`local STATE_DIR` is deliberate: `_inbox_hook_ready` sets the global one later; call it after this block,
or restore the value. The test must cover a named team, whose `STATE_DIR` is `.../teams/<name>`.)

Order of the checks after the mode, each one ends quietly:

1. `store_kind` is `native`.
2. Role: `HOOK_ROLE` is not the lead (task 2 handles the lead).
3. `HOOK_RUN/memory/rotate-due` does not exist.
4. Nothing is still running that will wake the agent: `hook_input` of
   `[.background_tasks[]? | select(.status == "running")] + [.session_crons[]?] | length` is `0` or empty.
5. `me="${BEADS_ACTOR:-$HOOK_ROLE}"`; `store_tasks_json "$me" in_progress` is an array. Take the first task
   with no open ask (`declare -F ask_task_pending` and it returns 0 means skip that task).
6. `_inbox_hook_ready` succeeds and `_inbox_stop_watched` is false.
7. `n` = the item's `stop_blocks`. `n >= 3` means cap reached (task 2), return.
8. `n="$(store_task_stop_block <id> "$me")"`. Any non-zero exit: return. The store writes the `stop_block`
   event (`{"count":n}`). `n > 3` (two Stops raced): return.
9. `hook_context "<reason>"`, `STOPGATE_SPOKE=1`.

Do not call `store_task_stop_reset` (planner's call 2).

Validate the id with `valid_bead_id` before it is used in a path; pass the title through `_hook_title`.

```bash
# stopgate_policy_check <value>: for cmd_policy. Dies on a Beads project, naming the migration command.
stopgate_policy_check() { ... }   # off is always accepted
```

Reason text: see "Protocol text".

- [ ] **Step 1:** write the failing tests. Set up a native repo as `tests/metrics.sh` does; set
  `HOOK_ROLE`, `HOOK_RUN`, `HOOK_INPUT`; stub `hook_context` to append to a variable; use
  `WOLFMUX_INBOX_WATCHED` (the test seam in `inbox_human_pane`) and stub `_inbox_hook_ready`.
  1. Policy unset and `off`: no text, `stop_blocks` stays 0, no `stopgate` folder, no event.
  2. `workers`, task in_progress: text names the task, `teamctl done` and `teamctl blocked`.
  3. Calls 1, 2, 3 speak; call 4 and 5 are silent. Three `stop_block` events.
  4. `blocked`, `open`, `review`, `closed`: silent.
  5. blocked then claimed again: counts from 1 (the store reset `stop_blocks`).
  6. Open ask (defined stub returns 0): silent. Two tasks, first has an ask: the second is named.
  7. Watched pane: silent and the counter does not move.
  8. `background_tasks` with a running entry; `session_crons` not empty; `rotate-due` present;
     `agent_id` set; Beads backend; lead role: all silent.
  9. `store_task_stop_block` stubbed to fail: silent.
  10. `WOLFMUX_STOP_GATE=off`: silent.
  11. `stop_hook_active: true` still speaks (it is true on blocks 2 and 3).
- [ ] **Step 2:** `bash tests/stopgate.sh` fails.
- [ ] **Step 3:** implement.
- [ ] **Step 4:** `bash tests/stopgate.sh` passes. Commit.

## Task 2: lead gate, cap report, metrics

**Lead (`mode=all` only, `HOOK_ROLE` is the lead).** Owed work, among tasks with `created_by` equal to the
lead's identity (`store_tasks_json "" review,blocked`):

- status `review`; or
- status `blocked` and not answered: `store_task_msg_since <t-id> <lead identity> <status_since>` returns 1.
  This function is an addition to the contract: the lead accepted it and forwarded it to `store`. Behind `declare -F`: without it,
  blocked tasks are not counted.

Same checks 3, 4, 6 as the worker; skip a task with an open ask by the lead. `store_task_stop_block` is only
for the assignee, so the lead's counter is a file, `HOOK_RUN/stopgate/<id>`, with one line
`<status_since> <n>` (another `status_since` means 0; write before speaking; a failed write means silent).
Name up to 5 tasks in one text; each named task's counter goes up. A task at 3 is no longer named. The lead
gate writes no event (the contract has no kind for it), so metrics count worker blocks.

A Claude lead with a client attached is always "watched" (`_inbox_stop_watched`), so its gate speaks only when
no client is attached. That is intended. A Codex lead has no hooks.

**Cap report.** When a task is found at `n >= 3` and `HOOK_RUN/stopgate/<id>.capped` does not hold this
`status_since`: write it, `event_log stop-cap`, and
- worker, `policy_get clocks` is `on`: nothing more (the quiet clock of release 3 reports);
- worker, clocks not on: `memory_store_lead_message <lead identity> <me> "<id>: stopped without done or
  blocked" "<body>"`, once. Body: "<role> ended its turn with <id> still in_progress after 3 reminders from
  the stop gate. Look: teamctl show <id>. Then: teamctl send <role> ..."
- lead: the log line only. No message to `human`.

The cap report does not depend on the pane being unwatched.

**Metrics.** `stopgate_metrics_lines <since-iso>` reads `store_events_json stop_block` (filter `at >= since`)
and prints "stop gate blocks per task: <x> (<n> blocks, <m> tasks)" and "stop gate caps reached: <n>" (events
with `count` 3). Nothing at all when there is no `stop_block` event, so the report of an existing team does not
change. If release 2 or 3 already prints these lines, drop this function.

- [ ] Failing tests (stub `store_task_msg_since`): lead with a review task speaks; under `workers` silent; an
  answered blocked task is silent; another lead's task is silent; cap sends exactly one message with clocks off and
  none with clocks on; metrics lines empty with no events. Then implement, run, commit.

## Task 3: the preset

**Files:** create `lib/preset.sh`, `tests/preset.sh`.

`cmd_policy_preset <delivery|classic>` (calls `require_manager policy`, `ensure_state_dirs`, then
`preset_apply`) and `preset_apply <name>` (no identity check; release 5 calls it for
`cto grant --preset delivery` on a loaded team).

| Key | delivery | classic | From |
|---|---|---|---|
| `lead-rotation` | auto | off | 1b |
| `reader-model` | haiku | off | 1b |
| `task-contract` | require | off | 2 |
| `review-gate` | on | off | 2 |
| `clocks` | on | off | 3 |
| `stop-gate` | workers | off | 4 |

- Never set: `autonomy` (human only), `context-budget` (default 150000 applies), `worker-rotation`.
- Design 5.9.4 wants a fresh worker per task under `delivery`. If release 2 gives that a policy key, add the
  row (`delivery` = its on value, `classic` = its default). Read release 2's plan before writing the list.
- All or nothing. First check: backend native for `delivery`; every key passes `policy_valid`. Any failure
  dies and changes nothing. `classic` works on Beads and skips a key `policy_valid` rejects.
- Then `policy_set` and `event_log policy "" "key=value"` per key; one printed line per key; one
  `notify_lead policy preset <name>` under the same condition as the end of `cmd_policy`.
- An unknown name: usage error.

- [ ] Failing tests (stub `policy_valid`/`policy_set` where a key is not merged yet): delivery sets the six;
  classic sets them to their `policy_default`; `autonomy` and `context-budget` untouched; one invalid key
  means nothing written; Beads refuses delivery; a worker identity is refused. Implement, run, commit.

## Task 4: end to end (after the integrator)

**Files:** create `tests/stopgate-hook.sh`, built like `tests/ledger.sh` (`hook <role> Stop <json>` through
`tests/in-pane`).

- Policy unset: `_hook Stop` for a worker with a task in progress prints byte for byte what
  `release/v1.29.0` prints (the once-only `tasks_hook` reminder), and writes no `stopgate` folder.
- `workers`: three answers with `hookSpecificOutput.additionalContext`, never a `decision` key; the old
  `tasks_hook` reminder is not added to a gate answer; fourth Stop: no gate text.
- `teamctl policy stop-gate workers`, `teamctl policy preset delivery` then `classic` through `bin/teamctl`.
- With a rotation started (`ROTATE_STARTED`), no gate text.
- **Live check, once, written into the report** (a throwaway project and team, the real CLI): the agent goes
  on after a gate answer; the label is not "Stop hook error"; the `_inbox-stop` and wake-waiter hooks in the
  same Stop array do not break it; print the Stop input and confirm the wake waiter is not listed in
  `background_tasks` (if it is, the lead gate would never fire: filter it by its command).

## Hook points (for the integrator)

| # | File | Where | Add |
|---|---|---|---|
| H1 | `bin/teamctl` | line 59, module list | `stopgate preset` after `hooks` (before the loop ends; both define only functions) |
| H2 | `lib/hooks.sh` | line 49 | `WOLFMUX_HOOK_MODULES="recall mail stopgate tasks ledger"` (a module without `<name>_hook` is skipped already) |
| H3 | `lib/tasks.sh` | `tasks_hook`, after line 659 | `[ -z "${STOPGATE_SPOKE:-}" ] \|\| return 0` |
| H4 | `lib/policy.sh` | `POLICY_KEYS`, line 117 | add `stop-gate` |
| H5 | `lib/policy.sh` | `policy_default`, ~135 | `stop-gate) printf 'off\n' ;;` |
| H6 | `lib/policy.sh` | `policy_valid`, ~227 | `stop-gate:off \| stop-gate:workers \| stop-gate:all) return 0 ;;` |
| H7 | `lib/policy.sh` | `policy_choices` (line 238) | `stop-gate) printf 'off\|workers\|all\n' ;;` |
| H8 | `lib/policy.sh` | `cmd_policy` (line 934), right after `require_tools` | `if [ "$key" = "preset" ]; then load_project; cmd_policy_preset "$value"; return; fi` |
| H9 | `lib/policy.sh` | `cmd_policy`, after `require_manager policy` (line 1052) | `if [ "$key" = "stop-gate" ] && declare -F stopgate_policy_check >/dev/null; then stopgate_policy_check "$value"; fi` |
| H10 | `lib/policy.sh` | `cmd_policy` listing, ~969 | `say "  stop-gate           $(policy_get stop-gate)        (off\|workers\|all)  Claude only: a turn does not end while its task has no done, blocked or ask (3 times per task)"` |
| H11 | `lib/policy.sh` | `cmd_policy` last `case "$key"`, ~1066 | add `stop-gate) say "read at every turn end" ;;` |
| H12 | `lib/completion.sh` | policy keys and values | `stop-gate` with `off workers all`; `preset` with `delivery classic` |
| H13 | `lib/metrics.sh` | end of the report | `declare -F stopgate_metrics_lines >/dev/null && stopgate_metrics_lines "$since" \|\| true` (use the report's since variable) |
| H14 | `bin/teamctl` | usage text, policy part | the two lines of "For the docs" |

Policy key: `stop-gate`, values `off|workers|all`, default `off`, team key, set by the lead or the human.
`preset` is not a key: it is an action, same permission.

Order with release 1b: `recall` stays first, so a rotation ends the turn before the gate (the `break` in
`cmd_hook`).

## Schema needs

All from the contract, plus one read function the lead accepted:

| Used | Contract | For |
|---|---|---|
| `task.stop_blocks`, item key `stop_blocks` | sections 3, 9 | worker cap |
| `store_task_stop_block <id> <identity>` | 7.3 | count and `stop_block` event |
| item keys `status_since`, `created_by` | schema 2, 9 | lead counter, "owed to this lead" |
| status `review` in `store_tasks_json` | 4 | lead gate |
| `store_events_json stop_block` | 7.6 | metrics |
| **addition (accepted, m55):** `store_task_msg_since <t-id> <sender> <iso>` (exit 0 = such a message exists) | forwarded to `store` | "unanswered blocked" |

## Protocol text

Gate answer to a worker (shown only when the gate fires):

> [wolfmux] Stop gate (<n> of 3): <id> "<title>" is still in progress under your name. Keep going until it is finished, then: teamctl done "<summary>" --tests "<command: result>". If a named thing is missing: teamctl blocked "<why>". Doubt alone is not a reason to stop: choose, note the choice (teamctl note <id> "<choice>"), go on.

With check lines, add:

> Checks not passed yet:

followed by the lines of `contract_checks_summary`. At `n` = 3 add:

> This is the last reminder. After it your turn ends and the lead is told.

Gate answer to a lead:

> [wolfmux] Stop gate: work is waiting on you. In review: <ids>. Blocked and not answered: <ids>. For review: teamctl verify <id>, merge, teamctl accept <id> (or teamctl reopen <id> "<why>"). For blocked: teamctl send <role> "<answer>" --re <id>.

Omit an empty part.

Protocol sentence, worker section, shown only when `stop-gate` is `workers` or `all`:

> Stop gate is on: do not end your turn while your task is in progress. End it with `teamctl done`, `teamctl blocked "<why>"` or `teamctl ask`.

Lead section, shown only when `stop-gate` is `all`:

> Stop gate is on for you: before you end a turn, handle tasks in review and unanswered blocked reports.

## Existing teams: proof nothing changes

Everything here is off until `teamctl policy stop-gate workers|all` or `teamctl policy preset delivery`.

- `tests/stopgate.sh` check 1 and `tests/stopgate-hook.sh` first check (byte-identical Stop answer).
- `bash tests/smoke.sh`, `tests/inbox.sh`, `tests/ledger.sh`, `tests/context.sh`, `tests/metrics.sh`,
  `tests/store.sh` pass as on the base (compare failures against a `git archive` of the base).
- `bash tests/docs.sh` after the lead's docs task.

## For the docs

| Command | Meaning | Example |
|---|---|---|
| `teamctl policy stop-gate off\|workers\|all` | Claude agents do not end a turn while they owe work. `workers`: workers. `all`: also the lead. At most 3 times per task. | `teamctl policy stop-gate workers` |
| `teamctl policy preset delivery\|classic` | `delivery` turns the delivery loop on for this team; `classic` turns it off again. Never touches `autonomy`. | `teamctl policy preset delivery` |

Also say: Claude only (Codex has no hooks; clocks cover it); native store only; silent in a pane you are using
and in a Claude lead's pane while you are attached; `WOLFMUX_STOP_GATE=off` switches it off.

ADR and BUILD-LOG: see "Why this is safe".

## Planner's calls

1. The gate answers with `additionalContext`, not `decision: "block"`.
2. The cap is 3 per task until its status changes. The gate does **not** reset it on a file-changing tool call
   (design 5.4 says it would, and the contract has `store_task_stop_reset`): the task brief says at most 3 per
   task, a reset would allow an endless loop of small edits, and it would need the PostToolUse hot path.
3. A running background task or a scheduled wake-up means the agent is waiting, not stopping: no gate.
4. The lead gate keeps the stricter "watched" rule, so it is silent while a human is attached.
5. "Unanswered blocked" means no message from the lead on that task since it became blocked.
6. The lead "owes" only tasks it created.
7. With clocks off, the gate itself tells the lead once at the cap.
8. The old once-only Stop reminder is dropped on a turn where the gate speaks, and stays otherwise (also after
   the cap, where it has already fired once or may fire once).
9. The preset leaves `context-budget` and `worker-rotation` alone and applies all or nothing.
10. `classic` means each preset key at its default, not the values the team had before `delivery`.
