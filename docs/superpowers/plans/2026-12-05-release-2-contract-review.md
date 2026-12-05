# Release 2 (Contract and review): build plan

> **For agentic workers:** REQUIRED SUB-SKILL: use superpowers:subagent-driven-development (recommended) or
> superpowers:executing-plans to do your task step by step. Steps use checkbox (`- [ ]`) syntax.

**Goal:** A task can say what done means. "Done" goes to `review`. A check outside the worker proves it.

**Architecture:** Five new libraries. Builders add only new files. One integrator adds the hook points.
One worker builds schema 3.

**Tech:** Bash 3.2, `/usr/bin/sqlite3`, jq, `/usr/bin/perl` for timeouts. Native store only.

**Design:** `docs/superpowers/specs/2026-12-04-delegation-loop-and-cto-team-design.md` (5.1, 5.2, 5.9.4,
5.11, 6.2, 8a.1, 8a.3, 8a.15).

Line numbers are for `release/v1.29.0` at `ed462ef`.

## Rules for every task

- Edit only your own new files. Never edit a shared file (`bin/teamctl`, `TEAM_PROTOCOL.md`, docs, or
  `lib/{store,tasks,mail,inbox,agents,policy,rotate,recall,ledger,doctor,metrics,tokens,completion,common}.sh`).
- Feature off means: return at once, print nothing, write nothing. The first line of every entry point that a
  hook calls is that test.
- Native store only. On Beads every entry point returns as if off. Do not change `store_beads_*`.
- The store interface is `docs/superpowers/plans/2026-12-05-schema-3-contract.md` (called "S3" below). Call
  the `store_*` functions; write no SQL. Only `lib/review-metrics.sh` may read tables with `_sq`. If S3
  lacks something, ask the lead.
- Tests are standalone scripts like `tests/store.sh`: own temp directory, own `WOLFMUX_DATA`, a `check`
  function. `check` uses `eval`: never `exit` inside it. `A && B; [ $? ... ]` hides a failed `A`.
- Keep `TMPDIR` short in tests. Never run a test against a real store.
- Write the test first, see it fail, then write the code. Commit after the failing test and after the code.

## Switches (everything is off for existing teams)

| Feature | Turned on by |
|---|---|
| Contract options on `teamctl task`, `show` prints the contract | options are accepted only when `task-contract` is `warn` or `require` |
| `warn` line / `require` refusal | `task-contract warn` / `require` |
| `review` status, checks in `done`, `verify`, `accept`, rounds, model ladder | `review-gate on` |
| `budget_tokens` warning | `task-contract` not `off`, and the task has a budget |
| Fresh worker conversation per task | `task-context fresh` |

## Order and parallel work

| Task | What | New files (only this task edits them) | Needs | Model |
|---|---|---|---|---|
| A | Contract: options, save, print, warn/require | `lib/contract.sh`, `tests/contract.sh` | schema 3 | sonnet |
| B | Check runner, timeout, clean copy | `lib/checks.sh`, `tests/checks.sh` | nothing | opus |
| C | Done gate, verify, accept, reopen, ladder | `lib/review.sh`, `tests/review.sh` | schema 3; merges after A and B | opus |
| D | Token budget warning | `lib/budget.sh`, `tests/budget.sh` | schema 3 | sonnet |
| E | Fresh conversation per task | `lib/fresh.sh`, `tests/fresh.sh` | nothing | opus |
| F | Review numbers for `metrics` | `lib/review-metrics.sh`, `tests/review-metrics.sh` | schema 3 | sonnet |

(`lib/` means `config/wolfmux/lib/`.) All six can start together. C codes against the interfaces of A and B
below and stubs them in its test until they merge. The integrator applies the hook points after A to F.

## Interfaces (fixed; all tasks rely on these)

```
contract_on                      0 when store is native and task-contract is warn|require
contract_parse_opt "$@"          sets CONTRACT_SHIFT (args used); 1 when $1 is not a contract option
contract_reset                   clears the CONTRACT_* collected values
contract_precheck                before create: off: die if any option was given, else nothing; warn: one
                                  line; require: die
contract_save <id>               writes the collected fields; nothing collected writes nothing
contract_json <id>               store_task_contract_json (S3 7.1)
contract_print <id>              prints nothing for a task with no contract
checks_run <dir> <checks-json> <results-file>   writes the S3 5.1 results array (cmd, exit, secs, tail);
                                 0 all pass, 1 a check failed
checks_run_clean <repo> <sha> <checks-json> <results-file>   same, in a throwaway worktree; 2 cannot make it
checks_report <results-file>     the results as report text
review_on                        0 when store is native and review-gate is on
```

## Task A: the contract (`lib/contract.sh`)

Options, as in design 5.1: `--done <s>` (repeatable), `--check <cmd>` (repeatable), `--evidence <s>`,
`--authority act|propose|human`, `--review-within <minutes>`, `--rounds <n>`, `--budget-tokens <n>` (1000 to 100000000).
Validation limits are those of S3 7.1; the store enforces them (exit 2).
Also `cmd_contract <id> [options]` (`teamctl contract`), which changes a contract after creation.

- [ ] **Step 1: tests** in `tests/contract.sh`:
  1. With `task-contract off`, `contract_precheck` after `--done x` dies and names the policy; with nothing
     collected it prints nothing and `contract_save` writes nothing.
  2. `warn`: no `--done`, or no `--check` and no `--evidence`, prints exactly one line and returns 0.
  3. `require`: the same input dies non-zero before any task exists.
  4. Save then `contract_json` round-trips two `--done` and two `--check` values holding quotes, `$`,
     newlines and `'; DROP TABLE task;--`.
  5. Bad `--authority`, `--rounds 0`, non-number `--review-within`: usage error.
  6. `contract_print` on a task with no contract prints nothing.
  7. `cmd_contract` run by a worker exits 77 (`require_manager`, `lib/policy.sh:496`).
- [ ] **Step 2:** `bash tests/contract.sh` fails.
- [ ] **Step 3:** write the library. Lists are stored as JSON arrays built with `jq -cn --arg`.
  Save with `store_task_contract_set <id> <actor> <json>`, sending only the keys given. Exit 4 means the
  actor is the assignee (a lead cannot write its own contract): say so. `precheck` tests that before the
  task is created.
- [ ] **Step 4:** `bash tests/contract.sh` passes.

## Task B: the check runner (`lib/checks.sh`)

- [ ] **Step 1: tests** in `tests/checks.sh`, against a throwaway git repository:
  1. Two passing checks: return 0; the results array holds `cmd`, `exit` 0, `secs` and `tail` of both.
  2. A failing second check: return 1; the third does not run.
  3. 100 output lines: only the last 40 are kept.
  4. `WOLFMUX_CHECK_TIMEOUT=1` with `sleep 30 & sleep 30`: ends within 5 s, `exit` 124, no child left.
  5. A check sees `TEAM_ROLE`, `BEADS_ACTOR`, `BEADS_DIR`, `WOLFMUX_IDENTITY` unset.
  6. A check reading stdin gets end of file.
  7. `checks_run_clean`: an uncommitted file is not visible; the worktree is gone afterwards, also after a
     failing check, a timeout and `INT`; `git worktree list` is as before.
  8. Unknown sha: return 2.
- [ ] **Step 2:** see them fail.
- [ ] **Step 3:** each check runs as `/bin/bash -c "$cmd"` from the directory root, `</dev/null`, in its own
  process group. A small `/usr/bin/perl` wrapper forks, calls `setpgrp` in the child, and on `alarm` sends
  `TERM` then `KILL` to the group (macOS has no `timeout`). Default timeout 600 s
  (`WOLFMUX_CHECK_TIMEOUT`). Output goes to a file, never into a shell variable. The whole results text stays under 65536 bytes
  (cut the tails further if needed). Build JSON with `jq --rawfile`. The clean copy is
  `git worktree add --detach "$(mktemp -d "${TMPDIR:-/tmp}/wm-verify.XXXXXX")/tree" <sha>`, removed with
  `git worktree remove --force` from a trap. Check the sha with `git rev-parse --verify "<sha>^{commit}"`
  first.
- [ ] **Step 4:** `bash tests/checks.sh` passes.

## Task C: done, verify, accept, reopen (`lib/review.sh`)

Functions and rules:

- `review_done_gate <id> <actor> <workdir> <results-file>`: runs the task's checks with `checks_run`, records
  them with `store_check_record <id> <actor> done <HEAD sha> <passed> <results>`. On failure prints the
  failing command and its tail to stderr and returns 1; the task stays `in_progress`. No checks: return 0
  and record nothing.
- `review_submit <id> <identity> <full-sha>`: `store_task_review`, then `mail_announce update`. Only the
  assignee (a lead uses `teamctl close` for someone else's task).
- `review_refuse_if_waiting <id> <verb>`: dies when the status is `review`
  ("t5 is waiting for review. Send it back first: teamctl reopen t5 \"<why>\"").
- `cmd_verify <id>`: caller is not the assignee (exit 77; the human may). Status must be `review`. Runs
  `checks_run_clean` on `reported_sha` in the assignee's repo (`reg_field <role> repo`), records with
  `store_check_record ... verify`. Exit 0 pass, 1 fail, 2 could not run (nothing recorded).
- `cmd_accept <id> [--override "<reason>"]`: `require_manager accept`. `store_task_accept`; map exit 4
  (assignee), 5 (not in review), 6 (no passing verify: name `teamctl verify`) to plain messages. Then
  `mail_announce close`.
- `review_applies <id>`: 0 when `review_on`, or the task is in `review` (so a task left in review after the
  gate is turned off can still be reopened and accepted).
- `review_reopen <id> <why> <actor> [<rounds>]`: with `<rounds>` first call
  `store_task_rounds_max_set <id> <actor> <rounds> <why>`. Then `store_task_reopen`; exit 7: "escalate, or
  raise the cap: teamctl reopen <id> \"<why>\" --rounds <n>". Send the assignee the reason as a message
  replying to the task.
- Model ladder, inside `cmd_verify`: when the count of failed `verify` runs (`store_task_checks_json`) is exactly 2, send the lead one message:
  "t5 failed verify twice on <model>. Move <role> one model up: teamctl model <role> <next> --now".
  Order: haiku, sonnet, opus. At opus or fable, or a non-Claude agent: "take it over or split it".
  Nothing changes the model by itself.

- [ ] **Step 1: tests** in `tests/review.sh` (stub A and B until merged):
  1. Failing check: gate returns 1, status stays `in_progress`.
  2. Submit: status `review`, full sha in `reported_sha`; a `done` check run is recorded.
  3. `verify` by the assignee exits 77. By the lead it records pass or fail with the sha.
  4. `accept` without a passing verify refuses. After a pass it closes. A pass for an older sha does not
     count. A pass followed by a failure does not count.
  5. `accept --override "x"` closes and stores `x`. No checks: `accept` needs no verify.
  6. `accept` by a worker, and by the assignee, exits 77. A lead cannot accept a task assigned to itself
     (planner's call: its founder, CTO or the human does).
  7. Three reopens work, the fourth refuses, `--rounds 5` allows it.
  8. Two failed verifies give exactly one ladder message; a third gives none.
  9. A task blocked by (`task_dep`) a task in `review` is still waiting.
- [ ] **Step 2:** see them fail. **Step 3:** write the library. **Step 4:** `bash tests/review.sh` passes.

## Task D: token budget (`lib/budget.sh`)

`budget_hook Stop`: worker, Claude, `contract_on`, a task `in_progress` with `budget_tokens > 0`. Sum with
`tokens_task_json <id>` (`lib/tokens.sh:105`): input + output + cache_read + cache_write. Over the budget:
one message to the worker and one to the lead (`memory_store_lead_message`), once per task:
`store_event_add budget_over <identity> <id> '{"tokens":n,"budget":n}'`, checked first with
`store_events_json budget_over <id>`. It runs in a detached subshell, never calls `hook_context`, never blocks.

- [ ] **Step 1: tests** in `tests/budget.sh`, with `tokens_task_json` stubbed: off gives no message and no
  call; under budget none; over budget one of each; second Stop none; `{"unmeasured":...}` none; Codex none;
  `budget_hook PostToolUse` none; `HOOK_CONTEXT` stays empty.
- [ ] **Step 2:** fail. **Step 3:** write. **Step 4:** `bash tests/budget.sh` and `bash tests/tokens.sh` pass.

## Task E: a fresh conversation per task (`lib/fresh.sh`)

`fresh_after_claim <role> <id>`: when `task-context` is `fresh` and the caller is that worker. The file
`$(run_dir "$role")/task-conversation` holds `<session-id> <task-id>`. Same session and a different task:
run `cmd_rotate "$role" --reason "new task $id"` in a subshell (the existing self-rotation path,
`lib/rotate.sh:336`, waits for the turn end) and print "End your turn now: a fresh conversation takes
<id>." Then write the file. Otherwise only write it. A refused rotation is reported in one line and the
claim stands. The lead and Codex are skipped.

A reopened task keeps its task id, so it does not rotate. After a fresh start the file's session differs,
so claiming the same task again does not rotate (no loop).

- [ ] **Step 1: tests** in `tests/fresh.sh`, with `cmd_rotate` stubbed to record calls: `keep` writes and
  calls nothing; first claim no call; second task in the same session one call; same task again no call;
  new session no call; lead none; Codex none; a stub that dies leaves return 0.
- [ ] **Step 2:** fail. **Step 3:** write. **Step 4:** `bash tests/fresh.sh` and `bash tests/rotate.sh` pass.
  Also read `_rotate_guarded` (`lib/rotate.sh:142`) and test that a conversation started by a rotation and
  under its threshold can rotate again for the next task.

## Task F: review numbers (`lib/review-metrics.sh`)

`review_metrics_lines <since>` prints: tasks accepted per week, median `review` to accepted, reopen rate,
share of `done` reports whose first `verify` failed, overrides. From `status`, `check_run`, `task_accept`,
`task_reopen` events (S3 section 8), ordered by `rowid`. No data: "not measured yet". A failed query is silent, as in `lib/metrics.sh:8`.

- [ ] **Step 1:** `tests/review-metrics.sh` with literal event rows (see the memory note on metrics fixtures:
  delete trigger-written events and set `meta.measured_since`). **Step 2:** fail. **Step 3:** write.
  **Step 4:** the new test and `bash tests/metrics.sh` pass.

## Schema needs

Nothing beyond S3. This release uses: the contract columns and `reported_*`, `accept*`, `rounds` (S3 3);
status `review` (S3 4); table `check_run` (S3 5.1); the functions of S3 7.1 and 7.2, `store_event_add`
and `store_events_json`; events `check_run`, `task_accept`, `task_reopen`, `budget_over` (S3 8). The model
ladder and fresh conversations store nothing new in the database.

## Hook points (for the integrator)

`F && x` forms below must not fail the caller under `set -e`; use the `if` forms as written.

| # | File, place | Add |
|---|---|---|
| 1 | `bin/teamctl:59` module list | append `contract checks review budget fresh review-metrics` |
| 2 | `bin/teamctl:476-486` dispatch | `verify) cmd_verify "$@" ;;` `accept) cmd_accept "$@" ;;` `contract) cmd_contract "$@" ;;` and the three in the usage text |
| 3 | `lib/tasks.sh` `cmd_task`, before `case "$1" in` (113) | `if declare -F contract_parse_opt >/dev/null && contract_parse_opt "$@"; then shift "$CONTRACT_SHIFT"; continue; fi` and `contract_reset` before the loop (112). `contract_parse_opt` only collects (the project is not loaded yet) and returns 1 for any other word. `contract_precheck` refuses |
| 4 | `cmd_task`, before `tasks_store_create` (168) | `if declare -F contract_precheck >/dev/null; then contract_precheck; fi` |
| 5 | `cmd_task`, after the dependency loop (174), before `mail_announce` | `if declare -F contract_save >/dev/null; then contract_save "$id" \|\| die "could not save the contract of $id"; fi` |
| 6 | `cmd_done`, after the `blocked_by` test (232) | `if declare -F review_on >/dev/null && review_on; then review_refuse_if_waiting "$id" done; fi` |
| 7 | `cmd_done`, after the dirty test, before `report=` (240) | `local gate_out=""; if declare -F review_on >/dev/null && review_on; then gate_out="$(mktemp "${TMPDIR:-/tmp}/wm-checks.XXXXXX")"; review_done_gate "$id" "$me" "$path" "$gate_out" \|\| die "checks failed; $id stays in progress. Fix them, or: teamctl blocked \"<why>\""; fi` |
| 8 | `cmd_done`, after `report=` is built (259) | `if [ -s "$gate_out" ]; then report="$report"$'\n\n'"$(checks_report "$gate_out")"; fi; [ -z "$gate_out" ] \|\| /bin/rm -f "$gate_out"` |
| 9 | `cmd_done`, the close call (263-267) | wrap: `if declare -F review_on >/dev/null && review_on; then review_submit "$id" "$me" "$("$GIT_BIN" -C "$path" rev-parse HEAD)" \|\| die "could not move $id to review"; else <today's two lines>; fi`. Line 297 says `review: $id` when `review_on`, else `closed: $id`. Line 288 and 293 wording stays |
| 10 | `cmd_blocked`, after `_tasks_own_item` (346) | same line as #6 with `blocked` |
| 11 | `cmd_claim`, after the last `say` (~390) | `if declare -F contract_print >/dev/null; then contract_print "$id"; fi; if declare -F fresh_after_claim >/dev/null; then fresh_after_claim "$role" "$id"; fi` |
| 12 | `cmd_show` (494), task branch, not `--json`, before the first line printed | `if declare -F contract_print >/dev/null; then contract_print "$id"; fi` |
| 13 | `cmd_reopen` (590-609): accept `--rounds <n>`; replace `store_task_status "$id" open` | `if declare -F review_applies >/dev/null && review_applies "$id"; then review_reopen "$id" "$why" "$me" "$rounds"; else <today's lines>; fi` |
| 14 | `cmd_close` | no change (design 5.2) |
| 15 | `lib/hooks.sh` `WOLFMUX_HOOK_MODULES` | append `budget` after `tasks` |
| 16 | `lib/metrics.sh:~233` placeholder loop | `if declare -F review_metrics_lines >/dev/null; then review_metrics_lines "$since"; fi` and drop "review to accepted" and "verify failures" from the placeholder list only when `review_on` |
| 17 | `lib/completion.sh` | commands `verify accept contract`; the options of Task A; `reopen --rounds`; the new keys |
| 18 | `lib/policy.sh` | the policy keys below: `POLICY_KEYS` (117), `policy_default` (119), `policy_valid` (227), `policy_choices` (247), unreadable fallback (~343), the `cmd_policy` list (969) and "when it applies" (1066: "read at the next command") |

Check also that every list of "open" statuses shows `review`: `lib/ledger.sh:343`, `lib/mail.sh` task
lists, `teamctl tasks` default, `lib/finish.sh:260`. Where a list names statuses
(`open,in_progress,blocked`) on the native store, add `review` for the lead's views. Do not add it to
`tasks_hook` or the quiet reminders.

### Policy keys

| Key | Values | Default (env) | Who may set | Note |
|---|---|---|---|---|
| `task-contract` | `off\|warn\|require` | `off` (`WOLFMUX_TASK_CONTRACT`) | lead or human | on refuses on Beads and names `teamctl store native`; unreadable = `off` |
| `review-gate` | `off\|on` | `off` (`WOLFMUX_REVIEW_GATE`) | lead or human | same |
| `task-context` | `keep\|fresh` | `keep` (`WOLFMUX_TASK_CONTEXT`) | lead or human | Claude workers; unreadable = `keep` |

The release 4 preset `delivery` should set `task-contract require`, `review-gate on`, `task-context fresh`.

## Protocol text

Shown by `lib/agents.sh` after the protocol file (near line 924), only for a team with the policy on.

When `task-contract` is `warn` or `require`:

- Lead: "Write the contract before you assign: --done, and --check or --evidence. A brief names the task id
  and does not retell the contract. Security, money and auth tasks start on Opus; others start on the
  cheapest model that fits."
- Worker: "Your task has a contract (teamctl show <id>). You cannot change it. Ask the lead if it is wrong."

When `review-gate` is `on`:

- Lead: "A reported task waits in review. Run teamctl verify <id>, merge the work, then teamctl accept <id>.
  Send it back with teamctl reopen <id> \"<why>\". Use accept --override only with a reason you would show
  the human."
- Worker: "teamctl done runs the task's checks and refuses while one fails. Keep going until they pass.
  blocked is for a named missing thing, not for doubt."

## Existing teams behave as before

Run on the integrated branch with no policy set, and compare with `ed462ef` (known base failures stay):
`tests/store.sh`, `tests/tasks.sh`, `tests/mail.sh`, `tests/ledger.sh`, `tests/commands.sh`,
`tests/rotate.sh`, `tests/metrics.sh`, `tests/tokens.sh`, `tests/native-callsites.sh`, `tests/smoke.sh`,
`tests/docs.sh`. `tests/review.sh` also holds one end-to-end check with the gate off: `done` closes the
task, `reopen` sets `open`, no `check_run` or `task_accept` event, and the output of `task`, `claim`, `show` and
`done` has no new line.

## For the docs

| Command | Meaning | Example |
|---|---|---|
| `teamctl policy task-contract off\|warn\|require` | whether a task needs a contract | `teamctl policy task-contract warn` |
| `teamctl policy review-gate off\|on` | done goes to review, not closed | `teamctl policy review-gate on` |
| `teamctl policy task-context keep\|fresh` | a new conversation for each new task | `teamctl policy task-context fresh` |
| `teamctl task ... --done --check --evidence --authority --review-within --rounds --budget-tokens` | assign with a contract | `teamctl task api "Add paging" -d "..." --done "list is paged" --check "bash tests/api.sh"` |
| `teamctl contract <id> [options]` | change a contract (manager) | `teamctl contract t5 --check "make test"` |
| `teamctl verify <id>` | run the checks on a clean copy of the reported commit | `teamctl verify t5` |
| `teamctl accept <id> [--override "<reason>"]` | close a reviewed task | `teamctl accept t5` |
| `teamctl reopen <id> "<why>" [--rounds <n>]` | send it back; counts a round | `teamctl reopen t5 "paging breaks on page 2"` |

Settings: `WOLFMUX_CHECK_TIMEOUT` (seconds, default 600).

## Planner's calls

1. `task-context keep|fresh` is its own key; the design only names the preset.
2. The fresh conversation starts at `claim`, using the existing self-rotation.
3. `teamctl contract <id>` is new: the design says managers may change a contract but names no command.
4. `--budget-tokens` is the option name. The budget counts all four token kinds.
5. The model ladder is on with `review-gate`, advises only, and fires once per task.
6. Nobody accepts a task assigned to themselves.
7. With the gate on, `reopen` goes to `in_progress` (design), also from `closed`. Off: `open`, as today.
8. A task that waits on a task in `review` stays waiting until `accept`.
9. Checks run without the agent identity variables. They are the lead's commands run with the caller's
   rights; this is not a security boundary (design 3).
10. `verify` needs status `review`.
11. Contract options with `task-contract off` are refused, not silently stored.
