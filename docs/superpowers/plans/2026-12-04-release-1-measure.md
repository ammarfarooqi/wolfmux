# Release 1 (Measure): build plan

> **For agentic workers:** REQUIRED SUB-SKILL: use superpowers:subagent-driven-development (recommended) or
> superpowers:executing-plans to do this plan task by task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Record what happens to tasks and messages, and report it. No agent behaves differently.

**Architecture:** The native store moves from schema 1 to 2. SQLite triggers write one event for every task
status change, so no caller can forget one. Three new libraries read or add data: `lib/metrics.sh`,
`lib/tokens.sh`, `lib/prompts.sh`.

**Tech:** Bash 3.2, `/usr/bin/sqlite3` (3.38 or newer), jq. Version becomes 1.28.0.

**Design:** `docs/superpowers/specs/2026-12-04-delegation-loop-and-cto-team-design.md` (5.3, 5.7, 5.8, 6.1, 8a.8).

Line numbers below are for commit `2930f20`.

## Rules for every task

- Native store only. Do not change any `store_beads_*` function.
- Nothing here may stop, refuse, remind or slow an agent in a way it can see. A measurement that fails is
  silent and returns 0.
- No change to protocol text, hooks' answers or notices.
- Do not touch `bin/teamctl` lines 16-45 (the PostToolUse hot path). See "Hot path" below.
- Tests are standalone scripts, like `tests/store.sh`: own temp directory, own `WOLFMUX_DATA`, a `check`
  function. `tests/tasks.sh` and `tests/mail.sh` need `bd` and test Beads, so new native checks do not go there.
- `check` runs its string with `eval`. Never `exit` inside it. `A && B; [ $? ... ]` hides a failed `A`.

## Order and parallel work

| Task | What | Files (only this task edits them) | Needs |
|---|---|---|---|
| 1 | Schema 2, events, `status_since`, message task id, human event | `lib/store.sh`, `tests/store.sh` | nothing |
| 2 | `teamctl metrics` | `lib/metrics.sh`, `tests/metrics.sh` | 1 |
| 3 | Token counting | `lib/tokens.sh`, `lib/tasks.sh`, `tests/tokens.sh` | 1 |
| 4 | `teamctl doctor --prompts` | `lib/prompts.sh`, `lib/doctor.sh`, `tests/prompts.sh` | nothing |
| 5 | Wiring, docs, ADR, version | `bin/teamctl`, `lib/completion.sh`, `lib/common.sh`, docs | 2, 3, 4 |

(`lib/` means `config/wolfmux/lib/`.)

Task 1 and task 4 can run at the same time. After task 1, tasks 2, 3 and 4 can run at the same time. Task 5
is last. Tasks 2 to 4 test their library by sourcing it, so they do not need `bin/teamctl`. `tests/docs.sh`
may fail between task 4 and task 5; merge to main only after task 5 is green.

## The shared contract (all tasks rely on this)

Table `event(at, actor, kind, ref, detail)` already exists (`lib/store.sh:246-248`). New rows:

| kind | actor | ref | detail (JSON unless said) | written by |
|---|---|---|---|---|
| `status` | `''` | `t<n>` | `{"from":"open","to":"in_progress","assignee":"backend"}`; `from` is `""` on create | trigger |
| `msg_human` | sender | `m<n>` | plain text: `t<n>`, or `""` when no task | `store_native_msg_create` |
| `task_tokens` | assignee | `t<n>` | `{"input":1,"output":2,"cache_read":3,"cache_write":4,"from":"<iso>","to":"<iso>"}` or `{"unmeasured":"<reason>","from":"<iso>","to":"<iso>"}` | task 3 |

The old kinds (`task_create`, `task_claim`, `task_status`, `task_close`, ...) stay as they are. Readers of
status history use only `status`.

New columns: `task.status_since TEXT`, `msg.task_id INTEGER` (may be NULL), `meta.measured_since TEXT`.

New JSON keys: a task item gets `status_since`; a message item gets `task_id` (`"t5"` or `""`).

## Task 1: schema 2 and events

**Files:** change `config/wolfmux/lib/store.sh`; test in `tests/store.sh`.

**Where:** `_sq` and `_sqx` (180-198); `_STORE_TASK_JSON`, `_STORE_MSG_JSON` (202-203); `_STORE_SCHEMA_SQL`
(205-255); `store_native_ensure` (261-275); `store_native_msg_create` (397-414).

- [ ] **Step 1: write the failing tests** in `tests/store.sh`, native only, before the timing section (about
  line 334). Add the old-store fixture as literal SQL in the test: copy today's `_STORE_SCHEMA_SQL` into a
  `V1_SQL` variable (do not read it from the library, which will change).

  Checks:
  1. A new store has `meta.schema_version` 2 and a non-empty `measured_since`.
  2. Create, claim, blocked, open, claim, close gives six `status` events in that order, each with `at`,
     `from`, `to`, `assignee`. `status_since` equals the `at` of the last one.
  3. Claiming a task you already hold, adding a note, and closing a closed task add no `status` event and do
     not move `status_since`.
  4. A message with `reply_to` = `t1` has `task_id` `t1`. A reply to that message has `t1` too. A reply to a
     task that does not exist has `""` and the send still works.
  5. A message to `human` adds one `msg_human` event with the task id. A message to `lead` adds none.
     With `WOLFMUX_HUMAN=boss`, a message to `boss` adds one.
  6. Old store: see "Migration test" below.
  7. Five processes upgrading one version 1 file at once: no error, version 2 (like lines 213-222).

- [ ] **Step 2:** `bash tests/store.sh` and see the new checks fail.

- [ ] **Step 3: add the upgrade.** The version 1 `CREATE TABLE` text stays as it is. A new store is created
  as version 1 and then upgraded, so there is one path.

```bash
_STORE_V2_SQL="
BEGIN IMMEDIATE;
ALTER TABLE task ADD COLUMN status_since TEXT NOT NULL DEFAULT '';
ALTER TABLE msg ADD COLUMN task_id INTEGER;
ALTER TABLE meta ADD COLUMN measured_since TEXT NOT NULL DEFAULT '';
UPDATE task SET status_since=COALESCE((SELECT MAX(at) FROM event WHERE ref='t'||task.id AND kind IN ('task_claim','task_status','task_close')), created_at);
CREATE TRIGGER trg_task_new AFTER INSERT ON task BEGIN
  UPDATE task SET status_since=NEW.created_at WHERE id=NEW.id;
  INSERT INTO event(at,actor,kind,ref,detail) VALUES(NEW.created_at,'','status','t'||NEW.id,json_object('from','','to',NEW.status,'assignee',NEW.assignee));
END;
CREATE TRIGGER trg_task_status AFTER UPDATE OF status ON task WHEN OLD.status<>NEW.status BEGIN
  UPDATE task SET status_since=NEW.updated_at WHERE id=NEW.id;
  INSERT INTO event(at,actor,kind,ref,detail) VALUES(NEW.updated_at,'','status','t'||NEW.id,json_object('from',OLD.status,'to',NEW.status,'assignee',NEW.assignee));
END;
CREATE INDEX idx_event_kind_ref ON event(kind, ref);
UPDATE meta SET schema_version=2, measured_since=strftime('%Y-%m-%dT%H:%M:%SZ','now');
COMMIT;
"

# _store_native_upgrade: schema 1 to 2, once. The marker file keeps every later call fork-free.
_store_native_upgrade() {
  local db="$PROJECT_STATE/store.db" v
  [ ! -f "$db.v2" ] || return 0
  [ -f "$db" ] || return 0
  v="$("$SQLITE_BIN" -cmd '.timeout 5000' "$db" 'SELECT schema_version FROM meta;' 2>/dev/null)" || return 1
  if [ "$v" = 1 ]; then
    # -bail: a second process that lost the race fails on the first ALTER and rolls back whole
    printf '%s\n' "$_STORE_V2_SQL" | "$SQLITE_BIN" -bail -cmd '.timeout 5000' "$db" >/dev/null 2>&1 || true
    v="$("$SQLITE_BIN" -cmd '.timeout 5000' "$db" 'SELECT schema_version FROM meta;' 2>/dev/null)" || return 1
  fi
  [ "$v" = 2 ] || return 1
  : >"$db.v2"
}
```

  The SQL above was tried on a scratch database: the upgrade works, a second run fails and changes nothing,
  and `changes()` and `last_insert_rowid()` in the callers still report the outer statement.

  Call `_store_native_upgrade || return 1` at the top of `_sq` and `_sqx`, and at the end of the success path
  of `store_native_ensure`. It must be in `_sq`/`_sqx` because most commands never call `store_native_ensure`,
  and teams keep running through the update. Also remove `$db.v2` in `store_native_ensure` when `$db` does not
  exist yet. Check that `teamctl destroy --purge` removes the marker with the state directory.

- [ ] **Step 4: JSON and messages.** Add `'status_since',task.status_since` to `_STORE_TASK_JSON` and
  `'task_id',COALESCE('t'||msg.task_id,'')` to `_STORE_MSG_JSON`. In `store_native_msg_create`:
  - if `reply_to` is `t<n>`, the task number is `n`, kept only if that task exists;
  - if `reply_to` is `m<n>`, copy that message's `task_id`;
  - insert it in the new column;
  - pass `${WOLFMUX_HUMAN:-human}` in the params, and add in the same transaction an `INSERT INTO event`
    of kind `msg_human` when the recipient equals it. Take the message id with `last_insert_rowid()` right
    after the message insert, before any other insert (keep it in a TEMP TABLE if needed).

  No new command option: `teamctl send ... --re t5` (`lib/mail.sh:601-660`) already passes the id down. Today
  the native store drops it (`lib/store.sh:399-402`). `teamctl done` and `blocked` already pass the task id
  (`lib/tasks.sh:37-43`, `300-316`), so their reports get linked with no change.

- [ ] **Step 5:** `bash tests/store.sh` passes. Also run `bash tests/ledger.sh` and `bash tests/commands.sh`
  and compare with the base commit.

- [ ] **Step 6:** commit `store: schema 2, status events, status_since, task id on messages`.

### Migration test (must not lose a row)

In `tests/store.sh`:

1. Build `old.db` from `V1_SQL`. Fill it: tasks in all four statuses (one `failed`, one with notes and
   unicode text), two dependencies, read and unread messages with a reply, two memories, v1 events, one
   `migrated` row.
2. Copy it to a second project's `PROJECT_STATE/store.db`. Keep the original.
3. Before the upgrade, dump every table with its version 1 columns named one by one, `ORDER BY rowid`.
4. Run one ordinary call (`store_tasks_json "" ""`) so the lazy path is what is tested.
5. Dump again with the same column lists. Require: every dump is identical for `task`, `task_dep`, `msg`,
   `memory`, `event`, `migrated`; row counts match; `PRAGMA integrity_check` says `ok`;
   `PRAGMA foreign_key_check` prints nothing; a new task gets the next id.
6. `status_since` is the time of the last v1 status event, or `created_at` when there is none.
7. The original `old.db` is byte for byte unchanged.
8. The version 1.27.0 queries still work on the upgraded file (insert with the old column lists), so going
   back to the old release is safe.

Before release, also try it on a copy of a real store. Make the copy with
`sqlite3 <store.db> ".backup <copy>"` (a plain `cp` can miss the WAL file). The lead or the human makes the
copy: a worker may not read another project's state.

## Task 2: `teamctl metrics`

**Files:** create `config/wolfmux/lib/metrics.sh`, `tests/metrics.sh`.

**Interface:** `cmd_metrics [--since <YYYY-MM-DD>]`. Uses `load_project`, `store_backend_ready`, `store_kind`,
`_sq`. Read-only. Anyone may run it.

- On Beads: `die "teamctl metrics needs the native store; this project uses Beads (teamctl store native --migrate)"`.
- No database yet: print that nothing is measured yet, exit 0.
- `--since` default: the date of `meta.measured_since`. An earlier date is moved up to it, and the header says so.
- Bad date or unknown option: `die_usage`.
- Weeks are `strftime('%Y-W%W', at)`, in UTC. It covers the whole project, all teams.

Definitions:

| Line | How |
|---|---|
| closed per week | tasks with a `status` event `to=closed` in the period, each task once, at its last close. Failed ones are counted and shown apart. |
| accepted per week | a close with no later `from=closed` event within 7 days. A close younger than 7 days is shown as `pending`, not accepted. |
| median blocked to answered | for each `to=blocked` event: the first of (a) the next `status` event of that task, (b) the next message to that assignee with that task id. Still waiting: counted apart, not in the median. |
| messages to the human per closed task | `msg_human` events naming a closed task, divided by closed tasks. Also: share of closed tasks with none, and `N of M messages to the human name a task`. |
| reopen rate | closed tasks that later have a `from=closed` event, divided by closed tasks. |
| tokens | see task 3. Sum of `task_tokens` rows per task. Median and total per closed task; total per week of close. Input, output, cache read, cache write apart. Always print `counted for N of M closed tasks`. N = 0: `not measured yet`. |
| review to accepted, verify failures, stop gate blocks, clock firings, ask answered | the text `not measured yet` |

A task is left out of the token numbers (and out of N) when any of its spans is `unmeasured`, or overlaps in
time with a span of another task of the same assignee.

An empty count prints `0` or `n/a`, never a division error.

- [ ] **Step 1:** write `tests/metrics.sh`. Source `lib/store.sh` and `lib/metrics.sh` the way
  `tests/store.sh:14-19` does. Insert tasks and events with fixed dates straight through `sqlite3`, so the
  expected numbers are exact. Checks: each line above; two weeks; a reopen on day 6 and on day 8; an odd and
  an even number of values for the median; an overlap; `--since`; empty store; Beads message and non-zero
  exit; bad option. Also: the database is unchanged after the command (compare `.dump`).
- [ ] **Step 2:** run it and see it fail (`cmd_metrics: command not found`).
- [ ] **Step 3:** write `lib/metrics.sh`. One SQL query per line; SQL text stays constant, values go through
  the `_sq` params.
- [ ] **Step 4:** `bash tests/metrics.sh` passes.
- [ ] **Step 5:** commit `metrics: teamctl metrics for release 1`.

## Task 3: token counting (report only)

### What the code reads today

- Claude: `_ctx_of_claude` (`lib/agents.sh:1813-1848`) finds the transcript by conversation id.
  `models_transcript_tail` (`lib/models.sh:422-449`) reads only the last 400 lines and only the input side. It
  gives the size of the context, not the tokens spent. It cannot be used for a sum.
- Codex: `_ctx_of_codex` (`lib/agents.sh:1867-1898`) reads `token_count` events of the newest rollout for a
  worktree, and uses only `total_tokens`.
- So nothing sums tokens today. A new reader is needed.

A Claude Code transcript row of type `assistant` has `message.usage` with `input_tokens`, `output_tokens`,
`cache_read_input_tokens` and `cache_creation_input_tokens`, and a `timestamp`. **One answer is written as
several rows with the same `message.id` and the same usage.** Count each `message.id` once, or the numbers
are several times too big.

### Coverage

| Agent | Counted? |
|---|---|
| Claude worker with its own worktree | yes |
| Claude lead (shared folder) | its current conversation id only |
| Other providers through Claude Code | only if their rows carry a non-zero `usage`; else `unmeasured` |
| Codex | no in release 1: `unmeasured: codex` |

### How tokens are tied to a task

When a task leaves `in_progress`, the tool sums the assignee's usage between `status_since` and now, and
writes a `task_tokens` event. A task blocked and resumed gets several rows; metrics adds them. It is done at
that moment because transcripts can be deleted later and the conversation id on record changes at a restart
or rotation. A worker's whole transcript folder is read (all `*.jsonl` under it), so a rotated conversation
is still counted.

This is an estimate, and the output must call it that: "tokens the assignee used while the task was in
progress". Chat about other things in that time is counted. The lead's review and any other agent's help are
not. Two tasks in progress at once for one agent are left out (task 2).

**Files:** create `config/wolfmux/lib/tokens.sh`, `tests/tokens.sh`; change `config/wolfmux/lib/tasks.sh`
(`_tasks_close` 23-27, `_tasks_block` 30-35, `cmd_reopen` 590-609).

**Interface:** `tokens_record <task-id> <item-json-before-the-change>`. Always returns 0 and prints nothing.

- Does nothing unless the store is native and the item's status is `in_progress`.
- Finds the assignee's record: `team_paths` for a `<team>.<role>` identity (run in a subshell so the caller's
  team is not changed), then `reg_field` `workdir`, `family`, `session_id`.
- Folder: `transcripts_dir` (`lib/agents.sh:1801-1806`). Lead role: only `session_transcript` (125-).
- Only files changed since the span began are read.
- One jq pass per file with `-R` and `fromjson?`; keep rows in the window (compare `timestamp[0:19]` with the
  ISO times cut the same way); keep one row per `message.id`.
- No record, no folder, no row with usage, or all zeros: write `unmeasured` with the reason.

In `tasks.sh`: read the item before the status write, write the status, then call `tokens_record` only if the
write worked. Keep the call as `tokens_record ... || true`, and guard it with `command -v tokens_record`, so
tests that source `tasks.sh` alone still work.

- [ ] **Step 1:** write `tests/tokens.sh` with `WOLFMUX_CLAUDE_PROJECTS` pointing at fixtures. Checks: repeated
  `message.id` counted once; rows outside the window ignored; two conversations in one folder both counted; a
  subagent file in a subfolder counted; half-written last line ignored; Codex gives `unmeasured`; all-zero
  usage gives `unmeasured`; an open task records nothing; an unreadable folder returns 0 and the close still
  happens; the command's output is the same as before.
- [ ] **Step 2:** run it and see it fail.
- [ ] **Step 3:** write `lib/tokens.sh` and the three calls in `tasks.sh`.
- [ ] **Step 4:** `bash tests/tokens.sh` passes. Run `bash tests/tasks.sh` (needs `bd`) and compare with base.
- [ ] **Step 5:** time `tokens_record` on a 20 MB fixture. Write the number in the report. Over 2 seconds:
  tell the lead before going on.
- [ ] **Step 6:** commit `tokens: record what a task used`.

## Task 4: `teamctl doctor --prompts`

**Files:** create `config/wolfmux/lib/prompts.sh`, `tests/prompts.sh`; change `cmd_doctor` in
`config/wolfmux/lib/doctor.sh:725-771`.

`cmd_doctor` gets a `--prompts` case beside `--probe` (729). With it, doctor runs only `prompts_report
"$ROOT"` and exits. It runs none of the other sections. `--prompts` with `--probe` is a usage error. Update
the usage text in the `die_usage` at 731.

Read from the project root: `CLAUDE.md`, `AGENTS.md`, and every file under `.claude/commands`,
`.claude/rules`, `.cursor`. Skip files that are not text or are over 1 MB. Do not follow links out of the
project. The root comes from `resolve_root`; outside a project, die with a clear message.

Three reports, each line as `file:line: text`:

1. **Always-ask lines.** Case does not matter. Starting patterns (fixed list in the library):
   `always (ask|confirm|check with)`, `never (make )?(any )?assum`, `(do not|don't|never) (make )?assum`,
   `ask before (doing )?(any|every)`, `(do not|don't|never) proceed without (asking|confirm|approval|permission)`,
   `when in doubt,? ask`.
2. **Missing paths in code marks.** A text between single backticks that has a `/`, no space, and none of
   `* ? < > { } $ |`, and is not a URL or a `/command`. It is missing when it exists neither from the root nor
   from the file's own folder. A trailing `:<number>` is cut first. Lines inside fenced blocks are skipped.
3. **Copies that differ.** Two files with the same name under the command and rule folders (`.claude`,
   `.cursor`) whose content differs.

Exit 0 when nothing is found, 2 when something is found (doctor already uses 2 for warnings).

- [ ] **Step 1:** write `tests/prompts.sh`: a temp project with one hit and one near miss per report, paths
  with spaces, a clean project (exit 0), `--prompts --probe` refused, and a checksum of every file before and
  after (nothing edited).
- [ ] **Step 2:** run it and see it fail.
- [ ] **Step 3:** write the code. BSD tools only. No `sub()`/`match()` loops in awk over long lines (they are
  quadratic on macOS); use `grep -nE`. In bash 3.2, put patterns that contain `}` in a variable.
- [ ] **Step 4:** `bash tests/prompts.sh` passes.
- [ ] **Step 5:** commit `doctor: --prompts reports prompt health`.

## Task 5: wiring, docs, release

**Files:** `bin/teamctl`, `config/wolfmux/lib/completion.sh`, `config/wolfmux/lib/common.sh`, `README.md`,
`docs/USAGE.md`, `config/wolfmux/README.md`, `docs/BUILD-LOG.md`, `docs/VERIFICATION.md`,
`docs/adr/0041-measure-first.md`, `docs/adr/README.md`.

- [ ] **Step 1:** `bin/teamctl`: add `metrics tokens prompts` to the module list (59); add
  `metrics) cmd_metrics "$@" ;;` to `main` (near 482); add both new forms to `usage` (near 306 and 344).
- [ ] **Step 2:** run `bash tests/docs.sh` and see it fail, naming `metrics`, `--since`, `--prompts`.
- [ ] **Step 3:** `completion.sh`: add a `metrics` entry beside doctor's (180) and change its text;
  `doctor) options="--probe --prompts"` (234); add `metrics) options="--since"`.
- [ ] **Step 4:** name `teamctl metrics [--since <date>]` and `teamctl doctor [--probe] [--prompts]` in
  `README.md` (table near 279), `docs/USAGE.md` and `config/wolfmux/README.md`. Say: native store only; token
  numbers are an estimate and what they leave out; the numbers start at the upgrade.
- [ ] **Step 5:** check `install.sh` installs the three new libraries. Add them if it lists files by name.
- [ ] **Step 6:** ADR-0041 from `docs/adr/template.md`: measure before changing behaviour; native only;
  triggers rather than calls; lazy migration with a marker; the token estimate. Add it to `docs/adr/README.md`.
- [ ] **Step 7:** `WOLFMUX_VERSION="1.28.0"` (`lib/common.sh:5`). BUILD-LOG `## 51.` before
  "Footprint on the machine". VERIFICATION gets the test results.
- [ ] **Step 8:** run `docs.sh`, `store.sh`, `metrics.sh`, `tokens.sh`, `prompts.sh`, `commands.sh`,
  `ledger.sh`, `mail.sh`, `tasks.sh`, `smoke.sh`, `migration.sh`. Compare failures with the base commit.
  `tests/migration.sh` tests the old rename from `ai-team`, not the store schema; it needs git history. Use a
  short `TMPDIR`. Unset `BEADS_DIR`. Hold `teamctl heavy` for the long ones.
- [ ] **Step 9:** commit `v1.28.0: measure (release 1)`.

## Hot path

`bin/teamctl:16-45` is not changed. It loads no library and opens no database. The upgrade check lives in
`_sq`/`_sqx`, which only the full hook path reaches, and costs one file test once the marker exists.

## Rollout notes

- Running agents pick up the new code at their next `teamctl` call. No restart is needed for the numbers.
- The first call after the update upgrades the store.
- Messages brought over by `teamctl store native --migrate` after the upgrade would be counted as sent at
  migration time. Say so in the docs.
- Going back to 1.27.0 is safe: the old code ignores the new columns, and the triggers keep working.

## Open questions

The plan states the choice it makes where one is needed to build. The owner or the lead should confirm.

1. **Protocol audit.** Design 6 item 1 lists the audit of `TEAM_PROTOCOL.md` in release 1. The task's list
   for release 1 does not. This plan leaves it out. Should it be a sixth task?
2. **Human messages without a task id.** Nothing tells agents to add `--re t<n>`, and release 1 may not
   change behaviour. Many messages to the human will name no task, so "closed tasks with none" will look
   better than it is. The plan only shows how many name a task. Is that enough for the baseline?
3. **What counts as "answered".** The design does not say. The plan uses the next status change or the next
   message to the assignee that names the task. A reply without `--re` is missed.
4. **Cancelled and failed tasks.** Should `teamctl close` (cancelled work) count as "closed" and "accepted"?
   The plan counts all and shows failed apart. Cancelled but not marked failed cannot be told apart.
5. **History before the upgrade.** The plan starts the numbers at the upgrade. Old version 1 events could give
   part of an earlier history, without reopen or human-message data. Is it wanted?
6. **Token "total per week".** The plan totals only tokens tied to closed tasks. The total of everything all
   agents used in a week is a different number and is not built. Which does the owner mean?
7. **Codex tokens.** The code only shows `total_tokens` and the context window in Codex rollouts. Whether the
   input, output and cached split can be summed, and how to match a rollout to a time span safely, is not
   known. Left `unmeasured`.
8. **Other providers.** Not checked whether GLM, Kimi, DeepSeek and the others write real usage numbers
   through Claude Code. The code treats all-zero usage as `unmeasured`.
9. **Subagent transcripts.** Where Claude Code writes the rows of in-process subagents was not confirmed on
   this machine (the planner's own session had none). The builder of task 3 must check with a real run. If
   they cannot be found, the output must say subagent tokens are left out.
10. **Lead tokens.** A lead's tasks (for example one given by a founder) are counted from its current
    conversation only, so a restart in the middle loses part of it. Should they be `unmeasured` instead?
11. **Teams.** `teamctl metrics` covers all teams of the project. Should `--team` narrow it?
