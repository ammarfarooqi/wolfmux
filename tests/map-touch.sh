#!/bin/bash
# The check of a Touch ID signature over an answer list, with made-up software keys.
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd -P)"
PYTHONPATH="$repo/config/wolfmux/map" exec python3 -B "$repo/tests/map/test_touch.py" "$@"
