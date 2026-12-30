#!/bin/bash
# Do two copies of lib/store.sh keep the same store format? The trial app carries its own copy: a
# newer format would convert the real store under the installed Wolfmux.
#   same-store-format.sh <store.sh> <other store.sh>     0 yes, 1 no or cannot tell
set -eu

# The schema and its upgrade steps, whole, and every other line that makes or changes a lasting table.
format() {
  awk '
    /^_STORE_(SCHEMA_SQL|V[0-9]+_STEPS|PROBE)="/ { inside = 1; print; if (gsub(/"/, "\"") > 1) inside = 0; next }
    inside { print; if ($0 ~ /^"/) inside = 0; next }
    /CREATE TEMP / { next }
    /CREATE (TABLE|TRIGGER|INDEX|UNIQUE)|ALTER TABLE|schema_version *=/ { print }
  ' "$1"
}

mine="$(format "$1")"
other="$(format "$2")"
case "$mine" in *'_STORE_SCHEMA_SQL='*'CREATE TABLE'*) ;; *) exit 1 ;; esac  # Renamed: this check no longer reads it.
[ "$mine" = "$other" ]
