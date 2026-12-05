# Release 3 (Clocks and asking) build plan

> **For builders:** Use superpowers:executing-plans in your assigned Wolfmux worktree. Each task below has its own test, implementation and commit. The lead assigns work and applies the shared hooks.

**Goal.** Give opted-in teams five tool-run clocks, questions with durable answers, and explicit rules for who decides.

**Architecture.** Follow `lib/stall.sh:10-14,80-140` for where and how often to look. Native schema 3 owns the clock stages and question state. Separate libraries discover waits, deliver notices, accept questions and render authority at launch.

**Tech.** Bash 3.2 on macOS, the native SQLite store, jq, existing notices and agent records.

**Design.** [Delegation loop and CTO team](../specs/2026-12-04-delegation-loop-and-cto-team-design.md), sections 5.3, 5.5, 5.8, 5.11, 6 and 8a. [Schema 3 contract](2026-12-05-schema-3-contract.md), sections 4, 5.2–5.3, 7.4–7.6 and 8–9, including the approved clock and ask additions. Source line numbers use `release/v1.29.0` at `a0a4c6b`.

## Rules for every task

- Build and test in your assigned worktree. `lib/` below means `config/wolfmux/lib/`. Each builder edits only the new files in their row. The integrator owns every shared hook, help and completion. The final docs task owns the user docs, ADR, BUILD-LOG and version.
- Call only the schema 3 store interface. Source the new module directly in its test, following `tests/store.sh` for a private store and `tests/stall-wedged.sh` for command stubs. Use a test-owned `WOLFMUX_DATA`, short `TMPDIR`, fake clock or explicit UTC timestamps, and a private tmux socket when needed. No live team, sleeping through a deadline, or network calls in tests.
- Keep off paths silent and avoid a database call on the clock off path. Clocks and `ask` require `clocks on` and the native store. Authority text is shown only under the conditions in **Protocol text**. Only a human can set `autonomy proceed`. Permission checks, task manager rules and pane safeguards still apply.
- Keep `bin/teamctl:16-45` intact. Automatic scans use existing lookers, never a new daemon or an agent running a polling loop. No interpretation of pane output, CPU readings, or transcript modification time as a turn ending.
- Check native write return codes before announcing mail. For clock scans, treat 3 as ordinary inactivity and other store failures as retryable at the next look. Scans print nothing and return 0 even if a store is unavailable. Quote message data throughout and use the existing mail renderer for body sanitization.
- Where a sibling implementation is unavailable, stub the stated interface in the unit test. Before integration, rerun against the schema 3 build and with the real sibling libraries loaded. Do each red/green cycle, then commit the task's files.

## Order and parallel work

| Task | Files owned | Model | Needs to prove end to end |
|---|---|---|---|
| A. Clock scan and delivery | `lib/clock.sh`, `tests/clock.sh` | sonnet | Schema 3 clock interface and approved additions. Stub the candidate producers. |
| B. Task clocks | `lib/clock-task.sh`, `tests/clock-task.sh` | sonnet | Schema 3 task fixtures. Stub the caller from A. Release 2 supplies the production `review` transition. |
| C. Ask, answer and question clock | `lib/ask.sh`, `tests/ask.sh` | sonnet | Schema 3 ask API and triggers. Stub the dispatcher from A. Release 4 can consume `ask_task_pending` immediately. |
| D. Authority policy and launch text | `lib/authority.sh`, `tests/authority.sh` | opus | Existing policy and identity helpers. Stub `clock_enabled`. |

All four tasks can start independently and each is sized for about 45 minutes. D uses Opus for the human-only policy and permission precedence. Release 5 owns cross-project notice delivery and looker traversal through the interfaces below.

## Clock behavior

| Clock | Episode starts | Stage 1 | Stage 2 |
|---|---|---|---|
| review | `status_since` on entering `review` | 30 min, remind reviewer | 60 min, escalate from reviewer |
| blocked | `status_since` on entering `blocked` | 20 min, remind assignee's lead | 40 min, escalate from that lead |
| quiet | structured turn end at or after the task entered `in_progress` | 20 min, remind worker when eligible | 40 min, report to that worker's lead |
| question, propose | ask message `created_at` | at `--within`, apply default and tell both participants | none |
| question, human | ask message `created_at` | 30 min, remind the recipient | none |
| handoff | `status_since` on assignment in `open` | 20 min, remind recipient lead | 40 min, tell original sender |

Reviewer is the creating lead when the assignee is a worker or another lead. Fall back to the worker's lead if the creator cannot review. For a lead assigned by the human, use the human as reviewer. For a blocked lead, remind its task's assigning lead or the human as applicable. When the first recipient is already the human, suppress stage 2. Before Release 5, escalating from a lead goes to `WOLFMUX_HUMAN` in the project store. Release 5 supplies the CTO route, including the human-inbox fallback when the CTO lead is unavailable. A handoff escalation goes to the sender regardless of that hierarchy.

The handoff candidate is an open ready task assigned to a lead by another team's lead or by a qualified CTO identity. In Release 3, also cover the existing local entry point where the human assigns a task to `lead --team <named-team>` (empty creator is the human). A `--handover` launch message alone starts no clock. A task waiting for dependencies stays out until ready. Its age is measured from assignment, so a reminder can already be due when it becomes ready. The clock ends on claim or any exit from `open`, and a previously claimed task that reopens does not start a new handoff clock. The store ends review, blocked and quiet clocks on their corresponding status exits. The question ends on answer, default or withdrawal. A worker who starts a new turn cancels its quiet episode even if the task stays in progress.

### Clock settings

All settings take whole minutes from 1 through 10080. Reject a leading zero and fall back to the default for an invalid value. If an escalation is at or before its reminder, use both defaults for that pair. `review_within` on a task overrides the review pair with a reminder halfway through (rounded down, minimum one minute) and escalation at the specified limit (minimum two minutes).

| Setting | Default |
|---|---:|
| `WOLFMUX_CLOCK_REVIEW_REMIND` | 30 |
| `WOLFMUX_CLOCK_REVIEW_ESCALATE` | 60 |
| `WOLFMUX_CLOCK_BLOCKED_REMIND` | 20 |
| `WOLFMUX_CLOCK_BLOCKED_ESCALATE` | 40 |
| `WOLFMUX_CLOCK_QUIET_REMIND` | 20 |
| `WOLFMUX_CLOCK_QUIET_ESCALATE` | 40 |
| `WOLFMUX_CLOCK_HANDOFF_REMIND` | 20 |
| `WOLFMUX_CLOCK_HANDOFF_ESCALATE` | 40 |
| `WOLFMUX_CLOCK_HUMAN_REMIND` | 30 |

## Schema needs

- Consume `task.id INTEGER`, `task.status`, `task.created_by`, `task.assignee`, `task.status_since` and `task.authority` as TEXT, and nullable `task.review_within INTEGER`. Read dependencies through `blocked_by` in task JSON. Consume `open`, `in_progress`, `blocked`, `review` and `closed`. `status` events provide a UTC timestamp and `from`, `to`, `assignee`; use row order when timestamps tie. Cross-project addresses fit in existing sender and creator TEXT.
- Use normal `msg` fields (`id`, `task_id`, `reply_to` INTEGER; `sender`, `recipient`, `subject`, `body`, `created_at`, `updated_at`, `status` TEXT). Message status `open|closed` is read/unread. The associated `ask` row uses `msg_id`, nullable `task_id`, `within_min` and `answer_msg_id` as INTEGER. `asker`, `recipient`, `tier`, `default_text`, `due_at`, `state`, `answered_by`, `answered_at` and `defaulted_at` are TEXT. Use `tier=propose|human` and `state=open|answered|defaulted|withdrawn`. The applied answer to a `defaulted` ask is its stored `default_text`. Read it through the message's `ask` object on reload. An `answered` ask points to the reply message. Human-tier `within_min` is NULL and `due_at` empty.
- Use the `clock` table (`id`, `level` INTEGER; `kind`, `ref`, `owner`, `up`, `started_at`, `stage1_at`, `stage2_at`, `fired1_at`, `fired2_at`, `stopped_at`, `stop_why` TEXT). `kind` is the five names above. Level 0/1/2 is running/reminded/escalated. There is one running clock per `(kind, ref)`. The clock id identifies an episode; the schema's conditional stage claims provide the durable equivalent of a stall stamp. No new clock stamp per event on disk.
- Events use `event(at, actor, kind, ref, detail)` TEXT and the schema 3 payloads. `ask_create` records recipient, tier, task and due; `ask_answer` the reply id; `ask_default` the text; `ask_withdraw` the asker and id. `clock_start`, `clock_fire`, `clock_stop` record the `c<n>` episode and ref/deadlines, stage or stop reason. One `clock_fire_sent` with `{stage,to,msg}` per notice; local human notices use existing `msg_human`, with a task link when available. R3 adds no database meta key beyond the schema 3 `meta.schema_version` INTEGER and `meta.v3_since` UTC TEXT. Team JSON uses `policy_clocks` and `policy_autonomy` TEXT; clock durations are settings.
- Approved contract additions (lead message `m53`): `store_clock_set <kind> <ref> <owner> <stage1-min> <stage2-min-or-empty> <up-or-empty> [<started-at>]` uses the given UTC anchor to compute both deadlines. `store_asks_json` includes `created_at` and `task`. `store_clocks_due_json` exposes the first unfired due stage in order. `store_clock_stop <kind> <ref> <why> [<expected-c-id>]` conditionally stops the episode. The answer trigger matches both the original recipient as reply sender and original asker as reply recipient. Keep first committed outcome.
- Approved `store_clock_dispatch <c-id> <stage> <to> <subject> <body> [<also-to>]` claims the due stage and writes its local message(s), `clock_fire` and `clock_fire_sent` atomically. For a propose question, it applies the default and writes both notices in the same transaction, then the ask transition stops the clock. For a human question it sends one reminder and leaves the ask open. It returns message ids one per line; 3 means stale or already fired. Use `store_clock_fire` alone for an intentionally skipped quiet reminder and for acknowledgement after a successful Release 5 relay. The accepted contract and its additions are the store worker's work.

## Task A. Clock scan and delivery

**Starts from** `stall_scan` and `stall_scan_due` (`lib/stall.sh:116-140`), `memory_store_lead_message` (`lib/recall.sh:78-84`), `mail_announce` (`lib/mail.sh:177-224`) and the store clock APIs.

**Produces** `clock_enabled` (0 only for a loaded native team with `clocks on`), `clock_minutes <kind> <review-within-or-empty>` (prints the pair as two fields, or one for a human-tier question), `clock_scan` (one loaded team) and `clock_scan_project` (all eligible teams in the loaded project, without changing caller paths). `clock_tick <wake|tool|view>` is the looker wrapper; `clock_dashboard_tick` runs the project loop for the dashboard and sets `CLOCK_DASHBOARD_ACTIVE=1` if at least one native team opted in. `clock_recall_tick` is the detached main-thread, tenth-lead-tool-call entry point; it consumes existing `HOOK_RUN/calls`, `HOOK_ROLE`, `WOLFMUX_HOOK_EVERY` and loaded `PROJECT_STATE`.

**Consumes** `clock_task_candidates_json` from B and `ask_clock_candidates_json` from C. Each emits an array of `{kind,ref,owner,up,started_at,remind,escalate}`. Times are positive minute integers, `escalate` is null for one-stage clocks, and `up` empty means there is no stage 2 or it uses the human/CTO route picked by B. B also exports `clock_task_remind_allowed <kind> <ref> <owner>`.

- [ ] **Write `tests/clock.sh` first.** At a fake start of `2026-12-05T12:00:00Z`, a 20/40 clock emits zero at `12:19:59Z`, one at `12:20:00Z` and one at `12:40:00Z`. An overdue clock after an interrupted scan still dispatches stage 1 before stage 2. Two concurrent scans result in exactly one durable message and `clock_fire` per stage. Simulate dispatch failure before commit, rerun, then assert successful retry. Verify no other team's candidate is touched, disabling clocks prevents reads and writes, a malformed setting gives 20/40, and a view keeps its stdout intact. Exercise the skipped quiet reminder followed by escalation (no worker mail and one lead message). Before Release 5 the lead's escalation is one local human message. With a stub relay returning 2, use that same fallback; with a stub returning 1, leave the stage pending for retry.
- [ ] **See red.** `bash tests/clock.sh` fails on missing `clock_scan`.
- [ ] **Implement `lib/clock.sh`.** Read running and due clocks once per team scan. Start absent candidates with their observed UTC anchors. If a quiet episode changed or disappeared, stop it using its expected `c<n>`; leave other teams' rows untouched. Dispatch only a due row whose kind, ref and current episode match a candidate. Recheck quiet eligibility just before sending. `clock_dispatch` calls `store_clock_dispatch` once and announces returned ids with `memory_store_lead_message`'s new already-stored-id argument. For a question, get the stored ask details with `store_item_json`, name the original message id and use the store's task link. For a default, tell both parties the saved default text. If the observer dies after commit, the mail remains in the store. Stdout and wake behavior belong to existing mail code.
- [ ] **Wire local scheduling helpers.** Throttle background scans per team using the stall lookup interval, with a separate `clock` lookup stamp. Wake and dashboard can check on their own cadence, and `status` does an immediate scan. `clock_recall_tick` returns before forking if policy is off or the call count is not a multiple of ten. `clock_tick` may call `cto_clock_peers` when defined; that adapter calls `clock_scan_project` without reentering `clock_tick`. `clock_remote_notice <c-id> <stage> <destination> <subject> <body> <ref>` is optional. Call it for the `up` route or a valid qualified destination and fire the source stage only after relay success. Exit 2 selects the local fallback for `up`; error or missing adapter leaves a qualified destination pending. Release 5 owns stable-key remote delivery and grants.
- [ ] **See green and commit.** `bash tests/clock.sh && bash -n config/wolfmux/lib/clock.sh`; commit `clocks: scan and dispatch delivery deadlines`.

## Task B. Task clocks

**Starts from** `store_tasks_json`, `identity_split` and `team_paths` (`lib/common.sh:399-421`), `_hook_state`/`cmd_hook` (`lib/hooks.sh:129,188-221`), `run_dir` (`lib/hooks.sh:95-98`), `agent_state` (`lib/agents.sh:188-198`), `_ctx_of_codex` (`lib/agents.sh:1867-1898`) and `inbox_human_pane` (`lib/inbox.sh:720`).

**Produces** `clock_task_candidates_json` and `clock_task_remind_allowed <kind> <ref> <owner>`. It uses `clock_minutes` for interval policy. Identity parsing must use subshells when it changes `TEAM`, `STATE_DIR` or `SESSION`.

- [ ] **Write `tests/clock-task.sh` first.** Assert review owner/anchor from creating lead and `status_since`, null override 30/60 and override 12 → 6/12. Assert blocked worker's own lead, reserved human identity, already-human suppression, and cross-team/qualified handoff to a different lead with escalation to the sender. A same-team open task, a previously claimed task and one with unclosed blockers produce no handoff candidate. Assert a `busy` state, missing state and a turn end before the task episode produce no quiet candidate. Assert a new idle episode replaces its predecessor, with two simultaneous tasks of the same worker kept distinct. Assert either a Codex worker or a Claude worker whose pane the human is using skips stage 1, and both can still go to stage 2. Include a Codex rollout with a completion then a newer start, one from the wrong worktree, and truncated JSON.
- [ ] **See red.** `bash tests/clock-task.sh` fails on missing `clock_task_candidates_json`.
- [ ] **Implement `lib/clock-task.sh`.** Query task status rows in bulk, scope by assignee's team and build the four candidate kinds from the table. Filter explicit handoffs by lead identity and current readiness. Use the sender stored on the task and its assignment time. Where an open task may have been reopened, use `store_events_json status <t-id>` to exclude previously claimed tasks. For Claude workers, read the existing run `state` and its modification time as the Stop time when it says `idle`, with a running-worker check. Require a completed turn in that session when the idle observation could be a `SessionStart` (reuse `session_transcript` and `models_turn_idle`). Re-read state when dispatching. For Codex, reuse the worktree-matched rollout from `_ctx_of_codex`, then read a bounded JSON tail for a `task_complete`/`turn_complete` after the latest `task_started`/`turn_started`. Use the event timestamp, not file activity. Unknown or unbound turn state produces no quiet episode. This is the [Codex event representation](https://github.com/openai/codex/blob/main/codex-rs/docs/protocol_v1.md) and [rollout persistence](https://github.com/openai/codex/blob/main/codex-rs/rollout/src/policy.rs).
- [ ] **See green and commit.** `bash tests/clock-task.sh && bash -n config/wolfmux/lib/clock-task.sh`; commit `clocks: discover task waits and route reminders`.

## Task C. Ask, answer and question clock

**Starts from** `_mail_send_target`, `cmd_send` and `_mail_render_bead` (`lib/mail.sh:255-318,557-660`), `caller_require_proven` (`lib/policy.sh:452-460`) and `cmd_show` (`lib/tasks.sh:522-537`).

**Produces** `cmd_ask`, `ask_render_footer <message-json>`, `ask_reply_guard <reply-to> <sender> <all-flag>`, `ask_clock_candidates_json` and `ask_task_pending <t-id> <asker-identity>` (0 for an unresolved ask of that asker linked to that task, 1 otherwise, no output). R4's Stop gate consumes the last function if it is available.

- [ ] **Write `tests/ask.sh` first.** `ask lead "Skip the slow suite?" --default "Run it" --within 15 --task t1` immediately prints one `m<n>` and the store contains the body, task link, default and deadline. Showing/reading the message changes only its read state. `send backend "Answer" "Run it" --re m<n>` answers from the actual recipient, and replies from a different sender or to a different recipient cannot resolve it. Run reply and dispatch concurrently on an eligible ask; assert exactly one outcome event and matching final state. If default wins, reopen the store and assert the default is still in the original message's `ask` object and both sides have exactly one outcome notice. A human-tier reminder changes neither `state=open` nor `defaulted_at`; a later authorized reply resolves it. Assert answer, expiry and pending-task filtering across two tasks and two teams. Cover wrong/missing flags, invalid minutes, unknown task/recipient, inherited agent identity, a default on a `human`-authority task, Beads refusal and `clocks off` with no new message.
- [ ] **See red.** `bash tests/ask.sh` fails on missing `cmd_ask`.
- [ ] **Implement `lib/ask.sh`.** Parse the two supported forms below, reject missing, duplicate or unknown options with exit 64. With `--default`, require nonempty default and canonical `--within` minutes 1–10080. With neither flag create a human-tier question. Require a proven caller for an agent, and derive the actual identity from `CALLER_ROLE`/`CALLER_TEAM` or `WOLFMUX_HUMAN`. Resolve a single same-project recipient with `_mail_send_target` in a subshell; no broadcast. Gate against the **asker's** team before resolving a different team. Verify an explicit task exists and refuse an agent default when `.authority == "human"`. The CLI can validate declared tier and stored authority; the protocol determines how to classify an unlinked question and whom to ask. For a human-tier relay send without a default on every hop. Use `store_ask_create` then `mail_announce`; do not await a reply or a clock. `ask_reply_guard` acts only on `--re` to an ask: prove the actor before the trigger sees the claimed sender, refuse claimed/proven mismatch and broadcast, and pass unrelated mail through. The SQLite answer trigger owns the resolution. A committed reply wins if the tool has yet to commit a default, even if the advertised time passed.
- [ ] **Implement display and the question candidate producer.** Use `store_asks_json open` scoped by the asker, not unread inbox state. A propose clock uses the persisted creation and `within`; a human-tier clock uses `WOLFMUX_CLOCK_HUMAN_REMIND`, with no default or stage 2. The safe, shared mail footer names the question id, linked task, deadline/default or human tier, and the proper `send --re` reply command. For resolved questions print the answer message id or applied default and time. Use existing JSON from schema 3. No new read action for `show`/`mail`; resolved questions remain visible through `show` or their notice thread.
- [ ] **See green and commit.** `bash tests/ask.sh && bash -n config/wolfmux/lib/ask.sh`; commit `ask: file questions and expose durable outcomes`.

## Task D. Authority policy and launch text

**Starts from** `policy_get`, `policy_set`, `require_operator` and `cmd_policy` (`lib/policy.sh:279-390,490-493,934-1073`), and `build_role_prompt` (`lib/agents.sh:866-930`).

**Produces** `authority_policy_check <key> <value>` (enforces human-only writes and rejects `clocks on` in a Beads project), `authority_protocol <worker|lead>` (prints the exact conditional text below), and `authority_policy_text` (policy listing lines). Settings for these two policy keys come only from team metadata and hard defaults.

- [ ] **Write `tests/authority.sh` first.** On an old fixture with no new keys, compare old and new prompt bytes for lead and worker. A human sets `autonomy proceed`; a proven lead and worker each exit 77 attempting either value, including through `--team`. Invalid stored autonomy falls back to `ask`. `clocks on` works for an own-team lead or a human on native; Beads gets 78 plus the migration command. With only autonomy enabled, assert the narrow act exception and no reference to invoking `ask`. With clocks enabled, assert all tier lines, exact `--re` reply guidance and worker/lead distinction. With both enabled, one copy of each policy paragraph. No token or permission flags change.
- [ ] **See red.** `bash tests/authority.sh` fails on missing `authority_protocol`.
- [ ] **Implement `lib/authority.sh`.** Reuse `require_operator` for `autonomy`; for setting `clocks on` read the loaded backend and refuse Beads with `teamctl store native --migrate`. Leave persistence and team authorization with `policy_set` and `cmd_policy`. By calling the guard inside `policy_set`, other entry points cannot bypass the human check. Render the text from policy metadata at agent launch. No provider settings or overrides on live permissions.
- [ ] **See green and commit.** `bash tests/authority.sh && bash -n config/wolfmux/lib/authority.sh`; commit `policy: give the human control of autonomy`.

## Hook points

Integrator only. In the snippets `↵` denotes a newline. Place runtime guards after the existing context setup and keep their output streams as shown. Shared edits to policy must be merged with other releases' keys in the same case statements.

| File and function, base line | Exact additions or replacements |
|---|---|
| `bin/teamctl:72`, after common module loader | `for module in clock clock-task ask authority; do` ↵ `  [ ! -r "$WOLFMUX_HOME/lib/$module.sh" ] \|\| . "$WOLFMUX_HOME/lib/$module.sh"` ↵ `done` |
| `bin/teamctl:410,469`, `main` dispatch | Before `case "$command"`: `if [ "$command" = ask ] && ! declare -F cmd_ask >/dev/null; then die "teamctl ask is unavailable" 78; fi`. After `send)`: `ask) cmd_ask "$@" ;;` |
| `bin/teamctl:188,330`, `usage` | Add `clocks off\|on (native wait clocks and ask; default off)` and `autonomy ask\|proceed (human only; default ask)` to the policy block. Add both `teamctl ask` forms from **For the docs** beside `send`. |
| `lib/provider-env.sh:67`, config allowlist | Before the closing quote of `WOLFMUX_CONFIG_KEYS` append `WOLFMUX_CLOCK_REVIEW_REMIND WOLFMUX_CLOCK_REVIEW_ESCALATE WOLFMUX_CLOCK_BLOCKED_REMIND WOLFMUX_CLOCK_BLOCKED_ESCALATE WOLFMUX_CLOCK_QUIET_REMIND WOLFMUX_CLOCK_QUIET_ESCALATE WOLFMUX_CLOCK_HANDOFF_REMIND WOLFMUX_CLOCK_HANDOFF_ESCALATE WOLFMUX_CLOCK_HUMAN_REMIND`. |
| `lib/policy.sh:117,119-148,201-234,238-259`, keys/defaults/validation/choices | Append `clocks autonomy` to `POLICY_KEYS`. In `policy_default`: `clocks) printf 'off\n' ;;` and `autonomy) printf 'ask\n' ;;`. In `policy_valid`: `clocks:off \| clocks:on \| autonomy:ask \| autonomy:proceed) return 0 ;;`. In `policy_choices`: `clocks) printf 'off\|on\n' ;;` and `autonomy) printf 'ask\|proceed\n' ;;`. |
| `lib/policy.sh:301-352,384-389`, policy get/set | On invalid stored value, include `"$key" = "clocks"` in the existing `off` fallback; final `ask` fallback handles `autonomy`. Immediately after `policy_valid` in `policy_set`: `if declare -F authority_policy_check >/dev/null; then authority_policy_check "$1" "$2"; elif [ "$1" = autonomy ] \|\| [ "$1" = clocks ]; then die "teamctl policy $1 is unavailable" 78; fi`. |
| `lib/policy.sh:945-997,1064-1068`, `cmd_policy` | After the policy heading: `if declare -F authority_policy_text >/dev/null; then authority_policy_text; fi`. In the post-write `case "$key"`: `clocks) say "read at the next clock check" ;;` (`autonomy` uses existing restart hint). |
| Policy key `clocks`, per team | `off\|on`, default `off`, own-team lead or human. Enabling on Beads exits 78 with `teamctl store native --migrate`. `off` pauses time-based processing; unresolved rows survive and a reply to an existing ask can still resolve it. |
| Policy key `autonomy`, per team | `ask\|proceed`, default `ask`, human only, `require_operator` even for `ask`; no environment override and no preset sets it. Applies on next launch/restart. |
| `lib/agents.sh:924-925`, `build_role_prompt` | Before lead memory: `if declare -F authority_protocol >/dev/null; then authority_protocol "$kind"; fi`. The hook emits nothing at `clocks off` and `autonomy ask`. |
| `lib/completion.sh:184,236` | After `send`: `complete_emit "$prefix" ask '<to> "<question>" with an optional timed default'`. In the option table: `ask) options="--default --within --task" ;;`. Policy completion uses `POLICY_KEYS` and `policy_choices`. |
| `lib/mail.sh:283-290,647-648`, `_mail_render_bead`, `cmd_send` | In the message branch after the normal hint and before output: `if declare -F ask_render_footer >/dev/null && ask_hint="$(ask_render_footer "$json")"; then hint="$ask_hint"; fi` (`local ask_hint` in the function locals). After `self=...` in send: `if declare -F ask_reply_guard >/dev/null; then ask_reply_guard "$re" "$self" "$all"; fi`. |
| `lib/recall.sh:80-83`, `memory_store_lead_message` | Replace the function's `local` and `id=` lines with `local lead="$1" sender="$2" subject="$3" body="$4" id="${6:-}"` ↵ `if [ -z "$id" ]; then id="$(store_msg_create "$sender" "$lead" "$subject" "$body" "${5:-}")" \|\| return 1; fi`. Existing calls and announcement keep their behavior. The two optional arguments are task ref and an already-stored id. |
| `lib/recall.sh:108-110`, `_recall_stall_look` | After the state-directory check and before the stall throttle: `if declare -F clock_recall_tick >/dev/null; then clock_recall_tick \|\| true; fi`. |
| `lib/inbox.sh:1213-1216`, `cmd_inbox_wake` | At each existing stall interval, after `stall_scan`: `if declare -F clock_tick >/dev/null; then clock_tick wake >/dev/null 2>&1 \|\| true; fi`. Keep the existing waiter exit and pane rules. |
| `lib/views.sh:345-347`, `cmd_status` | After `team_paths "$team"` in the stall loop: `if declare -F clock_tick >/dev/null; then clock_tick view >/dev/null 2>&1 \|\| true; fi`. |
| `lib/dashboard.sh:614,646-658`, `dash_render`, `cmd_dashboard` | Add `if declare -F clock_dashboard_tick >/dev/null; then clock_dashboard_tick >/dev/null 2>&1 \|\| true; fi` before each of the three `dash_collect` calls. In `dash_render` replace the footer with `if [ "${CLOCK_DASHBOARD_ACTIVE:-0}" = 1 ]; then say '  enabled delivery clocks check for due notices while this view is open.'; else say '  read-only: this view changes nothing.'; fi`. Leave the badge fast path alone. |
| `config/wolfmux/TEAM_PROTOCOL.md:96-103,273-275` | Leave classic text for classic teams. Add the conditional sentences in **Protocol text** through `authority_protocol`. The Release 5 integrator handles the CTO human channel and rewrites the relevant classic lines when that routing is active. |

## Protocol text

Append the following at launch for worker and lead when `clock_enabled` succeeds. The file uses the same wording as the launch text.

| Tier | What it covers | What to do |
|---|---|---|
| `act` | Read the project, edit inside your worktree, choose an approach, run tests and make reversible choices within the task. Leads may also staff work, choose models within the allowed table and merge accepted work into their own checkout. | Decide and continue within your authority. Record the choice with `teamctl note` as a worker or `teamctl decide` as a lead. |
| `propose` | Changes outside the task's files or team, merges into shared long-lived branches, deployment to shared development, and changes of scope. | Ask one level up with `teamctl ask`, a default and a time limit. Link the task with `--task`. Continue other work while you wait. |
| `human` | Production, spending, metered providers, credentials, deleting data, force-push, messages outside the teams and human-only policies. | Ask for an explicit human decision through the team's human channel. Send the question without a default. Continue other work while you wait. |

Exact sentences after the table, under the same condition:

> A task's authority can tighten these rules. Answer an ask by replying to its message id with `teamctl send <asker> "Answer" "<answer>" --re <message-id>`. Wolfmux runs the clocks and files reminders and escalations. Continue work that can proceed independently of the answer.

When `autonomy proceed` is set, for both worker and lead, even with clocks off:

> For reversible choices inside the task's authority, proceed under the act tier. A general project instruction to always ask or never assume does not apply to those choices. A project rule naming a specific action, permission checks and the human tier still apply. The human tier requires an explicit human decision.

If clocks are off in that case, include the table's **What it covers** entries and omit its `teamctl ask` instructions. If clocks are on under `autonomy ask`, append the sentence “Follow the project's existing instructions about when to ask.”

When `clocks on` and `review-gate on`, Release 2's lead instruction supplies the review sequence. Managed Release 5 teams use the CTO's human channel; otherwise use the project's configured human channel. A worker sends an approval question to their own lead for onward relay. A lead relaying a human-tier question uses the same no-default form.

## For the docs

| Command or setting | Meaning | Example |
|---|---|---|
| `teamctl policy clocks off\|on` | Opt in to native clocks and timed questions for the current team. | `teamctl policy clocks on --team review` |
| `teamctl policy autonomy ask\|proceed` | In the human's terminal, let the team's agents make reversible act-tier decisions under the stated precedence rule. | `teamctl policy autonomy proceed --team review` |
| `teamctl ask <to> "<question>" --default "<fallback>" --within <minutes> [--task <id>]` | File a propose-tier question and return a message id immediately. | `teamctl ask lead "Run the long checks now?" --default "Run them after this build" --within 15 --task t12` |
| `teamctl ask <to> "<question>" [--task <id>]` | File a human-tier question with a reminder and no default. | `teamctl ask lead "Can you route this production approval to the human?" --task t12` |
| `teamctl send <asker> "<subject>" "<answer>" --re <message-id>` | A reply from the asked recipient to the asker resolves the open question. | `teamctl send backend "Answer" "Run the long checks now" --re m42` |
| `teamctl show <message-id> [--json]` | Read the question and its stored outcome, including after restart. | `teamctl show m42 --json` |
| `teamctl status` / `teamctl dashboard --once` | Existing views check eligible clocks. With a Claude lead's wake waiter armed, the tool also checks in the background. | `teamctl status --team review` / `teamctl dashboard --once` |
| `WOLFMUX_CLOCK_*` | Set reminder and escalation minutes in `~/.config/wolfmux/config`. List the nine keys and defaults in **Clock settings**. | `WOLFMUX_CLOCK_BLOCKED_ESCALATE=50` |

Mention that the next looker handles overdue clocks after downtime, and that turning clocks off pauses firing and keeps the original deadlines. With no supported lead hook or wake waiter, the views can run the checks. Codex quiet escalation needs a recognized structured turn boundary. A late reply after a committed default remains visible in the thread. Release 1's measurement baseline precedes opt-in rollout.

## Integration proof and review focus

- Run `bash tests/clock.sh`, `bash tests/clock-task.sh`, `bash tests/ask.sh` and `bash tests/authority.sh` in the integrated tree. Use the shipped CLI, with a private native project and a named team, to exercise status and dashboard, own-team `ask`→`send --re`, a human no-default reminder and a qualified handoff fixture. Assert the existing Stop and inbox hook response formats are intact.
- Baseline with both policies unset, then explicitly `clocks off` and `autonomy ask`. Run `tests/commands.sh`, `tests/native-callsites.sh`, `tests/inbox.sh`, `tests/recall.sh`, `tests/stall-wedged.sh`, `tests/dashboard.sh`, `tests/ledger.sh` and `tests/policy-1b.sh`. Compare CLI output and store activity on an existing native fixture. Run `tests/mail.sh` and `tests/tasks.sh` for Beads with `bd` available. Aside from the help/policy listings and schema contract's additive JSON keys, off teams have the same output, mail, hook answers and behavior as the base. Run `bash tests/docs.sh` after the centralized docs edits.
- Race focus. B tests a later turn or dependency state replacing an episode. A tests stale stage results, concurrent lookers and dispatch failure. C tests late/forged replies and concurrent answer/default. D tests setting `autonomy` from a real agent pane and refusal for inherited agent identity. The dashboard smoke must preserve compact JSON for an off team and never send a cross-project notice from an ungranted project.

## Planner's calls

1. Schema 3 clock claims supply durable stage deduplication in place of filesystem stage stamps. Local notice creation and default application share that transaction. Reuse the existing mail announcement after commit.
2. Use the asker's team policy to enable new questions. Answers use `send --re` and the first transaction wins. A no-default question uses the configurable 30-minute reminder and stays pending. Turning clocks off pauses firing and permits answers to existing asks.
3. Give each standard clock two independently configurable minute offsets. Use half the per-task review allowance for its first reminder. Have an overdue episode send the reminder before escalation.
4. Use the existing Claude run state, confirmed when ambiguous. For Codex use only a structured turn boundary for lead escalation. Quiet stage 1 is suppressed in Codex or an in-use pane.
5. Treat human assignment to a named team's lead as the local handoff entry point, alongside existing cross-team assignments. Ignore plain handover messages and wait until a task has no unclosed dependencies.
6. Keep same-project clocks and questions usable before Release 5. Release 5 adds qualified notice relay and mutual peer scans. Keep `autonomy` a human-only launch setting, including for Beads teams using the authority language alone.
