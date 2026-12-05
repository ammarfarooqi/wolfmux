#!/bin/bash
# tests/sec3.sh — the third security round (t58): each check reproduces one bypass the review found
# and fails on the code before the fix. Honest standard: agents run as the same macOS user as the
# human, so this is not a sandbox; the bar is "no bypass with one plain command or one environment
# variable, fail closed, tampering visible".
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-sec3.XXXXXX")"
WORK="$(cd -P "$WORK" && pwd -P)"
export WOLFMUX_HOME="$REPO/config/wolfmux" WOLFMUX_DATA="$WORK/data"
unset BASH_ENV ENV WOLFMUX_PEXEC
passed=0
failed=0
check() { # <description> <command string>
  if eval "$2" >"$WORK/last.out" 2>&1; then
    passed=$((passed + 1))
    printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1))
    printf '  FAIL  %s\n' "$1"; [ -z "${SEC3_DEBUG:-}" ] || /bin/cat "$WORK/last.out"
  fi
}
trap '/bin/rm -rf "$WORK"' EXIT

echo "== #2 bash teamctl skips -p; the proofs' tools come from a fixed PATH"
check "bash bin/teamctl: an exported function does not reach it (started again under -p)" \
  '! ( printf() { builtin printf HIJACKED; }; export -f printf; /bin/bash "$REPO/bin/teamctl" version 2>&1 ) | grep -q HIJACKED'
check "the mark set by hand without -p is refused, not looped" \
  'out="$(WOLFMUX_PEXEC=1 /bin/bash "$REPO/bin/teamctl" version 2>&1)"; [ $? -ne 0 ] && printf %s "$out" | grep -q "still without -p"'
/bin/mkdir -p "$WORK/fakebin"
for t in awk ps jq tmux sqlite3 perl stat shasum; do printf '#!/bin/sh\necho FAKE\n' >"$WORK/fakebin/$t"; /bin/chmod +x "$WORK/fakebin/$t"; done
check "a fake tool first on PATH is not the proofs' tool" \
  '( PATH="$WORK/fakebin:$PATH"; . "$WOLFMUX_HOME/lib/provider-env.sh"; . "$WOLFMUX_HOME/lib/common.sh"
     for v in WM_AWK WM_PS WM_JQ WM_TMUX WM_SHASUM WM_PERL WM_STAT; do eval "p=\$$v"; case "$p" in /*) ;; *) exit 1 ;; esac; case "$p" in "$WORK"/*) exit 1 ;; esac; done )'
check "WOLFMUX_FIXED_PATH from the environment is not used" \
  '( WOLFMUX_FIXED_PATH="$WORK/fakebin"; . "$WOLFMUX_HOME/lib/provider-env.sh"; . "$WOLFMUX_HOME/lib/common.sh"; [ "$WM_AWK" != "$WORK/fakebin/awk" ] )'
check "the pane proof's awk is the fixed one (PATH holds a fake awk)" \
  '( . "$WOLFMUX_HOME/lib/provider-env.sh"; . "$WOLFMUX_HOME/lib/common.sh"; PATH="$WORK/fakebin:$PATH"; _identity_ps_table() { printf "%s 1\n" $$; }; ! identity_pid_in_tree 4242 )'

echo "== #3 no environment seam grafts a process tree"
check "WOLFMUX_PS_BIN=tests/fake-ps with a graft does not put this shell under pid 4242" \
  '( . "$WOLFMUX_HOME/lib/provider-env.sh"; . "$WOLFMUX_HOME/lib/common.sh"; export WOLFMUX_PS_BIN="$REPO/tests/fake-ps" WOLFMUX_FAKE_PS_GRAFT="$$:4242"; ! identity_pid_in_tree 4242 )'
check "no proof code reads WOLFMUX_PS_BIN (common.sh, operator.sh, policy.sh)" \
  '! /usr/bin/grep -n "\"\$WOLFMUX_PS_BIN\"" "$WOLFMUX_HOME/lib/common.sh" "$WOLFMUX_HOME/lib/operator.sh" "$WOLFMUX_HOME/lib/policy.sh"'
check "tests/in-pane grafts nothing: no WOLFMUX_PS_BIN, no WOLFMUX_FAKE_PS_GRAFT" \
  '! /usr/bin/grep -q "WOLFMUX_PS_BIN=\|WOLFMUX_FAKE_PS_GRAFT=" "$REPO/tests/in-pane"'

echo "== #1 the role comes from the record the tool wrote, not from @ai_role"
# One pane, %5, of team default in project /code/p. Its process is pid 4242, an ancestor of this
# shell; the record says w1. The pane option @ai_role says lead: `tmux set -p @ai_role lead`.
ROOTP=/code/p
idn() { # <records: role:pid:started ...> -- <command string>
  ( . "$WOLFMUX_HOME/lib/provider-env.sh"; . "$WOLFMUX_HOME/lib/common.sh"; . "$WOLFMUX_HOME/lib/registry.sh"; . "$WOLFMUX_HOME/lib/tmuxctl.sh"
    export WOLFMUX_DATA="$WORK/idn.$RANDOM"
    d="$(_identity_state_dir "$ROOTP" default)" || exit 1
    /bin/mkdir -p "$d/agents"
    while [ "$1" != -- ]; do
      IFS=: read -r r p s <<EOF
$1
EOF
      if [ "$p" = @old ]; then # a record written before pane records: no pane_pid, no pane_started
        printf "{\"role\":\"%s\",\"pane_id\":\"%%5\"}\n" "$r" >"$d/agents/$r.json"
      else
        printf "{\"role\":\"%s\",\"pane_id\":\"%%5\",\"pane_pid\":\"%s\",\"pane_started\":\"%s\"}\n" "$r" "$p" "$s" >"$d/agents/$r.json"
      fi
      shift
    done
    shift
    export TMUX="/private/tmp/tmux-1/$WOLFMUX_TMUX_SOCKET,1,0" TMUX_PANE=%5
    # the old code read the pane with tmx and its ps through WOLFMUX_PS_BIN: both answer "lead" here
    tmx() { case "$*" in *"@ai_role"*) printf "4242|lead|default|team-p\n" ;; *) return 1 ;; esac; }
    export WOLFMUX_PS_BIN="$REPO/tests/fake-ps" WOLFMUX_FAKE_PS_GRAFT="$$:4242"
    _identity_pane_read() { printf "4242|default|%s|team-p\n" "$ROOTP"; }
    _identity_started() { printf "Sat Dec 5 10:00:00 2026\n"; }
    _identity_ps_table() { /bin/ps -axo pid=,ppid=; printf "%s 4242\n" "$$"; }
    eval "$1" )
}
ST="Sat Dec 5 10:00:00 2026"
check "the record's role (w1) is the caller's, whatever @ai_role says (lead)" \
  'idn "w1:4242:$ST" -- "identity_in_own_pane \"\" && [ \"\$IDENTITY_PANE_ROLE\" = w1 ]"'
check "@ai_role lead does not make the worker's pane the lead's" \
  'idn "w1:4242:$ST" -- "! identity_in_own_pane lead"'
check "a pane no record names has no role and is not proven" \
  'idn -- "! identity_in_own_pane \"\" && [ -z \"\$IDENTITY_PANE_ROLE\" ]"'
check "a record whose pid is not the pane's process: refused" \
  'idn "w1:4243:$ST" -- "! identity_in_own_pane w1 && case \"\$IDENTITY_WHY\" in *\"says pid 4243\"*) ;; *) exit 1 ;; esac"'
check "a record whose start time is not the process's: refused" \
  'idn "w1:4242:Fri Dec 4 09:00:00 2026" -- "! identity_in_own_pane w1 && case \"\$IDENTITY_WHY\" in *\"did not start\"*) ;; *) exit 1 ;; esac"'
check "two records naming one pane: refused" \
  'idn "w1:4242:$ST" "lead:4242:$ST" -- "! identity_in_own_pane \"\""'
check "a record from before pane records (no pid): refused, with the restart to run" \
  'idn "w1::" -- "! identity_in_own_pane w1 && case \"\$IDENTITY_WHY\" in *\"restart w1 --continue\"*) ;; *) exit 1 ;; esac"'
check "upgrade: a record with no pane_pid/pane_started key is proven, bound once, one event pane_bound_on_upgrade" \
  'idn "w1:@old" -- "identity_in_own_pane w1 && [ \"\$(\$WM_JQ -r .pane_pid \$d/agents/w1.json)\" = 4242 ] && [ \"\$(\$WM_JQ -r .pane_started \$d/agents/w1.json)\" = \"$ST\" ] &&
     identity_in_own_pane w1 && [ \"\$(grep -c pane_bound_on_upgrade \$d/events.jsonl)\" = 1 ]"'
check "upgrade: no bind when this process is not in the pane (refused, record untouched)" \
  'idn "w1:@old" -- "_identity_ps_table() { /bin/ps -axo pid=,ppid=; }; ! identity_in_own_pane w1 && [ \"\$(\$WM_JQ -r .pane_pid \$d/agents/w1.json)\" = null ] && [ ! -e \$d/events.jsonl ]"'
check "upgrade: no bind when the pane is asked for as another role (lead)" \
  'idn "w1:@old" -- "! identity_in_own_pane lead && [ \"\$(\$WM_JQ -r .pane_pid \$d/agents/w1.json)\" = null ]"'
check "upgrade: a record that HAS the keys (empty pid) is never rebound" \
  'idn "w1::" -- "! identity_in_own_pane w1; [ \"\$(\$WM_JQ -r .pane_pid \$d/agents/w1.json)\" = \"\" ] && [ ! -e \$d/events.jsonl ]"'
check "reg_bind_pane writes pane_id, the pane's pid and that process's start time" \
  '( . "$WOLFMUX_HOME/lib/provider-env.sh"; . "$WOLFMUX_HOME/lib/common.sh"; . "$WOLFMUX_HOME/lib/registry.sh"; . "$WOLFMUX_HOME/lib/tmuxctl.sh"; . "$WOLFMUX_HOME/lib/agents.sh"
     STATE_DIR="$WORK/bind"; /bin/mkdir -p "$STATE_DIR/agents"; printf "{\"role\":\"w1\"}\n" >"$STATE_DIR/agents/w1.json"
     printf "#!/bin/sh\necho %s\n" "$$" >"$WORK/faketmux"; /bin/chmod +x "$WORK/faketmux"; WM_TMUX="$WORK/faketmux"
     reg_bind_pane w1 %9 && [ "$(reg_field w1 pane_id)" = %9 ] && [ "$(reg_field w1 pane_pid)" = "$$" ] &&
       [ "$(reg_field w1 pane_started)" = "$(_identity_started $$)" ] && [ -n "$(reg_field w1 pane_started)" ] )'
check "restart_undone after a failed respawn binds the pane to the process it runs now (not the old pid)" \
  '( . "$WOLFMUX_HOME/lib/provider-env.sh"; . "$WOLFMUX_HOME/lib/common.sh"; . "$WOLFMUX_HOME/lib/registry.sh"; . "$WOLFMUX_HOME/lib/tmuxctl.sh"; . "$WOLFMUX_HOME/lib/agents.sh"
     STATE_DIR="$WORK/undo"; /bin/mkdir -p "$STATE_DIR/agents"; printf "{\"role\":\"w1\",\"pane_id\":\"%%9\",\"pane_pid\":\"1\",\"pane_started\":\"old\"}\n" >"$STATE_DIR/agents/w1.json"
     printf "#!/bin/sh\necho %s\n" "$$" >"$WORK/faketmux2"; /bin/chmod +x "$WORK/faketmux2"; WM_TMUX="$WORK/faketmux2"; RESTART_PREV_RECORD=""
     ( restart_undone w1 sid kept "respawn failed for pane %9" %9 ) >/dev/null 2>&1
     [ "$(reg_field w1 pane_pid)" = "$$" ] && [ "$(reg_field w1 pane_started)" = "$(_identity_started $$)" ] )'

echo "== #4 a delivery policy of ANY team asks the proof; an unknown --team is refused"
pol() { # <default meta json|-> <team a meta json|-> <loaded team> -- <command string>
  ( . "$WOLFMUX_HOME/lib/provider-env.sh"; . "$WOLFMUX_HOME/lib/common.sh"; . "$WOLFMUX_HOME/lib/registry.sh"; . "$WOLFMUX_HOME/lib/policy.sh"
    PROJECT_STATE="$WORK/pol.$RANDOM"; PROJECT_TREES="$PROJECT_STATE.trees"
    /bin/mkdir -p "$PROJECT_STATE/teams/a"
    [ "$1" = - ] || printf "%s\n" "$1" >"$PROJECT_STATE/meta.json"
    [ "$2" = - ] || printf "%s\n" "$2" >"$PROJECT_STATE/teams/a/meta.json"
    team_paths "$3"; shift 4
    cto_exists() { return 1; }
    eval "$1" )
}
check "review-gate on in team default, team zz loaded: the proof is on" \
  'pol "{\"policy_review_gate\":\"on\"}" - zz -- "_policy_human_proof_on"'
check "task-contract on in team a, team default loaded: the proof is on" \
  'pol - "{\"policy_task_contract\":\"require\"}" default -- "_policy_human_proof_on"'
check "a team meta.json jq cannot read counts as on" \
  'pol - "{broken" default -- "_policy_human_proof_on"'
check "every team off and no CTO: no proof (as on 1.28.0)" \
  'pol "{\"policy_review_gate\":\"off\"}" "{\"policy_autonomy\":\"ask\"}" default -- "! _policy_human_proof_on"'
check "no meta.json anywhere and no CTO: no proof" \
  'pol - - zz -- "! _policy_human_proof_on"'
/bin/mkdir -p "$WORK/proj" && git -C "$WORK/proj" init -q 2>/dev/null
check "teamctl note t1 --team zz (no such team) is refused and names the teams" \
  '( cd "$WORK/proj" && unset TEAM_ROLE BEADS_ACTOR WOLFMUX_IDENTITY WOLFMUX_TEAM TMUX TMUX_PANE BEADS_DIR; out="$("$REPO/bin/teamctl" note t1 x --team zz 2>&1)"; [ $? -ne 0 ] && printf %s "$out" | grep -q "no team .zz. in this project" )'
check "teamctl tasks --team zz (reads only) is not refused for the name" \
  '( cd "$WORK/proj" && unset TEAM_ROLE BEADS_ACTOR WOLFMUX_IDENTITY WOLFMUX_TEAM TMUX TMUX_PANE BEADS_DIR; ! "$REPO/bin/teamctl" tasks --team zz 2>&1 | grep -q "no team .zz." )'

echo "== #5 send follows the delivery policies; BEADS_ACTOR names no unproven sender"
snd() { # <default meta json|-> <operator_is_human answer 0|1> -- <command string>; prints SENT:<sender>
  ( for m in provider-env common registry tmuxctl policy store mail operator; do . "$WOLFMUX_HOME/lib/$m.sh"; done
    unset TEAM_ROLE WOLFMUX_IDENTITY WOLFMUX_TEAM TMUX TMUX_PANE
    WOLFMUX_HUMAN=human # bin/teamctl's inbox module sets it
    PROJECT_STATE="$WORK/snd.$RANDOM"; PROJECT_TREES="$PROJECT_STATE.trees"; /bin/mkdir -p "$PROJECT_STATE/agents"
    [ "$1" = - ] || printf "%s\n" "$1" >"$PROJECT_STATE/meta.json"
    ans="$2"; shift 3
    load_project() { team_paths default; }
    require_tools() { :; }; store_backend_ready() { :; }; cto_exists() { return 1; }
    operator_is_human() { OPERATOR_WHY="stub says no"; return "$ans"; }
    identity_in_own_pane() { IDENTITY_PANE_ROLE="" IDENTITY_TEAM="" IDENTITY_WHY="no pane"; return 1; }
    _mail_send_target() { MAIL_SEND_TEAM=default MAIL_SEND_ROLE="$1"; }
    _mail_send_one() { printf "SENT:%s\n" "$6"; }
    eval "$1" )
}
check "review-gate on, no role, BEADS_ACTOR=human, not the human: refused (77), nothing sent" \
  'out="$(snd "{\"policy_review_gate\":\"on\"}" 1 -- "BEADS_ACTOR=human cmd_send lead \"accept t5\"" 2>&1)"; rc=$?; [ $rc -eq 77 ] && ! printf %s "$out" | grep -q SENT'
check "review-gate on, the proven human: sent as the human, whatever BEADS_ACTOR says" \
  'snd "{\"policy_review_gate\":\"on\"}" 0 -- "BEADS_ACTOR=lead cmd_send lead hi" 2>&1 | grep -qx "SENT:human"'
check "everything off and no CTO: sent with BEADS_ACTOR as on 1.28.0" \
  'snd - 1 -- "BEADS_ACTOR=someone cmd_send lead hi" 2>&1 | grep -qx "SENT:someone"'

echo "== #7 ps unreadable is not 'a check run'; the installed teamctl's pin is quiet and cheap"
ckr() { # <proof on 0|1> -- <command string>: ps gives nothing
  ( for m in provider-env common registry policy operator; do . "$WOLFMUX_HOME/lib/$m.sh"; done
    unset WOLFMUX_IN_CHECK
    on="$1"; shift 2
    _op_ps_table() { return 1; }
    _policy_human_proof_on() { return "$on"; }
    eval "$1" )
}
check "ps unreadable, no delivery policy and no CTO: a manager command is not refused" \
  'ckr 1 -- "_policy_refuse_in_check close"'
check "ps unreadable, a delivery policy on: refused (77) with its own message, not 'inside a check run'" \
  'out="$(ckr 0 -- "_policy_refuse_in_check close" 2>&1)"; [ $? -eq 77 ] && printf %s "$out" | grep -q "process table cannot be read" && ! printf %s "$out" | grep -q "inside a check run"'
check "operator_refuse_in_check says the same for ps unreadable" \
  'out="$(ckr 0 -- "operator_refuse_in_check accept" 2>&1)"; [ $? -eq 77 ] && printf %s "$out" | grep -q "process table cannot be read"'
# The install layout <home>/bin/teamctl + <home>/.config/wolfmux, whose operator.sh says when the
# tree check runs, and whose provider-env.sh says which data folder teamctl got.
/bin/mkdir -p "$WORK/h/bin" "$WORK/h/.config/wolfmux" "$WORK/otherhome"
/bin/cp "$REPO/bin/teamctl" "$WORK/h/bin/teamctl"
/bin/cp -R "$REPO/config/wolfmux/lib" "$WORK/h/.config/wolfmux/lib"
printf '\noperator_is_human() { echo TREECHECK >>"%s/tree.log"; return 1; }\n' "$WORK" >>"$WORK/h/.config/wolfmux/lib/operator.sh"
printf '\n[ -z "${SEC3_SHOW_DATA:-}" ] || echo "DATA=$WOLFMUX_DATA" >&2\n' >>"$WORK/h/.config/wolfmux/lib/provider-env.sh"
HP="$(cd "$WORK/h" && pwd -P)"
inst() { /bin/rm -f "$WORK/tree.log"; env -u WOLFMUX_HOME -u WOLFMUX_DATA -u WOLFMUX_PIN_WARNED "$@"; [ ! -f "$WORK/tree.log" ] || echo TREECHECK; }
check "another HOME, nothing asked: no process-tree check" \
  'out="$(inst HOME="$WORK/otherhome" "$WORK/h/bin/teamctl" version 2>&1)"; ! printf %s "$out" | grep -q TREECHECK && printf %s "$out" | grep -q "^teamctl "'
check "... it says so once, and not again in a teamctl it starts (WOLFMUX_PIN_WARNED)" \
  '[ "$(inst HOME="$WORK/otherhome" "$WORK/h/bin/teamctl" version 2>&1 | grep -c "is not used")" = 1 ] && [ "$(inst HOME="$WORK/otherhome" WOLFMUX_PIN_WARNED=1 "$WORK/h/bin/teamctl" version 2>&1 | grep -c "is not used")" = 0 ]'
check "WOLFMUX_HOME asked for: the tree check decides" \
  'inst WOLFMUX_HOME="$WORK/otherhome" "$WORK/h/bin/teamctl" version 2>&1 | grep -q TREECHECK'
check "the pinned home itself: no tree check, no word" \
  'out="$(inst HOME="$HP" "$WORK/h/bin/teamctl" version 2>&1)"; ! printf %s "$out" | grep -q -e TREECHECK -e "is not used"'

echo "== #8 WOLFMUX_DATA is pinned like WOLFMUX_HOME"
check "WOLFMUX_DATA=<empty folder>, not the human: refused with a word, the pinned data is used" \
  '/bin/mkdir -p "$WORK/emptydata"; out="$(inst WOLFMUX_DATA="$WORK/emptydata" SEC3_SHOW_DATA=1 "$WORK/h/bin/teamctl" version 2>&1)"; printf %s "$out" | grep -q "WOLFMUX_DATA=$WORK/emptydata.*is not used" && printf %s "$out" | grep -qx "DATA=$HP/.wolfmux"'
check "another HOME: the data folder is the pinned one, not HOME/.wolfmux" \
  'inst HOME="$WORK/otherhome" SEC3_SHOW_DATA=1 "$WORK/h/bin/teamctl" version 2>&1 | grep -qx "DATA=$HP/.wolfmux"'
check "WOLFMUX_DATA set to the pinned one: kept, no tree check" \
  'out="$(inst HOME="$HP" WOLFMUX_DATA="$HP/.wolfmux" SEC3_SHOW_DATA=1 "$WORK/h/bin/teamctl" version 2>&1)"; printf %s "$out" | grep -qx "DATA=$HP/.wolfmux" && ! printf %s "$out" | grep -q TREECHECK'

echo "== #9 a refused human is told which terminal to use, and the command"
check "the terminals that work and those that do not are constants" \
  '( . "$WOLFMUX_HOME/lib/operator.sh"; for t in Terminal iTerm2 Ghostty Alacritty; do case "$OPERATOR_TERMINALS_OK" in *"$t"*) ;; *) exit 1 ;; esac; done
     for t in "VS Code" Warp WezTerm kitty tmux screen; do case "$OPERATOR_TERMINALS_NOT" in *"$t"*) ;; *) exit 1 ;; esac; done )'
check "a refusal of the human proof says: run <command> from Terminal or iTerm, outside tmux" \
  '( . "$WOLFMUX_HOME/lib/operator.sh"; TEAMCTL_ARGS="close t5 -r x"; _op_ps_table() { return 1; }
     ! operator_is_human && case "$OPERATOR_WHY" in *"run '"'"'teamctl close t5 -r x'"'"' from Terminal or iTerm, outside tmux"*) ;; *) exit 1 ;; esac )'

echo "== #6 a check runs under sandbox-exec: no write to the install or data, no tmux socket"
# A copy of the library as WOLFMUX_HOME (the profile denies writing to it), TMPDIR inside WORK with
# a listening unix socket at TMPDIR/tmux-<uid>/default, and a worktree inside the data folder.
/bin/mkdir -p "$WORK/sb/home" "$WORK/sb/data/wt" "$WORK/sb/tmp/tmux-$(/usr/bin/id -u)"
/bin/cp -R "$REPO/config/wolfmux/lib" "$WORK/sb/home/lib"
SBSOCK="$WORK/sb/tmp/tmux-$(/usr/bin/id -u)/default"
/usr/bin/perl -MIO::Socket::UNIX -e '$s=IO::Socket::UNIX->new(Type=>SOCK_STREAM(),Local=>$ARGV[0],Listen=>5) or die; $SIG{PIPE}="IGNORE"; alarm 120; while($c=$s->accept){close $c}' "$SBSOCK" &
SBPID=$!
disown "$SBPID" 2>/dev/null
trap '/bin/kill $SBPID 2>/dev/null; /bin/rm -rf "$WORK"' EXIT
i=0; while [ ! -S "$SBSOCK" ] && [ $i -lt 50 ]; do /bin/sleep 0.1; i=$((i + 1)); done
sbx() { # <dir> <check command> -- runs one check with checks_run; prints its exit, then its output
  ( export WOLFMUX_HOME="$WORK/sb/home" WOLFMUX_DATA="$WORK/sb/data" TMPDIR="$WORK/sb/tmp"
    unset TMUX_TMPDIR
    . "$WOLFMUX_HOME/lib/provider-env.sh"; . "$WOLFMUX_HOME/lib/common.sh"; . "$WOLFMUX_HOME/lib/checks.sh"
    [ -z "${SBX_NOSANDBOX:-}" ] || CHECKS_SANDBOX=/nonexistent/sandbox-exec
    checks_run "$1" "$("$JQ_BIN" -cn '$ARGS.positional' --args "$2")" "$WORK/sb/r.json"
    echo "RC=$?"; "$JQ_BIN" -r '.[0].tail' "$WORK/sb/r.json" )
}
check "CONTROL: the test socket answers outside a check" \
  '/usr/bin/perl -MIO::Socket::UNIX -e "IO::Socket::UNIX->new(Type=>SOCK_STREAM(),Peer=>\$ARGV[0]) or exit 1" "$SBSOCK"'
check "a check cannot write a file into WOLFMUX_HOME" \
  'sbx "$WORK/sb/data/wt" "echo x >\"$WORK/sb/home/lib/planted.sh\"" | grep -q "^RC=1" && [ ! -e "$WORK/sb/home/lib/planted.sh" ]'
check "a check cannot write into WOLFMUX_DATA" \
  'sbx "$WORK/sb/data/wt" "echo x >\"$WORK/sb/data/planted\"" | grep -q "^RC=1" && [ ! -e "$WORK/sb/data/planted" ]'
check "a check can write in its own folder, a worktree inside the data folder" \
  'sbx "$WORK/sb/data/wt" "echo x >built && cat built" | grep -q "^RC=0" && [ -f "$WORK/sb/data/wt/built" ]'
SBCONN="/usr/bin/perl -MIO::Socket::UNIX -e 'IO::Socket::UNIX->new(Type=>SOCK_STREAM(),Peer=>\$ARGV[0]) or die qq(refused: \$!); print qq(CONNECTED)' '$SBSOCK'"
check "CONTROL: the same command connects when it is not a check" \
  '/bin/bash -c "$SBCONN" | grep -qx CONNECTED'
check "a check cannot connect to a tmux socket under TMPDIR/tmux-<uid> (Operation not permitted)" \
  'out="$(sbx "$WORK/sb/data/wt" "$SBCONN")"; printf %s "$out" | grep -q "^RC=1" && printf %s "$out" | grep -q "refused: Operation not permitted"'
check "sandbox-exec missing: the check runs, and one line says so" \
  'out="$(SBX_NOSANDBOX=1 sbx "$WORK/sb/data/wt" "echo ran" 2>&1)"; printf %s "$out" | grep -q "^RC=0" && [ "$(printf %s "$out" | grep -c "ran without the sandbox")" = 1 ]'

echo
echo "sec3: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
