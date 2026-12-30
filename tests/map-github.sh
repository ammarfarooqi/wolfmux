#!/bin/bash
# GitHub facts and alerts in the Map (config/wolfmux/map/github.py). Asks nobody: gh is a stand-in.
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd -P)"
export PYTHONPATH="$repo/config/wolfmux/map"
exec python3 -B "$repo/tests/map/test_github.py" "$@"
