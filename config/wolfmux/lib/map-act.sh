#!/bin/bash
# map-act.sh — one ordinary write from the Map with one touch in the Mac app. Contract: docs/design/map-act.md.
#
#   teamctl map act on              the actions that are switched on, as a JSON list
#   teamctl map act ask <action>    {"project","team","wish"} on stdin; prints what the app shows and signs
#   teamctl map act answer <id>     the signature on stdin: checks it and does the act
#   teamctl map act state <id>      what came of a request: done, partly, failed, running, unknown, open, none
#
# The right comes from the signature alone (map/mapact.py). "answer" takes the act, the project, the team and every
# value from the signed body. It reads the state again under the team's lock and checks the signature once more
# before the act. No way here passes for "a caller without a role". The refusal of agents is against mistakes,
# it is no proof. Each feature has one file, lib/map-act-<feature>.sh, named by the closed list and by nothing else.

MAP_ACT_USAGE="usage: teamctl map act on | ask <action> | answer <id> | state <id>"
MAP_ACT_UNKNOWN="It is not known what came of it. Look at the team before you do it again."

_act_py() { # <verb> [<argument>...]
  local verb="$1"
  shift
  /usr/bin/env -i /usr/bin/python3 -I -B "$WOLFMUX_HOME/map/mapact.py" "$verb" "$WOLFMUX_DATA" "$@"
}

cmd_map_act() {
  local verb="${1:-}"
  _settings_no_plants
  _settings_no_trace
  case "$verb:$#" in
    on:1 | ask:2 | answer:2 | state:2) ;;
    *) die_usage "$MAP_ACT_USAGE" ;;
  esac
  require_tools
  _settings_gate "map act $verb"
  map_git_on
  case "$verb" in
    on) _act_py on ;;
    ask) _map_act_ask "$2" ;;
    answer) _map_act_answer "$2" ;;
    state) _act_py state "$2" || die "The state of this request could not be read." ;;
  esac
}

# _map_act_open <action> <feature> <root> <team> — loads the team, which must be there, and the feature's two functions
_map_act_open() {
  local name="${1//-/_}"
  _map_team_load "$3" "$4"
  [ -d "$STATE_DIR" ] && [ -n "$(reg_list)" ] || _map_team_no "There is no team '$4' in this project." 64
  [ -r "$WOLFMUX_HOME/lib/map-act-$2.sh" ] || _map_team_no "This act is not built yet." 64
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/map-act-$2.sh"
  declare -F "map_act_${name}_ask" >/dev/null && declare -F "map_act_${name}_do" >/dev/null ||
    _map_team_no "This act is not built yet." 64
}

# _map_act_look <action> <wish> — what the feature reads now. In a subshell: nothing it sets stays. Its callers test the
# result, so bash does not stop at a failed step in there: an ask function looks at each of its steps itself.
_map_act_look() {
  [ "$(_act_py starts "$1")" = no ] || map_act_server || return 1
  ("map_act_${1//-/_}_ask" "$2") </dev/null
}

# map_act_server — 0 while a tmux server of Wolfmux runs. The first one is never started from the app: macOS would count it,
# and every agent in it, as the app, with the app's rights to folders and the like. It asks, and starts nothing.
map_act_server() {
  tmx has-session 2>/dev/null && return 0
  printf 'No team is running on this Mac. Run teamctl start in a terminal first.\n' >&2
  return 1
}

_map_act_ask() {
  local act="$1" wanted project team feature wish root seen
  wanted="$(_act_py wanted "$act")" || _map_team_no "The request was refused." 64
  { IFS= read -r project && IFS= read -r team && IFS= read -r feature && IFS= read -r wish; } <<<"$wanted" ||
    _map_team_no "The request cannot be read." 64
  root="$(_map_team_root "$project")" || _map_team_no "The Map does not know this project." 64
  _map_act_open "$act" "$feature" "$root" "$team"
  seen="$(_map_act_look "$act" "$wish")" || _map_team_no "Nothing was asked." 64
  printf '%s\n%s' "$wish" "$seen" | _act_py ask "$act" "$ROOT" "$TEAM" || _map_team_no "Nothing was asked."
}

# map_act_same — for a feature whose inner function takes the team's lock itself: 0 while the state is the signed one
map_act_same() {
  local seen
  seen="$(_map_act_look "$act" "$wish")" || return 1
  printf '%s\n%s' "$good" "$seen" | _act_py same
}

# map_act_proof — the signature with its signed body, one line, for a feature that has to check it again later
map_act_proof() { printf '%s\n' "$proof"; }

# map_act_message <role> <subject> — the text on stdin becomes one message of the human to a role of the signed team.
# Only for a "do" function: the touch is the proof that it is the human. Prints the id. The text passes through pipes
# only, since every program can read an argument list. It must be one of the signed "typed" texts or the signed
# state.message, character by character. And <subject> is a fixed text and never one that was typed.
map_act_message() {
  local params hex id item
  [ -n "${good:-}" ] && [ -n "${again:-}" ] && [ "$good" = "$again" ] || die "There is no signed act for this message."
  [ "$(store_kind)" = native ] || die "This project keeps its messages in Beads, so nothing was sent."
  store_backend_ready
  store_native_ensure || die "The task store of this project cannot be used, so nothing was sent."
  _mail_send_target "$TEAM.$1" "$WOLFMUX_HUMAN"
  [ "$MAIL_SEND_TEAM" = "$TEAM" ] || die "The message is for another team, so nothing was sent."
  # Only a text that was signed: mapact.py gives it back as JSON, and nothing for any other.
  params="$({ printf '%s\n' "$good"; /bin/cat; } | _act_py message | "$JQ_BIN" -nc --arg sender "$WOLFMUX_HUMAN" --arg recipient "$(team_identity "$TEAM" "$1")" --arg subject "$2" \
    --arg now "$(now_iso)" --arg act "${request:-}" 'input | if length == 0 or length > 24000 or any(explode[]; . < 32 and . != 10 and . != 9 or . == 127)
      then error("text") else {sender: $sender, recipient: $recipient, subject: $subject, now: $now, act: $act, body: .} end' 2>/dev/null)" ||
    die "The text cannot be sent."
  hex="$(printf '%s' "$params" | /usr/bin/xxd -p | tr -d '\n')"
  id="$(_store_native_exec "$(printf ".bail on\nBEGIN IMMEDIATE;\nCREATE TEMP TABLE p AS SELECT CAST(x'%s' AS TEXT) AS j;\n%s\n" "$hex" "
CREATE TEMP TABLE nm(id INTEGER);
INSERT INTO msg(sender,recipient,subject,body,status,created_at,updated_at)
SELECT j->>'sender', j->>'recipient', j->>'subject', j->>'body', 'open', j->>'now', j->>'now' FROM p;
INSERT INTO nm SELECT last_insert_rowid();
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'sender', 'msg_create', 'm'||nm.id, json_object('act', j->>'act') FROM p, nm;
SELECT 'm'||id FROM nm;
COMMIT;")" 2>/dev/null)" && [ -n "$id" ] || die "The message could not be stored."
  printf '%s\n' "$id"
  # From here on nothing may turn a stored message into a failed one.
  (
    set +e
    item="$(store_item_json "$id")" && [ -n "$item" ] && mail_announce create "$item" "$WOLFMUX_HUMAN"
  ) >/dev/null 2>&1 || true
}

# map_act_messages <request id> — the ids of the messages that map_act_message stored for this request, one in each line.
# Nothing and 0: there is none. Not 0: it could not be read. It only reads, for a "came" function.
map_act_messages() {
  [ -n "$1" ] && [ "$(store_kind)" = native ] || return 1
  [ -e "$(store_db)" ] || return 0
  _sq "SELECT e.ref FROM event e, p WHERE e.kind='msg_create' AND e.detail=json_object('act', p.j->>'act')
    AND EXISTS (SELECT 1 FROM msg m WHERE e.ref='m'||m.id) ORDER BY e.rowid;" "$("$JQ_BIN" -cn --arg act "$1" '{act: $act}')" 2>/dev/null
}

# map_act_standing <action> — a kept proof on stdin: prints what it still allows. It changes nothing.
map_act_standing() { _act_py standing "$1"; }

# map_act_risky — text on stdin: 0 when it is about production, money, deleting or credentials, or cannot be judged
map_act_risky() {
  local said
  said="$(_act_py risky 2>&1)" && return 0
  [ "$said" != "nothing risky was found" ]
}

_map_act_answer() {
  local request="$1" signature="" proof good again act name feature wish state out rc=0 came="" word
  IFS= read -r signature || [ -n "$signature" ] || _map_team_no "There is no signature."
  proof="$(printf '%s\n' "$signature" | _act_py take "$request")" || _map_team_no "The touch was not accepted."
  good="$(printf '%s' "$proof" | _act_py checked)" || _map_team_no "The touch was not accepted."
  act="$(printf '%s' "$good" | "$JQ_BIN" -er .body.act)" && feature="$(_act_py feature "$act")" &&
    wish="$(printf '%s' "$good" | "$JQ_BIN" -ecS .body.values.wish)" &&
    state="$(printf '%s' "$good" | "$JQ_BIN" -ecS .body.values.state)" || _map_team_no "The request cannot be read."
  name="map_act_${act//-/_}_do"
  # The app may quit in the middle. An empty handler, not an ignored signal: agents would inherit that one.
  trap ':' PIPE HUP
  _map_act_open "$act" "$feature" "$(printf '%s' "$good" | "$JQ_BIN" -r .body.root)" "$(printf '%s' "$good" | "$JQ_BIN" -r .body.team)"
  lock_acquire
  map_act_same || _map_team_no "Open it again."
  again="$(printf '%s' "$proof" | _act_py begin "$$")" && [ "$again" = "$good" ] || _map_team_no "The touch was not accepted."
  # Without a place for its words the act still runs: the record says already that it began.
  out="$(mktemp "${TMPDIR:-/tmp}/wolfmux-map-act.XXXXXX")" || out=/dev/null
  # In a subshell: a die in there ends the attempt, and what came of it is still written down.
  # Called plainly: to the left of "||" bash would go on after a failed step of the act, whatever the act itself sets.
  set +e
  (set -e; "$name" "$wish" "$state" "$request") >"$out" 2>&1 </dev/null
  rc=$?
  # How it ended does not say what is there: a helper may have ended it after the change. So the feature looks, if it can.
  if declare -F "${name%_do}_came" >/dev/null; then
    came="$(set -e; "${name%_do}_came" "$wish" "$state" "$request" 2>>"$out" </dev/null)"
    [ $? = 0 ] && [ -n "$came" ] || came="not read"
  fi
  set -e
  _map_act_lock_left
  word="$(_map_act_word "$rc" "$came")"
  _map_act_say "$word" "$out" | _act_py finish "$request" "$word" || warn "what came of it could not be written down"
  _map_act_say "$word" "$out"
  [ "$out" = /dev/null ] || /bin/rm -f "$out"
  [ "$word" = "done" ] || exit 1
}

# _map_act_word <exit code> <what _came said> — what was read back counts. Without it only 0 and 3 say something:
# every other end may have come after the change, so it is never called failed.
_map_act_word() {
  case "${2:-code $1}" in
    done | "code 0") printf 'done' ;;
    partly | "code 3") printf partly ;;
    nothing) printf failed ;;
    *) printf unknown ;;
  esac
}

# _map_act_say <word> <file> — what the act said, without control characters and not too long
_map_act_say() {
  [ "$1" != unknown ] || printf '%s\n' "$MAP_ACT_UNKNOWN"
  /usr/bin/head -c 4000 "$2" | /usr/bin/tr -d '\000-\010\013-\037\177'
}

# _map_act_lock_left — gives the lock back, unless the act did so itself and somebody else has it by now
_map_act_lock_left() {
  [ "$(/bin/cat "$LOCK_HELD/pid" 2>/dev/null || true)" = "$$" ] || LOCK_HELD=""
  lock_release
}
