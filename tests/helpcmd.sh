#!/bin/bash
# helpcmd.sh — per-command help (issue #58 and the help half of #68), design stage 1.
#
# Wanted: `teamctl <command> --help` and `teamctl help <command>` print only that command's
# usage and options, for EVERY public command and sub-command; the run never executes the
# command, never writes anything, needs no gate and no repository; and the full help, the
# per-command help and the shell completion cannot drift apart.
#
# These checks FAIL on v1.29.2 (that is the point of stage 1). The build makes them pass.
# Nothing of yours is read or written: a throwaway HOME, data directory, tmux socket,
# repository and a caller with no team role. No tmux server is started, no network.
#
#   tests/helpcmd.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
TEAMCTL="$REPO/bin/teamctl"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/hc-XXXXXX")"
trap '/bin/rm -rf "$WORK"' EXIT
mkdir -p "$WORK/home" "$WORK/data" "$WORK/repo" "$WORK/norepo"
(cd "$WORK/repo" && git init -q . && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m init) >/dev/null 2>&1

# run_tc <dir> <args...> — teamctl as a caller with no team role (a plain terminal), in a throwaway
# world. Output and exit code come back as OUT and RC. Limit: 20 s.
OUT="" RC=0
run_tc() {
  local dir="$1"
  shift
  OUT="$(cd "$dir" && env -u TEAM_ROLE -u BEADS_ACTOR -u WOLFMUX_IDENTITY -u WOLFMUX_TEAM -u TMUX_PANE -u BEADS_DIR \
    HOME="$WORK/home" WOLFMUX_HOME="$REPO/config/wolfmux" WOLFMUX_DATA="$WORK/data" \
    WOLFMUX_TMUX_SOCKET="hc-$$" WOLFMUX_LEGACY_SOCKET="hco-$$" NO_COLOR=1 \
    /usr/bin/perl -e 'alarm 20; exec @ARGV' "$TEAMCTL" "$@" </dev/null 2>&1)"
  RC=$?
}
# run_as <role> <dir> <args...> — the same, but the process CLAIMS a role it does not run in
# (a caller who may not run the command: the gates say 77 for it)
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
report() { # <description> <missing items>
  if [ -z "$2" ]; then
    passed=$((passed + 1))
    printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1))
    printf '  FAIL  %s\n        missing:%s\n' "$1" "$2"
  fi
}
lines() { printf '%s\n' "$1" | /usr/bin/wc -l | /usr/bin/tr -d ' '; }

# --- what exists, read from the code (same method as tests/docs.sh) ---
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
options_of() {
  /bin/cat "$REPO"/config/wolfmux/lib/*.sh | /usr/bin/awk -v fn="$1" '
    $0 ~ "^" fn "\\(\\) \\{" { inside = 1; next }
    inside && /^}/ { exit }
    inside && /^ +[^()$"#]*--[a-z][^()$"#]*\)/ {
      if ($0 ~ /\) *die_usage /) next
      labels = $0; sub(/\).*/, "", labels)
      count = split(labels, label, /[ |]+/)
      group = ""
      for (i = 1; i <= count; i++) if (label[i] ~ /^--[a-z]/) { sub(/=.*/, "", label[i]); group = group (group == "" ? "" : "|") label[i] }
      if (group != "") print group
    }' | /usr/bin/sort -u
}
COMMANDS="$(public_commands)"
NAMES="$(printf '%s\n' "$COMMANDS" | /usr/bin/awk '{ for (i = 1; i <= NF; i++) if (i != 2) print $i }' | /usr/bin/sort -u)"
[ -n "$NAMES" ] || { echo "no commands found in $TEAMCTL"; exit 2; }

echo "== help in full, for a baseline"
run_tc "$WORK/repo" help
FULL="$OUT"
FULL_LINES="$(lines "$FULL")"
report "teamctl help prints the full help (more than 150 lines)" "$([ "$FULL_LINES" -gt 150 ] || echo " $FULL_LINES lines")"

echo "== teamctl <command> --help: only that command, exit 0, in a repository"
out="" long="" unk="" wrong=""
for c in $NAMES; do
  run_tc "$WORK/repo" "$c" --help
  [ "$RC" -eq 0 ] || out="$out $c(rc=$RC)"
  { [ "$RC" -eq 0 ] && [ "$(lines "$OUT")" -le 40 ]; } || long="$long $c(rc=$RC,$(lines "$OUT")l)"
  printf '%s\n' "$OUT" | /usr/bin/grep -qi "unknown option" && unk="$unk $c"
  printf '%s\n' "$OUT" | /usr/bin/grep -q "teamctl $c\|teamctl.* $c" || wrong="$wrong $c"
done
report "every public command: <command> --help exits 0" "$out"
report "every public command: <command> --help is a text of at most 40 lines (not the full help)" "$long"
report "no command answers --help with 'unknown option' (issue #68: mail, done)" "$unk"
report "every public command: its --help names the command in a usage line" "$wrong"

echo "== teamctl help <command> is the same text"
out="" same=""
for c in $NAMES; do
  run_tc "$WORK/repo" "$c" --help
  a="$OUT"
  run_tc "$WORK/repo" help "$c"
  [ "$RC" -eq 0 ] || out="$out $c(rc=$RC)"
  { [ "$OUT" = "$a" ] && [ "$(lines "$OUT")" -le 40 ] && [ "$(lines "$OUT")" -lt "$FULL_LINES" ]; } || same="$same $c"
done
report "teamctl help <command> exits 0 for every public command" "$out"
report "teamctl help <command> prints exactly what <command> --help prints (a short text, not the full help)" "$same"
run_tc "$WORK/repo" help start
report "issue #58: teamctl help start is not the whole help" "$([ "$(lines "$OUT")" -lt "$FULL_LINES" ] && [ "$(lines "$OUT")" -le 40 ] || echo " $(lines "$OUT") lines of $FULL_LINES")"
run_tc "$WORK/repo" help no-such-command
report "teamctl help <unknown> exits 64 and says so (it printed the full help, rc 0)" "$([ "$RC" -eq 64 ] && printf '%s' "$OUT" | /usr/bin/grep -q "unknown command" || echo " rc=$RC")"

echo "== sub-commands: cto, policy, memory, store"
out=""
for sub in "cto start" "cto grant" "cto revoke" "cto request" "cto projects" "cto ledger" "cto digest" "cto page" "cto tidy" "cto attach" \
  "policy lead-model" "policy worker-permissions" "policy preset" "memory enable" "memory adopt" "store"; do
  # shellcheck disable=SC2086
  run_tc "$WORK/repo" $sub --help
  first="${sub%% *}" second="${sub#* }"
  [ "$RC" -eq 0 ] && printf '%s\n' "$OUT" | /usr/bin/grep -q "$second" && [ "$(lines "$OUT")" -le 40 ] || out="$out [$sub rc=$RC]"
done
report "<command> <sub-command> --help exits 0 and is about that sub-command" "$out"
run_tc "$WORK/repo" cto --help
report "teamctl cto --help exits 0 and lists every cto sub-command" "$([ "$RC" -eq 0 ] || printf ' rc=%s' "$RC")$(for s in start grant revoke request projects ledger digest page tidy attach; do printf '%s\n' "$OUT" | /usr/bin/grep -q "$s" || printf ' %s' "$s"; done)"
run_tc "$WORK/repo" help cto grant
report "teamctl help cto grant is the short text of cto grant (not the full help)" "$({ [ "$RC" -eq 0 ] && [ "$(lines "$OUT")" -le 40 ] && printf '%s' "$OUT" | /usr/bin/grep -q grant; } || echo " rc=$RC lines=$(lines "$OUT")")"

echo "== --help never runs the command"
/bin/rm -rf "$WORK/data" && mkdir -p "$WORK/data"
for c in $NAMES; do run_tc "$WORK/repo" "$c" --help; done
for sub in "cto start" "cto grant" "policy lead-model" "memory enable"; do
  # shellcheck disable=SC2086
  run_tc "$WORK/repo" $sub --help
done
written="$(cd "$WORK/data" && /usr/bin/find . -type f 2>/dev/null | /usr/bin/head -5 | /usr/bin/tr '\n' ' ')"
report "after --help for every command nothing is written to the data directory" "${written:+ $written}"
run_tc "$WORK/repo" run --help
report "run --help is not run as a command (127: command not found)" "$([ "$RC" -ne 127 ] || echo " rc=127")"
run_tc "$WORK/repo" stop --help
report "stop --help is not read as a role name ('invalid role')" "$(printf '%s' "$OUT" | /usr/bin/grep -q "invalid role" && echo " invalid role")"

echo "== no gate, no repository"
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
run_tc "$WORK/repo" note t1 -- --help
report "guard: after -- a word --help is text, not a request for help" "$(printf '%s' "$OUT" | /usr/bin/grep -q "^usage: teamctl note" && echo " printed help")"

echo "== one source of truth: full help, per-command help, completion"
# every option the command's parser accepts is in its --help
out=""
while IFS= read -r line; do
  # shellcheck disable=SC2086
  set -- $line
  primary="$1" handler="$2"
  [ "$handler" = "cmd_$(printf '%s' "$primary" | /usr/bin/tr '-' '_')" ] || continue
  run_tc "$WORK/repo" "$primary" --help
  help_text="$OUT"
  for group in $(options_of "$handler"); do
    found=0
    for option in $(printf '%s' "$group" | /usr/bin/tr '|' ' '); do
      printf '%s\n' "$help_text" | /usr/bin/grep -q -- "$option" && found=1
    done
    [ "$found" -eq 1 ] || out="$out $primary:$group"
  done
done <<EOF
$COMMANDS
EOF
report "every option a command's parser accepts is in that command's --help" "$out"
# every option completion offers is in the command's --help (same list, not a copy)
out=""
for c in $NAMES; do
  run_tc "$WORK/repo" "$c" --help
  help_text="$OUT"
  run_tc "$WORK/repo" _complete -- "$c" --
  for option in $(printf '%s\n' "$OUT" | /usr/bin/cut -f1 | /usr/bin/grep '^--' | /usr/bin/grep -v -- '^--team$\|^--project$'); do
    printf '%s\n' "$help_text" | /usr/bin/grep -q -- "$option" || out="$out $c:$option"
  done
done
report "every option _complete offers for a command is in that command's --help" "$out"
# the one-line summary completion shows for a command is the first line of its --help body
out=""
for c in $NAMES; do
  run_tc "$WORK/repo" _complete -- ""
  desc="$(printf '%s\n' "$OUT" | /usr/bin/awk -F'\t' -v c="$c" '$1 == c { print $2 }')"
  [ -n "$desc" ] || continue
  run_tc "$WORK/repo" "$c" --help
  printf '%s\n' "$OUT" | /usr/bin/grep -qF -- "$desc" || out="$out $c"
done
report "the description completion gives for a command appears in that command's --help" "$out"
# the full help contains each per-command help: no command is described only in one of them
out=""
for c in $NAMES; do
  run_tc "$WORK/repo" "$c" --help
  head1="$(printf '%s\n' "$OUT" | /usr/bin/head -1)"
  [ "$RC" -eq 0 ] && [ -n "$head1" ] || { out="$out $c"; continue; }
  printf '%s\n' "$FULL" | /usr/bin/grep -qF -- "$head1" || out="$out $c"
done
report "the first usage line of every command's --help is in the full help too" "$out"
# the docs table must not carry the same command row twice (USAGE.md lists start and policy twice at v1.29.2)
dups="$(/usr/bin/grep -o '^| `teamctl [a-z-]* \[\?<\?[a-z]*' "$REPO/docs/USAGE.md" | /usr/bin/sort | /usr/bin/uniq -d | /usr/bin/tr '\n' ';')"
report "docs/USAGE.md has no command row twice" "${dups:+ $dups}"

echo
echo "helpcmd: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
