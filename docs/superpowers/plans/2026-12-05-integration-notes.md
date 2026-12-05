# Integration notes: releases 1b to 5 wired in, everything off by default (t49)

Branch `ai/integrator-20261205-190012`, on `release/v1.29.0`. Only the shared files were edited.
No feature library and no feature test was changed.

## The rule every hook follows

- Each hook is a few lines behind `type -t fn` / `declare -F fn`.
- It does nothing while the feature's policy is at its default.
- Proof: `tests/integration-off.sh` runs one scenario (start, spawn, task, claim, send, blocked,
  done, reopen, a worker's Stop and SessionStart hooks, tasks, show, mail) on release/v1.28.0
  and on this tree. The outputs must be equal. They are (5 passed, 0 failed). It also checks that
  no new policy key was stored and that no notify-inproc marker exists.
- `tests/integration-on.sh` walks the happy path with `teamctl policy preset delivery`:
  contract, claim, the stop gate turning one Stop back, done running the checks, review, verify,
  accept, an ask whose default applies when its clock fires, once (24 passed, 0 failed).

## What is wired, per release

### 1b (context budget, reader model)
- `bin/teamctl`: `tokens` and `metrics` modules, the `metrics` command.
- `policy.sh`: reader-model wording ("Claude only", plus the Codex sentence).
- `views.sh`: the lead swap line in `teamctl status`.

### Release 2 (contract, checks, review, budget, fresh context, review numbers)
- `bin/teamctl`: modules, `verify`, `accept`, `contract` commands, usage.
- `tasks.sh`: contract precheck in `cmd_task` (before the store create), contract options,
  `cmd_claim` and `cmd_show` hooks, the done gate (`review_done_gate` in the same shell),
  `review_submit` with the gate's sha, `review_refuse_if_waiting` for done and blocked (no
  `review_on` condition, t48), `reopen --rounds`, review status in open lists.
- `policy.sh`: keys task-contract, review-gate, task-context (and the later keys below).
- `hooks.sh`: budget hook module. `agents.sh`: protocol sentences, only when the policy is on.
- `metrics.sh`: `review_metrics_lines "$since" "$team"` (so `--team` filters).
- `completion.sh`: the new commands.

### Release 3 (clocks, ask, authority)
- `bin/teamctl`: clock, clock-task, ask, authority modules; `ask` command and usage; clock
  config keys in `provider-env.sh`.
- Clock ticks: `recall.sh` (the lead's tool calls), `inbox.sh` (wake), `views.sh` (status),
  `dashboard.sh`.
- `mail.sh`: `ask_render_footer` in `_mail_render_bead`, `ask_reply_guard` in `cmd_send`.
- `agents.sh`: `authority_protocol` from `build_role_prompt`.
- `policy.sh`: clocks, autonomy, `authority_policy_check`.

### Release 4 (stop gate, preset)
- `bin/teamctl`: stopgate and preset modules. `hooks.sh`: stopgate in the hook modules, before
  tasks.
- `tasks.sh`: the tasks Stop reminder stays quiet when the gate spoke.
- `agents.sh`: `_notify` comes from the turn hook only when the gate is on (t40 #10), so it stays
  silent for a Stop the gate turned back.
- `policy.sh`: stop-gate, `teamctl policy preset`.

### Release 5 (CTO, operator)
- `bin/teamctl`: operator and cto modules, `--project` (dies 77 without a CTO), cto dispatch and
  help (`memory enable cto`).
- `policy.sh`: `memory-tidy` key; operator checks in `require_operator`; a typed yes for the four
  human-only keys; CTO caller session; `cto_may_manage`; a CTO caller outside its home or a
  granted project is "not here".
- `mail.sh`: sender guard once a CTO exists, routing across projects, the CTO's voice to the
  human, `<store>:<id>` replies, `caller_require_proven` in `cmd_send`.
- `tasks.sh`: task routing across projects (P9), `--parent`.
- `inbox.sh` (CTO inbox P5 P6), `agents.sh` (start rules P10 P11 P11b, cto-only protocol blocks
  P12, the "managed by the CTO" paragraph), `common.sh` (load_project P13), `recall.sh` (tidy
  P8), `guard.sh` (`guard_private` covers the CTO folder, H1), `doctor.sh` (registry, H6),
  `completion.sh`.

### Fix rounds
- t39 (CTO access security): H1 to H7 as above.
- t48 (check runner, done gate): `require_manager` and `require_operator` refuse inside a check run
  (`WOLFMUX_IN_CHECK`, exit 77); `checks_report "$gate_out" "${REVIEW_GATE_TOTAL:-}"`;
  `review_submit "$id" "$me" "$REVIEW_GATE_SHA"`; hooks 6 and 10 without `review_on`.
- t47 (lead rotation races): `rotate_lead_restart_guard` right after `lock_acquire` in
  `cmd_restart` and `rotate_lead_pending_bind` after `lead_session_remember` (both only when the
  rotation set `ROTATE_LEAD_EXPECT` / `ROTATE_LEAD_TOKEN`); `ledger_fresh_pending` also needs
  `rotate_lead_pending_ours`; `rotate_lead_status_line` in `cmd_status` (hook d).
- t50 (store schema 3): its report names no hook point. Nothing to wire.
- t40: hook 10 as in release 4.

## Choices

- **H2 to H4 only once a CTO exists.** `require_operator` → `operator_is_human` (H2),
  `operator_confirm` (H3) and `operator_send_guard` (H4) apply only when `cto_exists` is true on
  the machine, and always for the `cto` commands. If they always applied, every team would change
  today and most suites would break. The lead confirmed this (m139).
- **autonomy always.** For the new human-only key `autonomy`, `operator_is_human` always applies
  (`_policy_operator_checks` returns 0 for `policy autonomy`). No v1.28 team sets that key, so
  nothing changes for them. Lead's word in m139.
- `mem check` accepts `projects/` and the archive in the CTO memory folder:
  `tests/cto-memory.sh` checks it (lines 122 and 166).

## Left out

- `cto.sh` calling `operator_confirm` on the first `cto start` is a feature library change: done by
  another worker (t52). It works because `bin/teamctl` loads `operator.sh` (commit dc21ecb).
- No README, USAGE or docs: the docs worker follows. `tests/docs.sh` failures are listed in the
  t49 report.

## Faults seen in feature libraries (reported, not fixed here)

- `stopgate.sh`: 3 metrics checks in `tests/stopgate.sh` fail; also on release/v1.29.0 without
  the hooks.
- `ask.sh`: the store race check "exactly one outcome" fails; also on release/v1.29.0.
- The clock's "default applied" message comes from `wolfmux`, and the generic mail footer
  (`mail.sh`, `_mail_render_bead`) says `Reply: teamctl send wolfmux ...`, a reply that reaches
  nobody. Left as is: changing that footer would change v1.28 output for wolfmux's own messages.
- t50's note: `review.sh` may still compare shas exactly where the store now matches a prefix.
