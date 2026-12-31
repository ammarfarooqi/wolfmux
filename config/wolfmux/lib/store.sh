#!/bin/bash
# store.sh — one interface for tasks, messages and memory, over two backends: a native
# sqlite3 file (default for a new project) or Beads (bd, kept for teams already on it).
# Every caller in wolfmux uses only the functions below; nothing else touches a bead or
# the store.db file directly. load_project (common.sh) must have run first: it sets ROOT
# and PROJECT_STATE, which every function here assumes.
#
# An ITEM is one JSON object, the same shape from both backends:
#   {id, issue_type: "task"|"message", title, description, status, priority, assignee,
#    created_by, created_at, updated_at, reply_to, notes}
# (status of a message: open = unread, closed = read; notes: text, "" when none;
# reply_to: id or ""; a task ITEM also carries blocked_by: array of unclosed blocker ids.)
# The native backend adds two keys: a task ITEM's status_since (when its status last changed)
# and a message ITEM's task_id (the task it is about, "t<n>", or "").
#
# Dispatch: a public store_* function validates what is cheap to validate the same way for
# both backends, then calls store_native_<name> or store_beads_<name>, named after store_kind.

# --- which backend ------------------------------------------------------------------
# store_kind: the file wins; else WOLFMUX_STORE; else beads for a project that already has
# agent state and no $PROJECT_STATE/store file (teams started on Beads keep using it after the
# upgrade to v1.24.0); else native, for a new project with nothing on disk yet.
store_kind() {
  local f="$PROJECT_STATE/store" v p
  if [ -f "$f" ]; then
    v="$(/bin/cat "$f" 2>/dev/null || true)"
    case "$v" in native | beads) printf '%s\n' "$v"; return 0 ;; esac
  fi
  case "${WOLFMUX_STORE:-}" in
    native | beads) printf '%s\n' "$WOLFMUX_STORE"; return 0 ;;
  esac
  for p in "$PROJECT_STATE"/agents/*.json "$PROJECT_STATE"/teams/*/agents/*.json; do
    [ -e "$p" ] || continue
    printf 'beads\n'
    return 0
  done
  if [ -f "$PROJECT_STATE/meta.json" ]; then printf 'beads\n'; else printf 'native\n'; fi
}

# store_label — the store's name for a message that serves both backends: "Beads" on a
# Beads project, "the native store" otherwise. Text only; it selects nothing.
store_label() {
  if [ "$(store_kind 2>/dev/null || printf native)" = "native" ]; then printf 'the native store'; else printf 'Beads'; fi
}

# store_set_kind <native|beads> — the file, written atomically (two processes may run at once)
store_set_kind() {
  local kind="$1" tmp
  case "$kind" in native | beads) ;; *) return 1 ;; esac
  /bin/mkdir -p "$PROJECT_STATE"
  tmp="$PROJECT_STATE/store.tmp.$$"
  printf '%s\n' "$kind" >"$tmp"
  /bin/mv -f "$tmp" "$PROJECT_STATE/store"
}

# _bd_bounded <seconds> <command...> — <command...>'s own stdout within <seconds>, or
# nothing (exit 1) if it does not finish in time. For a Beads read made from inside a hook:
# a hook may never hang an agent on a slow write queue (Beads issue #6039), and macOS ships
# no timeout(1). The native backend is fast enough that nothing calls this for it. Polls for
# the background job to end rather than blocking on `wait "$pid"`: under this script's
# `set -e`, that blocking form was measured to hang past its own bound once a second
# background job exists to track, so a poll is the only shape that reliably comes back on time.
# Inside a hook run, HOOK_DEADLINE (a $SECONDS value cmd_hook sets once, lib/hooks.sh) caps every
# such read to what is left of the run's one budget, so several reads cannot add up past it; with
# nothing left the read is not started and answers 1 at once, like one that ran out of time.
_bd_bounded() {
  local secs="$1" tmp rc=1 waited=0 pid left
  shift
  if [ -n "${HOOK_DEADLINE:-}" ]; then
    left=$((HOOK_DEADLINE - SECONDS))
    [ "$left" -gt 0 ] || return 1
    [ "$left" -ge "$secs" ] || secs="$left"
  fi
  tmp="$(mktemp 2>/dev/null)" || return 1
  "$@" >"$tmp" 2>/dev/null &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$waited" -ge "$((secs * 10))" ] || { [ -n "${HOOK_DEADLINE:-}" ] && [ "$SECONDS" -ge "$HOOK_DEADLINE" ]; }; then
      kill -9 "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
      /bin/rm -f "$tmp" 2>/dev/null
      return 1
    fi
    /bin/sleep 0.1 2>/dev/null || true
    waited=$((waited + 1))
  done
  if wait "$pid" 2>/dev/null; then rc=0; fi
  [ "$rc" -eq 0 ] && /bin/cat "$tmp"
  /bin/rm -f "$tmp" 2>/dev/null
  return "$rc"
}

# --- the public interface: validate what both backends share, then dispatch -----------
store_ensure() { "store_$(store_kind)_ensure"; }

# store_ensure_project — ROOT and PROJECT_STATE, without the tmux call load_project makes to
# pick a team (store_kind and every store_* call need only these two; team selection is a
# separate concern). WOLFMUX_ROOT is already exported into every agent's own environment, so
# this is cheap even on a hook's hot path. Silent failure: a hook may never die on it.
store_ensure_project() {
  [ -n "${PROJECT_STATE:-}" ] && [ -n "${ROOT:-}" ] && return 0
  ROOT="$(resolve_root 2>/dev/null)" || return 1
  PROJECT_KEY="$(project_key "$ROOT")"
  PROJECT_STATE="$WOLFMUX_DATA/state/$PROJECT_KEY"
}

# store_backend_ready — dies with a clear message when the backend this project is set to
# is missing what it needs, naming the switch to the other one.
store_backend_ready() {
  case "$(store_kind)" in
    native) _store_sqlite_ok || die "store: sqlite3 ${WOLFMUX_SQLITE_MIN_MINOR:+3.$WOLFMUX_SQLITE_MIN_MINOR}+ required for the native store (found: ${SQLITE_BIN:-none}); the other backend is WOLFMUX_STORE=beads" ;;
    beads) [ -n "$BD_BIN" ] || die "Beads (bd) is not installed; this team's store is beads. Switch it: teamctl store native" ;;
  esac
}

# Optional arguments after the body are native contract JSON, routing class, and review target.
store_task_create() {
  case "${3:-}" in [0-4]) ;; *) return 1 ;; esac
  if [ -n "${6:-}" ]; then # a contract: schema 3, native only
    _store_v3 task_create "$@"
    return
  fi
  "store_$(store_kind)_task_create" "$@"
}

store_task_dep_add() { "store_$(store_kind)_task_dep_add" "$@"; }
store_item_json() { "store_$(store_kind)_item_json" "$@"; }
store_tasks_json() { "store_$(store_kind)_tasks_json" "${1:-}" "${2:-}" "${3:-}"; }
store_task_claim() { "store_$(store_kind)_task_claim" "$@"; }

# store_unread_by_recipient — "<recipient><TAB><count>" per line, the most unread first: the
# store holds everyone's mail, so a bare total reads as "yours" (#112).
store_unread_by_recipient() { "store_$(store_kind)_unread_by_recipient"; }

store_task_status() {
  case "${2:-}" in
    open | in_progress | blocked) ;;
    review) return 2 ;; # schema 3: only task_review enters review (contract section 4)
    *) return 1 ;;
  esac
  "store_$(store_kind)_task_status" "$@"
}

# store_task_close <id> <reason> [failed] [actor-identity] [force] — the actor is recorded
# (native) or checked by bd against the assignee (beads); "force" overrides that check and
# bd's blocker check, and only the lead's paths pass it.
store_task_close() {
  case "${3:-}" in "" | failed) ;; *) return 1 ;; esac
  case "${5:-}" in "" | force) ;; *) return 1 ;; esac
  "store_$(store_kind)_task_close" "$@"
}

store_task_note() { "store_$(store_kind)_task_note" "$@"; }
store_msg_create() { "store_$(store_kind)_msg_create" "$@"; }
# store_msg_delete <id> — t80 step 8: takes back a message nobody has seen yet (start's
# --handover-file when the start rolls back). Not a command: nothing else deletes mail.
store_msg_delete() { "store_$(store_kind)_msg_delete" "$@"; }
store_native_msg_delete() {
  local num
  num="$(_store_native_num m "$1")" || return 1
  _sqx "DELETE FROM msg WHERE id=CAST((SELECT j->>'n' FROM p) AS INTEGER);
DELETE FROM event WHERE ref=('m'||(SELECT j->>'n' FROM p));" "$("$JQ_BIN" -cn --arg n "$num" '{n:$n}')" >/dev/null
}
store_beads_msg_delete() { _store_bd delete "$1" --force >/dev/null 2>&1; }
store_inbox_json() { "store_$(store_kind)_inbox_json" "$@"; }
store_msg_read() { "store_$(store_kind)_msg_read" "$@"; }
store_thread_json() { "store_$(store_kind)_thread_json" "$@"; }

store_memory_set() {
  case "${1:-}" in "" | *[!${_WM_LOWER}${_WM_DIGITS}-]*) return 1 ;; esac
  [ "${#1}" -le 64 ] || return 1
  "store_$(store_kind)_memory_set" "$@"
}

store_memory_text() { "store_$(store_kind)_memory_text" "${1:-0}"; }
store_memory_list_json() { "store_$(store_kind)_memory_list_json" "${1:-}"; }
store_memory_forget() { "store_$(store_kind)_memory_forget" "$@"; }

# Schema 3 (docs/superpowers/plans/2026-12-05-schema-3-contract.md): native only. On a Beads
# project each of these says so and returns 78.
_store_v3() { # <name> <args...>
  local name="$1"
  shift
  if [ "$(store_kind)" != native ]; then
    printf 'store: %s needs the native store (teamctl store native)\n' "$name" >&2
    return 78
  fi
  "store_native_$name" "$@"
}
store_task_contract_set() { _store_v3 task_contract_set "$@"; }
store_task_rounds_max_set() { _store_v3 task_rounds_max_set "$@"; }
store_task_contract_json() { _store_v3 task_contract_json "$@"; }
store_task_children_json() { _store_v3 task_children_json "$@"; }
store_task_review() { _store_v3 task_review "$@"; }
store_task_require_opus_review() { _store_v3 task_require_opus_review "$@"; }
store_check_record() { _store_v3 check_record "$@"; }
store_task_checks_json() { _store_v3 task_checks_json "$@"; }
store_task_accept() { _store_v3 task_accept "$@"; }
store_task_reopen() { _store_v3 task_reopen "$@"; }
store_task_unblock() { _store_v3 task_unblock "$@"; }
store_task_stop_block() { _store_v3 task_stop_block "$@"; }
store_task_stop_reset() { _store_v3 task_stop_reset "$@"; }
store_ask_create() { _store_v3 ask_create "$@"; }
store_ask_reply() { _store_v3 ask_reply "$@"; }
store_ask_answer() { _store_v3 ask_answer "$@"; }
store_ask_front_mark() { _store_v3 ask_front_mark "$@"; }
store_ask_lead_answer() { _store_v3 ask_lead_answer "$@"; }
store_ask_default() { _store_v3 ask_default "$@"; }
store_ask_withdraw() { _store_v3 ask_withdraw "$@"; }
store_asks_json() { _store_v3 asks_json "$@"; }
store_clock_set() { _store_v3 clock_set "$@"; }
store_clock_stop() { _store_v3 clock_stop "$@"; }
store_clocks_due_json() { _store_v3 clocks_due_json "$@"; }
store_clock_dispatch() { _store_v3 clock_dispatch "$@"; }
store_clock_fire() { _store_v3 clock_fire "$@"; }
store_clocks_json() { _store_v3 clocks_json "$@"; }
store_event_add() { _store_v3 event_add "$@"; }
store_events_json() { _store_v3 events_json "$@"; }
store_task_msg_since() { _store_v3 task_msg_since "$@"; }

# =======================================================================================
# The native backend: one sqlite3 file per project, $PROJECT_STATE/store.db.
# =======================================================================================

WOLFMUX_SQLITE_MIN_MINOR=38 # 3.38: the ->> operator this backend is built on
SQLITE_BIN="${WOLFMUX_SQLITE_BIN:-}"
if [ -z "$SQLITE_BIN" ]; then
  if [ -x /usr/bin/sqlite3 ]; then SQLITE_BIN=/usr/bin/sqlite3; else SQLITE_BIN="$(command -v sqlite3 2>/dev/null || true)"; fi
fi

store_db() { printf '%s/store.db\n' "$PROJECT_STATE"; }

# _store_sqlite_ok — sqlite3 exists and is 3.38 or newer
_store_sqlite_ok() {
  local v major minor
  [ -n "$SQLITE_BIN" ] && [ -x "$SQLITE_BIN" ] || return 1
  v="$("$SQLITE_BIN" -version 2>/dev/null | /usr/bin/awk '{print $1}')" || return 1
  major="${v%%.*}"
  minor="${v#*.}"
  minor="${minor%%.*}"
  case "$major" in '' | *[!0-9]*) return 1 ;; esac
  case "$minor" in '' | *[!0-9]*) return 1 ;; esac
  [ "$major" -gt 3 ] && return 0
  [ "$major" -eq 3 ] && [ "$minor" -ge "$WOLFMUX_SQLITE_MIN_MINOR" ]
}

# _sq '<single SQL statement>' '<json params>' — the values travel as one JSON document
# (p.j), hex-encoded into a blob literal fed on stdin; the SQL text is always a constant.
# WITH binds to one statement, so this is only for a single statement (a read, or one
# INSERT ... RETURNING). foreign_keys is a per-connection setting, so it is set every call;
# journal_mode is set once in store_native_ensure (it persists in the file) because setting
# it again here would print "wal" ahead of the real result.
_sq() {
  local hex
  hex="$(printf '%s' "$2" | /usr/bin/xxd -p | tr -d '\n')"
  _store_native_exec "$(printf "WITH p(j) AS (SELECT CAST(x'%s' AS TEXT)) %s\n" "$hex" "$1")"
}

# _sqx '<SQL statements>' '<json params>' — several statements, atomic (BEGIN IMMEDIATE ...
# COMMIT). WITH cannot span statements, so the params load into a TEMP TABLE instead.
# changes() reflects the most recently completed mutating statement; a plain SELECT between
# a mutation and a later statement that reads changes() does not disturb it.
_sqx() { _sq_tx "BEGIN IMMEDIATE" "$@"; }

# _sqr '<SQL statements>' '<json params>' — the same for a script that only reads: a plain
# (deferred) BEGIN, so it takes no write lock and, on the WAL file, never waits for a writer.
# The TEMP TABLEs it makes live in the connection's own temp database, not in the file.
_sqr() { _sq_tx "BEGIN" "$@"; }

_sq_tx() { # <begin statement> <SQL statements> <json params>
  local hex
  hex="$(printf '%s' "$3" | /usr/bin/xxd -p | tr -d '\n')"
  _store_native_exec "$(printf "%s;\nCREATE TEMP TABLE p AS SELECT CAST(x'%s' AS TEXT) AS j;\n%s\nCOMMIT;\n" "$1" "$hex" "$2")"
}

# _store_native_run <script> — one sqlite3 run on this project's file. Its stdout goes
# through; its stderr is kept in _STORE_ERR (not printed); returns sqlite3's status.
_store_native_run() {
  local rc
  { _STORE_ERR="$(printf '%s\n' "$1" | "$SQLITE_BIN" -cmd '.timeout 5000' -cmd 'PRAGMA foreign_keys=ON;' "$(store_db)" 2>&1 1>&3 3>&-)"; rc=$?; } 3>&1
  return "$rc"
}

# _store_native_exec <script> — runs a script written for schema 3, in ONE sqlite3 run on a
# version 3 file (the same number of runs as before schema 2 existed). The script is preceded
# by a probe that names a schema 3 column under .bail on: on an older file the probe fails
# before anything else runs, and only then is the upgrade tried. If it cannot be done now (the
# write lock is held, see _STORE_UPGRADE_WAIT_MS), the file keeps its version and this process
# uses the older form of every script (_store_native_old_sql): the same reads and writes as
# before, without the new keys. A script marked "-- v3 only" has no older form: it fails with
# one line. A failed measurement is silent.
#
# "Use the older form" is remembered twice: in shell variables (this shell and the subshells
# it starts later), and in a flag file store.v<form>.<$$> (subshells of $(...) that run before
# the parent learns it, since their variables die with them). A flag older than a minute is not
# trusted: the PID may be another process's by now. When the state folder cannot be written,
# the flag goes to a folder of this user under TMPDIR instead, named after the store file
# (_store_flag_tmp). So a store that stays locked costs one upgrade try a minute, not one per
# call, even when the state folder cannot be written.
_STORE_PROBE="SELECT v3_since FROM meta WHERE 0;"
_STORE_OLD_FORM="" _STORE_OLD_FORM_DB="" _STORE_OLD_FORM_AT=0
_STORE_FLAG_DIR="${TMPDIR:-/tmp}"
_STORE_FLAG_DIR="${_STORE_FLAG_DIR%/}/wolfmux-store.$UID"
_store_flag_tmp() { # <form> <pid or *> — the fallback flag path of this store file (no fork)
  local db
  db="$PROJECT_STATE/store.db"
  printf '%s' "$_STORE_FLAG_DIR/${db//\//%}.v$1.$2"
}
_store_native_old_form() { # sets _STORE_F to 1 or 2 when an older form is remembered, else ""
  local f db p
  _STORE_F=""
  db="$(store_db)"
  if [ -n "$_STORE_OLD_FORM" ] && [ "$_STORE_OLD_FORM_DB" = "$db" ] && [ $((SECONDS - _STORE_OLD_FORM_AT)) -lt 60 ]; then
    _STORE_F="$_STORE_OLD_FORM"
    return 0
  fi
  for f in 1 2; do
    for p in "$PROJECT_STATE/store.v$f.$$" "$_STORE_FLAG_DIR/${db//\//%}.v$f.$$"; do
      [ -f "$p" ] || continue
      if [ -n "$(/usr/bin/find "$p" -mmin -1 2>/dev/null)" ]; then
        _STORE_F="$f"
      else
        /bin/rm -f "$p" 2>/dev/null || true
      fi
    done
  done
  return 0
}
_store_native_remember_form() { # <1|2>
  _STORE_OLD_FORM="$1" _STORE_OLD_FORM_DB="$(store_db)" _STORE_OLD_FORM_AT=$SECONDS
  { : >"$PROJECT_STATE/store.v$1.$$"; } 2>/dev/null && return 0
  { /bin/mkdir -p -m 700 "$_STORE_FLAG_DIR" && : >"$(_store_flag_tmp "$1" $$)"; } 2>/dev/null || true
}
_store_native_forget_forms() { # [<pid>] — remove the fallback flags of this store (all, or one pid's)
  local f p1 p2
  [ -d "$_STORE_FLAG_DIR" ] || return 0
  if [ -n "${1:-}" ]; then
    /bin/rm -f "$(_store_flag_tmp 1 "$1")" "$(_store_flag_tmp 2 "$1")" 2>/dev/null || true
    return 0
  fi
  p1="$(_store_flag_tmp 1 '')" p2="$(_store_flag_tmp 2 '')"
  for f in "$_STORE_FLAG_DIR/"*; do
    case "$f" in "$p1"* | "$p2"*) /bin/rm -f "$f" 2>/dev/null || true ;; esac
  done
}
_store_native_run_old() { # <form> <script>
  case "$2" in
    *"-- v3 only"*)
      # The flag may be stale: another process may have upgraded the file since it was set.
      # Probe once; on a version 3 file forget the older form and run the script as it is.
      if _store_native_run "$_STORE_PROBE"; then
        _STORE_OLD_FORM=""
        /bin/rm -f "$PROJECT_STATE/store.v1.$$" "$PROJECT_STATE/store.v2.$$" 2>/dev/null || true
        _store_native_forget_forms $$
        _store_native_run "$2"
        return
      fi
      _STORE_ERR="store: this needs store schema 3, and the upgrade of $(store_db) could not run now (busy); try again"
      return 1
      ;;
  esac
  _store_native_run "$(_store_native_old_sql "$1" "$2")"
}
_store_native_exec() {
  local script="$1" rc
  _store_native_old_form
  if [ -n "$_STORE_F" ]; then
    _store_native_run_old "$_STORE_F" "$script"
    rc=$?
  else
    _store_native_run "$(printf '.bail on\n%s\n.bail off\n%s' "$_STORE_PROBE" "$script")"
    rc=$?
    case "$_STORE_ERR" in
      *"no such column: v3_since"*)
        if _store_native_upgrade; then
          _store_native_run "$script"
          rc=$?
        else
          case "$_STORE_UPG_V" in 1 | 2) ;; *) _STORE_UPG_V=1 ;; esac
          _store_native_remember_form "$_STORE_UPG_V"
          _store_native_run_old "$_STORE_UPG_V" "$script"
          rc=$?
        fi
        ;;
      *"no such table: meta"*) # not a store (yet): run the script as it was always run
        _store_native_run "$script"
        rc=$?
        ;;
    esac
  fi
  [ -z "$_STORE_ERR" ] || printf '%s\n' "$_STORE_ERR" >&2
  return "$rc"
}

# _store_native_old_sql <form> <script> — the version 2 form (form 2): the schema 3 JSON keys
# removed and every line that ends in " -- v3" dropped; the version 1 form (form 1): also the
# schema 2 keys and every line that ends in " -- v2".
_store_native_old_sql() {
  local sql="$2" line out=""
  sql="${sql//"$_STORE_TASK_V3_KEY"/}"
  sql="${sql//"$_STORE_MSG_V3_KEY"/}"
  if [ "$1" = 1 ]; then
    sql="${sql//"$_STORE_TASK_V2_KEY"/}"
    sql="${sql//"$_STORE_MSG_V2_KEY"/}"
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      *" -- v3") ;;
      *" -- v2") [ "$1" = 1 ] || out="$out$line"$'\n' ;;
      *) out="$out$line"$'\n' ;;
    esac
  done <<EOF
$sql
EOF
  printf '%s' "$out"
}

# json_object fragments shared by every query that reads a task or a message row. The
# surrounding query must alias the table "task" or "msg".
# The schema 2 and 3 keys are kept apart, so _store_native_old_sql can take them out again.
_STORE_TASK_V2_KEY=",'status_since',task.status_since"
_STORE_MSG_V2_KEY=",'task_id',COALESCE('t'||msg.task_id,'')"
_STORE_TASK_V3_KEY=",'done_when',json(task.done_when),'checks',json(task.checks),'evidence',task.evidence,'authority',task.authority,'review_within',task.review_within,'rounds_max',task.rounds_max,'rounds',task.rounds,'budget_tokens',task.budget_tokens,'parent',task.parent,'reported_sha',task.reported_sha,'reported_at',task.reported_at,'accepted_by',task.accepted_by,'accepted_at',task.accepted_at,'accept_override',task.accept_override,'stop_blocks',task.stop_blocks,'last_verify',json((SELECT json_object('id','v'||cr.id,'sha',cr.sha,'passed',json(CASE cr.passed WHEN 1 THEN 'true' ELSE 'false' END),'at',cr.at,'actor',cr.actor) FROM check_run cr WHERE cr.task_id=task.id AND cr.kind='verify' ORDER BY cr.id DESC LIMIT 1))"
_STORE_ASK_JSON="json_object('tier',a.tier,'task',COALESCE('t'||a.task_id,''),'default',a.default_text,'within',a.within_min,'due_at',a.due_at,'state',a.state,'answer',COALESCE('m'||a.answer_msg_id,''),'answered_by',a.answered_by,'answered_at',a.answered_at,'defaulted_at',a.defaulted_at,
  'withdrawal',json(CASE WHEN a.state='withdrawn' THEN (
    SELECT json_object('by',e.actor,'at',e.at,'reason',CASE WHEN json_valid(e.detail) THEN e.detail->>'reason' END)
    FROM event e WHERE e.kind='ask_withdraw' AND e.ref='m'||a.msg_id LIMIT 1
  ) END))"
_STORE_MSG_V3_KEY=",'ask',json((SELECT ${_STORE_ASK_JSON} FROM ask a WHERE a.msg_id=msg.id))"
# task_create is written in the same transaction as the task. Old creation events
# have empty detail, and all supported schema versions can read this event.
_STORE_TASK_ROUTE="(SELECT CASE WHEN json_valid(e.detail) THEN e.detail ELSE '{}' END FROM event e WHERE e.kind='task_create' AND e.ref='t'||task.id LIMIT 1)"
_STORE_OPUS_REVIEW_REQUIRED="EXISTS(SELECT 1 FROM event e WHERE e.kind='opus_review_required' AND e.ref='t'||task.id)"
_STORE_TASK_JSON="json_object('id','t'||task.id,'issue_type','task','title',task.title,'description',task.description,'status',task.status,'priority',task.priority,'assignee',task.assignee,'created_by',task.created_by,'created_at',task.created_at,'updated_at',task.updated_at${_STORE_TASK_V2_KEY}${_STORE_TASK_V3_KEY},'class',COALESCE(${_STORE_TASK_ROUTE}->>'class',''),'review_of',COALESCE(${_STORE_TASK_ROUTE}->>'review_of',''),'opus_review_required',json(CASE WHEN ${_STORE_OPUS_REVIEW_REQUIRED} THEN 'true' ELSE 'false' END),'reply_to','','notes',task.notes,'blocked_by',json((SELECT COALESCE(json_group_array(bx),'[]') FROM (SELECT 't'||d.blocker_id AS bx FROM task_dep d JOIN task b ON b.id=d.blocker_id WHERE d.task_id=task.id AND b.status<>'closed' ORDER BY d.blocker_id))))"
_STORE_MSG_JSON="json_object('id','m'||msg.id,'issue_type','message','title',msg.subject,'description',msg.body,'status',msg.status,'priority',2,'assignee',msg.recipient,'created_by',msg.sender,'created_at',msg.created_at,'updated_at',msg.updated_at,'reply_to',COALESCE('m'||msg.reply_to,'')${_STORE_MSG_V2_KEY}${_STORE_MSG_V3_KEY},'notes','')"

_STORE_SCHEMA_SQL="
PRAGMA journal_mode=WAL;
BEGIN IMMEDIATE;
CREATE TABLE IF NOT EXISTS meta(schema_version INTEGER NOT NULL);
INSERT INTO meta(schema_version) SELECT 1 WHERE NOT EXISTS(SELECT 1 FROM meta);
CREATE TABLE IF NOT EXISTS task(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  title TEXT NOT NULL DEFAULT '',
  description TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT 'open',
  priority INTEGER NOT NULL DEFAULT 2,
  assignee TEXT NOT NULL DEFAULT '',
  created_by TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  notes TEXT NOT NULL DEFAULT '',
  close_reason TEXT NOT NULL DEFAULT '',
  failed INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS task_dep(
  task_id INTEGER NOT NULL REFERENCES task(id),
  blocker_id INTEGER NOT NULL REFERENCES task(id),
  PRIMARY KEY(task_id, blocker_id)
);
CREATE TABLE IF NOT EXISTS msg(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  sender TEXT NOT NULL DEFAULT '',
  recipient TEXT NOT NULL DEFAULT '',
  subject TEXT NOT NULL DEFAULT '',
  body TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT 'open',
  reply_to INTEGER REFERENCES msg(id),
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS memory(
  key TEXT PRIMARY KEY,
  text TEXT NOT NULL,
  author TEXT NOT NULL DEFAULT '',
  updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS event(
  at TEXT NOT NULL, actor TEXT NOT NULL DEFAULT '', kind TEXT NOT NULL, ref TEXT NOT NULL DEFAULT '', detail TEXT NOT NULL DEFAULT ''
);
CREATE TABLE IF NOT EXISTS migrated(
  old_id TEXT PRIMARY KEY, new_id TEXT NOT NULL, kind TEXT NOT NULL, migrated_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_task_assignee_status ON task(assignee, status);
CREATE INDEX IF NOT EXISTS idx_msg_recipient_status ON msg(recipient, status);
COMMIT;
"

# Schema 2 (release 1, measure). The version 1 text above stays as it is: a new store is
# created as version 1 and then upgraded, so every store takes the one same path.
#
# The two triggers write one `status` event for every change of a task's status, whoever
# makes it (this code, the Beads-to-native migration, or an older release still running on
# the upgraded file), and keep task.status_since. Event `at` has one-second resolution
# (now_iso), so several events of one task often share it: every reader of status history
# must order by event.rowid, never by `at`. A status written again unchanged (a claim of a
# task already held, a close of a closed task) adds no event and does not move status_since.
# changes() and last_insert_rowid() in the callers still report their own statement: rows
# written by a trigger count in neither.
_STORE_V2_STEPS="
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
"

# Schema 3 (releases 2 to 5; the contract is docs/superpowers/plans/2026-12-05-schema-3-contract.md).
# Additive only. New task columns, three new tables, four triggers:
# - trg_task_contract_guard: a contract column may change only with contract_by set to an
#   identity that is not the task's assignee (every writer of this file sets it to its actor),
#   so the worker of a task can never store a change to its own contract.
# - trg_task_v3_status: on every status change the stop gate count goes back to 0, and the
#   clocks that belonged to the old status stop (all of the task's clocks when it closes).
# - trg_ask_answer: a reply from the ask's recipient to its asker answers an open question.
# - trg_ask_state: a question that is no longer open stops its question clock.
# Event order: by rowid (see schema 2).
_STORE_V3_STEPS="
ALTER TABLE task ADD COLUMN done_when TEXT NOT NULL DEFAULT '[]';
ALTER TABLE task ADD COLUMN checks TEXT NOT NULL DEFAULT '[]';
ALTER TABLE task ADD COLUMN evidence TEXT NOT NULL DEFAULT '';
ALTER TABLE task ADD COLUMN authority TEXT NOT NULL DEFAULT 'act';
ALTER TABLE task ADD COLUMN review_within INTEGER;
ALTER TABLE task ADD COLUMN rounds_max INTEGER NOT NULL DEFAULT 3;
ALTER TABLE task ADD COLUMN rounds INTEGER NOT NULL DEFAULT 0;
ALTER TABLE task ADD COLUMN budget_tokens INTEGER;
ALTER TABLE task ADD COLUMN parent TEXT NOT NULL DEFAULT '';
ALTER TABLE task ADD COLUMN contract_by TEXT NOT NULL DEFAULT '';
ALTER TABLE task ADD COLUMN contract_at TEXT NOT NULL DEFAULT '';
ALTER TABLE task ADD COLUMN reported_sha TEXT NOT NULL DEFAULT '';
ALTER TABLE task ADD COLUMN reported_at TEXT NOT NULL DEFAULT '';
ALTER TABLE task ADD COLUMN accepted_by TEXT NOT NULL DEFAULT '';
ALTER TABLE task ADD COLUMN accepted_at TEXT NOT NULL DEFAULT '';
ALTER TABLE task ADD COLUMN accept_override TEXT NOT NULL DEFAULT '';
ALTER TABLE task ADD COLUMN stop_blocks INTEGER NOT NULL DEFAULT 0;
ALTER TABLE meta ADD COLUMN v3_since TEXT NOT NULL DEFAULT '';
CREATE TABLE check_run(id INTEGER PRIMARY KEY AUTOINCREMENT, task_id INTEGER NOT NULL REFERENCES task(id), kind TEXT NOT NULL, sha TEXT NOT NULL, actor TEXT NOT NULL, at TEXT NOT NULL, passed INTEGER NOT NULL, results TEXT NOT NULL);
CREATE INDEX idx_check_run_task ON check_run(task_id, id);
CREATE TABLE ask(msg_id INTEGER PRIMARY KEY REFERENCES msg(id), asker TEXT NOT NULL, recipient TEXT NOT NULL, task_id INTEGER REFERENCES task(id), tier TEXT NOT NULL DEFAULT 'propose', default_text TEXT NOT NULL DEFAULT '', within_min INTEGER, due_at TEXT NOT NULL DEFAULT '', state TEXT NOT NULL DEFAULT 'open', answer_msg_id INTEGER REFERENCES msg(id), answered_by TEXT NOT NULL DEFAULT '', answered_at TEXT NOT NULL DEFAULT '', defaulted_at TEXT NOT NULL DEFAULT '');
CREATE INDEX idx_ask_state_due ON ask(state, due_at);
CREATE TABLE clock(id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, ref TEXT NOT NULL, owner TEXT NOT NULL, up TEXT NOT NULL DEFAULT '', started_at TEXT NOT NULL, stage1_at TEXT NOT NULL, stage2_at TEXT NOT NULL DEFAULT '', level INTEGER NOT NULL DEFAULT 0, fired1_at TEXT NOT NULL DEFAULT '', fired2_at TEXT NOT NULL DEFAULT '', stopped_at TEXT NOT NULL DEFAULT '', stop_why TEXT NOT NULL DEFAULT '');
CREATE UNIQUE INDEX idx_clock_open ON clock(kind, ref) WHERE stopped_at='';
CREATE INDEX idx_clock_due ON clock(stopped_at, stage1_at);
CREATE TRIGGER trg_task_contract_guard BEFORE UPDATE OF done_when, checks, evidence, authority, review_within, rounds_max, budget_tokens, parent ON task
WHEN NEW.contract_by='' OR NEW.contract_by=NEW.assignee BEGIN
  SELECT RAISE(ABORT, 'contract change refused: by the task''s assignee, or with no actor');
END;
CREATE TRIGGER trg_task_v3_status AFTER UPDATE OF status ON task WHEN OLD.status<>NEW.status BEGIN
  UPDATE task SET stop_blocks=0 WHERE id=NEW.id AND stop_blocks<>0;
  INSERT INTO event(at,actor,kind,ref,detail) SELECT NEW.updated_at, '', 'clock_stop', 'c'||c.id, json_object('kind',c.kind,'ref',c.ref,'why','status '||OLD.status||'->'||NEW.status) FROM clock c
    WHERE c.stopped_at='' AND c.ref='t'||NEW.id AND (NEW.status='closed' OR c.kind=(CASE OLD.status WHEN 'review' THEN 'review' WHEN 'blocked' THEN 'blocked' WHEN 'in_progress' THEN 'quiet' WHEN 'open' THEN 'handoff' ELSE '' END)) ORDER BY c.id;
  UPDATE clock SET stopped_at=NEW.updated_at, stop_why='status '||OLD.status||'->'||NEW.status
    WHERE stopped_at='' AND ref='t'||NEW.id AND (NEW.status='closed' OR kind=(CASE OLD.status WHEN 'review' THEN 'review' WHEN 'blocked' THEN 'blocked' WHEN 'in_progress' THEN 'quiet' WHEN 'open' THEN 'handoff' ELSE '' END));
END;
CREATE TRIGGER trg_ask_answer AFTER INSERT ON msg WHEN NEW.reply_to IS NOT NULL BEGIN
  INSERT INTO event(at,actor,kind,ref,detail) SELECT NEW.created_at, NEW.sender, 'ask_answer', 'm'||a.msg_id, json_object('reply','m'||NEW.id) FROM ask a
    WHERE a.msg_id=NEW.reply_to AND a.state='open' AND a.recipient=NEW.sender AND a.asker=NEW.recipient;
  UPDATE ask SET state='answered', answer_msg_id=NEW.id, answered_by=NEW.sender, answered_at=NEW.created_at
    WHERE msg_id=NEW.reply_to AND state='open' AND recipient=NEW.sender AND asker=NEW.recipient;
END;
CREATE TRIGGER trg_ask_state AFTER UPDATE OF state ON ask WHEN OLD.state='open' AND NEW.state<>'open' BEGIN
  INSERT INTO event(at,actor,kind,ref,detail) SELECT strftime('%Y-%m-%dT%H:%M:%SZ','now'), '', 'clock_stop', 'c'||c.id, json_object('kind',c.kind,'ref',c.ref,'why',NEW.state) FROM clock c
    WHERE c.stopped_at='' AND c.kind='question' AND c.ref='m'||NEW.msg_id;
  UPDATE clock SET stopped_at=strftime('%Y-%m-%dT%H:%M:%SZ','now'), stop_why=NEW.state WHERE stopped_at='' AND kind='question' AND ref='m'||NEW.msg_id;
END;
UPDATE meta SET schema_version=3, v3_since=strftime('%Y-%m-%dT%H:%M:%SZ','now');
"

# _store_native_upgrade — schema 1 or 2 to 3. Called only when a script's probe (see
# _store_native_exec) or store_native_ensure has just found an older file, so a version 3
# store never comes here and is never written by it. There is no marker file: the probe asks
# the file itself. The version is read first; a version 1 file takes the schema 2 and 3 steps
# in ONE transaction (no reader ever sees it at version 2), a version 2 file the schema 3 steps.
# Two processes upgrading at once: BEGIN IMMEDIATE lets one in; the other then fails on its
# first ALTER, -bail ends it, its whole transaction rolls back, and it reads version 3. The
# write lock is waited for _STORE_UPGRADE_WAIT_MS at most, not the usual 5 s: an upgrade that
# cannot run now is not worth slowing a call for. Returns 0 when the file is version 3 or
# later afterwards, else 1 (busy, or not a store yet) with _STORE_UPG_V set to the version it
# read (empty when it read none). Prints nothing.
_STORE_UPGRADE_WAIT_MS=1000
_store_native_v() { "$SQLITE_BIN" -cmd ".timeout $_STORE_UPGRADE_WAIT_MS" "$1" 'SELECT schema_version FROM meta;' 2>/dev/null || true; }
# _store_native_version <db> — meta.schema_version, or nothing (no file, a half-made file, busy).
# Read by tokens.sh; never upgrades.
_store_native_version() { _store_native_v "$1"; }
_store_native_upgrade() {
  local db v f steps=""
  db="$(store_db)"
  _STORE_UPG_V=""
  v="$(_store_native_v "$db")"
  case "$v" in
    1) steps="$_STORE_V2_STEPS$_STORE_V3_STEPS" ;;
    2) steps="$_STORE_V3_STEPS" ;;
    '' | *[!0-9]*) return 1 ;;
  esac
  if [ -n "$steps" ]; then
    printf 'BEGIN IMMEDIATE;\n%s\nCOMMIT;\n' "$steps" | "$SQLITE_BIN" -bail -cmd ".timeout $_STORE_UPGRADE_WAIT_MS" "$db" >/dev/null 2>&1 || true
    v="$(_store_native_v "$db")"
  fi
  case "$v" in '' | *[!0-9]*) return 1 ;; esac
  _STORE_UPG_V="$v"
  [ "$v" -ge 3 ] || return 1
  # processes that could not upgrade earlier: their "use the older form" flags are stale now
  for f in "$PROJECT_STATE"/store.v1.* "$PROJECT_STATE"/store.v2.*; do
    [ ! -e "$f" ] || /bin/rm -f "$f" 2>/dev/null || true
  done
  _store_native_forget_forms
  _STORE_OLD_FORM=""
  return 0
}

# store_native_ensure — create the file and schema; idempotent. Several processes doing
# this at once on a brand-new file can still race the one-time WAL conversion itself
# ("database is locked", not covered by .timeout the way an ordinary busy wait is), so a
# failure here is retried rather than trusted as real on the first try. The schema 2 probe
# runs last in the same sqlite3 run; only a version 1 file costs more (the upgrade). An
# upgrade that cannot run now leaves a usable version 1 store; the next call tries again.
store_native_ensure() {
  _store_sqlite_ok || die "store: sqlite3 ${WOLFMUX_SQLITE_MIN_MINOR:+3.$WOLFMUX_SQLITE_MIN_MINOR}+ required for the native store (found: ${SQLITE_BIN:-none}); the other backend is WOLFMUX_STORE=beads"
  /bin/mkdir -p "$PROJECT_STATE"
  local tries=0 err f
  # flags of this process are re-learnt below; flags of processes gone for a day are removed
  for f in "$PROJECT_STATE"/store.v1.* "$PROJECT_STATE"/store.v2.*; do
    [ -e "$f" ] || continue
    case "$f" in
      *".$$") /bin/rm -f "$f" 2>/dev/null || true ;;
      *) [ -z "$(/usr/bin/find "$f" -mtime +0 2>/dev/null)" ] || /bin/rm -f "$f" 2>/dev/null || true ;;
    esac
  done
  _store_native_forget_forms $$
  _STORE_OLD_FORM=""
  while :; do
    err="$(printf '%s\n%s\n' "$_STORE_SCHEMA_SQL" "$_STORE_PROBE" | "$SQLITE_BIN" -cmd '.timeout 5000' "$(store_db)" 2>&1 >/dev/null)"
    case "$err" in
      "") return 0 ;;
      *"no such column: v3_since"*)
        # sqlite3 names the line of every error it reports ("Parse error near line 52: ...",
        # "Runtime error near line 3: ..."): a second "near line" is a second error
        case "${err#*near line}" in
          *"near line"*) ;; # another error besides the probe's: retry as for any failure
          *) # the probe's error is the only one: the schema is in place, at version 1
            if ! _store_native_upgrade; then
              case "$_STORE_UPG_V" in 1 | 2) _store_native_remember_form "$_STORE_UPG_V" ;; esac
            fi
            return 0
            ;;
        esac
        ;;
    esac
    tries=$((tries + 1))
    if [ "$tries" -ge 20 ]; then
      printf '%s\n' "$err" >&2
      return 1
    fi
    sleep 0.1
  done
}

# --- ids: t<number> and m<number> ------------------------------------------------------
# _store_native_num <prefix char> <id> — prints the digits after the prefix, or fails
_store_native_num() {
  local id="$2" num
  case "$id" in
    "$1"[0-9]*) num="${id#?}" ;;
    *) return 1 ;;
  esac
  case "$num" in '' | *[!0-9]*) return 1 ;; esac
  printf '%s\n' "$num"
}

store_native_item_json() {
  local id="$1" num
  if num="$(_store_native_num t "$id" 2>/dev/null)"; then
    store_native_task_item_json "$num"
  elif num="$(_store_native_num m "$id" 2>/dev/null)"; then
    store_native_msg_item_json "$num"
  else
    return 1
  fi
}

store_native_task_item_json() {
  local out
  out="$(_sq "SELECT ${_STORE_TASK_JSON} FROM task WHERE task.id=(SELECT CAST(j->>'num' AS INTEGER) FROM p);" \
    "$("$JQ_BIN" -cn --arg num "$1" '{num:$num}')")"
  [ -n "$out" ] || return 1
  printf '%s\n' "$out"
}

store_native_msg_item_json() {
  local out
  out="$(_sq "SELECT ${_STORE_MSG_JSON} FROM msg WHERE msg.id=(SELECT CAST(j->>'num' AS INTEGER) FROM p);" \
    "$("$JQ_BIN" -cn --arg num "$1" '{num:$num}')")"
  [ -n "$out" ] || return 1
  printf '%s\n' "$out"
}

store_native_task_create() {
  local creator="$1" assignee="$2" priority="$3" title="$4" body="$5" out
  if [ -n "${6:-}" ]; then
    _store_native_task_create_contract "$@"
    return
  fi
  out="$(_sqx "
INSERT INTO task(title,description,status,priority,assignee,created_by,created_at,updated_at)
SELECT j->>'title', j->>'body', 'open', CAST(j->>'priority' AS INTEGER), j->>'assignee', j->>'creator', j->>'now', j->>'now' FROM p;
SELECT 't'||last_insert_rowid();
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'creator', 'task_create', 't'||last_insert_rowid(), j->>'route' FROM p;" \
    "$("$JQ_BIN" -cn --arg creator "$creator" --arg assignee "$assignee" --arg priority "$priority" --arg title "$title" --arg body "$body" --arg now "$(now_iso)" --arg class "${7:-}" --arg target "${8:-}" \
      '{creator:$creator,assignee:$assignee,priority:$priority,title:$title,body:$body,now:$now,route:(if $class=="" then "" else {class:$class,review_of:$target} end)}')")" || return 1
  [ -n "$out" ] || return 1
  printf '%s\n' "$out"
}

store_native_task_dep_add() {
  local tnum bnum
  tnum="$(_store_native_num t "$1")" || return 1
  bnum="$(_store_native_num t "$2")" || return 1
  _sqx "INSERT OR IGNORE INTO task_dep(task_id,blocker_id) SELECT CAST(j->>'t' AS INTEGER), CAST(j->>'b' AS INTEGER) FROM p;" \
    "$("$JQ_BIN" -cn --arg t "$tnum" --arg b "$bnum" '{t:$t,b:$b}')" >/dev/null
}

store_native_tasks_json() {
  local assignee="${1:-}" statuses="${2:-}" out
  out="$(_sqr "SELECT COALESCE((SELECT json_group_array(json(x)) FROM (
    SELECT ${_STORE_TASK_JSON} AS x FROM task
    WHERE ((SELECT j->>'assignee' FROM p)='' OR task.assignee=(SELECT j->>'assignee' FROM p))
      AND ((SELECT j->>'statuses' FROM p)='' OR (','||(SELECT j->>'statuses' FROM p)||',') LIKE ('%,'||task.status||',%'))
    ORDER BY task.priority ASC, task.created_at ASC, task.id ASC)), '[]');" \
    "$("$JQ_BIN" -cn --arg assignee "$assignee" --arg statuses "$statuses" '{assignee:$assignee,statuses:$statuses}')")" || return 1
  [ -n "$out" ] || return 1
  printf '%s\n' "$out"
}

# store_native_task_claim <id> <identity> — atomic: WHERE already restricts the update to a
# claimable row, so a matched row IS the claim; changes() (via the row-count check below)
# tells the caller whether it happened. Ten processes racing all BEGIN IMMEDIATE on the same
# file: exactly one UPDATE sees status='open' before the others see it as 'in_progress'.
store_native_task_claim() {
  local num out
  num="$(_store_native_num t "$1")" || return 1
  out="$(_sqx "
UPDATE task SET status='in_progress', assignee=(SELECT j->>'identity' FROM p), updated_at=(SELECT j->>'now' FROM p)
WHERE id=(SELECT CAST(j->>'num' AS INTEGER) FROM p)
  AND ( (status='open' AND (assignee='' OR assignee=(SELECT j->>'identity' FROM p)))
     OR (status='in_progress' AND assignee=(SELECT j->>'identity' FROM p)) );
SELECT changes();
INSERT INTO event(at,actor,kind,ref,detail) SELECT (SELECT j->>'now' FROM p), (SELECT j->>'identity' FROM p), 'task_claim', 't'||(SELECT j->>'num' FROM p), '' FROM p WHERE changes()=1;" \
    "$("$JQ_BIN" -cn --arg num "$num" --arg identity "$2" --arg now "$(now_iso)" '{num:$num,identity:$identity,now:$now}')")"
  [ "$out" = "1" ]
}

# A task in review (schema 3) leaves it only by task_reopen, task_accept or task_close: exit 5.
store_native_task_status() {
  local num out
  num="$(_store_native_num t "$1")" || return 1
  out="$(_sqx "
UPDATE task SET status=(SELECT j->>'status' FROM p), updated_at=(SELECT j->>'now' FROM p) WHERE id=(SELECT CAST(j->>'num' AS INTEGER) FROM p) AND status<>'review';
INSERT INTO event(at,actor,kind,ref,detail) SELECT (SELECT j->>'now' FROM p), '', 'task_status', 't'||(SELECT j->>'num' FROM p), (SELECT j->>'status' FROM p) FROM p WHERE changes()=1;
SELECT 'rc=5' FROM task WHERE id=(SELECT CAST(j->>'num' AS INTEGER) FROM p) AND status='review';" \
    "$("$JQ_BIN" -cn --arg num "$num" --arg status "$2" --arg now "$(now_iso)" '{num:$num,status:$status,now:$now}')")" || return 1
  [ "$out" != "rc=5" ] || return 5
}

# A task in review (schema 3) is not closed here by anybody, the lead's force included: exit 8, the
# task stays in review (t53 #8). It leaves review by store_task_accept (with or without an override)
# or by store_task_reopen, after which a close works again. A team with review-gate off never puts a
# task in review, so its closes are unchanged.
store_native_task_close() {
  local num failed=0 out
  num="$(_store_native_num t "$1")" || return 1
  [ "${3:-}" = "failed" ] && failed=1
  out="$(_sqx "
UPDATE task SET status='closed', close_reason=(SELECT j->>'reason' FROM p), failed=(SELECT CAST(j->>'failed' AS INTEGER) FROM p), updated_at=(SELECT j->>'now' FROM p)
  WHERE id=(SELECT CAST(j->>'num' AS INTEGER) FROM p) AND status<>'review'
    AND ((SELECT j->>'failed' FROM p)='1' OR NOT (${_STORE_OPUS_REVIEW_REQUIRED}));
INSERT INTO event(at,actor,kind,ref,detail) SELECT (SELECT j->>'now' FROM p), (SELECT j->>'actor' FROM p), 'task_close', 't'||(SELECT j->>'num' FROM p), (SELECT j->>'reason' FROM p) FROM p WHERE changes()=1;
SELECT CASE WHEN status='review' THEN 'rc=8' WHEN ${_STORE_OPUS_REVIEW_REQUIRED} AND (SELECT j->>'failed' FROM p)='0' THEN 'rc=9' END
  FROM task WHERE id=(SELECT CAST(j->>'num' AS INTEGER) FROM p);" \
    "$("$JQ_BIN" -cn --arg num "$num" --arg reason "$2" --arg failed "$failed" --arg actor "${4:-}" --arg now "$(now_iso)" '{num:$num,reason:$reason,failed:$failed,actor:$actor,now:$now}')")" || return 1
  [ "$out" != "rc=8" ] || return 8
  [ "$out" != "rc=9" ] || return 9
}

# store_native_task_note <id> <author> <text> — appended with author and time, in one TEXT
# column (not a side table): no row order to keep straight, no ambiguity to resolve later.
store_native_task_note() {
  local num line
  num="$(_store_native_num t "$1")" || return 1
  line="$(printf '%s %s: %s' "$2" "$(now_iso)" "$3")"
  _sqx "
UPDATE task SET notes=(CASE WHEN notes='' THEN (SELECT j->>'line' FROM p) ELSE notes||char(10)||(SELECT j->>'line' FROM p) END), updated_at=(SELECT j->>'now' FROM p) WHERE id=(SELECT CAST(j->>'num' AS INTEGER) FROM p);
INSERT INTO event(at,actor,kind,ref,detail) SELECT (SELECT j->>'now' FROM p), (SELECT j->>'author' FROM p), 'task_note', 't'||(SELECT j->>'num' FROM p), '' FROM p WHERE changes()=1;" \
    "$("$JQ_BIN" -cn --arg num "$num" --arg line "$line" --arg author "$2" --arg now "$(now_iso)" '{num:$num,line:$line,author:$author,now:$now}')" >/dev/null
}

# store_native_msg_create <sender> <recipient> <subject> <body> [reply_to] — reply_to may name
# a message (m<n>: threaded under it, and it inherits that message's task id) or a TASK (t<n>:
# a worker's report replies to the task it is about; the message is linked to the task when
# that task exists, and threads under nothing). Anything else is dropped rather than failing
# the whole send. A message to the human also writes one msg_human event in the same
# transaction, naming the task id or "" — unless the 6th argument is "migrated" (a message
# brought over from Beads by _store_migrate_messages was not sent now, so it is not counted).
store_native_msg_create() {
  local sender="$1" recipient="$2" subject="$3" body="$4" reply_to="${5:-}" rnum="" tnum="" out human to_human=0
  if [ -n "$reply_to" ]; then
    rnum="$(_store_native_num m "$reply_to" 2>/dev/null)" || rnum=""
    tnum="$(_store_native_num t "$reply_to" 2>/dev/null)" || tnum=""
  fi
  # The human is recognised as the rest of wolfmux does: WOLFMUX_HUMAN, normalised by the same
  # rule as lib/inbox.sh:136-138 (which applies it in place when inbox.sh is loaded).
  human="${WOLFMUX_HUMAN:-human}"
  case "$human" in "" | *[!${_WM_LOWER}${_WM_UPPER}${_WM_DIGITS}._-]* | -*) human="human" ;; esac
  [ "$recipient" != "$human" ] || [ "${6:-}" = migrated ] || to_human=1
  # The new message's id is kept in a TEMP TABLE at once: last_insert_rowid() moves with
  # every later insert of this transaction. Lines ending in " -- v2" only write schema 2 data
  # (see _store_native_old_sql) and must each stay one line.
  out="$(_sqx "
INSERT INTO msg(sender,recipient,subject,body,status,reply_to,created_at,updated_at)
SELECT j->>'sender', j->>'recipient', j->>'subject', j->>'body', 'open',
       (CASE WHEN (SELECT j->>'reply_to' FROM p)='' THEN NULL ELSE CAST(j->>'reply_to' AS INTEGER) END),
       j->>'now', j->>'now' FROM p;
CREATE TEMP TABLE nm AS SELECT last_insert_rowid() AS id;
UPDATE msg SET task_id=COALESCE((SELECT t.id FROM task t WHERE (SELECT j->>'tnum' FROM p)<>'' AND t.id=CAST((SELECT j->>'tnum' FROM p) AS INTEGER)), (SELECT m.task_id FROM msg m WHERE (SELECT j->>'reply_to' FROM p)<>'' AND m.id=CAST((SELECT j->>'reply_to' FROM p) AS INTEGER))) WHERE id=(SELECT id FROM nm); -- v2
SELECT 'm'||id FROM nm;
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'sender', 'msg_create', 'm'||(SELECT id FROM nm), '' FROM p;
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'sender', 'msg_human', 'm'||(SELECT id FROM nm), (SELECT COALESCE('t'||task_id,'') FROM msg WHERE id=(SELECT id FROM nm)) FROM p WHERE j->>'to_human'='1'; -- v2" \
    "$("$JQ_BIN" -cn --arg sender "$sender" --arg recipient "$recipient" --arg subject "$subject" --arg body "$body" --arg reply_to "$rnum" --arg tnum "$tnum" --arg to_human "$to_human" --arg now "$(now_iso)" \
      '{sender:$sender,recipient:$recipient,subject:$subject,body:$body,reply_to:$reply_to,tnum:$tnum,to_human:$to_human,now:$now}')")"
  [ -n "$out" ] || return 1
  printf '%s\n' "$out"
}

store_native_inbox_json() {
  local identity="$1" tasks msgs
  tasks="$(store_native_tasks_json "$identity" "open,in_progress,blocked")" || return 1
  msgs="$(_sqr "SELECT COALESCE((SELECT json_group_array(json(x)) FROM (
    SELECT ${_STORE_MSG_JSON} AS x FROM msg WHERE msg.recipient=(SELECT j->>'identity' FROM p) AND msg.status='open' ORDER BY msg.created_at ASC)), '[]');" \
    "$("$JQ_BIN" -cn --arg identity "$identity" '{identity:$identity}')")" || return 1
  [ -n "$msgs" ] || return 1
  "$JQ_BIN" -cn --argjson a "$tasks" --argjson b "$msgs" '$a + $b'
}

store_native_msg_read() {
  local identity="$1" id num
  shift
  for id in "$@"; do
    num="$(_store_native_num m "$id" 2>/dev/null)" || continue
    _sqx "
UPDATE msg SET status='closed', updated_at=(SELECT j->>'now' FROM p) WHERE id=(SELECT CAST(j->>'num' AS INTEGER) FROM p) AND recipient=(SELECT j->>'identity' FROM p) AND status='open';
INSERT INTO event(at,actor,kind,ref,detail) SELECT (SELECT j->>'now' FROM p), (SELECT j->>'identity' FROM p), 'msg_read', 'm'||(SELECT j->>'num' FROM p), '' FROM p WHERE changes()=1;" \
      "$("$JQ_BIN" -cn --arg num "$num" --arg identity "$identity" --arg now "$(now_iso)" '{num:$num,identity:$identity,now:$now}')" >/dev/null
  done
  return 0
}

# store_native_thread_json <id> — the message, what it replies to, and its direct replies.
store_native_thread_json() {
  local num out
  num="$(_store_native_num m "$1")" || return 1
  out="$(_sqr "SELECT COALESCE((SELECT json_group_array(json(x)) FROM (
    SELECT ${_STORE_MSG_JSON} AS x, msg.created_at AS ord FROM msg WHERE msg.id=(SELECT CAST(j->>'num' AS INTEGER) FROM p)
    UNION ALL
    SELECT ${_STORE_MSG_JSON} AS x, msg.created_at AS ord FROM msg WHERE msg.id=(SELECT reply_to FROM msg WHERE id=(SELECT CAST(j->>'num' AS INTEGER) FROM p))
    UNION ALL
    SELECT ${_STORE_MSG_JSON} AS x, msg.created_at AS ord FROM msg WHERE msg.reply_to=(SELECT CAST(j->>'num' AS INTEGER) FROM p)
    ORDER BY ord ASC)), '[]');" \
    "$("$JQ_BIN" -cn --arg num "$num" '{num:$num}')")"
  [ -n "$out" ] && [ "$out" != "[]" ] || return 1
  printf '%s\n' "$out"
}

store_native_memory_set() {
  local key="$1" text="$2" author="$3"
  # "INSERT ... SELECT ... FROM p" directly followed by "ON CONFLICT" does not parse (SQLite
  # reads "FROM p ON ..." as a join); VALUES with scalar subqueries sidesteps that.
  _sqx "
INSERT INTO memory(key,text,author,updated_at) VALUES ((SELECT j->>'key' FROM p), (SELECT j->>'text' FROM p), (SELECT j->>'author' FROM p), (SELECT j->>'now' FROM p))
  ON CONFLICT(key) DO UPDATE SET text=excluded.text, author=excluded.author, updated_at=excluded.updated_at;
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'author', 'memory_set', j->>'key', '' FROM p;" \
    "$("$JQ_BIN" -cn --arg key "$key" --arg text "$text" --arg author "$author" --arg now "$(now_iso)" '{key:$key,text:$text,author:$author,now:$now}')" >/dev/null
}

store_native_memory_list_json() {
  local query="${1:-}" out
  out="$(_sq "SELECT COALESCE((SELECT json_group_array(json_object('key',key,'text',text,'author',author,'updated_at',updated_at)) FROM (
    SELECT * FROM memory WHERE (SELECT j->>'q' FROM p)=''
      OR LOWER(key) LIKE '%'||LOWER((SELECT j->>'q' FROM p))||'%' OR LOWER(text) LIKE '%'||LOWER((SELECT j->>'q' FROM p))||'%'
    ORDER BY updated_at DESC)), '[]');" \
    "$("$JQ_BIN" -cn --arg q "$query" '{q:$q}')")"
  printf '%s\n' "${out:-[]}"
}

# _STORE_MEMORY_TEXT_JQ — whole memories only, in the order given, each one that would not
# fit skipped (never truncated): one oversized note can no longer blank the whole block, as
# stopping at the first misfit did (Riley 6). Both backends' memory_text use it.
_STORE_MEMORY_TEXT_JQ='reduce .[] as $m ("";
  (. + (if .=="" then "" else "\n\n" end) + "### " + $m.key + "\n" + $m.text) as $cand |
  if ($cand|length) <= $max then $cand else . end)'

# store_native_memory_text <max-chars> — whole memories only, newest first, a note that would
# not fit skipped (see _STORE_MEMORY_TEXT_JQ).
store_native_memory_text() {
  local rows
  rows="$(store_native_memory_list_json)"
  printf '%s' "${rows:-[]}" | "$JQ_BIN" -r --argjson max "$1" "$_STORE_MEMORY_TEXT_JQ"
}

store_native_memory_forget() {
  local out
  out="$(_sqx "
DELETE FROM memory WHERE key=(SELECT j->>'key' FROM p);
SELECT changes();
INSERT INTO event(at,actor,kind,ref,detail) SELECT (SELECT j->>'now' FROM p), '', 'memory_forget', (SELECT j->>'key' FROM p), '' FROM p WHERE changes()=1;" \
    "$("$JQ_BIN" -cn --arg key "$1" --arg now "$(now_iso)" '{key:$key,now:$now}')")"
  [ "$out" = "1" ]
}

store_native_unread_count() { _sq "SELECT COUNT(*) FROM msg WHERE status='open';" '{}'; }
store_native_unread_by_recipient() {
  _sq "SELECT recipient || char(9) || COUNT(*) FROM msg WHERE status='open' GROUP BY recipient ORDER BY COUNT(*) DESC, recipient;" '{}'
}

# =======================================================================================
# Schema 3 functions: section 7 of docs/superpowers/plans/2026-12-05-schema-3-contract.md.
# Exit codes (section 2): 0 done, 1 no such item or store failure, 2 invalid input (nothing
# written), 3 nothing to do, 4 actor may not, 5 wrong status, 6 accept refused, 7 round cap.
# Every input is checked in bash and jq first; what needs the file (does the task exist, who is
# its assignee) is checked inside the one transaction that writes, so a call is still one
# sqlite3 run.
# =======================================================================================

# _s3 <sql> <json params> — one schema 3 script, one transaction (_sqx). The script creates a
# TEMP TABLE r with a column c, the exit code, and guards every write with (SELECT c FROM r)=0.
# Prints what the script printed except its last line ("rc=<c>", added here) and returns c.
# The marker below makes a process that fell back to an older form fail with one line (1).
# _s3r is the same for a script that writes nothing (_sqr: no write lock).
_s3() { _s3_run _sqx "$@"; }
_s3r() { _s3_run _sqr "$@"; }
_s3_run() { # <_sqx|_sqr> <sql> <json params>
  local out rc tx="$1"
  shift
  out="$("$tx" "-- v3 only
.bail on
$1
SELECT 'rc='||c FROM r;" "$2")" || return 1
  case "$out" in *rc=*) ;; *) return 1 ;; esac
  rc="${out##*rc=}"
  case "$rc" in '' | *[!0-9]*) return 1 ;; esac
  out="${out%rc=*}"
  out="${out%$'\n'}"
  [ -z "$out" ] || printf '%s\n' "$out"
  return "$rc"
}

# --- input checks ----------------------------------------------------------------------
_s3_iso() { # a real UTC time: no second 60 or more, no hour 24, no 30 February
  local y mo d h mi s dim
  [[ "$1" =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})Z$ ]] || return 1
  y=$((10#${BASH_REMATCH[1]})) mo=$((10#${BASH_REMATCH[2]})) d=$((10#${BASH_REMATCH[3]}))
  h=$((10#${BASH_REMATCH[4]})) mi=$((10#${BASH_REMATCH[5]})) s=$((10#${BASH_REMATCH[6]}))
  [ "$mo" -ge 1 ] && [ "$mo" -le 12 ] && [ "$h" -le 23 ] && [ "$mi" -le 59 ] && [ "$s" -le 59 ] || return 1
  case "$mo" in
    2) if [ $((y % 4)) -eq 0 ] && { [ $((y % 100)) -ne 0 ] || [ $((y % 400)) -eq 0 ]; }; then dim=29; else dim=28; fi ;;
    4 | 6 | 9 | 11) dim=30 ;;
    *) dim=31 ;;
  esac
  [ "$d" -ge 1 ] && [ "$d" -le "$dim" ]
}
_s3_sha() { [[ "$1" =~ ^[0-9a-f]{7,64}$ ]]; }
_s3_int() { # <value> <min> <max>
  [[ "$1" =~ ^[0-9]{1,9}$ ]] || return 1
  [ "$((10#$1))" -ge "$2" ] && [ "$((10#$1))" -le "$3" ]
}
_s3_bytes() { # <text> — its length in bytes
  local LC_ALL=C
  printf '%s\n' "${#1}"
}
_s3_human() { # <identity> — 0 when it is the human, as store_native_msg_create decides
  local human="${WOLFMUX_HUMAN:-human}"
  case "$human" in "" | *[!${_WM_LOWER}${_WM_UPPER}${_WM_DIGITS}._-]* | -*) human="human" ;; esac
  [ "$1" = "$human" ]
}

# The contract keys of 7.1 and their checks. Output: {c, k, keys} or nothing when invalid.
_STORE_CONTRACT_JQ='
def arr(n): type=="array" and length<=50 and all(.[]; type=="string" and length>0 and utf8bytelength<=n);
def int(a;b): type=="number" and .==floor and .>=a and .<=b;
if type=="object" and all(to_entries[]; .key as $k | .value as $v |
  if $k=="done_when" then ($v|arr(2000))
  elif $k=="checks" then ($v|arr(4000)) and all($v[]; explode|any(.==0)|not)
  elif $k=="evidence" then ($v|type=="string" and utf8bytelength<=4000)
  elif $k=="authority" then ($v|type=="string" and IN("act","propose","human"))
  elif $k=="review_within" then ($v==null or ($v|int(1;10080)))
  elif $k=="rounds_max" then ($v|int(1;20))
  elif $k=="budget_tokens" then ($v==null or ($v|int(1000;100000000)))
  elif $k=="parent" then ($v|type=="string" and test("^(|t[0-9]+|[A-Za-z0-9._-]{1,64}:t[0-9]+)$"))
  else false end)
then {c:., k:(","+(keys|join(","))+","), keys:keys} else empty end'
_s3_contract() { # <contract-json> — prints {c,k,keys}, or fails
  local out
  out="$(printf '%s' "$1" | "$JQ_BIN" -c "$_STORE_CONTRACT_JQ" 2>/dev/null)" || return 1
  [ -n "$out" ] || return 1
  printf '%s\n' "$out"
}

# A row "x" that always exists, joined to the task (t) named by p.num: t.id is NULL when the
# task does not exist.
_S3_T="FROM (SELECT 1) x LEFT JOIN task t ON t.id=(SELECT CAST(j->>'num' AS INTEGER) FROM p)"

# The parent check of 7.1, as a condition: true when p.c.parent names a task of this store
# that does not exist, or the task p.num itself or one of its descendants.
_S3_PARENT_BAD="(instr((SELECT j->>'k' FROM p),',parent,')>0 AND (SELECT j->'c'->>'parent' FROM p) GLOB 't[0-9]*' AND (
  NOT EXISTS(SELECT 1 FROM task WHERE id=CAST(substr((SELECT j->'c'->>'parent' FROM p),2) AS INTEGER))
  OR CAST(substr((SELECT j->'c'->>'parent' FROM p),2) AS INTEGER) IN (WITH RECURSIVE d(id) AS (SELECT CAST((SELECT j->>'num' FROM p) AS INTEGER) UNION SELECT k.id FROM task k JOIN d ON k.parent='t'||d.id) SELECT id FROM d)))"

# Writes the keys present in p.c to task tt.id, as p.actor; then the contract_set event.
_S3_CONTRACT_WRITE="
UPDATE task SET
  done_when=CASE WHEN instr((SELECT j->>'k' FROM p),',done_when,')>0 THEN json((SELECT j->'c'->'done_when' FROM p)) ELSE done_when END,
  checks=CASE WHEN instr((SELECT j->>'k' FROM p),',checks,')>0 THEN json((SELECT j->'c'->'checks' FROM p)) ELSE checks END,
  evidence=CASE WHEN instr((SELECT j->>'k' FROM p),',evidence,')>0 THEN (SELECT j->'c'->>'evidence' FROM p) ELSE evidence END,
  authority=CASE WHEN instr((SELECT j->>'k' FROM p),',authority,')>0 THEN (SELECT j->'c'->>'authority' FROM p) ELSE authority END,
  review_within=CASE WHEN instr((SELECT j->>'k' FROM p),',review_within,')>0 THEN (SELECT j->'c'->>'review_within' FROM p) ELSE review_within END,
  rounds_max=CASE WHEN instr((SELECT j->>'k' FROM p),',rounds_max,')>0 THEN (SELECT j->'c'->>'rounds_max' FROM p) ELSE rounds_max END,
  budget_tokens=CASE WHEN instr((SELECT j->>'k' FROM p),',budget_tokens,')>0 THEN (SELECT j->'c'->>'budget_tokens' FROM p) ELSE budget_tokens END,
  parent=CASE WHEN instr((SELECT j->>'k' FROM p),',parent,')>0 THEN (SELECT j->'c'->>'parent' FROM p) ELSE parent END,
  contract_by=(SELECT j->>'actor' FROM p), contract_at=(SELECT j->>'now' FROM p), updated_at=(SELECT j->>'now' FROM p)
WHERE id=(SELECT id FROM tt) AND (SELECT c FROM r)=0;
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'actor', 'contract_set', 't'||(SELECT id FROM tt), json_object('keys',json(j->'keys')) FROM p WHERE (SELECT c FROM r)=0;"

# --- 7.1 contract ----------------------------------------------------------------------
# _store_native_task_create_contract <creator> <assignee> <priority> <title> <body> <contract>
_store_native_task_create_contract() {
  local creator="$1" assignee="$2" cj
  cj="$(_s3_contract "$6")" || return 2
  [ -n "$creator" ] || return 2
  [ -z "$assignee" ] || [ "$creator" != "$assignee" ] || return 4
  _s3 "
CREATE TEMP TABLE r AS SELECT CASE WHEN ${_S3_PARENT_BAD} THEN 2 ELSE 0 END AS c;
INSERT INTO task(title,description,status,priority,assignee,created_by,created_at,updated_at)
SELECT j->>'title', j->>'body', 'open', CAST(j->>'priority' AS INTEGER), j->>'assignee', j->>'actor', j->>'now', j->>'now' FROM p WHERE (SELECT c FROM r)=0;
CREATE TEMP TABLE tt AS SELECT last_insert_rowid() AS id;
SELECT 't'||id FROM tt WHERE (SELECT c FROM r)=0;
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'actor', 'task_create', 't'||(SELECT id FROM tt), j->>'route' FROM p WHERE (SELECT c FROM r)=0;
${_S3_CONTRACT_WRITE}" \
    "$("$JQ_BIN" -cn --arg actor "$creator" --arg assignee "$assignee" --arg priority "$3" --arg title "$4" --arg body "$5" --arg now "$(now_iso)" --argjson cj "$cj" --arg class "${7:-}" --arg target "${8:-}" \
      '{actor:$actor,assignee:$assignee,priority:$priority,title:$title,body:$body,now:$now,route:(if $class=="" then "" else {class:$class,review_of:$target} end),c:$cj.c,k:$cj.k,keys:$cj.keys}')"
}

# store_native_task_contract_set <id> <actor> <contract-json>
store_native_task_contract_set() {
  local num cj
  num="$(_store_native_num t "$1")" || return 2
  [ -n "${2:-}" ] || return 2
  cj="$(_s3_contract "${3:-}")" || return 2
  case "$cj" in *'"keys":[]'*) return 2 ;; esac # {}: nothing to set, no empty event
  _s3 "
CREATE TEMP TABLE r AS SELECT CASE WHEN t.id IS NULL THEN 1 WHEN t.assignee=(SELECT j->>'actor' FROM p) THEN 4
  WHEN t.status IN ('review','closed') THEN 5 WHEN ${_S3_PARENT_BAD} THEN 2 ELSE 0 END AS c ${_S3_T};
CREATE TEMP TABLE tt AS SELECT CAST(j->>'num' AS INTEGER) AS id FROM p;
${_S3_CONTRACT_WRITE}" \
    "$("$JQ_BIN" -cn --arg num "$num" --arg actor "$2" --arg now "$(now_iso)" --argjson cj "$cj" \
      '{num:$num,actor:$actor,now:$now,c:$cj.c,k:$cj.k,keys:$cj.keys}')"
}

# store_native_task_rounds_max_set <id> <actor> <n> <reason>
store_native_task_rounds_max_set() {
  local num
  num="$(_store_native_num t "$1")" || return 2
  [ -n "${2:-}" ] && [ -n "${4:-}" ] && _s3_int "${3:-}" 1 20 || return 2
  [ "$(_s3_bytes "$4")" -le 2000 ] || return 2
  _s3 "
CREATE TEMP TABLE r AS SELECT CASE WHEN t.id IS NULL THEN 1 WHEN t.assignee=(SELECT j->>'actor' FROM p) THEN 4
  WHEN t.status='closed' THEN 5 ELSE 0 END AS c, t.rounds_max AS old ${_S3_T};
UPDATE task SET rounds_max=(SELECT j->>'n' FROM p), contract_by=(SELECT j->>'actor' FROM p), contract_at=(SELECT j->>'now' FROM p), updated_at=(SELECT j->>'now' FROM p)
  WHERE id=(SELECT CAST(j->>'num' AS INTEGER) FROM p) AND (SELECT c FROM r)=0;
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'actor', 'rounds_max_set', 't'||(j->>'num'), json_object('from',(SELECT old FROM r),'to',j->'n','why',j->>'why') FROM p WHERE (SELECT c FROM r)=0;" \
    "$("$JQ_BIN" -cn --arg num "$num" --arg actor "$2" --argjson n "$((10#$3))" --arg why "$4" --arg now "$(now_iso)" '{num:$num,actor:$actor,n:$n,why:$why,now:$now}')"
}

# store_native_task_contract_json <id>
store_native_task_contract_json() {
  local num
  num="$(_store_native_num t "$1")" || return 1
  _s3r "
CREATE TEMP TABLE r AS SELECT CASE WHEN t.id IS NULL THEN 1 ELSE 0 END AS c ${_S3_T};
SELECT json_object('done_when',json(done_when),'checks',json(checks),'evidence',evidence,'authority',authority,'review_within',review_within,
  'rounds_max',rounds_max,'rounds',rounds,'budget_tokens',budget_tokens,'parent',parent,'contract_by',contract_by,'contract_at',contract_at)
  FROM task WHERE id=(SELECT CAST(j->>'num' AS INTEGER) FROM p);" \
    "$("$JQ_BIN" -cn --arg num "$num" '{num:$num}')"
}

# store_native_task_children_json <id> — tasks whose parent is <id>, as store_tasks_json
store_native_task_children_json() {
  local num
  num="$(_store_native_num t "$1")" || return 1
  _s3r "
CREATE TEMP TABLE r AS SELECT CASE WHEN t.id IS NULL THEN 1 ELSE 0 END AS c ${_S3_T};
SELECT COALESCE((SELECT json_group_array(json(x)) FROM (
  SELECT ${_STORE_TASK_JSON} AS x FROM task WHERE task.parent=(SELECT 't'||(j->>'num') FROM p)
  ORDER BY task.priority ASC, task.created_at ASC, task.id ASC)), '[]') WHERE (SELECT c FROM r)=0;" \
    "$("$JQ_BIN" -cn --arg num "$num" '{num:$num}')"
}

# --- 7.2 done, review, verify, accept --------------------------------------------------
# Once a build can run on Sol, every successful close of that task requires Opus approval.
# The marker remains in force if the worker restarts on Opus or the review policy changes.
store_native_task_require_opus_review() {
  local num
  num="$(_store_native_num t "$1")" || return 2
  _s3 "
CREATE TEMP TABLE r AS SELECT CASE WHEN t.id IS NULL THEN 1 WHEN t.assignee<>(SELECT j->>'who' FROM p) THEN 4
  WHEN t.status NOT IN ('open','in_progress') THEN 5 ELSE 0 END AS c ${_S3_T};
INSERT INTO event(at,actor,kind,ref,detail)
  SELECT j->>'now', j->>'who', 'opus_review_required', 't'||(j->>'num'), '' FROM p WHERE (SELECT c FROM r)=0
  AND NOT EXISTS(SELECT 1 FROM event e WHERE e.kind='opus_review_required' AND e.ref='t'||(j->>'num'));" \
    "$("$JQ_BIN" -cn --arg num "$num" --arg who "$2" --arg now "$(now_iso)" '{num:$num,who:$who,now:$now}')"
}

# A closed task can still have a stale accepted_by after a non-review reopen/close.
_STORE_CURRENT_ACCEPT="task.status='closed' AND task.close_reason='accepted' AND task.failed=0 AND task.accepted_by<>''"

# The accepted event for a same-team security child, if any. A parent submission
# binds to this event, so reopening or rejecting the child invalidates the proof.
store_native_security_child_acceptance() {
  local num
  num="$(_store_native_num t "$1")" || return 2
  _s3r "
CREATE TEMP TABLE r AS SELECT CASE WHEN t.id IS NULL THEN 1 ELSE 0 END AS c ${_S3_T};
SELECT MAX(e.rowid) FROM task JOIN event e ON e.ref='t'||task.id AND e.kind='task_accept'
WHERE (SELECT c FROM r)=0 AND task.parent='t'||(SELECT j->>'num' FROM p) AND ${_STORE_CURRENT_ACCEPT}
  AND ${_STORE_TASK_ROUTE}->>'class'='security' AND task.assignee<>(SELECT j->>'lead' FROM p)
  AND CASE WHEN (SELECT j->>'prefix' FROM p)=''
    THEN instr(task.assignee,'.')=0
    ELSE substr(task.assignee,1,length((SELECT j->>'prefix' FROM p)))=(SELECT j->>'prefix' FROM p)
  END;" \
    "$("$JQ_BIN" -cn --arg num "$num" --arg lead "$2" --arg prefix "$3" '{num:$num,lead:$lead,prefix:$prefix}')"
}

# Use with the parent task aliased as t and one bound accepted event ID.
_STORE_SECURITY_CHILD_ACCEPT="
  SELECT e.rowid FROM task JOIN event e ON e.ref='t'||task.id AND e.kind='task_accept'
  WHERE task.parent='t'||t.id AND task.assignee<>t.assignee AND ${_STORE_CURRENT_ACCEPT}
    AND ${_STORE_TASK_ROUTE}->>'class'='security'
    AND e.rowid=(SELECT MAX(rowid) FROM event WHERE ref=e.ref AND kind='task_accept')
"
_STORE_REPORTED_DELEGATION="(SELECT CASE WHEN json_valid(detail) THEN detail->>'delegated_accept' END
  FROM event WHERE kind='task_review' AND ref='t'||t.id ORDER BY rowid DESC LIMIT 1)"

# store_native_task_review <id> <identity> <sha> [<reviewed-build-sha> <model-id> <delegated-accept-event>] — submit as assignee.
# The optional exact SHA comes only from a proven Opus review pane. Bind it to the current
# submission event so reopening and resubmitting the same SHA still requires a fresh review.
store_native_task_review() {
  local num reviewed="${4:-}" model="${5:-}" delegated="${6:-}"
  num="$(_store_native_num t "$1")" || return 2
  [ -n "${2:-}" ] && _s3_sha "${3:-}" || return 2
  if [ -n "$reviewed" ]; then
    [ "${#reviewed}" -eq 40 ] && _s3_sha "$reviewed" && models_parse "$model" && [ "$MP_FAMILY" = opus ] || return 2
  fi
  case "$delegated" in *[!0-9]*) return 2 ;; esac
  _s3 "
CREATE TEMP TABLE build_report AS
  SELECT MAX(reported.rowid) AS event_id FROM task JOIN task build ON 't'||build.id=${_STORE_TASK_ROUTE}->>'review_of'
  JOIN event reported ON reported.kind='task_review' AND reported.ref='t'||build.id
  WHERE task.id=(SELECT CAST(j->>'num' AS INTEGER) FROM p) AND ${_STORE_TASK_ROUTE}->>'class'='review'
    AND build.assignee<>task.assignee AND build.status='review' AND build.reported_sha=(SELECT j->>'reviewed' FROM p);
CREATE TEMP TABLE r AS SELECT CASE WHEN t.id IS NULL THEN 1 WHEN t.assignee<>(SELECT j->>'who' FROM p) THEN 4
  WHEN t.status<>'in_progress' THEN 5
  WHEN (SELECT j->>'reviewed' FROM p)<>'' AND (SELECT event_id FROM build_report) IS NULL THEN 9
  WHEN (SELECT j->>'delegated' FROM p)<>'' AND CAST((SELECT j->>'delegated' FROM p) AS INTEGER) NOT IN (${_STORE_SECURITY_CHILD_ACCEPT}) THEN 10
  ELSE 0 END AS c ${_S3_T};
UPDATE task SET status='review', reported_sha=(SELECT j->>'sha' FROM p), reported_at=(SELECT j->>'now' FROM p), updated_at=(SELECT j->>'now' FROM p)
  WHERE id=(SELECT CAST(j->>'num' AS INTEGER) FROM p) AND (SELECT c FROM r)=0;
INSERT INTO event(at,actor,kind,ref,detail)
  SELECT j->>'now', j->>'who', 'task_review', 't'||(j->>'num'),
    CASE WHEN j->>'delegated'<>'' THEN json_object('sha',j->>'sha','delegated_accept',CAST(j->>'delegated' AS INTEGER))
      WHEN (SELECT event_id FROM build_report) IS NULL THEN json_object('sha',j->>'sha')
      ELSE json_object('sha',j->>'sha','build_report',(SELECT event_id FROM build_report),'reviewed_sha',j->>'reviewed','review_model',j->>'model') END
  FROM p WHERE (SELECT c FROM r)=0;" \
    "$("$JQ_BIN" -cn --arg num "$num" --arg who "$2" --arg sha "$3" --arg reviewed "$reviewed" --arg model "$model" --arg delegated "$delegated" --arg now "$(now_iso)" '{num:$num,who:$who,sha:$sha,reviewed:$reviewed,model:$model,delegated:$delegated,now:$now}')"
}

# The results array of 5.1. Output: "<passed> <n> <failed> <compact results>" or nothing.
_STORE_RESULTS_JQ='if type=="array" and length>=1 and length<=50 and all(.[]; type=="object" and (keys==["cmd","exit","secs","tail"])
  and (.cmd|type=="string") and (.exit|type=="number" and .==floor) and (.secs|type=="number" and .>=0) and (.tail|type=="string"))
then "\(if all(.[]; .exit==0) then 1 else 0 end) \(length) \(map(select(.exit!=0))|length) \(tojson)" else empty end'

# store_native_check_record <id> <actor> <kind> <sha> <passed> <results-json> — prints v<n>
store_native_check_record() {
  local num out ok n failed res
  num="$(_store_native_num t "$1")" || return 2
  [ -n "${2:-}" ] && _s3_sha "${4:-}" || return 2
  case "${3:-}" in done | verify) ;; *) return 2 ;; esac
  case "${5:-}" in 0 | 1) ;; *) return 2 ;; esac
  [ "$(_s3_bytes "${6:-}")" -le 65536 ] || return 2
  out="$(printf '%s' "${6:-}" | "$JQ_BIN" -r "$_STORE_RESULTS_JQ" 2>/dev/null)" || return 2
  [ -n "$out" ] || return 2
  read -r ok n failed res <<<"$out"
  [ "$ok" = "$5" ] || return 2
  _s3 "
CREATE TEMP TABLE r AS SELECT CASE WHEN t.id IS NULL THEN 1 WHEN (SELECT j->>'kind' FROM p)='verify' AND t.assignee=(SELECT j->>'actor' FROM p) THEN 4 ELSE 0 END AS c ${_S3_T};
INSERT INTO check_run(task_id,kind,sha,actor,at,passed,results)
  SELECT CAST(j->>'num' AS INTEGER), j->>'kind', j->>'sha', j->>'actor', j->>'now', CAST(j->>'passed' AS INTEGER), json(j->'res') FROM p WHERE (SELECT c FROM r)=0;
CREATE TEMP TABLE nv AS SELECT last_insert_rowid() AS id;
SELECT 'v'||id FROM nv WHERE (SELECT c FROM r)=0;
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'actor', 'check_run', 't'||(j->>'num'),
  json_object('id','v'||(SELECT id FROM nv),'kind',j->>'kind','sha',j->>'sha','passed',json(CASE j->>'passed' WHEN '1' THEN 'true' ELSE 'false' END),'n',j->'n','failed',j->'failed') FROM p WHERE (SELECT c FROM r)=0;" \
    "$("$JQ_BIN" -cn --arg num "$num" --arg actor "$2" --arg kind "$3" --arg sha "$4" --arg passed "$5" --argjson n "$n" --argjson failed "$failed" --argjson res "$res" --arg now "$(now_iso)" \
      '{num:$num,actor:$actor,kind:$kind,sha:$sha,passed:$passed,n:$n,failed:$failed,res:$res,now:$now}')"
}

# store_native_task_checks_json <id> — every check_run of the task, newest first
store_native_task_checks_json() {
  local num
  num="$(_store_native_num t "$1")" || return 1
  _s3r "
CREATE TEMP TABLE r AS SELECT CASE WHEN t.id IS NULL THEN 1 ELSE 0 END AS c ${_S3_T};
SELECT COALESCE((SELECT json_group_array(json(x)) FROM (
  SELECT json_object('id','v'||id,'kind',kind,'sha',sha,'actor',actor,'at',at,'passed',json(CASE passed WHEN 1 THEN 'true' ELSE 'false' END),'results',json(results)) AS x
  FROM check_run WHERE task_id=(SELECT CAST(j->>'num' AS INTEGER) FROM p) ORDER BY id DESC)), '[]') WHERE (SELECT c FROM r)=0;" \
    "$("$JQ_BIN" -cn --arg num "$num" '{num:$num}')"
}

# A check run cr is on the reported commit of task t: the shorter sha is a prefix of the longer
# (each is 7 to 64 hex characters, checked on the way in), so a short report matches a full verify.
_S3_SAME_SHA="length(cr.sha)>=7 AND length(t.reported_sha)>=7 AND (substr(cr.sha,1,length(t.reported_sha))=t.reported_sha OR substr(t.reported_sha,1,length(cr.sha))=cr.sha)"

# store_native_task_accept <id> <actor> [<override-reason>] — review to closed
store_native_task_accept() {
  local num ov="${3:-}"
  num="$(_store_native_num t "$1")" || return 2
  [ -n "${2:-}" ] || return 2
  [ "$(_s3_bytes "$ov")" -le 2000 ] || return 2
  _s3 "
CREATE TEMP TABLE r AS SELECT CASE WHEN t.id IS NULL THEN 1 WHEN t.assignee=(SELECT j->>'actor' FROM p) THEN 4 WHEN t.status<>'review' THEN 5
  WHEN EXISTS(SELECT 1 FROM event e WHERE e.kind='opus_review_required' AND e.ref='t'||t.id) AND NOT EXISTS(
    SELECT 1 FROM task JOIN event proof ON proof.ref='t'||task.id AND proof.kind='task_review'
    WHERE ${_STORE_CURRENT_ACCEPT} AND task.assignee<>t.assignee
      AND ${_STORE_TASK_ROUTE}->>'class'='review' AND ${_STORE_TASK_ROUTE}->>'review_of'='t'||t.id
      AND proof.rowid=(SELECT MAX(rowid) FROM event WHERE kind='task_review' AND ref=proof.ref)
      AND (proof.detail->>'build_report')=(SELECT MAX(rowid) FROM event WHERE kind='task_review' AND ref='t'||t.id)
      AND proof.detail->>'reviewed_sha'=t.reported_sha AND proof.detail->>'review_model' LIKE 'claude-opus-%'
  ) THEN 9
  WHEN ${_STORE_REPORTED_DELEGATION} IS NOT NULL AND ${_STORE_REPORTED_DELEGATION} NOT IN (${_STORE_SECURITY_CHILD_ACCEPT}) THEN 10
  WHEN t.checks<>'[]' AND (SELECT j->>'ov' FROM p)='' AND NOT EXISTS(SELECT 1 FROM check_run cr WHERE cr.task_id=t.id AND cr.kind='verify' AND cr.passed=1 AND ${_S3_SAME_SHA}) THEN 6
  ELSE 0 END AS c,
  (SELECT MAX(cr.id) FROM check_run cr WHERE cr.task_id=t.id AND cr.kind='verify' AND cr.passed=1 AND ${_S3_SAME_SHA}) AS vid, t.reported_sha AS sha ${_S3_T};
UPDATE task SET status='closed', close_reason='accepted', failed=0, accepted_by=(SELECT j->>'actor' FROM p), accepted_at=(SELECT j->>'now' FROM p),
  accept_override=(SELECT j->>'ov' FROM p), updated_at=(SELECT j->>'now' FROM p)
  WHERE id=(SELECT CAST(j->>'num' AS INTEGER) FROM p) AND (SELECT c FROM r)=0;
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'actor', 'task_accept', 't'||(j->>'num'),
  json_object('sha',(SELECT sha FROM r),'verify',COALESCE('v'||(SELECT vid FROM r),''),'override',j->>'ov') FROM p WHERE (SELECT c FROM r)=0;" \
    "$("$JQ_BIN" -cn --arg num "$num" --arg actor "$2" --arg ov "$ov" --arg now "$(now_iso)" '{num:$num,actor:$actor,ov:$ov,now:$now}')"
}

# store_native_task_reopen <id> <actor> <why> — review or closed to in_progress; prints rounds
store_native_task_reopen() {
  local num
  num="$(_store_native_num t "$1")" || return 2
  [ -n "${2:-}" ] && [ -n "${3:-}" ] || return 2
  [ "$(_s3_bytes "$3")" -le 2000 ] || return 2
  _s3 "
CREATE TEMP TABLE r AS SELECT CASE WHEN t.id IS NULL THEN 1 WHEN t.status NOT IN ('review','closed') THEN 5 WHEN t.rounds>=t.rounds_max THEN 7 ELSE 0 END AS c ${_S3_T};
UPDATE task SET status='in_progress', rounds=rounds+1, accepted_by='', accepted_at='', accept_override='', close_reason='', failed=0, updated_at=(SELECT j->>'now' FROM p)
  WHERE id=(SELECT CAST(j->>'num' AS INTEGER) FROM p) AND (SELECT c FROM r)=0;
SELECT rounds FROM task WHERE id=(SELECT CAST(j->>'num' AS INTEGER) FROM p) AND (SELECT c FROM r)=0;
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'actor', 'task_reopen', 't'||(j->>'num'),
  json_object('round',(SELECT rounds FROM task WHERE id=CAST(j->>'num' AS INTEGER)),'why',j->>'why') FROM p WHERE (SELECT c FROM r)=0;" \
    "$("$JQ_BIN" -cn --arg num "$num" --arg actor "$2" --arg why "$3" --arg now "$(now_iso)" '{num:$num,actor:$actor,why:$why,now:$now}')"
}

# store_native_task_unblock <id> <actor> <why> [<mark>] [<via>] [<touch code>] — blocked to in_progress, with the note,
# the event and the message(s) in ONE transaction: a task that was closed, accepted or sent to review
# since the caller looked stays as it is, and no unblocked task is left whose worker was not told.
#   1 no such task; 2 usage; 5 not blocked; 6 blocked again since <mark>.
# <mark>: the event rowid of the block the caller saw (the newest status event to "blocked"); a time
# would not do, it has seconds only. <why> may be empty (an agent's may).
# Told: the assignee, unless it is the actor. The lead of the assignee's team, when the actor is the
# assignee or the human. Prints one "m<id> <recipient>" line per message.
store_native_task_unblock() {
  local num mark="${4:-}" via="${5:-}" touch="${6:-}" human=0 hname="${WOLFMUX_HUMAN:-human}"
  num="$(_store_native_num t "${1:-}")" || return 2
  [ -n "${2:-}" ] || return 2
  [ "$(_s3_bytes "${3:-}")" -le 65536 ] || return 2
  case "$mark" in *[!0-9]*) return 2 ;; esac
  [ "${#mark}" -le 18 ] || return 2
  case "$via" in "" | map) ;; touch) [ -n "$mark" ] && [ -n "$touch" ] || return 2 ;; *) return 2 ;; esac
  case "$hname" in "" | *[!${_WM_LOWER}${_WM_UPPER}${_WM_DIGITS}._-]* | -*) hname="human" ;; esac
  ! _s3_human "$2" || human=1
  _s3 "
CREATE TEMP TABLE r AS SELECT CASE WHEN t.id IS NULL THEN 1 WHEN t.status<>'blocked' THEN 5
  WHEN (SELECT j->>'mark' FROM p)<>'' AND CAST((SELECT j->>'mark' FROM p) AS INTEGER) IS NOT
    (SELECT MAX(e.rowid) FROM event e WHERE e.kind='status' AND e.ref='t'||t.id AND json_valid(e.detail) AND json_extract(e.detail,'\$.to')='blocked') THEN 6
  ELSE 0 END AS c ${_S3_T};
CREATE TEMP TABLE who AS SELECT t.assignee AS a, p.j->>'actor' AS actor,
  (CASE WHEN instr(t.assignee,'.')>0 AND substr(t.assignee,1,instr(t.assignee,'.')-1)<>(p.j->>'dteam') THEN substr(t.assignee,1,instr(t.assignee,'.')) ELSE '' END)||(p.j->>'lead') AS l
  FROM p JOIN task t ON t.id=CAST(p.j->>'num' AS INTEGER) WHERE (SELECT c FROM r)=0;
CREATE TEMP TABLE tell AS
  SELECT 1 AS n, a AS name FROM who WHERE a<>'' AND a<>actor
  UNION ALL SELECT 2, l FROM who, p WHERE a<>'' AND l<>actor AND l<>a AND a<>((p.j->>'dteam')||'.'||l) AND (a=actor OR p.j->>'human'='1');
UPDATE task SET status='in_progress', updated_at=(SELECT j->>'now' FROM p),
  notes=(CASE WHEN notes='' THEN '' ELSE notes||char(10) END)||(SELECT j->>'line' FROM p)
  WHERE id=(SELECT CAST(j->>'num' AS INTEGER) FROM p) AND (SELECT c FROM r)=0;
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'actor', 'task_unblock', 't'||(j->>'num'),
  CASE WHEN j->>'via'='' THEN json_object('why',j->>'why') WHEN j->>'touch'='' THEN json_object('why',j->>'why','via',j->>'via')
    ELSE json_object('why',j->>'why','via',j->>'via','touch',j->>'touch') END FROM p WHERE (SELECT c FROM r)=0;
CREATE TEMP TABLE was AS SELECT COALESCE(MAX(id),0) AS id FROM msg;
INSERT INTO msg(sender,recipient,subject,body,status,reply_to,created_at,updated_at,task_id)
  SELECT p.j->>'actor', tell.name, 'Unblocked: '||t.title, CASE WHEN p.j->>'why'='' THEN (p.j->>'actor')||' unblocked t'||t.id ELSE p.j->>'why' END,
    'open', NULL, p.j->>'now', p.j->>'now', t.id FROM tell, p JOIN task t ON t.id=CAST(p.j->>'num' AS INTEGER) ORDER BY tell.n;
INSERT INTO event(at,actor,kind,ref,detail) SELECT created_at, sender, 'msg_create', 'm'||id, '' FROM msg WHERE id>(SELECT id FROM was) ORDER BY id;
INSERT INTO event(at,actor,kind,ref,detail) SELECT created_at, sender, 'msg_human', 'm'||id, 't'||task_id FROM msg WHERE id>(SELECT id FROM was) AND recipient=(SELECT j->>'hname' FROM p) ORDER BY id;
SELECT 'm'||id||' '||recipient FROM msg WHERE id>(SELECT id FROM was) ORDER BY id;" \
    "$("$JQ_BIN" -cn --arg num "$num" --arg actor "$2" --arg why "${3:-}" --arg mark "$mark" --arg via "$via" --arg touch "$touch" --arg human "$human" --arg hname "$hname" \
      --arg lead "$WOLFMUX_LEAD_ROLE" --arg dteam "$WOLFMUX_DEFAULT_TEAM" --arg now "$(now_iso)" \
      '{num:$num,actor:$actor,why:$why,mark:$mark,via:$via,touch:$touch,human:$human,hname:$hname,lead:$lead,dteam:$dteam,now:$now,
        line:($actor+" "+$now+": unblocked by "+$actor+(if $why=="" then "" else ": "+$why end))}')"
}

# --- 7.3 stop gate ---------------------------------------------------------------------
# store_native_task_stop_block <id> <identity> — prints the new count
store_native_task_stop_block() {
  local num
  num="$(_store_native_num t "$1")" || return 2
  [ -n "${2:-}" ] || return 2
  _s3 "
CREATE TEMP TABLE r AS SELECT CASE WHEN t.id IS NULL THEN 1 WHEN t.assignee<>(SELECT j->>'who' FROM p) THEN 4 WHEN t.status<>'in_progress' THEN 5 ELSE 0 END AS c ${_S3_T};
UPDATE task SET stop_blocks=stop_blocks+1 WHERE id=(SELECT CAST(j->>'num' AS INTEGER) FROM p) AND (SELECT c FROM r)=0;
SELECT stop_blocks FROM task WHERE id=(SELECT CAST(j->>'num' AS INTEGER) FROM p) AND (SELECT c FROM r)=0;
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'who', 'stop_block', 't'||(j->>'num'),
  json_object('count',(SELECT stop_blocks FROM task WHERE id=CAST(j->>'num' AS INTEGER))) FROM p WHERE (SELECT c FROM r)=0;" \
    "$("$JQ_BIN" -cn --arg num "$num" --arg who "$2" --arg now "$(now_iso)" '{num:$num,who:$who,now:$now}')"
}

# store_native_task_stop_reset <id>
store_native_task_stop_reset() {
  local num
  num="$(_store_native_num t "$1")" || return 2
  _s3 "
CREATE TEMP TABLE r AS SELECT CASE WHEN t.id IS NULL THEN 1 ELSE 0 END AS c ${_S3_T};
UPDATE task SET stop_blocks=0 WHERE id=(SELECT CAST(j->>'num' AS INTEGER) FROM p) AND stop_blocks<>0 AND (SELECT c FROM r)=0;" \
    "$("$JQ_BIN" -cn --arg num "$num" '{num:$num}')"
}

# --- 7.4 questions ---------------------------------------------------------------------
# A question is a message (mail, threads and the inbox work unchanged) plus one ask row.
# A ROW "a" that always exists, joined to the ask (a) named by p.num: a.msg_id is NULL when
# there is no such question.
_S3_A="FROM (SELECT 1) x LEFT JOIN ask a ON a.msg_id=(SELECT CAST(j->>'num' AS INTEGER) FROM p)"

# SQL expression for an RFC 3339 instant in sortable UTC, retaining all fractional digits
# allowed by the 35-character filing limit. SQLite date functions see only the whole second.
_s3_utc_key() {
  printf '%s' "(SELECT
    strftime('%Y-%m-%dT%H:%M:%S', substr(stamp,1,19),
      CASE WHEN substr(stamp,-1)='Z' THEN '+0 minutes' ELSE printf('%+d minutes',
        (CASE substr(stamp,-6,1) WHEN '+' THEN -1 ELSE 1 END) *
        (60*CAST(substr(stamp,-5,2) AS INTEGER)+CAST(substr(stamp,-2) AS INTEGER))) END)
    ||'.'||substr(
      (CASE WHEN substr(stamp,20,1)='.' THEN substr(stamp,21,length(stamp)-20-
        CASE WHEN substr(stamp,-1)='Z' THEN 1 ELSE 6 END) ELSE '' END)
      ||'00000000000000',1,14)
    FROM (SELECT $1 AS stamp))"
}

# store_native_ask_create <asker> <to> <question> <tier> <default> <within-minutes> [<task-id>] [<card-file>]
store_native_ask_create() {
  local asker="${1:-}" to="${2:-}" q="${3:-}" tier="${4:-}" def="${5:-}" within="${6:-}" tnum="" subject to_human=0 wj=null
  local card_file="${8:-}" card=null deadline="" out rc=0
  [ -n "$asker" ] && [ -n "$to" ] && [ -n "$q" ] || return 2
  [ "$(_s3_bytes "$q")" -le 65536 ] || return 2
  if _s3_human "$to"; then
    to_human=1
    if [ -z "$card_file" ]; then
      printf '%s\n' "teamctl: Human requests need --card-file. Start action with a verb, for example ‘Approve a test email’." >&2
      return 64
    fi
    if [ -n "$def" ] || [ -n "$within" ]; then
      printf '%s\n' "teamctl: put deadline_at and fallback in the card" >&2
      return 64
    fi
    [ "$tier" = human ] || return 2
    if ! command -v python3 >/dev/null 2>&1; then
      printf '%s\n' "teamctl: validating a human request card needs Python 3" >&2
      return 69
    fi
    card="$(python3 -B "$WOLFMUX_HOME/map/request_card.py" "$card_file")" || return 64
    deadline="$(printf '%s' "$card" | "$JQ_BIN" -r '.deadline_at // ""')" || return 2
    def="$(printf '%s' "$card" | "$JQ_BIN" -r '.fallback // ""')" || return 2
    [ -z "$deadline" ] || tier=propose
  else
    if [ -n "$card_file" ]; then
      printf '%s\n' "teamctl: --card-file is for a question addressed to the human" >&2
      return 64
    fi
    case "$tier" in
      propose)
        [ -n "$def" ] && _s3_int "$within" 1 10080 || return 2
        [ "$(_s3_bytes "$def")" -le 65536 ] || return 2
        wj="$((10#$within))"
        ;;
      human) [ -z "$def" ] && [ -z "$within" ] || return 2 ;;
      *) return 2 ;;
    esac
  fi
  if [ -n "${7:-}" ]; then tnum="$(_store_native_num t "$7")" || return 2; fi
  subject="${q%%$'\n'*}"
  subject="${subject:0:120}"
  # The filing event owns the immutable sender card. A schema 3 ask whose event has no card is legacy.
  out="$(_s3 "
CREATE TEMP TABLE r AS SELECT CASE
  WHEN j->>'tnum'<>'' AND t.id IS NULL THEN 2
  WHEN j->>'deadline'<>'' AND t.authority='human' THEN 77
  WHEN j->>'deadline'<>'' AND COALESCE($(_s3_utc_key "j->>'deadline'")>$(_s3_utc_key "strftime('%Y-%m-%dT%H:%M:%fZ','now')"),0)=0 THEN 64
  ELSE 0 END AS c FROM p LEFT JOIN task t ON t.id=CAST(j->>'tnum' AS INTEGER);
INSERT INTO msg(sender,recipient,subject,body,status,reply_to,created_at,updated_at,task_id)
  SELECT j->>'asker', j->>'to', j->>'subject', COALESCE(j->>'$.card.body',j->>'q'), 'open', NULL, j->>'now', j->>'now', (CASE WHEN j->>'tnum'='' THEN NULL ELSE CAST(j->>'tnum' AS INTEGER) END) FROM p WHERE (SELECT c FROM r)=0;
CREATE TEMP TABLE nm AS SELECT last_insert_rowid() AS id;
INSERT INTO ask(msg_id,asker,recipient,task_id,tier,default_text,within_min,due_at)
  SELECT (SELECT id FROM nm), j->>'asker', j->>'to', (CASE WHEN j->>'tnum'='' THEN NULL ELSE CAST(j->>'tnum' AS INTEGER) END), j->>'tier', j->>'def', j->>'within',
    (CASE WHEN j->>'deadline'<>'' THEN j->>'deadline' WHEN j->>'tier'='propose' THEN strftime('%Y-%m-%dT%H:%M:%SZ', j->>'now', '+'||(j->>'within')||' minutes') ELSE '' END) FROM p WHERE (SELECT c FROM r)=0;
SELECT 'm'||id FROM nm WHERE (SELECT c FROM r)=0;
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'asker', 'msg_create', 'm'||(SELECT id FROM nm), '' FROM p WHERE (SELECT c FROM r)=0;
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'asker', 'msg_human', 'm'||(SELECT id FROM nm), COALESCE('t'||NULLIF(j->>'tnum',''),'') FROM p WHERE (SELECT c FROM r)=0 AND j->>'to_human'='1';
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'asker', 'ask_create', 'm'||a.msg_id,
  json_patch(json_object('to',a.recipient,'tier',a.tier,'task',COALESCE('t'||a.task_id,''),'due_at',a.due_at),json_object('card',json(j->'card'))) FROM p, ask a WHERE a.msg_id=(SELECT id FROM nm) AND (SELECT c FROM r)=0;" \
    "$("$JQ_BIN" -cn --arg asker "$asker" --arg to "$to" --arg q "$q" --arg subject "$subject" --arg tier "$tier" --arg def "$def" --argjson within "$wj" \
      --arg tnum "$tnum" --arg to_human "$to_human" --arg now "$(now_iso)" --arg deadline "$deadline" --argjson card "$card" \
      '{asker:$asker,to:$to,q:$q,subject:$subject,tier:$tier,def:$def,within:$within,tnum:$tnum,to_human:$to_human,now:$now,deadline:$deadline,card:$card}')")" || rc=$?
  case "$rc" in
    64) printf '%s\n' "teamctl: deadline_at: a future RFC 3339 timestamp, up to 35 characters. Supply a deadline after the current time." >&2; return 64 ;;
    77) printf '%s\n' "teamctl: task $7 needs a human decision. Omit deadline_at and fallback." >&2; return 77 ;;
    0) printf '%s\n' "$out" ;;
    *) return "$rc" ;;
  esac
}

# store_native_ask_reply <m-id> <identity> <asker> <subject> [<touch code>] — for an answer prepared on the map
# (send --via map). Stores the reply only while the question is open, addressed to <identity> and
# from <asker>, all in one transaction: of two answers at once one wins. The text comes on standard
# input and never in an argument, where ps would show it. trg_ask_answer closes the question; its
# event then says via map. Prints the reply's id. 5 no such question; 3 not open; 4 not addressed
# to <identity>, or not from <asker>; 2 bad arguments or no text; 1 the store failed.
# WOLFMUX_MAP_QUESTION_FILE, which map/confirm.py sets: the question as the human saw it, as asks.py
# reads it (_SHOWN, the same expression as here). If the question is another one by now: 3 as well.
store_native_ask_reply() {
  local num json shown="${WOLFMUX_MAP_QUESTION_FILE:-/dev/null}"
  num="$(_store_native_num m "$1")" || return 2
  [ -n "${2:-}" ] && [ -n "${3:-}" ] && [ -n "${4:-}" ] || return 2
  # Not -Rs: jq 1.7.1, which macOS has, breaks a long text there where a character spans two reads.
  json="$("$JQ_BIN" -nc --rawfile body /dev/stdin --rawfile shown "$shown" --arg num "$num" --arg who "$2" \
    --arg asker "$3" --arg subject "$4" --arg now "$(now_iso)" --arg check "${WOLFMUX_MAP_QUESTION_FILE:+1}" --arg touch "${5:-}" \
    'select(($body|length>0) and ($touch=="" or $check=="1") and ($check=="" or ($shown|length>0))) |
      {num:$num,who:$who,asker:$asker,subject:$subject,now:$now,body:$body,check:$check,shown:$shown,touch:$touch}')" && [ -n "$json" ] || return 2
  _s3 "
CREATE TEMP TABLE r AS SELECT CASE WHEN a.msg_id IS NULL THEN 5 WHEN a.recipient<>(SELECT j->>'who' FROM p) OR a.asker<>(SELECT j->>'asker' FROM p) THEN 4
  WHEN a.state<>'open' THEN 3
  WHEN (SELECT j->>'check' FROM p)<>'' AND (SELECT j->>'shown' FROM p) IS NOT (SELECT json_array(hex(CAST(a.asker AS BLOB)), hex(CAST(a.recipient AS BLOB)), hex(CAST(a.tier AS BLOB)),
    hex(CAST(m.subject AS BLOB)), hex(CAST(m.body AS BLOB)), hex(CAST(m.created_at AS BLOB)), hex(CAST(a.task_id AS BLOB)),
    hex(CAST((SELECT CASE WHEN json_valid(e.detail) THEN json_extract(e.detail, '$.card') END
      FROM event e WHERE e.kind='ask_create' AND e.ref='m'||a.msg_id LIMIT 1) AS BLOB)),
    hex(CAST(a.due_at AS BLOB)), hex(CAST(a.default_text AS BLOB))) FROM msg m WHERE m.id=a.msg_id) THEN 3
  ELSE 0 END AS c ${_S3_A};
INSERT INTO msg(sender,recipient,subject,body,status,reply_to,created_at,updated_at,task_id)
  SELECT j->>'who', j->>'asker', j->>'subject', j->>'body', 'open', a.msg_id, j->>'now', j->>'now', a.task_id
  FROM p JOIN ask a ON a.msg_id=CAST(j->>'num' AS INTEGER) WHERE (SELECT c FROM r)=0;
CREATE TEMP TABLE nm AS SELECT answer_msg_id AS id FROM ask WHERE msg_id=(SELECT CAST(j->>'num' AS INTEGER) FROM p) AND (SELECT c FROM r)=0;
SELECT 'm'||id FROM nm;
UPDATE event SET detail=CASE WHEN (SELECT j->>'touch' FROM p)<>'' THEN json_set(detail,'$.via','map','$.shown',1,'$.touch',(SELECT j->>'touch' FROM p))
  WHEN (SELECT j->>'check' FROM p)='1' THEN json_set(detail,'$.via','map','$.shown',1)
  ELSE json_set(detail,'$.via','map') END
  WHERE kind='ask_answer' AND ref=(SELECT 'm'||(j->>'num') FROM p) AND detail->>'reply'=(SELECT 'm'||id FROM nm);
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'who', 'msg_create', 'm'||nm.id, '' FROM p, nm;" "$json"
}

# store_native_ask_answer <m-id> <identity> <reply-m-id>
store_native_ask_answer() {
  local num rnum
  num="$(_store_native_num m "$1")" || return 2
  rnum="$(_store_native_num m "${3:-}")" || return 2
  [ -n "${2:-}" ] || return 2
  _s3 "
CREATE TEMP TABLE r AS SELECT CASE WHEN a.msg_id IS NULL THEN 1 WHEN a.recipient<>(SELECT j->>'who' FROM p) THEN 4 WHEN a.state<>'open' THEN 3
  WHEN NOT EXISTS(SELECT 1 FROM msg WHERE id=(SELECT CAST(j->>'rnum' AS INTEGER) FROM p) AND sender=a.recipient AND recipient=a.asker) THEN 2
  ELSE 0 END AS c ${_S3_A};
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'who', 'ask_answer', 'm'||(j->>'num'), json_object('reply','m'||(j->>'rnum')) FROM p WHERE (SELECT c FROM r)=0;
UPDATE ask SET state='answered', answer_msg_id=(SELECT CAST(j->>'rnum' AS INTEGER) FROM p), answered_by=(SELECT j->>'who' FROM p), answered_at=(SELECT j->>'now' FROM p)
  WHERE msg_id=(SELECT CAST(j->>'num' AS INTEGER) FROM p) AND (SELECT c FROM r)=0;" \
    "$("$JQ_BIN" -cn --arg num "$num" --arg rnum "$rnum" --arg who "$2" --arg now "$(now_iso)" '{num:$num,rnum:$rnum,who:$who,now:$now}')"
}

# store_native_ask_front_mark <m-id> <lead-identity> — records that the question <m-id> went to a
# team's front door in that lead's place (event ask_front, ADR-0043 step 4 point 10), so the lead
# may answer it too (store_native_ask_lead_answer). Nobody else gains anything by it.
store_native_ask_front_mark() {
  local num
  num="$(_store_native_num m "$1")" || return 2
  [ -n "${2:-}" ] || return 2
  _sqx "INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', '', 'ask_front', 'm'||(j->>'num'), json_object('lead',j->>'lead')
  FROM p WHERE EXISTS(SELECT 1 FROM ask WHERE msg_id=CAST(j->>'num' AS INTEGER));" \
    "$("$JQ_BIN" -cn --arg num "$num" --arg lead "$2" --arg now "$(now_iso)" '{num:$num,lead:$lead,now:$now}')" >/dev/null
}

# store_native_ask_lead_answer <m-id> <identity> <reply-m-id> — the lead's reply answers a question
# its front door received in its place: 0 answered; 3 not open; 4 not that lead (no ask_front
# event names <identity>); 2 the reply is not <identity>'s to the asker for <m-id>; 1 no such ask.
store_native_ask_lead_answer() {
  local num rnum
  num="$(_store_native_num m "$1")" || return 2
  rnum="$(_store_native_num m "${3:-}")" || return 2
  [ -n "${2:-}" ] || return 2
  _s3 "
CREATE TEMP TABLE r AS SELECT CASE WHEN a.msg_id IS NULL THEN 1
  WHEN NOT EXISTS(SELECT 1 FROM event WHERE kind='ask_front' AND ref='m'||a.msg_id AND detail->>'lead'=(SELECT j->>'who' FROM p)) THEN 4
  WHEN a.state<>'open' THEN 3
  WHEN NOT EXISTS(SELECT 1 FROM msg WHERE id=(SELECT CAST(j->>'rnum' AS INTEGER) FROM p) AND sender=(SELECT j->>'who' FROM p) AND recipient=a.asker AND reply_to=a.msg_id) THEN 2
  ELSE 0 END AS c ${_S3_A};
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'who', 'ask_answer', 'm'||(j->>'num'), json_object('reply','m'||(j->>'rnum'),'for','front door') FROM p WHERE (SELECT c FROM r)=0;
UPDATE ask SET state='answered', answer_msg_id=(SELECT CAST(j->>'rnum' AS INTEGER) FROM p), answered_by=(SELECT j->>'who' FROM p), answered_at=(SELECT j->>'now' FROM p)
  WHERE msg_id=(SELECT CAST(j->>'num' AS INTEGER) FROM p) AND (SELECT c FROM r)=0;" \
    "$("$JQ_BIN" -cn --arg num "$num" --arg rnum "$rnum" --arg who "$2" --arg now "$(now_iso)" '{num:$num,rnum:$rnum,who:$who,now:$now}')"
}

# store_native_ask_default <m-id> — prints the default text; 3 unless open, propose, due
store_native_ask_default() {
  local num
  num="$(_store_native_num m "$1")" || return 2
  _s3 "
CREATE TEMP TABLE r AS SELECT CASE WHEN a.msg_id IS NULL THEN 1
  WHEN a.state<>'open' OR a.tier<>'propose' OR NOT COALESCE($(_s3_utc_key a.due_at)<=$(_s3_utc_key "(SELECT j->>'now' FROM p)"),0) THEN 3 ELSE 0 END AS c ${_S3_A};
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', '', 'ask_default', 'm'||a.msg_id, json_object('default',a.default_text) FROM p, ask a
  WHERE a.msg_id=CAST(j->>'num' AS INTEGER) AND (SELECT c FROM r)=0;
UPDATE ask SET state='defaulted', defaulted_at=(SELECT j->>'now' FROM p) WHERE msg_id=(SELECT CAST(j->>'num' AS INTEGER) FROM p) AND (SELECT c FROM r)=0;
SELECT default_text FROM ask WHERE msg_id=(SELECT CAST(j->>'num' AS INTEGER) FROM p) AND (SELECT c FROM r)=0;" \
    "$("$JQ_BIN" -cn --arg num "$num" --arg now "$(now_iso)" '{num:$num,now:$now}')"
}

# store_native_ask_withdraw <m-id> <identity> <reason> — the asker only. Prints the question and
# its clock messages for the inbox cache. 5 means no such question, 1 means the store failed.
store_native_ask_withdraw() {
  local num
  num="$(_store_native_num m "$1")" || return 2
  [ -n "${2:-}" ] && [[ "${3:-}" = *[![:space:]]* ]] || return 2
  _s3 "
CREATE TEMP TABLE r AS SELECT CASE WHEN a.msg_id IS NULL THEN 5 WHEN a.asker<>(SELECT j->>'who' FROM p) THEN 4 WHEN a.state<>'open' THEN 3 ELSE 0 END AS c ${_S3_A};
CREATE TEMP TABLE closed_mail AS
  SELECT CAST(j->>'num' AS INTEGER) AS id FROM p WHERE (SELECT c FROM r)=0
  UNION
  SELECT m.id FROM p JOIN clock k ON k.kind='question' AND k.ref='m'||CAST(j->>'num' AS INTEGER)
    JOIN event e ON e.kind='clock_fire_sent' AND e.ref='c'||k.id
    JOIN msg m ON m.id=CAST(substr(e.detail->>'msg',2) AS INTEGER) AND 'm'||m.id=e.detail->>'msg'
    WHERE (SELECT c FROM r)=0;
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'who', 'ask_withdraw', 'm'||CAST(j->>'num' AS INTEGER), json_object('reason',j->>'reason') FROM p WHERE (SELECT c FROM r)=0;
UPDATE ask SET state='withdrawn' WHERE msg_id=(SELECT CAST(j->>'num' AS INTEGER) FROM p) AND (SELECT c FROM r)=0;
UPDATE msg SET status='closed', updated_at=(SELECT j->>'now' FROM p)
  WHERE id IN (SELECT id FROM closed_mail) AND status='open';
SELECT 'm'||id FROM closed_mail ORDER BY id;" \
    "$("$JQ_BIN" -cn --arg num "$num" --arg who "$2" --arg reason "$3" --arg now "$(now_iso)" '{num:$num,who:$who,reason:$reason,now:$now}')"
}

# store_native_asks_json [<state>] [<identity>] — oldest first; identity is asker or recipient
store_native_asks_json() {
  case "${1:-}" in "" | open | answered | defaulted | withdrawn) ;; *) return 2 ;; esac
  _s3r "
CREATE TEMP TABLE r AS SELECT 0 AS c;
SELECT COALESCE((SELECT json_group_array(json(x)) FROM (
  SELECT json_patch(${_STORE_ASK_JSON}, json_object('id','m'||a.msg_id,'asker',a.asker,'recipient',a.recipient,'question',m.body,'created_at',m.created_at,'task',COALESCE('t'||a.task_id,''))) AS x
  FROM ask a JOIN msg m ON m.id=a.msg_id
  WHERE ((SELECT j->>'state' FROM p)='' OR a.state=(SELECT j->>'state' FROM p))
    AND ((SELECT j->>'who' FROM p)='' OR a.asker=(SELECT j->>'who' FROM p) OR a.recipient=(SELECT j->>'who' FROM p))
  ORDER BY a.msg_id)), '[]');" \
    "$("$JQ_BIN" -cn --arg state "${1:-}" --arg who "${2:-}" '{state:$state,who:$who}')"
}

# --- 7.5 clocks ------------------------------------------------------------------------
_s3_clock_ref() { # <kind> <ref> — a ref of the right form for the kind
  case "$1" in
    question) _store_native_num m "$2" >/dev/null 2>&1 ;;
    review | blocked | quiet | handoff) _store_native_num t "$2" >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}
_s3_ref_norm() { # <ref> — t05 or m0012 as t5, m12 (what the triggers and the unique index see)
  local d="${1#?}"
  [ "${#d}" -le 18 ] || return 1
  printf '%s%s\n' "${1:0:1}" "$((10#$d))"
}
_S3_CLOCK_JSON="json_object('id','c'||k.id,'kind',k.kind,'ref',k.ref,'owner',k.owner,'up',k.up,'started_at',k.started_at,'stage1_at',k.stage1_at,'stage2_at',k.stage2_at,
  'level',k.level,'fired1_at',k.fired1_at,'fired2_at',k.fired2_at,'stopped_at',k.stopped_at,'stop_why',k.stop_why)"

# store_native_clock_set <kind> <ref> <owner> <stage1-min> [<stage2-min>] [<up>] [<started-at>]
# A timed request card gets its first stage directly from its ask's absolute deadline.
store_native_clock_set() {
  local kind="${1:-}" ref="${2:-}" owner="${3:-}" s1="${4:-}" s2="${5:-}" up="${6:-}" started="${7:-}" now
  _s3_clock_ref "$kind" "$ref" && [ -n "$owner" ] || return 2
  if [ "$kind" != question ] || [ -n "$s1" ]; then
    _s3_int "$s1" 1 10080 || return 2
    s1="$((10#$s1))"
  fi
  ref="$(_s3_ref_norm "$ref")" || return 2
  if [ -n "$s2" ]; then
    [ -n "$s1" ] && _s3_int "$s2" 1 10080 && [ "$((10#$s2))" -gt "$s1" ] || return 2
    s2="$((10#$s2))"
  fi
  now="$(now_iso)"
  if [ -n "$started" ]; then
    _s3_iso "$started" && [[ ! "$started" > "$now" ]] || return 2
  else
    started="$now"
  fi
  _s3 "
CREATE TEMP TABLE aq AS SELECT a.due_at FROM p JOIN ask a ON a.msg_id=CAST(substr(j->>'ref',2) AS INTEGER)
  WHERE j->>'kind'='question' AND a.state='open' AND a.within_min IS NULL AND a.due_at<>'';
CREATE TEMP TABLE r AS SELECT CASE
  WHEN (SELECT j->>'kind' FROM p)='question' AND NOT EXISTS(SELECT 1 FROM ask WHERE msg_id=CAST(substr((SELECT j->>'ref' FROM p),2) AS INTEGER) AND state='open') THEN 2
  WHEN (SELECT j->>'kind' FROM p)<>'question' AND NOT EXISTS(SELECT 1 FROM task WHERE id=CAST(substr((SELECT j->>'ref' FROM p),2) AS INTEGER)) THEN 2
  WHEN (SELECT j->>'s1' FROM p)='' AND NOT EXISTS(SELECT 1 FROM aq) THEN 2
  WHEN EXISTS(SELECT 1 FROM clock WHERE kind=(SELECT j->>'kind' FROM p) AND ref=(SELECT j->>'ref' FROM p) AND stopped_at='') THEN 3 ELSE 0 END AS c;
SELECT 'c'||id FROM clock WHERE kind=(SELECT j->>'kind' FROM p) AND ref=(SELECT j->>'ref' FROM p) AND stopped_at='' AND (SELECT c FROM r)=3;
INSERT INTO clock(kind,ref,owner,up,started_at,stage1_at,stage2_at)
  SELECT j->>'kind', j->>'ref', j->>'owner', j->>'up', j->>'started',
    COALESCE((SELECT due_at FROM aq), strftime('%Y-%m-%dT%H:%M:%SZ', j->>'started', '+'||(j->>'s1')||' minutes')),
    (CASE WHEN j->>'s2'='' THEN '' ELSE strftime('%Y-%m-%dT%H:%M:%SZ', j->>'started', '+'||(j->>'s2')||' minutes') END) FROM p WHERE (SELECT c FROM r)=0;
CREATE TEMP TABLE nc AS SELECT last_insert_rowid() AS id;
SELECT 'c'||id FROM nc WHERE (SELECT c FROM r)=0;
INSERT INTO event(at,actor,kind,ref,detail) SELECT (SELECT j->>'now' FROM p), '', 'clock_start', 'c'||k.id,
  json_object('kind',k.kind,'ref',k.ref,'owner',k.owner,'stage1_at',k.stage1_at,'stage2_at',k.stage2_at) FROM clock k WHERE k.id=(SELECT id FROM nc) AND (SELECT c FROM r)=0;" \
    "$("$JQ_BIN" -cn --arg kind "$kind" --arg ref "$ref" --arg owner "$owner" --arg up "$up" --arg started "$started" --arg s1 "$s1" --arg s2 "$s2" --arg now "$now" \
      '{kind:$kind,ref:$ref,owner:$owner,up:$up,started:$started,s1:$s1,s2:$s2,now:$now}')"
}

# store_native_clock_stop <kind> <ref> <why> [<c-id>]
store_native_clock_stop() {
  local cnum="" ref
  _s3_clock_ref "${1:-}" "${2:-}" || return 2
  ref="$(_s3_ref_norm "$2")" || return 2
  set -- "$1" "$ref" "${3:-}" "${4:-}"
  if [ -n "${4:-}" ]; then cnum="$(_store_native_num c "$4")" || return 2; fi
  _s3 "
CREATE TEMP TABLE k1 AS SELECT id FROM clock WHERE kind=(SELECT j->>'kind' FROM p) AND ref=(SELECT j->>'ref' FROM p) AND stopped_at=''
  AND ((SELECT j->>'cnum' FROM p)='' OR id=CAST((SELECT j->>'cnum' FROM p) AS INTEGER));
CREATE TEMP TABLE r AS SELECT CASE WHEN EXISTS(SELECT 1 FROM k1) THEN 0 ELSE 3 END AS c;
INSERT INTO event(at,actor,kind,ref,detail) SELECT (SELECT j->>'now' FROM p), '', 'clock_stop', 'c'||k.id, json_object('kind',k.kind,'ref',k.ref,'why',(SELECT j->>'why' FROM p))
  FROM clock k WHERE k.id IN (SELECT id FROM k1);
UPDATE clock SET stopped_at=(SELECT j->>'now' FROM p), stop_why=(SELECT j->>'why' FROM p) WHERE id IN (SELECT id FROM k1);" \
    "$("$JQ_BIN" -cn --arg kind "$1" --arg ref "$2" --arg why "${3:-}" --arg cnum "$cnum" --arg now "$(now_iso)" '{kind:$kind,ref:$ref,why:$why,cnum:$cnum,now:$now}')"
}

# store_native_clocks_due_json [<now>] — running clocks whose first unfired stage is due
store_native_clocks_due_json() {
  local now="${1:-}"
  if [ -n "$now" ]; then _s3_iso "$now" || return 2; else now="$(now_iso)"; fi
  _s3r "
CREATE TEMP TABLE r AS SELECT 0 AS c;
SELECT COALESCE((SELECT json_group_array(json(x)) FROM (
  SELECT json_object('id','c'||id,'kind',kind,'ref',ref,'owner',owner,'up',up,'stage',st,'due',CASE st WHEN 1 THEN stage1_at ELSE stage2_at END,'started_at',started_at) AS x
  FROM (SELECT k.*, CASE WHEN k.fired1_at='' AND $(_s3_utc_key k.stage1_at)<=$(_s3_utc_key "(SELECT j->>'now' FROM p)") THEN 1
      WHEN k.fired1_at<>'' AND k.fired2_at='' AND k.stage2_at<>'' AND k.stage2_at<=(SELECT j->>'now' FROM p) THEN 2 ELSE 0 END AS st
    FROM clock k WHERE k.stopped_at='')
  WHERE st>0 ORDER BY id)), '[]');" \
    "$("$JQ_BIN" -cn --arg now "$now" '{now:$now}')"
}

# store_native_clock_dispatch <c-id> <stage> <to> <subject> <body> [<also-to>] — fires a due
# stage and writes its messages in one transaction; prints the message ids, one per line.
store_native_clock_dispatch() {
  local cnum h1=0 h2=0
  cnum="$(_store_native_num c "${1:-}")" || return 2
  case "${2:-}" in 1 | 2) ;; *) return 2 ;; esac
  [ -n "${3:-}" ] && [ -n "${4:-}" ] || return 2
  ! _s3_human "$3" || h1=1
  [ -z "${6:-}" ] || ! _s3_human "$6" || h2=1
  _s3 "
CREATE TEMP TABLE r AS SELECT CASE WHEN k.id IS NULL THEN 1
  WHEN k.stopped_at<>'' THEN 3
  WHEN (SELECT j->>'stage' FROM p)='1' AND (k.fired1_at<>'' OR NOT COALESCE($(_s3_utc_key k.stage1_at)<=$(_s3_utc_key "(SELECT j->>'now' FROM p)"),0)) THEN 3
  WHEN (SELECT j->>'stage' FROM p)='2' AND (k.fired1_at='' OR k.fired2_at<>'' OR k.stage2_at='' OR k.stage2_at>(SELECT j->>'now' FROM p)) THEN 3
  ELSE 0 END AS c,
  (CASE WHEN k.ref GLOB 't*' THEN CAST(substr(k.ref,2) AS INTEGER) ELSE (SELECT task_id FROM ask WHERE msg_id=CAST(substr(k.ref,2) AS INTEGER)) END) AS tid,
  k.kind AS kind, k.ref AS ref
  FROM (SELECT 1) x LEFT JOIN clock k ON k.id=(SELECT CAST(j->>'cnum' AS INTEGER) FROM p);
UPDATE clock SET level=CAST((SELECT j->>'stage' FROM p) AS INTEGER),
  fired1_at=CASE WHEN (SELECT j->>'stage' FROM p)='1' THEN (SELECT j->>'now' FROM p) ELSE fired1_at END,
  fired2_at=CASE WHEN (SELECT j->>'stage' FROM p)='2' THEN (SELECT j->>'now' FROM p) ELSE fired2_at END
  WHERE id=(SELECT CAST(j->>'cnum' AS INTEGER) FROM p) AND (SELECT c FROM r)=0;
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', '', 'clock_fire', 'c'||(j->>'cnum'), json_object('kind',(SELECT kind FROM r),'ref',(SELECT ref FROM r),'stage',j->'st') FROM p WHERE (SELECT c FROM r)=0;
INSERT INTO msg(sender,recipient,subject,body,status,reply_to,created_at,updated_at,task_id)
  SELECT 'wolfmux', j->>'to', j->>'subject', j->>'body', 'open', NULL, j->>'now', j->>'now', (SELECT tid FROM r) FROM p WHERE (SELECT c FROM r)=0;
CREATE TEMP TABLE nm(n INTEGER, id INTEGER, who TEXT, human TEXT);
INSERT INTO nm SELECT 1, last_insert_rowid(), j->>'to', j->>'h1' FROM p WHERE (SELECT c FROM r)=0;
INSERT INTO msg(sender,recipient,subject,body,status,reply_to,created_at,updated_at,task_id)
  SELECT 'wolfmux', j->>'also', j->>'subject', j->>'body', 'open', NULL, j->>'now', j->>'now', (SELECT tid FROM r) FROM p WHERE (SELECT c FROM r)=0 AND j->>'also'<>'';
INSERT INTO nm SELECT 2, last_insert_rowid(), j->>'also', j->>'h2' FROM p WHERE (SELECT c FROM r)=0 AND j->>'also'<>'';
SELECT 'm'||id FROM nm ORDER BY n;
INSERT INTO event(at,actor,kind,ref,detail) SELECT (SELECT j->>'now' FROM p), 'wolfmux', 'msg_create', 'm'||id, '' FROM nm ORDER BY n;
INSERT INTO event(at,actor,kind,ref,detail) SELECT (SELECT j->>'now' FROM p), 'wolfmux', 'msg_human', 'm'||id, COALESCE('t'||(SELECT tid FROM r),'') FROM nm WHERE human='1' ORDER BY n;
INSERT INTO event(at,actor,kind,ref,detail) SELECT (SELECT j->>'now' FROM p), '', 'clock_fire_sent', 'c'||(SELECT j->>'cnum' FROM p),
  json_object('stage',json((SELECT j->'st' FROM p)),'to',who,'msg','m'||id) FROM nm ORDER BY n;
INSERT INTO event(at,actor,kind,ref,detail) SELECT (SELECT j->>'now' FROM p), '', 'ask_default', 'm'||a.msg_id, json_object('default',a.default_text) FROM ask a
  WHERE (SELECT kind FROM r)='question' AND a.msg_id=CAST(substr((SELECT ref FROM r),2) AS INTEGER) AND a.state='open' AND a.tier='propose'
    AND $(_s3_utc_key a.due_at)<=$(_s3_utc_key "(SELECT j->>'now' FROM p)") AND (SELECT c FROM r)=0;
UPDATE ask SET state='defaulted', defaulted_at=(SELECT j->>'now' FROM p)
  WHERE (SELECT kind FROM r)='question' AND msg_id=CAST(substr((SELECT ref FROM r),2) AS INTEGER) AND state='open' AND tier='propose'
    AND $(_s3_utc_key due_at)<=$(_s3_utc_key "(SELECT j->>'now' FROM p)") AND (SELECT c FROM r)=0;" \
    "$("$JQ_BIN" -cn --arg cnum "$cnum" --arg stage "$2" --argjson st "$2" --arg to "$3" --arg subject "$4" --arg body "${5:-}" --arg also "${6:-}" \
      --arg h1 "$h1" --arg h2 "$h2" --arg now "$(now_iso)" \
      '{cnum:$cnum,stage:$stage,st:$st,to:$to,subject:$subject,body:$body,also:$also,h1:$h1,h2:$h2,now:$now}')"
}

# store_native_clock_fire <c-id> <stage> — marks a stage fired once, without a message
store_native_clock_fire() {
  local cnum
  cnum="$(_store_native_num c "${1:-}")" || return 2
  case "${2:-}" in 1 | 2) ;; *) return 2 ;; esac
  _s3 "
CREATE TEMP TABLE r AS SELECT CASE WHEN k.id IS NULL THEN 1 WHEN k.stopped_at<>'' THEN 3
  WHEN (SELECT j->>'stage' FROM p)='1' AND k.fired1_at<>'' THEN 3 WHEN (SELECT j->>'stage' FROM p)='2' AND k.fired2_at<>'' THEN 3 ELSE 0 END AS c
  FROM (SELECT 1) x LEFT JOIN clock k ON k.id=(SELECT CAST(j->>'cnum' AS INTEGER) FROM p);
UPDATE clock SET level=MAX(level, CAST((SELECT j->>'stage' FROM p) AS INTEGER)),
  fired1_at=CASE WHEN fired1_at='' THEN (SELECT j->>'now' FROM p) ELSE fired1_at END,
  fired2_at=CASE WHEN (SELECT j->>'stage' FROM p)='2' THEN (SELECT j->>'now' FROM p) ELSE fired2_at END
  WHERE id=(SELECT CAST(j->>'cnum' AS INTEGER) FROM p) AND (SELECT c FROM r)=0;
INSERT INTO event(at,actor,kind,ref,detail) SELECT (SELECT j->>'now' FROM p), '', 'clock_fire', 'c'||k.id, json_object('kind',k.kind,'ref',k.ref,'stage',json((SELECT j->'st' FROM p)))
  FROM clock k WHERE k.id=(SELECT CAST(j->>'cnum' AS INTEGER) FROM p) AND (SELECT c FROM r)=0;" \
    "$("$JQ_BIN" -cn --arg cnum "$cnum" --arg stage "$2" --argjson st "$2" --arg now "$(now_iso)" '{cnum:$cnum,stage:$stage,st:$st,now:$now}')"
}

# store_native_clocks_json [<kind>] [<ref>] — running clocks, by id
store_native_clocks_json() {
  _s3r "
CREATE TEMP TABLE r AS SELECT 0 AS c;
SELECT COALESCE((SELECT json_group_array(json(x)) FROM (SELECT ${_S3_CLOCK_JSON} AS x FROM clock k WHERE k.stopped_at=''
  AND ((SELECT j->>'kind' FROM p)='' OR k.kind=(SELECT j->>'kind' FROM p)) AND ((SELECT j->>'ref' FROM p)='' OR k.ref=(SELECT j->>'ref' FROM p))
  ORDER BY k.id)), '[]');" \
    "$("$JQ_BIN" -cn --arg kind "${1:-}" --arg ref "${2:-}" '{kind:$kind,ref:$ref}')"
}

# --- 7.6 events ------------------------------------------------------------------------
# The details of section 8 for the kinds a caller may write; extra keys are refused.
_STORE_EVENT_JQ='def n: type=="number" and .==floor and .>=0; def s: type=="string";
type=="object" and (
  if $k=="lead_rotated" then keys==["from","result","team","to","tokens","why"] and (.team|s) and (.tokens|n) and (.from|s) and (.to|s) and (.result|s and IN("ok","failed")) and (.why|s)
  elif $k=="turn_usage" then keys==["cache_read","cache_write","calls","input","model","output","role"] and (.role|s and IN("lead","worker")) and (.model|s) and ([.calls,.input,.output,.cache_read,.cache_write]|all(n))
  elif $k=="budget_over" then keys==["budget","tokens"] and ([.tokens,.budget]|all(n))
  elif $k=="clock_fire_sent" then keys==["msg","stage","to"] and (.stage|IN(1,2)) and (.to|s) and (.msg|s)
  elif $k=="task_tokens" then true
  else false end)'

# store_native_event_add <kind> <actor> <ref> <detail-json>
store_native_event_add() {
  local d
  d="$(printf '%s' "${4:-}" | "$JQ_BIN" -c --arg k "${1:-}" "if $_STORE_EVENT_JQ then . else empty end" 2>/dev/null)" || return 2
  [ -n "$d" ] || return 2
  _s3 "
CREATE TEMP TABLE r AS SELECT 0 AS c;
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'actor', j->>'kind', j->>'ref', json(j->'d') FROM p;" \
    "$("$JQ_BIN" -cn --arg kind "$1" --arg actor "${2:-}" --arg ref "${3:-}" --argjson d "$d" --arg now "$(now_iso)" '{kind:$kind,actor:$actor,ref:$ref,d:$d,now:$now}')"
}

# store_native_events_json <kind> [<ref>] [<since-rowid>] — by rowid, at most 5000
store_native_events_json() {
  [ -n "${1:-}" ] || return 2
  case "${3:-}" in "" | *[!0-9]*) [ -z "${3:-}" ] || return 2 ;; esac
  _s3r "
CREATE TEMP TABLE r AS SELECT 0 AS c;
SELECT COALESCE((SELECT json_group_array(json(x)) FROM (
  SELECT json_object('rowid',rowid,'at',at,'actor',actor,'ref',ref,'detail',
    CASE WHEN substr(detail,1,1) IN ('{','[') AND json_valid(detail) THEN json(detail) ELSE detail END) AS x
  FROM event WHERE kind=(SELECT j->>'kind' FROM p) AND ((SELECT j->>'ref' FROM p)='' OR ref=(SELECT j->>'ref' FROM p))
    AND rowid>CAST((SELECT j->>'since' FROM p) AS INTEGER)
  ORDER BY rowid LIMIT 5000)), '[]');" \
    "$("$JQ_BIN" -cn --arg kind "$1" --arg ref "${2:-}" --arg since "${3:-0}" '{kind:$kind,ref:$ref,since:$since}')"
}

# --- 7.6a reads for the stop gate ------------------------------------------------------
# store_native_task_msg_since <t-id> <sender> <iso-time> — 0 when such a message exists, 1 when
# none, 75 when the store could not be read (busy, locked, not upgraded): a caller that blocks on
# "none" must not block on 75. Inside the script "none" is 3, so a failed run (1) cannot pass for it.
store_native_task_msg_since() {
  local num rc=0
  num="$(_store_native_num t "${1:-}")" || return 2
  [ -n "${2:-}" ] && _s3_iso "${3:-}" || return 2
  _s3r "
CREATE TEMP TABLE r AS SELECT CASE WHEN EXISTS(SELECT 1 FROM msg WHERE task_id=(SELECT CAST(j->>'num' AS INTEGER) FROM p)
  AND sender=(SELECT j->>'sender' FROM p) AND created_at>=(SELECT j->>'since' FROM p)) THEN 0 ELSE 3 END AS c;" \
    "$("$JQ_BIN" -cn --arg num "$num" --arg sender "$2" --arg since "$3" '{num:$num,sender:$sender,since:$since}')" || rc=$?
  case "$rc" in 0) return 0 ;; 3) return 1 ;; *) return 75 ;; esac
}

# =======================================================================================
# The beads backend: the same functions over bd. teamctl's own Beads glue (lib/beads.sh)
# makes sure a workspace exists; this module only ever reads and writes issues in it.
# =======================================================================================

# _store_bd <bd args...> — run from $ROOT, as the spec requires; BEADS_DIR, if the caller
# set it, reaches bd unchanged (nothing here clears or overrides the environment).
_store_bd() { (cd "$ROOT" && "$BD_BIN" "$@"); }

_STORE_ITEM_JQ='{id, issue_type, title, description: (.description // ""), status, priority, assignee: (.assignee // ""), created_by: (.created_by // ""), created_at, updated_at, reply_to: "", notes: (.notes // "")}'
_STORE_BEADS_TASK_ROUTE_JQ='{class: (.metadata.wolfmux_task_class // ""), review_of: (.metadata.wolfmux_review_of // "")}'

store_beads_ensure() { :; } # lib/beads.sh (beads_ensure) makes the workspace; nothing else to do

# A title travels as --title=<text>, never positional: bd would read one that starts with
# "-" as a flag (Riley 11). The same holds for a message subject below.
store_beads_task_create() {
  local creator="$1" assignee="$2" priority="$3" title="$4" body="$5" class="${7:-}" id args=()
  if [ -n "$class" ]; then
    args+=(--metadata "$("$JQ_BIN" -cn --arg class "$class" --arg target "${8:-}" '{wolfmux_task_class:$class,wolfmux_review_of:$target}')")
  fi
  id="$(_store_bd create --title="$title" -t task -p "$priority" -a "$assignee" --actor "$creator" --description "$body" ${args[@]+"${args[@]}"} --json 2>/dev/null | "$JQ_BIN" -r '.id // empty')"
  [ -n "$id" ] || return 1
  printf '%s\n' "$id"
}

store_beads_task_dep_add() { _store_bd dep add "$1" "$2" --json >/dev/null 2>&1; }

store_beads_item_json() {
  local id="$1" raw kind item blocked_by
  raw="$(_store_bd show "$id" --json --long 2>/dev/null)" || return 1
  [ "$(printf '%s' "$raw" | "$JQ_BIN" 'length' 2>/dev/null || printf 0)" -gt 0 ] || return 1
  kind="$(printf '%s' "$raw" | "$JQ_BIN" -r '.[0].issue_type')"
  item="$(printf '%s' "$raw" | "$JQ_BIN" -c ".[0] | $_STORE_ITEM_JQ + {reply_to: ((.dependencies // []) | map(select(.dependency_type==\"replies-to\")) | if length>0 then .[0].id else \"\" end)}")"
  if [ "$kind" = "task" ]; then
    blocked_by="$(printf '%s' "$raw" | "$JQ_BIN" -c '[(.[0].dependencies // [])[] | select(.dependency_type=="blocks" and .status!="closed") | .id]')"
    item="$(printf '%s' "$raw" | "$JQ_BIN" -c --argjson item "$item" --argjson b "${blocked_by:-[]}" ".[0] | \$item + {blocked_by: \$b} + $_STORE_BEADS_TASK_ROUTE_JQ")"
  fi
  printf '%s\n' "$item"
}

# store_beads_tasks_json <assignee or ""> <statuses or ""> — --all is only safe to combine
# with an explicit --status filter; with none, --status itself would otherwise exclude closed.
store_beads_tasks_json() {
  local assignee="${1:-}" statuses="${2:-}" strict="${3:-}" args raw items ids status_map
  args=(list --json --include-infra --long --type task --limit 0)
  [ -n "$assignee" ] && args+=(--assignee "$assignee")
  if [ -n "$statuses" ]; then args+=(--status "$statuses"); else args+=(--all); fi
  raw="$(_store_bd "${args[@]}" 2>/dev/null)" || {
    [ "$strict" != strict ] || return 1
    printf '[]\n'
    return 0
  }
  items="$(printf '%s' "$raw" | "$JQ_BIN" -c "map($_STORE_ITEM_JQ + $_STORE_BEADS_TASK_ROUTE_JQ + {_blockers: [(.dependencies // [])[] | select(.type==\"blocks\") | .depends_on_id]})")" || return 1
  ids="$(printf '%s' "$items" | "$JQ_BIN" -r '[.[]._blockers[]] | unique | join(",")')"
  if [ -n "$ids" ]; then
    status_map="$(_store_bd list --id "$ids" --all --json --include-infra --limit 0 2>/dev/null | "$JQ_BIN" -c 'map({(.id): .status}) | add // {}')"
  else
    status_map='{}'
  fi
  printf '%s' "$items" | "$JQ_BIN" -c --argjson sm "${status_map:-\{\}}" '
    map(. + {blocked_by: [._blockers[] | select($sm[.] != "closed")]} | del(._blockers)) | sort_by([.priority, .created_at])'
}

store_beads_task_claim() { _store_bd update "$1" --claim --actor "$2" --json >/dev/null 2>&1; }
store_beads_task_status() { _store_bd update "$1" --status "$2" --json >/dev/null 2>&1; }

# store_beads_task_close <id> <reason> [failed] [actor] [force] — the actor reaches bd, so
# bd's own guards apply as they did in v1.23.0: a close by someone other than the assignee,
# or of a task with an unclosed blocker, is refused. Only "force" (the lead) overrides them.
store_beads_task_close() {
  local id="$1" reason="$2" actor="${4:-}" force="${5:-}"
  if [ "${3:-}" = "failed" ]; then _store_bd update "$id" --add-label failed --json >/dev/null 2>&1 || return 1; fi
  if [ -n "$actor" ] && [ "$force" = "force" ]; then
    _store_bd close "$id" -r "$reason" --actor "$actor" --force --json >/dev/null 2>&1
  elif [ -n "$actor" ]; then
    _store_bd close "$id" -r "$reason" --actor "$actor" --json >/dev/null 2>&1
  elif [ "$force" = "force" ]; then
    _store_bd close "$id" -r "$reason" --force --json >/dev/null 2>&1
  else
    _store_bd close "$id" -r "$reason" --json >/dev/null 2>&1
  fi
}

store_beads_task_note() {
  _store_bd note "$1" --actor "$2" --json -- "$(printf '%s %s: %s' "$2" "$(now_iso)" "$3")" >/dev/null 2>&1
}

store_beads_msg_create() {
  local sender="$1" recipient="$2" subject="$3" body="$4" reply_to="${5:-}" id
  # bash 3.2: "${arr[@]}" on a still-empty array raises "unbound variable" under set -u,
  # so the reply dependency is a plain conditional call, not an optional array element.
  if [ -n "$reply_to" ]; then
    id="$(_store_bd create --title="$subject" -t message -a "$recipient" --actor "$sender" --description "$body" --deps "replies-to:$reply_to" --json 2>/dev/null | "$JQ_BIN" -r '.id // empty')"
  else
    id="$(_store_bd create --title="$subject" -t message -a "$recipient" --actor "$sender" --description "$body" --json 2>/dev/null | "$JQ_BIN" -r '.id // empty')"
  fi
  [ -n "$id" ] || return 1
  printf '%s\n' "$id"
}

store_beads_inbox_json() {
  local identity="$1" tasks msgs
  tasks="$(store_beads_tasks_json "$identity" "open,in_progress,blocked")"
  msgs="$(_store_bd list --assignee "$identity" --status open --type message --include-infra --json --limit 0 2>/dev/null \
    | "$JQ_BIN" -c "map($_STORE_ITEM_JQ) | sort_by(.created_at)" 2>/dev/null)"
  "$JQ_BIN" -cn --argjson a "${tasks:-[]}" --argjson b "${msgs:-[]}" '$a + $b'
}

# store_beads_msg_read — guarded by --if-assignee/--if-status so a stale or foreign id is a
# no-op (exit 13), not an error; that is exactly "skipped".
store_beads_msg_read() {
  local identity="$1" id
  shift
  for id in "$@"; do
    _store_bd update "$id" --status closed --if-assignee "$identity" --if-status open --actor "$identity" --json >/dev/null 2>&1 || true
  done
  return 0
}

# store_beads_thread_json — bd show --thread already walks the whole conversation; one
# dep lookup per message maps each to what it replies to (batching several ids in one
# `bd dep list` call returns hydrated issues with no field saying which request they
# answer, so this asks one at a time instead).
store_beads_thread_json() {
  local id="$1" raw n mapped mid parent
  raw="$(_store_bd show "$id" --thread --json 2>/dev/null)" || return 1
  n="$(printf '%s' "$raw" | "$JQ_BIN" 'length' 2>/dev/null || printf 0)"
  [ "$n" -gt 0 ] || return 1
  mapped="$(printf '%s' "$raw" | "$JQ_BIN" -c "map($_STORE_ITEM_JQ)")"
  for mid in $(printf '%s' "$raw" | "$JQ_BIN" -r '.[].id'); do
    parent="$(_store_bd dep list "$mid" --direction=down --type replies-to --json 2>/dev/null | "$JQ_BIN" -r '.[0].id // empty' 2>/dev/null)"
    mapped="$(printf '%s' "$mapped" | "$JQ_BIN" -c --arg id "$mid" --arg p "${parent:-}" 'map(if .id==$id then .reply_to=$p else . end)')"
  done
  printf '%s\n' "$mapped"
}

store_beads_memory_set() { _store_bd remember "$2" --key "$1" --actor "$3" --json >/dev/null 2>&1; }

# store_beads_memory_list_json — bd's memory store has no author or updated_at to give back,
# and `bd memories --json` is a {key: text} map with no declared ordering: both fields come
# back empty, and store_beads_memory_text cannot promise "newest first" on this backend.
store_beads_memory_list_json() {
  local query="${1:-}" raw
  raw="$(_store_bd memories "$query" --json 2>/dev/null)" || { printf '[]\n'; return 0; }
  printf '%s' "$raw" | "$JQ_BIN" -c '[to_entries[] | select(.key != "schema_version") | {key: .key, text: .value, author: "", updated_at: ""}]'
}

store_beads_memory_text() {
  local rows
  rows="$(store_beads_memory_list_json)"
  printf '%s' "${rows:-[]}" | "$JQ_BIN" -r --argjson max "$1" "$_STORE_MEMORY_TEXT_JQ"
}

store_beads_memory_forget() { _store_bd forget "$1" --json >/dev/null 2>&1; }
# A message is only ever open (unread) or closed (read); the task statuses in the filter
# below never match one, but they keep this the same shape as every other inbox listing.
store_beads_unread_count() { _store_bd list --type message --status open,in_progress,blocked --include-infra --json --limit 0 2>/dev/null | "$JQ_BIN" 'length' 2>/dev/null || printf 0; }
store_beads_unread_by_recipient() {
  _store_bd list --type message --status open,in_progress,blocked --include-infra --json --limit 0 2>/dev/null \
    | "$JQ_BIN" -r 'group_by(.assignee) | map({r: (.[0].assignee // ""), n: length}) | sort_by([-.n, .r]) | .[] | "\(.r)\t\(.n)"' 2>/dev/null
}

# =======================================================================================
# teamctl store (cmd_store, will be wired in by bin/teamctl at integration)
# =======================================================================================

_store_migrated_new_id() {
  _sq "SELECT COALESCE((SELECT new_id FROM migrated WHERE old_id=(SELECT j->>'old' FROM p)), '');" "$("$JQ_BIN" -cn --arg old "$1" '{old:$old}')"
}

# _store_native_set_status_since <id> <time> — any time SQLite can read (an offset is turned
# into UTC); one it cannot read changes nothing. Schema 2 only; silent.
_store_native_set_status_since() {
  local num
  num="$(_store_native_num t "$1")" || return 0
  _sqx "UPDATE task SET status_since=COALESCE(strftime('%Y-%m-%dT%H:%M:%SZ', (SELECT j->>'at' FROM p)), status_since) WHERE id=(SELECT CAST(j->>'num' AS INTEGER) FROM p); -- v2" \
    "$("$JQ_BIN" -cn --arg num "$num" --arg at "$2" '{num:$num,at:$at}')" >/dev/null 2>&1 || true
}

_store_migrate_record() {
  _sqx "INSERT OR IGNORE INTO migrated(old_id,new_id,kind,migrated_at) SELECT j->>'old', j->>'new', j->>'kind', j->>'now' FROM p;" \
    "$("$JQ_BIN" -cn --arg old "$1" --arg new "$2" --arg kind "$3" --arg now "$(now_iso)" '{old:$old,new:$new,kind:$kind,now:$now}')" >/dev/null
}

# The migration counts what it saw in Beads against what it wrote (or had already written on
# an earlier run) per kind, and collects every item it could not read or write in
# _MIG_FAILED. _store_cmd_migrate switches the store only when that list is empty (Riley 5).
_MIG_FAILED=""
_mig_fail() { _MIG_FAILED="${_MIG_FAILED}  $1"$'\n'; }

# _store_migrate_tasks — pass 1: every non-closed task with its status (open, in_progress,
# blocked), assignee, creator, priority and notes; new ids recorded in `migrated`.
_store_migrate_tasks() {
  local list ids old_id item title desc assignee prio created_by status notes updated_at class review_of new_id
  _MIG_TASKS_SEEN=0
  _MIG_TASKS_WRITTEN=0
  list="$(_store_bd list --type task --all --include-infra --json --limit 0 2>/dev/null)" &&
    ids="$(printf '%s' "$list" | "$JQ_BIN" -r 'map(select(.status != "closed")) | .[].id' 2>/dev/null)" || {
    _mig_fail "tasks: bd list failed"
    return 0
  }
  for old_id in $ids; do
    _MIG_TASKS_SEEN=$((_MIG_TASKS_SEEN + 1))
    if [ -n "$(_store_migrated_new_id "$old_id")" ]; then
      _MIG_TASKS_WRITTEN=$((_MIG_TASKS_WRITTEN + 1))
      continue
    fi
    item="$(_store_bd show "$old_id" --json --long 2>/dev/null)" &&
      title="$(printf '%s' "$item" | "$JQ_BIN" -er '.[0].title')" || {
      _mig_fail "task $old_id: bd show failed"
      continue
    }
    desc="$(printf '%s' "$item" | "$JQ_BIN" -r '.[0].description // ""')"
    assignee="$(printf '%s' "$item" | "$JQ_BIN" -r '.[0].assignee // ""')"
    prio="$(printf '%s' "$item" | "$JQ_BIN" -r '.[0].priority')"
    created_by="$(printf '%s' "$item" | "$JQ_BIN" -r '.[0].created_by // ""')"
    status="$(printf '%s' "$item" | "$JQ_BIN" -r '.[0].status // "open"')"
    notes="$(printf '%s' "$item" | "$JQ_BIN" -r '.[0].notes // ""')"
    updated_at="$(printf '%s' "$item" | "$JQ_BIN" -r '.[0].updated_at // ""')"
    class="$(printf '%s' "$item" | "$JQ_BIN" -r ".[0] | $_STORE_BEADS_TASK_ROUTE_JQ | .class")"
    review_of="$(printf '%s' "$item" | "$JQ_BIN" -r ".[0] | $_STORE_BEADS_TASK_ROUTE_JQ | .review_of")"
    new_id="$(store_native_task_create "$created_by" "$assignee" "$prio" "$title" "$desc" "" "$class" "$review_of")" && [ -n "$new_id" ] || {
      _mig_fail "task $old_id: could not write it to the native store"
      continue
    }
    case "$status" in
      open) ;;
      in_progress | blocked)
        store_native_task_status "$new_id" "$status" || {
          _mig_fail "task $old_id: written as $new_id, but its status $status could not be set"
          continue
        }
        ;;
      *) store_native_task_note "$new_id" migrate "status in Beads was $status; it is open here" ;;
    esac
    # status_since: Beads' updated_at (the best "since when" Beads keeps), not the migration
    # time. The status events themselves stay stamped at migration time.
    [ -z "$updated_at" ] || _store_native_set_status_since "$new_id" "$updated_at"
    [ -z "$notes" ] || store_native_task_note "$new_id" migrate "notes from Beads: $notes"
    store_native_task_note "$new_id" migrate "migrated from $old_id"
    _store_migrate_record "$old_id" "$new_id" task || {
      _mig_fail "task $old_id: written as $new_id, but the mapping could not be recorded"
      continue
    }
    _MIG_TASKS_WRITTEN=$((_MIG_TASKS_WRITTEN + 1))
  done
}

_store_migrate_review_links() {
  local links old_review new_review old_build new_build class
  links="$(_sq "SELECT m.old_id, m.new_id, COALESCE(e.detail->>'review_source', e.detail->>'review_of')
    FROM migrated m JOIN event e ON e.ref=m.new_id AND e.kind='task_create'
    WHERE m.kind='task' AND CASE WHEN json_valid(e.detail) THEN e.detail->>'class'='review' AND e.detail->>'review_of'<>'' ELSE 0 END;" '{}')" || {
    _mig_fail "security review links could not be read"
    return
  }
  while IFS='|' read -r old_review new_review old_build; do
    [ -n "$old_review" ] || continue
    new_build="$(_store_migrated_new_id "$old_build")"
    class="$(store_native_item_json "$new_build" | "$JQ_BIN" -r '.class // empty')" || class=""
    if [ "$class" != security ]; then
      _mig_fail "security review $old_review targets $old_build, which has no migrated security task"
      continue
    fi
    _sq "UPDATE event SET detail=json_set(detail, '$.review_of', (SELECT j->>'build' FROM p), '$.review_source', (SELECT j->>'old_build' FROM p))
      WHERE kind='task_create' AND ref=(SELECT j->>'review' FROM p);" \
      "$("$JQ_BIN" -cn --arg review "$new_review" --arg build "$new_build" --arg old_build "$old_build" '{review:$review,build:$build,old_build:$old_build}')" ||
      _mig_fail "security review $old_review could not link to the migrated task $new_build"
  done <<< "$links"
}

# _store_migrate_task_deps — pass 2: dependencies between migrated tasks (a blocker that
# was not migrated, because it was closed, is dropped: its block is already moot)
_store_migrate_task_deps() {
  local old_id new_id deps old_blocker new_blocker
  _MIG_DEPS_SEEN=0
  _MIG_DEPS_WRITTEN=0
  for old_id in $(_sq "SELECT COALESCE((SELECT json_group_array(old_id) FROM migrated WHERE kind='task'), '[]');" '{}' | "$JQ_BIN" -r '.[]'); do
    new_id="$(_store_migrated_new_id "$old_id")"
    [ -n "$new_id" ] || continue
    deps="$(_store_bd dep list "$old_id" --direction=down --type blocks --json 2>/dev/null)" &&
      deps="$(printf '%s' "$deps" | "$JQ_BIN" -r '.[].id' 2>/dev/null)" || {
      _mig_fail "task $old_id: its dependencies could not be read"
      continue
    }
    for old_blocker in $deps; do
      new_blocker="$(_store_migrated_new_id "$old_blocker")"
      [ -n "$new_blocker" ] || continue
      _MIG_DEPS_SEEN=$((_MIG_DEPS_SEEN + 1))
      if store_native_task_dep_add "$new_id" "$new_blocker"; then
        _MIG_DEPS_WRITTEN=$((_MIG_DEPS_WRITTEN + 1))
      else
        _mig_fail "dependency $old_id -> $old_blocker could not be written"
      fi
    done
  done
}

# _store_migrate_messages — every unread message; no per-message note mechanism exists, so
# the "migrated from <old-id>" line goes at the top of the body instead
_store_migrate_messages() {
  local list ids old_id item sender recipient subject body new_id
  _MIG_MSGS_SEEN=0
  _MIG_MSGS_WRITTEN=0
  list="$(_store_bd list --type message --status open,in_progress,blocked --include-infra --json --limit 0 2>/dev/null)" &&
    ids="$(printf '%s' "$list" | "$JQ_BIN" -r '.[].id' 2>/dev/null)" || {
    _mig_fail "messages: bd list failed"
    return 0
  }
  for old_id in $ids; do
    _MIG_MSGS_SEEN=$((_MIG_MSGS_SEEN + 1))
    if [ -n "$(_store_migrated_new_id "$old_id")" ]; then
      _MIG_MSGS_WRITTEN=$((_MIG_MSGS_WRITTEN + 1))
      continue
    fi
    item="$(_store_bd show "$old_id" --json 2>/dev/null)" &&
      subject="$(printf '%s' "$item" | "$JQ_BIN" -er '.[0].title')" || {
      _mig_fail "message $old_id: bd show failed"
      continue
    }
    sender="$(printf '%s' "$item" | "$JQ_BIN" -r '.[0].created_by // ""')"
    recipient="$(printf '%s' "$item" | "$JQ_BIN" -r '.[0].assignee // ""')"
    body="$(printf '%s' "$item" | "$JQ_BIN" -r '.[0].description // ""')"
    new_id="$(store_native_msg_create "$sender" "$recipient" "$subject" "$(printf 'migrated from %s\n\n%s' "$old_id" "$body")" "" migrated)" && [ -n "$new_id" ] || {
      _mig_fail "message $old_id: could not write it to the native store"
      continue
    }
    _store_migrate_record "$old_id" "$new_id" message || {
      _mig_fail "message $old_id: written as $new_id, but the mapping could not be recorded"
      continue
    }
    _MIG_MSGS_WRITTEN=$((_MIG_MSGS_WRITTEN + 1))
  done
}

_store_migrate_memories() {
  local raw keys key text
  _MIG_MEMS_SEEN=0
  _MIG_MEMS_WRITTEN=0
  raw="$(_store_bd memories --json 2>/dev/null)" &&
    keys="$(printf '%s' "$raw" | "$JQ_BIN" -r 'to_entries | map(select(.key != "schema_version")) | .[].key' 2>/dev/null)" || {
    _mig_fail "memories: bd memories failed"
    return 0
  }
  for key in $keys; do
    _MIG_MEMS_SEEN=$((_MIG_MEMS_SEEN + 1))
    text="$(printf '%s' "$raw" | "$JQ_BIN" -r --arg k "$key" '.[$k]')"
    if store_native_memory_set "$key" "$text" migrate 2>/dev/null; then
      _MIG_MEMS_WRITTEN=$((_MIG_MEMS_WRITTEN + 1))
    else
      _mig_fail "memory $key: could not write it to the native store"
    fi
  done
}

# _store_cmd_migrate — all or nothing as far as the switch goes: every item that could not
# be read or written is named, the command exits 1, and the store stays on Beads. What was
# written is kept and recorded, so a rerun picks up where this one stopped without duplicates.
_store_cmd_migrate() {
  [ -n "$BD_BIN" ] || die "store: cannot migrate: bd is not installed"
  store_native_ensure || die "store: cannot migrate: native store is not usable"
  _MIG_FAILED=""
  _store_migrate_tasks
  _store_migrate_review_links
  _store_migrate_task_deps
  _store_migrate_messages
  _store_migrate_memories
  say "store: migrate from Beads (open tasks, unread messages, notes; closed tasks and read messages stay in Beads)"
  say "  tasks: $_MIG_TASKS_SEEN seen, $_MIG_TASKS_WRITTEN written"
  say "  dependencies: $_MIG_DEPS_SEEN seen, $_MIG_DEPS_WRITTEN written"
  say "  messages: $_MIG_MSGS_SEEN seen, $_MIG_MSGS_WRITTEN written"
  say "  memories: $_MIG_MEMS_SEEN seen, $_MIG_MEMS_WRITTEN written"
  if [ -n "$_MIG_FAILED" ]; then
    printf '%s' "$_MIG_FAILED" >&2
    die "store: migration incomplete; NOT switched, the store stays beads. Fix the items above and run it again (what was written is kept, nothing is duplicated)."
  fi
  store_set_kind native
  say "store: migrated into the native store ($(store_db)); switched. Nothing was deleted from Beads."
}

# _store_unread_whose — " (alice 2, human 1)": whose the unread messages are, for the status line;
# nothing when there are none.
_store_unread_whose() {
  local rows
  rows="$(store_unread_by_recipient 2>/dev/null | awk -F'\t' 'NF >= 2 && $2 + 0 > 0 { printf "%s%s %s", (n++ ? ", " : ""), ($1 == "" ? "nobody" : $1), $2 }')"
  [ -z "$rows" ] || printf ' (%s)' "$rows"
}

_store_cmd_status() {
  local kind where
  kind="$(store_kind)"
  case "$kind" in
    native) where="$(store_db)" ;;
    beads) where="$(beads_dir 2>/dev/null || printf 'not initialized')" ;;
  esac
  say "store: $kind  ($where)"
  say "  open tasks: $(store_tasks_json "" "open,in_progress,blocked" 2>/dev/null | "$JQ_BIN" 'length' 2>/dev/null || printf 0)   unread messages: $("store_${kind}_unread_count" 2>/dev/null || printf 0)$(_store_unread_whose)   memories: $(store_memory_list_json 2>/dev/null | "$JQ_BIN" 'length' 2>/dev/null || printf 0)"
}

# _store_left_behind <new-kind> — before a switch without --migrate: one line naming the
# open tasks and unread messages the current store still holds, which the agents stop seeing
# once the switch is made. Silent when the current store is <new-kind> or holds nothing.
_store_left_behind() {
  local new="$1" old tasks msgs hint=""
  old="$(store_kind)"
  [ "$old" != "$new" ] || return 0
  "store_${old}_ensure" >/dev/null 2>&1 || true
  tasks="$(store_tasks_json "" "open,in_progress,blocked" 2>/dev/null | "$JQ_BIN" 'length' 2>/dev/null)"
  msgs="$("store_${old}_unread_count" 2>/dev/null)"
  case "$tasks" in '' | *[!0-9]*) tasks=0 ;; esac
  case "$msgs" in '' | *[!0-9]*) msgs=0 ;; esac
  [ "$((tasks + msgs))" -gt 0 ] || return 0
  [ "$old" = beads ] && hint="; to bring them along: teamctl store native --migrate"
  say "store: $tasks open task(s) and $msgs unread message(s) stay behind in the $old store and are not moved$hint"
}

# cmd_store [native|beads [--migrate]] — teamctl store (lib/beads.sh owns the workspace
# bootstrap itself; this only switches which backend wolfmux reads and writes). Reading the
# status is open to everyone; switching is the lead's or the human's (Riley 7).
cmd_store() {
  local bdir
  load_project
  case "${1:-}" in
    "") _store_cmd_status ;;
    native)
      require_manager store
      if [ "${2:-}" = "--migrate" ]; then
        _store_cmd_migrate
      else
        store_native_ensure || die "store: native store is not usable"
        _store_left_behind native
        store_set_kind native
        say "store: switched to native ($(store_db)). Agents started before the switch were taught the other store's commands and should be restarted."
      fi
      ;;
    beads)
      require_manager store
      [ -n "$BD_BIN" ] || die "store: cannot switch to beads: bd is not installed"
      bdir="$(beads_dir 2>/dev/null || true)"
      [ -n "$bdir" ] || die "store: cannot switch to beads: no Beads workspace in $(short_path "$ROOT") (teamctl start --init-beads)"
      _store_left_behind beads
      beads_enable_extras
      beads_install_hooks "$bdir" || die "store: cannot switch to beads: hooks could not be installed"
      store_set_kind beads
      say "store: switched to beads. Agents started before the switch were taught the other store's commands and should be restarted."
      ;;
    *) die_usage "usage: teamctl store [native|beads [--migrate]]" ;;
  esac
}
