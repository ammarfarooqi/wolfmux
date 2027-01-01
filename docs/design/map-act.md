# One signed act for every write from the Map

Status: contract, 2027-01-01 (t1151). Rules: W1 to W13 (t1134) and C1 to C10 (t1125). Everything is **off** until mapsec
has reviewed the code. Nobody else builds a verb pair, a signature check or a native sheet.

```
page  --mapAct-->  Mac app  --ask, JSON on stdin-->  teamctl     reads the state, writes the text
                   native sheet shows the text, the finger signs it
                   Mac app  --answer, signature on stdin-->  teamctl     checks, locks, reads again, checks again, acts
page  <--one word--
```

The Python server takes no part. In a plain browser there is no button that acts.

## Closed list

The list is one table, `ACTIONS` in `config/wolfmux/map/mapact.py`. An action that is not there does not exist; one that is
there and not on is refused. Only the owner of this file adds or switches on a row.

| action | feature | tighter limit | may use the open unlock later |
|---|---|---|---|
| `agent-restart` | monitor | 1 in 10 s | yes |
| `agent-stop-after-turn`, `agent-stop-cancel` | focus | | yes |
| `agent-hire` | hire | 1 in 10 s, 10 in an hour | yes |
| `task-reassign`, `task-reopen`, `task-close` | boards | | yes |
| `breaker-reset` | breaker | | yes |
| `schedule-save`, `schedule-pause`, `schedule-resume`, `schedule-delete`, `schedule-run` | triggers | | yes |
| `capture-send` | capture | | yes |

For all together: 1 act in 3 s and 30 in 10 minutes for one project. In 1.34.0, each action list asks for its own Touch ID confirmation.
Model change and breaker settings are not here: they use `teamctl setting touch`. Founding, ending and deleting a team are
not here: they keep `teamctl map team` and their own purposes, and share the core, the sheet and the page's channel.

## What a feature supplies

One file, `config/wolfmux/lib/map-act-<feature>.sh`, loaded by `map-act.sh` itself. Do not touch `bin/teamctl`. For each action two
functions, and a third one, `_came`, for every act that can change something before it ends. All with `-` as `_` (`task-close` gives `map_act_task_close_ask`). The project and the team are loaded before both (`ROOT`,
`TEAM`, `STATE_DIR`, `SESSION`).

**`map_act_<action>_ask <wish>`** reads, changes nothing, and prints one JSON object:

```json
{"state": {"...": "everything it depends on and everything that will be used"},
 "text": "what the person reads, all of it, line breaks allowed",
 "typed": ["each text the person typed or an agent wrote, title and reason included"],
 "alone": false,
 "until": 1798800000}
```

- `wish` is the `wish` object of the page. Believe none of it: check each field and refuse unknown ones.
- A refusal: one plain sentence on stderr and exit code 64.
- `state` holds facts and no clock reading or age: **the same function runs again under the team's lock just before the act, and
  `state` must come out equal**, or nothing is done and the person is told to look again. So you write no second check. Put in what
  your rules name: process id and start, conversation id, status, assignee, last change, SHA-256 of a picture, and so on.
- `text` starts with who and what. Put text written by agents or typed by the person last, under a line that says whose it is.
- **Every text of `typed` must stand in `text`, and so must `state.message` if there is one**, or the core refuses the question. Only
  white space may differ, so you may indent and wrap. Put into `typed` what you will use, not a changed form of it.
- `alone`: true asks for a finger of its own. The core also sets it by the shared word rule over `typed`, `state.message` and every text of the
  wish, whatever its name; you cannot lower it.
- `_ask` does not stop at a failed step by itself (bash switches `set -e` off where the result is tested): check each one.
- The core refuses an act that may start a program while no tmux server of Wolfmux runs, when it is asked and again right before the
  act. macOS would count a first server started by the app, and every agent in it, as the app. Only a row with `starts=False` in
  `map/mapact.py` is free of it. `map_act_server` is the check, for `teamctl map team` too.
- Git of an act runs below the tmux server (`lib/map-git.sh`), since git starts hooks and filters that every agent can write, and below
  the app they would have its macOS rights. It happens by itself: use `gitr`, `git_in` or `"$GIT_BIN"`, never `git`. Such a git reads
  nothing from stdin, is stopped after 300 seconds (124), and fails without a server (125): no answer is not an empty answer. Do not
  start a second `teamctl` or another program that runs git: it would be below the app again.
- `until`: only for a signature that must hold after the press (see below). Otherwise leave it out. It is not compared.

**`map_act_<action>_do <wish> <state> <request id>`** does the act. All three come from the signed body. It runs under the team's
lock, which is taken already: call inner functions, not `cmd_...`. What it prints is the reason or the result for the person.
The lock cannot be taken twice. If an inner function takes it itself (spawn, restart), call `lock_release` right before it, and inside
that lock, before the first change, `map_act_same`: it runs your `_ask` again and fails when `state` is no longer the signed one.

`_do` runs with `set -e` in a shell of its own: the first failed step ends it.

**`map_act_<action>_came <wish> <state> <request id>`** looks at what is there now and prints exactly one word. It only reads. It runs
after `_do`, however that ended, with the same three arguments and nothing on stdin.

| printed, with exit code 0 | the act is |
|---|---|
| `done` | `done` |
| `partly` | `partly` |
| `nothing` | `failed`: nothing of it is there |
| anything else, or another exit code | `unknown` |

Its word counts, not the exit code of `_do`. Look for what this request made (a row with its request id, the new process, the closed
task), not for a sign that `_do` came to its end. If you cannot tell, leave with 1. It may run without the team's lock, when `_do`
gave the lock back.

Without a `_came` only the exit code of `_do` is left: 0 is `done`, 3 is `partly`, and **every other one is `unknown`**, never `failed`.
The next question for that team then starts with "What came of the last request for this team is not known."

**Helpers that exit.** Some inner functions call `die`, which ends the whole shell of `_do`. `helper || { undo; return 1; }` then never
comes to `undo`. Put the helper in a shell of its own: `(helper ...) || { undo; return 1; }`. Variables that it sets are lost there.
Found by reading, not complete:

- the record: `reg_set` (it stays locked, or there is no such agent), `lock_acquire`, `policy_set`
- agents: `agent_set_model`, `model_apply`, `agent_route_model`, `require_session`, `require_pin`, `_rotate_switch`
- work folders: `wt_create`, `wt_require_commit`, `wt_require_branch_name`
- store and mail: `store_backend_ready`, `store_native_ensure`, `_mail_send_target`, `map_act_message`
- each `require_...`, and each `cmd_...`

Do not put `lock_acquire` in a shell of its own: the lock is given back when that shell ends. `lock_acquire` and `agent_adopt_live` set their own
`EXIT` trap, and so replace one of yours: do not clean up by such a trap.

Free text goes on by stdin or a private file, never as part of a command. Never print typed text: the output goes into the log.

`map_act_message <role> <subject>`, text on stdin, writes one message of the human to a role of the signed team, tells the role and
prints the message id. It works inside `_do` only. `<subject>` is a fixed text of yours: it is part of a command, the text is not.
It sends only a signed text, character by character: one of `typed`, or `state.message`. For a message with words of your own around
the typed ones, put the whole message into `state.message` and show it in `text`. Anything else is refused and nothing is sent.

`map_act_messages <request id>` is its receipt, for your `_came`: the ids of the messages stored for that request, one in each line.
Nothing with exit code 0: there is none. Another exit code: it could not be read, so leave with 1. The request id is kept with the
message's entry in the store, not in its text. It says that the message is stored, not that the role has read it.

## Commands

Only the app calls them. An agent is refused, as a guard against mistakes; the proof is the signature alone.

`teamctl map act ask <action>` with the wish on stdin:

```json
{"project": "the Map's project id, never a path", "team": "garden", "wish": {"task": "t12", "reason": "Done by hand."}}
```

prints the same shape as `teamctl map team ask`, so one sheet reads both:

```json
{"v": 1, "id": "request id", "act": "task-close", "data": "...", "number": "64 hex", "ends": 1798790520,
 "body": "{...}", "key": "...", "alone": true, "tick": []}
```

`body` is the signed form, as text: `{"v", "act", "root", "team", "values": {"wish", "state", "until"}, "alone", "text"}`. The sheet
shows `body.text`. A question lives 120 seconds, works for one try, and a new one ends the one before.

`teamctl map act answer <request id>` with the signature on stdin. Exit 0 done; 1 begun, but partly, failed or unknown (reason on stdout);
64 or 77 refused, nothing changed (reason on stderr).

`teamctl map act state <request id>` prints `{"state", "why"}`: `done`, `partly`, `failed`, `running`, `unknown`, `open`, `none`.
Nothing is ever sent again by itself. The same request id never acts twice.
A request id is 32 characters of 0-9 and a-f, so no command takes it for an option.

`teamctl map act on` prints the actions that are switched on, as a JSON list.

Signed bytes: the line `wolfmux map: do this one act as the human`, then the same lines as `teamact.message`. The act's name is in
the body, so its digest covers it.

Log: `map/touch/acts.jsonl` in the data folder, outside every team's folder. One line before the act and one after. Of every text
in `wish` only the SHA-256 and the length. In `state` the same for each text longer than 64 characters and each `typed` one; a
shorter text that only contains typed words stays readable there, so keep such a one out of `state`.

## A signature that holds after the press

For the stop hook (focus) and the runs of a schedule (triggers). A stored file proves nothing by itself; the signature in it does.

1. Your `_ask` gives `until`, in seconds since 1970: at most 2 hours ahead for focus, 90 days for triggers. It is signed.
   Say it in `text` too.
2. In your `_do`, `map_act_proof` prints the proof: one line of JSON with the signed body, number, end, key and signature.
   Store it as it is, in a private file (0600) of your own.
3. Later, `map_act_standing <action>` with that line on stdin. It changes nothing. Exit 0 prints
   `{"id", "act", "root", "team", "values", "until", "ends"}`. Any other exit code: do nothing and say why (stderr).
   `ends` is the signed end of the question: the finger came at most 120 seconds before it. The exact time of the finger is not signed.

A Python program imports `mapact` instead: `standing(data, proof, act, now)` is the same check, and
`being_done(data, proof, act, now)` gives `{"id", "code", "body"}` of exactly the act whose `_do` is running now. Both raise
`touch.Refused`, and refuse an act that is switched off: a kept signature stops with its switch.

A hook, or a process it started, loads `lib/map-act.sh` alone: the file only defines functions, and `map_act_standing` needs no
more than `WOLFMUX_HOME` and `WOLFMUX_DATA`. It asks for no person and refuses no agent, because it only reads.

It checks: the signature against the key that is set up **now**; the action; that the act was begun with this request id and is
`done`, `partly` or still `running`; and that `until` is not over. After `failed` or `unknown` it is refused, so an act that is kept
needs a `_came`: without one, a failed step is `unknown`. The 120 seconds are for the first use only. It does **not** know whether you used it, whether it was taken back,
or whether the process, conversation or receiver is still the same. You compare those with `values.state`, each time:

- **focus**: process id and its start, conversation id, role. Used once: remove the file before the stop. Taking it back is the signed
  act `agent-stop-cancel`, whose `state` names the request id of the stop; its `_do` removes the file, and its own proof is kept so that
  a stop put back afterwards is refused.
- **triggers**: receiver (project, team with its `team_id` or `created_at`, role), planned time, the word rule again
  (`map_act_risky`, text on stdin, exit 0 = risky). Deleted ids are refused. A new key ends all schedules.

What cannot be noticed: a program of the same account that deletes the file, or removes both the file and its trace.

## The page

`config/wolfmux/map/web/ui/act.mjs`:

- `canAct(act)`: false in a plain browser, and false while the action is off. Draw no button then.
- `act({act, project, team, wish})`: a promise of one word. The page never gets the text, a path, a signature or the reason.

| word | meaning |
|---|---|
| `done` `partly` `failed` | what came of it, as `_came` read it |
| `running` `unknown` | begun, not finished or not known; the app shows it, nothing is repeated |
| `refused` | teamctl refused, and the sheet says why; or no press came before it, and there is no sheet |
| `cancelled` | the person closed the sheet |
| `busy` | another sheet is open |
| `off` | not in the Mac app, not switched on, or Touch ID is not set up |

Show the new state from your normal source, not from the word.

The app's channel is the script message `mapAct` with exactly `{act, project, team, wish}`. For teams: `act` is `team-found` or
`team-end`, and `wish` is `{purpose, model}` or `{}`; `delete` follows with its own sheet state. `project` may be `null` for
`team-found` only: the app then opens its own folder window and hands the chosen folder to teamctl. A `folder`, or any other
key, from the page is refused. The two acts on a team have one switch in the app, `ActAsk.teamsAreOn`, false until the review. The sheet
opens only right after the person pressed something in the map, and each press counts once: call `act()` straight from the press. Without
one the word is `refused` and nothing is shown. A request never covers or changes a sheet that is open.

## The sheet

One native sheet for acts and for teams. It shows `body.text` in full, the short code of the signed bytes, and one tick per entry of
`tick`, off at first. Each tick or untick is a new question with the ticked roles as `people` (for team end), and with that a new
code. The button is off until the end of the text was on screen and every tick is set. It signs through a function that takes the question
and returns a signature after Touch ID confirmation.

- The button also waits 1.5 seconds after each new question, and it has no key of its own.
- With less than 45 seconds left the app asks again first. The same body goes on to the finger; a changed one must be read again.
- A missed or cancelled touch sends nothing: the question stays, and the button works again.
- While the act runs the sheet cannot be closed. The signature is handed in once. After an exit code other than 0 and 77 the
  app reads `state`, so the word comes from the record and not from a guess.
- The page gets its word when something came of it, or when the sheet is closed. The sheet stays open with what teamctl said.
