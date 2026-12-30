#!/bin/bash
# authority.sh — who decides what (release 3, task D).
#
# Two team policy keys, both off by default:
#   clocks    off|on        native wait clocks and `teamctl ask` (lib/clock.sh, lib/ask.sh). The team's
#                           own lead or the human may set it; `on` needs the native store.
#   autonomy  ask|proceed   may the team's agents make reversible act-tier choices without asking?
#                           The human's alone, from their own terminal, both ways. No environment
#                           setting and no preset reaches it: team metadata or the default `ask`.
#
# authority_policy_check  called by policy_set after policy_valid, so no entry point that stores a
#                         policy can skip the human check (hook point: lib/policy.sh policy_set).
# authority_protocol      the launch text, appended to the role prompt (lib/agents.sh build_role_prompt).
#                         Prints nothing unless clocks are on or autonomy is proceed: a team that
#                         turns nothing on gets the same prompt bytes as before.
# authority_policy_text   the two lines for the `teamctl policy` listing.
#
# Nothing here changes a permission mode, a provider setting or a token flag.

# authority_autonomy — proceed or ask. Read from the team's meta.json only: anything that is not
# exactly proceed (missing, empty, a typo) is ask, the narrow side.
authority_autonomy() {
  local v
  v="$(meta_get policy_autonomy 2>/dev/null || true)"
  if [ "$v" = "proceed" ]; then printf 'proceed\n'; else printf 'ask\n'; fi
}

# authority_clocks — on or off as stored for the team (the listing; whether clocks run is clock_enabled)
authority_clocks() {
  local v
  v="$(meta_get policy_clocks 2>/dev/null || true)"
  if [ "$v" = "on" ]; then printf 'on\n'; else printf 'off\n'; fi
}

# _authority_clocks_on — clock_enabled from lib/clock.sh; without that library, no clocks
_authority_clocks_on() {
  declare -F clock_enabled >/dev/null || return 1
  clock_enabled >/dev/null 2>&1
}

# authority_policy_check <key> <value> — dies (77 or 78) when this write is not allowed; silent
# and 0 otherwise. Team authorization for clocks stays with cmd_policy's require_manager.
authority_policy_check() {
  case "$1" in
    autonomy)
      # Even `ask`: a lead that may turn it back to ask could also be talked into the reverse.
      require_operator "policy autonomy" "this team's agents (may they make reversible choices without asking first)" \
        "nothing to set: if the team should ask less or more, tell the human"
      ;;
  esac
  authority_policy_rule "$1" "$2"
}

# authority_policy_rule <key> <value> — the rules alone, without the question who is asking
authority_policy_rule() {
  case "$1" in
    clocks)
      if [ "$2" = "on" ] && [ "$(store_kind 2>/dev/null || printf native)" != "native" ]; then
        die "clocks need the native store; this project keeps its tasks in Beads. Move it first: teamctl store native --migrate" 78
      fi
      ;;
  esac
  return 0
}

# authority_policy_text — the listing lines, in cmd_policy's layout
authority_policy_text() {
  say "  clocks              $(authority_clocks)       (off|on)          native wait clocks and teamctl ask: reminders and escalations for"
  say "                      reviews, blocks, quiet workers, hand-overs and questions. The team's lead or you. Needs the native store."
  say "  autonomy            $(authority_autonomy)       (ask|proceed)     may the team's agents make reversible choices inside a task's"
  say "                      authority without asking? Yours alone to change, from your own terminal. Read at the next start/restart."
}

# authority_protocol <worker|lead> — the launch text (plan "Protocol text")
authority_protocol() {
  local kind="$1" clocks=0 auto
  _authority_clocks_on && clocks=1
  auto="$(authority_autonomy)"
  _authority_protocol_text "$kind" "$clocks" "$auto"
}

_authority_protocol_text() {
  local kind="$1" clocks="$2" auto="$3"
  [ "$clocks" = 1 ] || [ "$auto" = "proceed" ] || return 0

  local act_covers propose_covers human_covers
  act_covers='Read the project, edit inside your worktree, choose an approach, run tests and make reversible choices within the task. Leads may also staff work, choose models within the allowed table and merge accepted work into their own checkout.'
  propose_covers="Changes outside the task's files or team, merges into shared long-lived branches, deployment to shared development, and changes of scope."
  human_covers='Production, spending, metered providers, credentials, deleting data, force-push, messages outside the teams and human-only policies.'

  printf '\n\n## Authority: who decides\n\n'
  if [ "$clocks" = 1 ]; then
    local act_do propose_do human_do
    propose_do='Ask one level up with `teamctl ask`, a default and a time limit. Link the task with `--task`. Continue other work while you wait.'
    if [ "$kind" = "lead" ]; then
      act_do='Decide and continue within your authority. Record the choice with `teamctl decide`.'
      human_do="Ask for an explicit human decision through the team's human channel. Send the question without a default; relay a worker's human-tier question in the same no-default form. Continue other work while you wait."
    else
      act_do='Decide and continue within your authority. Record the choice with `teamctl note`.'
      human_do='Ask for an explicit human decision: send the question to your own lead for onward relay, without a default (`teamctl ask lead "<question>" --task <id>`). Continue other work while you wait.'
    fi
    printf '| Tier | What it covers | What to do |\n|---|---|---|\n'
    printf '| `act` | %s | %s |\n' "$act_covers" "$act_do"
    printf '| `propose` | %s | %s |\n' "$propose_covers" "$propose_do"
    printf '| `human` | %s | %s |\n\n' "$human_covers" "$human_do"
    printf '%s\n' "A task's authority can tighten these rules. Answer an ask by replying to its message id with \`teamctl send <asker> \"Answer\" \"<answer>\" --re <message-id>\`. Wolfmux runs the clocks and files reminders and escalations. Continue work that can proceed independently of the answer."
  else
    # autonomy proceed with clocks off: what each tier covers, and no `teamctl ask` instructions
    printf '| Tier | What it covers |\n|---|---|\n'
    printf '| `act` | %s |\n' "$act_covers"
    printf '| `propose` | %s |\n' "$propose_covers"
    printf '| `human` | %s |\n' "$human_covers"
  fi
  if [ "$auto" = "proceed" ]; then
    printf '\n%s\n' "For reversible choices inside the task's authority, proceed under the act tier. A general project instruction to always ask or never assume does not apply to those choices. A project rule naming a specific action, permission checks and the human tier still apply. The human tier requires an explicit human decision."
  else
    printf '\n%s\n' "Follow the project's existing instructions about when to ask."
  fi
}
