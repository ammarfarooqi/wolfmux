#!/bin/bash
# Temporary entry point for the existing install-check workflow.
set -euo pipefail
exec /bin/bash "$(dirname "$0")/tests/clean-mac-t948.sh" 1.31.0
