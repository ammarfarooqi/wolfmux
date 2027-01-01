#!/bin/bash
# Git for an act of the Map runs below the tmux server and not below the app: hooks, filters, limits. About half a minute.
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd -P)"
PYTHONPATH="$repo/config/wolfmux/map:$repo/tests/map" exec python3 -B "$repo/tests/map/test_git.py" "${@:-GitBelowTheServer}" </dev/null
