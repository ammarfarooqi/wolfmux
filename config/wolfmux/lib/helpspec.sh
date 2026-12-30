#!/bin/bash
# helpspec.sh — per-command help, read from ONE data file: config/wolfmux/help/commands.spec.
#
#   teamctl <command> --help | -h        teamctl help <command> [<sub-command>]
#
# The spec is plain text, one stanza per command or sub-command, a blank line between stanzas:
#
#   command: inbox, notices            names; the first is the primary one, the rest are aliases
#   command: cto grant                 a sub-command is two words
#   usage: teamctl inbox [<role>] [--all]
#   summary: one line (what _complete shows next to the command)
#   option: --all | what it does       "<flag> [<value>] | description"
#   text: free lines, one per line     "text:" alone is a blank line
#
# Every consumer reads this file: the per-command help here, and (later steps) the full help,
# the shell completion and the generated command table in docs/USAGE.md. Nothing in a command's
# own code knows about it: helpspec_hook is called once from main(), before any gate, before
# a project is looked up, before --team is checked, so --help works for a caller who may not
# run the command and outside a repository. It reads one file and writes nothing.

helpspec_file() { printf '%s/help/commands.spec' "$WOLFMUX_HOME"; }

# helpspec_need — the spec must exist; a missing one is an installation problem (exit 78, as a
# missing library is), not a reason to guess.
helpspec_need() {
  local f
  f="$(helpspec_file)"
  if [ ! -r "$f" ]; then
    echo "teamctl: missing $f" >&2
    exit 78
  fi
}

# helpspec_names — every name in the spec, one per line: "start", "inbox", "notices", "cto grant"
helpspec_names() {
  helpspec_need
  /usr/bin/awk '/^command: / { n = split(substr($0, 10), a, /, */); for (i = 1; i <= n; i++) print a[i] }' "$(helpspec_file)"
}

# helpspec_has <word>... — is there a stanza with exactly that name?
helpspec_has() {
  local name="$*"
  helpspec_names | /usr/bin/grep -Fxq -- "$name"
}

# helpspec_primary <word>... — the primary name of the stanza the (possibly alias) name is in
helpspec_primary() {
  helpspec_need
  /usr/bin/awk -v name="$*" '
    /^command: / { n = split(substr($0, 10), a, /, */); for (i = 1; i <= n; i++) if (a[i] == name) { print a[1]; exit } }' "$(helpspec_file)"
}

# helpspec_options <word>... — the option flags of one stanza, one per line, without values
helpspec_options() {
  helpspec_need
  /usr/bin/awk -v name="$*" '
    /^command: / { if (found) exit; n = split(substr($0, 10), a, /, */); for (i = 1; i <= n; i++) if (a[i] == name) found = 1; next }
    found && /^option: / {
      s = substr($0, 9); k = index(s, " | "); if (k > 0) s = substr(s, 1, k - 1)
      m = split(s, a, /, */)
      for (i = 1; i <= m; i++) { sub(/ .*/, "", a[i]); print a[i] }
    }' "$(helpspec_file)"
}

# helpspec_print <word>... — the help of one command or sub-command. Exit status 3: no such stanza.
helpspec_print() {
  helpspec_need
  /usr/bin/awk -v name="$*" '
    /^command: / { if (found) exit; n = split(substr($0, 10), a, /, */); for (i = 1; i <= n; i++) if (a[i] == name) found = 1; next }
    !found { next }
    /^usage: /   { usage = substr($0, 8); next }
    /^summary: / { summary = substr($0, 10); next }
    /^option: /  { opt[++no] = substr($0, 9); next }
    /^text:/     { txt[++nt] = substr($0, 7); next }
    END {
      if (!found) exit 3
      print "usage: " usage
      if (summary != "") print summary
      if (no > 0) {
        print ""
        print "options:"
        for (i = 1; i <= no; i++) {
          k = index(opt[i], " | ")
          if (k > 0) printf "  %-30s %s\n", substr(opt[i], 1, k - 1), substr(opt[i], k + 3)
          else printf "  %s\n", opt[i]
        }
      }
      if (nt > 0) {
        print ""
        for (i = 1; i <= nt; i++) print txt[i]
      }
    }' "$(helpspec_file)"
}

# helpspec_is_help <word> — --help or -h
helpspec_is_help() { [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; }

# helpspec_hook <the command line after the global options> — called once from main().
# Returns 0 after printing help (the caller exits), 1 when the line is not a request for help.
# A request for help is ONLY:
#   teamctl help <command> [<sub-command>]
#   teamctl <command> --help|-h                       the word right after the command
#   teamctl <cto|policy|memory> <sub> --help|-h       the word right after the sub-command
#   teamctl ask --withdraw [<m-id>] --help|-h         help for withdrawal
# Never scanned: anything after the first `--`, the words of `heavy <cmd>` and `run -- <cmd>`
# beyond the command word, values of options (the global --team/--project/-C values are eaten
# by main()'s own loop before this runs), internal commands (_name) and removed ones.
helpspec_hook() {
  local cmd="${1:-}" second="${2:-}" third="${3:-}" words
  [ -n "$cmd" ] || return 1
  case "$cmd" in
    _* | broadcast | message-history) return 1 ;;
    help)
      shift
      [ "$#" -gt 0 ] || return 1
      # "help --help", "help -h": the help of help itself
      if helpspec_is_help "$1"; then set -- help; fi
      # "help cto grant", "help cto grant --help": drop a trailing help word
      case "$#" in 3) helpspec_is_help "$3" && set -- "$1" "$2" ;; 2) helpspec_is_help "$2" && set -- "$1" ;; esac
      words="$*"
      ;;
    *)
      if helpspec_is_help "$second"; then
        words="$cmd"
      else
        case "$cmd" in
          cto | policy | memory)
            helpspec_is_help "$third" || return 1
            words="$cmd $second"
            ;;
          ask)
            [ "$second" = --withdraw ] || return 1
            helpspec_is_help "$third" || helpspec_is_help "${4:-}" || return 1
            words="$cmd"
            ;;
          *) return 1 ;;
        esac
      fi
      ;;
  esac
  # shellcheck disable=SC2086
  helpspec_print $words && return 0
  # no stanza: a word that is not a command is refused here, never answered with the full help
  # shellcheck disable=SC2086
  set -- $words
  if [ "$#" -gt 1 ] && helpspec_has "$1"; then
    case "$1" in
      cto | policy | memory) die_usage "unknown $1 sub-command: $2 (teamctl help $1)" ;;
      *) die_usage "too many words: $1 has no sub-commands (teamctl help $1)" ;;
    esac
  fi
  die_usage "unknown command: $1 (teamctl help)"
}
