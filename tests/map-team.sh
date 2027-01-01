#!/bin/bash
# `teamctl map team`: found and end a made-up team with a made-up software key, on a tmux server of its own.
#   tests/map-team.sh [Founding|Ending|Limits [.test_name]]
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd -P)"
PYTHONPATH="$repo/config/wolfmux/map:$repo/tests/map" exec python3 -B "$repo/tests/map/test_team.py" "$@" </dev/null
