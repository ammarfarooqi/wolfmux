# ADR-0043: One mail delivery model

**Date**: 2026-12-06
**Status**: accepted in part (steps 1 and 3 of 4 built; step 2 waits for the lead)
**Deciders**: the lead (design t72, review and build order t79)

## Context

Four faults have one root: who gets a notice, in which project and session, and when, was
decided in several places that did not agree.

- #103: mail sent across projects (the CTO team, `--project`, `-C`) was stored in the right
  project, but its notice was filed in the sender's. `mail_quiet_route` found the project again
  from `$PWD`, and `_cto_announce` hid the failure with `|| true`.
- #94: the lead's waiter was armed on Stop and SessionStart only. After Esc no Stop runs, so an
  interrupted lead never woke again.
- #104: a lead a human is attached to was never woken; its mail waited for the human's next
  prompt.
- #105: mail from outside a team had nowhere to go but the lead.

The build is done in four steps, in this order. Each step adds its section below.

## Decision

### Step 1 (#103): the recipient's project is passed in, never found again

1. `mail_quiet_route <role> [<root>]` takes the recipient's project root. `mail_announce` passes
   the root loaded now (`$ROOT`): after `cto_enter` that is the recipient's project, not the
   folder the sender stands in. Only `cmd_deliver` (the hook that runs inside an agent's own
   folder) still finds the project from where it runs. `teamctl nudge --quiet` (`cmd_nudge`) is
   the second such place, for the same reason: it is its own `teamctl` process, started from a
   folder with no project loaded and nobody to hand it a root, so the folder (or a global
   `--project`/`-C`, which `resolve_root` reads) is the only answer it has. Nothing in Wolfmux
   calls it any more (`hooks/beads-nudge` runs `_deliver`); it stays for older hooks and scripts.
   It never runs after a `cto_enter`, where the folder would be the wrong project.
2. A bare store identity (`lead`, `wake`) is a role of the **default team** of the recipient's
   project. The sender's `WOLFMUX_TEAM_ARG` (its `--team`) no longer decides it: that word
   names a team of the sender's project, not the recipient's.
3. `WOLFMUX_ROOT` is never exported by the CTO path. A caller's own value is what it gets back
   after `cto_leave`.
4. A send that **stored** its message but could not file the notice says so on stderr
   (`teamctl: <project>:<id> is stored, but no notice was filed for <recipient> (<why>); it reads
   it with teamctl mail`), logs the event `mail-notice-failed`, and exits **0**. The clock does
   the same (`_clock_announce`, event `mail-notice-failed`, actor `wolfmux`). A failure exit
   would make the clock unmark its dedupe key and store the escalation a second time.
   Review m261 widened this to every way a notice can be lost after the store write: a notice
   the inbox cannot write (`inbox_add` returns 1 on a failed folder or append, `_nudge_one`
   returns 5 and types nothing, `_mail_deliver_to` keeps the reason in `MAIL_DELIVER_ERR`); a
   stored message that cannot be read back (`store_item_json` fails); the escalation route
   (`cto_escalate`, whose subshell now hands the reason out on a second line). Each is said once
   by `mail_notice_report`, and the event is logged in the **sender's** team: the clock puts its
   own team back after `mail_announce` switched to the recipient's, before it logs. A Beads
   hook (`cmd_deliver`) has no sender, so it logs in the recipient's team.
5. "The team is not running" is not an error: the agent reads its mail when it starts. Only a
   recipient that names no team on record in that project is reported.

`cto-registry.sh` (`_cto_request_msg`) already runs in the loaded home project and writes to
the human, who gets no pane notice; it needed no change.

### Step 2 (#94): armed at the prompt, held until a turn-end marker

The quiet-time rule of the design did not hold: a long tool call or a long answer writes
nothing to the transcript ("Measurements" below). The lead chose end-of-turn markers instead
("go: markers", 2026-12-06).

1. A lead (and a front door, step 4) gets a fourth waiter: `_inbox-wake prompt`, on
   UserPromptSubmit, `asyncRewake: true`. Its token starts with `p`; a Stop or SessionStart
   waiter's with `w`, so the record says who armed it.
2. When it arms, it notes the size of the transcript (`transcript_path` from the hook input).
   Only rows written after that point count.
3. It holds while no turn-end marker is there, however long a tool call, a think or an answer
   takes. While it holds it takes nothing from the inbox (review change 9): a lead killed or
   rotated mid-turn gets every notice again from its next conversation.
4. A `turn_duration` row: the turn ended normally. The waiter quits without taking anything
   (event `inbox-wake-turn-ended`); the Stop waiter, armed at that turn end, hands the notices
   over once.
5. An interrupt row (`[Request interrupted by user]`, or `... for tool use]`): the human pressed
   Esc. The Esc counts as a fresh key: the waiter waits `WOLFMUX_WAKE_KEY_QUIET` (30 s) from the
   moment it saw the row, under every value of `lead-wake` (review change 8). Then it is an idle
   lead's waiter like any other.
6. **A turn that ends on an API error (review round 2 point 7).** Claude Code writes an
   assistant row with `isApiErrorMessage: true`, no `turn_duration`, and runs StopFailure, not
   Stop ("Measurements" below). So no Stop waiter is armed, and before this the prompt waiter
   held until the next prompt or the end of its 7-day life. Now the waiter reads that row as
   `failed`, logs `inbox-wake-turn-failed`, and becomes the idle waiter. No waiter is armed on StopFailure, because Claude
   Code ignores that hook's exit code, so it could not wake anyone, and it also runs for a
   subagent's error. Retries and model fallback write no error row ("Measurements"). A
   subagent's rows (`isSidechain`) never mark the main turn.

   **After a failed turn (review round 3 item 2).** A wake turn fires UserPromptSubmit like a
   typed prompt ("Measurements"), so a prompt waiter is armed inside every wake turn, and a wake
   turn that fails ends the same way. Decided:
   - A notice handed over (by a wake, or by `_inbox-prompt` where the prompt waiter is armed)
     counts as delivered only when a turn after it ended well. It is recorded in
     `inbox/.wake-sent.<role>` before it is handed over.
   - A good end clears that record and the failure count: a `turn_duration` row or an Esc row
     seen by the prompt waiter, or a Stop (Claude Code runs Stop only for a turn that ended well).
   - A failed turn puts the recorded notices back as undelivered, adds one to
     `inbox/.wake-fail.<role>`, and the waiter does NOT hand over at the look that saw the error.
     It stays armed and waits a back-off of `WOLFMUX_WAKE_FAIL_BACKOFF` (60 s) × 2^(n-1) for the
     n-th failed turn in a row, at most 1800 s: 60, 120, 240 … 1800. Then it hands over under the
     usual gates. The back-off holds the hand-over only: the lead's stall and clock looks go
     on during it, so stall reports and clock escalations still come. A rate limit or a 400 that repeats so costs one short turn per back-off, not a
     loop, and nothing is left without a waiter.
   - A fresh conversation (SessionStart: restart, rotation, a killed lead) hands over again what
     was recorded and never ended well, and resets the count.
   - A notice may so reach the agent twice (the failed turn's prompt stays in the conversation).
     That is the chosen side: twice is better than marked read and never seen.
7. A transcript it cannot read (no path, unreadable, shorter than its offset, or rows of no kind
   it knows): it holds, logs `inbox-wake-format` once, and never wakes for a notice. Its life ends
   with the usual "nothing to do" re-arm.
8. **One reader of the format.** `CC_ROW_JQ` (lib/common.sh) defines the jq function `cc_row`,
   which names a row: ended, interrupt, answer, error, user, command, meta, other.
   `models_turn_idle`, `stall_of` and the waiter map those names; none of them reads Claude
   Code's fields itself. Their old behaviour is unchanged (an interrupt row is "running" to
   `models_turn_idle` and a user row to `stall_of`, as before).
9. **The race at the prompt (review change 1).** Hooks of one event run in parallel. An agent
   whose settings carry the prompt waiter no longer has `_inbox-prompt` write `busy`: the prompt
   waiter's own token ends the Stop waiter. `tests/wake.sh` runs both orders.

### Step 3 (#104): `lead-wake on`, a key gate instead of a focus gate

1. `lead-wake` takes a third value, `on`. The default stays `unwatched`; the owner decides the
   default. Only the human sets it, as before (`require_operator`).
2. Under `on` the waiter holds a notice only while an attached client that shows the lead's pane
   saw a key in the last `WOLFMUX_WAKE_KEY_QUIET` seconds (30), focused or not
   (`inbox_keys_recent`). An unreadable client list counts as a key. An Esc is a key to tmux, so
   a lead the human just stopped is not woken for 30 s (review change 8, for the attached case).
3. Nothing is typed under any value. The Stop hook of a Claude lead stays silent while a human
   is attached. The wake prints its one line and the lead's turn.
4. **How `on` changes ADR-0031 decision 1.** ADR-0031 says a pane is "in use" when a client
   shows it AND its terminal has focus or saw a key within 120 s, and a lead in use is never
   woken. Under `on`, focus no longer counts, and the key window is 30 s instead of 120 s, for
   the wake only. Typing into panes (ADR-0028/0029, `human-pane-typing`) still uses decision 1
   unchanged.
5. **A Codex lead is not fixed.** Codex CLI 0.174.0 (installed here) has hooks now:
   `codex-rs/protocol/src/hooks.rs` lists `SessionStart`, `UserPromptSubmit`, `Stop`,
   `Interrupt` and others, and a command hook may set `async` ("run in the background without
   blocking"). A Stop hook that blocks continues the turn it ends (`core/src/session/turn.rs`).
   No hook starts a turn in an idle session. Only the SDK's `ExternalMessage` does ("It starts
   a turn when the thread is idle", `sdk/python/docs/api-reference.md`), and Wolfmux runs the
   TUI, not the SDK. Wolfmux installs no hooks for a Codex agent either. `teamctl status` says
   under a Codex lead with held notices: "no Codex hook can start a turn while the lead is idle
   (Wolfmux installs none for Codex), so nothing wakes it".

### Step 4 (#105): a team's front door, `policy mail-front <role>|off`

1. A team may name one teammate its front door. Only the human sets it (`require_operator`, as
   `lead-wake`). At set time the value must be a plain role of that team, not `lead`, on
   record. The default is `off`: nothing changes for a team that does not set it.
2. `mail_address` (lib/mail.sh) decides the recipient once, at send time, for **messages only**.
   Task assignments keep their assignee (`cto_task_remote` is unchanged). A message goes to the
   front door when all of these hold:
   - it is addressed to that team's lead;
   - the sender is outside that team and is not the human (wolfmux's own clock mail counts as
     outside);
   - it is not a reply (`--re`) to a message that lead itself sent to this sender, or to the
     sender's team's front door (review round 3 item 5: a message the lead sent to someone else
     does not count). Both names are compared in one form, `identity_norm` (round 3 item 1:
     `p1:default.lead` in the CTO home is the bare `lead` in its project);
   - the front door is valid, on record and its pane is running.
3. The policy is read from the **recipient** team's record (`team_paths` + `meta_get`), never the
   caller's (`policy_get` reads the loaded team).
4. **Fallback.** A front door not on record or not running: the lead gets the message, and the
   recipient team logs the event `mail-front-fallback` with the reason. `teamctl status` shows
   notices a stopped front door still holds, under its row: "the front door is not running:
   they wait for it, and new mail from other teams goes to the lead".
5. **No bounce.** The front door's address is never resolved again. Only mail for a `lead` is
   redirected, so a message between two front doors stays where it is sent.
6. **The lead's delivery treatment.** The front door's settings get the wake waiter on Stop and
   SessionStart (`write_agent_settings`, at its spawn or restart). From then on
   (`inbox_wake_role`): its own waiter wakes it, its Stop hook is silent while a client is
   attached, and nothing is typed into its pane while a client is attached (ADR-0031). The
   stall and clock looks stay in the lead's waiter only. A role named front door while it
   runs keeps the worker's path until its restart, so it is never left deaf; `policy
   mail-front` says so when it is set.
7. **The clock names the blocker.** The clock's reminder and escalation for a blocked task now
   carry `Why:` (the task's last note, which `teamctl blocked` writes) and `Blocked by:` (each
   unclosed blocker's id and title).
8. **The sender's real team, not the shape of its name** (review round 2 point 1). A sender in
   another project is outside every team here: `cto_send_remote` says so (`mail_address ... -`).
   The CTO lead signs its mail into a project as plain `cto`, which by its shape is a member of
   team `default`; read that way, its mail to `<project>:default.lead` counted as inside mail.
   A sender of this project is still read the way the project names its agents (a bare role is
   team `default`), which is true for them.
9. **The clocks' own mail takes the front door** (review round 2 point 2). The clock stores its
   messages itself (`store_clock_dispatch`), not through `teamctl send`, so `clock_dispatch`
   passes a task clock's recipient through `mail_front_identity` first. The escalation up to the
   CTO (`cto_escalate`) gives mail for `cto.lead` to the CTO team's front door the same way. A
   question's clock is left alone: its asked side already is the front door (point 10), and its
   asker is told about its own question.
10. **`teamctl ask` reaches the front door** (the lead's decision, review round 2 point 3). A
    question from another team for the lead is stored for the front door. Its clock follows it
    (the clock's owner is the question's recipient), and the front door's reply answers it: the
    store's `trg_ask_answer` takes the recipient's reply to the asker. That team's lead may
    answer it too (the lead's decision, m315): the lead decides, and if its direct reply left
    the question open, the clocks would remind and escalate about a question already answered.
    `cmd_ask` records the event `ask_front` (the lead's identity) when it hands a question asked
    of a lead to the front door; after a reply is stored, `ask_lead_answer` answers the question
    when the replier is the lead that event names (`store_ask_lead_answer`). Nobody else of the
    team may answer, and a question put to the front door by name has no such event, so its lead
    does not answer that one. The front door takes other teams' questions, answers what is
    routine, and brings the lead the decisions.
11. **A reply to a lead's own message, across projects** (review round 2 point 5). The message
    replied to lives in the replier's store, so `--re` cannot thread there and `mail_address`
    had nothing to read. `_cto_re` now reads who wrote it in the caller's store, and
    `cto_send_remote` maps that name into the recipient's naming (`cto` is `cto.lead`;
    `<project>:<id>` written into the CTO home is `<id>` in that project). It keeps that name
    only when the message was sent to the replier or its team's front door (`mail_re_for_me`).

### Measurements (Claude Code 2.1.337, this Mac, 2026-12-06)

Command: `python3 /tmp/wk/live/drive2.py <idle|midturn|gen|escgen> <tag>`. It runs
`claude --model haiku --settings <file>` in a pty. The settings carry one UserPromptSubmit hook,
`asyncRewake: true`, that sleeps N s and exits 2 with a line. It samples the session
transcript's age every 2 s.

| Question | Runs | Seen | Holds? |
|---|---|---|---|
| UserPromptSubmit accepts `asyncRewake` | i1, i2, i3 (+ the t72 run) | exit 2 at +25 s, 13 s after the turn ended: the idle session woke and answered, 3 of 3 | yes |
| a mid-turn exit 2 is queued, not lost | m3 | exit 2 at +10 s of a 45 s tool call: delivered when the tool ended, answered 2 s later | yes |
| a half-typed draft survives a wake | i1, i2, i3 | `DRAFTXYZ` typed without Enter 10 s before the wake: still on the input line after it, 3 of 3 | yes |
| transcript age tracks a long tool call | m3 | nothing written for the whole 45 s call (age 2 … 34.9 s) | **no** |
| transcript age tracks a long answer | g1, e1 | nothing written for 16 s (g1) and 8 s (e1) while the answer streamed | **no** |

Notes: runs m1 and m2 tested nothing, because this version's Bash tool refuses a bare
`sleep 45`. A normal turn ends with a `system` / `turn_duration` line. An Esc writes a user line
`[Request interrupted by user]` (or `... for tool use]`) at once, and no `turn_duration`.

Docs (code.claude.com/docs/en/hooks, read 2026-12-06): "`asyncRewake` … If `true`, runs in the
background and wakes Claude on exit code 2"; "an `asyncRewake` hook that exits with code 2 wakes
Claude immediately even when the session is idle"; "When an event fires, its matching hooks run
in parallel." The docs do not list which events accept `asyncRewake`, and say nothing about a
mid-turn exit 2 or the input line.

**A turn that ends on an API error (review round 2 point 7).** Command: a local stub
(`python3 -I srv.py 47911`) that answers every request with HTTP 400 `invalid_request_error`,
then `ANTHROPIC_BASE_URL=http://127.0.0.1:47911 ANTHROPIC_API_KEY=<dummy> claude -p --settings
<file> "say hi"`, the settings holding one Stop and one StopFailure hook that each save their
input. Seen: `API Error: 400 …` after 5 s, exit 1. StopFailure ran (`"error":"unknown"`,
`last_assistant_message` the error text); Stop did not. The transcript got an `assistant` row
with `isApiErrorMessage: true` and no `turn_duration` row. Docs (code.claude.com/docs/en/hooks,
read 2026-12-06): StopFailure "runs instead of Stop when the turn ends due to an API error.
Claude Code ignores the hook's output and exit code, apart from `terminalSequence`." One run, in
print mode; the interactive session was not forced into an API error.

**Retried errors and model fallback (review round 3 item 4).** Same set-up, stub `srv2.py`
answering the first N `/v1/messages` requests with a status, then a streamed `hello`:
- 529, 429 (`retry-after: 1`) and 500, each twice and then 200: three requests, answer `hello`,
  exit 0, Stop ran. Each retry wrote a `system` row with `subtype: api_error`, never an
  `assistant` row with `isApiErrorMessage`. cc_row names such rows `other`, so they do not end
  the waiter's hold.
- `--model opus --fallback-model haiku`, every opus request 529: three opus requests, then one
  haiku request answered. Rows: two `api_error`, one `system` / `model_fallback`, the answer.
  No error row.
- 529 on every request (`CLAUDE_CODE_MAX_RETRIES=2`): three requests, then ONE `assistant` row
  with `isApiErrorMessage: true` (`error: server_error`, "Repeated 529 Overloaded errors"), at
  the end of the turn, and StopFailure. So the error row is written once, when the turn is over.

**A subagent's API error (review round 3 item 3).** The stub answered the main request with an
Agent tool call (prompt `SUBPROBE say hi`), every subagent request with 400, the rest with
`hello`. The subagent's error row (`isApiErrorMessage: true`, `isSidechain: true`) went to its
own file, `<session>/subagents/agent-<id>.jsonl`, not the main transcript. The main transcript
had no error row and the turn ended normally. StopFailure ran for the subagent too, with
`agent_id` and `agent_type` set, and Stop ran for the main turn. inbox_turn_mark drops rows
with `isSidechain` anyway, as stall_of does.

**A wake turn that itself fails (review round 3 item 2).** An interactive Claude Code 2.1.337 in
a pty (`drive3.py`), the settings holding the real waiter shape (Stop `asyncRewake` hook that
exits 2 with a body holding the marker `WAKEPROBE`) and a logging hook on every event. Stub
`srv2.py` answered every request whose body held `WAKEPROBE` with 400, every other with `hello`.
First turn `say hi`: answered, Stop ran, the async hook exited 2. Then the wake turn: Claude Code
ran UserPromptSubmit with the hook's text as its prompt (a task-notification), the request held
`WAKEPROBE` and got 400, and the transcript got one `isApiErrorMessage` row, no `turn_duration`;
StopFailure ran, Stop did not. So a waiter armed on UserPromptSubmit runs inside every wake turn
and sees its failure. Before this item it handed over again at that look, which a repeating error
turns into a wake every few seconds; now it waits the back-off.

**Under `lead-wake on` (review m261 point 8).**

- *A human pauses over 30 s with a half-typed prompt and the lead is woken: does the draft stay?*
  Runs i1, i2, i3 above are this case: `DRAFTXYZ` typed without Enter, then an `asyncRewake`
  exit 2 woke the idle session. The draft was still on the input line after the wake, 3 of 3.
  The wake types nothing into the pane: Claude Code starts the turn from the hook's exit, and
  the input line is its own buffer. Those runs woke 10 s after the typing, not 30 s. The pause
  length is not part of that mechanism, so it was not measured again at 30 s.
- *Does tmux `client_activity` also move on focus-in or mouse events?* Yes, by the tmux source
  (master, 2026-12-04; this Mac runs tmux 3.7c). `server_client_key_callback` (server-client.c)
  sets `c->activity_time` (`gettimeofday`) before it looks at the key. That is the value
  `#{client_activity}` shows. Focus-in and focus-out (`\033[I`, `\033[O`, tty-keys.c
  `tty_keys_next`) are passed to `server_client_handle_key` like keys and reach that line. They
  are forwarded only after it (`if (key == KEYC_FOCUS_IN || key == KEYC_FOCUS_OUT) goto
  forward_key;`). Mouse events reach it too. The `mouse` option is checked only after it
  (`/* Forward mouse keys if disabled. */`). So under `on`, a click, a wheel turn, a mouse move
  the terminal reports, or switching to or from the terminal all count as a key. Each holds the
  wake for another 30 s. That errs toward not waking a lead a human is handling, which is the
  side the gate is for. Measured by the lead on 2026-12-06 on a throwaway server (tmux 3.7c,
  `focus-events on`, `mouse on`, a pty client `fakeclient.py` sending focus-in, focus-out+in,
  mouse move, click and a key 4 s apart, `client_activity` polled each second). It changed in
  the same second as each event: attach +0, focus-in +4, focus-out+in +8, mouse move +12,
  click +16, key +20. The source reading holds on this Mac.

## Alternatives Considered

### Export `WOLFMUX_ROOT` inside `_cto_enter_root`
- **Pros**: one line; every later lookup would see the recipient's project.
- **Cons**: it leaks to every child the sender starts afterwards, and overwrites a value the
  caller set itself (`--project`).
- **Why not**: `tests/wake.sh` has a check ("WOLFMUX_ROOT is the caller's own value") that fails
  for exactly this change.

### Return a failure when the notice could not be filed
- **Pros**: the sender's exit code tells the truth about the notice.
- **Cons**: the message IS stored. The clock treats a failure as "not sent" and stores it again.
- **Why not**: a duplicate escalation is worse than a notice that waits for `teamctl mail`.

## Consequences

### Positive
- Cross-project mail lands in the recipient's session (`tests/wake.sh` checks which session).
- A lost notice is visible: on stderr and in `events.jsonl`.

### Negative
- A sender that relied on `--team` to pick the recipient's team in another project must now
  write `<project>:<team>.<role>`.

### Risks
- A caller that switches projects without `cto_enter` and without updating `$ROOT` would still
  route by the old root. All such callers today go through `cto_enter`.
