#!/bin/bash
# GitHub facts and alerts in the Map (config/wolfmux/map/github.py). Asks nobody: gh is a stand-in.
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd -P)"
export PYTHONPATH="$repo/config/wolfmux/map"
python3 -B "$repo/tests/map/test_github.py" "$@"
# With a browser: the real server and page together. Words for the first part are not for this one.
if [ $# -eq 0 ]; then python3 -B "$repo/tests/map/test_github_page.py"; fi
