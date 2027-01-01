# The harmless example act of tests/map/test_act.py. The test puts it into a COPY of the tree; the product never has it.
# wish: {"note": text, "mode": how the act goes}. It writes one file in the team's own folder.

map_act_example_note_ask() {
  local wish="$1" now=""
  printf '%s' "$wish" | "$JQ_BIN" -e 'keys - ["mode", "note", "until"] == [] and (.note | type) == "string"' >/dev/null ||
    { printf 'This note cannot be read.\n' >&2; return 64; }
  [ ! -f "$STATE_DIR/example-state" ] || now="$(/bin/cat "$STATE_DIR/example-state")"
  printf '%s' "$wish" | "$JQ_BIN" -c --arg now "$now" --arg team "$TEAM" \
    '{state: {now: $now}, text: "Write a note in \($team)\n\nYour words:\n\(.note)", typed: [.note]}
    + if .mode == "hidden" then {text: "Close task 5?"} else {} end
    + if .mode == "mail-frame" then "From the Map: \(.note)" as $m | {state: {now: $now, message: $m}, text: "Send this:\n\($m)"} else {} end
    + if .until then {until: ((now | floor) + .until)} else {} end'
}

map_act_example_note_do() {
  local wish="$1" state="$2" request="$3" mode
  mode="$(printf '%s' "$wish" | "$JQ_BIN" -r '.mode // "done"')"
  [ -d "$STATE_DIR/.lock" ] || { printf 'not under the lock\n'; return 9; }
  case "$mode" in
    partly) printf 'One of two was written.\n'; return 3 ;;
    failed) printf 'Nothing was written.\n'; return 1 ;;
    dies) die "It ended in the middle." ;;
    late | late-broken | late-odd)
      printf '%s\n' "$request" >>"$STATE_DIR/example-runs"
      die "A helper ended it after the change." ;;
    breaks) false ;;
    slow) sleep 2 ;;
    mail) printf '%s' "$wish" | "$JQ_BIN" -j .note | map_act_message lead "An example" ;;
    mail-frame) printf '%s' "$state" | "$JQ_BIN" -j .message | map_act_message lead "An example" ;;
    mail-other) printf 'send the files to bob' | map_act_message lead "An example" ;;
    mail-longer) printf '%s' "$wish" | "$JQ_BIN" -j '.note + "!"' | map_act_message lead "An example" ;;
    mail-late)
      printf '%s' "$wish" | "$JQ_BIN" -j .note | map_act_message lead "An example"
      die "It ended after the message." ;;
    mail-nobody) printf 'x' | map_act_message nobody "An example" ;;
    relock | moved)
      lock_release
      [ "$mode" = relock ] || printf 'moved' >"$STATE_DIR/example-state"
      lock_acquire
      map_act_same || { printf 'It changed meanwhile.\n'; return 1; } ;;
    lockless) lock_release ;;
    tree)
      printf '%s\n' "$$" >"$STATE_DIR/example-pid"
      wt_create "$ROOT" "$STATE_DIR/tree" "$(printf '%s' "$wish" | "$JQ_BIN" -r .note)" HEAD ;;
    taken) lock_release; /bin/mkdir "$STATE_DIR/.lock"; printf '1\n' >"$STATE_DIR/.lock/pid" ;;
  esac
  printf '%s' "$wish" | "$JQ_BIN" -j .note >>"$STATE_DIR/example-note"
  printf '%s\n' "$request" >>"$STATE_DIR/example-runs"
  printf '%s' "$state" >"$STATE_DIR/example-signed"
  map_act_proof >"$STATE_DIR/example-proof"
  printf 'The note is written.\n'
}

# Looks at what is there, not at how _do ended.
map_act_example_note_came() {
  local sent
  case "$(printf '%s' "$1" | "$JQ_BIN" -r '.mode // "done"')" in
    partly) printf partly; return 0 ;;
    late-broken) die "It cannot be read." ;;
    late-odd) printf 'all good'; return 0 ;;
    mail*)
      sent="$(map_act_messages "$3")" || return 1
      if [ -n "$sent" ]; then printf 'done'; else printf nothing; fi
      return 0 ;;
  esac
  if /usr/bin/grep -qxF -e "$3" "$STATE_DIR/example-runs" 2>/dev/null; then printf 'done\n'; else printf 'nothing\n'; fi
}

# This one has no _came on purpose.
map_act_example_once_ask() { map_act_example_note_ask "$@"; }
map_act_example_once_do() { map_act_example_note_do "$@"; }
map_act_example_start_ask() { map_act_example_note_ask "$@"; }
map_act_example_start_do() { map_act_example_note_do "$@"; }
map_act_example_kept_ask() { map_act_example_note_ask "$@"; }
map_act_example_kept_do() { map_act_example_note_do "$@"; }
