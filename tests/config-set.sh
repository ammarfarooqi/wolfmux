#!/bin/bash
# config-set.sh — teamctl config: list, get, set, unset of the owner config file, in a throwaway
# home. The human's proof says no in this suite, so a COPY of the tree says yes (as in
# tests/map-confirm.sh); the refusals use the real one. Your own config file is never touched.
#
#   bash tests/config-set.sh           everything: the parts below at the same time, each in its own home
#   bash tests/config-set.sh <part>    one part: options-<n>, names, file, lock, human, environment
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
SHARDS=6
if [ "$#" -eq 0 ]; then
  OUT="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-config-set.XXXXXX")" || exit 1
  trap '/bin/rm -rf "$OUT"' EXIT
  parts="names file lock human environment" rc=0 total=0
  for n in $(seq 0 $((SHARDS - 1))); do parts="$parts options-$n"; done
  for part in $parts; do /bin/bash "$0" "$part" >"$OUT/$part" 2>&1 & printf '%s\n' "$!" >"$OUT/$part.pid"; done
  for part in $parts; do
    wait "$(cat "$OUT/$part.pid")" || { rc=1; echo "FAIL part $part"; }
    cat "$OUT/$part"
    # a part that stopped half way has no such line, and counts as a failure
    n="$(sed -n 's/^\([0-9][0-9]*\) passed, 0 failed$/\1/p' "$OUT/$part")"
    if [ -n "$n" ]; then total=$((total + n)); else rc=1; fi
  done
  echo
  if [ "$rc" = 0 ]; then echo "all parts passed: $total checks"; else echo "config-set: FAILED"; fi
  exit "$rc"
fi
PART="$1"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-config-set.XXXXXX")" || exit 1
WORK="$(cd "$WORK" && pwd -P)"
trap '/bin/rm -rf "$WORK"' EXIT
# nothing of the caller's settings or identity
for name in $(compgen -e | grep -E '^(WOLFMUX_|TEAM_|BEADS_|TMUX)'); do unset "$name"; done
export HOME="$WORK/home" WOLFMUX_DATA="$WORK/data" WOLFMUX_TMUX_SOCKET="wolfmux-config-set-$$"
TREE="$WORK/tree"
CONF="$TREE/config/wolfmux/config"
/bin/mkdir -p "$HOME" "$TREE"
tar -C "$REPO" --exclude config/wolfmux/map -cf - bin config | tar -C "$TREE" -xf - || exit 1
/bin/mkdir -p "$TREE/config/wolfmux/map"
cat >>"$TREE/config/wolfmux/lib/operator.sh" <<'SH'
operator_is_human() { return 0; }
operator_is_human_reader() { return 0; }
operator_refuse_in_check() { return 0; }
operator_confirm() { printf '%s\n' "$1" >>"$WOLFMUX_DATA/asked"; return 0; }
SH
printf '\nwolfmux_owner_config() { printf "%%s\\n" "%s"; }\n' "$CONF" >>"$TREE/config/wolfmux/lib/providers.sh"
/bin/mkdir -p "$WOLFMUX_DATA"
/bin/cp "$CONF" "$WORK/template"

passed=0 failed=0
ok() { passed=$((passed + 1)); printf 'ok   %s\n' "$1"; }
bad() { failed=$((failed + 1)); printf 'FAIL %s\n%s\n' "$1" "${2:-}" | head -20; }
is() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$3] got [$2]"; fi; }
tc() { (cd "$WORK" && WOLFMUX_HOME="$TREE/config/wolfmux" "$TREE/bin/teamctl" "$@" 2>&1 </dev/null); }
sum() { /usr/bin/shasum <"$CONF"; }
fresh() { /bin/rm -f "$CONF"; /bin/cp "$WORK/template" "$CONF"; }
# refused <label> <exit> <config args...> — that exit, one sentence, and the file as it was
refused() {
  local label="$1" want="$2" before out rc=0
  shift 2
  before="$(sum)"
  out="$(tc config "$@")" || rc=$?
  if [ "$rc" = "$want" ] && [ "$before" = "$(sum)" ] && [ "$(printf '%s\n' "$out" | grep -c .)" -le 2 ]; then ok "$label"; else bad "$label" "rc $rc (want $want): $out"; fi
}

JSON="$(tc config list --json)"
KEYS="$(. "$TREE/config/wolfmux/lib/provider-env.sh"; for k in $WOLFMUX_CONFIG_KEYS; do echo "$k"; done)"
# a good value and a bad value for one option, from what list says about it
good_of() {
  jq -r --arg n "$1" '.options[] | select(.name == $n) | if .choices then (.default as $d | .choices | map(select(. != $d))[0]) elif .min != null then (if .default == (.max | tostring) then .min else .max end)
    else "" end' <<<"$JSON"
}
lib='set -u; for m in provider-env config-cmd common registry policy; do . "$WOLFMUX_HOME/lib/$m.sh"; done; '
libsh() { local code="$1"; shift; (cd "$WORK" && WOLFMUX_HOME="$TREE/config/wolfmux" /bin/bash -c "$lib$code" _ "$@"); }

part_names() {
echo "== list"
is "list --json names every key the reader takes, once and in order" "$(jq -r '.options[].name' <<<"$JSON")" "$KEYS"
is "every option is protected, a default, and usable" "$(jq -r '[.options[] | select(.protected and .source == "default" and (.set | not) and .saved == null)] | length' <<<"$JSON")" "$(grep -c . <<<"$KEYS")"
is "every option says what it accepts and when it counts" "$(jq -r '[.options[] | select(.accepts == "" or .takes_effect == "")] | length' <<<"$JSON")" 0
# the default shown is the one in the code: each section 9 name, and the ones with a plain default
wrong=""
while read -r name def; do
  [ "$(jq -r --arg n "$name" '.options[] | select(.name == $n) | .default' <<<"$JSON")" = "$def" ] || wrong="$wrong $name"
  grep -rqE "\\\$\{$name:-$def\}" "$REPO/config/wolfmux/lib" || wrong="$wrong $name(code)"
done <<'T'
WOLFMUX_HISTORY_KEEP 30
WOLFMUX_HISTORY_DAYS 30
WOLFMUX_OFFLOAD on
WOLFMUX_OFFLOAD_MIN 4000
WOLFMUX_OFFLOAD_LOG_MAX 52428800
WOLFMUX_RESTORE_MAX_LOAD 20
WOLFMUX_RESTORE_MIN_FREE 25
WOLFMUX_SPLASH_SECONDS 3
WOLFMUX_WATCH_QUIET 120
WOLFMUX_WATCH_FOCUS_MAX 0
WOLFMUX_WAKE_KEY_QUIET 30
WOLFMUX_WAKE_FAIL_BACKOFF 60
WOLFMUX_INBOX_STALL_NOTIFY on
WOLFMUX_INBOX_STALL_NOTIFY_DEBOUNCE 120
WOLFMUX_INBOX_APPROVAL_TYPE grace
WOLFMUX_INBOX_APPROVAL_GRACE 20
WOLFMUX_NUDGE_TYPE detached-lead
WOLFMUX_NUDGE_LEAD_IDLE 300
WOLFMUX_NUDGE_COLLISION_CHECK 1
WOLFMUX_NOTIFY all
WOLFMUX_MODEL_POLICY latest
WOLFMUX_APPROVAL_TIMEOUT 600
WOLFMUX_CONTEXT_ROOM 150000
WOLFMUX_STALL_AFTER 300
WOLFMUX_SPLASH on
WOLFMUX_HUMAN human
T
is "the defaults shown are the ones in the code" "$wrong" ""
is "list in plain words names them too" "$(tc config list | grep -c '^WOLFMUX_')" "$(grep -c . <<<"$KEYS")"

echo "== names and values that are refused"
# every bad value for every option, in one process: a refusal here is a refusal before any question
bad_value="$(libsh '
  for key in $WOLFMUX_CONFIG_KEYS; do
    for value in "$@"; do
      case "$key:$value" in WOLFMUX_CONTEXT_EXCLUDE:"*" | WOLFMUX_CONTEXT_EXCLUDE:"../x") continue ;; esac
      rc=0; (config_value_ok set "$key" "$value") >/dev/null 2>&1 || rc=$?
      [ "$rc" = 1 ] || printf "%s=[%s](%s) " "$key" "$value" "$rc"
    done
  done' '' ' x' 'two words;' '$(touch '"$WORK"'/ran)' '`touch '"$WORK"'/ran`' "it's" '"q"' 'a;b' $'on\nWOLFMUX_METERED=on' $'**/a/**\n**/b/**' $'on\r' $'\t1' '-x|y' '*' '../x' 2>&1)"
is "every option refuses empty, spaced, quoted, substituted, joined and two-line values" "$bad_value" ""
[ ! -e "$WORK/ran" ] && ok "no value was run" || bad "no value was run"
refused "a bad word is refused through the command (64)" 64 set WOLFMUX_NOTIFY loud
refused "a value with a line break is refused through the command" 64 set WOLFMUX_NOTIFY $'lead\nWOLFMUX_METERED=on'
refused 'a $( ) value is refused through the command' 64 set WOLFMUX_HUMAN '$(id)'
refused "a number out of range is refused" 64 set WOLFMUX_RESTORE_MIN_FREE 96
refused "a number with a leading zero is refused" 64 set WOLFMUX_STALL_AFTER 010
refused "a huge number is refused" 64 set WOLFMUX_HISTORY_KEEP 99999999999999999999
for value in shop=login example-org/shop example-org/shop= /shop=x example-org/=x a/..=x a/b=-x -a/b=x a/b=x, ,a/b=x 'a/b=x, c/d=y' a/b/c=x a/b=x=y a/b=x,A/B=y; do
  refused "the login list [$value] is refused" 64 set WOLFMUX_MAP_GITHUB_LOGINS "$value"
done
refused "a word list is no value" 64 set WOLFMUX_NOTIFY 'all|lead'
for name in WOLFMUX_HOME WOLFMUX_DATA WOLFMUX_CONFIG_KEYS WOLFMUX_CONFIG_LOADED PATH '' 'WOLFMUX_NOTIFY WOLFMUX_SPLASH' '$(id)' WOLFMUX_GLM_MODEL WOLFMUX_SOL_MODEL; do
  refused "unknown name [$name] is refused" 64 set "$name" on
done
refused "unknown name is refused by unset" 64 unset WOLFMUX_HOME
refused "too few words" 64 set WOLFMUX_NOTIFY
refused "too many words" 64 set WOLFMUX_NOTIFY lead off
}

part_options() { # <shard> — every SHARDS-th option
echo "== set, get and unset, options $1 of $SHARDS"
bad_round=""
at=0
for key in $KEYS; do
  at=$((at + 1)); [ $(((at - 1) % SHARDS)) = "$1" ] || continue
  good="$(good_of "$key")"
  case "$key" in
    *_REMIND) good=5 ;; *_ESCALATE) good=90 ;;
    WOLFMUX_CONTEXT_WARN) good=50 ;; WOLFMUX_CONTEXT_ROTATE) good=90 ;;
    WOLFMUX_LEAD_MODEL) good=sonnet ;; WOLFMUX_LEAD_PERMISSIONS | WOLFMUX_WORKER_PERMISSIONS) good=ask ;;
    WOLFMUX_WORKER_SPAWN | WOLFMUX_LINK_NODE_MODULES) good=on ;;
    WOLFMUX_WORKER_ISOLATION | WOLFMUX_LEAD_TEAMS | WOLFMUX_AUTO_PRUNE | WOLFMUX_AUTO_RECLAIM | WOLFMUX_LEAD_WAKE) good=off ;;
    WOLFMUX_ORPHAN_STEWARD) good=night-watch ;; WOLFMUX_DISK_GUARD) good=warn ;; WOLFMUX_DISK_MIN_GB) good=33 ;;
    WOLFMUX_RESTORE_ON_LIMIT) good=sonnet ;; WOLFMUX_WORKER_CONTEXT) good=lean ;; WOLFMUX_LEAD_CONTEXT) good=trim ;;
    WOLFMUX_MAP_GITHUB) good=on ;; WOLFMUX_MAP_GITHUB_LOGINS) good='example-org/shop.js=some-login,b/c=d' ;;
    WOLFMUX_CONTEXT_EXCLUDE) good='**/rules/zh/**' ;; WOLFMUX_BRANCH_TEMPLATE) good='x-{role}-{ts}' ;;
    WOLFMUX_HUMAN_PANE_TYPING) good=idle ;; WOLFMUX_TERMINAL) good='My Term 2.app' ;; WOLFMUX_HUMAN) good=boss ;;
    WOLFMUX_WORKER_COMPACT_WINDOW) good=300000 ;; WOLFMUX_GLM_CONTEXT) good=1m ;; WOLFMUX_*_CONTEXT) good=150000 ;;
    WOLFMUX_OPENROUTER_*MODEL) good='vendor/model-1' ;; WOLFMUX_*_MODEL) good='some-model.1[1m]' ;;
  esac
  before="$(sum)"
  tc config set "$key" "$good" >"$WORK/out" || bad_round="$bad_round $key=$good(set: $(cat "$WORK/out"))"
  grep -qF "is now $good (read back" "$WORK/out" || bad_round="$bad_round $key(not read back)"
  [ "$(grep -cxF "$key=$good" "$CONF")" = 1 ] || bad_round="$bad_round $key(line)"
  tc config get "$key" --json | jq -e --arg v "$good" '.set and .source == "file" and .saved == $v and .value == $v and .usable' >/dev/null || bad_round="$bad_round $key(get)"
  tc config unset "$key" >/dev/null && [ "$before" = "$(sum)" ] || bad_round="$bad_round $key(unset)"
done
is "every option: set writes one line, get reads it, unset restores the file byte for byte" "$bad_round" ""
if [ "$1" = 0 ]; then
  is "every change is in the log" "$(cut -f2- "$WOLFMUX_DATA/config-changes.log" | head -2)" $'set\tWOLFMUX_GLM_AUTH_MODE\tenv\nunset\tWOLFMUX_GLM_AUTH_MODE\t'
  is "the human was asked about the exact change" "$(head -1 "$WOLFMUX_DATA/asked")" "teamctl config set WOLFMUX_GLM_AUTH_MODE env"
fi
}

part_file() {
echo "== pairs"
refused "a warning above the rotation is refused" 64 set WOLFMUX_CONTEXT_WARN 85
tc config set WOLFMUX_CONTEXT_ROTATE 95 >/dev/null; tc config set WOLFMUX_CONTEXT_WARN 85 >/dev/null
is "both raised, the higher one first" "$(tc config get WOLFMUX_CONTEXT_WARN)" 85
refused "unset that would break the pair is refused" 64 unset WOLFMUX_CONTEXT_ROTATE
refused "a clock that escalates before it reminds is refused" 64 set WOLFMUX_CLOCK_QUIET_REMIND 40

echo "== the file"
printf '# mine\n  WOLFMUX_NOTIFY = lead \r\nUNKNOWN=keep me\n\n#WOLFMUX_SPLASH=off\nWOLFMUX_NOTIFY=off\nlast line, no newline' >"$CONF"
chmod 640 "$CONF"
is "a hand-written line is read as the reader reads it" "$(tc config get WOLFMUX_NOTIFY)" lead
tc config set WOLFMUX_NOTIFY off >/dev/null; tc config set WOLFMUX_SPLASH off >/dev/null; tc config set WOLFMUX_LAYOUT tiled >/dev/null
is "comments, order, unknown lines stay; a doubled key becomes one" "$(cat "$CONF")" "$(printf '# mine\nWOLFMUX_NOTIFY=off\nUNKNOWN=keep me\n\n#WOLFMUX_SPLASH=off\nWOLFMUX_SPLASH=off\nlast line, no newline\nWOLFMUX_LAYOUT=tiled')"
is "the mode stays" "$(stat -f %Lp "$CONF")" 640
is "no temporary file is left" "$(ls "$(dirname "$CONF")" | grep -c '^config\.new')" 0
/bin/mv "$CONF" "$WORK/elsewhere"; ln -s "$WORK/elsewhere" "$CONF"
refused "a symbolic link is refused" 73 set WOLFMUX_NOTIFY lead
[ -L "$CONF" ] && ok "and it is still the link" || bad "and it is still the link"
/bin/rm "$CONF"; fresh
/bin/rm -f "$CONF.lock"; ln -s "$WORK/target" "$CONF.lock"
refused "a symbolic link as the lock is refused" 73 set WOLFMUX_NOTIFY lead
[ ! -e "$WORK/target" ] && ok "and nothing is made behind it" || bad "and nothing is made behind it"
/bin/rm "$CONF.lock"
# another user's file cannot be made without root: the same check, told that we are someone else
/usr/bin/sed 's/\$s\[4\] == \$>/$s[4] == 4242/' "$TREE/config/wolfmux/lib/config-cmd.sh" >"$WORK/cc"
/bin/cp "$TREE/config/wolfmux/lib/config-cmd.sh" "$WORK/cc.real"; /bin/cp "$WORK/cc" "$TREE/config/wolfmux/lib/config-cmd.sh"
refused "a file of another user is refused" 73 set WOLFMUX_NOTIFY lead
/bin/cp "$WORK/cc.real" "$TREE/config/wolfmux/lib/config-cmd.sh"
chmod 500 "$(dirname "$CONF")"
refused "a folder that cannot be written is said, not hidden" 73 set WOLFMUX_NOTIFY lead
chmod 755 "$(dirname "$CONF")"
/bin/rm "$CONF"; tc config set WOLFMUX_NOTIFY lead >/dev/null
is "no file yet: it is made" "$(cat "$CONF")" "WOLFMUX_NOTIFY=lead"

echo "== two writers"
fresh
n=0
for pair in NOTIFY=lead SPLASH=off LAYOUT=tiled TERMINAL=iterm STALL_AFTER=400 HISTORY_KEEP=12 HISTORY_DAYS=13 SPLASH_SECONDS=5 WATCH_QUIET=60 OFFLOAD_MIN=5000 HUMAN=boss DISK_MIN_GB=33; do
  tc config set "WOLFMUX_${pair%%=*}" "${pair#*=}" >"$WORK/w$n" 2>&1 &
  n=$((n + 1))
done
wait
is "twelve writers at once: twelve lines" "$(grep -c '^WOLFMUX_' "$CONF")" 12
is "and every other line is still there" "$(grep -v '^WOLFMUX_' "$CONF" | /usr/bin/shasum)" "$(/usr/bin/shasum <"$WORK/template")"
is "config_write_locked without the lock does nothing" "$(libsh 'config_write_locked set WOLFMUX_NOTIFY off; echo $?; config_stored WOLFMUX_NOTIFY' 2>/dev/null)" $'1\nlead'
is "a lock variable planted in the environment is no lock" "$(CONFIG_LOCKED="$CONF.lock" libsh 'config_write_locked set WOLFMUX_NOTIFY off; echo $?; config_stored WOLFMUX_NOTIFY' 2>/dev/null)" $'1\nlead'
is "config_stored tells empty from not set" "$(printf 'WOLFMUX_NOTIFY=\n' >"$CONF"; libsh 'config_stored WOLFMUX_NOTIFY; echo $?; config_stored WOLFMUX_SPLASH; echo $?')" $'\n0\n1'
}

part_lock() {
echo "== the expected old value"
# expects <label> <exit> <line of the file, or empty> <expected words...> — a write of WOLFMUX_NOTIFY=off
expects() {
  local label="$1" want="$2" line="$3" got after="WOLFMUX_NOTIFY=off"
  shift 3
  printf '# mine\n%s' "${line:+$line$'\n'}" >"$CONF"
  [ "$want" = 0 ] || after="$line"
  got="$(libsh 'config_lock && config_write_locked set WOLFMUX_NOTIFY off "$@"; echo $?' "$@" 2>/dev/null)"
  is "$label" "$got|$(cat "$CONF")" "$want|$(printf '# mine\n%s' "$after")"
}
expects "the same value: written" 0 'WOLFMUX_NOTIFY=lead' was lead
expects "the value is compared as the reader trims it" 0 ' WOLFMUX_NOTIFY = lead ' was lead
expects "another value: nothing written, exit 4" 4 'WOLFMUX_NOTIFY=all' was lead
expects "expected not set, and it is not: written" 0 '' was-unset
expects "expected not set, but it is set: exit 4" 4 'WOLFMUX_NOTIFY=lead' was-unset
expects "expected not set, but it is empty: exit 4" 4 'WOLFMUX_NOTIFY=' was-unset
expects "expected empty, but it is not set: exit 4" 4 '' was ''
expects "expected empty, and it is empty: written" 0 'WOLFMUX_NOTIFY=' was ''
expects "an expectation that is not understood: exit 1" 1 'WOLFMUX_NOTIFY=lead' was
is "an old value in the environment is not what is compared" "$(printf 'WOLFMUX_NOTIFY=all\n' >"$CONF"; WOLFMUX_NOTIFY=lead libsh 'config_lock && config_write_locked set WOLFMUX_NOTIFY off was lead; echo $?' 2>/dev/null)" 4

echo "== perl in the environment"
/bin/mkdir -p "$WORK/planted"
printf 'package Planted; open(my $f, ">>", "%s"); print $f "ran\n"; 1;\n' "$WORK/planted/ran" >"$WORK/planted/Planted.pm"
/bin/cp "$WORK/planted/Planted.pm" "$WORK/planted/perl5db.pl"
fresh
PERL5LIB="$WORK/planted" PERL5OPT=-MPlanted /usr/bin/perl -e 1
is "the planted module works at all" "$(cat "$WORK/planted/ran")" ran
/bin/rm -f "$WORK/planted/ran"
is "planted perl settings do not reach the lock or the write" "$(PERL5LIB="$WORK/planted" PERLLIB="$WORK/planted" PERL5OPT=-MPlanted PERL5DB='BEGIN { require "perl5db.pl" }' \
  libsh 'config_lock && config_write_locked set WOLFMUX_NOTIFY off; echo $?; config_stored WOLFMUX_NOTIFY')$(cat "$WORK/planted/ran" 2>/dev/null)" $'0\noff'

echo "== a holder of the lock"
fresh
hold() { # <seconds> — a process that takes the lock and keeps it; sets HOLDER
  /bin/rm -f "$WORK/held"
  WOLFMUX_HOME="$TREE/config/wolfmux" /bin/bash -c "$lib"'config_lock && : >"$1" && read -r -t "$2" _ <"$3"' _ "$WORK/held" "$1" "$WORK/never" &
  HOLDER=$!
  for _ in $(seq 100); do [ -e "$WORK/held" ] && return 0; sleep 0.1; done
  bad "the holder took the lock"
}
/usr/bin/mkfifo "$WORK/never"; exec 8<>"$WORK/never"
/bin/cp "$TREE/config/wolfmux/lib/config-cmd.sh" "$WORK/cc.real"
/usr/bin/sed 's/++\$tries > 100/++$tries > 10/' "$WORK/cc.real" >"$TREE/config/wolfmux/lib/config-cmd.sh"
hold 60
refused "a slow holder that lives is waited for, then nothing is written (73)" 73 set WOLFMUX_NOTIFY lead
CONFIG_LOCKED="$CONF.lock" refused "a planted lock variable does not pass a holder" 73 set WOLFMUX_NOTIFY lead
kill -0 "$HOLDER" 2>/dev/null && ok "and the holder was left alone" || bad "and the holder was left alone"
kill -9 "$HOLDER"; wait "$HOLDER" 2>/dev/null
printf 'half a fi' >"$CONF.new"
tc config set WOLFMUX_NOTIFY lead >/dev/null
is "a killed holder frees the lock, and what it left is cleared" "$(tc config get WOLFMUX_NOTIFY),$(ls "$(dirname "$CONF")" | grep -c '^config\.new')" lead,0
/bin/cp "$WORK/cc.real" "$TREE/config/wolfmux/lib/config-cmd.sh"
hold 2
tc config set WOLFMUX_NOTIFY off >/dev/null
is "a holder that ends in time is waited for" "$(tc config get WOLFMUX_NOTIFY)" off
wait "$HOLDER" 2>/dev/null
exec 8>&-
}

part_human() {
echo "== the name of the human"
fresh
/bin/mkdir -p "$WOLFMUX_DATA/state/p1/agents" "$WOLFMUX_DATA/state/p1/teams/night/agents"
echo '{}' >"$WOLFMUX_DATA/state/p1/agents/builder.json"; echo '{}' >"$WOLFMUX_DATA/state/p1/teams/night/agents/scout.json"
for value in lead cto default Lead night.scout a.b builder scout night Scout; do
  refused "WOLFMUX_HUMAN may not be $value" 64 set WOLFMUX_HUMAN "$value"
done
tc config set WOLFMUX_HUMAN boss >/dev/null
is "a free name is taken" "$(tc config get WOLFMUX_HUMAN)" boss
printf 'WOLFMUX_HUMAN=scout\n' >"$CONF"
is "an agent's name written by hand is shown as not usable" "$(tc config get WOLFMUX_HUMAN --json | jq .usable)" false
/bin/chmod 000 "$WOLFMUX_DATA/state"
refused "records that cannot be read: refused" 64 set WOLFMUX_HUMAN boss
/bin/chmod 755 "$WOLFMUX_DATA/state"; /bin/rm -rf "$WOLFMUX_DATA/state"
# the other side: nobody new may take the name of the human
/bin/mkdir -p "$WORK/repo"
(cd "$WORK/repo" && git init -q . && git -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m start)
in_repo() { (cd "$WORK/repo" && WOLFMUX_HOME="$TREE/config/wolfmux" WOLFMUX_LAUNCHER_OPUS="$REPO/tests/stub-agent" "$TREE/bin/teamctl" "$@" 2>&1 </dev/null); }
taken() { # <label> <teamctl args...> — refused (64) because the name is the human's
  local label="$1" out rc=0
  shift
  out="$(in_repo "$@")" || rc=$?
  if [ "$rc" = 64 ] && grep -q "name of the human" <<<"$out"; then ok "$label"; else bad "$label" "rc $rc: $out"; fi
}
printf 'WOLFMUX_HUMAN=Boss\n' >"$CONF"
for value in boss human; do
  taken "no agent may be called $value" spawn "$value" opus
  taken "no team may be called $value" --team "$value" start opus --no-attach --skip-beads
done
WOLFMUX_HUMAN=other taken "an environment value does not free the saved name" spawn boss opus
WOLFMUX_HUMAN=other taken "and is the human's name itself" spawn other opus
in_repo spawn bossy opus | grep -q "name of the human" && bad "another name is not refused for this" || ok "another name is not refused for this"
tmux -L "$WOLFMUX_TMUX_SOCKET" kill-server 2>/dev/null

echo "== the human only (the real proof)"
fresh; cp "$WORK/template" "$WORK/keep"
/bin/cp "$REPO/config/wolfmux/lib/operator.sh" "$TREE/config/wolfmux/lib/operator.sh"
for name in $KEYS; do
  case "$name" in WOLFMUX_NOTIFY | WOLFMUX_METERED | WOLFMUX_SPLASH | WOLFMUX_HISTORY_KEEP) ;; *) continue ;; esac
  v=off; [ "$name" != WOLFMUX_HISTORY_KEEP ] || v=5
  TEAM_ROLE=fe BEADS_ACTOR=fe refused "an agent may not set $name (77)" 77 set "$name" "$v"
  TEAM_ROLE=lead BEADS_ACTOR=lead refused "a lead may not unset $name (77)" 77 unset "$name"
  refused "no role, but no terminal of the human: $name is refused (77)" 77 set "$name" "$v"
done
is "anyone may read" "$(TEAM_ROLE=fe BEADS_ACTOR=fe tc config get WOLFMUX_NOTIFY)" all
grep -rln 'config_write_locked' "$REPO/bin" "$REPO/config/wolfmux" | grep -vE '/lib/(config-cmd|settings-proof)\.sh$' | grep -q . && bad "nothing else calls the unproven write" || ok "nothing else calls the unproven write"
is "no key of a provider is read here" "$(grep -cE 'security |find-generic-password' "$REPO/config/wolfmux/lib/config-cmd.sh")" 0
}

part_environment() {
echo "== the environment"
fresh; tc config set WOLFMUX_NOTIFY lead >/dev/null
is "the environment wins, and get says it" "$(WOLFMUX_NOTIFY=off tc config get WOLFMUX_NOTIFY)" off
is "list says where it comes from, and what is saved" "$(WOLFMUX_NOTIFY=off tc config list | grep '^WOLFMUX_NOTIFY ')" "WOLFMUX_NOTIFY  off  [set in the environment, which wins over the file (file: lead), protected]"
WOLFMUX_NOTIFY=off tc config set WOLFMUX_NOTIFY all | grep -q "that wins over the file" && ok "set says that the environment still wins" || bad "set says that the environment still wins"
printf 'WOLFMUX_NOTIFY=x\037off\037true\037file\037x\037all\037false\037true\n' >"$CONF"
is "a separator in a hand-written value moves no field" "$(tc config get WOLFMUX_NOTIFY --json | jq -c '[.protected, .source, .usable, .default, .value]')" '[true,"file",false,"all","x?off?true?file?x?all?false?true"]'
fresh
is "a line break in an environment value adds no row" "$(WOLFMUX_NOTIFY=$'all\nx' tc config list --json | jq -c '[(.options | length), (.options[] | select(.name == "WOLFMUX_NOTIFY") | .value, .usable, .source)]')" "[$(grep -c . <<<"$KEYS"),\"all?x\",false,\"env\"]"
is "the metered gate is never taken from the environment" "$(WOLFMUX_METERED=on tc config get WOLFMUX_METERED)" off
is "the orphan steward is never taken from the environment" "$(WOLFMUX_ORPHAN_STEWARD=x tc config get WOLFMUX_ORPHAN_STEWARD)" off
# a value that an earlier teamctl copied out of the file (a tmux server, an agent) is no environment
read_it='. "$WOLFMUX_HOME/lib/provider-env.sh"; wolfmux_load_config; printf "%s,%s" "${WOLFMUX_HISTORY_KEEP:-}" "${WOLFMUX_NOTIFY:-}"'
is "a copy of an older saved value loses to the file; a real variable does not" "$(
  export WOLFMUX_HOME="$TREE/config/wolfmux"
  printf 'WOLFMUX_HISTORY_KEEP=7\nWOLFMUX_NOTIFY=lead\n' >"$CONF"
  . "$WOLFMUX_HOME/lib/provider-env.sh"; wolfmux_load_config
  printf 'WOLFMUX_HISTORY_KEEP=9\n' >"$CONF"
  /bin/bash -c "$read_it"; echo; WOLFMUX_HISTORY_KEEP=3 /bin/bash -c "$read_it")" $'9,\n3,'

echo "== a saved value is really read"
printf 'WOLFMUX_HISTORY_KEEP=11\nWOLFMUX_HISTORY_DAYS=12\nWOLFMUX_OFFLOAD_MIN=600\nWOLFMUX_OFFLOAD_LOG_MAX=200000\nWOLFMUX_RESTORE_MAX_LOAD=13\nWOLFMUX_RESTORE_MIN_FREE=14\nWOLFMUX_INBOX_STALL_NOTIFY_DEBOUNCE=15\nWOLFMUX_WATCH_QUIET=16\nWOLFMUX_SPLASH_SECONDS=17\nWOLFMUX_OFFLOAD=off\n' >"$CONF"
/usr/bin/sed 's/^    config) cmd_config "\$@" ;;/    config) echo "$WOLFMUX_HISTORY_KEEP $WOLFMUX_HISTORY_DAYS $(offload_min) $WOLFMUX_OFFLOAD_LOG_MAX $RESTORE_MAX_LOAD $RESTORE_MIN_FREE $WOLFMUX_INBOX_STALL_NOTIFY_DEBOUNCE $WOLFMUX_WATCH_QUIET $WOLFMUX_SPLASH_SECONDS $WOLFMUX_OFFLOAD" ;;/' "$TREE/bin/teamctl" >"$TREE/bin/probe"
chmod +x "$TREE/bin/probe"
is "teamctl holds the ten new names where they are used" "$(cd "$WORK" && WOLFMUX_HOME="$TREE/config/wolfmux" "$TREE/bin/probe" config)" "11 12 600 200000 13 14 15 16 17 off"
is "the hooks' own load of offload.sh reads the file too" "$(WOLFMUX_HOME="$TREE/config/wolfmux" /bin/bash -c '. "$WOLFMUX_HOME/lib/offload.sh"; offload_min; offload_enabled || echo off')" $'600\noff'
}

case "$PART" in
  options-[0-9]) part_options "${PART#options-}" ;;
  names | file | lock | human | environment) "part_$PART" ;;
  *) echo "no such part: $PART" >&2; exit 64 ;;
esac

echo
echo "$passed passed, $failed failed"
[ "$failed" = 0 ]
