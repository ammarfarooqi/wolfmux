t74 stage 1. Suite: tests/codexfix.sh (committed): 13 FAIL on purpose, 2 guard checks pass. Nothing changed under config/ or bin/. tests/stub-agent got 3 lines (prints the id after "resume").

SOURCES (this Mac, codex-cli 0.174.0; the issues used 0.172.0)
- `codex resume --help`: "Usage: codex resume [OPTIONS] [SESSION_ID] [PROMPT]"; SESSION_ID is a UUID or session name; "--last: Continue the most recent session". Resume by id works.
- notify payload (github.com/openai/codex, codex-rs/hooks/src/legacy_notify.rs): agent-turn-complete has type, thread-id, turn-id, cwd, client, input-messages, last-assistant-message. Fires only after a finished turn, with the session's environment.
- Rollouts: ~/.codex/sessions/YYYY/MM/DD/rollout-<time>-<uuid>.jsonl; first line type=session_meta with payload.id and payload.cwd. The binary sets CODEX_THREAD_ID for its shell tools.
- `codex login status` (read only) printed "Logged in using ChatGPT". The binary holds the texts "Your access token could not be refreshed because you have since logged out or signed in to another account" and RefreshTokenFailed. No auth-error sample exists in local rollouts: the event shape is UNVERIFIED.

#95 restart --continue puts all Codex leads on one conversation
- Reproduction: tests/codexfix.sh "#95" checks. Launch argv today is `resume --last`.
- Root cause: lib/agents.sh:1295 `args+=(resume --last)`. agents.sh:225 makes no id for Codex. agents.sh:187 (require_pin) refuses --resume for Codex. Introduced in 49bc4d6 (v1.11.0): it fixed Claude only, because Claude lets the tool pick the id (--session-id) and Codex has no such flag, so the id was never learned. Every lead shares the project root, so cwd cannot tell them apart.
- Same cause elsewhere: _ctx_of_codex (agents.sh ~2016) takes the newest rollout of a cwd, so a shared-root lead's context number can be another lead's. memory.sh:288 and :363 warn about it. agents.sh:1358 (resumed Codex lead gets no first prompt). Codex workers are fine by luck (own worktree).
- Options. A: learn the id from notify thread-id, store it as session_id on the role, launch `resume <id>`, accept --resume <id>, refuse --continue when no id is on record and the directory is shared. B: find the new rollout after launch (diff dir, match cwd): ambiguous when two leads start together. C: separate CODEX_HOME per lead: breaks the shared login.
- Chosen: A. The id is verified against a rollout file name under the sessions dir (like session_transcript for Claude); two roles cannot hold one id (as require_pin does).
- Upgrade: a worker with no id keeps `--last` (own dir). A lead in a shared dir with no id: refused with one line saying how to fix it. Security: nothing new. Docs/help: restart help (--resume valid for Codex), Codex lead docs, memory.sh warnings.
- Build touches: lib/notify.sh (keep thread-id), lib/agents.sh (187, 225, 597, 1295, 1358, _ctx_of_codex), registry session_id write, lib/memory.sh warnings, docs, tests/smoke.sh:869 (expects lastarg=--last).

#96 revoked login, agents still "running"
- Root cause: agent_state (agents.sh:202) reads only the tmux pane process. A pane that fails every prompt is still alive. notify does not fire on a failed turn. doctor.sh:140-146 reads `codex login status` only when a human runs doctor, and only the local file.
- Options. A: read the tail of the agent's own rollout (id from #95) for the auth error, same style as _ctx_of_codex. B: parse pane text: rejected, protocol forbids it. C: `codex login status` on every status: cannot name which agent is hit, may not see a revoked refresh token.
- Chosen: A for the state, C only inside `doctor --probe`.
- Design: state `auth-failed` in status, status --json, teams, dashboard. One message per agent per failure (dedupe key in the run dir, cleared on relaunch): to the team lead, or to the founder when the lead is hit; for the human, to cto.comms. New `teamctl restart --auth-failed` relaunches each such agent on `resume <its id>` (needs #95). A running pane cannot take a new login, so relaunch is the recovery. `doctor --probe` reports the login and lists auth-failed agents with that command.
- SHARED POINT with wake: do not mark mail delivered into an auth-failed pane; keep it unread and re-type after relaunch. I only designed it; the suite has a placeholder `false` check for it.
- Build touches: lib/agents.sh, lib/views.sh, dashboard, lib/doctor.sh, a small sweep that sends the message, restart code, completion, docs; mail delivery file (wake owns).
- Not verified: "a second codex logout right after login says Not logged in". I did not run login or logout.

OPEN QUESTIONS
1. Real shape of the Codex auth-error rollout event (my fake uses event_msg type=error). Needs one real capture, or the Codex source.
2. Is it fine that a Codex lead killed before its first finished turn cannot --continue in a shared dir?
3. Confirm cto.comms as the human-facing target.
