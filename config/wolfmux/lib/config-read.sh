#!/bin/bash
# config-read.sh — the one reader of ~/.config/wolfmux/config, small enough for the hook hot paths
# (bin/teamctl, lib/offload.sh). It is parsed, never sourced, starts no process, and prints nothing.

# wolfmux_config_read <file> "<allowed names>" — set each allowed name that the file gives and the
# environment does not. An environment variable wins, with one exception: a value that an earlier
# teamctl or launcher copied out of this same file. Those are named in WOLFMUX_CONFIG_LOADED
# (KEY=value lines, exported by wolfmux_load_config), because the tmux server and every agent keep
# the environment they were started with: without the record, a value saved later would lose to the
# old copy in each pane. Sets, for its caller:
#   WOLFMUX_CONFIG_READ      the names taken from the file, as KEY=value lines
#   WOLFMUX_CONFIG_FROM_ENV  " NAME NAME " of the allowed names the environment itself set
wolfmux_config_read() {
  local file="$1" allowed line key value rest="${WOLFMUX_CONFIG_LOADED:-}"
  WOLFMUX_CONFIG_READ="" WOLFMUX_CONFIG_FROM_ENV=" "
  while [ -n "$rest" ]; do
    line="${rest%%$'\n'*}"
    if [ "$line" = "$rest" ]; then rest=""; else rest="${rest#*$'\n'}"; fi
    key="${line%%=*}"
    for allowed in $2; do
      # the name is compared before it is used: the record is only environment
      if [ "$key" = "$allowed" ] && [ "${!allowed-}" = "${line#*=}" ]; then unset "$allowed"; fi
    done
  done
  for allowed in $2; do
    if [ -n "${!allowed+x}" ]; then WOLFMUX_CONFIG_FROM_ENV="$WOLFMUX_CONFIG_FROM_ENV$allowed "; fi
  done
  [ -r "$file" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in "" | \#*) continue ;; *=*) ;; *) continue ;; esac
    key="${line%%=*}"
    key="${key//[[:space:]]/}"
    for allowed in $2; do
      [ "$key" = "$allowed" ] || continue
      if [ -z "${!allowed+x}" ]; then
        value="${line#*=}"
        value="${value#"${value%%[![:space:]]*}"}"
        value="${value%"${value##*[![:space:]]}"}"
        printf -v "$allowed" '%s' "$value"
        WOLFMUX_CONFIG_READ="$WOLFMUX_CONFIG_READ$allowed=$value"$'\n'
      fi
    done
  done <"$file"
}
