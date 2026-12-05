#!/bin/bash
# prompts.sh — teamctl doctor --prompts: prompt health of a project's instruction files.
# Report only: nothing here writes, and no link is followed out of the project.

# Lines that tell an agent to always ask or never assume (matched without regard to case).
_PROMPTS_ASK='always (ask|confirm|check with)
never (make )?(any )?assum
(do not|don'\''t|never) (make )?assum
ask before (doing )?(any|every)
(do not|don'\''t|never) proceed without (asking|confirm|approval|permission)
when in doubt,? ask'

_PROMPTS_MAX_BYTES=1048576

# _prompts_real <path>: the file or folder it ends at, links resolved; fails when there is none
_prompts_real() {
  local path="$1" hops=0 target dir
  while [ -L "$path" ]; do
    hops=$((hops + 1))
    [ "$hops" -le 20 ] || return 1
    target="$(readlink "$path")" || return 1
    case "$target" in
      /*) path="$target" ;;
      *) path="$(dirname "$path")/$target" ;;
    esac
  done
  if [ -d "$path" ]; then
    (cd "$path" 2>/dev/null && pwd -P)
    return
  fi
  [ -f "$path" ] || return 1
  dir="$(cd "$(dirname "$path")" 2>/dev/null && pwd -P)" || return 1
  printf '%s/%s\n' "$dir" "${path##*/}"
}

# _prompts_readable <file>: text, and not over 1 MB
_prompts_readable() {
  local size
  size="$(wc -c <"$1" 2>/dev/null | tr -d ' ')" || return 1
  [ -n "$size" ] && [ "$size" -le "$_PROMPTS_MAX_BYTES" ] || return 1
  [ "$size" -eq 0 ] || LC_ALL=C grep -Iq '' "$1" 2>/dev/null
}

# _prompts_files <root>: the instruction files, relative to the root, each real file once
_prompts_files() {
  local root rel real seen=$'\n'
  root="$(cd "$1" && pwd -P)" || return 1
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    real="$(_prompts_real "$root/$rel")" || continue
    case "$real" in "$root"/*) ;; *) continue ;; esac
    [ -f "$real" ] || continue
    case "$seen" in *$'\n'"$real"$'\n'*) continue ;; esac
    _prompts_readable "$real" || continue
    seen="$seen$real"$'\n'
    printf '%s\n' "$rel"
  done <<EOF
CLAUDE.md
AGENTS.md
$(_prompts_find "$root")
EOF
}

# _prompts_find <root>: files and file links under the instruction folders. find does not walk
# into a linked folder; a folder that is itself a link is walked only when it stays inside.
_prompts_find() {
  local root="$1" folder real
  for folder in .claude/commands .claude/rules .cursor; do
    real="$(_prompts_real "$root/$folder")" || continue
    case "$real" in "$root"/*) ;; *) continue ;; esac
    [ -d "$real" ] || continue
    # An unreadable subfolder must not end the report.
    (cd "$root" && /usr/bin/find "$folder/" \( -type f -o -type l \) -print 2>/dev/null || true) |
      sed 's|//*|/|g' | LC_ALL=C sort
  done
}

# _prompts_clean: no control characters from a file reach the terminal (tab stays)
_prompts_clean() { LC_ALL=C tr -d '\000-\010\013-\037\177'; }

# _prompts_ask <file> <name to print>: always-ask lines as name:line: text
_prompts_ask() {
  local hit
  { LC_ALL=C grep -niE -e "$_PROMPTS_ASK" "$1" 2>/dev/null || true; } | _prompts_clean |
    while IFS= read -r hit; do
      printf '%s:%s: %s\n' "$2" "${hit%%:*}" "${hit#*:}"
    done
}

# _prompts_spans <file>: "line<TAB>text" for each text between single backticks that looks like
# a path, outside fenced blocks. split() and substr() only: sub() and match() are quadratic on
# long words in macOS awk.
_prompts_spans() {
  _prompts_clean <"$1" | LC_ALL=C /usr/bin/awk '
    {
      i = 1
      while (substr($0, i, 1) == " " || substr($0, i, 1) == "\t") i++
      c = substr($0, i, 1)
      run = 0
      if (c == "`" || c == "~") while (substr($0, i + run, 1) == c) run++
      rest = substr($0, i + run)
      if (fence != "") {
        if (c == fence && run >= width && rest ~ /^[ \t]*$/) fence = ""
        next
      }
      if (run >= 3 && !(c == "`" && index(rest, "`"))) { fence = c; width = run; next }
      n = split($0, part, "`")
      for (k = 2; k < n; k += 2) {
        # ``text`` leaves an empty part on each side: not single backticks
        if (part[k - 1] == "" && k > 2) continue
        t = part[k]
        if (index(t, "/") && t !~ /[ \t*?<>{}$|]/ && !index(t, "://")) printf "%d\t%s\n", NR, t
      }
    }'
}

# _prompts_paths <root> <file> <name to print>: missing paths as name:line: path
_prompts_paths() {
  local root="$1" file="$2" name="$3" line token path from
  from="$(dirname "$file")"
  _prompts_spans "$file" | while IFS=$'\t' read -r line token; do
    path="$token"
    # a trailing :<line> or :<first>-<last>
    case "${path##*:}" in
      "$path" | "" | *[!0-9-]*) ;;
      *) path="${path%:*}" ;;
    esac
    case "$path" in
      /*/*) [ -e "$path" ] || printf '%s:%s: %s\n' "$name" "$line" "$token" ;;
      /*) ;; # a /command
      "~/"*) [ -e "$HOME/${path#??}" ] || printf '%s:%s: %s\n' "$name" "$line" "$token" ;;
      *) [ -e "$root/$path" ] || [ -e "$from/$path" ] || printf '%s:%s: %s\n' "$name" "$line" "$token" ;;
    esac
  done
}

# _prompts_copies <root> <file list>: same name under .claude and .cursor, different content
_prompts_copies() {
  local root="$1" list="$2" rel other
  while IFS= read -r rel; do
    case "$rel" in .claude/* | .cursor/*) ;; *) continue ;; esac
    # against the first file of that name
    while IFS= read -r other; do
      case "$other" in .claude/* | .cursor/*) ;; *) continue ;; esac
      [ "${other##*/}" = "${rel##*/}" ] || continue
      [ "$other" != "$rel" ] || break
      cmp -s "$root/$other" "$root/$rel" || printf '%s:1: differs from %s\n' "$rel" "$other" | _prompts_clean
      break
    done <<OTHERS
$list
OTHERS
  done <<EOF
$list
EOF
}

_prompts_section() { # <title> <findings>
  [ -n "$2" ] || return 0
  printf '%s\n%s\n\n' "$1" "$2"
}

# prompts_report <root>: 0 when nothing is found, 2 when something is
prompts_report() {
  local root="$1" list rel count=0 ask="" paths="" copies out
  list="$(_prompts_files "$root")" || return 1
  if [ -z "$list" ]; then
    printf 'prompt health: no instruction files (CLAUDE.md, AGENTS.md, .claude/commands, .claude/rules, .cursor)\n'
    return 0
  fi
  while IFS= read -r rel; do
    count=$((count + 1))
    out="$(_prompts_ask "$root/$rel" "$rel")"
    [ -z "$out" ] || ask="$ask${ask:+$'\n'}$out"
    out="$(_prompts_paths "$root" "$root/$rel" "$rel")"
    [ -z "$out" ] || paths="$paths${paths:+$'\n'}$out"
  done <<EOF
$list
EOF
  copies="$(_prompts_copies "$root" "$list")"
  if [ -z "$ask$paths$copies" ]; then
    printf 'prompt health: nothing found (%d file(s) read)\n' "$count"
    return 0
  fi
  _prompts_section "Lines that say to always ask or never assume" "$ask"
  _prompts_section "Paths in code marks that do not exist" "$paths"
  _prompts_section "Copies that differ" "$copies"
  printf 'prompt health: findings above (%d file(s) read; nothing was changed)\n' "$count"
  return 2
}
