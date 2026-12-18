# Orphaned teams and founding a team in another project (t73, design)

Issues #98, #99, #100, #116. Base: tag v1.29.2. Stage 1: research and design only. No file under
`config/` or `bin/` changed. Failing tests: `tests/authz.sh` (run `TMPDIR=/tmp/az tests/authz.sh`).
On v1.29.2: 38 pass (the `[keep]` fences), 25 fail (the `[#nn]` checks, each for its issue's reason).

Words used here:
- **orphaned**: the team's own lead is not running (`team_lead_running`, policy.sh:675, asks tmux
  `#{pane_dead}`; `man 1 tmux` on this Mac: "pane_dead  1 if pane is dead").
- **founder**: the identity in the lead record's `spawned_by`, else meta.json `founder`, else
  `operator` (= the human) (`team_founder`, policy.sh:667).
- **unanswered** (new): orphaned, AND the founder is the human or a lead that is not running
  either. Nobody running answers for the team.
- **granted CTO lead**: `_cto_lead_here` (cto-address.sh:334): proven pane of `cto.lead`, in the CTO
  session, project granted, not the CTO home.

## 1. Authority today (v1.29.2)

Every one-team gate is `require_manager <cmd> [<role>]` (policy.sh:782). Order: `is_manager`, the
founder branch (`FOUNDER_COMMANDS`, policy.sh:653), `cto_may_manage` (policy.sh:801 →
cto-address.sh:346), the steward branch (policy.sh:802), else the refusal at policy.sh:816.
Founder, steward and CTO only pass while the team is orphaned.

| command | own lead | human | founder (orphaned) | steward (orphaned, human-founded) | granted CTO lead (orphaned) | worker / other lead |
|---|---|---|---|---|---|---|
| stop `<role>` | yes | yes | yes | yes | if founder is cto.lead or human | no |
| restart / model | yes | yes | yes | lead only | cto.lead-founded: yes; human-founded: lead only | no |
| remove | yes | yes | yes | no | cto.lead-founded only | no |
| destroy (+`--purge`) | yes | yes (`--memory`: human only) | yes | no | cto.lead-founded only | no |
| finish | yes | yes | yes | **no** | cto.lead-founded only (**#116**) | no |
| prune (one team) | yes | yes | **no** (#99) | **no** (#99) | **no** (#99) | no |
| reclaim (one team) | yes | yes | **no** (#99) | **no** (#99) | **no** (#99) | no |
| prune/reclaim/finish `--dry-run` | anyone | anyone | anyone | anyone | anyone | anyone |
| prune/reclaim `--all-teams` | no | yes (human proof) | no | no | no | no |
| prune/reclaim `--all-teams --dry-run` | **no** (#99) | yes | no | no | no | no |
| policy orphan-steward / lead-model / lead-wake / human-pane-typing | no | yes, word asked **before** the value is checked (#98) | no | no | no | no |
| start `--team <new>` in another project | — | yes | — | — | yes (founder cto.lead) | no |

Notes from the code:
- A team founded by `release.lead` whose own lead and whose founder are both gone: only the human may
  act. That is #98's and #116's real case (10 of 11 teams in resume-editor-agent).
- The CTO lead already has the steward's powers on every human-founded team of a granted project,
  without the `orphan-steward` policy (cto-address.sh:371-374, plan 2026-12-05-release-5 §P4).
- The refusal always ends "Ask that lead: teamctl send <team>.lead", also when that lead is not
  running (policy.sh:810-816). Every `require_manager` caller prints it (approvals, tasks, contract,
  ledger, review, store, rotate, disk, reclaim, finish, agents).

## 2. Per issue

### #99 prune and reclaim on an orphaned team; `--all-teams --dry-run`

Reproduction (`tests/authz.sh` §1-3, the CTO lead on team pr founded by release.lead, nothing running):
`teamctl: 'teamctl prune' is reserved for the lead of team 'pr'. You are 'cto.lead'. Ask that lead: teamctl send pr.lead "<what you need>" "<why>"`
A lead, `prune --all-teams --dry-run`:
`'teamctl prune --all-teams' reaches every team of every project on this machine, so it is the machine owner's alone to run ...`

Root cause:
- `FOUNDER_COMMANDS="restart stop remove destroy finish model"` (policy.sh:653). The list came with
  fb6b80b (2026-09-23, issue #82); prune (54a1480, v1.17.0, 2026-10-13) and reclaim (fc57e8f,
  2026-10-14) came later and were never added. finish/model were added in 63f5def (v1.21.0). An
  oversight: the founder may `destroy --purge` but not the narrower prune.
- `steward_command` (policy.sh:736, d66399e v1.20.0): restart/model of the lead and stop only.
- `cto_may_manage` (cto-address.sh:363, a2fa4dc): no prune/reclaim branch; `*) return 1`.
- `prune_all_teams` / `reclaim_all_teams` call `require_operator` first, before they look at
  `--dry-run` (disk.sh:957, reclaim.sh:1093). The one-team form skips the gate on a dry run
  (disk.sh:912, reclaim.sh:1063, finish.sh:437).
- The hint: policy.sh:810-816 (5574c2e) builds "Ask that lead" without asking `team_lead_running`.

Same cause, not reported: `teamctl keep` (disk.sh:762) has no founder/CTO path either (it only
protects a lane, so no change proposed); `cto_start_permitted`'s warning (cto-address.sh:395) also
says "Message it" to a lead that may not run.

Options:
1. **Chosen: a narrow cleanup set for an unanswered team.** prune and reclaim join
   `FOUNDER_COMMANDS` (the founder already has destroy, so this is strictly less). `steward_command`
   gains prune and reclaim (any role argument, lead not running, human-founded). `cto_may_manage`
   gains prune, reclaim and finish when the team is unanswered. Nothing else moves.
2. Founder inheritance: when a founder is gone, its rights pass to its own founder, up to the human,
   then to the steward/CTO. Costs: walks records across teams, can loop, and hands on remove and
   destroy (far wider than the issue). Rejected.
3. Human only, better hint. No new authority, but the owner keeps doing it by hand (3.7 GB, ~30
   teams). Does not fix the issue. Rejected.
4. Let the CTO run `--all-teams` for its granted projects. Wider than per-team, and `--all-teams` is
   the owner's by design (v1.17 rule 4). Rejected.

`--all-teams --dry-run`: options (a) any proven caller, as the dashboard (read-only, for everyone);
(b) leads and the human. **Chosen (b)**, the narrowest that solves the issue: it lists other teams'
lane paths and branches, and `reclaim --dry-run` asks gh for every lane. Workers stay refused; the
deleting form keeps `require_operator` unchanged.

Hint: when `! team_lead_running`, the refusal says "its lead is not running, so a message to it
would wait unread", names who may act (the human; the founder if it runs; the steward or the CTO
lead when they may), and tells an agent to ask its own lead (a lead: `cto.comms` when a CTO
exists). Exit stays 77. One function (`team_orphaned_note`, policy.sh:821) builds the list for
`teams`, `status` and the refusal.

Tests: §1, §2, §3 of `tests/authz.sh`.

### #116 a granted CTO cannot finish orphaned teams

Reproduction (§4): `'teamctl finish' is reserved for the lead of team 'pr'. You are 'cto.lead'. Ask that lead: ...`

Root cause: cto-address.sh:363-376 lets the CTO lead finish only a team `cto.lead` founded; for a
human-founded team only `steward_command` (restart/stop); for any other founder nothing.

Options:
1. **Chosen**: finish joins the CTO's cleanup set on an unanswered team (above). finish is gate
   checked: it takes only lanes that pass reclaim's eight gates and removes the team only when no
   lane and no open task is left (finish.sh:422-490). Never `destroy`, `remove`, `--purge`.
2. Hand a retired founder's rights to the CTO (the issue's second idea). Gives destroy --purge.
   Rejected (wider).
3. Give the steward finish too. Not asked by any issue; left as open question 3.

Not while the founder runs (`[keep]` check: the team is its founder's then).

### #98 orphan-steward cannot name the CTO team; the word comes before validation

Reproduction (§5), the human in a granted project, a CTO on the machine:
`teamctl: orphan-steward: 'cto' is not a team of this project (teams: fe ops pr release steward ui)`,
after `operator_confirm` was already called ("word asked: teamctl policy orphan-steward").

Root cause:
- Order in `cmd_policy`: `require_operator`, then `_policy_operator_confirm` (the word), then
  `policy_valid` and the team list (policy.sh:1177-1188). The word step came with d7d55a0 (R5
  integrate, 2026-12-05) and was put in front of the existing checks from d66399e. Same order, same
  bug: human-pane-typing (word 1166, value checked in `policy_set` 406), lead-wake (1173),
  lead-model (1206, value 1208).
- `team_list` (common.sh:455) lists this project's teams; the CTO team lives in the CTO home, so
  `cto` can never be one.

Finding: naming `cto` would not help the reported case. The steward only acts on teams the HUMAN
founded (`is_steward`, policy.sh:731). The reported teams were founded by release.lead. And on
human-founded teams of a granted project the CTO lead already has the steward's powers
(cto-address.sh:371-374).

Options:
1. Store `cto` as the steward and let `is_steward` accept the proven CTO lead. A second path to
   powers the CTO already has; a stored value that outlives a revoke. Rejected.
2. **Chosen**: validate before the word for all four keys (order: who → what → word → write). For
   `orphan-steward cto`: in a granted project say, before any word, that the CTO lead already looks
   after the human-founded orphans there (restart lead, stop; with this design also prune, reclaim,
   finish of unanswered teams) and write nothing (exit 0); in a project that is not granted refuse
   (64) and name `teamctl cto grant <path>`. The real need is met by the #99/#116 rule.
3. Make the steward cover teams of retired founders too. Wider than asked. Rejected.

Tests: §5.

### #100 founding a team in another project

Reproduction (§6, §7), the human in a project with six teams:
`send fe.lead` → `teamctl: this project has several teams (fe ops pr release steward ui); say which one: teamctl --team <name> …`
`start fable --team newt --handover-file <path>` → `teamctl: unknown option for start: --handover-file`

Root cause:
- `cmd_send` calls `load_project` (mail.sh:684) before it reads the address (`_mail_send_target`,
  mail.sh:600-625, at mail.sh:719). `load_project` dies when no team is chosen and the project has
  several (common.sh:739, 1faf840). The store is per project (`store_db`, store.sh:196), so the
  recipient's team is not needed to choose the store. Same order in `ask` (ask.sh:82 before 92) and
  `tasks <team>.<role>` (tasks.sh:499 before 507).
- `--handover <id>` (agents.sh:418, bff9264) checks only the id's shape; the item must already be
  in the new team's project store. The founder (the CTO) lives in another project's store, and
  `send <new>.lead` is refused until the lead record exists (`reg_exists`, mail.sh:618). The
  documented order (agents.sh:933, README.md:470, USAGE.md:740) cannot be followed across projects.

Options for the handover:
1. **Chosen**: `teamctl start <model> --team <new> --handover-file <path>`. The file is checked
   first (a readable regular file, not empty), before anything is made. `send --body-file` has no
   size cap; delivery shortens past `WOLFMUX_MAIL_BODY_MAX` (mail.sh:17, 230) and the full body
   stays in the store, so the same holds here. After `start_permitted` names the founder and the state dirs exist, and BEFORE the pane is
   created (the pane reads the record when it starts, ADR-0023), one message from the founder
   identity to `<new>.lead` is written into that project's store and its id stored as `handover`.
   Not with `--handover` at once (64).
2. Let `send <team>.lead` queue for a team that does not exist. A typo then makes mail nobody reads
   and the "no such agent" check goes. Rejected (`[keep]` check in §6).
3. Write the handover from the CTO's own store with a `<store>:<id>` reference. The new lead reads
   another project's store: a new cross-store read path. Rejected.

Options for `send <team>.<role>` without `--team`:
1. **Proposed**: when no `--team` is given and every address word is `<team>.<role>`, load the
   project with `load_project any` (the store is the project's), then resolve each address as
   today. A bare role keeps asking which team (`[keep]`). Same in `ask` and `tasks <team>.<role>`.
2. Have `bin/teamctl` copy the team from the address into `--team`. It changes TEAM for the whole
   command (event log, `--re`), and mixed addresses become order dependent. Rejected.
Boundary: this is addressing, which the `wake` worker owns for notices. Open question 1.

Tests: §6, §7.

## 3. Authority proposed

Changes in **bold**. Everything else stays as in section 1.

| command | own lead | human | founder (orphaned) | steward (orphaned, human-founded) | granted CTO lead | worker / other lead |
|---|---|---|---|---|---|---|
| prune (one team) | yes | yes | **yes** | **yes** | **yes, if unanswered** | no |
| reclaim (one team) | yes | yes | **yes** | **yes** | **yes, if unanswered** | no |
| finish | yes | yes | yes | no | cto.lead-founded; **any founder, if unanswered** | no |
| remove / destroy | as today | as today | as today | no | cto.lead-founded only | no |
| prune/reclaim `--all-teams --dry-run` | **yes** | yes | **yes** (any lead) | **yes** | **yes** | workers no |
| prune/reclaim `--all-teams` (deleting) | no | yes (proof unchanged) | no | no | no | no |
| policy (4 human keys) | no | yes, **value checked before the word** | no | no | no | no |
| policy orphan-steward cto | no | **granted: explains, writes nothing; not granted: 64** | no | no | no | no |

Fences kept (each has a `[keep]` check): a running lead stays in charge; a running founder keeps its
team from the CTO; no new remove/destroy/restart; not granted means no CTO power; workers and other
leads stay refused; `--all-teams` deleting form and the policy keys keep `require_operator` and the
process-tree proof (sec3 #4, #5, #9); the word is still asked, only after validation.

Logging: each new act is written before it happens, the way the steward's is (`steward_begin`,
steward.jsonl: write fails → act refused), with `EVENT_BY` = the acting identity, and the human is
told (`founder_announce`). As ADR-0023 says, this is cooperative: an agent runs as the same macOS
user. These checks stop mistakes, not an adversary.

Upgrade path: no schema or store change. steward.jsonl gets new command values. Existing teams,
policies and grants keep working. Nothing to migrate.

## 4. Files the build will touch

- config/wolfmux/lib/policy.sh: `FOUNDER_COMMANDS`, `steward_command`, a `team_unanswered` helper
  (founder's team loaded through `team_paths`, asked through `team_lead_running`; cto.lead through
  `cto_lead_running`), the refusal text, `team_orphaned_note`, `cmd_policy` order, orphan-steward cto.
- config/wolfmux/lib/cto-address.sh: `cto_may_manage` (prune, reclaim, finish on unanswered teams),
  `cto_start_permitted` warning.
- config/wolfmux/lib/disk.sh, reclaim.sh: dry-run gate of `--all-teams` (lead or human).
- config/wolfmux/lib/mail.sh, ask.sh, tasks.sh: load order for `<team>.<role>` (if the lead agrees).
- config/wolfmux/lib/agents.sh: `--handover-file`, protocol text at agents.sh:933.
- config/wolfmux/lib/completion.sh: `--handover-file`.
- bin/teamctl usage (start), with the `helpcmd` worker, who owns help output.
- docs: USAGE.md (orphaned section ~785-810, command table), TROUBLESHOOTING.md:49, SECURITY.md,
  README.md and config/wolfmux/README.md:470, a new ADR (cleanup of unanswered teams) amending
  ADR-0023.
- tests: tests/authz.sh (this suite); the build re-runs cto-address.sh, smoke.sh steward checks
  (1151-1182), reclaim.sh, finish.sh, disk.sh, sec3.sh, anywhere.sh, mail.sh.

## 5. Open questions for the lead

1. #100 `send <team>.<role>` without `--team`: is the load order of `cmd_send`, `ask` and
   `tasks <team>.<role>` mine (authz) or the `wake` worker's (addressing)? I propose mine, touching
   only the `load_project` call; `_mail_send_target` stays as it is.
2. `--all-teams --dry-run`: leads and the human (my pick), or every proven caller like the dashboard?
3. Should the steward also get `finish` on human-founded orphans? No issue asks for it; left out.
4. `orphan-steward cto` in a granted project: exit 0 with an explanation (my pick), or 64?
5. anywhere.sh:34 still says `teamctl send cto`; the protocol now says `cto.comms`. Wording only,
   outside this task: `helpcmd` or `wake`?
