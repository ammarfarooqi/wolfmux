#!/bin/bash
# kimi-code.sh — the third CLI family (ADR-0041): the kimicode model key, the bin/kimi-code launcher, a
# kimi-code teammate's start (--agent-file, --auto, --continue, the typed kickoff), the family-mismatch
# refusal, and doctor's Kimi Code section.
#
# No model is called. The Kimi Code CLI is a stand-in ($FAKE/kimi) that writes down how it was started
# (its arguments and the provider/Kimi variables it got) and then runs tests/stub-agent, which echoes
# what is typed into its pane. Everything runs in a throwaway HOME, data directory, git repository and
# tmux server (socket wolfmux-test-kimicode-<pid>). Never a real team. Needs tmux, git and jq.
#
#   tests/kimi-code.sh
# No pipefail: checks end in `grep -q`, which closes the pipe early by design.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-kimicode.XXXXXX")"
export HOME="$WORK/home"
/bin/mkdir -p "$HOME"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_BIN_DIR="$REPO/bin"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_TMUX_SOCKET="wolfmux-test-kimicode-$$" WOLFMUX_LEGACY_SOCKET="wolfmux-test-kimicode-old-$$"
export WOLFMUX_CLAUDE_PROJECTS="$WORK/claude-projects" WOLFMUX_CODEX_SESSIONS="$WORK/codex-sessions"
FAKE="$WORK/fake"
export FAKE
/bin/mkdir -p "$FAKE"
# The stand-in for `kimi`: one file per start, named after the role (a test run outside a pane: "none").
/bin/cat >"$FAKE/kimi" <<'EOF'
#!/bin/bash
if [ "${1:-}" = "--version" ]; then echo "2.8.1-fake"; exit 0; fi
log="$FAKE/kimi-${TEAM_ROLE:-none}"
{
  for arg in "$@"; do printf 'ARG %s\n' "$arg"; done
  env | cut -d= -f1 | grep -E '^(KIMI_|ANTHROPIC_|OPENAI_)' | grep -vxE 'KIMI_CODE_TRUST_WORKSPACE|KIMI_CODE_NO_AUTO_UPDATE|KIMI_DISABLE_TELEMETRY' | sed 's/^/ENV /'
  printf 'TRUST %s NOUPDATE %s NOTELEMETRY %s\n' "${KIMI_CODE_TRUST_WORKSPACE:-}" "${KIMI_CODE_NO_AUTO_UPDATE:-}" "${KIMI_DISABLE_TELEMETRY:-}"
} >"$log"
[ -z "${TEAM_ROLE:-}" ] || exec "$REPO/tests/stub-agent" "$@"
EOF
/bin/chmod 755 "$FAKE/kimi"
export REPO
export WOLFMUX_KIMI_CODE_BIN="$FAKE/kimi"
export WOLFMUX_LAUNCHER_ASTRA="$REPO/tests/stub-agent" WOLFMUX_LAUNCHER_OPUS="$REPO/tests/stub-agent"
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_NOTIFY WOLFMUX_SPLASH WOLFMUX_METERED TMUX TMUX_PANE
unset WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_SESSION WOLFMUX_WORKTREE WOLFMUX_BRANCH WOLFMUX_MODEL WOLFMUX_EXTRA_SETTINGS
unset WOLFMUX_FABLE_MODEL WOLFMUX_OPUS_MODEL WOLFMUX_SONNET_MODEL WOLFMUX_HAIKU_MODEL WOLFMUX_MODEL_POLICY CLAUDE_CONFIG_DIR
unset WOLFMUX_KIMI_CODE_MODEL WOLFMUX_KIMICODE_MODEL KIMI_CODE_HOME WOLFMUX_DRY_RUN BEADS_DIR
export WOLFMUX_NOTIFY=off WOLFMUX_SPLASH=off WOLFMUX_KIMI_CODE_READY_MAX=10
teamctl() { "$REPO/tests/in-pane" "$@"; }

passed=0
failed=0
check() { # <description> <command string>
  if (eval "$2") >"$WORK/check.out" 2>&1; then
    passed=$((passed + 1))
    printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1))
    printf '  FAIL  %s\n' "$1"
    cat "$WORK/check.out"
  fi
}
cleanup() {
  tmux -L "$WOLFMUX_TMUX_SOCKET" kill-server >/dev/null 2>&1
  /bin/rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$WOLFMUX_TMUX_SOCKET"
  /bin/rm -rf "$WORK"
}
trap cleanup EXIT

field() { teamctl status --json | jq -r --arg r "$1" --arg f "$2" '.agents[] | select(.role == $r) | .[$f] // ""'; } # <role> <field>
state_dir() { dirname "$(ls -d "$WOLFMUX_DATA"/state/*/meta.json)"; }
started() { # <role>: the stand-in has written down a start of that role
  local i
  for i in $(seq 1 30); do
    [ -s "$FAKE/kimi-$1" ] && return 0
    sleep 0.3
  done
  return 1
}
typed() { # <role> <text>: that text was typed into the role's pane (the stub echoes it)
  local i
  for i in $(seq 1 60); do
    teamctl capture "$1" --all 2>/dev/null | grep -qF -- "$2" && return 0
    sleep 0.5
  done
  return 1
}
dry() { WOLFMUX_DRY_RUN=1 "$@" "$REPO/bin/kimi-code" --auto 2>&1; }

echo "== launcher (bin/kimi-code)"
check "dry run: kimi -m kimi-code/k3.1-pro, the caller's flags after it" \
  'dry env | grep -qF "would exec:      $FAKE/kimi -m kimi-code/k3.1-pro --auto"'
check "dry run: WOLFMUX_KIMI_CODE_MODEL picks another alias" \
  'dry env WOLFMUX_KIMI_CODE_MODEL=kimi-code/k2-turbo | grep -qF -- "-m kimi-code/k2-turbo --auto"'
check "dry run: a WOLFMUX_KIMICODE_MODEL pin in the config file is the default when nobody passes one" \
  'cfg="$WORK/cfg"; /bin/mkdir -p "$cfg"; ln -sfn "$REPO/config/wolfmux/lib" "$cfg/lib"; echo "WOLFMUX_KIMICODE_MODEL=kimi-code/pinned" >"$cfg/config"; dry env WOLFMUX_HOME="$cfg" | grep -qF -- "-m kimi-code/pinned --auto"'
check "dry run: Kimi, Anthropic and OpenAI provider variables are named as scrubbed, none are left" \
  'out="$(dry env KIMI_API_KEY=x KIMI_BASE_URL=x KIMI_MODEL_NAME=x KIMI_MODEL_API_KEY=x ANTHROPIC_API_KEY=x OPENAI_API_KEY=x KIMI_CODE_OAUTH_HOST=x)"; for v in KIMI_API_KEY KIMI_BASE_URL KIMI_MODEL_NAME KIMI_MODEL_API_KEY ANTHROPIC_API_KEY OPENAI_API_KEY KIMI_CODE_OAUTH_HOST; do printf "%s" "$out" | grep "^scrubbed vars:" | grep -qw "$v" || exit 1; done; printf "%s" "$out" | grep -q "^provider env now: (none expected)"'
check "run: the CLI gets none of them, and the trust, no-update and no-telemetry switches set" \
  'env KIMI_API_KEY=x KIMI_MODEL_NAME=x ANTHROPIC_BASE_URL=x OPENAI_API_KEY=x "$REPO/bin/kimi-code" --auto && ! grep -q "^ENV " "$FAKE/kimi-none" && grep -qx "TRUST 1 NOUPDATE 1 NOTELEMETRY 1" "$FAKE/kimi-none" && grep -qx "ARG -m" "$FAKE/kimi-none" && grep -qx "ARG kimi-code/k3.1-pro" "$FAKE/kimi-none"'
check "a missing CLI: a clear error and exit 127" \
  'out="$(env -u WOLFMUX_KIMI_CODE_BIN PATH=/usr/bin:/bin HOME="$WORK/nokimi" "$REPO/bin/kimi-code" 2>&1)"; rc=$?; [ "$rc" -eq 127 ] && printf "%s" "$out" | grep -q "Kimi Code CLI not found"'

echo "== model keys"
lib() { bash -c '. "$WOLFMUX_HOME/lib/provider-env.sh"; . "$WOLFMUX_HOME/lib/common.sh"; '"$1"; }
check "kimicode: Kimi K3.1 Pro through the kimi-code launcher, a family of its own, plan billing, 1M" \
  '[ "$(lib "model_info kimicode && echo \"\$MODEL_ID|\$MODEL_LAUNCHER|\$MODEL_LABEL|\$MODEL_FAMILY|\$MODEL_BILLING|\$MODEL_CONTEXT\"")" = "kimi-code/k3.1-pro|kimi-code|Kimi K3.1 Pro (Kimi Code)|kimi-code|plan|1048576" ]'
check "kimicode:<alias>: any Kimi Code alias, vendor/model, same launcher and family" \
  '[ "$(lib "model_info kimicode:kimi-code/k2-turbo && echo \"\$MODEL_ID|\$MODEL_LAUNCHER|\$MODEL_FAMILY\"")" = "kimi-code/k2-turbo|kimi-code|kimi-code" ]'
check "kimicode:<alias>: nonsense is refused (empty, two slashes, a path climb, shell characters)" \
  'for m in "kimicode:" "kimicode:a/b/c" "kimicode:../x" "kimicode:a;b" "kimicode:a b"; do lib "model_info \"$m\"" && exit 1; done; exit 0'
check "WOLFMUX_KIMICODE_MODEL pins the alias the kimicode key starts on, and says so" \
  '[ "$(WOLFMUX_KIMICODE_MODEL=kimi-code/k9 lib "model_info kimicode && echo \"\$MODEL_ID|\$MODEL_SOURCE\"")" = "kimi-code/k9|pinned in config" ]'
check "WOLFMUX_KIMICODE_MODEL is a key the config file may set" \
  'lib "for k in \$WOLFMUX_CONFIG_KEYS; do echo \$k; done" | grep -qx WOLFMUX_KIMICODE_MODEL'
check "launcher_path: bin/kimi-code, and WOLFMUX_LAUNCHER_KIMICODE overrides it for both forms" \
  '[ "$(lib "launcher_path kimicode")" = "$REPO/bin/kimi-code" ] && [ "$(WOLFMUX_LAUNCHER_KIMICODE=/x lib "launcher_path kimicode:kimi-code/k2")" = "/x" ]'
check "the model list names kimicode and kimicode:<alias>; the kimi provider key is unchanged" \
  'lib "echo \"\$WOLFMUX_MODEL_KEYS\"" | grep -qw "kimicode" && lib "echo \"\$WOLFMUX_MODEL_KEYS\"" | grep -qF "kimicode:<alias>" && [ "$(lib "model_info kimi && echo \"\$MODEL_LAUNCHER|\$MODEL_FAMILY\"")" = "claude-kimi|claude" ]'
check "completion offers kimicode" \
  'lib ". \"\$WOLFMUX_HOME/lib/completion.sh\"; complete_emit() { echo \"\$2\"; }; complete_models \"\"" | grep -qx kimicode'

echo "== a kimi-code teammate"
PROJECT="$WORK/demo project" # the space is deliberate
/bin/mkdir -p "$PROJECT"
cd "$PROJECT" || exit 1
git init -q -b main
echo "hello" >README.md
git add -A
git -c user.name=kimicode -c user.email=kimicode@example.invalid commit -qm "initial commit"
# In the tmux server's environment, and so in every pane: the launcher has to take them out.
export KIMI_API_KEY=leak KIMI_MODEL_NAME=leak
teamctl start astra --no-attach --skip-beads >/dev/null 2>&1
unset KIMI_API_KEY KIMI_MODEL_NAME
teamctl policy disk-guard warn >/dev/null 2>&1 # a spawn checks free disk; this machine's is not under test
teamctl spawn kw kimicode >/dev/null 2>&1
check "spawn: the record says kimi-code, the kimi-code launcher, plan billing, and no conversation id" \
  '[ "$(field kw family)" = kimi-code ] && [ "$(basename "$(jq -r .launcher "$(state_dir)/agents/kw.json")")" = kimi-code ] && [ "$(jq -r .billing "$(state_dir)/agents/kw.json")" = plan ] && [ -z "$(field kw session_id)" ]'
check "spawn: kimi -m kimi-code/k3.1-pro --auto (worker-permissions skip) --agent-file <state>/settings/kw.kimi.md" \
  'started kw && tr "\n" " " <"$FAKE/kimi-kw" | grep -qF "ARG -m ARG kimi-code/k3.1-pro ARG --auto ARG --agent-file ARG $(state_dir)/settings/kw.kimi.md "'
check "spawn: the agent file is yours alone, has the required description, keeps the CLI's prompt and adds the role's" \
  'f="$(state_dir)/settings/kw.kimi.md"; [ "$(stat -f %Lp "$f")" = 600 ] && [ "$(sed -n 1p "$f")" = "---" ] && grep -q "^description: " "$f" && grep -q "^name: wolfmux-worker$" "$f" && [ "$(sed -n 5p "$f")" = "\${base_prompt}" ] && grep -q "TEAM_ROLE: kw" "$f"'
check "spawn: no Claude Code settings file for it (no hooks, no guard)" \
  '[ ! -e "$(state_dir)/settings/kw.json" ]'
check "spawn: no provider variable reaches the CLI; trust, no-update and no-telemetry are set" \
  '! grep -q "^ENV " "$FAKE/kimi-kw" && grep -qx "TRUST 1 NOUPDATE 1 NOTELEMETRY 1" "$FAKE/kimi-kw"'
check "spawn: the kickoff is typed into the pane once the TUI is up, the fetch-your-inbox kind" \
  'typed kw "You are the kw worker of a Wolfmux session. Check your inbox now: run \`teamctl mail\`"'
check "spawn: nothing is passed as a first prompt on the command line" \
  '! grep -q "^ARG You are" "$FAKE/kimi-kw"'

/bin/rm -f "$FAKE/kimi-kw"
teamctl restart kw --continue >/dev/null 2>&1
check "restart --continue: --continue and --auto, no --agent-file (the CLI refuses both together)" \
  'started kw && grep -qx "ARG --continue" "$FAKE/kimi-kw" && grep -qx "ARG --auto" "$FAKE/kimi-kw" && ! grep -q "^ARG --agent-file" "$FAKE/kimi-kw"'
check "restart --continue: no kickoff is typed into the continued conversation" \
  'sleep 3; ! teamctl capture kw --all | grep -qF "You are the kw worker"'
check "restart --continue --model opus: refused, a kimi-code conversation does not go on in a claude model (exit 64)" \
  'out="$(teamctl restart kw --continue --model opus 2>&1)"; rc=$?; [ "$rc" -eq 64 ] && printf "%s" "$out" | grep -q "a kimi-code conversation cannot be continued on a claude model" && [ "$(field kw model)" = kimicode ]'
check "restart --resume <id>: refused, a Kimi Code agent resumes its own last one (exit 64)" \
  'out="$(teamctl restart kw --resume 11111111-2222-3333-4444-555555555555 2>&1)"; rc=$?; [ "$rc" -eq 64 ] && printf "%s" "$out" | grep -q "a Kimi Code agent resumes its own last one"'
check "teamctl rotate: refused for a Kimi Code agent" \
  'out="$(teamctl rotate kw --now 2>&1)"; [ $? -ne 0 ] && printf "%s" "$out" | grep -q "runs Kimi Code"'

teamctl spawn kw2 kimicode:kimi-code/k2-turbo --no-kickoff >/dev/null 2>&1
check "kimicode:<alias>: that alias reaches the CLI as -m" \
  'started kw2 && tr "\n" " " <"$FAKE/kimi-kw2" | grep -qF "ARG -m ARG kimi-code/k2-turbo "'
check "--no-kickoff: nothing is typed" \
  'sleep 4; ! teamctl capture kw2 --all | grep -qF "You are the kw2 worker"'

teamctl policy worker-permissions ask >/dev/null 2>&1
teamctl spawn kw3 kimicode --no-kickoff >/dev/null 2>&1
check "worker-permissions ask: no --auto (the CLI's own Always Ask)" \
  'started kw3 && ! grep -qx "ARG --auto" "$FAKE/kimi-kw3" && [ "$(field kw3 permissions)" = ask ]'
teamctl policy worker-permissions lead >/dev/null 2>&1
teamctl spawn kw4 kimicode --no-kickoff >/dev/null 2>&1
check "worker-permissions lead: cannot reach the lead without hooks, so it runs as ask, like Codex" \
  'started kw4 && ! grep -qx "ARG --auto" "$FAKE/kimi-kw4" && [ "$(field kw4 permissions)" = ask ]'

teamctl stop kw4 >/dev/null 2>&1
teamctl remove kw4 --force --yes >/dev/null 2>&1
check "remove: the agent file goes with the record" \
  '[ ! -e "$(state_dir)/settings/kw4.kimi.md" ] && [ -z "$(field kw4 role)" ]'

echo "== doctor"
DOC_HOME="$WORK/dochome"
/bin/mkdir -p "$DOC_HOME/.kimi-code/credentials" "$WORK/nokimi"
doctor_kimi() { (cd "$PROJECT" && env -u CODEX_HOME HOME="$DOC_HOME" "$REPO/bin/teamctl" doctor 2>&1 </dev/null) | sed -n '/^Kimi Code CLI/,/^$/p'; }
check "doctor: a Kimi Code section with the launcher, the binary and its version" \
  'out="$(doctor_kimi)"; printf "%s" "$out" | grep -q "launcher .*kimi-code" && printf "%s" "$out" | grep -qF "kimi      $FAKE/kimi  (2.8.1-fake)"'
check "doctor: no stored login is a warning that says how to sign in" \
  'doctor_kimi | grep -q "no stored Kimi Code login .*kimi login"'
check "doctor: no ~/.kimi-code at all is the same warning, and doctor goes on to the next section" \
  'out="$( (cd "$PROJECT" && env -u CODEX_HOME HOME="$WORK/nokimi" "$REPO/bin/teamctl" doctor 2>&1 </dev/null))"; printf "%s" "$out" | grep -q "no stored Kimi Code login" && printf "%s" "$out" | grep -q "^Shell profiles"'
printf 'not-a-real-token' >"$DOC_HOME/.kimi-code/credentials/kimi-code.json"
check "doctor: a stored login is ok, and its contents are never printed" \
  'out="$(doctor_kimi)"; printf "%s" "$out" | grep -q "kimi login: .*holds a stored login (not read)" && ! printf "%s" "$out" | grep -q "not-a-real-token"'
check "doctor: says what a kimicode agent lacks (guard, lead approval, notification)" \
  'doctor_kimi | grep -q "no worktree guard, no approval in the lead"'
check "doctor: without the CLI it is a note, not a failure" \
  'out="$( (cd "$PROJECT" && env -u WOLFMUX_KIMI_CODE_BIN PATH=/usr/bin:/bin:$(dirname "$(command -v tmux)"):$(dirname "$(command -v jq)"):$(dirname "$(command -v git)") HOME="$WORK/nokimi" "$REPO/bin/teamctl" doctor 2>&1 </dev/null) | sed -n "/^Kimi Code CLI/,/^\$/p")"; printf "%s" "$out" | grep -q "Kimi Code CLI not found" && ! printf "%s" "$out" | grep -q FAIL'

printf '\nresult: %d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
