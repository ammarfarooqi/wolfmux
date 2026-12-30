#!/bin/bash
# settings-key.sh — one touch for the key of one provider in the login Keychain:
#
#   teamctl setting touch ask key <add|replace> <provider> <commit>      what the app shows and signs
#   teamctl setting touch ask key remove <provider>
#   teamctl setting touch answer <id>       on stdin: the signature, 64 random hex digits, the key (a line each)
#
# The key itself is only ever on stdin, in one shell variable and on the stdin of /usr/bin/security. It is in no
# argument, file, message, record or signed text: signed is <commit>, a sum over the provider, the random digits
# and the key (map/touch.py, key_commit), so that no other key can be put in after the touch.
# No here-string and no here-document in this file: bash 3.2 writes those to a file. Used by lib/settings-proof.sh.

SETTINGS_KEY_MIN=8
SETTINGS_KEY_MAX=512
SETTINGS_KEY_RANDOM=64
SETTINGS_KEY_NO_ITEM=44 # what security answers when there is no such item

# _settings_no_trace — before the first secret is read: a caller can have switched on a trace that prints
# every command, or "export every variable"
_settings_no_trace() { set +x +v +a; } 2>/dev/null

# --- the item in the Keychain, without its key --------------------------------------------------

# _settings_key_state <service> — SETTINGS_KEY_STATE = "none" or "there <change date> <account>", and
# SETTINGS_KEY_ACCOUNT; dies when that cannot be said. Reads no key.
_settings_key_state() {
  local item rc=0 changed
  SETTINGS_KEY_STATE=none SETTINGS_KEY_ACCOUNT=""
  item="$(/usr/bin/security find-generic-password -s "$1" 2>/dev/null)" || rc=$?
  [ "$rc" -ne "$SETTINGS_KEY_NO_ITEM" ] || return 0
  [ "$rc" -eq 0 ] || _settings_refuse "The Keychain could not be read."
  SETTINGS_KEY_ACCOUNT="$(printf '%s\n' "$item" | /usr/bin/sed -n 's/^ *"acct"<blob>="\(.*\)"$/\1/p')"
  changed="$(printf '%s\n' "$item" | /usr/bin/sed -n 's/^ *"mdat"<timedate>=.*"\([0-9]\{14\}Z\).*"$/\1/p')"
  # The account is another program's text, and it goes on a command line of security below.
  _settings_key_plain "$SETTINGS_KEY_ACCOUNT" '*[!A-Za-z0-9._@+-]*' 1 64 && [ "${#changed}" -eq 15 ] ||
    _settings_refuse "The Keychain has an item '$1' that Wolfmux did not make. Change it in Keychain Access."
  SETTINGS_KEY_STATE="there $changed $SETTINGS_KEY_ACCOUNT"
}

# _settings_key_plain <text> <pattern of what is not allowed> <shortest> <longest>
_settings_key_plain() {
  local LC_ALL=C
  [ "${#1}" -ge "$3" ] && [ "${#1}" -le "$4" ] || return 1
  case "$1" in [!A-Za-z0-9_]* | $2) return 1 ;; esac
}

_settings_key_when() { # "there 20261230082415Z me" -> a key, last changed on 2026-12-30 at 08:24 UTC
  local at="${1#there }"
  [ "$1" != none ] || { printf 'no key\n'; return; }
  printf 'a key, last changed on %s-%s-%s at %s:%s UTC\n' "${at:0:4}" "${at:4:2}" "${at:6:2}" "${at:8:2}" "${at:10:2}"
}

# --- the text of the sheet ----------------------------------------------------------------------

# _settings_key_body <add|replace|remove> <provider> <commit> — prints what is shown and signed
_settings_key_body() {
  local verb="$1" commit="$3" what to loosens command text from account
  wolfmux_provider_info "$2" || return 1
  _settings_key_state "$PROVIDER_KEYCHAIN"
  from="$(_settings_key_when "$SETTINGS_KEY_STATE")"
  account="${SETTINGS_KEY_ACCOUNT:-$(/usr/bin/id -un)}"
  if [ "$verb" = remove ]; then
    what="Remove the key of a provider" to="no key"
    loosens="Nothing: agents on $PROVIDER_VENDOR cannot work any more until there is a key again."
    command="security delete-generic-password -s $PROVIDER_KEYCHAIN -a $(_settings_word "$account")"
  else
    what="Add the key of a provider" to="the key that you typed"
    [ "$verb" = add ] || what="Replace the key of a provider"
    loosens="Agents can work with $PROVIDER_VENDOR on this key, and what they send goes to that company."
    [ "$PROVIDER_BILLING" != metered ] ||
      loosens="$loosens It costs money for each use. The setting WOLFMUX_METERED allows that, and is a change of its own."
    command="security add-generic-password -U -s $PROVIDER_KEYCHAIN -a $(_settings_word "$account") -l $(_settings_word "$PROVIDER_KEY_LABEL") -w"
  fi
  text="$what
$PROVIDER_VENDOR

For: every team of every project on this Mac
Before: $from
After: $to
The key is sent only to: $PROVIDER_BASE_URL

What this allows or changes: $loosens"
  "$JQ_BIN" -cnS --arg op "key-$verb" --arg provider "$2" --arg service "$PROVIDER_KEYCHAIN" --arg host "$PROVIDER_BASE_URL" \
    --arg old "$SETTINGS_KEY_STATE" --arg commit "$commit" --arg from "$from" --arg to "$to" --arg loosens "$loosens" \
    --arg command "$command" --arg text "$text" \
    '{op: $op, root: "", team: "", provider: $provider, service: $service, host: $host, old: $old, from: $from, to: $to,
      for: "every team of every project on this Mac", loosens: $loosens, command: $command, text: $text}
      + (if $op == "key-remove" then {} else {commit: $commit} end)'
}

_settings_ask_key() {
  local verb="${1:-}" provider="${2:-}" commit="${3:-}" body
  case "$verb:$#" in add:3 | replace:3 | remove:2) ;; *) die_usage "$SETTINGS_USAGE" ;; esac
  wolfmux_provider_info "$provider" || _settings_refuse "'$provider' is no provider that Wolfmux knows." 64
  [ "$verb" = remove ] || { [ "${#commit}" -eq 64 ] && _settings_key_plain "$commit" '*[!0-9a-f]*' 64 64; } ||
    _settings_refuse "This is not the sum of a key." 64
  body="$(_settings_key_body "$verb" "$provider" "$commit")" || exit "$?"
  case "$verb:$(printf '%s' "$body" | "$JQ_BIN" -r .old)" in
    add:there*) _settings_refuse "There is a key for '$provider' already: replace it." 64 ;;
    replace:none | remove:none) _settings_refuse "There is no key for '$provider'." 64 ;;
  esac
  printf '%s\n' "$body" | _touch_py ask || die "Nothing was asked."
}

# --- the change ---------------------------------------------------------------------------------

# _settings_accept_key — the signature was read and checked; the random digits and the key are still on stdin
_settings_accept_key() {
  local op provider commit="" random="" key="" is_made=1
  export -n key random # a caller can have exported these names
  op="$(_settings_field op)" provider="$(_settings_field provider)" commit="$(_settings_field commit)"
  wolfmux_provider_info "$provider" || _settings_refuse "'$provider' is no provider that Wolfmux knows."
  if [ "$op" != key-remove ]; then
    IFS= builtin read -r random || _settings_refuse "There is no key."
    IFS= builtin read -r key || [ -n "$key" ] || _settings_refuse "There is no key."
    _settings_key_plain "$random" '*[!0-9a-f]*' "$SETTINGS_KEY_RANDOM" "$SETTINGS_KEY_RANDOM" &&
      _settings_key_plain "$key" '*[!A-Za-z0-9._~+/=:-]*' "$SETTINGS_KEY_MIN" "$SETTINGS_KEY_MAX" ||
      _settings_refuse "The key has a character that no key has, or it is too short or too long."
    case "$key" in "$PROVIDER_KEY_PREFIX"*) ;; *) _settings_refuse "This key is not for '$provider'. $PROVIDER_KEY_SOURCE" ;; esac
    builtin printf '%s\n%s\n' "$random" "$key" | _touch_py key-fits "$provider" "$commit" ||
      _settings_refuse "The key is not the one that you confirmed."
  fi
  config_lock || _settings_refuse "Another change is being written." 75
  _settings_is_signed "$(_settings_key_body "${op#key-}" "$provider" "$commit")" ||
    _settings_refuse "The key of '$provider' has changed since it was shown. Choose the change again."
  _settings_key_state "$PROVIDER_KEYCHAIN" # again in this shell, for the account; still the signed one
  [ "$SETTINGS_KEY_STATE" = "$(_settings_field old)" ] || _settings_refuse "The key of '$provider' has changed since it was shown. Choose the change again."
  _settings_spend
  if [ "$op" = key-remove ]; then _settings_key_delete || is_made=0; else _settings_key_store || is_made=0; fi
  key="" random=""
  [ "$is_made" = 1 ] || _settings_key_not_made "$provider" "$(_settings_field old)"
  config_unlock
  say "changed: the key of $provider, ${op#key-} (touch $SETTINGS_CODE)"
}

# _settings_key_store — reads the caller's key. security answers 0 for a refused line, so only reading back counts.
_settings_key_store() {
  local account="${SETTINGS_KEY_ACCOUNT:-$(/usr/bin/id -un)}" stored="" is_same=1
  export -n stored
  _settings_key_plain "$account" '*[!A-Za-z0-9._@+-]*' 1 64 || return 1
  builtin printf 'add-generic-password -U -s %s -a %s -l "%s" -w %s\n' "$PROVIDER_KEYCHAIN" "$account" "$PROVIDER_KEY_LABEL" "$key" |
    /usr/bin/security -i >/dev/null 2>&1 || true
  # by service alone, as the launchers read it
  stored="$(/usr/bin/security find-generic-password -s "$PROVIDER_KEYCHAIN" -w 2>/dev/null)" || is_same=0
  [ "$stored" = "$key" ] || is_same=0
  stored=""
  [ "$is_same" = 1 ]
}

_settings_key_delete() { # one item, the one that was shown; done only when none of this service is left
  /usr/bin/security delete-generic-password -s "$PROVIDER_KEYCHAIN" -a "$SETTINGS_KEY_ACCOUNT" >/dev/null 2>&1 || true
  (_settings_key_state "$PROVIDER_KEYCHAIN" && [ "$SETTINGS_KEY_STATE" = none ]) 2>/dev/null
}

# _settings_key_not_made <provider> <state that was signed> — dies, and says what is in the Keychain now
_settings_key_not_made() {
  local now
  _touch_py note "$SETTINGS_NUMBER" "not made" || true
  now="$(_settings_key_state "$PROVIDER_KEYCHAIN" 2>/dev/null && printf '%s' "$SETTINGS_KEY_STATE")" || now=unknown
  config_unlock
  [ "$now" != "$2" ] || die "The key of '$1' could not be changed: it is as before. The touch is used up: choose the change again." 1
  case "$now" in
    none) die "The key of '$1' could not be stored, and there is no key now. The touch is used up: choose the change again." 1 ;;
    unknown) die "The key of '$1' could not be changed, and the Keychain cannot be read. The touch is used up." 1 ;;
    *) die "The key of '$1' was not changed as you confirmed, and the Keychain has another item for it now. The touch is used up: look at it in Keychain Access." 1 ;;
  esac
}
