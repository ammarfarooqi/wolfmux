#!/bin/bash
# Run the installed entry point from isolated copies. Never use the host's Keychain or config.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d "$REPO/.settings-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
for name in $(compgen -e | /usr/bin/grep -E '^(WOLFMUX_|TEAM_|BEADS_|TMUX|GIT_)'); do unset "$name"; done
unset SETTINGS_TEST_OWNER_CONFIG
export HOME="$WORK/home" WOLFMUX_DATA="$WORK/data" WOLFMUX_HOME="$WORK/install"
export WOLFMUX_TMUX_SOCKET="wolfmux-settings-test-$$"
export GIT_CEILING_DIRECTORIES="$WORK"
PROJECT="$WORK/sample"
mkdir -p "$HOME" "$WOLFMUX_HOME" "$WOLFMUX_DATA" "$PROJECT" "$WORK/bin"
cp -R "$REPO/config/wolfmux/lib" "$WOLFMUX_HOME/"
git init -q "$PROJECT"
cd "$PROJECT"
PROJECT="$(pwd -P)"
key="$(basename "$PROJECT")-$(printf '%s' "$PROJECT" | shasum -a 256 | cut -c1-6)"
project_state="$WOLFMUX_DATA/state/$key"
team_state="$project_state/teams/demo"
mkdir -p "$team_state/agents"
jq -n --arg root "$PROJECT" '{root:$root, policy_worker_isolation:"off", policy_worker_permissions:["bad"]}' >"$team_state/meta.json"
printf '{"policy_lead_model":"sonnet"}\n' >"$project_state/policy.json"
printf '{"role":"lead","kind":"lead","model":"sonnet"}\n' >"$team_state/agents/lead.json"
second_state="$WOLFMUX_DATA/state/other-aaaaaa"
mkdir -p "$second_state/agents" "$WORK/other"
jq -n --arg root "$(cd "$WORK/other" && pwd -P)" '{root:$root}' >"$second_state/meta.json"
printf '{"role":"lead","kind":"lead","model":"opus"}\n' >"$second_state/agents/lead.json"
printf 'WOLFMUX_WORKER_CONTEXT=lean\nWOLFMUX_METERED=on\nWOLFMUX_TERMINAL=Example Terminal\n' >"$WOLFMUX_HOME/config"
cat >"$WORK/bin/security" <<'STUB'
#!/bin/bash
if [ "$#" -ne 3 ] || [ "$1" != find-generic-password ] || [ "$2" != -s ]; then
  printf 'unexpected Keychain request\n' >>"$WOLFMUX_DATA/security-unexpected"
  exit 1
fi
printf '%s\n' "$3" >>"$WOLFMUX_DATA/keychain-services"
[ "$3" = zai-coding-plan ] || exit 44
printf 'dummy account metadata\n'
STUB
for cli in claude codex; do
  cat >"$WORK/bin/$cli" <<'STUB'
#!/bin/bash
touch "$WOLFMUX_DATA/model-called"
exit 1
STUB
done
chmod +x "$WORK/bin/"*
export PATH="$WORK/bin:$PATH"
# The production reader deliberately uses an absolute security path. Replace it
# only in the throwaway installation so the fixture enforces the real arguments.
sed "s|/usr/bin/security|$WORK/bin/security|g" "$REPO/config/wolfmux/lib/providers.sh" >"$WOLFMUX_HOME/lib/providers.sh"
printf '\nwolfmux_owner_config() { printf "%%s\\n" "${SETTINGS_TEST_OWNER_CONFIG:-$WOLFMUX_HOME/config}"; }\n' >>"$WOLFMUX_HOME/lib/providers.sh"
teamctl_fixture() { "$REPO/bin/teamctl" "$@" </dev/null; }
tc() { teamctl_fixture setting "$@"; }
state_digest() {
  {
    find "$WOLFMUX_DATA" ! -path "$WOLFMUX_DATA/keychain-services" -print
    find "$WOLFMUX_DATA" -type f ! -path "$WOLFMUX_DATA/keychain-services" -exec shasum {} +
  } | LC_ALL=C sort
}
benchmark() { /usr/bin/time -p "$REPO/bin/teamctl" setting list --json --team demo </dev/null; }

before="$(state_digest)"
if [ "${1:-}" = --benchmark ]; then
  for round in 1 2 3 4 5; do benchmark >/dev/null; done
  exit
fi
benchmark >"$WORK/rows.json"
jq -e --arg root "$PROJECT" '
  def row($id): .rows[] | select(.id == $id);
  .version == 1 and .team == "demo" and .project == {root:$root, name:"sample"} and
  (row("worker-isolation") | .value == "off" and .source == "own" and .default == "on" and
    .takes_effect == "Agent restart" and .choices == ["on", "off"] and .proof) and
  (row("lead-model") | .value == "sonnet" and .source == "project" and .default == "opus" and .takes_effect == "New agents") and
  (row("worker-rotation") | .value == "auto" and .default == "auto" and .source == "default") and
  (row("worker-context") | .value == "lean" and .default == "lean" and .source == "default") and
  (row("branch-template") | .value == "ai/{team}/{role}-{ts}" and .source == "default") and
  (row("disk-min-gb") | .kind == "int" and .min == 0 and .max == 10000) and
  (row("worker-permissions") | .value == null and (.error | length > 0)) and
  (row("WOLFMUX_WORKER_CONTEXT") | .value == "lean" and .default == "trim" and .source == "own") and
  (row("WOLFMUX_TERMINAL") | .value == "Example Terminal" and .source == "own") and
  (row("WOLFMUX_NUDGE_TYPE") | .kind == "choice" and (.choices | index("detached-lead") != null)) and
  (row("WOLFMUX_METERED") | .value == "on" and .source == "own" and .default == "off") and
  (row("glm-key") | .value == "stored" and .source == "own" and .shown_only) and
  (row("kimi-key") | .value == "none" and .source == "unset") and
  (row("claude") | .value == "installed") and
  (row("let-me-type") | .value == null and (has("error") | not)) and
  (row("model") | .value == "lead: sonnet") and
  (row("map-scene") | .kind == "choice" and .default == "archipelago" and
    .choices == ["archipelago", "islands"] and (.proof | not)) and
  (row("map-detail") | .kind == "choice" and .default == "auto" and
    .choices == ["auto", "light", "full"] and (.proof | not)) and
  (.rows | map(.id) | length == (unique | length))
' "$WORK/rows.json" >/dev/null
test "$(wc -l <"$WOLFMUX_DATA/keychain-services" | tr -d ' ')" = 8
test ! -e "$WOLFMUX_DATA/security-unexpected"
test ! -e "$WOLFMUX_DATA/model-called"
if /usr/bin/grep -Fq 'dummy account metadata' "$WORK/rows.json"; then
  printf 'Settings output contains Keychain metadata.\n' >&2
  exit 1
fi

tc list --json | jq -e '
  .team == null and .project.name == "sample" and
  ([.rows[] | select(.where == "team") | .id] == ["model"]) and
  any(.rows[]; .id == "lead-model" and .source == "project")
' >/dev/null
(cd "$HOME"; tc list --json) | jq -e '
  .team == null and .project == null and
  ([.rows[] | select(.where == "team" or .where == "project") | .id] == ["model"])
' >/dev/null
tc teams --json | jq -e --arg root "$PROJECT" --arg projectID "$key" '
  length == 2 and any(.[]; . == {root:$root, project:"sample", team:"demo", projectID:$projectID}) and
  any(.[]; .project == "other" and .team == "default" and .projectID == "other-aaaaaa")
' >/dev/null
test "$(state_digest)" = "$before"
test ! -e "$WOLFMUX_DATA/model-called"

inherited_team() {
  WOLFMUX_TEAM_ARG=demo tc teams --json | jq -e 'length == 2' >/dev/null &&
    WOLFMUX_TEAM_ARG=demo tc list --json | jq -e '.team == null' >/dev/null &&
    WOLFMUX_TEAM_ARG=-invalid team_option_seen=1 tc list --json | jq -e '.team == null' >/dev/null &&
    WOLFMUX_TEAM_ARG=other teamctl_fixture --team demo setting list --json |
      jq -e '.team == "demo"' >/dev/null &&
    WOLFMUX_TEAM_ARG=other tc list --json --team=demo | jq -e '.team == "demo"' >/dev/null &&
    ! WOLFMUX_TEAM_ARG=-invalid teamctl_fixture version >"$WORK/invalid-team.log" 2>&1
}

unknown_policy_fields() (
  cp "$team_state/meta.json" "$WORK/meta.original"
  cp "$project_state/policy.json" "$WORK/policy.original"
  trap 'mv "$WORK/meta.original" "$team_state/meta.json"; mv "$WORK/policy.original" "$project_state/policy.json"' EXIT
  jq '. + {"policy_worker-context": "full"}' "$WORK/meta.original" >"$team_state/meta.json" &&
    jq '. + {"policy_lead-model": "fable"}' "$WORK/policy.original" >"$project_state/policy.json" &&
    tc list --json --team demo |
      jq -e --slurpfile original "$WORK/rows.json" '. == $original[0]' >/dev/null
)

proof_and_commands() {
  teamctl_fixture config list --json >"$WORK/config.json" &&
    jq -e --slurpfile config "$WORK/config.json" '
      ([.rows[] | select(.where == "owner") | {id, proof}] | sort_by(.id))
      == ([$config[0].options[] | {id: .name, proof: .protected}] | sort_by(.id))
      and ([.rows[] | select(.shown_only | not) | select(.proof | not) | .id] | sort)
      == (["branch-template", "worker-context", "lead-context", "worker-rotation",
           "lead-rotation", "context-budget", "task-context", "output-offload",
           "memory-tidy", "layout", "map-scene", "map-detail",
           "breaker-check", "breaker-token-limit", "breaker-agent-limits"] | sort)
      and all(.rows[] | select(.id | startswith("breaker-"));
              .command == ("teamctl setting touch ask team " + .id + " <value>"))
      and all(.rows[] | select(.proof); .command == null)
      and all(.rows[] | select(.shown_only); (.proof | not) and .command == null)
    ' "$WORK/rows.json" >/dev/null
}

delimiters_in_values() {
  local text
  text=$'Text\037"with quotes" and a \\ slash'
  WOLFMUX_TERMINAL="$text" tc list --json --team demo |
    jq -e --arg text "$text" --slurpfile original "$WORK/rows.json" '
      . == ($original[0] | (.rows[] | select(.id == "WOLFMUX_TERMINAL").value) = $text)
    ' >/dev/null
}

unknown_metered() (
  printf 'WOLFMUX_METERED=on\n' >"$WORK/unreadable-owner-config"
  chmod 000 "$WORK/unreadable-owner-config"
  trap 'chmod 600 "$WORK/unreadable-owner-config"' EXIT
  SETTINGS_TEST_OWNER_CONFIG="$WORK/unreadable-owner-config" tc list --json |
    jq -e 'any(.rows[]; .id == "WOLFMUX_METERED" and
      .value == null and .source == "unset" and (.error | length > 0))' >/dev/null
)

controls_in_model() (
  cp "$team_state/agents/lead.json" "$WORK/lead.original"
  trap 'mv "$WORK/lead.original" "$team_state/agents/lead.json"' EXIT
  jq '.model = "sonnet\nworker: opus\u001f\u0000\r\n"' "$WORK/lead.original" >"$team_state/agents/lead.json" &&
    tc list --json --team demo |
      jq -e 'any(.rows[]; .id == "model" and .value == "lead: sonnet?worker: opus????")' >/dev/null
)

detect_writes_outside_state() {
  local previous current
  previous="$(state_digest)"
  printf 'unexpected write\n' >"$WOLFMUX_DATA/write-probe"
  current="$(state_digest)"
  mv "$WOLFMUX_DATA/write-probe" "$WORK/write-probe.checked"
  [ "$previous" != "$current" ]
}

model_choices() {
  WOLFMUX_LAUNCHER_HAIKU=/usr/bin/true WOLFMUX_LAUNCHER_SOL=/usr/bin/true \
    tc list --json --models-for lead --team demo | jq -e --arg root "$PROJECT" '
      .role == "lead" and .team == "demo" and .root == $root and .current.id == "sonnet" and
      any(.choices[]; .id == "haiku" and (.label | length > 0) and (.fresh_conversation | not)) and
      any(.choices[]; .id == "sol" and .label == "GPT-6.2 Sol" and .fresh_conversation) and
      all(.choices[]; (.id | contains("<model-id>") | not))
    ' >/dev/null
}

model_choice_read_failure() (
  local module="$WOLFMUX_HOME/lib/agents.sh" output rc=0
  cp "$module" "$WORK/agents.original"
  trap 'mv "$WORK/agents.original" "$module"' EXIT
  printf '\nagent_route_model() { return 42; }\n' >>"$module"
  output="$(WOLFMUX_LAUNCHER_HAIKU=/usr/bin/true tc list --json --models-for lead --team demo 2>"$WORK/model-choice-error")" || rc=$?
  [ "$rc" = 42 ] && [ -z "$output" ] && /usr/bin/grep -q 'Could not read model choices' "$WORK/model-choice-error"
)

failures=0
for check in inherited_team unknown_policy_fields proof_and_commands delimiters_in_values unknown_metered controls_in_model detect_writes_outside_state model_choices model_choice_read_failure; do
  if ! "$check"; then
    printf 'Settings regression failed: %s\n' "$check" >&2
    failures=$((failures + 1))
  fi
done
[ "$failures" -eq 0 ]
test "$(state_digest)" = "$before"

if [ "${1:-}" = --sample ]; then
  jq '[.rows[] | select(.section <= 4)] as $rows | .rows = $rows' "$WORK/rows.json"
else
  printf 'Settings rows, scope, Keychain presence and malformed rows passed.\n'
fi
