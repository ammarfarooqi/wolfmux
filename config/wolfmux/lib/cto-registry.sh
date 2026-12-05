# shellcheck shell=bash
# lib/cto-registry.sh — release 5, task A: where the CTO team lives and which projects it may act on.
#
#   $WOLFMUX_DATA/cto/home           the CTO team's own repository (made by `teamctl cto start`)
#   $WOLFMUX_DATA/cto/team.json      "the CTO team was created once" (written by `cto start`)
#   $WOLFMUX_DATA/cto/projects.json  the registry: granted projects and the CTO's open requests
#   $WOLFMUX_DATA/cto/granted-keys   one project key per line, rewritten from the registry on
#                                    every write, so the 5-second badge redraw never runs jq
#   $WOLFMUX_DATA/cto/.lock          mkdir lock around every registry write
#
# Only the human grants and revokes (require_operator). The CTO lead may only ask
# (`teamctl cto request`), which files one message to the human. Every read here is safe with no
# CTO at all: it returns 1, prints nothing and writes nothing.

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

# cto_granted_root <root> — 0 when <root> is granted. One grep, no jq.
cto_granted_root() {
  local keys="$WOLFMUX_DATA/cto/granted-keys"
  [ -n "${1:-}" ] && [ -f "$keys" ] || return 1
  grep -qxF "$(project_key "$(_cto_phys "$1")")" "$keys" 2>/dev/null
}

# cto_project_root <name> — the root of a granted project by short name; 1 when unknown
cto_project_root() {
  local file="$WOLFMUX_DATA/cto/projects.json" out
  [ -n "${1:-}" ] && [ -f "$file" ] || return 1
  out="$("$JQ_BIN" -r --arg n "$1" 'first(.projects[]? | select(.name == $n) | .root) // empty' "$file" 2>/dev/null)" || return 1
  [ -n "$out" ] || return 1
  printf '%s\n' "$out"
}

# cto_project_name <root> — the short name of a granted root; 1 when not granted
cto_project_name() {
  local file="$WOLFMUX_DATA/cto/projects.json" out
  [ -n "${1:-}" ] && [ -f "$file" ] || return 1
  out="$("$JQ_BIN" -r --arg k "$(project_key "$(_cto_phys "$1")")" 'first(.projects[]? | select(.key == $k) | .name) // empty' "$file" 2>/dev/null)" || return 1
  [ -n "$out" ] || return 1
  printf '%s\n' "$out"
}

# cto_projects_tsv — "<name>\t<root>\t<key>\t<granted_at>" per granted project
cto_projects_tsv() {
  local file="$WOLFMUX_DATA/cto/projects.json"
  [ -f "$file" ] || return 0
  "$JQ_BIN" -r '.projects[]? | [.name, .root, .key, .granted_at] | @tsv' "$file" 2>/dev/null || true
}

# cto_registry_lock / cto_registry_unlock — a mkdir lock holding the holder's pid and time.
# Broken when its holder is dead, or when it names no holder and is older than 10 s (the holder
# died between mkdir and the pid write). A live holder is waited for however long it holds:
# `cto start` (lib/cto.sh) holds this lock for the whole start, which can pass 10 s.
# Waits up to 30 s (CTO_LOCK_TRIES x 0.1 s), then answers 1. Only writers call it: it creates
# the cto directory.
CTO_LOCK_STALE="${CTO_LOCK_STALE:-10}"
cto_registry_lock() {
  local guard="$WOLFMUX_DATA/cto/.lock" tries=0 started now holder max="${CTO_LOCK_TRIES:-300}"
  /bin/mkdir -p "$WOLFMUX_DATA/cto" 2>/dev/null || return 1
  while [ "$tries" -lt "$max" ]; do
    if /bin/mkdir "$guard" 2>/dev/null; then
      printf '%s\n' "$$" >"$guard/pid" 2>/dev/null || true
      date +%s >"$guard/ts" 2>/dev/null || true
      return 0
    fi
    holder="$(/bin/cat "$guard/pid" 2>/dev/null || true)"
    case "$holder" in *[!0-9]*) holder="" ;; esac
    if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then
      /bin/rm -rf "$guard" 2>/dev/null || true
      continue
    fi
    now="$(date +%s)"
    started="$(/bin/cat "$guard/ts" 2>/dev/null || true)"
    case "$started" in "" | *[!0-9]*) started="$(/usr/bin/stat -f %m "$guard" 2>/dev/null || printf '%s' "$now")" ;; esac
    case "$started" in "" | *[!0-9]*) started="$now" ;; esac
    if [ -z "$holder" ] && [ $((now - started)) -gt "$CTO_LOCK_STALE" ]; then
      /bin/rm -rf "$guard" 2>/dev/null || true
      continue
    fi
    tries=$((tries + 1))
    sleep 0.1
  done
  return 1
}
cto_registry_unlock() { /bin/rm -rf "$WOLFMUX_DATA/cto/.lock" 2>/dev/null || true; }

# --- registry writes (the caller holds the lock) ------------------------------------------
_cto_registry_read() {
  local file="$WOLFMUX_DATA/cto/projects.json"
  if [ -f "$file" ]; then
    "$JQ_BIN" -c '.' "$file" 2>/dev/null || return 1
  else
    printf '%s\n' '{"version":1,"projects":[],"requests":[]}'
  fi
}

# _cto_registry_write <json> — temp file, mv -f, then granted-keys from the result
_cto_registry_write() {
  local dir="$WOLFMUX_DATA/cto" tmp ktmp
  tmp="$dir/projects.json.tmp.$$"
  ktmp="$dir/granted-keys.tmp.$$"
  printf '%s\n' "$1" | "$JQ_BIN" -e '.' >"$tmp" 2>/dev/null || {
    /bin/rm -f "$tmp"
    return 1
  }
  "$JQ_BIN" -r '.projects[]?.key' "$tmp" >"$ktmp" 2>/dev/null || {
    /bin/rm -f "$tmp" "$ktmp"
    return 1
  }
  /bin/mv -f "$tmp" "$dir/projects.json" && /bin/mv -f "$ktmp" "$dir/granted-keys"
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
    policy_preset_apply "$1" && applied=$((applied + 1))
  done
  say "preset $1: applied to $applied team(s) of $(basename "$ROOT")"
}

# _cto_repo_arg <path> — the repository root of <path>, or die 64
_cto_repo_arg() {
  local root
  [ -n "${1:-}" ] || die_usage "say which project: teamctl cto grant <path> | --all"
  [ -d "$1" ] || die_usage "not a directory: $1"
  root="$(repo_root_of "$1")" || die_usage "not inside a git repository: $1"
  printf '%s\n' "$root"
}

# _cto_grant_one <root> <preset> — add one project; idempotent
_cto_grant_one() {
  local root="$1" preset="$2" key json name base n at existing count
  key="$(project_key "$root")"
  cto_registry_lock || die "the CTO registry is busy ($(cto_dir)/.lock); try again"
  json="$(_cto_registry_read)" || {
    cto_registry_unlock
    die "the CTO registry cannot be read: $(cto_registry_file)"
  }
  existing="$(printf '%s' "$json" | "$JQ_BIN" -r --arg k "$key" 'first(.projects[] | select(.key == $k) | .name) // empty')"
  if [ -n "$existing" ]; then
    cto_registry_unlock
    say "already granted: $existing ($root)"
  else
    base="$(sanitize_name "$(basename "$root")")"
    [ -n "$base" ] || base=project
    name="$base" n=1
    while printf '%s' "$json" | "$JQ_BIN" -e --arg n "$name" 'any(.projects[]; .name == $n)' >/dev/null 2>&1; do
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
    if type policy_preset_apply >/dev/null 2>&1; then
      _cto_in_project "$root" _cto_preset_apply_teams "$preset" || true
    else
      say "--preset needs release 4; nothing applied"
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

# teamctl cto grant <path> | --all [--preset delivery]
cto_cmd_grant() {
  local path="" all=0 preset="" key root real
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --all) all=1 ;;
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
cto_cmd_revoke() {
  [ "$#" -eq 1 ] && [ -n "$1" ] || die_usage "teamctl cto revoke <path>|<name>"
  require_operator "cto revoke" "every project you grant" "teamctl cto request <path> \"<why>\" (CTO lead) or ask your lead"
  local arg="$1" root key json gone
  if [ -d "$arg" ] && root="$(repo_root_of "$arg")"; then
    :
  else
    case "$arg" in /*) root="${arg%/}" ;; *) root="$PWD/${arg%/}" ;; esac
  fi
  key="$(project_key "$root")"
  cto_registry_lock || die "the CTO registry is busy ($(cto_dir)/.lock); try again"
  json="$(_cto_registry_read)" || {
    cto_registry_unlock
    die "the CTO registry cannot be read: $(cto_registry_file)"
  }
  gone="$(printf '%s' "$json" | "$JQ_BIN" -r --arg k "$key" --arg r "$root" --arg n "$arg" \
    '[.projects[] | select(.key == $k or .root == $r or .name == $n) | .name] | join(", ")')"
  if [ -z "$gone" ]; then
    cto_registry_unlock
    die "not granted: $arg (teamctl cto projects lists what is)"
  fi
  json="$(printf '%s' "$json" | "$JQ_BIN" -c --arg k "$key" --arg r "$root" --arg n "$arg" \
    '.projects = [.projects[] | select((.key == $k or .root == $r or .name == $n) | not)]')"
  if ! _cto_registry_write "$json"; then
    cto_registry_unlock
    die "could not write the CTO registry: $(cto_registry_file)"
  fi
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
To allow it, from your own terminal: teamctl cto grant \"$root\"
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
    cto_registry_unlock
    die "the CTO registry cannot be read: $(cto_registry_file)"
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
  local json=0 name root key at facts teams store tab rows=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --json) json=1 ;;
      *) die_usage "unknown option for cto projects: $1 (teamctl cto projects [--json])" ;;
    esac
    shift
  done
  tab="$(printf '\t')"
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
    return 0
  fi
  printf '%-20s %-50s %-20s %5s %s\n' NAME ROOT GRANTED TEAMS STORE
  printf '%s' "$rows" | while IFS="$tab" read -r name root key at teams store; do
    printf '%-20s %-50s %-20s %5s %s\n' "$name" "$(short_path "$root")" "$at" "$teams" "$store"
  done
}
