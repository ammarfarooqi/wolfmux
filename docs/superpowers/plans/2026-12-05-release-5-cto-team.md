# Release 5 (CTO team): build plan

> **For agentic workers:** REQUIRED SUB-SKILL: use superpowers:subagent-driven-development (recommended) or
> superpowers:executing-plans to do this plan task by task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** One persistent CTO team per machine. The human starts it once and grants it projects. It routes
work to team leads across repositories, is the only voice to the human, and keeps a small memory.

**Architecture:** Six new libraries, each owned by one task: `lib/cto-registry.sh` (home and registry),
`lib/cto.sh` (`teamctl cto` and the start), `lib/cto-address.sh` (addresses and powers across projects),
`lib/cto-human.sh` (the one human channel), `lib/cto-ledger.sh` (ledger and digest), `lib/cto-memory.sh`
(project pages and the tidy pass). No builder edits a shared file. The integrator applies the
"Hook points" table at the end.

**Tech:** Bash 3.2, `/usr/bin/sqlite3`, jq, git. Native store only (design 8a.1).

**Design:** `docs/superpowers/specs/2026-12-04-delegation-loop-and-cto-team-design.md`, sections 5.6, 5.9,
6 (item 5), 8a (items 2, 3, 4, 5, 6, 9, 10, 12, 13, 14).

Line numbers are for `release/v1.29.0` at `ed462ef`. `lib/` means `config/wolfmux/lib/`.

## How the code tells the human from an agent

`teamctl cto start`, `cto grant` and `cto revoke` call `require_operator` (`lib/policy.sh:490`). It passes
only when `is_operator` (`lib/policy.sh:473`) passes: `caller_resolve` (`lib/policy.sh:426`) finds no role,
neither from the pane the process runs in (`identity_in_own_pane`, `lib/common.sh:487`, which reads the
pane's role option, so an agent with `TEAM_ROLE` unset is still caught) nor from `TEAM_ROLE`. A process that
claims a role but does not run in that role's pane is refused with exit 77 (`caller_require_proven`), so a
background chat that inherited an agent's environment does not count as the human either. This is the same
cooperative check every human-only command uses today: every agent is the same macOS user, so it is not a
security boundary (design section 3). The refusal text says that only the human may run the command, from
their own terminal, and that the agent should ask its lead (or, for the CTO lead, use `teamctl cto request`).

## Rules for every task

- Native store only. Never call `bd`. A Beads project is refused by every cross-project write with one line:
  `project '<name>' uses Beads; the CTO reaches native stores only (teamctl store native moves it)`.
- Work only in your own new files (table below). The hook points are applied by the integrator, not by you.
  Your library must load cleanly with none of the hook points applied, and every public function must be
  safe to call when no CTO exists (return 1 or 2, print nothing, no file written).
- All paths under `$WOLFMUX_DATA` (default `~/.wolfmux`). Tests set their own `WOLFMUX_DATA` in a temp dir
  and never touch the real one. Use `mktemp -d` under a short `TMPDIR` (team memory: long paths break tests).
- Tests are standalone scripts like `tests/store.sh`: own temp dir, a `check` function. `check` runs its
  string with `eval`: never `exit` inside it; `A && B; [ $? ... ]` hides a failed `A`.
- Write the failing test first, commit it, then the code. Mutation-check: remove one guard in your library
  and see a check fail.
- To test against the tool without the hooks, source `bin/teamctl`'s modules the way `tests/store.sh` does,
  then source your library. Where you need a hook point to test end to end, apply it in a scratch copy
  made with `git archive` inside the test temp dir, never in the repository.
- Pane proof in tests: set `TEAM_ROLE`/`WOLFMUX_TEAM` and stub `identity_in_own_pane` the way
  `tests/permissions.sh` does; never start real agents.
- Model calls (the tidy pass) go through `WOLFMUX_TIDY_CMD`, which a test sets to a stub script.
- bash 3.2: no `${x,,}`, no associative arrays, no `mapfile`.

## Order and parallel work

| Task | What | Files (only this task edits them) | Needs | Model |
|---|---|---|---|---|
| A | Home path, registry, grant, revoke, request, projects | `lib/cto-registry.sh`, `tests/cto-registry.sh` | nothing | opus |
| B | `teamctl cto` dispatch, `cto start`, reserved name, teammates preset | `lib/cto.sh`, `tests/cto-start.sh` | A's contract (build against stubs) | opus |
| C | Address `<project>:<team>.<role>`, `--project`, remote send and task, CTO powers in a granted project | `lib/cto-address.sh`, `tests/cto-address.sh` | A's contract | opus |
| D | One voice to the human: refusal (exit 77), escalation route, one human inbox | `lib/cto-human.sh`, `tests/cto-human.sh` | A's contract | opus |
| E | `cto ledger` and the digest | `lib/cto-ledger.sh`, `tests/cto-ledger.sh` | A's contract, schema 3 names | sonnet |
| F | Memory layers: project pages, archive, daily tidy pass | `lib/cto-memory.sh`, `tests/cto-memory.sh` | A's contract | sonnet |
| G | End to end after integration, and the "feature off" proof | `tests/cto-e2e.sh`, `tests/cto-off.sh` | A-F and the hook points applied | sonnet |

A to F run in parallel from the start. Each builds against the "Shared contract" below; where it calls a
function of another task, it defines a stub in its test file only. G runs after the integrator.

## Shared contract

Every task uses these names exactly. A owns the first block; the owner named in each block writes it.

```
# lib/cto-registry.sh (A)
cto_dir                      -> $WOLFMUX_DATA/cto
cto_home                     -> $WOLFMUX_DATA/cto/home
cto_registry_file            -> $WOLFMUX_DATA/cto/projects.json
cto_granted_keys_file        -> $WOLFMUX_DATA/cto/granted-keys   (one project key per line; for fast reads)
cto_exists                   0 when $WOLFMUX_DATA/cto/team.json exists (the CTO team was created once)
cto_is_home <root>           0 when <root> is the CTO home (after `cd -P`)
cto_granted_root <root>      0 when <root> is granted (grep -qx of its project key in granted-keys; no jq)
cto_project_root <name>      prints the root of a granted project by short name; 1 when unknown
cto_project_name <root>      prints the short name of a granted root; 1 when not granted
cto_projects_tsv             prints "<name>\t<root>\t<key>\t<granted_at>" per granted project
cto_registry_lock / cto_registry_unlock    mkdir lock at $WOLFMUX_DATA/cto/.lock, 10 s, like _inbox_lock_dir

# lib/cto.sh (B)
cmd_cto <sub> ...            the dispatcher: start grant revoke request projects ledger digest page tidy
cto_session                  prints the tmux session name of the CTO team (meta of team cto in the home)
cto_lead_running             0 when the CTO lead's pane is running
cto_caller_in_cto_team       0 when the proven caller's team is cto and it runs in the CTO session
cto_team_reserved <root> <team>   0 (refuse) when <team> = cto and <root> is not the CTO home

# lib/cto-address.sh (C)
cto_route_target <word>      0 when <word> is "<project>:<team>.<role>", or "cto"/"cto.<role>" in a granted project
cto_send_remote <word> <sender> <subject> <body> <re>    prints "<project>:m<n>" (or "cto:m<n>")
cto_task_remote <word> <creator> <priority> <title> <desc> [<parent>]   prints "<project>:t<n>"
cto_enter <name> [<team>] / cto_leave     switch the loaded project globals to a granted project and back
cto_project_arg <name>       for `--project`: sets WOLFMUX_ROOT, or dies with the reason
cto_may_manage <command> [<role-or-id>]   0 when the CTO lead may run <command> on the loaded team
cto_start_permitted          prints the founder identity "cto.lead"; 1 when refused
cto_caller_session           prints the CTO session when the caller is the CTO team; empty otherwise
cto_managed_targets          prints "<name>\t<root>" per granted project (for release 3's clock scan)

# lib/cto-human.sh (D)
cto_human_send_refused <sender>   0 (refuse) when a send to the human must be refused here
cto_escalate <from> <subject> <body> [<task-id>]   2: not managed, caller does today's thing; else prints id
cto_clock_peers              release 3's clock_tick: scans granted projects (CTO team only), re-entry guarded
clock_remote_notice <clock-id> <stage> <destination> <subject> <body> <ref>   idempotent relay for CTO routes
cto_inbox_state <root>       prints the PROJECT_STATE whose human inbox counts for <root> (the CTO home's
                             when <root> is granted and a CTO exists); 1 otherwise. No jq, no sqlite.

# lib/cto-ledger.sh (E)
cto_ledger_text              one line per managed team
cto_digest_text [--since <iso>]   the digest body
cto_digest_send              files the digest as one message to the human from cto.comms

# lib/cto-memory.sh (F)
cto_page_path <name>         <team memory dir of cto>/projects/<name>.md
cto_page_show <name> / cto_page_write <name> <file>
cto_tidy_due / cto_tidy_run [--dry-run]
```

Release 3 (plan3) was told these names for its clock scan and escalation (message m33): `cto_managed_targets`,
`cto_enter`/`cto_leave`, `cto_route_target`, `cto_send_remote`, `cto_escalate`.

---

## Task A: home path and registry

**Files:** create `lib/cto-registry.sh`, `tests/cto-registry.sh`. **Model:** opus (human-only commands).

The registry file:

```json
{ "version": 1,
  "projects": [ { "name": "shop-fe", "root": "/Users/x/code/shop-fe", "key": "shop-fe-1a2b3c",
                  "granted_by": "human", "granted_at": "2026-12-05T17:00:00Z", "parent": "" } ],
  "requests": [ { "root": "/Users/x/code/api", "why": "...", "by": "cto.lead", "at": "...", "msg": "m12" } ] }
```

- [ ] **Step 1: tests first** (`tests/cto-registry.sh`), each a `check`:
  1. No `$WOLFMUX_DATA/cto`: `cto_exists` is 1, `cto_granted_root /x` is 1, `cto_projects_tsv` prints nothing,
     and nothing was created under `$WOLFMUX_DATA`.
  2. `cto_cmd_grant <repo>` as the human (no `TEAM_ROLE`, `identity_in_own_pane` stubbed to fail with no
     role): adds one entry; name is the sanitized basename (`sanitize_name`, `lib/common.sh:349`); `key` is
     `project_key` of the `repo_root_of` root; `granted-keys` has that key.
  3. Grant twice: one entry, `granted_at` unchanged, prints "already granted".
  4. Two repos with the same basename: second gets `<name>-2` (planner's call).
  5. Grant of a path that is not inside a git repository: exit 64, nothing written.
  6. Grant of the CTO home: refused ("the CTO home is not a managed project").
  7. As an agent (`TEAM_ROLE=lead`, pane proof stubbed to pass): exit 77 for grant and revoke, nothing written.
  8. `--all`: every `$WOLFMUX_DATA/state/*/meta.json` whose `root` is an existing git repo, except the home;
     a state dir with a missing root is skipped with one line.
  9. Past 5 managed teams (count `team_list` over granted projects) grant prints the warning line
     `warning: the CTO now manages <n> teams; past 5 is a caution, not a limit`.
  10. `cto_cmd_revoke <path>`: entry gone, key gone from `granted-keys`, the project's store untouched.
  11. `cto_cmd_request <path> "<why>"` as `cto.lead` (proven): appends a request and files one message to the
      human in the CTO home store (stub `store_msg_create`); as any other identity: exit 77.
  12. Ten parallel grants of ten repos: ten entries, valid JSON (the lock works).
  13. `cto_cmd_projects`: a table `name root granted_at teams store`, and `--json`.

- [ ] **Step 2:** run, see them fail, commit the test.
- [ ] **Step 3: code.** Functions of the contract plus `cto_cmd_grant`, `cto_cmd_revoke`, `cto_cmd_request`,
  `cto_cmd_projects`. Every write: lock, read, `jq` edit, write a temp file, `mv -f`, rewrite `granted-keys`
  from the result, unlock. Grant and revoke: `require_operator "cto grant" "every project you grant" "teamctl cto request <path> \"<why>\" (CTO lead) or ask your lead"`.
  After a grant, run `teamctl doctor --prompts` once for that root in a subshell
  (`WOLFMUX_ROOT=<root> "$TEAMCTL_SELF" doctor --prompts`) and print its output under a heading (design 5.7).
  `--preset delivery`: for each team of that project, call `policy_preset_apply delivery` (release 4) when
  `type policy_preset_apply` finds it; otherwise print `--preset needs release 4; nothing applied` and go on.
- [ ] **Step 4:** `bash tests/cto-registry.sh` passes. Commit.

## Task B: `teamctl cto` and `cto start`

**Files:** create `lib/cto.sh`, `tests/cto-start.sh`. **Model:** opus (human-only start, identity).

`teamctl cto start [<model>]`:

1. `require_operator`. Take `cto_registry_lock` for the whole start, so two starts at once make one team.
2. Home: when `cto_home` is missing, `git init -q`, write `README.md` ("Home of the Wolfmux CTO team. Do not
   put code here."), one commit with author `wolfmux <wolfmux@localhost>` (planner's call: `-c user.name -c
   user.email` on the command, never the global git config).
3. First time (`cto_exists` is 1): write `$WOLFMUX_DATA/cto/team.json`
   `{"created_at":..., "root":<home>, "key":<project_key>, "model":<model>}`. Then, with
   `WOLFMUX_ROOT=<home> WOLFMUX_TEAM_ARG=cto`, in a subshell: run `"$TEAMCTL_SELF" start <model> --no-attach`,
   then set the team policies `lead-rotation auto`, `reader-model haiku`, `context-budget 150000`,
   `memory-tidy daily` (via `"$TEAMCTL_SELF" --team cto policy ...`, as the human), enable team memory for
   the lead (`teamctl memory on` path of `lib/memory.sh`), spawn `comms` and `checker` on `sonnet`, and give
   each its standing task (texts in "Protocol text" below).
4. Later times (`cto_exists` is 0): never `start` fresh. If the lead pane runs: print
   `the CTO team is running (session <s>); attach: teamctl --team cto attach` and exit 0. Otherwise
   `"$TEAMCTL_SELF" --team cto restart lead --continue` (from the home), then for `comms` and `checker`:
   restart with `--continue` when recorded and not running, spawn when not recorded. A named `<model>` on a
   resume is passed as `--model` to the restart.
5. Refuse (exit 1, one line) when `team.json` exists but its `root` is not the current `cto_home`
   (a moved data dir): never create a second team.

`cto_team_reserved <root> <team>`: 0 when `<team>` is `cto` and `<root>` is not the CTO home. An existing team
named `cto` in some project is left alone (it keeps running and restarting); only founding is refused
(planner's call: nothing breaks for an existing team).

`cmd_cto` dispatches `start grant revoke request projects` (A), `ledger digest` (E), `page tidy` (F); a
missing function prints `teamctl cto <sub> is not built yet` and exits 69.

- [ ] **Step 1: tests first** (`tests/cto-start.sh`). Stub `$TEAMCTL_SELF` with a script that records its
  arguments to a file and fakes `start`, `restart`, `spawn`, `policy`, `memory` (no tmux).
  1. First start as the human: home is a git repo with one commit; `team.json` written; the stub saw
     `start opus --no-attach` with `WOLFMUX_ROOT=<home>` and team `cto`; four policy sets; `spawn comms sonnet`,
     `spawn checker sonnet`; two `task` calls.
  2. Second start: no `start`, one `restart lead --continue`; no second `team.json`, `created_at` unchanged.
  3. Two starts in parallel: exactly one `start` in the record.
  4. As an agent: exit 77, nothing created.
  5. `cto_team_reserved /some/repo cto` is 0; `cto_team_reserved <home> cto` is 1; `... review` is 1.
  6. `cto_caller_in_cto_team`: true only with team `cto`, role set and pane proof passing.
  7. `teamctl cto bogus`: exit 64 with the list of subcommands.
- [ ] **Step 2:** fail, commit. **Step 3:** code. **Step 4:** pass, commit.

## Task C: addresses and powers across projects

**Files:** create `lib/cto-address.sh`, `tests/cto-address.sh`. **Model:** opus (cross-project access).

- **Address.** `<project>:<team>.<role>` (project = registry short name). Inside a granted project, `cto`
  means the CTO lead and `cto.<role>` a CTO teammate. `cto_route_target` returns 0 for those only.
- **Who may address another project.** Only a caller for whom `cto_caller_in_cto_team` holds. Anyone else:
  exit 77, `only the CTO team reaches another project; send it to cto: teamctl send cto "<subject>"`.
  The one exception is the reply word `cto`/`cto.<role>` from inside a granted project: any agent of that
  project may use it (that is how a lead reports up).
- **In-process switch, not a subprocess (planner's call).** `cto_enter <name> [<team>]` saves `ROOT
  PROJECT_KEY PROJECT_STATE PROJECT_TREES TEAM STATE_DIR WORKTREES_DIR`, sets them for the target
  (`project_key`, `team_paths`), checks `store_kind` is `native`, and `cto_leave` restores them. The caller
  was resolved before the switch, so `CALLER_*` keep the CTO's identity.
- **Remote send.** `cto_send_remote`: `cto_enter`, `store_msg_create "<sender>" "<team>.<role>" ...`,
  `mail_announce create`, `cto_leave`, print `<project>:m<n>`. Sender written into the target store: `cto`
  for the CTO lead, `cto.<role>` for a teammate (reserved name, so never ambiguous). A send to `cto` from a
  granted project is written into the CTO home store with sender `<project>:<team>.<role>`. `--re
  <project>:m<n>` resolves the same way.
- **Remote task.** `cto_task_remote <project>:<team>.lead ...`: only to a role `lead` (the CTO manages leads,
  design 5.6); else exit 77 naming the lead. Writes a normal task in the target store, assigned to
  `<team>.lead`, creator `cto`. The task's `parent` stays empty; a local task the lead creates for a worker carries `parent` = that task's
  id (`t<n>`, same store) through `--parent`.
- **`--project <name>`** (global option, like `--team`): `cto_project_arg` resolves the name to a root and sets
  `WOLFMUX_ROOT`; refused (77) unless `cto_caller_in_cto_team` or the human. Read commands (`tasks status show
  metrics`) then run as today on that project. When no `--team` is given, the caller's team `cto` is NOT used
  for loading (hook in `load_project`): the project's only team, or the usual "say which one".
- **Caller proof across projects.** `caller_resolve` compares the pane's session with the loaded team's session
  (`lib/policy.sh:444`). For the CTO team in another project that is wrong: `cto_caller_session` gives the CTO
  session instead (hook point P3).
- **`cto_may_manage <command> [<arg>]`**, true only for the proven CTO lead in a granted, non-home project:
  - `task` with role `lead`;
  - `verify accept reopen` (release 2) when the task's creator is `cto`;
  - `restart lead`, `model lead`, `stop <role>`: when the team's founder is `operator` and its lead is not
    running (the orphan steward's three powers, design 8a.6), recorded with `steward_begin`;
  - founder commands (`restart stop remove destroy finish model`) when the founder is `cto.lead` and the lead
    is not running.
  - Never: `spawn`, `policy`, `approve`, `deny`, `task` to a worker, `cto grant`.
- **`cto_start_permitted`**: in a granted project, the CTO lead may found a team that does not exist yet
  (this reverses ADR-0022 "Not covered, on purpose"; the release ADR says so). The founder is recorded as
  `cto.lead`. After the start, `policy_preset_apply delivery` when it exists (design 8a.4).

- [ ] **Step 1: tests first.** Two temp git repos `p1`, `p2` with native stores (`store_native_ensure`), a
  home repo, a registry granting `p1` only. Cases:
  1. `cto_route_target 'p1:fe.lead'` 0; `fe.lead` 1; `cto` 0 inside `p1`, 1 inside `p2` (not granted).
  2. As `cto.lead` (proven): `cto_send_remote p1:fe.lead ...` writes one msg in `p1`'s store with sender `cto`
     and recipient `fe.lead`; `p2:fe.lead` exit 77 (not granted); after the call `PROJECT_STATE` is the home's.
  3. As `fe.lead` of `p1`: `p2:x.lead` exit 77; `cto` writes into the home store with sender `p1:fe.lead`.
  4. `cto_task_remote p1:fe.worker1 ...`: exit 77; `p1:fe.lead`: a task in `p1` assigned `fe.lead`, creator `cto`.
  5. A Beads project granted: the refusal line, nothing written.
  6. `cto_may_manage` table: one check per allowed and per refused row above.
  7. `cto_project_arg p1` sets `WOLFMUX_ROOT`; as `fe.lead` it is 77.
  8. No CTO (`team.json` missing): every function returns 1 and writes nothing.
- [ ] **Step 2:** fail, commit. **Step 3:** code. **Step 4:** pass, commit.

## Task D: one voice to the human

**Files:** create `lib/cto-human.sh`, `tests/cto-human.sh`. **Model:** opus (blocks agents).

- `cto_human_send_refused <sender>`: 0 (refuse) when all hold: `cto_exists`; the loaded `ROOT` is granted and
  is not the home; `cto_lead_running`; the caller is not the human (`caller_is_you` is 1) and not in the CTO
  team. Then `cmd_send` dies with exit 77:
  `the CTO team is the only voice to the human in this project. Send it to the CTO instead: teamctl send cto "<subject>" "<body>"`.
- `cto_escalate <from> <subject> <body> [<task-id>]` (for the tool's own clocks, release 3): returns 2 when the
  project is not granted or there is no CTO. In a granted project: CTO lead running, message to `cto` (lead)
  in the home store; not running, message to the human in the home store. Called from the CTO team itself:
  always to the human. Sender is `<project>:<from>`.
- **One human inbox** (design 8a.2): `cto_inbox_state <root>` prints the home's `PROJECT_STATE` when `<root>`
  is granted and `cto_exists`; it reads only `granted-keys` and `team.json` existence (`grep -qx`, `[ -f ]`),
  because the badge redraws every 5 seconds. `prefix N` (`cmd_human_inbox`) and the badge use it (hooks P5, P6).
  A message the human writes from a plain terminal inside a granted project still goes where it is addressed.
- The human still talks to any pane directly; nothing here touches panes.
- **Release 3 clock boundary (agreed with plan3, messages m28, m33, m59).** Release 3 calls two functions of
  this library, guarded with `type`:
  - `cto_clock_peers`: called from release 3's `clock_tick` only, never from itself. In the CTO team: for
    each granted project, `cto_enter <name>` then `clock_scan_project` (release 3), then `cto_leave`. In a
    granted project: nothing (the managed side times items that wait on the CTO with its own local scan).
    Re-entry guard: a variable `CTO_CLOCK_PEERS_RUNNING`, so a nested call returns 0 at once.
  - `clock_remote_notice <clock-id> <stage> <destination> <subject> <body> <ref>`: called only for a CTO
    route. Idempotent relay: before sending, create the stamp file
    `$WOLFMUX_DATA/cto/relay/<source-project-key>-<clock-id>-<stage>` with `set -o noclobber`; a stamp that
    exists means already sent, return 0. Then `cto_escalate` (destination `up`) or `cto_send_remote`
    (destination an address). A failed send removes the stamp, so the next tick tries again.
  - Local stages stay release 3's (`store_clock_dispatch`). With no CTO both functions return 2 and release 3
    uses its same-project fallback.
  - Asks stay same-project in release 3. A remote ask is `cto_enter` + release 3's own ask writer
    (`store_ask_create`), under the access checks of task C.
  Tests: two calls of `clock_remote_notice` with the same id and stage send one message; a failed send
  leaves no stamp; `cto_clock_peers` with a stub `clock_scan_project` scans each granted project once and
  restores `PROJECT_STATE`; a nested call does not scan.

- [ ] **Step 1: tests first.**
  1. No CTO: `cto_human_send_refused` 1, `cto_inbox_state` 1, `cto_escalate` 2.
  2. CTO exists, lead running (stub `cto_lead_running`), caller `fe.lead` in granted `p1`: refused 0.
  3. Same, CTO lead not running: 1 (allowed, as today).
  4. Caller is the human: 1. Caller is `cto.comms`: 1. Project not granted: 1.
  5. `cto_escalate` in `p1`, lead running: one msg in the home store to `lead` of team `cto`, sender `p1:fe.lead`;
     lead not running: to `human`; from the CTO team: to `human`.
  6. `cto_inbox_state` takes under 20 ms for 50 granted keys (time 100 calls, `SECONDS` delta < 2).
- [ ] **Step 2:** fail, commit. **Step 3:** code. **Step 4:** pass, commit.

## Task E: `cto ledger` and the digest

**Files:** create `lib/cto-ledger.sh`, `tests/cto-ledger.sh`. **Model:** sonnet.

- `teamctl cto ledger`: one line per team of every granted project, read with `sqlite3 -readonly` from each
  `store.db` (no `cto_enter` needed):
  `<project>:<team>  open 4  review 1  blocked 0  oldest wait 2h (t12 review)  last accepted 2026-12-05 14:02 (t9)`.
  "Oldest wait" is the oldest `status_since` among `review` and `blocked`. "Last accepted" uses
  `accepted_at` (schema 3), else `closed` events. Read through `store_tasks_json` inside `cto_enter`, or
  plain `sqlite3 -readonly` SELECTs of the contract's columns. A Beads project prints `<project>  beads store: not read`.
  Columns that do not exist yet (schema 3 not merged) count as 0, never an error: test with `PRAGMA
  table_info`. At most 4000 characters, like `ledger_text`.
- `teamctl cto digest [--send]`: since the last digest (file `$WOLFMUX_DATA/cto/digest-at`, else 24 h): tasks accepted (project, id, title), questions waiting on the human (open messages to `human`
  and asks of the human tier, each with the date asked), CTO decisions (`decision` items created by `cto`),
  `CTO conversation swapped at <time>` for each `lead_rotated` event of team `cto` (release 1b). Without
  `--send`, print it. With `--send` (only `cto.comms` or the human): one message to the human, sender
  `cto.comms`, then write `digest-at`. Empty digest: prints `nothing new since <time>` and sends nothing.
- [ ] **Step 1: tests first** with fixtures: two native stores, rows inserted with `sqlite3`, then
  `DELETE FROM event` and fixed `measured_since` (team memory "metrics-test-fixtures"). Check each column,
  the Beads line, the missing-column case, the 4000-character cap, digest sections, `--send` writes one msg
  and the stamp file, a second `--send` sends nothing.
- [ ] **Step 2:** fail, commit. **Step 3:** code. **Step 4:** pass, commit.

## Task F: memory in four layers

**Files:** create `lib/cto-memory.sh`, `tests/cto-memory.sh`. **Model:** sonnet.

The layers live in the CTO team's memory folder, `memory_dir_for cto` with `PROJECT_KEY` of the home
(`lib/memory.sh:40`). Nothing moves.

| Layer | Where | Built by |
|---|---|---|
| 1. Card | `core/card.md`, 8000 bytes, refused over | release 1b task E (`bin/mem`) |
| 2. Ledger | `teamctl ledger` + `teamctl cto ledger` | release 1b task B, task E here |
| 3. Project pages | `projects/<name>.md`, at most 6000 bytes (about 1,500 tokens), refused over | this task |
| 4. Archive | `archive/projects/<name>/<UTC stamp>.md`, searched by `teamctl cto page --find <words>` | this task |

- `teamctl cto page <name>` prints the page. `teamctl cto page <name> --set <file>`: CTO lead only
  (`memory_caller_is_owner`, `lib/memory.sh:225`); over 6000 bytes refused with the size; the old page is
  first copied to the archive (nothing is deleted). Lines are `- YYYY-MM-DD <fact> (<source>)`.
- **Tidy pass.** `cto_tidy_due`: policy `memory-tidy` is `daily` for team `cto`, no stamp
  `<memory dir>/.meta/tidy-<YYYY-MM-DD>` today, and the CTO home store had an event today. `cto_tidy_run`:
  sends the project pages (not the card) to one call of `${WOLFMUX_TIDY_CMD:-claude -p --model haiku}` with a
  fixed prompt asking for JSON `{"merge":[{"page":p,"keep":n,"drop":[n...]}],"stale":[{"page":p,"line":n}]}`.
  The tool checks the JSON with jq, then applies only: merges (dropped lines go to the archive with a note
  `merged into line n`) and stale moves (line to the archive). Never a delete, never `core/card.md`. Bad JSON:
  nothing applied, one line in `<memory dir>/.meta/tidy.log`. Writes the stamp either way.
- Looker: run `cto_tidy_due && (cto_tidy_run >/dev/null 2>&1 &)` from the CTO lead's tenth-tool-call looker
  (hook P8). It never blocks the lead.
- First check that `mem check` (`bin/mem`) does not flag an unknown `projects/` folder. If it does, use
  `topics/projects-<name>.md` instead and say so in the report (planner's call: `projects/` first).
- [ ] **Step 1: tests first.** Page set and show; over 6000 bytes refused, old page untouched; a set archives
  the old page; `--find` finds a word in the archive; as a non-owner exit 77; tidy with a stub command that
  prints a fixed JSON: merged line in archive with the note, stale line moved, card byte-identical, line
  count of page plus archive unchanged; bad JSON: nothing changed, log line; `cto_tidy_due` false twice on
  one day and false with no event today.
- [ ] **Step 2:** fail, commit. **Step 3:** code. **Step 4:** pass, commit.

## Task G: end to end and "feature off"

**Files:** create `tests/cto-e2e.sh`, `tests/cto-off.sh`. **Model:** sonnet. **Needs:** A-F merged and the
hook points applied by the integrator.

- `tests/cto-e2e.sh` (no tmux agents; stubbed pane proof): human runs `cto start` (stubbed launcher), grants
  `p1`; `cto.lead` sends `p1:fe.lead` and tasks it; `fe.lead` replies to `cto`; `fe.lead`'s `send human` is
  refused 77 while the CTO lead "runs" and allowed when it does not; `teamctl --team default tasks --project
  p1` as `cto.lead` lists the task; the badge count for `p1`'s session reads the home's inbox; `cto ledger`
  has the `p1` line; founding `cto` in `p1` is refused.
- `tests/cto-off.sh`: with no `$WOLFMUX_DATA/cto`, run the same commands of an ordinary team and compare
  output and exit codes to a `git archive` of `release/v1.29.0` (send human, task, tasks, status, badge text,
  start of a team named `review`, protocol text of lead and worker byte-identical).

## Hook points (applied by the integrator; each guarded, a no-op without a CTO)

| # | File | Function, line | Add exactly |
|---|---|---|---|
| P1 | `bin/teamctl` | module list, line 59 | append `cto-registry cto cto-address cto-human cto-ledger cto-memory` at the end of the `for module in ...` list |
| P2 | `bin/teamctl` | `main`, after the `--team=*)` case, line 400 | `--project) [ "$#" -ge 2 ] \|\| die_usage "--project needs a name"; WOLFMUX_PROJECT_ARG="$2"; shift ;;` and after the `valid_team_name` check (line 405): `if [ -n "${WOLFMUX_PROJECT_ARG:-}" ] && type cto_project_arg >/dev/null 2>&1; then cto_project_arg "$WOLFMUX_PROJECT_ARG"; fi` and in the `case "$command"`: `cto) cmd_cto "$@" ;;`. Add `WOLFMUX_PROJECT_ARG` to `WOLFMUX_INTERNAL_FLAGS` (line 380) |
| P3 | `lib/policy.sh` | `caller_resolve`, line 444 | before it: `if [ "$CALLER_TEAM" = cto ] && type cto_caller_session >/dev/null 2>&1; then session="$(cto_caller_session)"; fi` and wrap line 444 in `if [ -z "$session" ]; then ... fi` |
| P4 | `lib/policy.sh` | `require_manager`, line 656 (before the steward check) | `if type cto_may_manage >/dev/null 2>&1 && cto_may_manage "$1" "${2:-}"; then return 0; fi` |
| P5 | `lib/inbox.sh` | `_inbox_badge_text`, line 877 | replace with `if type cto_inbox_state >/dev/null 2>&1 && s="$(cto_inbox_state "$root")"; then total="$(PROJECT_STATE="$s" human_inbox_count)"; else total="$(human_inbox_count)"; fi` (declare `s` local) |
| P6 | `lib/inbox.sh` | `cmd_human_inbox`, right after its `load_project` | `if type cto_inbox_state >/dev/null 2>&1 && s="$(cto_inbox_state "$ROOT")"; then PROJECT_STATE="$s"; fi` |
| P7 | `lib/mail.sh` | `cmd_send`, line 656 | replace `_mail_send_target "$target"` with `if type cto_route_target >/dev/null 2>&1 && cto_route_target "$target"; then say "$(cto_send_remote "$target" "$self" "$subject" "$body" "$re")" \|\| die "could not send across projects"; return 0; fi; _mail_send_target "$target"` and right after it: `if [ "$MAIL_SEND_ROLE" = "$WOLFMUX_HUMAN" ] && type cto_human_send_refused >/dev/null 2>&1 && cto_human_send_refused "$self"; then die "the CTO team is the only voice to the human in this project. Send it to the CTO instead: teamctl send cto \"$subject\"" 77; fi` |
| P8 | `lib/recall.sh` | `_recall_stall_look`, line 111 (after the stall scan) | `if type cto_tidy_due >/dev/null 2>&1 && cto_tidy_due; then (cto_tidy_run >/dev/null 2>&1 &) >/dev/null 2>&1; fi` |
| P9 | `lib/tasks.sh` | `cmd_task`, before `require_role_arg "$role"` (line 154) | `if type cto_route_target >/dev/null 2>&1 && cto_route_target "$role"; then say "$(cto_task_remote "$role" "${BEADS_ACTOR:-${TEAM_ROLE:-}}" "$priority" "$title" "$desc" "$parent")" \|\| die "could not assign across projects"; return 0; fi`. Also parse `--parent <id>` (validated with `valid_bead_id`) into `parent` and pass it as `{"parent":"<id>"}` in the `<contract-json>` of `store_task_create` (schema 3) |
| P10 | `lib/agents.sh` | `cmd_start`, after `load_project` (line 433) | `if type cto_team_reserved >/dev/null 2>&1 && cto_team_reserved "$ROOT" "$TEAM"; then die "the team name 'cto' is reserved for the CTO team (teamctl cto start)" 64; fi` |
| P11 | `lib/agents.sh` | `start_permitted`, line 236 (top of the body) | `if type cto_caller_in_cto_team >/dev/null 2>&1 && cto_caller_in_cto_team && ! cto_is_home "$ROOT"; then cto_start_permitted; return $?; fi` |
| P12 | `lib/agents.sh` | `build_role_prompt`, line 909 | pass one more sed expression: when `[ "$TEAM" = cto ] && cto_is_home "$ROOT"` keep `<!-- cto-only -->` blocks (strip the markers), else delete them: `-e '/<!-- cto-only -->/,/<!-- \/cto-only -->/d'` |
| P13 | `lib/common.sh` | `load_project`, line 552 | after it: `if [ "$wanted" = cto ] && [ -z "${WOLFMUX_TEAM_ARG:-}" ] && type cto_is_home >/dev/null 2>&1 && ! cto_is_home "$ROOT"; then wanted=""; fi` |
| P14 | `lib/completion.sh` | command list | `cto` with `start grant revoke request projects ledger digest page tidy`; global `--project` |

**Policy keys** (into `POLICY_KEYS`, `lib/policy.sh:117`, by the integrator):

| Key | Values | Default | Who may set | Set by |
|---|---|---|---|---|
| `memory-tidy` | `off`, `daily` | `off` | lead or human | `cto start` sets `daily` for team `cto` |

No other new key. `lead-rotation auto`, `context-budget 150000` and `reader-model haiku` are release 1b keys;
`cto start` sets them for team `cto` only. `task-contract`, `review-gate`, `clocks`, `stop-gate` and the
`delivery` preset are releases 2 to 4; `cto grant --preset delivery` and CTO-founded teams only call them.

## Schema needs

All from the schema 3 contract (`docs/superpowers/plans/2026-12-05-schema-3-contract.md` on
`release/v1.29.0`). Release 5 adds nothing to the store. Call only the contract's store functions.

| What | Contract name | Used by |
|---|---|---|
| A lead's task for a worker points at the CTO's task | `task.parent`, TEXT: `t<n>` or `<project>:t<n>`; set through the `<contract-json>` of `store_task_create` (key `parent`) | C (remote task), P9 (`--parent`) |
| Children of a CTO task | `store_task_children_json <id>` | E |
| When a task was accepted | `task.accepted_at`, `accepted_by` (item JSON keys) | E |
| Status `review` | `store_tasks_json` with `review` named in its statuses | E |
| CTO conversation swaps | event kind `lead_rotated`, `detail.team`; read with `store_events_json lead_rotated` | E |
| Full addresses as sender and creator | `msg.sender`, `task.created_by` hold any identity text (contract 7.2, "Cross-project senders") | C, D |
| Human-tier questions waiting | `store_asks_json open human` and item key `ask.tier` | E |

Two things the plan keeps outside the store, so the contract needs no change (planner's calls):
the last digest time is the file `$WOLFMUX_DATA/cto/digest-at` (contract 6: no configuration in `meta`), and a
cross-project write is not logged as an event (the sender text `cto` / `<project>:<team>.<role>` shows it).
A Beads project: every `store_*` above returns 78; the CTO code turns that into the refusal line of the rules.

## Protocol text

All in `config/wolfmux/TEAM_PROTOCOL.md`, by the docs task.

1. Replace lines 100-103 ("Only the communication-management lead ... nothing in the code enforces it.") with,
   always shown:
   "When this project is managed by a CTO team that is running, only the CTO team writes to `human`: send what
   the human needs to `cto` (`teamctl send cto "<subject>" "<body>"`), and `teamctl send human` is refused.
   Without a CTO, only the communication-management lead (`communication-management.lead`) writes messages
   to `human`; any other team that needs the human sends its message to that lead. That second rule is not
   enforced by code."
2. Shown to the lead of a granted project when a CTO exists (a `<!-- lead-only -->` paragraph; the header line
   below is added by `build_role_prompt` only when `cto_granted_root "$ROOT"`):
   "Your team is managed by the CTO. Report up to `cto`, not to the human. A task from `cto` is your contract:
   split it into tasks for your workers with `--parent <id>`, merge, then run `teamctl done` on the CTO's task
   from your main checkout."
3. Shown only to the CTO team (`<!-- cto-only -->` block):
   - Lead: "You are the CTO. You never implement. Take the goal from the human, ask your questions once in one
     batch, write the contract, and route it to one team lead with `teamctl task <project>:<team>.lead`. Split
     work only along separate files or repositories; otherwise give it to one team. Decide the propose tier
     yourself and record it with `teamctl decide`. Accept on verify results, not on reports. Read
     `teamctl cto ledger` first and open detail only for a line that looks wrong. Write a fact to memory when
     it happens; a project's facts go on its page (`teamctl cto page <name>`)."
   - Everyone in the CTO team: "Read to find with the cheapest model: a finder returns file and line numbers;
     judge only those lines. Do not read whole files or whole diffs into your own conversation."
   - `comms` standing task: "You write every message to the human and every draft for a person outside. Send
     one digest a day with `teamctl cto digest --send`, and a human-tier question at once, never held for the
     digest. Keep the record of planned and finished actions on shared environments (PLAN/DONE lines in your
     task notes). Nothing to a person outside the teams without the human's OK."
   - `checker` standing task: "When the CTO sends you a task id, run `teamctl verify <id>` and report pass or
     fail with the output. Judge against the contract, not style. Never edit files in another project."

## What `comms` takes over from the communication-management team

- Writing to the human: the digest, human-tier questions at once, drafts for people outside.
- The PLAN/DONE record of actions on shared environments.
- The orphan-steward powers over human-founded teams: through `cto_may_manage` in granted projects. The policy
  `orphan-steward` stays; both paths work (design 8a.6). The steward powers go to the CTO lead, not to `comms`.
- In the repository: the example value `communication-management` in `config/wolfmux/config:122` and the
  README line 490 change to name the CTO (docs task). The owner's own rule files are his to change. Until a
  CTO team runs, nothing changes for the communication-management team.

## Which switch turns each part on

| Part | On when |
|---|---|
| CTO team, its policies, teammates | the human runs `teamctl cto start` |
| Addresses, `--project`, CTO powers, one inbox, refusal of `send human` | the project is granted (`teamctl cto grant`) and the CTO exists; the refusal also needs the CTO lead running |
| Reserved name `cto` | the CTO exists; a team already named `cto` elsewhere keeps working |
| Delivery preset on a project's teams | `teamctl cto grant <path> --preset delivery`, or a team founded by the CTO |
| Tidy pass | policy `memory-tidy daily` (set for team `cto` only) |
| `lead-rotation auto`, `reader-model haiku` | set for team `cto` by the first `cto start` only |

## Proof that an existing team does not change

- `bash tests/cto-off.sh` (task G): no `$WOLFMUX_DATA/cto`, same output and exit codes as `release/v1.29.0`.
- Unchanged suites, before and after the hook points, compared against a `git archive` of the base:
  `tests/smoke.sh`, `tests/commands.sh`, `tests/permissions.sh`, `tests/store.sh`, `tests/mail.sh`,
  `tests/human-inbox-keys.sh`, `tests/recall.sh`, `tests/rotate.sh`, `tests/memory.sh`, `tests/docs.sh`
  (docs.sh has 4 known base failures).
- Each library's "no CTO" check (A1, B4-5, C8, D1).

## For the docs

| Command | Meaning | Example |
|---|---|---|
| `teamctl cto start [<model>]` | Create the CTO team once, or bring it back. Human only. | `teamctl cto start` |
| `teamctl cto grant <path>\|--all [--preset delivery]` | Let the CTO act on a project. Human only. | `teamctl cto grant ~/code/shop-fe --preset delivery` |
| `teamctl cto revoke <path>` | Take a project back. Human only. | `teamctl cto revoke ~/code/shop-fe` |
| `teamctl cto request <path> "<why>"` | CTO lead asks the human for a project. | `teamctl cto request ~/code/api "the checkout bug spans fe and api"` |
| `teamctl cto projects [--json]` | List granted projects. | `teamctl cto projects` |
| `teamctl cto ledger` | One line per managed team. | `teamctl cto ledger` |
| `teamctl cto digest [--send]` | Show or send the digest for the human. | `teamctl cto digest --send` |
| `teamctl cto page <name> [--set <file>] [--find <words>]` | A project's memory page. | `teamctl cto page shop-fe` |
| `teamctl cto tidy [--dry-run]` | Run the memory tidy pass now. | `teamctl cto tidy --dry-run` |
| `--project <name>` | Run a command on a granted project (CTO team only). | `teamctl tasks --project shop-fe --team tagging` |
| `<project>:<team>.<role>` | An address in another project. | `teamctl task shop-fe:tagging.lead "Fix tags" -d "..."` |
| `cto`, `cto.<role>` | The CTO, from any granted project. | `teamctl send cto "t12 done, merged"` |
| `--parent <id>` on `teamctl task` | Link a worker's task to the CTO's task. | `teamctl task dev "Part 1" --parent t40` |
| policy `memory-tidy off\|daily` | The daily memory tidy pass. | `teamctl --team cto policy memory-tidy off` |

## Planner's calls

1. All CTO state under `$WOLFMUX_DATA/cto/` (`home/`, `projects.json`, `granted-keys`, `team.json`, `.lock`).
2. `team.json` is the "created once" marker; a second team is never made, even if the session is gone.
3. Project short name: sanitized basename; a clash gets `-2`, `-3`.
4. A team already named `cto` in some project keeps working; only founding a new one is refused.
5. Cross-project writes switch the loaded project in-process (`cto_enter`/`cto_leave`), not through a
   subprocess, so the caller's proven identity is kept.
6. Sender names in a managed store: `cto` and `cto.<role>`; in the home store: `<project>:<team>.<role>`.
7. `--project` without `--team` loads the project's only team, never a `cto` team there.
8. The CTO may task only a role `lead` in another project.
9. A fast `granted-keys` file next to the JSON, so the 5-second badge redraw never runs jq.
10. `cto_escalate` always files into the home store when the project is granted: to the CTO lead when it runs,
    else to the human.
11. Project pages at `projects/<name>.md`, 6000 bytes, refused over; old versions go to the archive.
12. Tidy pass: project pages only, never the card; one model call through `WOLFMUX_TIDY_CMD`, default
    `claude -p --model haiku`; policy `memory-tidy`.
13. `cto start` spawns `comms` and `checker` on sonnet at creation, with standing tasks, and turns on team
    memory for the CTO lead.
14. The steward powers in managed projects go to the CTO lead, not to `comms`.
15. A home commit is made with a fixed author on the command line, never the global git config.
16. The last digest time is a file (`$WOLFMUX_DATA/cto/digest-at`), and cross-project writes log no event, so
    schema 3 needs nothing new for release 5.
17. Remote clock notices are deduplicated by a stamp file per source project, clock id and stage, made with
    `noclobber`; a failed send removes it.
