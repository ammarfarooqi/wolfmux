#!/bin/bash
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd -P)"
export PYTHONPATH="$repo/config/wolfmux/map"
# Apple's Python is older: its pathlib raises PermissionError where a newer one answers False.
if [ "$#" = 0 ] && [ -x /usr/bin/python3 ] && ! [ "$(command -v python3)" -ef /usr/bin/python3 ]; then
  /usr/bin/python3 -B "$repo/tests/map/test_feed.py" -k unreadable_folder -k missing_folder
fi
# The Messages view reads the same stores.
if [ "$#" = 0 ]; then
  python3 -B "$repo/tests/map/test_threads.py"
fi
exec python3 -B "$repo/tests/map/test_feed.py" "$@"
