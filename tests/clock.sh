#!/bin/bash
# clock.sh: lib/clock.sh, the clock scan and delivery (release 3, task A).
# The store here is a stand-in that follows the schema 3 contract (7.5): one JSON file behind an
# mkdir lock, with its clock taken from FAKE_NOW. No live team, no tmux, no sleeping.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
export WOLFMUX_HOME="$REPO/config/wolfmux"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-clock.XXXXXX")"
trap '/bin/rm -rf "$WORK"' EXIT
JQ_BIN="$(command -v jq)"
PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); echo "FAIL: $1 (got '$2', want '$3')"; }
eq() { if [ "$2" = "$3" ]; then ok; else bad "$1" "$2" "$3"; fi; }

LIB="${1:-$WOLFMUX_HOME/lib/clock.sh}"
# shellcheck source=/dev/null
. "$LIB"

WOLFMUX_LEAD_ROLE=lead
WOLFMUX_DEFAULT_TEAM=default
WOLFMUX_HUMAN=human
T0=2026-12-05T12:00:00Z

# --- stand-ins ----------------------------------------------------------------
identity_split() { case "$1" in *.*) ID_TEAM="${1%%.*}" ID_ROLE="${1#*.}" ;; *) ID_TEAM=default ID_ROLE="$1" ;; esac; }
now_epoch() { date +%s; }
team_paths() { TEAM="$1" STATE_DIR="$WORK/state/$1"; mkdir -p "$STATE_DIR"; }
team_list() { printf 'default\nother\n'; }
policy_get() { if [ -f "$STATE_DIR/$1" ]; then cat "$STATE_DIR/$1"; else echo off; fi; }
store_kind() { echo "${FAKE_KIND:-native}"; }
mail_announce() { printf '%s %s\n' "$(printf '%s' "$2" | "$JQ_BIN" -r '.id')" "$3" >>"$DB/announced"; echo noise; }

_db_lock() { local n=0; until mkdir "$DB/lock" 2>/dev/null; do n=$((n + 1)); [ "$n" -lt 2000 ] || return 1; sleep 0.01; done; }
_db_unlock() { rmdir "$DB/lock"; }
_db_edit() { "$JQ_BIN" "$@" "$DB/db.json" >"$DB/db.tmp" && mv "$DB/db.tmp" "$DB/db.json"; }
_db_get() { "$JQ_BIN" "$@" "$DB/db.json"; }
_iso_add() { "$JQ_BIN" -rn --arg t "$1" --argjson m "$2" '$t | fromdateiso8601 + $m * 60 | todateiso8601'; }
_touched() { echo "$1" >>"$DB/calls"; }

store_clocks_json() { _touched clocks_json; _db_get -c '[.clocks[] | select(.stopped_at == "")]'; }
store_clock_set() { # kind ref owner s1 s2 up started
  local started="${7:-$FAKE_NOW}" s1 s2="" id rc=0
  _touched set
  s1="$(_iso_add "$started" "$4")"
  [ -z "$5" ] || s2="$(_iso_add "$started" "$5")"
  _db_lock || return 1
  id="$(_db_get -r --arg k "$1" --arg r "$2" '[.clocks[] | select(.kind == $k and .ref == $r and .stopped_at == "")][0].id // empty')"
  if [ -n "$id" ]; then
    rc=3
  else
    id="c$(_db_get -r '.clocks | length + 1')"
    _db_edit --arg id "$id" --arg k "$1" --arg r "$2" --arg o "$3" --arg u "$6" --arg s "$started" --arg a "$s1" --arg b "$s2" \
      '.clocks += [{id:$id,kind:$k,ref:$r,owner:$o,up:$u,started_at:$s,stage1_at:$a,stage2_at:$b,level:0,fired1_at:"",fired2_at:"",stopped_at:"",stop_why:""}]'
  fi
  _db_unlock
  echo "$id"
  return $rc
}
store_clock_stop() { # kind ref why [id]
  local rc=0
  _touched stop
  _db_lock || return 1
  if [ -z "$(_db_get -r --arg k "$1" --arg r "$2" --arg i "${4:-}" '.clocks[] | select(.kind == $k and .ref == $r and .stopped_at == "" and ($i == "" or .id == $i)) | .id')" ]; then
    rc=3
  else
    _db_edit --arg k "$1" --arg r "$2" --arg w "$3" --arg now "$FAKE_NOW" \
      '.clocks |= map(if .kind == $k and .ref == $r and .stopped_at == "" then .stopped_at = $now | .stop_why = $w else . end)'
  fi
  _db_unlock
  return $rc
}
store_clocks_due_json() {
  _touched due
  _db_get -c --arg now "$FAKE_NOW" '[.clocks[] | select(.stopped_at == "")
    | if .fired1_at == "" and .stage1_at <= $now then {id,kind,ref,owner,up,started_at,stage:1,due:.stage1_at}
      elif .fired1_at != "" and .fired2_at == "" and .stage2_at != "" and .stage2_at <= $now then {id,kind,ref,owner,up,started_at,stage:2,due:.stage2_at}
      else empty end]'
}
_claim() { # id stage, lock held
  [ -n "$(_db_get -r --arg i "$1" --argjson s "$2" '.clocks[] | select(.id == $i and .stopped_at == "" and (if $s == 1 then .fired1_at == "" else .fired2_at == "" end)) | .id')" ] || return 3
  _db_edit --arg i "$1" --argjson s "$2" --arg now "$FAKE_NOW" \
    '.clocks |= map(if .id == $i then .level = $s | (if $s == 1 then .fired1_at = $now else .fired2_at = $now | (if .fired1_at == "" then .fired1_at = $now else . end) end) else . end)'
}
store_clock_fire() {
  local rc=0
  _touched fire
  _db_lock || return 1
  _claim "$1" "$2" || rc=$?
  [ "$rc" -ne 0 ] || echo "fire $1 $2" >>"$DB/fires"
  _db_unlock
  return $rc
}
store_clock_dispatch() { # id stage to subject body [also]
  local rc=0 to id
  _touched dispatch
  if [ -e "$DB/fail-dispatch" ]; then return 1; fi
  _db_lock || return 1
  _claim "$1" "$2" || rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "fire $1 $2" >>"$DB/fires"
    for to in "$3" "${6:-}"; do
      [ -n "$to" ] || continue
      id="m$(_db_get -r '.msgs | length + 100')"
      _db_edit --arg id "$id" --arg to "$to" --arg s "$4" --arg b "$5" \
        '.msgs += [{id:$id,issue_type:"message",assignee:$to,title:$s,description:$b}]'
      echo "$id"
    done
  fi
  _db_unlock
  return $rc
}
store_item_json() {
  case "$1" in
    m*) _db_get -c --arg i "$1" '(.msgs + .items)[] | select(.id == $i)' ;;
    *) _db_get -c --arg i "$1" '.items[] | select(.id == $i)' ;;
  esac
}

# candidate producers (tasks B and C): each reads a file of this team
clock_task_candidates_json() { _touched task_candidates; if [ -f "$STATE_DIR/tasks.json" ]; then cat "$STATE_DIR/tasks.json"; else echo '[]'; fi; }
ask_clock_candidates_json() { _touched ask_candidates; if [ -f "$STATE_DIR/asks.json" ]; then cat "$STATE_DIR/asks.json"; else echo '[]'; fi; }
clock_task_remind_allowed() { [ ! -e "$DB/no-remind" ]; }

# --- helpers --------------------------------------------------------------------
clocks() { # on|off: the team's meta, and what the policy_get stand-in reads
  printf '{\n  "policy_clocks": "%s"\n}\n' "$1" >"$STATE_DIR/meta.json"
  echo "$1" >"$STATE_DIR/clocks"
}
N=0
fresh() { # a new world, team default with clocks on
  N=$((N + 1))
  DB="$WORK/w$N/db"
  WORK_STATE="$WORK/w$N/state"
  mkdir -p "$DB"
  echo '{"clocks":[],"msgs":[],"items":[]}' >"$DB/db.json"
  : >"$DB/calls"; : >"$DB/announced"; : >"$DB/fires"
  team_paths() { TEAM="$1" STATE_DIR="$WORK_STATE/default"; [ "$1" = default ] || STATE_DIR="$STATE_DIR/teams/$1"; mkdir -p "$STATE_DIR"; }
  team_paths default
  PROJECT_STATE="$STATE_DIR"
  clocks on
  FAKE_NOW=$T0 FAKE_KIND=native
}
cand() { # file kind ref owner up remind escalate [started]
  printf '[{"kind":"%s","ref":"%s","owner":"%s","up":"%s","started_at":"%s","remind":%s,"escalate":%s}]\n' \
    "$2" "$3" "$4" "$5" "${8:-$T0}" "$6" "$7" >"$STATE_DIR/$1.json"
}
at() { FAKE_NOW="2026-12-05T$1Z"; }
msgs() { _db_get -r '.msgs | length'; }
tos() { _db_get -r '[.msgs[].assignee] | join(",")'; }
scan() { clock_scan >"$DB/out" 2>&1; eq "scan returns 0" "$?" 0; eq "scan prints nothing" "$(cat "$DB/out")" ""; }

# --- clock_enabled and clock_minutes ---------------------------------------------
fresh
clock_enabled; eq "enabled: on + native" "$?" 0
FAKE_KIND=beads; clock_enabled; eq "enabled: beads" "$?" 1
FAKE_KIND=native; clocks off; clock_enabled; eq "enabled: off" "$?" 1
eq "minutes review" "$(clock_minutes review "")" "30 60"
eq "minutes blocked" "$(clock_minutes blocked "")" "20 40"
eq "minutes quiet" "$(clock_minutes quiet "")" "20 40"
eq "minutes handoff" "$(clock_minutes handoff "")" "20 40"
eq "minutes human question" "$(clock_minutes question "")" "30"
eq "review within 12" "$(clock_minutes review 12)" "6 12"
eq "review within 15" "$(clock_minutes review 15)" "7 15"
eq "review within 1" "$(clock_minutes review 1)" "1 2"
eq "review within bad" "$(clock_minutes review 012)" "30 60"
eq "setting" "$(WOLFMUX_CLOCK_BLOCKED_REMIND=5 WOLFMUX_CLOCK_BLOCKED_ESCALATE=50 clock_minutes blocked "")" "5 50"
for v in 0 012 abc 10081 -3 "1 2"; do
  eq "malformed '$v'" "$(WOLFMUX_CLOCK_BLOCKED_REMIND="$v" WOLFMUX_CLOCK_BLOCKED_ESCALATE="$v" clock_minutes blocked "")" "20 40"
done
eq "escalate not after remind" "$(WOLFMUX_CLOCK_BLOCKED_REMIND=50 clock_minutes blocked "")" "20 40"
eq "equal pair" "$(WOLFMUX_CLOCK_QUIET_REMIND=9 WOLFMUX_CLOCK_QUIET_ESCALATE=9 clock_minutes quiet "")" "20 40"

# --- the deadlines ----------------------------------------------------------------
fresh
cand tasks blocked t1 lead.x human 20 40
scan
at 12:19:59; scan; eq "before stage 1" "$(msgs)" 0
at 12:20:00; scan; eq "at stage 1" "$(msgs)" 1
eq "stage 1 to owner" "$(tos)" lead.x
eq "announced by wolfmux" "$(cat "$DB/announced")" "m100 wolfmux"
scan; eq "stage 1 once" "$(msgs)" 1
at 12:39:59; scan; eq "before stage 2" "$(msgs)" 1
at 12:40:00; scan; eq "at stage 2" "$(msgs)" 2
scan; eq "stage 2 once" "$(msgs)" 2

# an overdue clock after downtime: stage 1 first
fresh
cand tasks blocked t1 w lead 20 40
at 14:00:00; scan; eq "overdue: one notice" "$(msgs)" 1; eq "overdue: to owner first" "$(tos)" w
scan; eq "overdue: then up" "$(tos)" w,lead

# two lookers at once
fresh
cand tasks review t2 lead "" 30 60
at 12:00:00; scan
at 12:30:00
(clock_scan) & (clock_scan) & wait
eq "race stage 1: messages" "$(msgs)" 1; eq "race stage 1: fires" "$(grep -c . "$DB/fires")" 1
at 13:00:00
(clock_scan) & (clock_scan) & wait
eq "race stage 2: messages" "$(msgs)" 2; eq "race stage 2: fires" "$(grep -c . "$DB/fires")" 2
eq "race: one clock" "$(_db_get '.clocks | length')" 1

# dispatch failure, then retry
fresh
cand tasks blocked t1 w lead 20 40
at 12:20:00; : >"$DB/fail-dispatch"; scan; eq "failed dispatch: nothing" "$(msgs)" 0
rm "$DB/fail-dispatch"; scan; eq "retried" "$(msgs)" 1

# another team's rows are not touched
fresh
store_clock_set quiet t9 other.w 20 40 other.lead "$T0" >/dev/null
store_clock_set blocked t8 other.w 20 40 other.lead "$T0" >/dev/null
at 13:00:00; scan
eq "other team: nothing sent" "$(msgs)" 0
eq "other team: still running" "$(_db_get '[.clocks[] | select(.stopped_at == "")] | length')" 2

# off: no reads, no writes
fresh
clocks off
cand tasks blocked t1 w lead 20 40
at 13:00:00; scan; clock_tick view; clock_tick wake
eq "off: no store or producer calls" "$(cat "$DB/calls")" ""
fresh
FAKE_KIND=beads; cand tasks blocked t1 w lead 20 40; scan
eq "beads: no calls" "$(cat "$DB/calls")" ""

# an unavailable store is silent
fresh
cand tasks blocked t1 w lead 20 40
echo 'not json' >"$DB/db.json"; scan

# a failing producer stops nothing
fresh
cand tasks quiet t1 w lead 20 40; scan
echo 'garbage' >"$STATE_DIR/tasks.json"; scan
eq "bad producer: quiet kept" "$(_db_get -r '.clocks[0].stopped_at')" ""

# quiet episodes
fresh
cand tasks quiet t1 w lead 20 40; scan
cand tasks quiet t1 w lead 20 40 2026-12-05T12:05:00Z; at 12:06:00; scan
eq "new episode replaces" "$(_db_get -r '[.clocks[] | .stopped_at == ""] | join(",")')" "false,true"
echo '[]' >"$STATE_DIR/tasks.json"; scan
eq "episode gone: stopped" "$(_db_get -r '[.clocks[] | select(.stopped_at == "")] | length')" 0

# a changed episode of another kind is not sent with the old clock
fresh
cand tasks handoff t3 lead.x lead 20 40; scan
cand tasks handoff t3 lead.y lead 20 40; at 12:20:00; scan
eq "reassigned: new owner told" "$(tos)" lead.y

# a skipped quiet reminder, then escalation to the lead
fresh
cand tasks quiet t1 w lead 20 40; : >"$DB/no-remind"
at 12:20:00; scan; eq "skip: no mail" "$(msgs)" 0; eq "skip: fired" "$(cat "$DB/fires")" "fire c1 1"
at 12:40:00; scan; eq "skip: one lead message" "$(tos)" lead

# quiet is rechecked just before sending
fresh
cand tasks quiet t1 w lead 20 40; scan
cat >"$STATE_DIR/once.json" <"$STATE_DIR/tasks.json"
eval "real_$(declare -f clock_task_candidates_json)"
clock_task_candidates_json() { if [ -e "$DB/seen" ]; then echo '[]'; else : >"$DB/seen"; real_clock_task_candidates_json; fi; }
at 12:20:00; scan; eq "new turn before sending: nothing" "$(msgs)" 0
eval "$(declare -f real_clock_task_candidates_json | sed 's/^real_//')"

# a lead's escalation: no relay, then relay 2, relay 1, relay 0
fresh
cand tasks blocked t1 lead "" 20 40
at 12:20:00; scan; at 12:40:00; scan
eq "no CTO: human told" "$(tos)" lead,human
scan; eq "no CTO: once" "$(msgs)" 2
fresh
clock_remote_notice() { echo "$1 $2 $3 $6" >>"$DB/relay"; return "$RELAY_RC"; }
cand tasks blocked t1 lead "" 20 40
at 12:20:00; scan; eq "local stage never relayed" "$(cat "$DB/relay" 2>/dev/null)" ""
RELAY_RC=1; at 12:40:00; scan
eq "relay failed: pending" "$(msgs) $(_db_get -r '.clocks[0].fired2_at')" "1 "
eq "relay args" "$(cat "$DB/relay")" "c1 2 up t1"
RELAY_RC=2; scan; eq "relay 2: local human" "$(tos)" lead,human
fresh
cand tasks blocked t1 lead human 20 40
at 12:20:00; scan; RELAY_RC=0; at 12:40:00; scan
eq "relay 0: no local mail" "$(msgs)" 1
eq "relay 0: fired" "$(grep -c . "$DB/fires")" 2
fresh
cand tasks handoff t1 lead.x "proj:cto.lead" 20 40
at 12:20:00; scan; RELAY_RC=2; at 12:40:00; scan
eq "qualified, relay 2: pending" "$(msgs) $(grep -c . "$DB/fires")" "1 1"
RELAY_RC=0; scan; eq "qualified, relayed" "$(msgs) $(grep -c . "$DB/fires")" "1 2"
unset -f clock_remote_notice
fresh
cand tasks handoff t1 lead.x "proj:cto.lead" 20 40
at 12:20:00; scan; at 12:40:00; scan
eq "qualified, no adapter: pending" "$(msgs) $(grep -c . "$DB/fires")" "1 1"
fresh
cand tasks handoff t1 lead.x human 20 40
clock_remote_notice() { return 0; }
at 12:20:00; scan; at 12:40:00; scan
eq "handoff to a human sender stays local" "$(tos)" lead.x,human
unset -f clock_remote_notice

# questions
fresh
_db_edit '.items += [{id:"m7",issue_type:"message",title:"Skip the slow suite?",assignee:"lead",created_by:"backend",ask:{tier:"propose",task:"t1",default:"Run it",within:15,due_at:"2026-12-05T12:15:00Z",state:"open"}}]'
cand asks question m7 lead "" 15 null
at 12:15:00; scan
eq "default: both told" "$(tos)" lead,backend
eq "default: text" "$(_db_get -r '.msgs[0].description | (contains("m7") and contains("Run it"))')" true
at 13:00:00; scan; eq "default: no stage 2" "$(msgs)" 2
fresh
_db_edit '.items += [{id:"m8",issue_type:"message",title:"Deploy?",assignee:"lead",created_by:"backend",ask:{tier:"human",task:"",default:"",within:null,due_at:"",state:"open"}}]'
cand asks question m8 lead "" 30 null
at 12:30:00; scan
eq "human tier: one reminder" "$(tos)" lead
eq "human tier: names it" "$(_db_get -r '.msgs[0].description | (contains("m8") and contains("--re m8") and (contains("default now applies") | not))')" true

# --- clock_scan_project, the lookers -------------------------------------------
fresh
cand tasks blocked t1 w lead 20 40
team_paths other
cand tasks blocked t2 other.w other.lead 20 40
team_paths default
before="$TEAM $STATE_DIR"
at 12:20:00; clock_scan_project >"$DB/out" 2>&1
eq "project: only opted-in team" "$(tos)" w
eq "project: paths kept" "$TEAM $STATE_DIR" "$before"
eq "project: silent" "$(cat "$DB/out")" ""

fresh
cand tasks blocked t1 w lead 20 40
at 12:20:00
eq "view keeps stdout" "$(echo table; clock_tick view; echo end)" "$(printf 'table\nend')"
eq "view sent" "$(msgs)" 1

fresh
cand tasks blocked t1 w lead 20 40
WOLFMUX_STALL_LOOK=600
clock_tick tool; : >"$DB/calls"; clock_tick tool
eq "tool: throttled" "$(cat "$DB/calls")" ""
clock_tick wake; eq "wake: not throttled" "$([ -s "$DB/calls" ] && echo y)" y
: >"$DB/calls"; clock_tick view; eq "view: not throttled" "$([ -s "$DB/calls" ] && echo y)" y
[ -e "$STATE_DIR/stall/.looked" ] && eq "own stamp" stall clock || ok

fresh
cto_clock_peers() { echo peers >>"$DB/peers"; }
clock_tick view
eq "peers called once" "$(grep -c . "$DB/peers")" 1
unset -f cto_clock_peers

fresh
cand tasks blocked t1 w lead 20 40
at 12:20:00
CLOCK_DASHBOARD_ACTIVE=0
before="$TEAM $STATE_DIR"
clock_dashboard_tick >"$DB/out"
eq "dashboard: active" "$CLOCK_DASHBOARD_ACTIVE" 1
eq "dashboard: sent" "$(msgs)" 1
eq "dashboard: paths kept, silent" "$TEAM $STATE_DIR$(cat "$DB/out")" "$before"
clocks off; clock_dashboard_tick
eq "dashboard: nobody opted in" "$CLOCK_DASHBOARD_ACTIVE" 0

# a clock of any kind stops when its cause ends
running() { _db_get -r '[.clocks[] | select(.stopped_at == "") | .ref] | join(",")'; }
fresh
_db_edit '.items += [{id:"t1",assignee:"w",created_by:"lead"},{id:"t2",assignee:"w",created_by:"lead"},{id:"t3",assignee:"lead.x",created_by:"lead"},{id:"t4",assignee:"other.w",created_by:"other.lead"},{id:"m5",assignee:"human",created_by:"backend"},{id:"m6",assignee:"lead",created_by:"other.w"}]'
store_clock_set review t1 lead 30 60 human "$T0" >/dev/null
store_clock_set blocked t2 lead 20 40 human "$T0" >/dev/null
store_clock_set handoff t3 lead.x 20 40 lead "$T0" >/dev/null
store_clock_set review t4 lead 30 60 human "$T0" >/dev/null
store_clock_set question m5 human 30 "" "" "$T0" >/dev/null
store_clock_set question m6 lead 30 "" "" "$T0" >/dev/null
echo garbage >"$STATE_DIR/tasks.json"; echo garbage >"$STATE_DIR/asks.json"; scan
eq "over: failed reads stop nothing" "$(running)" t1,t2,t3,t4,m5,m6
echo '[]' >"$STATE_DIR/tasks.json"; scan
eq "over: tasks read stops task clocks only" "$(running)" t3,t4,m5,m6
# t3 is held by team lead (lead.x), t4 and m6's asker by team other: none is this team's
echo '[]' >"$STATE_DIR/asks.json"; scan
eq "over: asks read stops this team's question" "$(running)" t3,t4,m6

# clocks off: no policy fork, and no look at other projects
fresh
cto_clock_peers() { echo peers >>"$DB/peers"; }
policy_get() { echo "$1" >>"$DB/policy"; cat "$STATE_DIR/$1" 2>/dev/null || echo off; }
clocks off; clock_tick view; clock_tick wake
eq "off: no peers" "$(cat "$DB/peers" 2>/dev/null)" ""
eq "off in meta: no policy read" "$(cat "$DB/policy" 2>/dev/null)" ""
printf '{"policy_clocks":"","x":"on"}\n' >"$STATE_DIR/meta.json"; clock_enabled; eq "empty value is the default: off" "$?" 1
rm "$STATE_DIR/meta.json"; clock_enabled; eq "no meta: off" "$?" 1
eq "no meta: no policy read" "$(cat "$DB/policy" 2>/dev/null)" ""
echo on >"$STATE_DIR/clocks"; WOLFMUX_CLOCKS=on clock_enabled; eq "configured default on" "$?" 0
printf '{"policy_clocks":"on"}\n' >"$STATE_DIR/meta.json"; clock_enabled; eq "compact meta on" "$?" 0
unset -f cto_clock_peers
policy_get() { if [ -f "$STATE_DIR/$1" ]; then cat "$STATE_DIR/$1"; else echo off; fi; }

# the dashboard: throttled by its own stamp, nothing listed when no team opted in
fresh
WOLFMUX_STALL_LOOK=600
team_list() { echo list >>"$DB/list"; printf 'default\nother\n'; }
policy_get() { echo "$TEAM" >>"$DB/policy"; cat "$STATE_DIR/$1" 2>/dev/null || echo off; }
cand tasks blocked t1 w lead 20 40
clocks off; clock_dashboard_tick
eq "dashboard off: no team_list, no policy read" "$(cat "$DB/list" "$DB/policy" 2>/dev/null)" ""
clocks on; clock_dashboard_tick
eq "dashboard: looked" "$([ -s "$DB/calls" ] && echo y)" y
eq "dashboard: policy read once" "$(cat "$DB/policy")" default
: >"$DB/calls"; clock_dashboard_tick; clock_dashboard_tick
eq "dashboard: second and third render do not scan" "$(cat "$DB/calls")" ""
eq "dashboard: still active when throttled" "$CLOCK_DASHBOARD_ACTIVE" 1
clock_scan_due; eq "dashboard stamp is not the tool stamp" "$?" 0
team_paths default; clocks off
team_paths other; clocks on; team_paths default
clock_dashboard_tick; eq "dashboard: a named team alone is found" "$CLOCK_DASHBOARD_ACTIVE" 1
team_list() { printf 'default\nother\n'; }
policy_get() { if [ -f "$STATE_DIR/$1" ]; then cat "$STATE_DIR/$1"; else echo off; fi; }
unset WOLFMUX_STALL_LOOK

# a relayed notice carries its key; a crash before the fire does not send it twice
fresh
clock_remote_notice() { echo "$1 $2" >>"$DB/relay"; printf '%s\n' "$5" >"$DB/body"; return "$RELAY_RC"; }
eval "real_$(declare -f store_clock_fire)"
store_clock_fire() { [ ! -e "$DB/crash" ] || return 1; real_store_clock_fire "$@"; }
cand tasks blocked t1 lead "" 20 40
at 12:20:00; scan; RELAY_RC=0; : >"$DB/crash"; at 12:40:00; scan
eq "crash: key in the notice" "$(grep -c '^Key: clock c1 stage 2$' "$DB/body")" 1
rm "$DB/crash"; scan
eq "crash: relayed once" "$(grep -c . "$DB/relay")" 1
eq "crash: then fired" "$(grep -c . "$DB/fires")" 2
eval "$(declare -f real_store_clock_fire | sed 's/^real_//')"
unset -f clock_remote_notice

# a question is never relayed: it is only fired by the dispatch that applies its default
fresh
clock_remote_notice() { echo relayed >>"$DB/relay"; return 0; }
_db_edit '.items += [{id:"m7",issue_type:"message",title:"Skip?",assignee:"proj:cto.lead",created_by:"backend",ask:{tier:"propose",default:"Run it"}}]'
cand asks question m7 lead "" 15 null
at 12:15:00; scan
eq "question: not relayed" "$(cat "$DB/relay" 2>/dev/null)" ""
eq "question: dispatched with its default" "$(tos)" proj:cto.lead,backend
unset -f clock_remote_notice

# t102: stage 2 to the CTO team (up "cto" or "cto.lead", the name a task the CTO wrote carries) is
# relayed through the CTO route, which gives it the CTO team's front door; it is not written into
# this project's own store, where nobody reads it.
mail_front_identity() { case "$1" in lead) echo desk ;; *) echo "$1" ;; esac; }
cto_route_target() { [ "${CTO_ROUTE:-1}" = 1 ] && case "$1" in cto | cto.*) return 0 ;; *) return 1 ;; esac; }
clock_remote_notice() { echo "$1 $2 $3" >>"$DB/relay"; return "$RELAY_RC"; }
RELAY_RC=0
for upv in cto cto.lead; do
  fresh
  cand tasks handoff t1 lead.x "$upv" 20 40
  at 12:20:00; scan; at 12:40:00; scan
  eq "t102 up $upv: relayed along the CTO route" "$(cat "$DB/relay" 2>/dev/null)" "c1 2 $upv"
  eq "t102 up $upv: not written into this project's own store" "$(msgs) $(grep -c . "$DB/fires")" "1 2"
done
fresh
cand tasks blocked t1 lead "cto.lead" 20 40
at 12:20:00; scan; at 12:40:00; scan
eq "t102 a blocked task: stage 2 relayed to cto.lead too" "$(cat "$DB/relay" 2>/dev/null)" "c1 2 cto.lead"
CTO_ROUTE=0
fresh
cand tasks handoff t1 lead.x cto.lead 20 40
at 12:20:00; scan; at 12:40:00; scan
eq "t102 no CTO route (the CTO home, not granted): the local mail stays" "$(cat "$DB/relay" 2>/dev/null) $(tos)" " lead.x,cto.lead"
CTO_ROUTE=1
RELAY_RC=2
fresh
cand tasks handoff t1 lead.x cto.lead 20 40
at 12:20:00; scan; at 12:40:00; scan
eq "t102 relay says no CTO (2): the local mail is the fallback, the stage fires" "$(tos) $(grep -c . "$DB/fires")" "lead.x,cto.lead 2"
RELAY_RC=3
fresh
cand tasks handoff t1 lead.x cto.nobody 20 40
at 12:20:00; scan; at 12:40:00; scan
eq "t102 relay says it can never work (3): local mail, stage fires, and the mail says so" "$(tos) $(grep -c . "$DB/fires") $(_db_get -r '.msgs[-1].description' | grep -c 'could not be relayed to cto.nobody')" "lead.x,cto.nobody 2 1"
RELAY_RC=1
fresh
cand tasks handoff t1 lead.x cto.lead 20 40
at 12:20:00; scan; at 12:40:00; scan
eq "t102 relay fails but may heal (1): pending, no local mail" "$(msgs) $(grep -c . "$DB/fires")" "1 1"
RELAY_RC=3
fresh
cand tasks handoff t1 lead.x p:cto.nobody 20 40
at 12:20:00; scan; at 12:40:00; scan
# t103: a qualified address a non-CTO caller cannot write to (relay 3) is not pending for ever: the
# loaded team's lead gets it once, with a line saying it could not cross projects. (t102 pinned
# "still pending" here; that is what t103 changes.)
eq "t103 a qualified address with relay 3: the team's lead gets it once, stage fired, and it says why" "$(tos) $(grep -c . "$DB/fires") $(_db_get -r '.msgs[-1].description' | grep -c 'could not cross projects')" "lead.x,desk 2 1" # the stand-in front door maps lead to desk
# the owner is a lead-role (lead.x) that shares the team: later scans add nothing, the one stage-2 mail carries the note
at 12:50:00; scan; at 13:10:00; scan
eq "t103 ... the lead is the owner: later scans add no mail, the one stage-2 mail carries the note" "$(tos) $(_db_get -r '[.msgs[] | select(.description | test("could not cross projects"))] | length')" "lead.x,desk 1"
# the owner IS the fallback lead (owner `lead`): it still gets the one stage-2 mail, with the note, once
fresh
cand tasks handoff t1 lead p:cto.nobody 20 40
at 12:20:00; scan; at 12:40:00; scan; at 12:50:00; scan
eq "t103 ... owner is the fallback lead itself: stage 2 delivered once, with the note" "$(tos) $(grep -c . "$DB/fires") $(_db_get -r '[.msgs[] | select(.description | test("could not cross projects"))] | length')" "desk,desk 2 1" # the stand-in front door maps lead to desk: stage 1 and stage 2 both land there, only stage 2 has the note
RELAY_RC=0
# stage 1 is never relayed: it goes to the owner
fresh
cand tasks handoff t1 cto.lead lead.x 20 40
at 12:20:00; scan
eq "t102 stage 1 to an owner named cto.lead: not relayed" "$(cat "$DB/relay" 2>/dev/null)" ""
RELAY_RC=0
unset -f clock_remote_notice

# t102: a question's stage 2 for a team's lead goes to that team's front door as well (it was
# skipped on the ground that the asked side already had the front door when the question was asked;
# a lead asked while the front door was off or down has no such door recorded).
fresh
_db_edit '.items += [{id:"m8",issue_type:"message",title:"Which?",assignee:"lead",created_by:"backend",ask:{tier:"propose",default:"Run it"}}]'
cand asks question m8 lead "" 15 null
at 12:15:00; scan
eq "t102 question: the default-applied mail to a lead goes to its front door" "$(tos)" desk,backend
fresh
_db_edit '.items += [{id:"m9",issue_type:"message",title:"Which?",assignee:"w1",created_by:"backend",ask:{tier:"propose",default:"Run it"}}]'
cand asks question m9 w1 "" 15 null
at 12:15:00; scan
eq "t102 question: a worker asked is untouched" "$(tos)" w1,backend
unset -f mail_front_identity cto_route_target

# quiet is re-read once per scan, and only when a quiet row is due
fresh
printf '[%s,%s]\n' \
  '{"kind":"quiet","ref":"t1","owner":"a","up":"lead","started_at":"'"$T0"'","remind":20,"escalate":40}' \
  '{"kind":"quiet","ref":"t2","owner":"b","up":"lead","started_at":"'"$T0"'","remind":20,"escalate":40}' >"$STATE_DIR/tasks.json"
reads() { grep -c '^task_candidates$' "$DB/calls"; }
scan; : >"$DB/calls"; at 12:10:00; scan; eq "nothing due: one read" "$(reads)" 1
: >"$DB/calls"; at 12:20:00; scan
eq "two quiet rows due: one re-read" "$(reads)" 2
eq "two quiet rows due: both sent" "$(msgs)" 2

# the throttle on GNU stat, where `stat -f %m` succeeds and prints junk
fresh
stat() {
  case "$1" in
    -c) date -r "$3" +%s 2>/dev/null ;;
    -f) printf '  File: "%s"\n    ID: 0 Namelen: 255\n' "$3" ;;
  esac
}
_CLOCK_STAT="" WOLFMUX_STALL_LOOK=600
clock_scan_due; eq "gnu stat: first look" "$?" 0
clock_scan_due; eq "gnu stat: throttled" "$?" 1
unset -f stat
_CLOCK_STAT=""
clock_scan_due; eq "this system's stat: throttled" "$?" 1
unset WOLFMUX_STALL_LOOK

# recall tick
fresh
WOLFMUX_HOOK_EVERY=10 WOLFMUX_STALL_LOOK=0
clock_tick() { echo "$1 $TEAM" >>"$DB/ticks"; }
HOOK_ROLE=lead HOOK_RUN="$STATE_DIR/run/lead"; mkdir -p "$HOOK_RUN"
recall() { printf '%s\n' "$1" >"$HOOK_RUN/calls"; clock_recall_tick; wait; local n=0; while [ "$n" -lt "${2:-0}" ] && [ ! -s "$DB/ticks" ]; do sleep 0.05; n=$((n + 1)); done; }
recall 9; recall 0; recall 11
HOOK_ROLE=backend; recall 10; HOOK_ROLE=lead
clocks off; recall 10
eq "recall: no tick" "$(cat "$DB/ticks" 2>/dev/null)" ""
clocks on; recall 20 100
eq "recall: tenth call" "$(cat "$DB/ticks" 2>/dev/null)" "tool default"

echo "passed $PASS, failed $FAIL"
[ "$FAIL" -eq 0 ]
