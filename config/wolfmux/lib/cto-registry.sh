# shellcheck shell=bash
# lib/cto-registry.sh — release 5, task A: where the CTO team lives and which projects it may act on.
#
#   $WOLFMUX_DATA/cto/home           the CTO team's own repository (made by `teamctl cto start`)
#   $WOLFMUX_DATA/cto/team.json      "the CTO team was created once" (written by `cto start`)
#   $WOLFMUX_DATA/cto/projects.json  the registry: granted projects and the CTO's open requests
#   $WOLFMUX_DATA/cto/granted-keys   one project key per line, rewritten from the registry on
#                                    every write, so the 5-second badge redraw never runs jq
#   $WOLFMUX_DATA/cto/registry.sum   sha256 of projects.json and granted-keys, and the keys, written
#                                    only by _cto_registry_write (grant, revoke, request, reseal)
#   $WOLFMUX_DATA/cto/changes.log    append-only: one line per grant, revoke and reseal; the
#                                    granted keys must be what it explains (cto_registry_explained)
#   $WOLFMUX_DATA/cto/.lock          mkdir lock around every registry write
#
# Only the human grants and revokes (require_operator, then lib/operator.sh: operator_is_human
# and operator_confirm). The CTO lead may only ask (`teamctl cto request`), which files one
# message to the human. Every read here is safe with no CTO at all: it returns 1, prints nothing
# and writes nothing.
#
# Honest limits. Every agent runs as the same macOS user as the human, so none of this is a hard
# fence: an agent that sets out to edit projects.json, granted-keys AND registry.sum consistently,
# or to replace this file, gets what it wants. What this file does is make that deliberate and
# visible: an edit of the registry files by hand (printf >> granted-keys, : > granted-keys, a jq
# rewrite of projects.json) no longer matches registry.sum, every read then fails CLOSED (no
# project is granted, the human channel refuses, lib/cto-human.sh), and `teamctl cto projects`
# and `teamctl doctor` say so until the human runs `teamctl cto grant --reseal`. The guard keeps
# agents' tools out of $WOLFMUX_DATA/cto altogether (guard_private).

cto_dir() { printf '%s/cto\n' "$WOLFMUX_DATA"; }
cto_home() { printf '%s/cto/home\n' "$WOLFMUX_DATA"; }
cto_registry_file() { printf '%s/cto/projects.json\n' "$WOLFMUX_DATA"; }
cto_granted_keys_file() { printf '%s/cto/granted-keys\n' "$WOLFMUX_DATA"; }

# cto_exists — 0 when the CTO team was created once
cto_exists() { [ -f "$WOLFMUX_DATA/cto/team.json" ]; }

# _cto_phys <dir> — the physical path of an existing directory; the text itself otherwise
_cto_phys() {
  if [ -d "$1" ]; then (cd -P "$1" 2>/dev/null && pwd -P) || printf '%s\n' "$1"; else printf '%s\n' "${1%/}"; fi
}

# cto_is_home <root> — 0 when <root> is the CTO home (both compared after `cd -P`)
cto_is_home() {
  local home="$WOLFMUX_DATA/cto/home"
  [ -n "${1:-}" ] && [ -d "$home" ] && [ -d "$1" ] || return 1
  [ "$(_cto_phys "$1")" = "$(_cto_phys "$home")" ]
}

cto_registry_sum_file() { printf '%s/cto/registry.sum\n' "$WOLFMUX_DATA"; }

# _cto_sum_of <file> — the sha256 of a file, "none" when it is missing
_cto_sum_of() {
  if [ -f "$1" ]; then /usr/bin/shasum -a 256 <"$1" 2>/dev/null | /usr/bin/cut -c1-64; else printf 'none\n'; fi
}

# _cto_sum_text <projects.json> <granted-keys> — what registry.sum holds for these two files: their
# sha256, then the granted keys themselves ("key <k>" per line), which the badge
# (lib/cto-human.sh) compares with granted-keys using shell builtins only
_cto_sum_text() {
  local k
  printf 'projects %s\nkeys %s\n' "$(_cto_sum_of "$1")" "$(_cto_sum_of "$2")"
  [ -f "$2" ] || return 0
  while IFS= read -r k || [ -n "$k" ]; do
    printf 'key %s\n' "$k"
  done <"$2"
}

# --- the change log (second security round, fix 4) ----------------------------------------------
# $WOLFMUX_DATA/cto/changes.log: one line per grant, revoke or reseal, appended (never rewritten)
# by those commands only, after the registry write:
#   <UTC time> TAB <grant|revoke|reseal> TAB <key, or for reseal the kept keys joined by ,>
#   TAB <who: "human" when operator_is_human said so, else "unproven: <why>"> TAB <root>
# registry.sum is a plain sha256 that one line of shell recomputes; the log is the second record:
# the granted keys must be exactly what replaying the log gives, or every read fails closed and
# `teamctl cto projects` and `teamctl doctor` say what differs. Honest limit: a process running as
# the same macOS user can still rewrite the registry, the sum AND the log consistently. The guard
# (lib/guard.sh, guard_private: $WOLFMUX_DATA/cto) keeps guarded agents' tools out of the folder;
# what is left is a deliberate forgery, not one plain command.
cto_changes_file() { printf '%s/cto/changes.log\n' "$WOLFMUX_DATA"; }

# _cto_change_log <action> <key(s)> <root> — append one line. 1 when it cannot be written.
_cto_change_log() (
  umask 077
  who="unproven"
  if [ "$(type -t operator_is_human)" = function ]; then
    if operator_is_human >/dev/null 2>&1; then who=human; else who="unproven: ${OPERATOR_WHY:-no reason}"; fi
  fi
  line="$(printf '%s\t%s\t%s\t%s\t%s' "$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" "$who" "$3" | LC_ALL=C /usr/bin/tr -d '\000-\010\012-\037')"
  printf '%s\n' "$line" >>"$WOLFMUX_DATA/cto/changes.log"
)

# _cto_log_keys — the granted keys the log explains, sorted, one per line
_cto_log_keys() {
  local f="$WOLFMUX_DATA/cto/changes.log"
  [ -f "$f" ] || return 0
  /usr/bin/awk -F'\t' '
    $2 == "grant" { g[$3] = 1 }
    $2 == "revoke" { delete g[$3] }
    $2 == "reseal" { for (k in g) delete g[k]; n = split($3, ks, ","); for (i = 1; i <= n; i++) if (ks[i] != "") g[ks[i]] = 1 }
    END { for (k in g) print k }' "$f" | LC_ALL=C /usr/bin/sort
}

# cto_registry_explained — 0 when granted-keys holds exactly the keys the change log explains.
# 1 otherwise, with CTO_LOG_PROBLEM naming the keys that differ.
cto_registry_explained() {
  local keys="$WOLFMUX_DATA/cto/granted-keys" have want extra missing
  CTO_LOG_PROBLEM=""
  have="$( [ -f "$keys" ] && /usr/bin/grep -v '^$' "$keys" | LC_ALL=C /usr/bin/sort)"
  want="$(_cto_log_keys)"
  [ "$have" = "$want" ] && return 0
  extra="$(LC_ALL=C /usr/bin/comm -23 <(printf '%s\n' "$have" | /usr/bin/grep -v '^$') <(printf '%s\n' "$want" | /usr/bin/grep -v '^$') | /usr/bin/tr '\n' ' ')"
  missing="$(LC_ALL=C /usr/bin/comm -13 <(printf '%s\n' "$have" | /usr/bin/grep -v '^$') <(printf '%s\n' "$want" | /usr/bin/grep -v '^$') | /usr/bin/tr '\n' ' ')"
  CTO_LOG_PROBLEM="the CTO registry differs from its change log ($WOLFMUX_DATA/cto/changes.log)"
  [ -z "$extra" ] || CTO_LOG_PROBLEM="$CTO_LOG_PROBLEM: granted but never granted in the log: ${extra% }"
  [ -z "$missing" ] || CTO_LOG_PROBLEM="$CTO_LOG_PROBLEM; in the log but not granted: ${missing% }"
  return 1
}

# cto_changes_tail [<n>] — the last <n> (default 5) log lines, for cto projects and doctor
cto_changes_tail() {
  local f="$WOLFMUX_DATA/cto/changes.log"
  [ -f "$f" ] || return 0
  /usr/bin/tail -n "${1:-5}" "$f" | /usr/bin/awk -F'\t' '{ printf "  %s  %-7s %s  by %s\n", $1, $2, ($5 != "" ? $5 : $3), $4 }'
}

# cto_registry_intact — 0 when projects.json and granted-keys are what the last grant, revoke,
# request or reseal wrote (registry.sum matches), or when there is no registry at all. 1
# otherwise, with CTO_REGISTRY_PROBLEM saying why. Fails closed: an unreadable sum is a mismatch.
cto_registry_intact() {
  local dir="$WOLFMUX_DATA/cto" want got
  CTO_REGISTRY_PROBLEM=""
  if [ ! -e "$dir/projects.json" ] && [ ! -e "$dir/granted-keys" ] && [ ! -e "$dir/registry.sum" ]; then
    return 0
  fi
  if [ ! -f "$dir/registry.sum" ]; then
    CTO_REGISTRY_PROBLEM="the CTO registry has no checksum ($dir/registry.sum is missing): it was written outside teamctl"
    return 1
  fi
  want="$(/bin/cat "$dir/registry.sum" 2>/dev/null)" || want=""
  got="$(_cto_sum_text "$dir/projects.json" "$dir/granted-keys")"
  if [ -z "$want" ] || [ "$want" != "$got" ]; then
    CTO_REGISTRY_PROBLEM="the CTO registry was changed outside teamctl ($dir/projects.json or granted-keys does not match registry.sum)"
    return 1
  fi
  # the checksum is one line to recompute: the granted keys must also be what the log explains
  if ! cto_registry_explained; then
    CTO_REGISTRY_PROBLEM="$CTO_LOG_PROBLEM"
    return 1
  fi
  return 0
}

# cto_registry_problem_line — the line `teamctl cto projects` and `teamctl doctor` print for a
# broken registry; prints nothing and returns 1 when the registry is intact
cto_registry_problem_line() {
  ! cto_registry_intact || return 1
  printf '%s. Until the human checks it, no project is granted to the CTO and agents of every project are refused a message to the human. To check and accept it, from your own terminal: teamctl cto grant --reseal\n' "$CTO_REGISTRY_PROBLEM"
}

# cto_registry_doctor — one line for `teamctl doctor`: "ok" or the problem. Exit 0 / 1.
cto_registry_doctor() {
  local line
  if line="$(cto_registry_problem_line)"; then
    printf 'cto registry: BROKEN: %s\n' "$line"
    cto_changes_tail 3
    return 1
  fi
  [ -e "$WOLFMUX_DATA/cto/projects.json" ] || return 0
  printf 'cto registry: ok (matches registry.sum and its change log)\n'
  cto_changes_tail 3
}

# cto_granted_root <root> — 0 when <root> is granted and the registry is intact. One grep, no jq.
cto_granted_root() {
  local keys="$WOLFMUX_DATA/cto/granted-keys"
  [ -n "${1:-}" ] && [ -f "$keys" ] || return 1
  cto_registry_intact || return 1
  grep -qxF "$(project_key "$(_cto_phys "$1")")" "$keys" 2>/dev/null
}

# cto_project_root <name> — the root of a granted project by short name; 1 when unknown. The
# entry's key must be the project key of its root's real path, and that root must be granted:
# a hand-made entry naming another repository under a granted key reaches nothing.
cto_project_root() {
  local file="$WOLFMUX_DATA/cto/projects.json" out tab key root
  [ -n "${1:-}" ] && [ -f "$file" ] || return 1
  cto_registry_intact || return 1
  out="$("$JQ_BIN" -r --arg n "$1" 'first(.projects[]? | select(.name == $n) | [.root, .key] | @tsv) // empty' "$file" 2>/dev/null)" || return 1
  [ -n "$out" ] || return 1
  tab="$(printf '\t')"
  root="${out%%"$tab"*}" key="${out#*"$tab"}"
  [ -n "$root" ] && [ "$key" = "$(project_key "$(_cto_phys "$root")")" ] || return 1
  cto_granted_root "$root" || return 1
  printf '%s\n' "$root"
}

# cto_project_name <root> — the short name of a granted root; 1 when not granted
cto_project_name() {
  local file="$WOLFMUX_DATA/cto/projects.json" out
  [ -n "${1:-}" ] && [ -f "$file" ] || return 1
  cto_registry_intact || return 1
  out="$("$JQ_BIN" -r --arg k "$(project_key "$(_cto_phys "$1")")" 'first(.projects[]? | select(.key == $k) | .name) // empty' "$file" 2>/dev/null)" || return 1
  [ -n "$out" ] || return 1
  printf '%s\n' "$out"
}

# cto_projects_tsv — "<name>\t<root>\t<key>\t<granted_at>" per granted project; nothing when the
# registry is not intact
cto_projects_tsv() {
  local file="$WOLFMUX_DATA/cto/projects.json"
  [ -f "$file" ] || return 0
  cto_registry_intact || return 0
  "$JQ_BIN" -r '.projects[]? | [.name, .root, .key, .granted_at] | @tsv' "$file" 2>/dev/null || true
}

# cto_registry_lock / cto_registry_unlock — a mkdir lock holding the holder's pid and time.
# Broken when its holder is dead, or when it names no holder and is older than 10 s (the holder
# died between mkdir and the pid write). A live holder is waited for however long it holds:
# `cto start` (lib/cto.sh) holds this lock for the whole start, which can pass 10 s.
# Waits up to 30 s (CTO_LOCK_TRIES x 0.1 s), then answers 1. Only writers call it: it creates
# the cto directory.
#
# Breaking takes a second lock (.lock.breaking), reads the lock again under it and deletes it only
# when it is still the one judged stale (same pid and time), so two breakers cannot both win and a
# lock taken fresh in between is never removed. (A first version renamed the lock aside and put it
# back on a mismatch; a third process could take the lock in that gap, and two held it.) Unlocking removes the lock only when its pid is this
# process's ($$, which a subshell shares), so a command never removes a lock it does not hold.
# A live pid written into .lock/pid by hand blocks every write; the human breaks it with
# `teamctl cto revoke --force`.
CTO_LOCK_STALE="${CTO_LOCK_STALE:-10}"

# _cto_lock_break <guard> <holder seen> <ts seen> — 0 when this process removed that stale lock
_cto_lock_break() {
  local guard="$1" brk="$1.breaking" pid ts bts now rc=1
  # One breaker at a time: a second mkdir lock. Under it the lock is read again and removed only
  # when it is still the one judged stale. Nobody else removes .lock meanwhile: its holder is dead
  # (or named none for 10 s) and every other breaker waits here. A breaker that died inside this
  # leaves .lock.breaking behind; it is cleared after CTO_LOCK_STALE seconds.
  if ! /bin/mkdir "$brk" 2>/dev/null; then
    bts="$(/usr/bin/stat -f %m "$brk" 2>/dev/null || true)"
    now="$(date +%s)"
    case "$bts" in "" | *[!0-9]*) return 1 ;; esac
    [ $((now - bts)) -gt "$CTO_LOCK_STALE" ] && /bin/rmdir "$brk" 2>/dev/null
    return 1
  fi
  pid="$(/bin/cat "$guard/pid" 2>/dev/null || true)"
  ts="$(/bin/cat "$guard/ts" 2>/dev/null || true)"
  if [ -d "$guard" ] && [ "$pid" = "$2" ] && [ "$ts" = "$3" ]; then
    /bin/rm -rf "$guard" 2>/dev/null && rc=0
  fi
  /bin/rmdir "$brk" 2>/dev/null || true
  return "$rc"
}

cto_registry_lock() {
  local guard="$WOLFMUX_DATA/cto/.lock" tries=0 started now holder ts max="${CTO_LOCK_TRIES:-300}"
  /bin/mkdir -p "$WOLFMUX_DATA/cto" 2>/dev/null || return 1
  while [ "$tries" -lt "$max" ]; do
    if /bin/mkdir "$guard" 2>/dev/null; then
      printf '%s\n' "$$" >"$guard/pid" 2>/dev/null || true
      date +%s >"$guard/ts" 2>/dev/null || true
      return 0
    fi
    holder="$(/bin/cat "$guard/pid" 2>/dev/null || true)"
    ts="$(/bin/cat "$guard/ts" 2>/dev/null || true)"
    case "$holder" in *[!0-9]*) holder="" ;; esac
    if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then
      _cto_lock_break "$guard" "$holder" "$ts" || true
      tries=$((tries + 1))
      continue
    fi
    now="$(date +%s)"
    started="$ts"
    case "$started" in "" | *[!0-9]*) started="$(/usr/bin/stat -f %m "$guard" 2>/dev/null || printf '%s' "$now")" ;; esac
    case "$started" in "" | *[!0-9]*) started="$now" ;; esac
    if [ -z "$holder" ] && [ $((now - started)) -gt "$CTO_LOCK_STALE" ]; then
      _cto_lock_break "$guard" "" "$ts" || true
      tries=$((tries + 1))
      continue
    fi
    tries=$((tries + 1))
    sleep 0.1
  done
  return 1
}
cto_registry_unlock() {
  local guard="$WOLFMUX_DATA/cto/.lock"
  [ "$(/bin/cat "$guard/pid" 2>/dev/null || true)" = "$$" ] || return 0
  /bin/rm -rf "$guard" 2>/dev/null || true
}

# _cto_lock_force — teamctl cto revoke --force: remove the lock whoever holds it. Prints who did.
_cto_lock_force() {
  local guard="$WOLFMUX_DATA/cto/.lock" holder aside
  if [ ! -d "$guard" ]; then
    say "the CTO registry is not locked"
    return 0
  fi
  holder="$(/bin/cat "$guard/pid" 2>/dev/null || true)"
  aside="$guard.forced.$$.$RANDOM"
  /bin/mv "$guard" "$aside" 2>/dev/null && /bin/rm -rf "$aside" 2>/dev/null
  if [ -n "$holder" ] && kill -0 "$holder" 2>/dev/null; then
    say "broke the CTO registry lock held by the live process $holder ($(/bin/ps -o args= -p "$holder" 2>/dev/null | /usr/bin/cut -c1-80))"
  else
    say "broke the CTO registry lock (holder: ${holder:-none named})"
  fi
}

# --- registry writes (the caller holds the lock) ------------------------------------------
# _cto_registry_read — the registry as one line of JSON. 1 when it cannot be read, 2 when it is not
# intact (CTO_REGISTRY_PROBLEM): no write builds on a hand-edited registry, so a later grant,
# revoke or request cannot launder the edit into a fresh registry.sum. Only the reseal reads it raw.
_cto_registry_read() {
  local file="$WOLFMUX_DATA/cto/projects.json"
  cto_registry_intact || return 2
  if [ -f "$file" ]; then
    "$JQ_BIN" -c '.' "$file" 2>/dev/null || return 1
  else
    printf '%s\n' '{"version":1,"projects":[],"requests":[]}'
  fi
}

# _cto_registry_write <json> — temp file, mv -f, then granted-keys from the result
# Security fix 9: a subshell with umask 077 (the files are the user's alone; other macOS users
# cannot read who is granted) and mktemp names (a fixed name.tmp.$$ could be planted beforehand
# as a symlink, and the write would follow it). The same user can still write them: see fix 1.
_cto_registry_write() (
  umask 077
  local dir="$WOLFMUX_DATA/cto" tmp ktmp stmp
  tmp="$(/usr/bin/mktemp "$dir/projects.json.XXXXXX")" || exit 1
  ktmp="$(/usr/bin/mktemp "$dir/granted-keys.XXXXXX")" || { /bin/rm -f "$tmp"; exit 1; }
  stmp="$(/usr/bin/mktemp "$dir/registry.sum.XXXXXX")" || { /bin/rm -f "$tmp" "$ktmp"; exit 1; }
  if ! printf '%s\n' "$1" | "$JQ_BIN" -e '.' >"$tmp" 2>/dev/null ||
    ! "$JQ_BIN" -r '.projects[]?.key' "$tmp" >"$ktmp" 2>/dev/null ||
    ! _cto_sum_text "$tmp" "$ktmp" >"$stmp" 2>/dev/null; then
    /bin/rm -f "$tmp" "$ktmp" "$stmp"
    exit 1
  fi
  # granted-keys first (on a revoke the key goes before the entry): a reader between the moves
  # sees a checksum mismatch, so it fails closed
  /bin/mv -f "$ktmp" "$dir/granted-keys" && /bin/mv -f "$tmp" "$dir/projects.json" && /bin/mv -f "$stmp" "$dir/registry.sum"
)

# _cto_registry_die <what failed> — unlock and die, naming a broken registry when that is why
_cto_registry_die() {
  cto_registry_unlock
  if ! cto_registry_intact; then
    die "$CTO_REGISTRY_PROBLEM. Nothing was changed. The human checks and accepts it from their own terminal: teamctl cto grant --reseal" 77
  fi
  die "$1"
}

# _cto_in_project <root> <command...> — run <command> in a subshell with that project loaded
_cto_in_project() {
  local root="$1"
  shift
  (
    ROOT="$root"
    PROJECT_KEY="$(project_key "$root")"
    PROJECT_STATE="$WOLFMUX_DATA/state/$PROJECT_KEY"
    PROJECT_TREES="$WOLFMUX_DATA/worktrees/$PROJECT_KEY"
    team_paths "$WOLFMUX_DEFAULT_TEAM"
    "$@"
  )
}

_cto_team_list() { type team_list >/dev/null 2>&1 && team_list 2>/dev/null; return 0; }

# _cto_team_count — teams on record over every granted project
_cto_team_count() {
  local total=0 n name root key at
  while IFS="$(printf '\t')" read -r name root key at; do
    [ -n "$root" ] || continue
    n="$(_cto_in_project "$root" _cto_team_list | wc -l | tr -d ' ')"
    total=$((total + ${n:-0}))
  done <<EOF
$(cto_projects_tsv)
EOF
  printf '%s\n' "$total"
}

# _cto_preset_apply_teams <preset> — in a loaded project: the preset on each of its teams
_cto_preset_apply_teams() {
  local t applied=0
  for t in $(_cto_team_list); do
    team_paths "$t"
    preset_apply "$1" && applied=$((applied + 1))
  done
  say "preset $1: applied to $applied team(s) of $(basename "$ROOT")"
}

# _cto_root_safe <root> — 0 when <root> holds no control character and none of the characters a
# shell treats specially inside or outside double quotes ($ ` \ " ' ! ; & | < > ( ) { } [ ] * ? # ~).
# A root is printed for the human to paste (`teamctl cto grant <root>`), so a folder named
# x$(...) would run in the human's shell; such a root is refused at request, grant and reseal.
# Spaces and non-ASCII letters are fine.
_cto_root_safe() {
  local bad='$`"\!;&|<>(){}[]*?#~'"'" i c
  [ -n "${1:-}" ] || return 1
  # control characters (a trailing newline too: $(...) drops it, so the text differs)
  [ "$(printf '%s' "$1" | LC_ALL=C /usr/bin/tr -d '\000-\037\177')" = "$1" ] || return 1
  i=0
  while [ "$i" -lt "${#bad}" ]; do
    c="${bad:$i:1}"
    case "$1" in *"$c"*) return 1 ;; esac
    i=$((i + 1))
  done
  return 0
}

# _cto_root_refusal <root> — the one line for an unsafe root, the root shown with %q
_cto_root_refusal() {
  printf 'the folder name %s holds a shell character ($ ` \\ " '"'"' ! ; & | < > ( ) { } [ ] * ? # ~) or a control character; the CTO does not take it (a command naming it could run code when pasted). Rename the folder first.' "$(printf '%q' "$1")"
}

# _cto_repo_arg <path> — the repository root of <path>, or die 64
_cto_repo_arg() {
  local root
  [ -n "${1:-}" ] || die_usage "say which project: teamctl cto grant <path> | --all"
  [ -d "$1" ] || die_usage "not a directory: $1"
  root="$(repo_root_of "$1")" || die_usage "not inside a git repository: $1"
  _cto_root_safe "$root" || die_usage "$(_cto_root_refusal "$root")"
  printf '%s\n' "$root"
}

# _cto_grant_one <root> <preset> — add one project; idempotent
_cto_grant_one() {
  local root="$1" preset="$2" key json name base n at existing count
  key="$(project_key "$root")"
  cto_registry_lock || die "the CTO registry is busy ($(cto_dir)/.lock); try again"
  json="$(_cto_registry_read)" || {
    _cto_registry_die "the CTO registry cannot be read: $(cto_registry_file)"
  }
  existing="$(printf '%s' "$json" | "$JQ_BIN" -r --arg k "$key" 'first(.projects[] | select(.key == $k) | .name) // empty')"
  if [ -n "$existing" ]; then
    cto_registry_unlock
    say "already granted: $existing ($root)"
  else
    base="$(sanitize_name "$(basename "$root")")"
    [ -n "$base" ] || base=project
    name="$base" n=1
    # "cto" is reserved (security fix 10): it is the CTO team's own name in every address
    while [ "$name" = cto ] || printf '%s' "$json" | "$JQ_BIN" -e --arg n "$name" 'any(.projects[]; .name == $n)' >/dev/null 2>&1; do
      n=$((n + 1))
      name="$base-$n"
    done
    at="$(now_iso)"
    json="$(printf '%s' "$json" | "$JQ_BIN" -c --arg n "$name" --arg r "$root" --arg k "$key" --arg at "$at" '
      .version = 1
      | .projects = ((.projects // []) + [{name: $n, root: $r, key: $k, granted_by: "human", granted_at: $at, parent: ""}])
      | .requests = [(.requests // [])[] | select(.root != $r)]')"
    if ! _cto_registry_write "$json"; then
      cto_registry_unlock
      die "could not write the CTO registry: $(cto_registry_file)"
    fi
    _cto_change_log grant "$key" "$root" || warn "could not append to $(cto_changes_file); the registry now reads as broken until: teamctl cto grant --reseal"
    cto_registry_unlock
    say "granted: $name ($root)"
    count="$(_cto_team_count)"
    if [ "${count:-0}" -gt 5 ]; then
      warn "the CTO now manages $count teams; past 5 is a caution, not a limit"
    fi
    if [ -n "${TEAMCTL_SELF:-}" ] && [ -x "$TEAMCTL_SELF" ]; then
      say ""
      say "== instruction files in $name (teamctl doctor --prompts)"
      (WOLFMUX_ROOT="$root" "$TEAMCTL_SELF" doctor --prompts 2>&1) || true
    fi
  fi
  if [ -n "$preset" ]; then
    if type preset_apply >/dev/null 2>&1; then
      _cto_in_project "$root" _cto_preset_apply_teams "$preset" || true
    else
      say "--preset needs lib/preset.sh (preset_apply), which is not loaded; nothing applied"
    fi
  fi
  return 0
}

# _cto_state_roots — "<state key>\t<root>" for each project state dir: the first meta.json
# (project level, then teams/*) that names a root
_cto_state_roots() {
  local st meta root
  for st in "$WOLFMUX_DATA"/state/*/; do
    [ -d "$st" ] || continue
    root=""
    for meta in "$st"meta.json "$st"teams/*/meta.json; do
      [ -f "$meta" ] || continue
      root="$("$JQ_BIN" -r '.root // empty' "$meta" 2>/dev/null || true)"
      [ -n "$root" ] && break
    done
    [ -n "$root" ] || continue
    printf '%s\t%s\n' "$(basename "$st")" "$root"
  done
}

# _cto_require_human <what was typed> [noconfirm] — after require_operator: the process tree must
# show the human's own terminal (lib/operator.sh, which ignores the environment, so an agent's
# `env -u TEAM_ROLE -u TMUX_PANE` does not pass), then one "yes" typed on it. Loads operator.sh
# when the launcher did not; refuses (77) when it cannot be loaded: no check, no grant.
_cto_require_human() {
  if ! type operator_is_human >/dev/null 2>&1; then
    # shellcheck source=/dev/null
    . "$WOLFMUX_HOME/lib/operator.sh" 2>/dev/null || true
  fi
  type operator_is_human operator_confirm >/dev/null 2>&1 ||
    die "'teamctl $1' cannot check that you are the human (lib/operator.sh is missing), so it is refused" 77
  if ! operator_is_human; then
    die "'teamctl $1' is the human's alone, from their own terminal window, and this does not look like one: $OPERATOR_WHY. Nothing was changed." 77
  fi
  [ "${2:-}" = noconfirm ] && return 0
  operator_confirm "teamctl $1" || die "'teamctl $1' was not confirmed; nothing was changed" 77
}

# _cto_reseal_entry_ok <root> <key> <name> — sets CTO_RESEAL_WHY and returns 1 when an entry of a
# broken registry cannot be kept
_cto_reseal_entry_ok() {
  CTO_RESEAL_WHY=""
  if [ -z "$1" ] || [ ! -d "$1" ]; then
    CTO_RESEAL_WHY="its folder is gone"
  elif [ "$2" != "$(project_key "$(_cto_phys "$1")")" ]; then
    CTO_RESEAL_WHY="its key is not the key of its folder (the entry was edited)"
  elif ! _cto_valid_name_word "$3"; then
    CTO_RESEAL_WHY="its name is not a plain word"
  elif cto_is_home "$1"; then
    CTO_RESEAL_WHY="it is the CTO home"
  elif ! _cto_root_safe "$1"; then
    CTO_RESEAL_WHY="its folder name holds a shell or control character"
  fi
  [ -z "$CTO_RESEAL_WHY" ]
}

# _cto_valid_name_word <name> — a registry short name: [A-Za-z0-9._-], 1-64, no dot or dash first
_cto_valid_name_word() {
  case "$1" in "" | .* | -* | *[!A-Za-z0-9._-]*) return 1 ;; esac
  [ "${#1}" -le 64 ]
}

# _cto_reseal — teamctl cto grant --reseal: the human looks at a registry that no longer matches
# registry.sum, and accepts what can be kept. An entry is kept only when its folder exists, its
# key is the project key of that folder's real path, and its name is a plain word; granted-keys
# is rebuilt from the kept entries (never taken from the old file), and registry.sum written.
_cto_reseal() {
  local file="$WOLFMUX_DATA/cto/projects.json" raw rows idx name root key keep="" tab n=0 shown=""
  tab="$(printf '\t')"
  cto_registry_lock || die "the CTO registry is busy ($(cto_dir)/.lock); try again, or: teamctl cto revoke --force"
  if cto_registry_intact; then
    cto_registry_unlock
    say "the CTO registry matches registry.sum; nothing to reseal"
    return 0
  fi
  if [ -f "$file" ]; then
    raw="$("$JQ_BIN" -c '{version: 1, projects: [(.projects // [])[] | objects], requests: [(.requests // [])[] | objects]}' "$file" 2>/dev/null)" || {
      cto_registry_unlock
      die "$file is not valid JSON. Move it away, then run teamctl cto grant --reseal again (nothing will be granted)"
    }
  else
    raw='{"version":1,"projects":[],"requests":[]}'
  fi
  rows="$(printf '%s' "$raw" | "$JQ_BIN" -r '.projects | to_entries[] | [(.key | tostring), (.value.name // "" | tostring), (.value.root // "" | tostring), (.value.key // "" | tostring)] | @tsv')"
  say "$CTO_REGISTRY_PROBLEM."
  while IFS="$tab" read -r idx name root key; do
    [ -n "$idx" ] || continue
    if _cto_reseal_entry_ok "$root" "$key" "$name"; then
      keep="$keep${keep:+,}$idx"
      n=$((n + 1))
      shown="$shown  keep:   $name ($root)
"
    else
      shown="$shown  DROP:   ${name:-?} ($root): $CTO_RESEAL_WHY
"
    fi
  done <<EOF
$rows
EOF
  printf '%s' "${shown:-  (no projects in the registry)
}"
  if ! operator_confirm "reseal the CTO registry with the $n project(s) marked keep"; then
    cto_registry_unlock
    die "not resealed: nothing was changed" 77
  fi
  raw="$(printf '%s' "$raw" | "$JQ_BIN" -c --argjson keep "[$keep]" '.projects = [.projects | to_entries[] | select(.key as $i | $keep | any(.[]; . == $i)) | .value]')"
  if ! _cto_registry_write "$raw"; then
    cto_registry_unlock
    die "could not write the CTO registry: $(cto_registry_file)"
  fi
  # the reseal is a log entry too: the kept keys become what the log explains from here on
  _cto_change_log reseal "$(printf '%s' "$raw" | "$JQ_BIN" -r '[.projects[].key] | join(",")')" "" ||
    warn "could not append to $(cto_changes_file); the registry still reads as broken"
  cto_registry_unlock
  say "resealed: $n project(s) granted"
}

# teamctl cto grant <path> | --all [--preset delivery] | --reseal
cto_cmd_grant() {
  local path="" all=0 preset="" key root real reseal=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --all) all=1 ;;
      --reseal) reseal=1 ;;
      --preset)
        [ "$#" -ge 2 ] || die_usage "--preset needs a name (teamctl cto grant <path> --preset delivery)"
        preset="$2"
        shift
        ;;
      --preset=*) preset="${1#--preset=}" ;;
      -*) die_usage "unknown option for cto grant: $1 (teamctl cto grant <path>|--all [--preset delivery])" ;;
      *)
        [ -z "$path" ] || die_usage "cto grant takes one path (teamctl cto grant <path>|--all [--preset delivery])"
        path="$1"
        ;;
    esac
    shift
  done
  require_operator "cto grant" "every project you grant" "teamctl cto request <path> \"<why>\" (CTO lead) or ask your lead"
  case "$preset" in "" | delivery) ;; *) die_usage "unknown preset: $preset (the one preset is delivery)" ;; esac
  if [ "$reseal" = 1 ]; then
    [ -z "$path" ] && [ "$all" = 0 ] && [ -z "$preset" ] || die_usage "cto grant --reseal takes nothing else"
    _cto_require_human "cto grant --reseal" noconfirm # the reseal asks once it has shown the list
    _cto_reseal
    return
  fi
  if [ "$all" = 1 ]; then
    _cto_require_human "cto grant --all (every project with a Wolfmux state folder)"
  else
    _cto_require_human "cto grant $path"
  fi
  if [ "$all" = 1 ]; then
    [ -z "$path" ] || die_usage "cto grant takes a path or --all, not both"
    while IFS="$(printf '\t')" read -r key root; do
      [ -n "$root" ] || continue
      if [ ! -d "$root" ]; then
        say "skipped $root: it is gone (state $key)"
        continue
      fi
      if ! real="$(repo_root_of "$root")"; then
        say "skipped $root: not a git repository"
        continue
      fi
      if ! _cto_root_safe "$real"; then
        say "skipped $(printf '%q' "$real"): its folder name holds a shell or control character"
        continue
      fi
      # meta.json is a plain file any agent can write: its root counts only when the state folder
      # it sits in is that root's own (project_key of the real path), as Wolfmux itself made it
      if [ "$key" != "$(project_key "$(_cto_phys "$real")")" ]; then
        say "skipped $(printf '%q' "$real"): the state folder $key is not that project's own (a meta.json naming another root)"
        continue
      fi
      if cto_is_home "$real"; then
        say "skipped $real: the CTO home is not a managed project"
        continue
      fi
      _cto_grant_one "$real" "$preset"
    done <<EOF
$(_cto_state_roots)
EOF
    return 0
  fi
  root="$(_cto_repo_arg "$path")" || exit $?
  if cto_is_home "$root"; then die_usage "the CTO home is not a managed project: $root"; fi
  _cto_grant_one "$root" "$preset"
}

# teamctl cto revoke <path>|<name> — the entry and its key go; the project itself is untouched
# teamctl cto revoke --force [<path>|<name>] — first break the registry lock, whoever holds it
cto_cmd_revoke() {
  local force=0
  if [ "${1:-}" = --force ]; then
    force=1
    shift
  fi
  if [ "$force" = 1 ] && [ "$#" -eq 0 ]; then
    require_operator "cto revoke --force" "every project you grant" "ask your lead"
    _cto_require_human "cto revoke --force (break the CTO registry lock)"
    _cto_lock_force
    return 0
  fi
  [ "$#" -eq 1 ] && [ -n "$1" ] || die_usage "teamctl cto revoke [--force] <path>|<name>"
  require_operator "cto revoke" "every project you grant" "teamctl cto request <path> \"<why>\" (CTO lead) or ask your lead"
  _cto_require_human "cto revoke $1"
  [ "$force" = 0 ] || _cto_lock_force
  local arg="$1" root key json gone
  if [ -d "$arg" ] && root="$(repo_root_of "$arg")"; then
    :
  else
    case "$arg" in /*) root="${arg%/}" ;; *) root="$PWD/${arg%/}" ;; esac
  fi
  # the real path (security fix 10): a symlink or a /tmp vs /private/tmp spelling still matches
  root="$(_cto_phys "$root")"
  key="$(project_key "$root")"
  cto_registry_lock || die "the CTO registry is busy ($(cto_dir)/.lock); try again"
  json="$(_cto_registry_read)" || {
    _cto_registry_die "the CTO registry cannot be read: $(cto_registry_file)"
  }
  gone="$(printf '%s' "$json" | "$JQ_BIN" -r --arg k "$key" --arg r "$root" --arg n "$arg" \
    '[.projects[] | select(.key == $k or .root == $r or .name == $n) | .name] | join(", ")')"
  if [ -z "$gone" ]; then
    cto_registry_unlock
    die "not granted: $arg (teamctl cto projects lists what is)"
  fi
  local gonekeys gk
  gonekeys="$(printf '%s' "$json" | "$JQ_BIN" -r --arg k "$key" --arg r "$root" --arg n "$arg" \
    '.projects[] | select(.key == $k or .root == $r or .name == $n) | .key')"
  json="$(printf '%s' "$json" | "$JQ_BIN" -c --arg k "$key" --arg r "$root" --arg n "$arg" \
    '.projects = [.projects[] | select((.key == $k or .root == $r or .name == $n) | not)]')"
  if ! _cto_registry_write "$json"; then
    cto_registry_unlock
    die "could not write the CTO registry: $(cto_registry_file)"
  fi
  while IFS= read -r gk; do
    [ -n "$gk" ] || continue
    _cto_change_log revoke "$gk" "$root" || warn "could not append to $(cto_changes_file); the registry now reads as broken until: teamctl cto grant --reseal"
  done <<EOF
$gonekeys
EOF
  cto_registry_unlock
  say "revoked: $gone ($root). Its teams and store are untouched."
}

# _cto_request_msg <root> <why> — in the loaded (home) project: one message to the human
_cto_request_msg() {
  local root="$1" why="$2" id body kind
  kind="$(store_kind)"
  [ "$kind" = native ] || die "the CTO home uses Beads; the CTO reaches native stores only (teamctl store native moves it)"
  if type store_native_ensure >/dev/null 2>&1; then store_native_ensure >/dev/null 2>&1 || true; fi
  body="The CTO lead asks to manage the project $root.
Why: $why
To allow it, from your own terminal: teamctl cto grant $(printf '%q' "$root")
To say no, do nothing; the CTO keeps working without it."
  id="$(store_msg_create "$(team_identity cto "$WOLFMUX_LEAD_ROLE")" "${WOLFMUX_HUMAN:-human}" "CTO asks for project $(basename "$root")" "$body")" || return 1
  [ -n "$id" ] || return 1
  if type mail_announce >/dev/null 2>&1; then
    mail_announce create "$(store_item_json "$id" 2>/dev/null)" "$(team_identity cto "$WOLFMUX_LEAD_ROLE")" >/dev/null 2>&1 || true
  fi
  printf '%s\n' "$id"
}

# teamctl cto request <path> "<why>" — the CTO lead asks the human for a project
cto_cmd_request() {
  local path="${1:-}" why="${2:-}" root home id json at
  caller_require_proven
  if [ "$CALLER_ROLE" != "${WOLFMUX_LEAD_ROLE:-lead}" ] || [ "$CALLER_TEAM" != cto ]; then
    die "'teamctl cto request' is the CTO lead's way to ask the human for a project. Ask your lead instead: teamctl send lead \"<what and why>\"" 77
  fi
  [ "$#" -eq 2 ] && [ -n "$why" ] || die_usage "teamctl cto request <path> \"<why>\""
  [ -d "$path" ] || die_usage "not a directory: $path"
  root="$(repo_root_of "$path")" || die_usage "not inside a git repository: $path"
  _cto_root_safe "$root" || die_usage "$(_cto_root_refusal "$root")"
  if cto_is_home "$root"; then die_usage "the CTO home is not a managed project: $root"; fi
  if cto_granted_root "$root"; then
    say "already granted: $(cto_project_name "$root" 2>/dev/null || basename "$root") ($root)"
    return 0
  fi
  home="$(cto_home)"
  id="$(_cto_in_project "$home" _cto_request_msg "$root" "$why")" || die "could not file the request to the human"
  at="$(now_iso)"
  cto_registry_lock || die "the CTO registry is busy ($(cto_dir)/.lock); the message $id was sent"
  json="$(_cto_registry_read)" || {
    _cto_registry_die "the CTO registry cannot be read: $(cto_registry_file)"
  }
  json="$(printf '%s' "$json" | "$JQ_BIN" -c --arg r "$root" --arg w "$why" --arg at "$at" --arg m "$id" --arg by "$(team_identity cto "$WOLFMUX_LEAD_ROLE")" '
    .version = 1 | .projects = (.projects // [])
    | .requests = ([(.requests // [])[] | select(.root != $r)] + [{root: $r, why: $w, by: $by, at: $at, msg: $m}])')"
  if ! _cto_registry_write "$json"; then
    cto_registry_unlock
    die "could not write the CTO registry: $(cto_registry_file); the message $id was sent"
  fi
  cto_registry_unlock
  say "asked the human for $root (message $id)"
}

_cto_project_facts() { # in a loaded project: "<teams>\t<store>"
  printf '%s\t%s\n' "$(_cto_team_list | wc -l | tr -d ' ')" "$(store_kind 2>/dev/null || printf '?')"
}

# teamctl cto projects [--json]
cto_cmd_projects() {
  local json=0 name root key at facts teams store tab rows="" problem
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --json) json=1 ;;
      *) die_usage "unknown option for cto projects: $1 (teamctl cto projects [--json])" ;;
    esac
    shift
  done
  tab="$(printf '\t')"
  if problem="$(cto_registry_problem_line)"; then
    if [ "$json" = 1 ]; then printf 'warning: %s\n' "$problem" >&2; else say "warning: $problem"; fi
  fi
  while IFS="$tab" read -r name root key at; do
    [ -n "$name" ] || continue
    facts="$(_cto_in_project "$root" _cto_project_facts)"
    teams="${facts%%"$tab"*}" store="${facts#*"$tab"}"
    rows="$rows$name$tab$root$tab$key$tab$at$tab$teams$tab$store
"
  done <<EOF
$(cto_projects_tsv)
EOF
  if [ "$json" = 1 ]; then
    printf '%s' "$rows" | "$JQ_BIN" -R -s -c '[split("\n")[] | select(length > 0) | split("\t")
      | {name: .[0], root: .[1], key: .[2], granted_at: .[3], teams: (.[4] | tonumber? // 0), store: .[5]}]'
    return 0
  fi
  if [ -z "$rows" ]; then
    say "no projects granted (the human grants one: teamctl cto grant <path>)"
  else
    printf '%-20s %-50s %-20s %5s %s\n' NAME ROOT GRANTED TEAMS STORE
    printf '%s' "$rows" | while IFS="$tab" read -r name root key at teams store; do
      printf '%-20s %-50s %-20s %5s %s\n' "$name" "$(short_path "$root")" "$at" "$teams" "$store"
    done
  fi
  if [ -f "$(cto_changes_file)" ]; then
    printf 'last changes (%s):\n' "$(short_path "$(cto_changes_file)")"
    cto_changes_tail 5
  fi
}
