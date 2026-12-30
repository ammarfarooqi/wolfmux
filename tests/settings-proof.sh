#!/bin/bash
# tests/settings-proof.sh — one touch proves the person for one settings change. Standalone.
# Throwaway homes and software keys only: no Touch ID prompt, no real policy, no real Keychain.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/wm-sp.XXXXXX")" && pwd -P)"
trap '/bin/rm -rf "$WORK"' EXIT
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR BEADS_DIR WOLFMUX_IDENTITY WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE TMUX TMUX_PANE WOLFMUX_NOTIFY
# a lock mark planted by the caller must mean nothing
export SETTINGS_LOCK_DEPTH=1 SETTINGS_LOCK_WAIT=0

for module in provider-env common registry policy; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done

passed=0
failed=0
check() { # <description> <command string>
  if (eval "$2") >"$WORK/check.out" 2>&1; then
    passed=$((passed + 1))
    printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1))
    printf '  FAIL  %s\n' "$1"
    /usr/bin/sed 's/^/        /' "$WORK/check.out" | /usr/bin/tail -40
  fi
}

# --- the settings lock ----------------------------------------------------------
STATE_DIR="$WORK/data/state/p/teams/t"
PROJECT_STATE="$WORK/data/state/p"
mkdir -p "$STATE_DIR"

# hold <seconds> — another process has the lock; returns once it has it, its pid in HOLDER
hold() {
  rm -f "$WORK/held"
  (settings_lock && : >"$WORK/held" && exec /bin/sleep "$1") &
  HOLDER=$!
  local n=0
  until [ -f "$WORK/held" ]; do n=$((n + 1)); [ "$n" -lt 100 ] || return 1; /bin/sleep 0.05; done
}

many_writers() { # every one of the changes made at once is still there afterwards
  local i
  for i in 1 2 3 4 5 6 7 8; do (meta_put "k$i" "v$i") & (project_policy_put "p$i" "v$i") & done
  wait
  for i in 1 2 3 4 5 6 7 8; do
    [ "$(meta_get "k$i")" = "v$i" ] || { echo "meta.json lost k$i"; return 1; }
    [ "$(project_policy_get "p$i")" = "v$i" ] || { echo "policy.json lost p$i"; return 1; }
  done
}

slow_holder() { # alive but slow: nobody takes over, nothing is written, one sentence, exit 75
  meta_put slow before; project_policy_put slow before
  hold 20 || return 1
  SETTINGS_LOCK_WAIT=1
  local rc=0 rp=0 said
  said="$(meta_put slow after 2>&1)" || rc=$?
  project_policy_put slow after 2>/dev/null || rp=$?
  kill "$HOLDER"; wait "$HOLDER" 2>/dev/null
  echo "rc=$rc rp=$rp said=$said"
  [ "$rc" = 75 ] && [ "$rp" = 75 ] && [ "$(printf '%s\n' "$said" | wc -l | tr -d ' ')" = 1 ] &&
    [ "$(meta_get slow)" = before ] && [ "$(project_policy_get slow)" = before ]
}

dead_holder() { # killed hard: the next writer has it at once
  hold 20 || return 1
  kill -9 "$HOLDER"; wait "$HOLDER" 2>/dev/null
  SETTINGS_LOCK_WAIT=1
  meta_put dead yes && [ "$(meta_get dead)" = yes ]
}

nested() { # the holder's own writes do not wait for itself, and the lock stays until its own unlock
  SETTINGS_LOCK_WAIT=1
  settings_lock || return 1
  meta_put nest yes && project_policy_put nest yes || return 1
  bash -c '. "$WOLFMUX_HOME/lib/common.sh"; . "$WOLFMUX_HOME/lib/registry.sh"; SETTINGS_LOCK_WAIT=1; settings_lock' 9>&- 2>/dev/null && { echo "somebody else had it too"; return 1; }
  settings_unlock
  bash -c '. "$WOLFMUX_HOME/lib/common.sh"; . "$WOLFMUX_HOME/lib/registry.sh"; SETTINGS_LOCK_WAIT=1; settings_lock' 9>&-
}

unreadable() { # a file that is not JSON is left as it is, never replaced by an empty one
  printf 'not json' >"$PROJECT_STATE/policy.json"
  printf 'not json' >"$STATE_DIR/meta.json"
  project_policy_put a b 2>/dev/null && { echo "policy.json: said yes"; return 1; }
  meta_put a b 2>/dev/null && { echo "meta.json: said yes"; return 1; }
  [ "$(cat "$PROJECT_STATE/policy.json")" = 'not json' ] && [ "$(cat "$STATE_DIR/meta.json")" = 'not json' ]
  local r=$?
  rm -f "$PROJECT_STATE/policy.json" "$STATE_DIR/meta.json"
  return "$r"
}

echo "settings lock"
check "a lock mark in the caller's environment is not believed" '[ "$SETTINGS_LOCK_DEPTH" = 0 ] && [ "$SETTINGS_LOCK_WAIT" = 10 ]'
check "sixteen writers at once: no change is lost" many_writers
check "a slow holder keeps the lock; the other writes nothing and says so" slow_holder
check "a killed holder frees the lock" dead_holder
check "the holder may write; others wait until it is done" nested
check "a settings file that is not JSON is not emptied" unreadable

echo "one touch, one change (tests/map/test_settings.py)"
check "the check of the touch, end to end" 'env -u SETTINGS_LOCK_DEPTH -u SETTINGS_LOCK_WAIT PYTHONPATH="$REPO/config/wolfmux/map:$REPO/tests/map" python3 -B "$REPO/tests/map/test_settings.py"'
check "the key of a provider, against a stand-in for the Keychain" 'env -u SETTINGS_LOCK_DEPTH -u SETTINGS_LOCK_WAIT PYTHONPATH="$REPO/config/wolfmux/map:$REPO/tests/map" python3 -B "$REPO/tests/map/test_settings_key.py"'

printf '\n%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
