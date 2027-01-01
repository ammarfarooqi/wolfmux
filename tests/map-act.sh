#!/bin/bash
# teamctl map act end to end, from a copy of the tree with one harmless act and made-up software keys.
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd -P)"
PYTHONPATH="$repo/config/wolfmux/map:$repo/tests/map" exec python3 -B "$repo/tests/map/test_act.py" "${@:-ActTest}"
