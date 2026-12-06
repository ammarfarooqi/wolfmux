#!/bin/bash
# codex.sh — which Codex conversation belongs to which role (#44), and whether a Codex agent can
# still sign in (#45).
#
# Claude Code lets Wolfmux choose an agent's conversation id at birth (--session-id). Codex does
# not: it makes the id itself. What Codex does give is the id of the thread at the end of every
# finished turn: its `notify` program receives one JSON argument,
#   {"type":"agent-turn-complete","thread-id":"<uuid>","turn-id":"…","cwd":"…",
#    "input-messages":[…],"last-assistant-message":"…"}
# and runs with the agent's own environment (TEAM_ROLE, WOLFMUX_TEAM, WOLFMUX_ROOT). Measured with
# codex-cli 0.174.0 (docs: github.com/openai/codex, codex-rs/hooks/src/legacy_notify.rs). So the id
# of a role is learned there, kept as the record's session_id, and used as `codex resume <id>`.
# `resume --last` is the newest conversation of a folder, and every lead shares the project root.
#
# The rollout of a thread is ~/.codex/sessions/YYYY/MM/DD/rollout-<time>-<id>.jsonl. Its first line
# is the session_meta: id, cwd, source ("cli", "exec", … for a root thread; an object for a
# subagent) and parent_thread_id (null for a root thread).

# codex_sessions_base — where Codex writes its rollouts
codex_sessions_base() { printf '%s\n' "${WOLFMUX_CODEX_SESSIONS:-${CODEX_HOME:-$HOME/.codex}/sessions}"; }

# codex_rollout_of <id> — the rollout file of that thread, on stdout (exit 1: none). The id has to be
# a uuid first, so nothing but hex digits and dashes ever reaches the file name pattern; the name
# has to end in exactly -<id>.jsonl.
codex_rollout_of() {
  local base f
  valid_session_id "${1:-}" || return 1
  base="$(codex_sessions_base)"
  [ -d "$base" ] || return 1
  f="$(find "$base" -type f -name "rollout-*-$1.jsonl" 2>/dev/null | sed -n 1p)"
  [ -n "$f" ] || return 1
  printf '%s\n' "$f"
}

# codex_rollout_is_root <file> — 0 when the thread is one a person (or a pane) started: session_meta
# has no parent_thread_id and its source is a plain word. A subagent's thread has a parent and an
# object as source; its turns never speak for the role.
codex_rollout_is_root() {
  [ -f "$1" ] || return 1
  head -n 1 "$1" 2>/dev/null | "$JQ_BIN" -e '
    select(.type == "session_meta") | .payload |
    ((.parent_thread_id // null) == null) and ((.source | type) == "string")' >/dev/null 2>&1
}

# codex_thread_ok <id> — a thread id that can be put on a record: a uuid, with a rollout, a root one.
codex_thread_ok() {
  local f
  f="$(codex_rollout_of "$1")" || return 1
  codex_rollout_is_root "$f"
}

# _codex_id_lock / _codex_id_unlock — a short mkdir lock around the read-modify-write of one record
# (reg_set rewrites the whole file: two writers would lose one of the changes). Waits up to 5 s; a
# lock whose holder is gone is taken over.
_codex_id_lock() {
  local dir="$STATE_DIR/agents/.$1.idlock" n=0 pid
  while ! /bin/mkdir "$dir" 2>/dev/null; do
    pid="$(/bin/cat "$dir/pid" 2>/dev/null || true)"
    if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then /bin/rm -rf "$dir"; continue; fi
    n=$((n + 1))
    [ "$n" -le 50 ] || return 1
    sleep 0.1
  done
  printf '%s\n' "$$" >"$dir/pid"
}
_codex_id_unlock() { /bin/rm -rf "$STATE_DIR/agents/.$1.idlock"; }

# codex_record_thread <role> <id> — put the id on the role's record. Needs the project and team
# loaded (STATE_DIR, PROJECT_STATE, TEAM). Returns 1 and writes nothing when the id is not one a role
# may hold: not a uuid, no rollout, not a root thread, or on another agent's record already.
# The role's record is read again under the lock.
codex_record_thread() {
  local role="$1" id="$2" holder
  reg_exists "$role" || return 1
  [ "$(reg_field "$role" family 2>/dev/null || true)" = "codex" ] || return 1
  codex_thread_ok "$id" || return 1
  if [ "$(reg_field "$role" session_id 2>/dev/null || true)" = "$id" ]; then return 0; fi
  holder="$(session_holder "$id" "$role" 2>/dev/null || true)"
  [ -z "$holder" ] || return 1
  _codex_id_lock "$role" || return 1
  if [ "$(reg_field "$role" session_id 2>/dev/null || true)" != "$id" ]; then reg_set "$role" session_id "$id" || true; fi
  _codex_id_unlock "$role"
  return 0
}

# codex_notify_load — the project and team of the agent that is running this hook, proven by its pane
# (the same proof as the inbox hooks'). Sets INBOX_ROLE, STATE_DIR, PROJECT_STATE, TEAM; 1 when it is
# not a pane-proven agent: nothing is recorded then.
codex_notify_load() {
  _inbox_hook_ready || true
  [ -n "${INBOX_PROVEN:-}" ] || return 1
  PROJECT_STATE="${PROJECT_STATE:-}"
  [ -n "$PROJECT_STATE" ] && [ -d "${STATE_DIR:-}" ] || return 1
  TEAM="${WOLFMUX_TEAM:-$WOLFMUX_DEFAULT_TEAM}"
}

# codex_notify_kind — the kind (lead or worker) of the proven agent, for notify_wanted; "" when unknown
codex_notify_kind() {
  codex_notify_load 2>/dev/null || return 0
  reg_field "$INBOX_ROLE" kind 2>/dev/null || true
}

# codex_notify_record <json> — what Codex's notify program was given: record the thread of a finished
# turn on the role's record. Never fails and never prints: a hook that fails is shown to the agent.
codex_notify_record() {
  local id
  [ -n "$JQ_BIN" ] || return 0
  id="$(printf '%s' "${1:-}" | "$JQ_BIN" -r 'select(.type == "agent-turn-complete") | .["thread-id"] // empty' 2>/dev/null || true)"
  [ -n "$id" ] || return 0
  ( codex_notify_load && codex_record_thread "$INBOX_ROLE" "$id" ) >/dev/null 2>&1 || true
  return 0
}
