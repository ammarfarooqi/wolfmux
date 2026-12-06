#!/bin/bash
# anywhere.sh — v1.29.2: teamctl from a folder that is not a git repository.
#
#   --project <name|path>, -C <path>   which project a command acts on (before or after the command)
#   teamctl --team cto <command>       outside a repository: the CTO home (when a CTO exists)
#   teamctl teams                      outside a repository: the teams of every known project
#   any other command                  outside a repository: says which project is missing and gives
#                                      one ready line per known project
#
# "Known projects" are the CTO registry's projects plus the CTO home. Nothing here makes a caller
# stronger: --project sets WOLFMUX_ROOT exactly as the environment variable does, and it is held to
# the rule --project always had (release 5): the human at their own terminal, or the CTO team. An
# agent with another role is refused; WOLFMUX_ROOT in its own environment is unchanged, so it can
# still reach nothing it could not reach before. Identity and human proof are never touched here.
#
# Needs: common.sh (repo_root_of, project_key), cto-registry.sh (cto_*), cto-address.sh,
# policy.sh (caller_*).

ANYWHERE_MAX_LINES=8

# _anywhere_gate — 0 when the proven caller may choose a project: the human (no role, and the
# process tree agrees when proof is on), or the CTO team. Sets ANYWHERE_WHY on 1.
_anywhere_gate() {
  ANYWHERE_WHY=""
  caller_require_proven
  if caller_is_you; then
    if ! caller_no_role_proven; then
      ANYWHERE_WHY="no agent role claimed, and this process does not look like the human's: ${OPERATOR_WHY:-unknown}"
      return 1
    fi
    return 0
  fi
  if type cto_caller_in_cto_team >/dev/null 2>&1 && cto_caller_in_cto_team; then return 0; fi
  ANYWHERE_WHY="only the human or the CTO team picks another project; send it to cto: teamctl send cto \"<subject>\""
  return 1
}

# anywhere_projects — "<name>\t<root>" per known project: the CTO home as "cto" first, then the
# registry's granted projects whose folder still exists
anywhere_projects() {
  type cto_exists >/dev/null 2>&1 && cto_exists || return 0
  local home name root _rest
  home="$(cto_home 2>/dev/null)" || home=""
  if [ -n "$home" ] && [ -d "$home" ]; then printf 'cto\t%s\n' "$home"; fi
  cto_projects_tsv 2>/dev/null | while IFS=$'\t' read -r name root _rest; do
    [ -n "$name" ] && [ -d "$root" ] && printf '%s\t%s\n' "$name" "$root"
  done
  return 0
}

# anywhere_names — the known names, one line, for an error
anywhere_names() {
  local names
  names="$(anywhere_projects | cut -f1 | tr '\n' ' ')"
  names="${names% }"
  printf '%s\n' "${names:-none (no CTO on this machine)}"
}

# anywhere_is_path <word> — 0 for something written as a path: it has a slash, or starts with . or ~
anywhere_is_path() {
  case "$1" in
    */* | . | .. | .* | "~"*) return 0 ;;
  esac
  return 1
}

# anywhere_project_arg <value> [path] — `--project <value>` and `-C <path>`: sets WOLFMUX_ROOT.
# A path is that path's repository; a plain name is a registry project, or `cto` for the CTO home.
# 64 and the list of known names for one that matches nothing; 77 for a caller who may not choose.
anywhere_project_arg() {
  local value="$1" force_path="${2:-}" root="" name=""
  [ -n "$value" ] || die_usage "--project and -C need a value: a project name or a folder"
  # who may choose is asked FIRST: a caller who may not learns nothing about which names or folders exist
  if ! _anywhere_gate; then die "--project / -C: $ANYWHERE_WHY (nothing was run)" 77; fi
  # only a bare ~ or ~/... is the home folder; ~bob/x stays as typed
  case "$value" in "~") value="$HOME" ;; "~/"*) value="$HOME/${value#\~/}" ;; esac
  if [ -n "$force_path" ] || anywhere_is_path "$value"; then
    [ -d "$value" ] || die_usage "no such folder: $value"
    root="$(repo_root_of "$(cd -P -- "$value" && pwd -P)")" ||
      die_usage "$value is not inside a git repository (known projects: $(anywhere_names))"
    # the CTO team reaches only the home and granted projects, not any path
    if ! caller_is_you; then
      if cto_is_home "$root" || cto_granted_root "$root"; then :; else
        die "the CTO team reaches only granted projects; $root is not one (nothing was run)" 77
      fi
    fi
  else
    if [ "$value" = cto ]; then
      type cto_exists >/dev/null 2>&1 && cto_exists || die_usage "no CTO on this machine: no project 'cto' (teamctl cto start). Known projects: $(anywhere_names)"
      root="$(cto_home)"
      [ -d "$root" ] || die "the CTO home is gone: $root"
      name=cto
    else
      if type cto_exists >/dev/null 2>&1 && cto_exists && _cto_valid_project "$value" && root="$(cto_project_root "$value" 2>/dev/null)"; then
        # the rule release 5 wrote, with its texts
        cto_project_arg "$value" || return 1
        return 0
      fi
      die_usage "no project '$value'. Known projects: $(anywhere_names). A folder is --project ./path (or -C <path>)."
    fi
  fi
  WOLFMUX_ROOT="$root"
  WOLFMUX_PROJECT_NAME="$name"
  export WOLFMUX_ROOT WOLFMUX_PROJECT_NAME
}

# anywhere_no_repo_cto_home — outside a repository, `--team cto` means the CTO home. 0 when
# WOLFMUX_ROOT was set to it. Never when a repository, WOLFMUX_ROOT or --project already says.
anywhere_no_repo_cto_home() {
  [ "${WOLFMUX_TEAM_ARG:-}" = cto ] || return 1
  [ -z "${WOLFMUX_PROJECT_ARG:-}" ] || return 1
  resolve_root >/dev/null 2>&1 && return 1
  type cto_exists >/dev/null 2>&1 && cto_exists || return 1
  _anywhere_gate || return 1
  local home
  home="$(cto_home)" && [ -d "$home" ] || return 1
  WOLFMUX_ROOT="$home"
  export WOLFMUX_ROOT
}

# anywhere_teams [--json] — `teamctl teams` outside a repository: one block per known project.
anywhere_teams() {
  local json=0 name root count=0 out
  [ "${1:-}" = "--json" ] && json=1
  if ! type cto_exists >/dev/null 2>&1 || ! cto_exists; then
    say "not inside a git repository, and there is no CTO on this machine, so there is no list of projects."
    say "  teamctl dashboard --once     every team on this machine"
    say "  teamctl --project <path> teams    one project (or cd into it)"
    return 0
  fi
  if ! _anywhere_gate; then die "teams outside a repository: $ANYWHERE_WHY" 77; fi
  if [ "$json" -eq 1 ]; then
    anywhere_projects | while IFS=$'\t' read -r name root; do
      out="$(WOLFMUX_ROOT="$root" cmd_teams --json 2>/dev/null)" || out="[]"
      "$JQ_BIN" -cn --arg p "$name" --arg r "$root" --argjson t "${out:-[]}" '{project: $p, root: $r, teams: $t}'
    done | "$JQ_BIN" -s .
    return 0
  fi
  while IFS=$'\t' read -r name root; do
    count=$((count + 1))
    [ "$count" -eq 1 ] || printf '\n'
    printf 'project %s  %s\n' "$name" "$(short_path "$root")"
    (
      WOLFMUX_ROOT="$root"
      export WOLFMUX_ROOT
      unset WOLFMUX_TEAM_ARG
      cmd_teams 2>&1 || true
    ) | sed 's/^/  /'
  done <<EOF
$(anywhere_projects)
EOF
  [ "$count" -gt 0 ] || say "the CTO is set up but no project is known yet (teamctl cto grant <path>)."
  return 0
}

# anywhere_no_repo_die — what load_project says outside a repository with no --project.
# The exit code is the old one (1); the text names what is missing and gives ready lines.
anywhere_no_repo_die() {
  local lines name root n=0 msg typed="" word
  # the command as typed, from the real argument array (set by main), each word quoted for the shell
  if [ -n "${WOLFMUX_TEAM_ARG:-}" ]; then typed="--team $(printf '%q' "$WOLFMUX_TEAM_ARG")"; fi
  for word in ${TEAMCTL_REST[@]+"${TEAMCTL_REST[@]}"}; do
    typed="$typed${typed:+ }$(printf '%q' "$word")"
  done
  msg="not inside a git repository (teams need git worktrees). cd into your project first."
  lines="$(anywhere_projects 2>/dev/null)" || lines=""
  if [ -z "$lines" ]; then
    die "$msg Or name it: teamctl --project <path> ${typed:-<command>}"
  fi
  msg="which project? You are not inside a git repository. Run it for one of these:"
  while IFS=$'\t' read -r name root; do
    [ -n "$name" ] || continue
    n=$((n + 1))
    [ "$n" -le "$ANYWHERE_MAX_LINES" ] || break
    msg="$msg"$'\n'"  teamctl --project $name $typed"
  done <<EOF
$lines
EOF
  die "$msg"$'\n'"or cd into the project."
}

# cto_cmd_attach — `teamctl cto attach`: the CTO team's tmux session, from any folder (the same as
# `teamctl --team cto attach` from the CTO home). Inside the team's tmux it switches the client, as
# attach does. Whoever may attach may use it; it changes nothing. Without a CTO it says so (exit 1).
cto_cmd_attach() {
  local home
  [ "$#" -eq 0 ] || die_usage "usage: teamctl cto attach"
  if ! type cto_exists >/dev/null 2>&1 || ! cto_exists; then
    die "there is no CTO team on this machine (the human starts it once: teamctl cto start)" 1
  fi
  home="$(cto_home)"
  [ -d "$home" ] || die "the CTO home is gone: $home" 1
  WOLFMUX_ROOT="$home"
  WOLFMUX_TEAM_ARG=cto
  export WOLFMUX_ROOT
  cmd_attach
}
