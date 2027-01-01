#!/bin/bash
# helpcmd.sh — per-command help (issues #101 and #112), read from ONE spec:
# config/wolfmux/help/commands.spec, read by lib/helpspec.sh.
#
#   teamctl <command> --help | -h      teamctl help <command> [<sub-command>]
#
# Only that command's usage and options; the command never runs; no gate, no repository.
# Nothing of yours is read or written: a throwaway HOME, data directory, tmux socket,
# repository and a caller with no team role. No tmux server is started, no network.
#
# Steps 3-5 of the build (the switch of `teamctl help` to the spec, completion from the spec,
# the generated docs table) are checked here as "pending": they print what is missing but do not
# fail the run, until HELPCMD_ALL=1 turns them into failures. After step 5 the pending function goes.
#
#   tests/helpcmd.sh            HELPCMD_ALL=1 tests/helpcmd.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
TEAMCTL="$REPO/bin/teamctl"
SPEC="$REPO/config/wolfmux/help/commands.spec"
LIB="$REPO/config/wolfmux/lib"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/hc-XXXXXX")"
trap '/bin/rm -rf "$WORK"' EXIT
mkdir -p "$WORK/home" "$WORK/data" "$WORK/repo" "$WORK/norepo" "$WORK/out"
(cd "$WORK/repo" && git init -q . && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m init) >/dev/null 2>&1

# run_tc <dir> <args...> — teamctl as a caller with no team role, in a throwaway world: OUT, RC. 20 s limit.
OUT="" RC=0
run_tc() {
  local dir="$1"
  shift
  OUT="$(cd "$dir" && env -u TEAM_ROLE -u BEADS_ACTOR -u WOLFMUX_IDENTITY -u WOLFMUX_TEAM -u TMUX_PANE -u BEADS_DIR \
    HOME="$WORK/home" WOLFMUX_HOME="${HC_HOME:-$REPO/config/wolfmux}" WOLFMUX_DATA="$WORK/data" \
    WOLFMUX_TMUX_SOCKET="hc-$$" WOLFMUX_LEGACY_SOCKET="hco-$$" NO_COLOR=1 \
    /usr/bin/perl -e 'alarm 20; exec @ARGV' "${HC_TEAMCTL:-$TEAMCTL}" "$@" </dev/null 2>&1)"
  RC=$?
}
# run_as <role> <dir> <args...> — the process CLAIMS a role it does not run in (the gates say 77 for it)
run_as() {
  local role="$1" dir="$2"
  shift 2
  OUT="$(cd "$dir" && env -u TMUX_PANE -u BEADS_DIR TEAM_ROLE="$role" BEADS_ACTOR="$role" WOLFMUX_IDENTITY="$role" \
    HOME="$WORK/home" WOLFMUX_HOME="$REPO/config/wolfmux" WOLFMUX_DATA="$WORK/data" \
    WOLFMUX_TMUX_SOCKET="hc-$$" WOLFMUX_LEGACY_SOCKET="hco-$$" NO_COLOR=1 \
    /usr/bin/perl -e 'alarm 20; exec @ARGV' "$TEAMCTL" "$@" </dev/null 2>&1)"
  RC=$?
}

passed=0
failed=0
pending=0
report() { # <description> <missing items>
  if [ -z "$2" ]; then
    passed=$((passed + 1))
    printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1))
    printf '  FAIL  %s\n        missing:%s\n' "$1" "$2"
  fi
}
# pending <step> <description> <missing items> — a check that waits for a later build step
report_pending() {
  if [ -z "$3" ]; then
    passed=$((passed + 1))
    printf '  pass  %s\n' "$2"
  elif [ "${HELPCMD_ALL:-}" = 1 ]; then
    failed=$((failed + 1))
    printf '  FAIL  %s\n        missing:%s\n' "$2" "$3"
  else
    pending=$((pending + 1))
    printf '  wait  (step %s) %s\n' "$1" "$2"
  fi
}
lines() { printf '%s\n' "$1" | /usr/bin/wc -l | /usr/bin/tr -d ' '; }
first_line() { printf '%s\n' "$1" | /usr/bin/head -1; }

# --- what exists, read from the CODE (same method as tests/docs.sh) ---
public_commands() {
  /usr/bin/awk '
    /case "\$command" in/ { inside = 1; next }
    inside && /^  esac/ { exit }
    inside && /^    [a-z_-]+( \| [a-z_-]+)*\) / {
      if ($0 ~ /moved_to_beads|removed_command|usage|WOLFMUX_VERSION/) next
      names = $0; sub(/\).*/, "", names); gsub(/[ |]+/, " ", names); sub(/^ /, "", names)
      if (names ~ /^_/) next
      handler = $0; sub(/^[^)]*\) /, "", handler); sub(/ .*/, "", handler)
      count = split(names, name, " ")
      line = name[1] " " handler
      for (i = 2; i <= count; i++) line = line " " name[i]
      print line
    }' "$TEAMCTL"
}
# body_of <function> — the source of one library function
body_of() {
  /bin/cat "$LIB"/*.sh | /usr/bin/awk -v fn="$1" '
    $0 ~ "^" fn "\\(\\) \\{" { inside = 1 }
    inside { print }
    inside && /^}/ { exit }'
}
# options_of <function> — the long options its argument loop accepts, one `--x)` case label per line
options_of() {
  body_of "$1" | /usr/bin/awk '
    /^ +[^()$"#]*--[a-z][^()$"#]*\)/ {
      if ($0 ~ /\) *die_usage /) next
      labels = $0; sub(/\).*/, "", labels)
      count = split(labels, label, /[ |]+/)
      group = ""
      for (i = 1; i <= count; i++) if (label[i] ~ /^--[a-z]/) { sub(/=.*/, "", label[i]); group = group (group == "" ? "" : "|") label[i] }
      if (group != "") print group
    }' | /usr/bin/sort -u
}
spec_names() { /usr/bin/awk '/^command: / { n = split(substr($0, 10), a, /, */); for (i = 1; i <= n; i++) print a[i] }' "$SPEC"; }
spec_options_of() { # <primary name> — the flags of one stanza
  /usr/bin/awk -v name="$1" '
    /^command: / { if (found) exit; n = split(substr($0, 10), a, /, */); for (i = 1; i <= n; i++) if (a[i] == name) found = 1; next }
    found && /^option: / {
      s = substr($0, 9); k = index(s, " | "); if (k > 0) s = substr(s, 1, k - 1)
      m = split(s, a, /, */)
      for (i = 1; i <= m; i++) { sub(/ .*/, "", a[i]); print a[i] }
    }' "$SPEC"
}

COMMANDS="$(public_commands)"
NAMES="$(printf '%s\n' "$COMMANDS" | /usr/bin/awk '{ for (i = 1; i <= NF; i++) if (i != 2) print $i }' | /usr/bin/sort -u)"
[ -n "$NAMES" ] || { echo "no commands found in $TEAMCTL"; exit 2; }
CTO_SUBS="$(/usr/bin/sed -n 's/^CTO_SUBCOMMANDS="\(.*\)"/\1/p' "$LIB/cto.sh")"
POLICY_KEYS_CODE="$(. "$LIB/breaker-policy.sh"
  . "$LIB/policy.sh"
  printf '%s\n' "$POLICY_KEYS")"
MEMORY_SUBS="$(body_of cmd_memory | /usr/bin/awk '/^    [a-z]+\)/ { s = $1; sub(/\)/, "", s); print s }' | /usr/bin/tr '\n' ' ')"

echo "== the spec: one file, every command, alias and sub-command"
report "the spec file exists: config/wolfmux/help/commands.spec" "$([ -r "$SPEC" ] || echo " $SPEC")"
out=""
for c in $NAMES help version; do spec_names | /usr/bin/grep -Fxq -- "$c" || out="$out $c"; done
report "every public command and alias teamctl dispatches has a stanza" "$out"
out=""
for s in $CTO_SUBS; do spec_names | /usr/bin/grep -Fxq -- "cto $s" || out="$out cto-$s"; done
for n in $(spec_names | /usr/bin/grep '^cto ' | /usr/bin/tr ' ' '_'); do
  case " $CTO_SUBS " in *" ${n#cto_} "*) ;; *) out="$out extra:$n" ;; esac
done
report "cto stanzas are exactly CTO_SUBCOMMANDS (lib/cto.sh:11)" "$out"
out=""
for k in $POLICY_KEYS_CODE preset; do spec_names | /usr/bin/grep -Fxq -- "policy $k" || out="$out policy-$k"; done
for n in $(spec_names | /usr/bin/grep '^policy ' | /usr/bin/tr ' ' '_'); do
  k="${n#policy_}"
  case " $POLICY_KEYS_CODE preset " in *" $k "*) ;; *) out="$out extra:$n" ;; esac
done
report "policy stanzas are exactly POLICY_KEYS plus preset" "$out"
run_tc "$WORK/repo" _complete -- policy breaker-
completed="$(printf '%s\n' "$OUT" | /usr/bin/cut -f 1 | /usr/bin/sort)"
expected="$(printf '%s\n' breaker-agent-limits breaker-check breaker-token-limit)"
report "completion offers all three Breaker policy keys" "$([ "$RC" -eq 0 ] && [ "$completed" = "$expected" ] || echo ' incorrect keys')"
out=""
for s in $MEMORY_SUBS; do spec_names | /usr/bin/grep -Fxq -- "memory $s" || out="$out memory-$s"; done
for n in $(spec_names | /usr/bin/grep '^memory ' | /usr/bin/tr ' ' '_'); do
  case " $MEMORY_SUBS " in *" ${n#memory_} "*) ;; *) out="$out extra:$n" ;; esac
done
report "memory stanzas are exactly the case labels of cmd_memory (it has no list variable: read from its source)" "$out"
out=""
while IFS= read -r line; do
  set -- $line
  primary="$1"
  handler="$2"
  [ "$handler" = "cmd_$(printf '%s' "$primary" | /usr/bin/tr '-' '_')" ] || continue
  for group in $(options_of "$handler"); do
    found=0
    for option in $(printf '%s' "$group" | /usr/bin/tr '|' ' '); do
      spec_options_of "$primary" | /usr/bin/grep -Fxq -- "$option" && found=1
    done
    [ "$found" -eq 1 ] || out="$out $primary:$group"
  done
done <<EOF
$COMMANDS
EOF
report "parser -> spec: every long option a handler's case labels accept is an option: line of its stanza" "$out"
# spec -> parser, wider than the labels: the flag must appear in the handler's source at all, in a case
# label OR in a [ "$1" = --x ] test. LIMIT: a handler that passes its words to another function is
# checked on its own text only, so a flag read two calls down is listed in HELPCMD_SPEC_OK below.
out=""
while IFS= read -r line; do
  set -- $line
  primary="$1"
  handler="$2"
  [ "$handler" = "cmd_$(printf '%s' "$primary" | /usr/bin/tr '-' '_')" ] || continue
  body="$(body_of "$handler")"
  for flag in $(spec_options_of "$primary"); do
    printf '%s\n' "$body" | /usr/bin/grep -q -- "$flag" && continue
    /bin/cat "$LIB"/*.sh | /usr/bin/grep -q -- "$flag" || out="$out $primary:$flag"
  done
done <<EOF
$COMMANDS
EOF
report "spec -> code: no option: line names a flag that appears nowhere in the library" "$out"
# the usage line and the option: lines list the same flags, both ways (long and short)
out="$(/usr/bin/awk '
  function flush(   i, n, t, k) {
    if (name == "") return
    n = split(usage, t, /[][ |<>()"=]+/)
    for (i = 1; i <= n; i++) if (t[i] ~ /^--?[a-zA-Z][a-zA-Z-]*$/) uf[t[i]] = 1
    for (k in uf) if (!(k in of)) printf " %s: usage has %s, no option: line;", name, k
    for (k in of) if (!(k in uf)) printf " %s: option %s not in usage;", name, k
    delete uf; delete of
  }
  /^command: / { flush(); usage = ""; name = substr($0, 10); sub(/,.*/, "", name); next }
  /^usage: / { usage = substr($0, 8); next }
  /^option: / {
    s = substr($0, 9); k = index(s, " | "); if (k > 0) s = substr(s, 1, k - 1)
    m = split(s, a, /, */)
    for (i = 1; i <= m; i++) { sub(/ .*/, "", a[i]); of[a[i]] = 1 }
  }
  END { flush() }' "$SPEC")"
report "every stanza: each option: flag is in its usage line and each flag of the usage line has an option: line" "$out"
# short flags the parsers accept (case labels like  --yes | -y)  or  -d) ) are option: lines too
out=""
while IFS= read -r line; do
  set -- $line
  primary="$1"
  handler="$2"
  [ "$handler" = "cmd_$(printf '%s' "$primary" | /usr/bin/tr '-' '_')" ] || continue
  for flag in $(body_of "$handler" | /usr/bin/awk '/^ +[-a-zA-Z_=*| ]+\)/ {
      labels = $0; sub(/\).*/, "", labels); count = split(labels, label, /[ |]+/)
      for (i = 1; i <= count; i++) if (label[i] ~ /^-[a-zA-Z]$/) print label[i] }' | /usr/bin/sort -u); do
    spec_options_of "$primary" | /usr/bin/grep -Fxq -- "$flag" || out="$out $primary:$flag"
  done
done <<EOF
$COMMANDS
EOF
report "parser -> spec: every short flag a handler's case labels accept is an option: line" "$out"
report "no stanza holds placeholder text" "$(/usr/bin/grep -nEi 'one of these|TODO|TBD|FIXME|placeholder|lorem' "$SPEC" | /usr/bin/head -3)"
spec_value_of() { /usr/bin/awk -v f="$1" '/^option: / && index($0, "option: " f " ") == 1 { s = substr($0, 9 + length(f) + 1); sub(/ \|.*/, "", s); print s; exit }' "$SPEC"; }
out=""
for key in lead-permissions worker-permissions worker-spawn; do
  want="$(/usr/bin/awk -v k="policy $key" '$0 == "command: " k { f = 1; next } f && /^usage: / { s = $0; sub(/^.*\[/, "", s); sub(/\].*/, "", s); print s; exit }' "$SPEC")"
  [ -n "$want" ] && [ "$(spec_value_of "--$key")" = "$want" ] || out="$out --$key:$(spec_value_of "--$key")!=$want"
done
report "start: the values of --lead-permissions, --worker-permissions and --worker-spawn are the policy's own" "$out"
report "the spec header says help is answered before --team is checked" "$(/usr/bin/grep -q 'wrong --team' "$SPEC" || echo " no note in the header")"

echo "== one run per command: --help, -h, help <command>"
for c in $NAMES; do
  run_tc "$WORK/repo" "$c" --help
  printf '%s\n' "$OUT" >"$WORK/out/$c.help"
  printf '%s\n' "$RC" >"$WORK/out/$c.rc"
  run_tc "$WORK/repo" "$c" -h
  printf '%s\n' "$OUT" >"$WORK/out/$c.h"
  run_tc "$WORK/repo" help "$c"
  printf '%s\n' "$OUT" >"$WORK/out/$c.helpcmd"
  printf '%s\n' "$RC" >"$WORK/out/$c.helprc"
done
run_tc "$WORK/repo" help
FULL="$OUT"
FULL_LINES="$(lines "$FULL")"
report "teamctl help prints the full help (more than 150 lines)" "$([ "$FULL_LINES" -gt 150 ] || echo " $FULL_LINES lines")"
out="" long="" unk="" wrong="" same="" dash="" hrc=""
for c in $NAMES; do
  rc="$(/bin/cat "$WORK/out/$c.rc")"
  txt="$(/bin/cat "$WORK/out/$c.help")"
  [ "$rc" -eq 0 ] || out="$out $c(rc=$rc)"
  { [ "$rc" -eq 0 ] && [ "$(lines "$txt")" -le 60 ]; } || long="$long $c(rc=$rc,$(lines "$txt")l)"
  printf '%s\n' "$txt" | /usr/bin/grep -qi "unknown option" && unk="$unk $c"
  printf '%s\n' "$txt" | /usr/bin/head -1 | /usr/bin/grep -q "^usage: teamctl " || wrong="$wrong $c"
  [ "$(/bin/cat "$WORK/out/$c.helprc")" -eq 0 ] || hrc="$hrc $c"
  [ "$(/bin/cat "$WORK/out/$c.helpcmd")" = "$txt" ] || same="$same $c"
  [ "$(/bin/cat "$WORK/out/$c.h")" = "$txt" ] || dash="$dash $c"
done
report "every public command: <command> --help exits 0" "$out"
report "every public command: <command> --help is a text of at most 60 lines (not the full help)" "$long"
report "no command answers --help with 'unknown option' (issue #112: mail, done)" "$unk"
report "every public command: the first line of its --help is 'usage: teamctl ...'" "$wrong"
report "teamctl help <command> exits 0 for every public command" "$hrc"
report "teamctl help <command> prints exactly what <command> --help prints" "$same"
report "-h is --help for every public command" "$dash"
report "issue #101: teamctl help start is short, and not the whole help" "$([ "$(lines "$(/bin/cat "$WORK/out/start.helpcmd")")" -le 60 ] || echo " too long")"
for pair in "workers status" "notices inbox" "open attach"; do
  set -- $pair
  [ "$(/bin/cat "$WORK/out/$1.help")" = "$(/bin/cat "$WORK/out/$2.help")" ] || out2="${out2:-} $1!=$2"
done
report "aliases print their command's help: workers = status, notices = inbox, open = attach" "${out2:-}"

echo "== sub-commands and unknown words"
out=""
for sub in $(for s in $CTO_SUBS; do printf 'cto:%s\n' "$s"; done; for k in $POLICY_KEYS_CODE preset; do printf 'policy:%s\n' "$k"; done; for s in $MEMORY_SUBS; do printf 'memory:%s\n' "$s"; done); do
  c="${sub%%:*}" s="${sub#*:}"
  run_tc "$WORK/repo" "$c" "$s" --help
  a="$OUT"
  rc1=$RC
  run_tc "$WORK/repo" help "$c" "$s"
  { [ "$rc1" -eq 0 ] && [ "$RC" -eq 0 ] && [ "$OUT" = "$a" ] && printf '%s\n' "$(first_line "$a")" | /usr/bin/grep -q "^usage: teamctl $c \[\?$s" && [ "$(lines "$a")" -le 40 ]; } || out="$out [$c $s rc=$rc1/$RC]"
done
report "every cto, policy and memory sub-command: <cmd> <sub> --help and help <cmd> <sub> agree, short, exit 0" "$out"
run_tc "$WORK/repo" cto nosuch --help
report "cto nosuch --help: rc 64, names the bad sub-command, not the full help" "$({ [ "$RC" -eq 64 ] && printf '%s' "$OUT" | /usr/bin/grep -q "unknown cto sub-command: nosuch" && [ "$(lines "$OUT")" -le 3 ]; } || echo " rc=$RC")"
run_tc "$WORK/repo" nosuch --help
report "nosuch --help: rc 64 and 'unknown command: nosuch', not the full help" "$({ [ "$RC" -eq 64 ] && printf '%s' "$OUT" | /usr/bin/grep -q "unknown command: nosuch" && [ "$(lines "$OUT")" -le 3 ]; } || echo " rc=$RC")"
run_tc "$WORK/repo" help nosuch
report "help nosuch: rc 64 and 'unknown command: nosuch', not the full help" "$({ [ "$RC" -eq 64 ] && printf '%s' "$OUT" | /usr/bin/grep -q "unknown command: nosuch" && [ "$(lines "$OUT")" -le 3 ]; } || echo " rc=$RC")"
out=""
for words in "send lead" "start x" "task t1 t2"; do
  run_tc "$WORK/repo" help $words
  { [ "$RC" -eq 64 ] && printf '%s' "$OUT" | /usr/bin/grep -q "too many words" && ! printf '%s' "$OUT" | /usr/bin/grep -q "unknown" && [ "$(lines "$OUT")" -le 3 ]; } || out="$out [$words rc=$RC]"
done
report "help <command> <word> for a command without sub-commands: rc 64, 'too many words' (not 'sub-command')" "$out"
out=""
# t93: a command with no positional word refuses a stray one with 64 'too many words', before it does anything
for words in "status stray" "workers stray" "teams stray" "dashboard stray" "panes stray" "attach stray" "open stray" "worktrees stray" "doctor stray" "models stray" "ledger stray" "bar stray" "approvals stray" "restore stray" "prune stray" "reclaim stray" "finish stray" "destroy stray" "metrics stray" "version stray" "--version stray" "-V stray" "status --json stray" "teams --json stray" "dashboard --interval 3 stray" "metrics --since 2026-01-01 stray"; do
  # shellcheck disable=SC2086
  run_tc "$WORK/repo" $words
  { [ "$RC" -eq 64 ] && printf '%s' "$OUT" | /usr/bin/grep -q "too many words" && [ "$(lines "$OUT")" -le 3 ]; } || out="$out [$words rc=$RC]"
done
report "t93: a stray word after a command with no positional word: rc 64, 'too many words'" "$out"
run_tc "$WORK/repo" version
report "t93: version alone still prints the version, rc 0" "$({ [ "$RC" -eq 0 ] && printf '%s' "$OUT" | /usr/bin/grep -q "^teamctl "; } || echo " rc=$RC")"
out=""
for words in "--version -- stray" "teams -- stray" "status -- stray" "dashboard --once -- stray"; do
  # shellcheck disable=SC2086
  run_tc "$WORK/repo" $words
  { [ "$RC" -eq 64 ] && printf "%s" "$OUT" | /usr/bin/grep -q "too many words" && [ "$(lines "$OUT")" -le 3 ]; } || out="$out [$words rc=$RC]"
done
report "t94: a word after -- is a stray word too: rc 64" "$out"
run_tc "$WORK/repo" tasks lead
report "t94: tasks <role> is not refused by the stray-word rule" "$(printf "%s" "$OUT" | /usr/bin/grep -q "too many words" && echo " refused: $OUT")"
run_tc "$WORK/repo" layout tiled
report "t94: layout <name> is not refused by the stray-word rule" "$(printf "%s" "$OUT" | /usr/bin/grep -q "too many words" && echo " refused: $OUT")"
run_tc "$WORK/repo" help teams
report "t94: help <command> still prints that command help, rc 0" "$({ [ "$RC" -eq 0 ] && printf "%s" "$OUT" | /usr/bin/grep -q "teamctl teams"; } || echo " rc=$RC")"
run_tc "$WORK/repo" teams --help
report "t94: teams --help still works, rc 0" "$({ [ "$RC" -eq 0 ] && printf "%s" "$OUT" | /usr/bin/grep -q "teamctl teams"; } || echo " rc=$RC")"
run_tc "$WORK/repo" --version
report "t94: --version alone prints the version, rc 0" "$({ [ "$RC" -eq 0 ] && printf "%s" "$OUT" | /usr/bin/grep -q "^teamctl "; } || echo " rc=$RC")"
run_tc "$WORK/repo" dashboard --once --full
report "t94: dashboard --once --full is not refused by the stray-word rule" "$(printf "%s" "$OUT" | /usr/bin/grep -q "too many words" && echo " refused: $OUT")"
out=""
for words in "teams stray" "status stray"; do
  SO="$(cd "$WORK/repo" && env -u TEAM_ROLE -u BEADS_ACTOR -u WOLFMUX_IDENTITY -u WOLFMUX_TEAM -u TMUX_PANE -u BEADS_DIR HOME="$WORK/home" WOLFMUX_HOME="${HC_HOME:-$REPO/config/wolfmux}" WOLFMUX_DATA="$WORK/data" WOLFMUX_TMUX_SOCKET="hc-$$" WOLFMUX_LEGACY_SOCKET="hco-$$" NO_COLOR=1 /usr/bin/perl -e "alarm 20; exec @ARGV" "${HC_TEAMCTL:-$TEAMCTL}" $words </dev/null 2>/dev/null)"
  [ -z "$SO" ] || out="$out [$words printed: $SO]"
done
report "t94: a refused command prints nothing on stdout (teams stray, status stray)" "$out"
out=""
for flag in --help -h; do
  run_tc "$WORK/repo" help "$flag"
  { [ "$RC" -eq 0 ] && [ "$(first_line "$OUT")" = "usage: teamctl help [<command> [<sub-command>]]" ] && [ "$(lines "$OUT")" -le 10 ]; } || out="$out [help $flag rc=$RC]"
done
report "help --help and help -h print the help of help, not the full help" "$out"
for c in _deliver _rotate-run _complete; do
  run_tc "$WORK/repo" $c --help
  report "internal command $c --help prints no help" "$(printf '%s' "$OUT" | /usr/bin/grep -q "^usage: teamctl\|unknown command" && echo " printed help or 'unknown command'")"
done
for c in broadcast message-history; do
  run_tc "$WORK/repo" $c --help
  report "removed command $c --help keeps its own 'not a teamctl command' answer, rc 64" "$({ [ "$RC" -eq 64 ] && printf '%s' "$OUT" | /usr/bin/grep -q "is not a teamctl command"; } || echo " rc=$RC")"
done

echo "== where the scan stops: guards, behaviour unchanged"
run_tc "$WORK/repo" send lead --help
report "send lead --help: not help (the word after the command is lead)" "$(printf '%s' "$OUT" | /usr/bin/grep -q '^usage: teamctl send' && echo " printed send help")"
run_tc "$WORK/repo" note t1 --help
report "note t1 --help: not help" "$(printf '%s' "$OUT" | /usr/bin/grep -q '^usage: teamctl note' && echo " printed note help")"
run_tc "$WORK/repo" heavy ls --help
report "heavy ls --help: the --help belongs to ls (not teamctl's help)" "$(printf '%s' "$OUT" | /usr/bin/grep -q '^usage: teamctl heavy' && echo " printed heavy help")"
run_tc "$WORK/repo" run -- true --help
report "run -- true --help: not help" "$(printf '%s' "$OUT" | /usr/bin/grep -q '^usage: teamctl run' && echo " printed run help")"
run_tc "$WORK/repo" --team --help
report "--team --help: --help is the team name (an error), not help" "$(printf '%s' "$OUT" | /usr/bin/grep -q '^usage: teamctl' && echo " printed help")"
run_tc "$WORK/repo" --project --help
report "--project --help: --help is the project name, not help" "$(printf '%s' "$OUT" | /usr/bin/grep -q '^usage: teamctl' && echo " printed help")"
run_tc "$WORK/repo" send lead -- --help
report "send lead -- --help: after -- a word --help is text" "$(printf '%s' "$OUT" | /usr/bin/grep -q '^usage: teamctl send' && echo " printed help")"
run_tc "$WORK/repo" policy lead-model value --help
report "policy lead-model value --help: only the word right after the sub-command counts" "$(printf '%s' "$OUT" | /usr/bin/grep -q '^usage: teamctl policy' && echo " printed help")"

echo "== --help never runs the command, needs no gate, no repository"
/bin/rm -rf "$WORK/data" && mkdir -p "$WORK/data"
for c in $NAMES; do run_tc "$WORK/repo" "$c" --help; done
for sub in "cto start" "cto grant" "policy lead-model" "memory enable"; do
  run_tc "$WORK/repo" $sub --help
done
written="$(cd "$WORK/data" && /usr/bin/find . -type f 2>/dev/null | /usr/bin/head -5 | /usr/bin/tr '\n' ' ')"
report "after --help for every command nothing is written to the data directory" "${written:+ $written}"
run_tc "$WORK/repo" run --help
report "run --help is not run as a command (it was: rc 127)" "$([ "$RC" -ne 127 ] || echo " rc=127")"
run_tc "$WORK/repo" stop --help
report "stop --help is not read as a role name (it was: invalid role)" "$(printf '%s' "$OUT" | /usr/bin/grep -q "invalid role" && echo " invalid role")"
out=""
for c in approve deny decide verify accept reopen close destroy restore finish heavy; do
  run_as nobody-here "$WORK/repo" "$c" --help
  [ "$RC" -eq 0 ] || out="$out $c(rc=$RC)"
done
report "a caller who may not run the command (a claimed role, not in its pane) still gets --help, rc 0" "$out"
out=""
for c in start spawn task done mail send policy cto status teams doctor; do
  run_tc "$WORK/norepo" "$c" --help
  [ "$RC" -eq 0 ] || out="$out $c(rc=$RC)"
done
report "outside a git repository --help works (rc 0)" "$out"
run_tc "$WORK/norepo" help start
report "outside a git repository help <command> works" "$([ "$RC" -eq 0 ] || echo " rc=$RC")"
run_tc "$WORK/norepo" --team nosuchteam start --help
report "--team <unknown> before the command does not stop --help" "$([ "$RC" -eq 0 ] || echo " rc=$RC")"
run_tc "$WORK/norepo" --project /nonexistent start --help
report "--project <unknown> before the command does not stop --help" "$([ "$RC" -eq 0 ] || echo " rc=$RC")"

echo "== install: the spec ships, and a missing one stops with 78"
DEST="$WORK/inst"
env PATH="$PATH:/opt/homebrew/bin:/usr/local/bin" WOLFMUX_INSTALL_HOME="$DEST" WOLFMUX_TMUX_SOCKET="hc-i-$$" WOLFMUX_LEGACY_SOCKET="hco-i-$$" \
  "$REPO/install.sh" --no-path --no-codex-rules --no-notifier-app >"$WORK/install.log" 2>&1
report "install.sh puts help/commands.spec into ~/.config/wolfmux/help/" "$([ -s "$DEST/.config/wolfmux/help/commands.spec" ] || echo " not installed: $(/usr/bin/tail -n 4 "$WORK/install.log" | /usr/bin/tr '\n' '|')")"
out="$(cd "$WORK/repo" && env -u TEAM_ROLE -u BEADS_ACTOR -u WOLFMUX_IDENTITY -u WOLFMUX_TEAM -u TMUX_PANE -u BEADS_DIR -u WOLFMUX_HOME HOME="$DEST" WOLFMUX_DATA="$WORK/data" WOLFMUX_TMUX_SOCKET="hc-i-$$" "$DEST/bin/teamctl" help start 2>/dev/null)"
report "the installed teamctl prints help start from the installed spec" "$(printf '%s' "$out" | /usr/bin/head -1 | /usr/bin/grep -q '^usage: teamctl start' || echo " ${out%%$'\n'*}")"
/bin/rm -rf "$WORK/nospec" && /bin/mkdir -p "$WORK/nospec" && /bin/cp -R "$REPO/config/wolfmux/." "$WORK/nospec/" && /bin/rm -rf "$WORK/nospec/help"
HC_HOME="$WORK/nospec" run_tc "$WORK/repo" start --help
report "a missing spec: exit 78 and 'missing <path>' (like a missing library)" "$({ [ "$RC" -eq 78 ] && printf '%s' "$OUT" | /usr/bin/grep -q "missing .*commands.spec"; } || echo " rc=$RC ${OUT%%$'\n'*}")"
HC_HOME="$WORK/nospec" run_tc "$WORK/repo" version
report "a missing spec does not stop a command that is not asking for help (version still runs)" "$([ "$RC" -eq 0 ] || echo " rc=$RC")"
report "uninstall.sh removes ~/.config/wolfmux as a whole, so help/ goes with it" "$(/usr/bin/grep -q 'rm -rf "$CONF_DIR"' "$REPO/uninstall.sh" || echo " uninstall.sh no longer removes CONF_DIR as a whole: add the help dir")"

echo "== one source: a change in the spec changes what the user reads"
/bin/rm -rf "$WORK/mut" && /bin/mkdir -p "$WORK/mut" && /bin/cp -R "$REPO/config/wolfmux/." "$WORK/mut/"
/usr/bin/sed -i '' 's/^option: --no-attach, -d | .*/option: --no-attach, -d | MUTATED-DESCRIPTION-XYZ/' "$WORK/mut/help/commands.spec"
HC_HOME="$WORK/mut" run_tc "$WORK/repo" start --help
report "mutation: changing one option description in the spec changes 'start --help'" "$(printf '%s' "$OUT" | /usr/bin/grep -q MUTATED-DESCRIPTION-XYZ || echo " not seen")"
HC_HOME="$WORK/mut" run_tc "$WORK/repo" help start
report "mutation: ... and 'help start'" "$(printf '%s' "$OUT" | /usr/bin/grep -q MUTATED-DESCRIPTION-XYZ || echo " not seen")"
HC_HOME="$WORK/mut" run_tc "$WORK/repo" help
report_pending 3 "mutation: ... and the full help ('teamctl help')" "$(printf '%s' "$OUT" | /usr/bin/grep -q MUTATED-DESCRIPTION-XYZ || echo " not seen")"
HC_HOME="$WORK/mut" run_tc "$WORK/repo" _complete -- start --no
report_pending 4 "mutation: ... and the shell completion (_complete -- start --no)" "$(printf '%s' "$OUT" | /usr/bin/grep -q MUTATED-DESCRIPTION-XYZ || echo " not seen")"
report_pending 5 "mutation: ... and the generated docs block (tools/gen-usage-table)" "$([ -x "$REPO/tools/gen-usage-table" ] && HC_HOME="$WORK/mut" "$REPO/tools/gen-usage-table" 2>/dev/null | /usr/bin/grep -q MUTATED-DESCRIPTION-XYZ || echo " no generator or not seen")"

echo "== steps 3-5: the other copies are gone"
usage_body="$(/usr/bin/awk '/^usage\(\) \{/ { inside = 1; next } inside && /^}/ { exit } inside { print }' "$TEAMCTL")"
report_pending 3 "bin/teamctl usage() has no heredoc: it prints the spec (it may not regrow text)" "$(printf '%s\n' "$usage_body" | /usr/bin/grep -q "<<" && echo " usage() still holds a heredoc of $(lines "$usage_body") lines")"
report_pending 4 "completion.sh has no literal option lists (complete_options / complete_first_word read the spec)" "$(/usr/bin/grep -q 'options="--' "$LIB/completion.sh" && echo " options=\"--...\" lists in completion.sh")"
out=""
for c in $NAMES; do
  run_tc "$WORK/repo" _complete -- ""
  desc="$(printf '%s\n' "$OUT" | /usr/bin/awk -F'\t' -v c="$c" '$1 == c { print $2 }')"
  [ -n "$desc" ] || continue
  printf '%s\n' "$(/bin/cat "$WORK/out/$c.help")" | /usr/bin/grep -qF -- "$desc" || out="$out $c"
  break
done
report_pending 4 "the description completion gives for a command is in that command's --help (first command checked)" "$out"
out=""
for c in $NAMES; do
  head1="$(/usr/bin/sed -n 1p "$WORK/out/$c.help" | /usr/bin/sed 's/^usage: //')"
  printf '%s\n' "$FULL" | /usr/bin/grep -qF -- "$head1" || out="$out $c"
done
report_pending 3 "the usage line of every command's --help is in the full help too" "$out"
dups="$(/usr/bin/grep -o '^| `teamctl [a-z-]* \[\?<\?[a-z]*' "$REPO/docs/USAGE.md" | /usr/bin/sort | /usr/bin/uniq -d | /usr/bin/tr '\n' ';')"
report_pending 5 "docs/USAGE.md has no command row twice (the table is generated from the spec)" "${dups:+ $dups}"

echo
echo "helpcmd: $passed passed, $failed failed, $pending waiting for later build steps"
[ "$failed" -eq 0 ]
