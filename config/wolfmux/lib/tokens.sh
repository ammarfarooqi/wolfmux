#!/bin/bash
# tokens.sh — what the agents used, read from Claude Code's transcripts. Report only: nothing
# here runs inside an agent's own commands, only when somebody asks for the numbers.
#
# Every number is an ESTIMATE: "tokens the assignee used while the task was in progress".
#
# Where the rows are (measured with Claude Code on macOS, 2026-12-05):
#   <projects>/<folder>/<session-id>.jsonl                          the conversation
#   <projects>/<folder>/<session-id>/subagents/agent-<id>.jsonl     its in-process subagents,
#                                                                   not repeated in the first file
# One answer is written as several rows with one message.id: each id counts once, last row wins.
#
# A worker with its own worktree owns its folder, so every file in it is the worker's, and the
# folder is found by name after the record and the lane are gone. A lead (and a worker without a
# worktree) shares its folder, so only the conversation on record is read; a span that this one
# conversation does not cover is "unmeasured", never a part sum.

# how long before the end of a span a shared-folder conversation may fall silent
_TOKENS_END_SLACK=600

_tokens_slug() { printf '%s' "$1" | LC_ALL=C sed 's|[^A-Za-z0-9]|-|g'; }
_tokens_epoch() { date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$1" +%s 2>/dev/null; }

# the folder name of the project's lane folder: lanes may be gone, so only its parent is resolved
_tokens_trees_slug() {
  local data
  data="$(cd "$WOLFMUX_DATA" 2>/dev/null && pwd -P)" || data="$WOLFMUX_DATA"
  _tokens_slug "$data/worktrees/$PROJECT_KEY"
}

# _tokens_rows <file> — one line per usage row: id, time, model, input, output, cache read,
# cache write, ISO week. Half-written and foreign lines are skipped.
_tokens_rows() {
  LC_ALL=C grep -F '"usage"' "$1" 2>/dev/null | "$JQ_BIN" -Rr '
    fromjson? | select(type == "object" and .type == "assistant") | . as $r
    | .message | select(type == "object" and (.usage | type) == "object")
    | ($r.timestamp // "" | .[0:19]) as $t | select($t != "")
    | [(.id // $r.uuid // ""), $t + "Z", (.model // "unknown"),
       (.usage.input_tokens // 0), (.usage.output_tokens // 0),
       (.usage.cache_read_input_tokens // 0), (.usage.cache_creation_input_tokens // 0),
       (try ($t + "Z" | fromdateiso8601 | strftime("%G-W%V")) catch "unknown")] | @tsv' 2>/dev/null
  return 0
}

# _tokens_bounds <file> — "<first time> <last time>" of a transcript, nothing if it has none
_tokens_bounds() {
  local first last
  first="$(LC_ALL=C awk '{ i = index($0, "\"timestamp\":\""); if (i) { print substr($0, i + 13, 19); exit } }' "$1" 2>/dev/null)"
  [ -n "$first" ] || return 0
  last="$(tail -n 40 "$1" 2>/dev/null | LC_ALL=C awk '/}$/ { i = index($0, "\"timestamp\":\""); if (i) { v = substr($0, i + 13, 19); if (v > t) t = v } } END { print t }')"
  printf '%sZ %sZ\n' "$first" "${last:-$first}"
}

_tokens_changed_since() { # <file> <epoch>
  local m
  m="$(stat -f %m "$1" 2>/dev/null)" || return 1
  [ "$m" -ge "$2" ]
}

# _tokens_periods — every in-progress period of every task, as JSON: {ref, a, s, e, open}.
# s is "" when the period began before status events were recorded. Rows in rowid order.
_tokens_periods() {
  local events held
  events="$(_sq "SELECT COALESCE((SELECT json_group_array(json(x)) FROM (
    SELECT json_object('ref', ref, 'at', at, 'd', json(detail)) AS x FROM event WHERE kind='status' ORDER BY rowid)), '[]');" '{}')" || return 1
  held="$(_sq "SELECT COALESCE((SELECT json_group_array(json_object('ref','t'||id,'a',assignee,'s',status_since)) FROM task WHERE status='in_progress'), '[]');" '{}')" || return 1
  printf '%s\n%s\n' "$events" "$held" | "$JQ_BIN" -cs --arg now "$(now_iso)" '
    .[1] as $held
    | reduce .[0][] as $e ({open: {}, done: []};
        (if $e.d.from == "in_progress" then
           (.open[$e.ref] // {s: "", a: $e.d.assignee}) as $o
           | .done += [{ref: $e.ref, a: $o.a, s: $o.s, e: $e.at, open: false}]
           | del(.open[$e.ref])
         else . end)
        | (if $e.d.to == "in_progress" then .open[$e.ref] = {s: $e.at, a: $e.d.assignee} else . end))
    | .open as $open
    | .done
      + [$open | to_entries[] | {ref: .key, a: .value.a, s: .value.s, e: $now, open: true}]
      + [$held[] | select($open[.ref] == null) | {ref, a, s, e: $now, open: true}]'
}

_tokens_out() { # <reason> <from> <to>
  "$JQ_BIN" -cn --arg r "$1" --arg f "$2" --arg t "$3" '{unmeasured: $r, from: $f, to: $t}'
}

# a native store at schema 2 or later: this library never creates or upgrades one. The version
# is read with _store_native_run, which (unlike _sq) does not upgrade a version 1 file.
_tokens_store_ok() {
  local v
  [ "$(store_kind)" = native ] && [ -f "$(store_db)" ] || return 1
  v="$(_store_native_run 'SELECT schema_version FROM meta;')" || return 1
  case "$v" in '' | *[!0-9]*) return 1 ;; esac
  [ "$v" -ge 2 ]
}

# tokens_prepare — optional: read every task's periods once, for the tokens_task_json calls that
# follow in this shell. Without it each call reads them itself. Always returns 0.
_TOKENS_PERIODS=""
tokens_prepare() {
  _TOKENS_PERIODS="$(
    set +e +u
    set +o pipefail
    _tokens_store_ok && _tokens_periods 2>/dev/null
  )" || _TOKENS_PERIODS=""
  return 0
}

# tokens_task_json <t-id> — the task_tokens detail JSON of one task. When something cannot be
# read: prints nothing and returns non-zero.
tokens_task_json() {
  (
    set +e +u
    set +o pipefail
    out="$(_tokens_task "$1" 2>/dev/null)" && [ -n "$out" ] || exit 1
    printf '%s\n' "$out"
  )
}

_tokens_task() {
  local id="$1" num cached status current mine reason from to assignee team role periods
  num="$(_store_native_num t "$id")" || return 1
  _tokens_store_ok || return 1
  status="$(_sq "SELECT status || '|' || assignee FROM task WHERE id=$num;" '{}')" || return 1
  [ -n "$status" ] || return 1
  current="${status#*|}"
  status="${status%%|*}"
  if [ "$status" = closed ]; then
    # a cached sum holds until the task's status or assignee changes again
    cached="$(_sq "SELECT detail FROM event WHERE kind='task_tokens' AND ref='t$num'
      AND actor = (SELECT assignee FROM task WHERE id=$num)
      AND rowid >COALESCE((SELECT MAX(rowid) FROM event WHERE kind='status' AND ref='t$num'), 0)
      ORDER BY rowid DESC LIMIT 1;" '{}')"
    [ -z "$cached" ] || { printf '%s\n' "$cached"; return 0; }
  fi
  periods="$_TOKENS_PERIODS"
  # a task the prepared list does not know yet is read again
  case "$periods" in *"\"ref\":\"t$num\""*) ;; *) periods="$(_tokens_periods)" || return 1 ;; esac
  mine="$(printf '%s' "$periods" | "$JQ_BIN" -c --arg id "t$num" --arg current "$current" '
    . as $all | [.[] | select(.ref == $id)] as $m
    | {periods: $m,
       from: ($m[0].s // ""), to: ($m[-1].e // ""),
       a: ($m[0].a // ""),
       reason: (
         if ($m | length) == 0 then "never in progress"
         elif any($m[]; .s == "") then "in progress before measuring started"
         elif any($m[]; .a != $current) then "assignee changed"
         elif any($m[]; . as $p | any($all[]; .ref != $id and .a == $p.a and .s < $p.e and $p.s < .e)) then "overlap"
         else "" end)}')" || return 1
  reason="$(printf '%s' "$mine" | "$JQ_BIN" -r .reason)"
  from="$(printf '%s' "$mine" | "$JQ_BIN" -r .from)"
  to="$(printf '%s' "$mine" | "$JQ_BIN" -r .to)"
  assignee="$(printf '%s' "$mine" | "$JQ_BIN" -r .a)"
  [ -z "$reason" ] || { _tokens_out "$reason" "$from" "$to"; return 0; }
  case "$assignee" in
    *.*) team="${assignee%%.*}" role="${assignee#*.}" ;;
    *) team="$WOLFMUX_DEFAULT_TEAM" role="$assignee" ;;
  esac
  case "$team$role" in '' | *[!A-Za-z0-9_-]*) _tokens_out "no agent record for the assignee" "$from" "$to"; return 0 ;; esac

  local out newest="" settled
  out="$(_tokens_measure "$team" "$role" "$mine")" || return 1
  case "$out" in *$'\n'*) newest="${out#*$'\n'}" out="${out%%$'\n'*}" ;; esac
  # cached only once the transcripts have had a minute to finish being written
  settled="$(date -u -r "$(($(date +%s) - 60))" +%Y-%m-%dT%H:%M:%SZ)"
  if [ "$status" = closed ] && [ -n "$newest" ] && [[ "$newest" < "$settled" ]]; then
    _sqx "INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'at', j->>'a', 'task_tokens', j->>'ref', j->>'d' FROM p;" \
      "$("$JQ_BIN" -cn --arg at "$(now_iso)" --arg a "$assignee" --arg ref "t$num" --arg d "$out" '{at:$at,a:$a,ref:$ref,d:$d}')" >/dev/null 2>&1
  fi
  printf '%s\n' "$out"
}

# _tokens_measure <team> <role> <periods-object> — runs in the caller's subshell, so
# team_paths here changes nothing outside it.
_tokens_measure() {
  local team="$1" role="$2" mine="$3" from to workdir="" family="" session="" kind="" shared=0
  local tmp base slug dir f since list periods missing sum
  from="$(printf '%s' "$mine" | "$JQ_BIN" -r .from)"
  to="$(printf '%s' "$mine" | "$JQ_BIN" -r .to)"
  periods="$(printf '%s' "$mine" | "$JQ_BIN" -r '.periods[] | [.s, .e, (.open | tostring)] | @tsv')"
  team_paths "$team"
  if reg_exists "$role"; then
    workdir="$(reg_field "$role" workdir)"
    family="$(reg_field "$role" family)"
    session="$(reg_field "$role" session_id)"
    kind="$(reg_field "$role" kind)"
  fi
  [ "$family" != codex ] || { _tokens_out codex "$from" "$to"; return 0; }
  if [ "$role" = "$WOLFMUX_LEAD_ROLE" ] || [ "$kind" = lead ]; then
    shared=1
  elif [ -n "$workdir" ]; then
    case "$workdir" in
      "$WOLFMUX_DATA"/worktrees/*) ;;
      *) shared=1 ;;
    esac
  fi
  since="$(_tokens_epoch "$from")" || return 1
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-tokens.XXXXXX")" || return 1
  # shellcheck disable=SC2064
  trap "/bin/rm -rf '$tmp'" EXIT
  : >"$tmp/files"
  : >"$tmp/bounds"
  base="$(transcripts_base)"

  if [ "$shared" = 1 ]; then
    f=""
    [ -z "$session" ] || f="$(session_transcript "$session" "$workdir")"
    [ -n "$f" ] || { _tokens_out "no transcript of the current conversation of $role" "$from" "$to"; return 0; }
    # a fresh restart inside the span means another conversation did part of the work
    if [ -f "$STATE_DIR/events.jsonl" ] && "$JQ_BIN" -Rn -e --arg r "$role" --arg f "$from" --arg t "$to" \
      'any(inputs | fromjson?; .role == $r and .type == "restart" and (.detail | startswith("fresh")) and .ts > $f and .ts < $t)' \
      "$STATE_DIR/events.jsonl" >/dev/null 2>&1; then
      _tokens_out "the current conversation of $role does not cover the span (restarted fresh inside it)" "$from" "$to"
      return 0
    fi
    printf '%s\n' "$f" >>"$tmp/files"
    if [ -d "${f%.jsonl}" ]; then
      find -L "${f%.jsonl}" -type f -name '*.jsonl' >>"$tmp/files" 2>/dev/null || return 1
    fi
    _tokens_bounds "$f" >>"$tmp/bounds"
    missing="$(printf '%s\n' "$periods" | _tokens_uncovered "$tmp/bounds" "$_TOKENS_END_SLACK")"
    [ -z "$missing" ] || { _tokens_out "the current conversation of $role does not cover the span" "$from" "$to"; return 0; }
  else
    slug="$(_tokens_trees_slug)"
    [ "$team" = "$WOLFMUX_DEFAULT_TEAM" ] || slug="$slug-teams-$(_tokens_slug "$team")"
    {
      [ -z "$workdir" ] || { dir="$(transcripts_dir "$workdir" 2>/dev/null)" || dir="$base/$(_tokens_slug "$workdir")"; printf '%s\n' "$dir"; }
      for dir in "$base/$slug-$(_tokens_slug "$role")"-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]; do
        printf '%s\n' "$dir"
      done
    } | awk '!seen[$0]++' >"$tmp/dirs"
    while IFS= read -r dir; do
      [ -d "$dir" ] || continue
      list="$(find -L "$dir" -type f -name '*.jsonl' 2>/dev/null)" || return 1
      : >"$tmp/one"
      while IFS= read -r f; do
        [ -n "$f" ] || continue
        _tokens_changed_since "$f" "$since" || continue
        [ -r "$f" ] || return 1
        printf '%s\n' "$f" >>"$tmp/files"
        _tokens_bounds "$f" >>"$tmp/one"
      done <<EOF
$list
EOF
      # the folder's own first and last time
      awk 'NF == 2 { if (a == "" || $1 < a) a = $1; if ($2 > b) b = $2 } END { if (a != "") print a, b }' "$tmp/one" >>"$tmp/bounds"
    done <"$tmp/dirs"
    [ -s "$tmp/files" ] || { _tokens_out "no transcript of $role from the span" "$from" "$to"; return 0; }
    missing="$(printf '%s\n' "$periods" | _tokens_uncovered "$tmp/bounds" "")"
    [ -z "$missing" ] || { _tokens_out "no transcript of $role from the start of the span" "$from" "$to"; return 0; }
    missing="$(printf '%s\n' "$periods" | _tokens_uncovered "$tmp/bounds" "$_TOKENS_END_SLACK")"
    [ -z "$missing" ] || { _tokens_out "no transcript of $role to the end of the span" "$from" "$to"; return 0; }
  fi

  : >"$tmp/rows"
  while IFS= read -r f; do
    [ -r "$f" ] || return 1
    _tokens_changed_since "$f" "$since" || continue
    _tokens_rows "$f" >>"$tmp/rows"
  done <"$tmp/files"
  printf '%s\n' "$periods" >"$tmp/periods"
  sum="$(awk -F '\t' '
    FNR == NR { n++; s[n] = $1; e[n] = $2; next }
    { for (i = 1; i <= n; i++) if ($2 >= s[i] && $2 < e[i]) { k = ($1 == "") ? "row" FNR : $1; v[k] = $4 " " $5 " " $6 " " $7; if ($2 > newest) newest = $2; break } }
    END {
      for (k in v) { split(v[k], x, " "); in_ += x[1]; o += x[2]; r += x[3]; w += x[4]; c++ }
      printf "%d %.0f %.0f %.0f %.0f %s\n", c, in_, o, r, w, (newest == "" ? "-" : newest)
    }' "$tmp/periods" "$tmp/rows")" || return 1
  set -- $sum
  if [ "$1" = 0 ]; then
    _tokens_out "no usage rows in the span" "$from" "$to"
  elif [ "$2$3$4$5" = 0000 ]; then
    _tokens_out "all usage rows are zero (the provider reports none)" "$from" "$to"
  else
    "$JQ_BIN" -cn --argjson i "$2" --argjson o "$3" --argjson r "$4" --argjson w "$5" --arg f "$from" --arg t "$to" \
      '{input: $i, output: $o, cache_read: $r, cache_write: $w, from: $f, to: $t}'
    printf '%s\n' "$6" # second line: the newest row used, for the cache rule
  fi
}

# _tokens_uncovered <bounds-file> <end-slack-seconds|""> — periods on stdin; prints those that
# no conversation (or folder) was alive for: first row at or before the start, last row at or
# after it, and with a slack, last row no longer than that before a finished period's end.
_tokens_uncovered() {
  local bounds="$1" slack="$2" s e open need first last ok
  while IFS=$'\t' read -r s e open; do
    [ -n "$s" ] || continue
    need="$s"
    if [ -n "$slack" ] && [ "$open" != true ]; then
      need="$(date -u -r "$(($(_tokens_epoch "$e") - slack))" +%Y-%m-%dT%H:%M:%SZ)"
      [[ "$need" > "$s" ]] || need="$s"
    fi
    ok=0
    while read -r first last; do
      if [ -n "$first" ] && ! [[ "$first" > "$s" ]] && ! [[ "$last" < "$need" ]]; then ok=1; fi
    done <"$bounds"
    [ "$ok" = 1 ] || printf '%s\n' "$s"
  done
}

# tokens_usage_lines <since-iso> [<team>] — report lines for every agent of the project (all
# teams without <team>). When something cannot be read: prints nothing and returns non-zero.
tokens_usage_lines() {
  (
    set +e +u
    set +o pipefail
    # captured first: a reader that closes the pipe early must not stop the temp folder's removal
    out="$(_tokens_usage "$@" 2>/dev/null)" || exit 1
    printf '%s\n' "$out"
  )
}

# _tokens_add <role> <folder-or-file> — the usage rows of the files changed since $epoch
_tokens_add() {
  local role="$1" f
  [ -e "$2" ] || return 0
  find -L "$2" -type f -name '*.jsonl' >"$tmp/found" 2>/dev/null || : >"$tmp/bad"
  while IFS= read -r f; do
    # a file is read once, under the first role that claims it
    ! grep -qxF "$f" "$tmp/seen" || continue
    printf '%s\n' "$f" >>"$tmp/seen"
    _tokens_changed_since "$f" "$epoch" || continue
    [ -r "$f" ] || : >"$tmp/bad"
    _tokens_rows "$f" | awk -v r="$role" '{ print r "\t" $0 }' >>"$tmp/rows"
  done <"$tmp/found"
}

_tokens_usage() {
  local since="$1" only="${2:-}" epoch tmp base trees dir name t role file f workdir family kind session codex=""
  case "$since" in *T*) ;; *) since="${since}T00:00:00Z" ;; esac
  since="${since:0:19}Z"
  epoch="$(_tokens_epoch "$since")" || return 1
  base="$(transcripts_base)"
  trees="$(_tokens_trees_slug)"
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-tokens.XXXXXX")" || return 1
  # shellcheck disable=SC2064
  trap "/bin/rm -rf '$tmp'" EXIT
  : >"$tmp/seen"
  : >"$tmp/rows"

  # agents on record first: leads and workers without a worktree, by their conversation id
  for file in "$PROJECT_STATE"/agents/*.json "$PROJECT_STATE"/teams/*/agents/*.json; do
    [ -f "$file" ] || continue
    case "$file" in
      "$PROJECT_STATE"/teams/*) t="${file#"$PROJECT_STATE"/teams/}" t="${t%%/*}" ;;
      *) t="$WOLFMUX_DEFAULT_TEAM" ;;
    esac
    [ -z "$only" ] || [ "$t" = "$only" ] || continue
    IFS=$'\037' read -r role kind family session workdir <<EOF
$("$JQ_BIN" -r '[.role, .kind, .family, .session_id, .workdir] | map(. // "") | join("\u001f")' "$file")
EOF
    if [ "$family" = codex ]; then
      codex="$codex $role"
      continue
    fi
    [ "$kind" = lead ] && kind=lead || kind=worker
    case "$workdir" in
      "$WOLFMUX_DATA"/worktrees/*)
        dir="$(transcripts_dir "$workdir" 2>/dev/null)" || dir="$base/$(_tokens_slug "$workdir")"
        _tokens_add "$kind" "$dir"
        ;;
      *)
        [ -n "$session" ] || continue
        f="$(session_transcript "$session" "$workdir")"
        [ -n "$f" ] || continue
        _tokens_add "$kind" "$f"
        _tokens_add "$kind" "${f%.jsonl}"
        ;;
    esac
  done

  # earlier lead conversations whose id the event log still names
  for file in "$PROJECT_STATE"/events.jsonl "$PROJECT_STATE"/teams/*/events.jsonl; do
    [ -f "$file" ] || continue
    case "$file" in
      "$PROJECT_STATE"/teams/*) t="${file#"$PROJECT_STATE"/teams/}" t="${t%%/*}" ;;
      *) t="$WOLFMUX_DEFAULT_TEAM" ;;
    esac
    [ -z "$only" ] || [ "$t" = "$only" ] || continue
    "$JQ_BIN" -Rr --arg r "$WOLFMUX_LEAD_ROLE" 'fromjson? | select(.role == $r and .type == "restart")
      | .detail | capture("^continue (?<id>[0-9a-fA-F-]{36})").id' "$file" 2>/dev/null | sort -u >"$tmp/ids"
    while IFS= read -r session; do
      f="$(session_transcript "$session" "$ROOT")"
      [ -n "$f" ] || continue
      _tokens_add lead "$f"
      _tokens_add lead "${f%.jsonl}"
    done <"$tmp/ids"
  done

  # lanes, including those of agents that are gone
  for dir in "$base/$trees"-*; do
    [ -d "$dir" ] || continue
    name="${dir#"$base/$trees"-}"
    case "$name" in
      teams-*) [ -z "$only" ] || case "$name" in "teams-$(_tokens_slug "$only")"-*) ;; *) continue ;; esac ;;
      *) [ -z "$only" ] || [ "$only" = "$WOLFMUX_DEFAULT_TEAM" ] || continue ;;
    esac
    _tokens_add worker "$dir"
  done

  # what is left in the project's own folder: earlier lead conversations and your own sessions
  if [ -z "$only" ]; then
    dir="$(transcripts_dir "$ROOT" 2>/dev/null)" && _tokens_add other "$dir"
  fi

  [ ! -e "$tmp/bad" ] || return 1
  printf 'estimate, read from Claude Code transcripts; in-process subagents are counted\n'
  awk -F '\t' -v since="$since" '
    $3 >= since && $4 != "<synthetic>" {
      k = ($2 == "") ? "row" NR : $2
      if (!(k in role)) role[k] = $1
      model[k] = $4; i[k] = $5; o[k] = $6; r[k] = $7; w[k] = $8; week[k] = $9
    }
    END {
      for (k in role) {
        total = i[k] + o[k] + r[k] + w[k]
        if (total == 0) continue
        if (role[k] == "other") { xc++; xt += total; continue }
        W = week[k]; wi[W] += i[k]; wo[W] += o[k]; wr[W] += r[k]; ww[W] += w[k]
        R = role[k]; rc[R]++; rt[R] += total
        mc[model[k]]++; calls++
      }
      if (!calls) print "no usage found for any agent in this time"
      for (W in wi) printf "week %s: input %.0f, output %.0f, cache read %.0f, cache write %.0f\n", W, wi[W], wo[W], wr[W], ww[W] | "sort"
      close("sort")
      for (R in rc) printf "%s: %d calls, %.0f tokens per call on average\n", R, rc[R], rt[R] / rc[R] | "sort"
      close("sort")
      for (m in mc) printf "model %s: %.0f%% of calls\n", m, 100 * mc[m] / calls | "sort"
      close("sort")
      if (xc) printf "project folder, not tied to a role: %d call%s, %.0f tokens (earlier lead conversations and your own sessions; not in the lines above)\n", xc, (xc == 1 ? "" : "s"), xt
    }' "$tmp/rows"
  [ -z "$codex" ] || printf 'Codex agents left out (no usable usage rows):%s\n' "$codex"
}

# --- one turn_usage event per model at each turn end (release 1b) ---------------------------
# a conversation read for the first time is read from at most this far back
_TOKENS_TURN_BYTES=8388608
_TOKENS_TURN_HOURS=6

# tokens_turn_record — Claude agents only; needs the hook's HOOK_ROLE, HOOK_RUN and
# HOOK_TRANSCRIPT and the store's store_event_add. The calls since the last mark, from the
# conversation and its in-process subagents, each message.id once. Says nothing, returns 0.
tokens_turn_record() {
  (
    set +e +u
    set +o pipefail
    _tokens_turn
  ) >/dev/null 2>&1 </dev/null
  return 0
}

# The mark ($HOOK_RUN/memory/usage.mark): "cut<TAB><newest time counted>", then per file
# "<bytes read><TAB><last id or -><TAB><path>". A file not in it (a new conversation or
# subagent) is read for rows no older than "cut", so copied history is not counted again.
_tokens_turn() {
  local role="${HOOK_ROLE:-}" mark record tmp cut f size off last end part since line newcut
  declare -F store_event_add >/dev/null 2>&1 || return 0
  [ -n "$role" ] && [ -n "${HOOK_RUN:-}" ] && [ -f "${HOOK_TRANSCRIPT:-}" ] || return 0
  record="${HOOK_RUN%/run/*}/agents/$role.json"
  if [ -r "$record" ] && [ "$("$JQ_BIN" -r '.family // ""' "$record")" = codex ]; then return 0; fi
  mark="$HOOK_RUN/memory/usage.mark"
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-turn.XXXXXX")" || return 0
  # shellcheck disable=SC2064
  trap "/bin/rm -rf '$tmp'" EXIT
  cut=""
  [ ! -r "$mark" ] || cut="$(awk -F '\t' '$1 == "cut" { print $2; exit }' "$mark")"
  [ -n "$cut" ] || cut="$(date -u -r "$(($(date +%s) - _TOKENS_TURN_HOURS * 3600))" +%Y-%m-%dT%H:%M:%SZ)"
  : >"$tmp/rows"
  : >"$tmp/mark"
  for f in "$HOOK_TRANSCRIPT" "${HOOK_TRANSCRIPT%.jsonl}"/subagents/*.jsonl; do
    [ -f "$f" ] || continue
    size="$(($(/usr/bin/wc -c <"$f")))"
    line=""
    [ ! -r "$mark" ] || line="$(P="$f" awk -F '\t' '$3 == ENVIRON["P"] { print $1 " " $2; exit }' "$mark")"
    off="${line%% *}" last="${line#* }" since=""
    case "$off" in '' | *[!0-9]*) off="" ;; esac
    if [ -z "$off" ] || [ "$size" -lt "$off" ]; then
      off=0 last=- since="$cut"
      [ "$size" -le "$_TOKENS_TURN_BYTES" ] || off=$((size - _TOKENS_TURN_BYTES))
    fi
    end="$size"
    if [ "$size" -gt "$off" ]; then
      tail -c "+$((off + 1))" "$f" | head -c "$((size - off))" >"$tmp/chunk"
      # a half-written last line is left for the next turn
      if [ -n "$(tail -c 1 "$tmp/chunk")" ]; then
        part="$(($(tail -n 1 "$tmp/chunk" | /usr/bin/wc -c)))"
        end=$((size - part))
      fi
      if [ "$end" -gt "$off" ]; then
        head -c "$((end - off))" "$tmp/chunk" >"$tmp/whole"
        _tokens_rows "$tmp/whole" >"$tmp/one"
        awk -F '\t' -v since="$since" -v last="$last" \
          '$1 != last && $2 >= since && $3 != "<synthetic>" && $4 + $5 + $6 + $7 > 0' "$tmp/one" >>"$tmp/rows"
        part="$(awk -F '\t' '$1 != "" { id = $1 } END { print id }' "$tmp/one")"
        [ -z "$part" ] || last="$part"
      fi
    fi
    printf '%s\t%s\t%s\n' "$end" "${last:--}" "$f" >>"$tmp/mark"
  done
  newcut="$(awk -F '\t' -v c="$cut" '$2 > c { c = $2 } END { print c }' "$tmp/rows")"
  awk -F '\t' '
    { k = ($1 == "") ? "row" NR : $1; m[k] = $3; v[k] = $4 " " $5 " " $6 " " $7 }
    END {
      for (k in m) { M = m[k]; split(v[k], x, " "); c[M]++; i[M] += x[1]; o[M] += x[2]; r[M] += x[3]; w[M] += x[4] }
      for (M in c) printf "%s\t%d\t%.0f\t%.0f\t%.0f\t%.0f\n", M, c[M], i[M], o[M], r[M], w[M]
    }' "$tmp/rows" | LC_ALL=C sort >"$tmp/sums"
  local kind=worker model calls in_ out_ read_ write_ detail added=0 failed=0
  [ "$role" != "${WOLFMUX_LEAD_ROLE:-lead}" ] || kind=lead
  while IFS=$'\t' read -r model calls in_ out_ read_ write_; do
    detail="$("$JQ_BIN" -cn --arg role "$kind" --arg model "$model" --argjson c "$calls" --argjson i "$in_" \
      --argjson o "$out_" --argjson r "$read_" --argjson w "$write_" \
      '{role: $role, model: $model, calls: $c, input: $i, output: $o, cache_read: $r, cache_write: $w}')"
    if store_event_add turn_usage "${BEADS_ACTOR:-$role}" "" "$detail"; then added=1; else failed=1; fi
  done <"$tmp/sums"
  # nothing could be written: keep the old mark, the next turn end tries again
  [ "$added" = 1 ] || [ "$failed" = 0 ] || return 0
  { printf 'cut\t%s\n' "$newcut"; /bin/cat "$tmp/mark"; } >"$mark.tmp" && /bin/mv -f "$mark.tmp" "$mark"
}
