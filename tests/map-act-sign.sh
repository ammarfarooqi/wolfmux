#!/bin/bash
# The signature over one act on the Map (map/mapact.py), with made-up software keys.
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd -P)"
PYTHONPATH="$repo/config/wolfmux/map:$repo/tests/map" exec python3 -B "$repo/tests/map/test_mapact.py" "${@:-MapActTest}"
