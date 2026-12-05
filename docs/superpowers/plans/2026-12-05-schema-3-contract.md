# Schema 3: the store contract for releases 2 to 5

Status: contract, 2026-12-05. Built by the `store` worker in `config/wolfmux/lib/store.sh` and
`tests/store.sh` only. Sources: the design (`docs/superpowers/specs/2026-12-04-delegation-loop-and-cto-team-design.md`,
5.1 to 5.6, 5.9, 6, 8a) and the release 1b plan ("Shared contract").

This file is the only interface between the store and the workers of releases 2 to 5. A worker calls
the functions named here and the existing ones. A worker never writes SQL. Two read-only exceptions stay
as they are today: `lib/metrics.sh` and `lib/tokens.sh` may read the tables below with `_sq` (reads only),
ordering by `rowid`. `lib/tokens.sh:161` writes a `task_tokens` event with its own SQL today; it moves to
`store_event_add` when its owner next touches the file.

Need something that is not here? Ask the lead. The lead forwards it to `store`. Do not add it yourself.

## 1. Rules

1. **Additive only.** New columns are nullable or have a default. New things are new tables. No column
   is renamed, dropped or retyped. No existing row changes meaning.
2. **Nothing turned on, nothing changes.** A team that sets none of `task-contract`, `review-gate`,
   `clocks`, `stop-gate` sees the same command output as on schema 2. Only the JSON of an item gains keys
   (section 9), all with empty defaults.
3. **Native only (design 8a.1).** Every new function exists as `store_native_<name>` with a dispatcher
   `store_<name>`. On a Beads project the dispatcher prints
   `store: <name> needs the native store (teamctl store native)` to stderr and returns **78**.
4. **Every writer validates its input** before it writes (section 7 lists each check). A bad value is
   exit 2 and writes nothing.
5. **One sqlite3 run per call** on a version 3 store, as on schema 2. Every multi-statement write is one
   `BEGIN IMMEDIATE ... COMMIT`. A function that only reads (`task_contract_json`,
   `task_children_json`, `task_checks_json`, `asks_json`, `clocks_due_json`, `clocks_json`,
   `events_json`, `task_msg_since`) runs in a plain `BEGIN ... COMMIT`: it takes no write lock and does
   not wait for a writer.
6. **Order by `rowid`.** Event `at` has one-second resolution. Every reader of history orders by
   `event.rowid` (and `check_run.id`, `clock.id`), never by a time column.
7. **Times** are ISO UTC strings like `2026-12-05T14:03:00Z` (`now_iso`). Empty string means "not set".
   A time argument must be a real time (no second 60 or more, no hour 24, no 30 February): else exit 2.
   Minutes are whole numbers.

## 2. Exit codes (every new function)

| Code | Meaning |
|---|---|
| 0 | done |
| 1 | no such item, or the store could not be read or written |
| 2 | invalid input (nothing written) |
| 3 | nothing to do: already fired, already answered, not due yet, an open clock already exists (its id is printed) |
| 4 | this actor may not do this (for example the task's own assignee) |
| 5 | the task is in the wrong status for this |
| 6 | accept refused: the task has checks and no passing `verify` run on the reported commit |
| 7 | reopen refused: `rounds` has reached `rounds_max` |
| 75 | `task_msg_since` only: the store could not be read now (7.6a) |
| 78 | the project is on Beads |

Errors go to stderr, one line. Normal output goes to stdout.

## 3. New task columns

All on table `task`. Set only through the functions of section 7.

| Column | Type, default | Meaning | Written by |
|---|---|---|---|
| `done_when` | TEXT NOT NULL DEFAULT `'[]'` | JSON array of statements | `task_contract_set`, `task_create` |
| `checks` | TEXT NOT NULL DEFAULT `'[]'` | JSON array of shell commands; exit 0 = pass; run from the worktree root | same |
| `evidence` | TEXT NOT NULL DEFAULT `''` | what the report must show, for work no command proves | same |
| `authority` | TEXT NOT NULL DEFAULT `'act'` | `act`, `propose` or `human` | same |
| `review_within` | INTEGER, NULL | minutes for the reviewer; NULL = the policy or setting default | same |
| `rounds_max` | INTEGER NOT NULL DEFAULT 3 | reopen cap | same, and `task_rounds_max_set` |
| `rounds` | INTEGER NOT NULL DEFAULT 0 | reopen count | `task_reopen` only |
| `budget_tokens` | INTEGER, NULL | token budget; NULL = none | `task_contract_set`, `task_create` |
| `parent` | TEXT NOT NULL DEFAULT `''` | the task this one serves: `t12` (same store) or `<project>:t12` (a CTO task in another project, design 8a.3) | same |
| `contract_by` | TEXT NOT NULL DEFAULT `''` | identity that last set any contract field | the store |
| `contract_at` | TEXT NOT NULL DEFAULT `''` | when | the store |
| `reported_sha` | TEXT NOT NULL DEFAULT `''` | commit the worker reported with `done` | `task_review` |
| `reported_at` | TEXT NOT NULL DEFAULT `''` | when it entered `review` the last time | `task_review` |
| `accepted_by` | TEXT NOT NULL DEFAULT `''` | who accepted | `task_accept` |
| `accepted_at` | TEXT NOT NULL DEFAULT `''` | when | `task_accept` |
| `accept_override` | TEXT NOT NULL DEFAULT `''` | the `--override` reason, empty when verify passed | `task_accept` |
| `stop_blocks` | INTEGER NOT NULL DEFAULT 0 | stop gate: blocks in a row for this task | `task_stop_block`, reset by the store |

"The contract" in this file means: `done_when`, `checks`, `evidence`, `authority`, `review_within`,
`rounds_max`, `budget_tokens`, `parent`.

**The worker can never change the contract of its own task.** The store enforces it two ways:

- every contract writer takes the actor and returns **4** when the actor is the task's assignee (or
  the task has no assignee yet and the actor will be it: `task_create` refuses a contract when creator
  equals assignee);
- a trigger (`trg_task_contract_guard`, BEFORE UPDATE of any contract column) aborts the update when
  the new `contract_by` is empty or equals the task's assignee. So even a future writer that forgets the
  check cannot store an assignee's change. A change of assignee to the identity in `contract_by` is not
  refused (a lead may take its own task); the next contract change by that identity is.

Who is a *manager* of a task (team lead, or the CTO for a task it assigned) is a command rule in
`teamctl`, as everywhere in Wolfmux. The store adds only the assignee rule above.

## 4. Status `review` and every allowed change

Statuses: `open`, `in_progress`, `blocked`, `review`, `closed`. The status triggers of schema 2 write a
`status` event for every change, `review` included, and keep `status_since`.

| From | To | Function | Notes |
|---|---|---|---|
| (new) | `open` | `task_create` | |
| `open` | `in_progress` | `task_claim` | as today |
| `open`, `in_progress` | `blocked` | `task_status` | as today |
| `blocked` | `open`, `in_progress` | `task_status` | as today |
| `in_progress` | `open` | `task_status` | as today |
| `in_progress` | `review` | `task_review` | new; only the assignee; sets `reported_sha`, `reported_at` |
| `review` | `in_progress` | `task_reopen` | new; `rounds` + 1; exit 7 at `rounds_max` |
| `review` | `closed` | `task_accept` | new; sets `accepted_*`; `close_reason` = `accepted` |
| any but `closed` | `closed` | `task_close` | as today (lead's close: cancelled or failed work) |
| `closed` | `open` | `task_status` | as today (`teamctl reopen` with `review-gate off`) |
| `closed` | `in_progress` | `task_reopen` | new; with `review-gate on`; `rounds` + 1; same cap |

Refused: `store_task_status` with `review` as the target (exit 2; an unknown status stays exit 1, as
today), and `store_task_status` on a task that is in `review` (exit 5): leaving `review` is
`task_reopen`, `task_accept` or `task_close` only. `task_close` of a task in `review` by its own
assignee (the actor argument) is refused with exit 4: a worker cannot close its way out of review. The
lead's `teamctl close` (another actor) closes it as before. All three are checks in the functions, not
triggers. `task_claim` of a task in `review` claims nothing (as for `closed`).
With `review-gate off` no task ever enters `review`, so nothing here changes for such a team.

Readers that list "open work" today (`store_inbox_json`, the statuses `open,in_progress,blocked`) keep
their lists. A caller that wants review tasks names `review` in the statuses argument of
`store_tasks_json`.

## 5. New tables

### 5.1 `check_run`: done checks and verify results

```
check_run(id INTEGER PRIMARY KEY AUTOINCREMENT,
  task_id INTEGER NOT NULL REFERENCES task(id),
  kind TEXT NOT NULL,          -- 'done' (run by teamctl done) or 'verify' (teamctl verify)
  sha TEXT NOT NULL,           -- the commit the checks ran on
  actor TEXT NOT NULL,         -- who ran it
  at TEXT NOT NULL,
  passed INTEGER NOT NULL,     -- 1 all passed, 0 at least one failed
  results TEXT NOT NULL)       -- JSON array, one object per check (below)
INDEX idx_check_run_task ON check_run(task_id, id)
```

One element of `results`: `{"cmd":"<command>","exit":0,"secs":12,"tail":"<last 40 lines>"}`. `exit` is
124 for a timeout. The caller cuts `tail` to 40 lines; the store refuses a `results` text over 65536
bytes (exit 2). Ids print as `v<n>`.

### 5.2 `ask`: questions (`teamctl ask`)

A question is a normal message (table `msg`, so mail, threads and the inbox work unchanged) plus one
`ask` row.

```
ask(msg_id INTEGER PRIMARY KEY REFERENCES msg(id),
  asker TEXT NOT NULL, recipient TEXT NOT NULL,
  task_id INTEGER REFERENCES task(id),     -- NULL when --task is not given
  tier TEXT NOT NULL DEFAULT 'propose',    -- 'propose' or 'human'
  default_text TEXT NOT NULL DEFAULT '',   -- empty for the human tier
  within_min INTEGER,                      -- NULL for the human tier
  due_at TEXT NOT NULL DEFAULT '',         -- created_at + within_min; '' for the human tier
  state TEXT NOT NULL DEFAULT 'open',      -- 'open', 'answered', 'defaulted', 'withdrawn'
  answer_msg_id INTEGER REFERENCES msg(id),-- the reply that answered it
  answered_by TEXT NOT NULL DEFAULT '',
  answered_at TEXT NOT NULL DEFAULT '',
  defaulted_at TEXT NOT NULL DEFAULT '')   -- set when the default was applied (design 8a.7)
INDEX idx_ask_state_due ON ask(state, due_at)
```

The question id is its message id, `m<n>`. **Answering is a reply:** trigger `trg_ask_answer` (AFTER
INSERT ON msg) marks an `open` ask `answered` when a new message has `reply_to` = the question, its
sender is the ask's recipient, and its recipient is the ask's asker. So `teamctl send <asker> "..." --re m<n>` answers without new code.
`ask_answer` exists for callers that want it explicitly. A question in state `defaulted` that gets a
reply later stays `defaulted`; the reply is a normal message.

### 5.3 `clock`: running clocks

```
clock(id INTEGER PRIMARY KEY AUTOINCREMENT,
  kind TEXT NOT NULL,          -- 'review', 'blocked', 'quiet', 'question', 'handoff'
  ref TEXT NOT NULL,           -- 't<n>' for review, blocked, quiet, handoff; 'm<n>' for question
  owner TEXT NOT NULL,         -- who is reminded at stage 1 (identity, may be '<team>.lead')
  up TEXT NOT NULL DEFAULT '', -- who is told at stage 2 ('' = decided by lib/clock.sh when it fires)
  started_at TEXT NOT NULL,
  stage1_at TEXT NOT NULL,     -- deadline of stage 1 (reminder, or "apply the default" for question)
  stage2_at TEXT NOT NULL DEFAULT '',  -- deadline of stage 2 (escalate); '' = no stage 2
  level INTEGER NOT NULL DEFAULT 0,    -- 0 running, 1 reminded (stage 1 fired), 2 escalated (stage 2 fired)
  fired1_at TEXT NOT NULL DEFAULT '',
  fired2_at TEXT NOT NULL DEFAULT '',
  stopped_at TEXT NOT NULL DEFAULT '',
  stop_why TEXT NOT NULL DEFAULT '')
UNIQUE INDEX idx_clock_open ON clock(kind, ref) WHERE stopped_at=''
INDEX idx_clock_due ON clock(stopped_at, stage1_at)
```

At most one running clock per (kind, ref). A clock fires each stage once: `clock_fire` sets `firedN_at`
and `level` only when that stage has not fired, so two lookers racing fire it once (the loser gets 3).
This replaces the stamp files of the design (5.3); `lib/clock.sh` keeps no stamp files.

**The store stops clocks itself** (trigger `trg_task_clock_stop`, AFTER UPDATE OF status): when a task
leaves `review` its `review` clock stops; leaving `blocked` stops `blocked`; leaving `in_progress` stops
`quiet`; leaving `open` stops `handoff`; entering `closed` stops every clock of that task. `stop_why` is
`status <from>-><to>`. An ask leaving `open` stops its `question` clock (`stop_why` = the new state).
The store never *starts* a clock by itself: `lib/clock.sh` starts them when policy `clocks` is on, so a
team with clocks off never has a row here.

## 6. New meta key, schema version

Table `meta` (one row) gains one column:

| Column | Type, default | Meaning |
|---|---|---|
| `v3_since` | TEXT NOT NULL DEFAULT `''` | when this file was upgraded to version 3; also the probe column |

`schema_version` becomes 3. `measured_since` (schema 2) is unchanged. A store at version 1 goes to 3 in
one transaction (the schema 2 and 3 steps together); a store at 2 goes to 3 in one transaction. The probe
becomes `SELECT v3_since FROM meta WHERE 0`. A process that cannot upgrade (lock held past 1 s) falls
back silently to the form its file has, without the new keys, as on schema 2.

No other configuration lives in `meta`. Policies stay in `lib/policy.sh`; times stay settings.

## 7. Functions

Every function below is called as `store_<name>` (the dispatcher). Ids are `t<n>`, `m<n>`, `v<n>`,
`c<n>`. "Actor" is an identity like `lead`, `store`, `cto.lead`, `human`.

### 7.1 Contract

**`store_task_create <creator> <assignee> <priority> <title> <body> [<contract-json>]`** (existing, one
new optional argument). With the sixth argument the task and its contract are written in the same
transaction. Prints `t<n>`. Exit 2 bad contract; 4 a contract given and creator = assignee (non-empty).

**`store_task_contract_set <id> <actor> <contract-json>`** — sets only the keys present. Prints nothing.
Exit 1, 2 (also for `{}`: no key, nothing to set), 4 (actor is the assignee), 5 (status `review` or
`closed`: reopen first).

`<contract-json>` keys, all optional, and their checks:

| Key | Valid |
|---|---|
| `done_when` | array of 0 to 50 non-empty strings, each at most 2000 bytes |
| `checks` | array of 0 to 50 non-empty strings, each at most 4000 bytes, no NUL |
| `evidence` | string, at most 4000 bytes |
| `authority` | `act`, `propose`, `human` |
| `review_within` | integer 1 to 10080, or null |
| `rounds_max` | integer 1 to 20 |
| `budget_tokens` | integer 1000 to 100000000, or null |
| `parent` | `""`, `t<n>`, or `<project>:t<n>` with project `[A-Za-z0-9._-]{1,64}` |

Any other key, or a value of the wrong type: exit 2. A `parent` in the same store must exist (exit 2)
and may not be the task itself or one of its descendants (exit 2). `rounds` cannot be set here.

**`store_task_rounds_max_set <id> <actor> <n> <reason>`** — raises (or lowers) the cap in any status but
`closed`, for the "raise the cap with a reason" path (design 5.2.6). Reason non-empty. Exit 1, 2, 4, 5.

**`store_task_contract_json <id>`** — `{"done_when":[],"checks":[],"evidence":"","authority":"act",
"review_within":null,"rounds_max":3,"rounds":0,"budget_tokens":null,"parent":"","contract_by":"",
"contract_at":""}`. Exit 1.

**`store_task_children_json <id>`** — tasks whose `parent` is `<id>` in this store, as the
`store_tasks_json` array. Exit 1 bad id or no such task.

### 7.2 Done, review, verify, accept

**`store_task_review <id> <identity> <sha>`** — `in_progress` to `review`. `sha` is 7 to 64 hex
characters (exit 2; 64 for a SHA-256 repository; the same for `check_record`). Identity must be the assignee (exit 4). Exit 5 when not `in_progress`.

**`store_check_record <id> <actor> <kind> <sha> <passed> <results-json>`** — kind `done` or `verify`;
passed `0` or `1`, and it must agree with `results` (1 exactly when every `exit` is 0; exit 2 when not);
`results` is the array of 5.1, 1 to 50 elements. A `verify` by the assignee: exit 4. Prints `v<n>`.

**`store_task_checks_json <id>`** — every `check_run` of the task, newest first (by id):
`[{"id":"v3","kind":"verify","sha":"..","actor":"..","at":"..","passed":true,"results":[...]}]`.

**`store_task_accept <id> <actor> [<override-reason>]`** — `review` to `closed`. Exit 4 actor is the
assignee; 5 not in `review`; 6 when `checks` is not empty, no override is given, and no `verify` run
with `passed`=1 exists for the reported commit. Two shas name the same commit when the shorter is a
prefix of the longer (both are at least 7 characters), so `abcdef0123` matches a verify on the full sha. An override reason is non-empty, at most 2000 bytes.
A task with no checks (evidence only, or no contract) needs no verify (design 5.2.7).

**`store_task_reopen <id> <actor> <why>`** — `review` or `closed` to `in_progress`, `rounds` + 1. Prints
the new `rounds`. Exit 2 empty why; 5 other statuses; 7 when `rounds` >= `rounds_max` (nothing changes).
`reported_sha` is kept (the last report) until the next `task_review`. A reopen clears `accepted_*`,
and from `closed` also `close_reason` and `failed`.

**Cross-project senders (release 5).** `created_by` of a task and `sender` of a message hold any identity
text, so a full address `<project>:<team>.<role>` fits without a new column. The store does not resolve
addresses; the release 5 code does.

**Serialized.** A reply that answers a question (trigger) and `ask_default` are both one write
transaction each and each acts only on an ask in state `open`; whichever commits first wins, the other
finds the ask no longer `open` (the trigger then does nothing; `ask_default` exits 3).

### 7.3 Stop gate

**`store_task_stop_block <id> <identity>`** — adds one to `stop_blocks` when the task is `in_progress`
and assigned to identity. Prints the new count. Exit 4 not the assignee; 5 not `in_progress`.

**`store_task_stop_reset <id>`** — sets `stop_blocks` to 0 (after a tool call that changed files).
The store also resets it on every status change (in the status trigger).

The cap (3) is the caller's rule, not the store's.

### 7.4 Questions

**`store_ask_create <asker> <to> <question> <tier> <default> <within-minutes> [<task-id>]`** — tier
`propose` needs a non-empty default and within 1 to 10080; tier `human` needs default `""` and within
`""` (exit 2 otherwise). Question non-empty, at most 65536 bytes (it is the message body; the subject is
its first line, cut to 120 characters). `<to>` is any recipient `store_msg_create` takes. Writes the
message, the ask row, and (propose tier) nothing else: the question clock is started by `lib/clock.sh`
with `clock_set`. Prints `m<n>`. The message gets `task_id` from `<task-id>`.

**`store_ask_answer <m-id> <identity> <reply-m-id>`** — marks it answered by that reply. Exit 3 not
`open`; 4 identity is not the ask's recipient; 2 the reply does not exist or is not a message from the
ask's recipient to its asker.

**`store_ask_default <m-id>`** — applies the default: only when `state`=`open`, tier `propose`, and
`due_at` has passed. Sets `defaulted`, `defaulted_at`. Prints the default text. Exit 3 otherwise.
Telling both sides is the caller's job (`lib/clock.sh`).

**`store_ask_withdraw <m-id> <identity>`** — asker only (exit 4); exit 3 not `open`.

**`store_asks_json [<state>] [<identity>]`** — asks, oldest first; identity matches asker or recipient.
Element: the `ask` object of section 9 plus `"id":"m<n>"`, `"asker"`, `"recipient"`, `"question"`,
`"created_at"` (the message's), `"task"` (`t<n>` or `""`).

### 7.5 Clocks

**`store_clock_set <kind> <ref> <owner> <stage1-min> [<stage2-min>] [<up>] [<started-at>]`** — kind of
5.3; ref `t<n>` or `m<n>` and it must exist (exit 2; `question` needs an open ask, of either tier: a
human-tier ask gets a reminder clock while its `due_at` stays empty); minutes 1 to 10080 and stage 2
after stage 1. Deadlines are counted from `<started-at>` (ISO UTC, `YYYY-MM-DDTHH:MM:SSZ`, not in the
future; exit 2 otherwise), default now; so a looker that starts late can count from `status_since`, the
Stop time or `ask.due_at`. When a running clock of (kind, ref) exists: prints its id, exit 3, changes
nothing. Else prints `c<n>`. The ref is stored as `t<n>` / `m<n>` with the leading zeros dropped (`t05`
is `t5`), the form the triggers and the unique index compare; `clock_stop` reads it the same way.

**`store_clock_stop <kind> <ref> <why> [<c-id>]`** — stops the running one. With `<c-id>` it stops only
that clock (a scanner then never stops a replacement clock started meanwhile). Exit 3 none running (or
the running one is another id).

**`store_clocks_due_json [<now>]`** — running clocks whose first unfired stage is due: stage 1 when it
has not fired and `stage1_at` <= now; else stage 2 when it has not fired and `stage2_at` <= now.
`[{"id":"c4","kind":"review","ref":"t9","owner":"lead","up":"","stage":1,"due":"..","started_at":".."}]`,
by id. `<now>` (ISO) is for tests; default now.

**`store_clock_dispatch <c-id> <stage> <to> <subject> <body> [<also-to>]`** — the normal way to fire a
stage. One transaction: claims the stage only when the clock is running, that stage has not fired, the
stages before it have fired, and its deadline has passed; writes one message from `wolfmux` to `<to>`
(and one to `<also-to>` when given, same subject and body), linked to the clock's task (`msg.task_id`:
the task of a `t<n>` clock, or the ask's task); writes `clock_fire` and one `clock_fire_sent` per
message. For a `question` clock whose ask is `propose` tier, still `open`, and whose `due_at` has
passed (a clock that fires earlier only reminds), the same transaction
applies the default (as `ask_default`: state `defaulted`, `defaulted_at`, event `ask_default`); a
human-tier ask is only reminded. A message to the human also writes `msg_human`, as `msg_create` does.
Prints the new message ids, one per line, for the caller's normal announce. Exit 2 bad input; 3 stale or
already fired (nothing written). So a crash can neither lose a reminder (fire without a message) nor
send it twice (message without the fire).

**`store_clock_fire <c-id> <stage>`** — stage `1` or `2`. Marks it fired once without a message (exit 3
when it already fired or the clock stopped): for a deliberate skip, and later for remote routing. Stage 2
sets `level` 2, and also `fired1_at` when stage 1 never fired.

**`store_clocks_json [<kind>] [<ref>]`** — running clocks, by id, with every column.

### 7.6 Events

**`store_event_add <kind> <actor> <ref> <detail-json>`** — for the event kinds that the store does not
write itself. Allowed kinds only (exit 2 for any other): `lead_rotated`, `turn_usage`, `task_tokens`,
`budget_over`, `clock_fire_sent`. `detail-json` must be a JSON object with the keys of section 8 (exit 2
when a required key is missing or has the wrong type; extra keys are refused too).

**`store_events_json <kind> [<ref>] [<since-rowid>]`** — events of a kind, by rowid:
`[{"rowid":12,"at":"..","actor":"..","ref":"..","detail":{...}}]` (`detail` parsed when it is JSON,
else a string). Limit 5000 rows; `since-rowid` pages.

### 7.6a Reads for the stop gate (release 4)

**`store_task_msg_since <t-id> <sender> <iso-time>`** — exit 0 when a message from `<sender>` with
`msg.task_id` = that task has `created_at` >= `<iso-time>`; exit 1 when none (or no such task). Exit 2
bad input. Exit **75** when the store could not be read (busy, locked, not upgraded): unlike the other
functions a store error is not 1 here, because the stop gate blocks on 1 and must fail open on 75.
Prints nothing. Read only.

### 7.7 Unchanged functions

All schema 2 functions keep their arguments, output and exit codes. Changed only: `store_task_create`
(optional sixth argument), `store_task_status` (exit 5 on a task in `review`), the item JSON (section 9).

## 8. New event kinds

`actor` is the identity that acted (`''` when the store wrote it from a trigger). `ref` is the item.
`detail` is a JSON object (schema 2's `status` already is; older kinds keep their plain text).

| Kind | Written by | actor | ref | detail |
|---|---|---|---|---|
| `status` (schema 2) | trigger | `''` | `t<n>` | `{"from":"","to":"","assignee":""}` (now also `review`) |
| `contract_set` | `task_contract_set`, `task_create` with a contract | setter | `t<n>` | `{"keys":["checks","done_when"]}` |
| `rounds_max_set` | `task_rounds_max_set` | setter | `t<n>` | `{"from":3,"to":5,"why":""}` |
| `task_review` | `task_review` | assignee | `t<n>` | `{"sha":""}` |
| `check_run` | `check_record` | runner | `t<n>` | `{"id":"v<n>","kind":"done\|verify","sha":"","passed":true,"n":0,"failed":0}` |
| `task_accept` | `task_accept` | accepter | `t<n>` | `{"sha":"","verify":"v<n>\|","override":""}` |
| `task_reopen` | `task_reopen` | reopener | `t<n>` | `{"round":1,"why":""}` |
| `stop_block` | `task_stop_block` | identity | `t<n>` | `{"count":1}` |
| `ask_create` | `ask_create` | asker | `m<n>` | `{"to":"","tier":"propose\|human","task":"t<n>\|","due_at":""}` |
| `ask_answer` | trigger or `ask_answer` | answerer | `m<n>` | `{"reply":"m<n>"}` |
| `ask_default` | `ask_default` | `''` | `m<n>` | `{"default":""}` |
| `ask_withdraw` | `ask_withdraw` | asker | `m<n>` | `{}` |
| `clock_start` | `clock_set` | `''` | `c<n>` | `{"kind":"","ref":"","owner":"","stage1_at":"","stage2_at":""}` |
| `clock_fire` | `clock_fire`, `clock_dispatch` | `''` | `c<n>` | `{"kind":"","ref":"","stage":1}` |
| `clock_stop` | `clock_stop`, triggers | `''` | `c<n>` | `{"kind":"","ref":"","why":""}` |
| `lead_rotated` | `event_add` (release 1b) | the lead | `lead` | `{"team":"","tokens":0,"from":"<id>","to":"<id>","result":"ok\|failed","why":""}` |
| `turn_usage` | `event_add` (release 1b) | identity | `''` or `t<n>` | `{"role":"lead\|worker","model":"<id>","calls":0,"input":0,"output":0,"cache_read":0,"cache_write":0}` |
| `task_tokens` | `event_add` (today `lib/tokens.sh`) | assignee | `t<n>` | the object `lib/tokens.sh` writes today |
| `budget_over` | `event_add` (release 2) | assignee | `t<n>` | `{"tokens":0,"budget":0}` |
| `clock_fire_sent` | `clock_dispatch`, or `event_add` (release 3) | `''` | `c<n>` | `{"stage":1,"to":"","msg":"m<n>"}` |

Number fields are JSON numbers, booleans are JSON booleans. In `turn_usage` and `lead_rotated` every key
is required. `why` may be `""`.

## 9. JSON keys an item gains

On a version 3 store every task item (`store_item_json`, `store_tasks_json`, `store_inbox_json`) gains:

```
"done_when":[], "checks":[], "evidence":"", "authority":"act", "review_within":null,
"rounds_max":3, "rounds":0, "budget_tokens":null, "parent":"",
"reported_sha":"", "reported_at":"", "accepted_by":"", "accepted_at":"", "accept_override":"",
"stop_blocks":0, "last_verify":null
```

`last_verify` is the newest `verify` run of the task (by id), or null:
`{"id":"v3","sha":"","passed":true,"at":"","actor":""}`.

Every message item gains `"ask":null`, or for a question:

```
"ask":{"tier":"propose","task":"t9","default":"","within":30,"due_at":"","state":"open",
       "answer":"m14","answered_by":"","answered_at":"","defaulted_at":""}
```

(`within` is null and `due_at` `""` for the human tier; `answer` is `""` until answered.)

Schema 2 keys (`status_since`, `task_id`) stay. A process that fell back to an older form prints the keys
of that form only.

## 10. Tests the store build adds (step 2)

Test first, in `tests/store.sh`: 1 to 3 and 2 to 3 upgrades on copies of a v1 store (schema of
commit 2930f20) and a v2 store (schema of 8f0cfd4), equal row counts and identical dumps of the old
columns; two processes upgrading at once; a v3 store gets no write from the upgrade path and no extra
sqlite3 run per call; every status change of section 4, allowed and refused; the contract guard (function
and trigger); every validation row of 7.1 to 7.6; each clock stage fires once with two racing callers;
the clock and ask triggers; every event of section 8 with its detail keys; the item keys of section 9.
Then `store`, `native-callsites`, `dashboard`, `inbox`, `recall`, `ledger`, `commands`, `metrics`,
`tokens`.
