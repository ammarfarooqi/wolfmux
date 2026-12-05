#!/bin/bash
# prompts.sh — teamctl doctor --prompts: prompt health of a project's instruction files.
# Report only: nothing here writes, and no link is followed out of the project.

# Lines that tell an agent to always ask or never assume (matched without regard to case).
# The apostrophe may be straight or curly.
_PROMPTS_ASK='always (ask|confirm|check with)
never (make )?(any )?assum
(do not|don('\''|’)t|never) (make )?assum
ask before (doing )?(any|every)
(do not|don('\''|’)t|never) proceed without (asking|confirm|approval|permission)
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
  [ -e "$path" ] || return 1
  dir="$(cd "$(dirname "$path")" 2>/dev/null && pwd -P)" || return 1
  printf '%s/%s\n' "$dir" "${path##*/}"
}

# _prompts_unreadable <file>: why it is not read; prints nothing for a text file up to 1 MB
_prompts_unreadable() {
  local size
  size="$({ wc -c <"$1"; } 2>/dev/null | tr -d ' ')" || size=""
  if [ -z "$size" ]; then
    echo 'cannot be read'
  elif [ "$size" -gt "$_PROMPTS_MAX_BYTES" ]; then
    echo 'over 1 MB'
  elif [ "$size" -gt 0 ] && ! LC_ALL=C grep -Iq '' "$1" 2>/dev/null; then
    echo 'binary'
  fi
}

_prompts_skip() { printf 'S\t%s\t%s\n' "$1" "$2"; } # <name> <reason>

# _prompts_files <root>: one line per instruction file, names relative to the root:
# "F<tab>name" to read (each real file once), "S<tab>name<tab>reason" for a skipped one
_prompts_files() {
  local root rel real why seen=$'\n'
  root="$(cd "$1" && pwd -P)" || return 1
  while IFS= read -r rel; do
    case "$rel" in
      "") continue ;;
      S$'\t'*)
        printf '%s\n' "$rel"
        continue
        ;;
    esac
    [ -e "$root/$rel" ] || [ -L "$root/$rel" ] || continue
    if ! real="$(_prompts_real "$root/$rel")"; then
      _prompts_skip "$rel" 'link cannot be resolved'
      continue
    fi
    case "$real" in
      "$root"/*) ;;
      *)
        _prompts_skip "$rel" 'outside the project'
        continue
        ;;
    esac
    if [ ! -f "$real" ]; then
      _prompts_skip "$rel" 'not a plain file; a linked folder is not walked'
      continue
    fi
    case "$seen" in *$'\n'"$real"$'\n'*) continue ;; esac
    why="$(_prompts_unreadable "$real")"
    if [ -n "$why" ]; then
      _prompts_skip "$rel" "$why"
      continue
    fi
    seen="$seen$real"$'\n'
    printf 'F\t%s\n' "$rel"
  done <<EOF
CLAUDE.md
AGENTS.md
$(_prompts_find "$root")
EOF
}

# _prompts_find <root>: files and file links under the instruction folders, and ready "S" lines.
# find does not walk into a linked folder; a folder that is itself a link is walked only when it
# stays inside. A name with a newline would break the list: it is reported, with "?" for it.
_prompts_find() {
  local root="$1" folder real name nl=$'\n'
  for folder in .claude/commands .claude/rules .cursor; do
    [ -e "$root/$folder" ] || [ -L "$root/$folder" ] || continue
    if ! real="$(_prompts_real "$root/$folder")"; then
      _prompts_skip "$folder" 'link cannot be resolved'
      continue
    fi
    case "$real" in
      "$root"/*) ;;
      *)
        _prompts_skip "$folder" 'outside the project'
        continue
        ;;
    esac
    [ -d "$real" ] || continue
    # An unreadable subfolder must not end the report.
    (cd "$root" && /usr/bin/find "$folder/" -name "*$nl*" -prune -print0 2>/dev/null || true) |
      while IFS= read -r -d '' name; do
        name="${name//$nl/?}"
        name="${name//$'\t'/?}"
        _prompts_skip "${name//\/\///}" 'newline in the name'
      done
    (cd "$root" && /usr/bin/find "$folder/" -name "*$nl*" -prune -o \( -type f -o -type l \) -print 2>/dev/null || true) |
      sed 's|//*|/|g' | LC_ALL=C sort
  done
}

# _prompts_clean: no control characters from a file or a name reach the terminal (tab and
# newline stay)
_prompts_clean() { LC_ALL=C tr -d '\000-\010\013-\037\177'; }

# _prompts_ask <file> <name to print>: always-ask lines as name:line: text
_prompts_ask() {
  local hit
  { LC_ALL=C grep -niE -e "$_PROMPTS_ASK" "$1" 2>/dev/null || true; } |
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

# _prompts_checkable <root> <file's folder> <path>: sure enough to be a path in this project.
# Not an absolute or ~/ path (this machine says nothing about them); otherwise it starts with
# ./ or ../, ends in a file extension, or its first folder is there.
_prompts_checkable() {
  local last ext first
  case "$3" in
    /* | "~"*) return 1 ;;
    ./* | ../*) return 0 ;;
  esac
  last="${3##*/}"
  ext="${last##*.}"
  if [ "$ext" != "$last" ] && [ -n "${last%.*}" ]; then
    case "$ext" in
      "" | *[!A-Za-z0-9]*) ;;
      *[A-Za-z]*) return 0 ;;
    esac
  fi
  first="${3%%/*}"
  [ -d "$1/$first" ] || [ -d "$2/$first" ]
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
    _prompts_checkable "$root" "$from" "$path" || continue
    [ -e "$root/$path" ] || [ -e "$from/$path" ] || printf '%s:%s: %s\n' "$name" "$line" "$token"
  done
}

# _prompts_stem <name>: the file name without folders and extension
_prompts_stem() {
  local base="${1##*/}"
  [ -z "${base%.*}" ] || base="${base%.*}"
  printf '%s\n' "$base"
}

# _prompts_copies <root> <file list>: a .cursor file and a .claude file of the same name (the
# extension apart) with different content. CLAUDE.md and AGENTS.md often differ on purpose.
_prompts_copies() {
  local root="$1" list="$2" rel other stem
  while IFS= read -r rel; do
    case "$rel" in .cursor/*) ;; *) continue ;; esac
    stem="$(_prompts_stem "$rel")"
    case "$stem" in [Rr][Ee][Aa][Dd][Mm][Ee] | [Ii][Nn][Dd][Ee][Xx]) continue ;; esac
    while IFS= read -r other; do
      case "$other" in .claude/*) ;; *) continue ;; esac
      [ "$(_prompts_stem "$other")" = "$stem" ] || continue
      cmp -s "$root/$other" "$root/$rel" || printf '%s:1: differs from %s\n' "$rel" "$other"
    done <<OTHERS
$list
OTHERS
  done <<EOF
$list
EOF
}

_prompts_section() { # <title> <findings>
  [ -n "$2" ] || return 0
  printf '%s\n' "$1"
  printf '%s\n' "$2" | _prompts_clean
  printf '\n'
}

# prompts_report <root>: 0 when nothing is found, 2 when something is. A skipped file is said
# and counted, but is not a finding.
prompts_report() {
  local root="$1" entries entry rel list="" count=0 skipped=0 skips="" ask="" paths="" copies out tally
  entries="$(_prompts_files "$root")" || return 1
  if [ -z "$entries" ]; then
    printf 'prompt health: no instruction files (CLAUDE.md, AGENTS.md, .claude/commands, .claude/rules, .cursor)\n'
    return 0
  fi
  while IFS= read -r entry; do
    rel="${entry#?$'\t'}"
    case "$entry" in
      F$'\t'*)
        count=$((count + 1))
        list="$list${list:+$'\n'}$rel"
        out="$(_prompts_ask "$root/$rel" "$rel")"
        [ -z "$out" ] || ask="$ask${ask:+$'\n'}$out"
        out="$(_prompts_paths "$root" "$root/$rel" "$rel")"
        [ -z "$out" ] || paths="$paths${paths:+$'\n'}$out"
        ;;
      *)
        skipped=$((skipped + 1))
        skips="$skips${skips:+$'\n'}skipped: ${rel%$'\t'*} (${rel##*$'\t'})"
        ;;
    esac
  done <<EOF
$entries
EOF
  copies="$(_prompts_copies "$root" "$list")"
  tally="$count file(s) read"
  [ "$skipped" -eq 0 ] || tally="$tally, $skipped skipped"
  [ -z "$skips" ] || printf '%s\n' "$skips" | _prompts_clean
  if [ -z "$ask$paths$copies" ]; then
    printf 'prompt health: nothing found (%s)\n' "$tally"
    return 0
  fi
  _prompts_section "Lines to review (a rule may be intended)" "$ask"
  _prompts_section "Paths in code marks that do not exist" "$paths"
  _prompts_section "Copies that differ" "$copies"
  printf 'prompt health: findings above (%s; nothing was changed)\n' "$tally"
  return 2
}
