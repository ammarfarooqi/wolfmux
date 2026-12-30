#!/bin/bash
# owner-proof.sh — the one place that decides whether a change to the owner's settings is the
# human's (teamctl config set and unset). Loaded after lib/policy.sh and lib/operator.sh.

# owner_setting_proof <set|unset> <name> <value> — 0 when the human makes exactly this change;
# otherwise dies (77) with one sentence. Called once the name and the value have passed their checks
# and before anything is locked or written. It writes nothing. The three arguments are data.
owner_setting_proof() {
  local what="config $1 $2${3:+ $3}"
  declare -F operator_refuse_in_check >/dev/null && declare -F operator_require >/dev/null ||
    die "lib/operator.sh is not loaded, so the human cannot be told apart; nothing was changed" 77
  operator_refuse_in_check "config $1"
  # a caller with an agent's role, before the process tree is asked
  require_operator "config $1" "the owner's settings, which every team on this machine uses" \
    "teamctl config list and teamctl config get <name>; for a change, ask your lead"
  operator_require "$what"
}
