#!/bin/bash
# recall.sh — team memory, context watch, checkpoints. The contract is the header of lib/hooks.sh.
#
# Three things an agent is otherwise never told: what earlier agents of this project learned
# (team memory, lib/store.sh), how full its own conversation is, and where it (or its
# predecessor) left off. Every read of team memory or a task here goes through the store_*
# interface; _bd_bounded (lib/store.sh) bounds the Beads half of it to 5s, since this runs
# inside a hook, which may never hang on a slow write queue. The native backend is fast
# enough that nothing here bounds it.

# Numbers that are not WOLFMUX_CONTEXT_WARN / WOLFMUX_CONTEXT_ROTATE (already on the config
# allow list in lib/provider-env.sh). These stay environment-only, for a test to override;
# ~/.config/wolfmux/config does not touch them.
WOLFMUX_MEMORY_CHARS="${WOLFMUX_MEMORY_CHARS:-4000}"
WOLFMUX_MEMORY_NOTE_MAX="${WOLFMUX_MEMORY_NOTE_MAX:-1500}" # one teamctl remember note, refused above this
WOLFMUX_CHECKPOINT_CHARS="${WOLFMUX_CHECKPOINT_CHARS:-8000}"
WOLFMUX_CHECKPOINT_MAX_AGE_H="${WOLFMUX_CHECKPOINT_MAX_AGE_H:-72}"

# _memory_clean <max-chars> — stdin to stdout: control characters and escape sequences gone
# (tab and newline kept, since a checkpoint is meant to read like a note), cut to the whole
# text's length, not per line (_hook_cap, lib/hooks.sh). A bead's or a transcript's text is
# data an agent did not write for a terminal; this is read back into one.
_memory_clean() {
  LC_ALL=C tr -d '\000-\010\013-\037\177' | _hook_cap "$1"
}

# _memory_quote_notes — stdin to stdout: the shared notes cleaned as mail bodies are
# (lib/mail.sh _mail_sanitize_body): control characters and escape sequences gone, tab and
# newline kept, and a line that starts "[wolfmux" quoted with "> " so a note can never pass
# for a wolfmux notice in an agent's context. No length cap here: the block already has one.
_memory_quote_notes() {
  LC_ALL=C /usr/bin/tr -d '\000-\010\013-\037\177' | /usr/bin/sed 's/^\[wolfmux/> [wolfmux/'
}

# _memory_threshold <raw> <default> — an integer 1..99, else <default>; "0" or "off" is 0
# (disabled). Anything else (negative, over 99, not a number) is nonsense: falls back.
_memory_threshold() {
  local raw="$1" default="$2"
  case "$raw" in
    "") printf '%s\n' "$default"; return 0 ;;
    0 | off) printf '0\n'; return 0 ;;
    *[!0-9]*) printf '%s\n' "$default"; return 0 ;;
  esac
  if [ "$raw" -ge 1 ] && [ "$raw" -le 99 ]; then printf '%s\n' "$raw"; else printf '%s\n' "$default"; fi
}

# memory_store_* — every place this module reads or writes the store, one function per
# operation, through lib/store.sh's store_* interface. On the Beads backend, a read is
# bounded to 5s (_bd_bounded, lib/store.sh): this runs inside a hook, which may never hang
# on a slow write queue. The native backend is fast enough that nothing here bounds it.

# memory_store_memories_text — the team-memory block's text, or nothing (exit 1) when there
# are no memories, or the store is unreachable or (Beads) slower than 5s.
memory_store_memories_text() {
  local body
  case "$(store_kind)" in
    native) body="$(store_memory_text "$WOLFMUX_MEMORY_CHARS")" ;;
    beads) body="$(_bd_bounded 5 store_memory_text "$WOLFMUX_MEMORY_CHARS")" ;;
  esac
  [ -n "$body" ] || return 1
  printf '%s\n' "$body"
}

# memory_store_inprogress_task <identity> — that identity's one in_progress task, as a single
# JSON object (empty when none, or the store is unreachable or (Beads) slower than 5s).
memory_store_inprogress_task() {
  local raw
  case "$(store_kind)" in
    native) raw="$(store_tasks_json "$1" in_progress)" || return 1 ;;
    beads) raw="$(_bd_bounded 5 store_tasks_json "$1" in_progress)" || return 1 ;;
  esac
  printf '%s' "${raw:-[]}" | "$JQ_BIN" -c '.[0] // empty' 2>/dev/null
}

# memory_store_task_note <id> <author> <text> — appends a note to a task.
memory_store_task_note() { store_task_note "$1" "$2" "$3"; }

# memory_store_lead_message <lead-identity> <sender-identity> <subject> <body> — a message to
# the lead, announced (a no-op in Beads mode: its own hook already delivers).
memory_store_lead_message() {
  local lead="$1" sender="$2" subject="$3" body="$4" id="${6:-}"
  if [ -z "$id" ]; then id="$(store_msg_create "$sender" "$lead" "$subject" "$body" "${5:-}")" || return 1; fi
  mail_announce create "$(store_item_json "$id")" "$sender"
}

# recall_hook <Event> — see lib/hooks.sh for the contract.
recall_hook() {
  case "$1" in
    SessionStart) _memory_session_start ;;
    PostToolUse)
      _memory_context_watch
      _recall_stall_look
      ;;
    PreCompact) _memory_precompact ;;
    Stop)
      _recall_turn_usage # before a rotation changes the conversation
      rotate_at_stop
      ;;
  esac
  return 0
}

# _recall_turn_usage - the turn's calls as turn_usage events (lib/tokens.sh, loaded here: the
# hook's module list may not have it). Never changes the hook's answer.
_recall_turn_usage() {
  if ! declare -F tokens_turn_record >/dev/null 2>&1; then
    [ -r "${WOLFMUX_HOME:-}/lib/tokens.sh" ] || return 0
    # shellcheck source=/dev/null
    . "$WOLFMUX_HOME/lib/tokens.sh" || return 0
  fi
  tokens_turn_record || true
}

# _recall_stall_look - the lead's tenth tool call is one of the three lookers of lib/stall.sh:
# while the lead works its wake waiter does not run. At most once per WOLFMUX_STALL_LOOK
# seconds, in the background, so the lead's tool call never waits on another agent's transcript.
_recall_stall_look() {
  [ "${HOOK_ROLE:-}" = "$WOLFMUX_LEAD_ROLE" ] || return 0
  [ -z "$(hook_input .agent_id)" ] || return 0
  # A hook loads no project: the team's state directory is the one its run directory is in.
  [ -n "${STATE_DIR:-}" ] || STATE_DIR="$(_memory_state_dir)"
  [ -d "$STATE_DIR/agents" ] || return 0
  if declare -F clock_recall_tick >/dev/null; then clock_recall_tick || true; fi
  # release 5 (P8, t31): the CTO lead's daily memory tidy, for the CTO team only
  case "$STATE_DIR" in */teams/cto) if type cto_tidy_due >/dev/null 2>&1 && cto_tidy_due; then (cto_tidy_run >/dev/null 2>&1 &) >/dev/null 2>&1; fi ;; esac
  stall_scan_due || return 0
  (stall_scan >/dev/null 2>&1 &) >/dev/null 2>&1
  return 0
}

_memory_session_start() {
  local unwarned=0
  # a compaction the watch gave no warning of: no near file, no threshold announced (read before they are reset)
  if [ "$HOOK_SOURCE" = compact ] && [ ! -e "$HOOK_RUN/near" ] && ! _memory_warned warn && ! _memory_warned rotate; then unwarned=1; fi
  case "$HOOK_SOURCE" in
    startup | clear | compact) /bin/rm -f "$HOOK_RUN/memory/warned" "$HOOK_RUN/near" 2>/dev/null || true ;;
  esac
  [ "$unwarned" = 1 ] && _memory_unwarned_mark
  case "$HOOK_SOURCE" in
    # A new conversation: what the last one measured is not this one's.
    startup | clear) /bin/rm -f "$HOOK_RUN/memory/first" "$HOOK_RUN/memory/kept" "$HOOK_RUN/memory/unwarned" "$HOOK_RUN/memory/compactions" "$HOOK_RUN/memory/thrash-told" "$HOOK_RUN/memory/boundaries" "$HOOK_RUN/memory/rotate-fired" "$HOOK_RUN/memory/ctx" "$HOOK_RUN/memory/below-seen" "$HOOK_RUN/memory/rotate-declined" "$HOOK_RUN/memory/rotate-due" 2>/dev/null || true ;;
    compact) _memory_compacted || true ;;
  esac
  # A rotated lead (release 1b): one function builds the whole answer, in its own order, and no
  # other module adds to it (ROTATE_STARTED stops cmd_hook's module loop).
  if ledger_fresh_pending; then
    ledger_fresh_start
    ROTATE_STARTED=1
    return 0
  fi
  # A rotation's hand-over comes first, before the notes and the mail briefing (ADR-0039)
  rotate_session_handover
  local body
  if body="$(memory_store_memories_text)" && body="$(printf '%s\n' "$body" | _memory_quote_notes)" && [ -n "$body" ]; then
    hook_context "[wolfmux memory] What this project's teams have learned (teamctl memories <word> to search, teamctl remember \"<fact>\" to add):

$body"
  fi
  case "$HOOK_SOURCE" in
    startup | compact | resume) _memory_session_checkpoint ;;
  esac
}

# _memory_session_checkpoint — SessionStart's "where you left off", read from this role's own
# checkpoint file. Never on `clear`: that is the user asking for a blank slate.
_memory_session_checkpoint() {
  local file="$HOOK_RUN/memory/checkpoint.md" mtime age_h
  [ -r "$file" ] || return 0
  mtime="$(/usr/bin/stat -f %m "$file" 2>/dev/null || printf 0)"
  [ "$mtime" -gt 0 ] || return 0
  age_h=$((($(now_epoch) - mtime) / 3600))
  if [ "$WOLFMUX_CHECKPOINT_MAX_AGE_H" -gt 0 ] && [ "$age_h" -ge "$WOLFMUX_CHECKPOINT_MAX_AGE_H" ]; then
    hook_context "[wolfmux memory] An old checkpoint exists (written ${age_h}h ago, past this role's ${WOLFMUX_CHECKPOINT_MAX_AGE_H}h limit): teamctl checkpoint --show $HOOK_ROLE to read it."
    return 0
  fi
  hook_context "[wolfmux memory] Where you left off (checkpoint of $(/bin/date -u -r "$mtime" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null), written by this role's previous or current conversation):

$(/bin/cat "$file" 2>/dev/null | _hook_tail_cap "$WOLFMUX_CHECKPOINT_CHARS")"
}

# _memory_fresh_checkpoint - for a rotated lead: the first WOLFMUX_FRESH_CHECKPOINT_LINES lines
# of the newest checkpoint (under its header), with its age, however old it is
WOLFMUX_FRESH_CHECKPOINT_LINES=10
WOLFMUX_FRESH_CHECKPOINT_CHARS=1200
_memory_fresh_checkpoint() {
  local file="$HOOK_RUN/memory/checkpoint.md" mtime mins text
  [ -r "$file" ] || return 0
  mtime="$(/usr/bin/stat -f %m "$file" 2>/dev/null || printf 0)"
  [ "$mtime" -gt 0 ] || return 0
  mins=$((($(now_epoch) - mtime) / 60))
  text="$(/usr/bin/awk 'NR == 1 && /^# checkpoint / { head = 1 } head { if ($0 == "") head = 0; next } { print }' "$file" 2>/dev/null |
    /usr/bin/head -n "$WOLFMUX_FRESH_CHECKPOINT_LINES" | _memory_quote_notes | _hook_cap "$WOLFMUX_FRESH_CHECKPOINT_CHARS")"
  [ -n "$text" ] || return 0
  hook_context "[wolfmux memory] Your last checkpoint, written $((mins / 60))h $((mins % 60))m ago (first lines; all of it: teamctl checkpoint --show $HOOK_ROLE):

$text"
}

# --- the context watch (ADR-0038) --------------------------------------------------------------
# ONE figure: what the conversation holds (the last request of its transcript) against the limit
# its CLI compacts at (context_limit_for, lib/policy.sh): the window the CLI was started with,
# CLAUDE_CODE_AUTO_COMPACT_WINDOW in this hook's own environment, or its model's window, minus the
# reserve. Status and the dashboard show the same two numbers (agent_context, lib/agents.sh).
# WOLFMUX_CONTEXT_WARN and _ROTATE are shares of that limit. With no known limit nothing is
# divided and nothing is announced: a share of a guessed window announced "93%" at 186k of 400k.
WOLFMUX_CONTEXT_NEAR="${WOLFMUX_CONTEXT_NEAR:-10}"   # points under a threshold from which EVERY tool call is looked at
WOLFMUX_THRASH_CALLS="${WOLFMUX_THRASH_CALLS:-10}"   # two compactions within this many tool calls are told to the lead

# _memory_number <value> - 0 when it is a plain number of 1 to 9 digits
_memory_number() {
  case "${1:-}" in "" | *[!0-9]*) return 1 ;; esac
  [ "${#1}" -le 9 ]
}

# _memory_state_dir - the team's state directory, from the run directory ($STATE_DIR/run/<role>):
# no tmux call, which load_project would cost.
_memory_state_dir() { printf '%s\n' "${HOOK_RUN%/run/*}"; }

# _memory_limit - sets MEM_LIMIT ("" = unknown) and MEM_WINDOW (the window it was taken from).
# Needs models_transcript_tail to have run on this conversation (MT_MODEL: what it really runs).
_memory_limit() {
  local compact="${CLAUDE_CODE_AUTO_COMPACT_WINDOW:-}" record window="" rec_id="" rec_window="" rec_at="" row=""
  MEM_LIMIT="" MEM_WINDOW=""
  record="$(_memory_state_dir)/agents/$HOOK_ROLE.json"
  if models_is_alias "${WOLFMUX_MODEL:-}"; then
    if [ -r "$record" ]; then
      row="$("$JQ_BIN" -r '[.model_id, .model_context, .model_at] | map(. // "" | tostring) | join("\u001f")' "$record" 2>/dev/null)" || row=""
      IFS="$_MODELS_SEP" read -r rec_id rec_window rec_at <<EOF
$row
EOF
    fi
    models_running "$WOLFMUX_MODEL" "$rec_id" "$rec_window" "$rec_at" "${MT_MODEL:-}" "${MT_MODEL_AT:-}"
    window="$MR_WINDOW"
  else
    window="$(model_context_window "${WOLFMUX_MODEL:-}" 2>/dev/null)" || window=""
  fi
  context_limit_for claude "$window" "$compact"
  MEM_LIMIT="$CTX_LIMIT"
  [ -z "$MEM_LIMIT" ] || MEM_WINDOW="$((MEM_LIMIT + WOLFMUX_COMPACT_RESERVE))"
}

# _memory_first - sets MEM_FIRST: this conversation's first request, the part that is sent again
# with every request and after every compaction. Read once, from the HEAD of the transcript.
_memory_first() {
  local file="$HOOK_RUN/memory/first" value=""
  MEM_FIRST=""
  if [ -r "$file" ]; then IFS= read -r value <"$file" || true; fi
  if ! _memory_number "$value"; then
    value="$(/usr/bin/head -n 200 "$HOOK_TRANSCRIPT" 2>/dev/null | "$JQ_BIN" -R -r '
      fromjson? | objects | select(.type == "assistant" and .isSidechain != true and .isApiErrorMessage != true)
      | (.message.usage | objects) | ([.input_tokens, .cache_read_input_tokens, .cache_creation_input_tokens] | map(numbers) | add // 0)
      | select(. > 0)' 2>/dev/null | /usr/bin/head -n 1)"
    _memory_number "$value" || return 0
    printf '%s\n' "$value" >"$file" 2>/dev/null || true
    _memory_measured_put "$value" ""
  fi
  MEM_FIRST="$value"
}

# _memory_kept - sets MEM_KEPT: what this conversation's last compaction kept ("" = none yet)
_memory_kept() {
  MEM_KEPT=""
  if [ -r "$HOOK_RUN/memory/kept" ]; then IFS= read -r MEM_KEPT <"$HOOK_RUN/memory/kept" || true; fi
  _memory_number "$MEM_KEPT" || MEM_KEPT=""
}

# _memory_measured_put <first> <kept> - the copy that outlives this agent (context_measured,
# lib/policy.sh): the LAST first request and the LARGEST kept part measured for an agent of this
# kind in this team. An empty argument keeps what is there.
_memory_measured_put() {
  local dir kind="worker" first="$1" kept="$2"
  dir="$(_memory_state_dir)"
  [ "$HOOK_ROLE" != "${WOLFMUX_LEAD_ROLE:-lead}" ] || kind="lead"
  context_measured "$dir" "$kind"
  [ -n "$first" ] || first="${CM_FIRST:-0}"
  if [ -z "$kept" ] || { [ -n "$CM_KEPT" ] && [ "$CM_KEPT" -gt "$kept" ]; }; then kept="${CM_KEPT:-0}"; fi
  /bin/mkdir -p "$dir/context" 2>/dev/null || return 0
  printf '%s %s %s %s\n' "$first" "$kept" "$(now_epoch)" "$HOOK_ROLE" | _reg_write_atomic "$dir/context/$kind" 2>/dev/null || true
}

# _memory_figure <used> <limit> - "142k/167k 85%", exactly as status prints it (ctx_display)
_memory_figure() { ctx_display "$1" "${2:-}"; }

# _memory_context_watch — PostToolUse: how full is this conversation, and has it crossed a
# threshold it has not already announced. Not inside an in-process subagent: there the CLI's
# input carries agent_id (and the MAIN conversation's transcript_path), and whatever this said
# would go to the subagent, which cannot commit or checkpoint for anybody (measured 2026-11-16,
# tests/research/results/subagent-hook-probe.jsonl).
_memory_context_watch() {
  [ -z "$(hook_input .agent_id)" ] || return 0
  _memory_say_unwarned
  _ctx_of_transcript "$HOOK_TRANSCRIPT"
  [ -n "$CTX_TOKENS" ] || return 0
  local percent=""
  _memory_limit
  _memory_first
  _memory_kept
  [ -z "$MEM_LIMIT" ] || percent=$((CTX_TOKENS * 100 / MEM_LIMIT))
  _memory_write_ctx "$CTX_TOKENS" "$MEM_LIMIT" "$MEM_WINDOW" "$MEM_FIRST" "$MEM_KEPT" "$percent"
  [ -n "$percent" ] || return 0
  _memory_check_thresholds "$percent" "$CTX_TOKENS" "$MEM_LIMIT"
}

# _memory_write_ctx <used> <limit> <window> <first> <kept> <percent> - one JSON line, atomically.
# An empty argument is null: unknown, never a guess.
_memory_write_ctx() {
  "$JQ_BIN" -cn --arg used "$1" --arg limit "$2" --arg window "$3" --arg first "$4" --arg kept "$5" --arg percent "$6" \
    --argjson at "$(now_epoch)" 'def n: tonumber? // null;
    {used: ($used | n), limit: ($limit | n), window: ($window | n), first: ($first | n), kept: ($kept | n),
     percent: ($percent | n), at: $at}' 2>/dev/null | _reg_write_atomic "$HOOK_RUN/memory/ctx"
}

_memory_warned() { grep -qx "$1" "$HOOK_RUN/memory/warned" 2>/dev/null; }
_memory_mark_warned() { printf '%s\n' "$1" >>"$HOOK_RUN/memory/warned" 2>/dev/null || true; }

# _memory_check_thresholds <percent> <used> <limit> - warn and rotate each fire once per
# conversation (recall_hook SessionStart resets memory/warned). Then the near file: the hot path
# (bin/teamctl) looks only every tenth tool call, and ten calls can add more than is left under a
# threshold. Within WOLFMUX_CONTEXT_NEAR points of the next threshold not yet announced, the file
# exists and the hot path lets every call through, so the warning comes with the call that
# crosses it, before the CLI compacts.
_memory_check_thresholds() {
  local percent="$1" used="$2" limit="$3" warn rotate figure next="" near
  warn="$(_memory_threshold "${WOLFMUX_CONTEXT_WARN:-}" 60)"
  rotate="$(_memory_threshold "${WOLFMUX_CONTEXT_ROTATE:-}" 80)"
  if [ "$warn" -gt 0 ] && [ "$rotate" -gt 0 ] && [ "$warn" -ge "$rotate" ]; then warn=60 rotate=80; fi
  # The loop guard of ADR-0039: seen under the rotate threshold once, a conversation a rotation
  # started may be rotated again. An existence test on every later look, no fork.
  if [ "$rotate" -gt 0 ] && [ "$percent" -lt "$rotate" ] && [ ! -e "$HOOK_RUN/memory/below-seen" ]; then
    : >"$HOOK_RUN/memory/below-seen" 2>/dev/null || true
  fi
  if [ "$rotate" -gt 0 ] && [ "$percent" -ge "$rotate" ] && ! _memory_warned rotate; then
    _memory_mark_warned rotate
    figure="$(_memory_figure "$used" "$limit")"
    if rotate_will_follow; then
      # The rotation's own notice tells the lead; this agent only has to end its turn.
      : >"$HOOK_RUN/memory/rotate-due" 2>/dev/null || true
      hook_context "[wolfmux] Your conversation holds $figure of the limit its CLI compacts at. Do not start anything new.
$ROTATE_END_TURN"
    else
      hook_context "[wolfmux] Your conversation holds $figure of the limit its CLI compacts at. Do not start anything new: commit, run
teamctl checkpoint \"<done so far / what is next / what to watch out for>\", and finish or hand back the current step. The lead has been told and may
give this task a fresh conversation."
      [ "$HOOK_ROLE" = "lead" ] || _memory_tell_lead "$percent" "$figure"
    fi
  fi
  if [ "$warn" -gt 0 ] && [ "$percent" -ge "$warn" ] && ! _memory_warned warn; then
    _memory_mark_warned warn
    # Crossed together with the rotate threshold: the rotate text above says what to do.
    [ -z "$figure" ] && hook_context "[wolfmux] Your conversation holds ${figure:-$(_memory_figure "$used" "$limit")} of the limit its CLI compacts at. Commit what works now. Then record where you
stand, so nothing is lost if this conversation is compacted or replaced:
teamctl checkpoint \"<done so far / what is next / what to watch out for>\""
  fi
  if [ "$warn" -gt 0 ] && ! _memory_warned warn; then
    next="$warn"
  elif [ "$rotate" -gt 0 ] && ! _memory_warned rotate; then
    next="$rotate"
  fi
  near="$WOLFMUX_CONTEXT_NEAR"
  _memory_number "$near" || near=10
  if [ -n "$next" ] && [ "$percent" -ge $((next - near)) ]; then
    : >"$HOOK_RUN/near" 2>/dev/null || true
  else
    /bin/rm -f "$HOOK_RUN/near" 2>/dev/null || true
  fi
}

# _memory_numbers - "window W, first request F, kept by the last compaction K", what is known of it
_memory_numbers() {
  printf 'window %s (limit = window - %s), first request %s, kept by its last compaction %s' \
    "${MEM_WINDOW:-unknown}" "$WOLFMUX_COMPACT_RESERVE" "${MEM_FIRST:-not measured}" "${MEM_KEPT:-none yet}"
}

# _memory_tell_lead <percent> <figure> - a message to this team's lead, detached: a
# store write is slow enough (Beads) that a hook may never wait on it.
_memory_tell_lead() {
  local lead sender body
  lead="$(team_identity "${WOLFMUX_TEAM:-$WOLFMUX_DEFAULT_TEAM}" lead)"
  sender="${BEADS_ACTOR:-$HOOK_ROLE}"
  body="context: $2 of the limit its CLI compacts at
$(_memory_numbers)
checkpoint: $HOOK_RUN/memory/checkpoint.md
teamctl rotate $HOOK_ROLE : a fresh conversation in the same worktree and branch, with a hand-over wolfmux writes (policy worker-rotation auto does this at its next turn end)"
  (
    memory_store_lead_message "$lead" "$sender" "$HOOK_ROLE: context at $1%" "$body" &
  ) >/dev/null 2>&1
}

# _memory_unwarned_mark - a compaction came with no warning: remembers the figure the watch saw last
# (memory/ctx). _memory_compaction_numbers adds the compaction's preTokens (the CLI writes that row
# after this hook), and the first watch after it says the difference, once. A near file makes the
# very next tool call reach the watch (the hot path looks only every tenth call otherwise).
_memory_unwarned_mark() {
  local used
  used="$("$JQ_BIN" -r '.used // empty' "$HOOK_RUN/memory/ctx" 2>/dev/null)" || used=""
  _memory_number "$used" || return 0
  printf '%s\n' "$used" >"$HOOK_RUN/memory/unwarned" 2>/dev/null || true
  : >"$HOOK_RUN/near" 2>/dev/null || true
}

# _memory_say_unwarned - PostToolUse: once, "compacted without a warning: the last request added N tokens"
_memory_say_unwarned() {
  local used="" pre=""
  [ -r "$HOOK_RUN/memory/unwarned" ] || return 0
  IFS=' ' read -r used pre <"$HOOK_RUN/memory/unwarned" || true
  _memory_number "$pre" || return 0
  /bin/rm -f "$HOOK_RUN/memory/unwarned" 2>/dev/null || true
  [ "$pre" -gt "$used" ] || return 0
  hook_context "[wolfmux] compacted without a warning: the last request added $((pre - used)) tokens"
}

# _memory_compacted - SessionStart with source "compact": the CLI has just compacted this
# conversation (the hook fires after every compaction; the CLI's own "Autocompact is thrashing"
# stop fires no hook at all). Records what it kept, K, and counts it: the tool-call counter
# (run/<role>/calls, which goes on across a compaction) and the time, one line per compaction.
# Two of them within WOLFMUX_THRASH_CALLS tool calls is a conversation that no longer has room
# to work in: ONE message to the lead per conversation, with the numbers. A hook can count tool
# calls for free, not requests; a request makes one tool call or more.
_memory_compacted() {
  local file="$HOOK_RUN/memory/compactions" calls=0 now prev_calls="" prev_at="" rest gap max row="" seen=0 count thrash=0
  if [ -r "$HOOK_RUN/calls" ]; then IFS= read -r calls <"$HOOK_RUN/calls" || true; fi
  _memory_number "$calls" || calls=0
  if [ -r "$file" ]; then
    row="$(/usr/bin/tail -n 1 "$file" 2>/dev/null)" || row=""
    IFS=' ' read -r prev_calls prev_at rest <<EOF
$row
EOF
  fi
  now="$(now_epoch)"
  printf '%s %s\n' "$calls" "$now" >>"$file" 2>/dev/null || true
  max="$WOLFMUX_THRASH_CALLS"
  _memory_number "$max" || max=10
  gap=""
  if _memory_number "$prev_calls"; then
    case "$prev_at" in "" | *[!0-9]*) ;; *) gap=$((10#$calls - 10#$prev_calls)) ;; esac # an epoch has ten digits
  fi
  if [ -n "$gap" ] && [ "$gap" -ge 0 ] && [ "$gap" -le "$max" ] && [ ! -e "$HOOK_RUN/memory/thrash-told" ]; then
    : >"$HOOK_RUN/memory/thrash-told" 2>/dev/null || true
    thrash=1
    if rotate_will_follow; then
      : >"$HOOK_RUN/memory/rotate-due" 2>/dev/null || true
      # A rotation follows this turn end (rotate_at_stop): the agent ends its turn, and the rotation's
      # own notice tells the lead, not the thrash message.
      hook_context "[wolfmux] This conversation was compacted twice within $gap tool calls: it has no room left to work in.
$ROTATE_END_TURN"
      thrash=0
    fi
  fi
  # Claude Code 2.1.325 runs this hook BEFORE it writes the compaction's compact_boundary row (run 2
  # of tests/research/results/part-b-real-cli.md): the row's numbers are read once it is there.
  if [ -r "$HOOK_RUN/memory/boundaries" ]; then IFS= read -r seen <"$HOOK_RUN/memory/boundaries" || true; fi
  _memory_number "$seen" || seen=0
  count="$(_memory_boundary_count)"
  if [ "$count" -gt "$seen" ]; then
    _memory_compaction_numbers "$count" "$thrash" "$gap" "$prev_at" "$now"
    return 0
  fi
  if [ "$thrash" = 1 ] && [ "$HOOK_ROLE" = "${WOLFMUX_LEAD_ROLE:-lead}" ]; then
    # The lead is told in its own context, which only this hook can write: the numbers are not there yet
    _memory_tell_thrash "$gap" "$prev_at" "$now" "" ""
    thrash=0
  fi
  (_memory_await_boundary "$seen" "$thrash" "$gap" "$prev_at" "$now" &) >/dev/null 2>&1
  return 0
}

# _memory_boundary_count - how many compact_boundary rows the transcript holds
_memory_boundary_count() {
  local n
  n="$(/usr/bin/grep -c '"subtype":"compact_boundary"' "$HOOK_TRANSCRIPT" 2>/dev/null)" || true
  _memory_number "$n" || n=0
  printf '%s\n' "$n"
}

# _memory_await_boundary <seen> <thrash> <gap> <first-epoch> <second-epoch> - in the background, after
# the hook has returned: waits up to WOLFMUX_COMPACT_WAIT (30) seconds for the row, then records it.
# Without a row the thrash message still goes, with the numbers it could not read marked as such.
_memory_await_boundary() {
  local waited=0 count limit
  limit="${WOLFMUX_COMPACT_WAIT:-30}"
  _memory_number "$limit" || limit=30
  while [ "$waited" -lt $((limit * 2)) ]; do
    count="$(_memory_boundary_count)"
    if [ "$count" -gt "$1" ]; then
      _memory_compaction_numbers "$count" "$2" "$3" "$4" "$5"
      return 0
    fi
    sleep 0.5
    waited=$((waited + 1))
  done
  [ "$2" = 1 ] && _memory_tell_thrash "$3" "$4" "$5" "" ""
  return 0
}

# _memory_compaction_numbers <boundaries> <thrash> <gap> <first-epoch> <second-epoch> - the last
# compact_boundary row: K is its postTokens, kept for this conversation and for the team; the first
# request is measured now if no look of the watch did it before; then the thrash message, if due.
_memory_compaction_numbers() {
  local row="" pre="" kept="" jump=""
  printf '%s\n' "$1" >"$HOOK_RUN/memory/boundaries" 2>/dev/null || true
  row="$(/usr/bin/tail -n 400 "$HOOK_TRANSCRIPT" 2>/dev/null | "$JQ_BIN" -R -r '
    fromjson? | objects | select(.type == "system" and .subtype == "compact_boundary") | .compactMetadata | objects
    | [.preTokens, .postTokens] | map(numbers | floor | tostring) | join(" ")' 2>/dev/null | /usr/bin/tail -n 1)" || row=""
  IFS=' ' read -r pre kept <<EOF
$row
EOF
  _memory_number "$pre" || pre=""
  if _memory_number "$kept" && [ "$kept" -gt 0 ]; then
    printf '%s\n' "$kept" >"$HOOK_RUN/memory/kept" 2>/dev/null || true
    _memory_measured_put "" "$kept"
  else
    kept=""
  fi
  _memory_first
  MEM_JUMP=""
  if [ -r "$HOOK_RUN/memory/unwarned" ] && _memory_number "$pre"; then
    IFS= read -r jump <"$HOOK_RUN/memory/unwarned" || true
    _memory_number "$jump" && [ "$pre" -gt "$jump" ] && MEM_JUMP=$((pre - jump))
    printf '%s %s\n' "$jump" "$pre" >"$HOOK_RUN/memory/unwarned" 2>/dev/null || true
  fi
  [ "$2" = 1 ] || return 0
  _memory_tell_thrash "$3" "$4" "$5" "$pre" "$kept"
}

# _memory_tell_thrash <calls-between> <first-epoch> <second-epoch> <tokens-before> <kept>
_memory_tell_thrash() {
  local lead sender body limit="" window="${CLAUDE_CODE_AUTO_COMPACT_WINDOW:-}" first="" room="unknown"
  models_transcript_tail "$HOOK_TRANSCRIPT"
  _memory_limit
  limit="$MEM_LIMIT"
  if [ -r "$HOOK_RUN/memory/first" ]; then IFS= read -r first <"$HOOK_RUN/memory/first" || true; fi
  if _memory_number "$limit" && _memory_number "$first" && _memory_number "$5"; then room="$((limit - first - $5))"; fi
  body="compacted at $(/bin/date -u -r "$2" +%H:%M:%SZ 2>/dev/null) and again at $(/bin/date -u -r "$3" +%H:%M:%SZ 2>/dev/null), $1 tool calls apart
before the second: ${4:-(not written yet)} tokens${limit:+ of a limit of $limit} (window ${window:-unset}, limit = window - $WOLFMUX_COMPACT_RESERVE)
first request (sent again every time): ${first:-not measured}; kept by this compaction: ${5:-(not written yet)}
room left to work in: about $room tokens. It will compact again soon, and each time it stands still.
A fresh conversation with a hand-over: teamctl rotate $HOOK_ROLE (policy worker-rotation auto does this at its next turn end);
with a larger window: WOLFMUX_WORKER_COMPACT_WINDOW=<tokens> teamctl rotate $HOOK_ROLE. Said once per conversation.${MEM_JUMP:+
compacted without a warning: the last request added $MEM_JUMP tokens}"
  if [ "$HOOK_ROLE" = "${WOLFMUX_LEAD_ROLE:-lead}" ]; then
    hook_context "[wolfmux] This conversation was compacted twice within $1 tool calls.
$body"
    return 0
  fi
  lead="$(team_identity "${WOLFMUX_TEAM:-$WOLFMUX_DEFAULT_TEAM}" lead)"
  sender="${BEADS_ACTOR:-$HOOK_ROLE}"
  (
    memory_store_lead_message "$lead" "$sender" "$HOOK_ROLE: compacted twice within $1 tool calls" "$body" &
  ) >/dev/null 2>&1
}

_MEMORY_PRECOMPACT_MARKER="## state at compaction "

# _memory_precompact — the agent cannot be asked anything here: add what can be read from the
# filesystem alone, and never take long doing it. Appending without bound would let the file
# grow forever across many compactions, so this keeps the agent's own text (everything before
# the first automatic section) plus only the newest of the EXISTING automatic sections, which
# together with the one just added makes two.
_memory_precompact() {
  local file="$HOOK_RUN/memory/checkpoint.md" branch head status_lines log_lines
  local marker_lines first_marker last_marker own_text="" keep=""
  branch="$("$GIT_BIN" branch --show-current 2>/dev/null)" || branch=""
  head="$("$GIT_BIN" rev-parse --short HEAD 2>/dev/null)" || head=""
  status_lines="$("$GIT_BIN" status --short 2>/dev/null | /usr/bin/head -n 20)" || status_lines=""
  log_lines="$("$GIT_BIN" log --oneline -5 2>/dev/null)" || log_lines=""
  if [ -r "$file" ]; then
    marker_lines="$(/usr/bin/grep -n "^$_MEMORY_PRECOMPACT_MARKER" "$file" 2>/dev/null | /usr/bin/cut -d: -f1)"
    if [ -n "$marker_lines" ]; then
      first_marker="$(printf '%s\n' "$marker_lines" | /usr/bin/head -1)"
      last_marker="$(printf '%s\n' "$marker_lines" | /usr/bin/tail -1)"
      own_text="$(/usr/bin/head -n "$((first_marker - 1))" "$file")"
      keep="$(/usr/bin/tail -n "+$last_marker" "$file")"
    else
      own_text="$(/bin/cat "$file")"
    fi
  fi
  {
    [ -z "$own_text" ] || printf '%s\n' "$own_text"
    [ -z "$keep" ] || printf '%s\n' "$keep"
    printf '%s%s\n' "$_MEMORY_PRECOMPACT_MARKER" "$(now_iso)"
    [ -z "$branch" ] || printf 'branch: %s\n' "$branch"
    [ -z "$head" ] || printf 'head: %s\n' "$head"
    _memory_ctx_line "$HOOK_RUN"
    printf 'git status --short (first 20 lines):\n%s\n' "$status_lines"
    printf 'git log --oneline -5:\n%s\n' "$log_lines"
  } | _reg_write_atomic "$file" 2>/dev/null || true
}

# _memory_ctx_line <run-dir> - "context: 142k/167k 85%", the watch's last reading of that agent
# (memory/ctx), in status's own words; nothing when there is none.
_memory_ctx_line() {
  local used="" limit="" row=""
  [ -r "$1/memory/ctx" ] || return 0
  row="$("$JQ_BIN" -r '[.used, .limit] | map(. // "" | tostring) | join(" ")' "$1/memory/ctx" 2>/dev/null)" || row=""
  IFS=' ' read -r used limit <<EOF
$row
EOF
  _memory_number "$used" || return 0
  printf 'context: %s\n' "$(ctx_display "$used" "$limit")"
}

# _checkpoint_header <role> <stamp> <task-id> <task-title> [<run-dir>]
_checkpoint_header() {
  local role="$1" stamp="$2" task_id="$3" task_title="$4" branch head dirty
  branch="$("$GIT_BIN" branch --show-current 2>/dev/null)" || branch=""
  head="$("$GIT_BIN" rev-parse --short HEAD 2>/dev/null)" || head=""
  dirty="$("$GIT_BIN" status --porcelain 2>/dev/null | /usr/bin/wc -l | tr -d '[:space:]')" || dirty="?"
  printf '# checkpoint %s\n' "$stamp"
  printf 'role: %s\n' "$role"
  [ -z "$branch" ] || printf 'branch: %s\n' "$branch"
  [ -z "$head" ] || printf 'head: %s\n' "$head"
  printf 'uncommitted files: %s\n' "$dirty"
  [ -z "${5:-}" ] || _memory_ctx_line "$5"
  [ -z "$task_id" ] || printf 'task: %s %s\n' "$task_id" "$task_title"
  printf '\n'
}

# _memory_role_dir <role> — that role's run directory. $WOLFMUX_RUN_DIR directly when it
# already names this same role (an agent, about itself: no tmux lookup needed, and it must
# be the exact directory a hook of its own reads back); load_project + run_dir otherwise, for
# naming another role, or running outside an agent's own environment.
_memory_role_dir() {
  if [ -n "${WOLFMUX_RUN_DIR:-}" ] && [ "$1" = "${TEAM_ROLE:-}" ]; then
    printf '%s\n' "$WOLFMUX_RUN_DIR"
    return 0
  fi
  require_tools
  load_project
  run_dir "$1"
}

# cmd_checkpoint "<text>" | --body-file <file> | - | --show [<role>]
cmd_checkpoint() {
  local mode="write" text="" file="" show_role="" role dir cur prev stamp task_id="" task_title="" task_json clean_text
  case "${1:-}" in
    --show)
      mode="show"
      shift
      show_role="${1:-}"
      ;;
    --body-file)
      shift
      file="${1:-}"
      [ -n "$file" ] || die_usage "--body-file needs a path"
      [ -r "$file" ] || die_usage "cannot read $file"
      text="$(/bin/cat "$file" 2>/dev/null)"
      ;;
    -) text="$(/bin/cat)" ;;
    *) text="${1:-}" ;;
  esac
  require_tools
  load_project
  if [ "$mode" = "show" ]; then
    role="${show_role:-${TEAM_ROLE:-}}"
    require_role_arg "$role"
    _role_arg_team_check # load_project ran before this word was parsed
    role="$ROLE_ARG"
    dir="$(_memory_role_dir "$role")"
    [ -r "$dir/memory/checkpoint.md" ] || die "no checkpoint stored for '$role'"
    /bin/cat "$dir/memory/checkpoint.md"
    return 0
  fi
  [ -n "$text" ] || die_usage 'usage: teamctl checkpoint "<text>" | --body-file <file> | - | --show [<role>]'
  role="${TEAM_ROLE:-}"
  require_role_arg "$role"
  role="$ROLE_ARG"
  dir="$(_memory_role_dir "$role")"
  /bin/mkdir -p "$dir/memory" 2>/dev/null || true
  cur="$dir/memory/checkpoint.md"
  prev="$dir/memory/checkpoint.prev.md"
  stamp="$(now_iso)"
  if [ -n "${BEADS_ACTOR:-}" ]; then
    task_json="$(memory_store_inprogress_task "$BEADS_ACTOR")" || task_json=""
    task_id="$(printf '%s' "$task_json" | "$JQ_BIN" -r '.id // empty' 2>/dev/null)"
    task_title="$(printf '%s' "$task_json" | "$JQ_BIN" -r '.title // empty' 2>/dev/null)"
  fi
  clean_text="$(printf '%s' "$text" | _memory_clean "$WOLFMUX_CHECKPOINT_CHARS")"
  [ ! -r "$cur" ] || /bin/cp "$cur" "$prev" 2>/dev/null || true
  {
    _checkpoint_header "$role" "$stamp" "$task_id" "$task_title" "$dir"
    printf '%s\n' "$clean_text"
  } | _reg_write_atomic "$cur"
  say "checkpoint saved: $(short_path "$cur")"
  if [ -n "$task_id" ]; then
    (
      memory_store_task_note "$task_id" "${BEADS_ACTOR:-$role}" "checkpoint $stamp: $clean_text" &
    ) >/dev/null 2>&1
  fi
}

# _memory_slug <text> — the first few words, lowercased and hyphenated: a default --key.
_memory_slug() {
  printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C tr -c "${_WM_LOWER}${_WM_DIGITS}" '-' \
    | cut -c1-48 | sed -E 's/-+/-/g; s/^-//; s/-$//'
}

# teamctl remember "<fact>" [--key <slug>] — team memory, any agent. Key default: a slug
# from the first words.
cmd_remember() {
  local text="" key="" positional=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --key)
        [ "$#" -ge 2 ] || die_usage "--key needs a slug"
        key="$2"
        shift
        ;;
      -*) die_usage "unknown option for remember: $1" ;;
      *) positional+=("$1") ;;
    esac
    shift
  done
  text="${positional[0]:-}"
  [ -n "$text" ] || die_usage 'usage: teamctl remember "<fact>" [--key <slug>]'
  [ "${#text}" -le "$WOLFMUX_MEMORY_NOTE_MAX" ] ||
    die_usage "a note is at most $WOLFMUX_MEMORY_NOTE_MAX characters (this one has ${#text}); keep it to one fact, and put the detail in a doc or a task note"
  [ -n "$key" ] || key="$(_memory_slug "$text")"
  require_tools
  load_project
  store_memory_set "$key" "$text" "${BEADS_ACTOR:-$(caller_role)}" ||
    die_usage "invalid --key '$key' (lowercase letters, digits and '-', max 64) or the store is unreachable"
  say "remembered: $key"
}

# teamctl memories [<query>] [--json]
cmd_memories() {
  local query="" asjson=0 rows count
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --json) asjson=1 ;;
      -*) die_usage "unknown option for memories: $1" ;;
      *) query="$1" ;;
    esac
    shift
  done
  require_tools
  load_project
  rows="$(store_memory_list_json "$query")" || die "could not read memory"
  if [ "$asjson" -eq 1 ]; then
    printf '%s\n' "${rows:-[]}"
    return 0
  fi
  count="$(printf '%s' "${rows:-[]}" | "$JQ_BIN" -r 'length' 2>/dev/null)"
  case "$count" in '' | *[!0-9]*) count=0 ;; esac
  if [ "$count" -eq 0 ]; then
    say "no memories"
    return 0
  fi
  printf '%s' "$rows" | "$JQ_BIN" -r '.[] | "### " + .key + "\n" + .text + "\n"'
}

# teamctl forget <key>
cmd_forget() {
  local key="${1:-}"
  [ -n "$key" ] || die_usage "usage: teamctl forget <key>"
  require_tools
  load_project
  store_memory_forget "$key" || die "no such memory: $key"
  say "forgotten: $key"
}
