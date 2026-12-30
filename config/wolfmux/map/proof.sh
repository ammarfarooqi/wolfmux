#!/bin/bash
# proof.sh <pid> — exit 0 only when this process passes the terminal check of lib/operator.sh.
# For the map server (term_grant.py), which asks about the process on the other end of its socket.
set -u
case "${1:-}" in "" | *[!0-9]*) exit 64 ;; esac
. "${BASH_SOURCE[0]%/*}/../lib/operator.sh" || exit 70
operator_is_human "$1"
