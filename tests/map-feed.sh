#!/bin/bash
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd -P)"
PYTHONPATH="$repo/config/wolfmux/map" exec python3 -B "$repo/tests/map/test_feed.py" "$@"
