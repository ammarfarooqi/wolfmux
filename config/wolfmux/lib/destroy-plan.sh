#!/bin/bash
# destroy-plan.sh — what `teamctl destroy --purge` is about to delete, read strictly, twice.
#
# The first look comes before the report and the question, the second one under the project lock right
# before anything is deleted, and every lane is looked at once more just before its own removal. A look that
# differs, or that cannot be read, stops the command. The counters the other commands use
# (wt_dirty_count, tm_session_exists ...) turn an error into 0 or "no"; here an error is a refusal.
#
# A few milliseconds stay open between the last look at a lane and its removal.

DESTROY_WHY=""   # why the last look failed, in words
DESTROY_RUNS=0   # 1 when it failed because the team runs
DESTROY_LOOK=""  # the whole picture: session, meta.json, every record, every lane
DESTROY_LANES="" # one line per worker: role kind dirty ignored unmerged loose tip digest nested (see _destroy_lane_look)

# Files up to this size are compared by content as well as by inode, size and times.
DESTROY_HASH_MAX=10485760

_destroy_no() {
  DESTROY_WHY="${1//[[:cntrl:]]/}"
  return 1
}

# _destroy_session_look — 0 only when tmux says clearly that the team's session is not there
_destroy_session_look() {
  local said
  if said="$(LC_ALL=C tmx has-session -t "=$SESSION" 2>&1)"; then
    DESTROY_RUNS=1
    _destroy_no "team '$TEAM' is running (tmux session $SESSION), and only a stopped team is deleted."
    return 1
  fi
  case "$said" in
    "can't find session"* | "no server running on "* | "error connecting to "*"(No such file or directory)") return 0 ;;
  esac
  _destroy_no "tmux cannot say whether team '$TEAM' is running: ${said:-no answer}"
}

# destroy_live_process [<role>...] — prints "<role> (<command>), process <id>" for the first of them (every record, the lead's
# included, when none is named) whose process still runs; 1 when none does. tmux can lose sight of a session that runs:
# its socket file was removed, or the caller has another TMUX_TMPDIR. And a process can outlive its pane.
destroy_live_process() {
  local role
  [ "$#" -gt 0 ] || set -- $(reg_list)
  for role in "$@"; do
    if agent_process_alive "$role"; then
      _destroy_process_say "$role" "$AGENT_LIVE_PID"
      return 0
    fi
  done
  return 1
}

# _destroy_process_say <role> <pid> — the number comes last: destroy_way_out reads it from there. Only the name of the
# command: its arguments may hold what belongs on no screen.
_destroy_process_say() {
  local name
  name="$(LC_ALL=C /bin/ps -o comm= -p "$2" 2>/dev/null | tr -d '\000-\037\177' || true)"
  name="${name##*/}"
  printf '%s%s, process %s' "$1" "${name:+ ($name)}" "$2"
}

# destroy_way_out <what destroy_live_process printed> — how to end that process
destroy_way_out() { printf 'kill %s, and if it stays: kill -9 %s' "${1##* }" "${1##* }"; }

# agents_outlive [<role>...] — waits up to five seconds for these processes to end. 0 with the first that still runs, as
# destroy_live_process prints it; 1 when none does.
agents_outlive() {
  local n=0
  while destroy_live_process "$@" >/dev/null; do
    n=$((n + 1))
    if [ "$n" -gt 25 ]; then destroy_live_process "$@"; return; fi
    sleep 0.2
  done
  return 1
}

# agents_ended <what is not done> [<role>...] — before a record loses its process, or a lane its folder. Dies, lock
# released and records kept, while one of these processes lives.
agents_ended() {
  local live what="$1"
  shift
  live="$(agents_outlive "$@")" || return 0
  lock_release 2>/dev/null || true
  die "$what: an agent of team '$TEAM' still runs ($live), and tmux does not show it in session $SESSION. Its record is kept. End that process yourself ($(destroy_way_out "$live")), then run this again."
}

# _destroy_tip <repo> <branch> — prints the sha the branch is at, nothing when it does not exist; 1 when git
# cannot say (for-each-ref answers a missing branch with 0 and no line, so an error is told apart)
_destroy_tip() {
  local out line sha="" name
  [ -n "$2" ] || return 0
  out="$(git_in "$1" for-each-ref --format='%(objectname) %(refname)' "refs/heads/$2" 2>&1)" || return 1
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    name="${line#* }"
    case "$line" in *" refs/heads/"*) ;; *) return 1 ;; esac # a warning: a broken ref, for example
    if [ "$name" = "refs/heads/$2" ]; then sha="${line%% *}"; fi
  done <<<"$out"
  printf '%s' "$sha"
}

# _destroy_git <folder> <git arguments> — git for reading: no hook, no file monitor, no fetch, no lock of its own
_destroy_git() {
  local at="$1"
  shift
  GIT_TERMINAL_PROMPT=0 GIT_ALLOW_PROTOCOL="" GIT_NO_LAZY_FETCH=1 \
    "$GIT_BIN" --no-optional-locks -c core.fsmonitor=false -c core.hooksPath=/dev/null -C "$at" "$@"
}

# The files of one working copy. In: `git status --porcelain=v2 -z` on stdin. Out: <changed> <ignored> <digest>.
# Ignored files inside build folders (WOLFMUX_BUILD_DIRS) are not counted. The repositories on the list are
# passed over: _destroy_inner_look judges each of them.
# shellcheck disable=SC2016 # perl, not shell
_DESTROY_FILES_PERL='
use strict; use warnings; no warnings "recursion"; use Errno; use Fcntl ":mode"; use Digest::SHA; use Time::HiRes ();
my ($top, $names, $max, $inside) = @ARGV;
my %build = map { $_ => 1 } split / /, $names;
sub no_go { my $m = shift; $m =~ s/[\x00-\x1f\x7f]/?/g; print STDERR "$m\n"; exit 1 }
my %nest; { open(my $h, "<", $inside) or no_go("no list of repositories"); local $/ = "\0";
  while (my $g = <$h>) { chomp $g; $g =~ s{/[^/]*\z}{}; $nest{$g} = 1 unless $g eq $top } }
sub list { my $d = shift; opendir(my $h, $d) or no_go("the folder $d cannot be opened: $!");
  my @n = sort grep { $_ ne "." && $_ ne ".." } readdir $h; closedir $h; return @n }
binmode STDIN; my $in = do { local $/; <STDIN> }; $in = "" unless defined $in;
my $sum = Digest::SHA->new(256); $sum->add($in);
my ($changed, $ignored) = (0, 0);
sub look { my $p = shift; my $f = "$top/$p";
  my @s = Time::HiRes::lstat($f);
  if (!@s) { no_go("$p cannot be read: $!") unless $!{ENOENT} || $!{ENOTDIR}; $sum->add("$p\0gone\0"); return }
  $sum->add(join("\0", $p, @s[1, 2, 7], sprintf("%.7f %.7f", @s[9, 10])), "\0");
  if (S_ISLNK($s[2])) { my $to = readlink $f; no_go("$p cannot be read: $!") unless defined $to; $sum->add("$to\0") }
  elsif (S_ISREG($s[2]) && $s[7] <= $max) {
    open(my $h, "<", $f) or no_go("$p cannot be read: $!"); binmode $h;
    my $one = Digest::SHA->new(256); eval { $one->addfile($h); 1 } or no_go("$p cannot be read"); $sum->add($one->digest); close $h } }
sub below { my $p = shift;
  for my $n (list("$top/$p")) { my $q = "$p/$n"; my @s = CORE::lstat("$top/$q");
    if (@s && S_ISDIR($s[2])) { next if $build{$n} || $nest{"$top/$q"}; below($q) } else { $ignored++; look($q) } } }
my @e = split /\0/, $in;
while (@e) { my $x = shift @e; my $t = substr($x, 0, 1); my $p;
  if ($t eq "1") { $p = (split / /, $x, 9)[8]; $changed++ }
  elsif ($t eq "2") { $p = (split / /, $x, 10)[9]; shift @e; $changed++ }
  elsif ($t eq "u") { $p = (split / /, $x, 11)[10]; $changed++ }
  elsif ($x =~ m{\A[?!] (.*)/\z}s && $nest{"$top/$1"}) { next }
  elsif ($t eq "?") { $p = substr($x, 2); no_go("it holds another git repository: $p") if $p =~ m{/\z}; $changed++ }
  elsif ($t eq "!") { $p = substr($x, 2); my $b = grep { $build{$_} } split m{/}, $p;
    if ($p =~ s{/\z}{}) { look($p); below($p) unless $b; next }
    $ignored++ unless $b }
  no_go("git status gave a line that is not understood") unless defined $p && length $p;
  look($p) }
print "$changed $ignored ", $sum->hexdigest, "\n";
'

# _destroy_silent <working copy> [lines|all|names] — prints the files in the folders of submodules that are not checked out. No
# form of git status shows them, and `git worktree add` leaves every such folder empty for anyone to fill. Each as "? path"
# and a NUL, as porcelain v2 has an untracked file; with "lines" as "?? path" on a line; with "names" the first eight and
# how many more, on one line. A repository inside is left to _destroy_inner_all. "all" (otherwise the same as "lines") and
# "names" are for the commands that do not look at repositories inside: they print it as "path/", and go into every
# submodule that is checked out, at any depth, for those of its own that are not. 1 with the reason on stderr when a folder
# cannot be opened, 1 when git cannot list the files. LC_ALL=C: perl warns of an unknown locale, and that is no file.
_destroy_silent() {
  GIT_TERMINAL_PROMPT=0 GIT_ALLOW_PROTOCOL="" GIT_NO_LAZY_FETCH=1 \
    /usr/bin/env -u PERL5OPT -u PERL5LIB -u PERLLIB -u PERL5DB -u PERLIO -u PERL_UNICODE LC_ALL=C /usr/bin/perl -e '
      my ($top, $as, $git) = @ARGV; my ($n, @f, %seen) = (0); my $deep = $as =~ /all|names/;
      sub clean { my $f = shift; $f =~ s/[\x00-\x1f\x7f]/?/g; $f }
      sub out { my $f = shift;
        if ($as eq "names") { push @f, clean($f) if $n++ < 8 } elsif ($as) { print "?? ", clean($f), "\n" } else { print "? $f\0" } }
      # the submodules in the index of one repository
      sub submodules { my $in = shift;
        open(my $g, "-|", "/bin/sh", "-c", q(exec "$0" --no-optional-locks -c core.fsmonitor=false -c core.hooksPath=/dev/null -C "$1" ls-files -s -z 2>/dev/null), $git, "$top/$in") or exit 1;
        my @all = do { local $/ = "\0"; <$g> };
        close $g or exit 1;
        return map { s/\0\z//; s/\A160000 [^\t]*\t// ? "$in$_" : () } @all }
      # git status looks into the folder of a submodule once a repository is there, but not at a broken .git
      sub is_repository { system("/bin/sh", "-c", q([ "$("$0" -C "$1" rev-parse --is-inside-work-tree --show-prefix 2>/dev/null)" = true ]), $git, shift) == 0 }
      my @repos = ("");
      while (defined(my $in = shift @repos)) {
        for my $sub (submodules($in)) {
          next if $seen{$sub}++ || -l "$top/$sub" || !-d "$top/$sub";
          my @todo = ($sub);
          while (defined(my $d = shift @todo)) {
            if (-e "$top/$d/.git") {
              next unless $deep;
              if ($d eq $sub && is_repository("$top/$d")) { push @repos, "$d/" } else { out("$d/") }
              next }
            opendir(my $h, "$top/$d") or do { print STDERR "the folder ", clean($d), " cannot be opened: $!\n"; exit 1 };
            for my $f (map { "$d/$_" } sort grep { $_ ne "." && $_ ne ".." } readdir $h) {
              if (!-l "$top/$f" && -d "$top/$f") { push @todo, $f } else { out($f) } } } } }
      print join(", ", @f), $n > 8 ? " and " . ($n - 8) . " more" : "" if $n' "$1" "${2:-}" "$GIT_BIN"
}

# _destroy_files_read <folder> <temporary folder> — prints "<changed> <ignored> <digest>"; 1 with the reason on
# stderr. Any word of git on stderr counts as a failure: a folder it cannot open is only a warning there, with exit 0.
_destroy_files_read() {
  if ! _destroy_git "$1" status --porcelain=v2 -z --untracked-files=all --ignored=matching \
    --ignore-submodules=none >"$2/status" 2>"$2/err" || [ -s "$2/err" ]; then
    printf 'git status cannot read it: %s\n' "$(head -n 1 "$2/err" | tr -d '\000-\037\177')" >&2
    return 1
  fi
  if ! _destroy_silent "$1" >>"$2/status" 2>"$2/err"; then
    printf 'the folder of a submodule that is not checked out cannot be read: %s\n' "$(head -n 1 "$2/err")" >&2
    return 1
  fi
  /usr/bin/env -u PERL5OPT -u PERL5LIB -u PERLLIB -u PERL5DB -u PERLIO -u PERL_UNICODE \
    /usr/bin/perl -e "$_DESTROY_FILES_PERL" "$1" "$WOLFMUX_BUILD_DIRS" "$DESTROY_HASH_MAX" "$2/git" <"$2/status"
}

# _destroy_remote_counts <repository> <remote> — 0 when every address of the remote, as git resolves it, is a network
# address. A folder on this machine may be the next thing to go.
_destroy_remote_counts() {
  local urls url
  urls="$(_destroy_git "$1" remote get-url --all "$2" 2>/dev/null && _destroy_git "$1" remote get-url --push --all "$2" 2>/dev/null)" && [ -n "$urls" ] || return 1
  while IFS= read -r url; do
    case "$url" in
      https://?* | http://?* | ssh://?* | git://?*) ;;
      *://* | *::* | :*) return 1 ;;
      *:*) case "${url%%:*}" in */*) return 1 ;; esac ;; # host:path
      *) return 1 ;;
    esac
  done <<<"$urls"
}

# _destroy_store_empty <folder> — 0 when it is not there or holds nothing. Git keeps the whole repository of a submodule
# in modules/ of the git folder, also after the submodule itself was taken out.
_destroy_store_empty() { { [ ! -e "$1" ] && [ ! -L "$1" ]; } || [ -z "$(ls -A "$1" 2>&1)" ]; }

# _destroy_stopped <git folder> — prints what a rebase, a patch series or a merge that stopped half way keeps there, and
# nothing when there is none. The changes it put aside (--autostash) are in no ref and git status does not show them.
_destroy_stopped() {
  local name
  for name in rebase-merge rebase-apply MERGE_AUTOSTASH; do
    if [ -e "$1/$name" ] || [ -L "$1/$name" ]; then printf '%s' "$1/$name"; return 0; fi
  done
}

# _destroy_inner_safe <repository> — a repository inside a lane: 0 when it is one of its own and its config starts
# nothing, else 1 with the reason on stderr. Asked of every one before the first git status, which would also look into
# the submodules of a repository. A bare repository is not recognised as one.
_destroy_inner_safe() {
  local at="$1" real out
  out="has a .git that is not a folder of its own (a submodule or a linked worktree)"
  [ -d "$at/.git" ] && [ ! -L "$at/.git" ] || { echo "$out" >&2; return 1; }
  real="$(cd "$at" 2>/dev/null && pwd -P)" && [ "$(_destroy_git "$at" rev-parse --path-format=absolute --show-toplevel --git-common-dir 2>/dev/null)" = "$real"$'\n'"$real/.git" ] &&
    _destroy_git "$at" rev-parse -q --verify 'HEAD^{commit}' >/dev/null 2>&1 && out="$(_destroy_git "$at" rev-parse --show-superproject-working-tree 2>/dev/null)" ||
    { echo "cannot be read by git, or has no commit" >&2; return 1; }
  [ -z "$out" ] || { echo "is a checked-out submodule" >&2; return 1; }
  if [ -e "$at/.git/worktrees" ] && [ -n "$(ls -A "$at/.git/worktrees" 2>&1)" ]; then echo "has other worktrees" >&2; return 1; fi
  out="$(_destroy_git "$at" config --show-scope --includes --name-only --get-regexp '^filter\..*\.(clean|process)$' 2>/dev/null)" || [ "$?" -eq 1 ] ||
    { echo "has a config that git cannot read" >&2; return 1; }
  case $'\n'"$out" in *$'\n'local* | *$'\n'worktree*) echo "has a filter in its own config, which git would run" >&2; return 1 ;; esac
  _destroy_store_empty "$at/.git/modules" ||
    { echo "still has the store of a submodule in .git/modules, which would go with it (if nothing in it is missed, delete that folder by hand)" >&2; return 1; }
}

# _destroy_inner_look <repository> <temporary folder> — after _destroy_inner_safe. Prints "<ignored> <state>" when it is
# clean and wholly on a remote, as of its last fetch; else 1 with the reason on stderr.
_destroy_inner_look() {
  local at="$1" out names name files refs remotes=()
  out="$(_destroy_stopped "$at/.git")"
  [ -z "$out" ] || { echo "has a rebase or merge that stopped half way (${out##*/})" >&2; return 1; }
  refs="$(_destroy_git "$at" for-each-ref --format='%(objectname) %(refname)' 2>&1)" && names="$(_destroy_git "$at" remote 2>/dev/null)" ||
    { echo "has refs that git cannot read" >&2; return 1; }
  case "$refs" in *" refs/stash"*) echo "has a stash" >&2; return 1 ;; esac
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    # One such remote is enough to refuse: its branches can stand among those of another (its fetch line says where).
    _destroy_remote_counts "$at" "$name" || { echo "has a remote that is not a network address ($name)" >&2; return 1; }
    remotes+=("--remotes=$name")
  done <<<"$names"
  # every branch, every tag and a detached HEAD
  out="$(_destroy_git "$at" rev-list --count HEAD --all --not ${remotes[@]+"${remotes[@]}"} 2>/dev/null)" || out=""
  [ "$out" = 0 ] || { echo "has commits that are on no remote, as of its last fetch (${out:-git cannot count them})" >&2; return 1; }
  files="$(_destroy_files_read "$at" "$2")" || return 1
  [ "${files%% *}" = 0 ] || { echo "has uncommitted or untracked files (${files%% *})" >&2; return 1; }
  files="${files#* }"
  printf '%s %s %s' "${files%% *}" "${files##* }" "$(_destroy_git "$at" rev-parse HEAD) $refs"
}

# _destroy_files_look <lane> — prints "<changed> <ignored> <digest> <repositories inside>"; 1 with the reason on
# stderr. The ignored files of the repositories inside are in <ignored>, their state is in <digest>.
_destroy_files_look() {
  local tmp rc=0 step found one files ignored=0 count=0 state=""
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-destroy.XXXXXX")" || { echo "no temporary folder could be made" >&2; return 1; }
  if ! /usr/bin/find "$1" -iname .git -prune -print0 >"$tmp/git" 2>"$tmp/err"; then
    printf 'it cannot be searched: %s\n' "$(head -n 1 "$tmp/err")" >&2
    rc=1
  fi
  for step in safe look; do
    while [ "$rc" -eq 0 ] && IFS= read -r -d '' found; do
      found="${found%/*}"
      [ "$found" != "$1" ] || continue
      if ! one="$("_destroy_inner_$step" "$found" "$tmp" 2>&1)"; then
        printf 'it holds another git repository that %s: %s\n' "$one" "${found#"$1"/}" >&2
        rc=1
      elif [ "$step" = look ]; then
        count=$((count + 1)) ignored=$((ignored + ${one%% *})) state="$state$found $one"$'\n'
      fi
    done <"$tmp/git"
  done
  if [ "$rc" -eq 0 ] && files="$(_destroy_files_read "$1" "$tmp")"; then
    one="${files#* }"
    printf '%s %s %s %s\n' "${files%% *}" "$((ignored + ${one%% *}))" \
      "$(printf '%s\n%s' "${files##* }" "$state" | shasum -a 256 | cut -d' ' -f1)" "$count"
  else
    rc=1
  fi
  /bin/rm -rf "$tmp"
  return "$rc"
}

# _destroy_is_gone <path> — 0 when it clearly does not exist: the nearest folder above it can be read
_destroy_is_gone() {
  local up="$1"
  [ ! -e "$1" ] && [ ! -L "$1" ] || return 1
  while [ ! -e "$up" ] && [ ! -L "$up" ] && [ "$up" != "/" ]; do up="$(dirname "$up")"; done
  [ -d "$up" ] && [ -r "$up" ] && [ -x "$up" ]
}

# _destroy_real <path> — the path with every link in it resolved; its last part may be missing
_destroy_real() {
  local up="$1" rest=""
  while [ ! -d "$up" ] && [ "$up" != / ] && [ "$up" != . ]; do rest="/${up##*/}$rest"; up="$(dirname "$up")"; done
  up="$(cd "$up" 2>/dev/null && pwd -P)" || return 1
  printf '%s%s' "${up%/}" "$rest"
}

# _destroy_entry <repo> <path> — what git has on record for a working copy: prints "locked" or "open", and after
# "open" the commit when its HEAD is detached. 1 when git cannot say, 2 when it does not know that path.
_destroy_entry() {
  local out want line here=0 head="" detached=0 locked=0 seen=0
  out="$(git_in "$1" worktree list --porcelain 2>/dev/null)" && want="$(_destroy_real "$2")" || return 1
  while IFS= read -r line; do
    case "$line" in
      "worktree "*)
        here=0
        line="${line#worktree }"
        if [ "${line##*/}" = "${want##*/}" ] && [ "$(_destroy_real "$line")" = "$want" ]; then here=1 seen=1; fi
        ;;
      "HEAD "*) [ "$here" -eq 0 ] || head="${line#HEAD }" ;;
      detached) [ "$here" -eq 0 ] || detached=1 ;;
      locked | "locked "*) [ "$here" -eq 0 ] || locked=1 ;;
    esac
  done <<<"$out"
  [ "$seen" -eq 1 ] || return 2
  if [ "$locked" -eq 1 ]; then printf locked; return 0; fi
  [ "$detached" -eq 1 ] || head=""
  printf 'open%s' "${head:+ $head}"
}

# _destroy_loose <repo> <real path of that repo> <commit> — how many of its commits nothing holds once this team's
# own branches are gone: no other branch, no remote branch, no tag
_destroy_loose() {
  local role skip=()
  for role in $(reg_list); do
    [ "$(reg_field "$role" kind)" = worker ] && branch_is_ours "$role" || continue
    [ "$(cd "$(worker_repo "$role")" 2>/dev/null && pwd -P)" = "$2" ] || continue
    skip+=("--exclude=$(reg_field "$role" branch)")
  done
  git_in "$1" rev-list --count "$3" --not HEAD ${skip[@]+"${skip[@]}"} --branches --remotes --tags 2>/dev/null
}

# _destroy_lane_gitdir <git folder of the repository> <lane> <lane|gone> — prints the lane's own git folder, which goes with
# it: nothing when git has none for a lane that is gone, 1 when git cannot say
_destroy_lane_gitdir() {
  local entry at want
  if [ "$3" = lane ]; then "$GIT_BIN" -C "$2" rev-parse --absolute-git-dir 2>/dev/null; return; fi
  want="$(_destroy_real "$2")" || return 1
  for entry in "$1"/worktrees/*; do
    [ -d "$entry" ] || continue
    at="$(head -n 1 "$entry/gitdir" 2>/dev/null)" && [ -n "$at" ] || continue
    case "$at" in /*) ;; *) at="$entry/$at" ;; esac # worktree.useRelativePaths
    at="${at%/.git}"
    if [ "${at##*/}" = "${want##*/}" ] && [ "$(_destroy_real "$at")" = "$want" ]; then printf '%s' "$entry"; return 0; fi
  done
}

# _destroy_lane_look <role> — sets LANE_LOOK to "<kind> <changed> <ignored> <unmerged> <loose> <tip|-> <digest> <repositories inside>".
# kind: lane, gone (its folder is no longer there) or project (it works in the repository itself: never deleted).
# loose: commits of a detached HEAD that only this team's own branches hold, or nothing (_destroy_loose).
_destroy_lane_look() {
  local role="$1" path branch repo real top common tip unmerged=0 loose=0 head="" on="" kind=lane files="0 0 - 0" rc=0 hand entry changed ignored digest nested main own stopped
  LANE_LOOK=""
  path="$(reg_field "$role" workdir)" && branch="$(reg_field "$role" branch)" ||
    { _destroy_no "$role: its record cannot be read."; return 1; }
  repo="$(worker_repo "$role")"
  hand="Look at it by hand: $path"
  main="$(cd "$repo" 2>/dev/null && pwd -P)" && common="$(git_in "$repo" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" ||
    { _destroy_no "$role: git cannot read its repository $repo. Put that repository back, or repair it by hand."; return 1; }
  tip="$(_destroy_tip "$repo" "$branch")" ||
    { _destroy_no "$role: git cannot say where branch $branch is. Repair $repo by hand (git fsck)."; return 1; }
  if [ -n "$tip" ]; then
    unmerged="$(git_in "$repo" rev-list --count "$tip" --not HEAD 2>/dev/null)" ||
      { _destroy_no "$role: git cannot count the commits of branch $branch. Repair $repo by hand (git fsck)."; return 1; }
  fi
  if [ -d "$path" ] && [ "$(cd "$path" 2>/dev/null && pwd -P)" = "$main" ]; then
    kind=project
  elif _destroy_is_gone "$path"; then
    kind=gone
  else
    if [ -L "$path" ] || ! real="$(cd "$path" 2>/dev/null && pwd -P)"; then
      _destroy_no "$role: its worktree cannot be opened. $hand"
      return 1
    fi
    _inside_worktrees "$path" "$(worker_trees_dir "$role")" ||
      { _destroy_no "$role: its record points outside the worktrees folder $(worker_trees_dir "$role"). $hand, then take the worker off the books: teamctl remove $role --team $TEAM"; return 1; }
    if [ "$TEAM" = "$WOLFMUX_DEFAULT_TEAM" ] && _inside_worktrees "$path" "$(worker_trees_dir "$role")/teams"; then
      _destroy_no "$role: its record points at a worktree of another team. $hand, then take the worker off the books: teamctl remove $role --team $TEAM"
      return 1
    fi
    top="$("$GIT_BIN" -C "$path" rev-parse --show-toplevel 2>/dev/null)" && [ "$top" = "$real" ] &&
      [ "$("$GIT_BIN" -C "$path" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" = "$common" ] || {
      if [ "$(reg_field "$role" folder_deleted)" = partly ]; then
        _destroy_no "$role: its worktree is partly deleted. An earlier run started to delete it, and git no longer knows it. Delete the rest by hand, then run this again: chmod -R u+w \"$path\"; rm -rf \"$path\""
        return 1
      fi
      _destroy_no "$role: git cannot read its worktree as one of $repo. $hand, save what you need, then delete that folder yourself."
      return 1
    }
    head="$("$GIT_BIN" -C "$path" rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null)" ||
      { _destroy_no "$role: git cannot read the HEAD of its worktree. $hand"; return 1; }
    on="$("$GIT_BIN" -C "$path" symbolic-ref -q HEAD 2>/dev/null)" || rc=$?
    [ "$rc" -le 1 ] || { _destroy_no "$role: git cannot read the HEAD of its worktree. $hand"; return 1; }
    files="$(_destroy_files_look "$path" 2>&1)" ||
      { _destroy_no "$role: $files. This look cannot count what is in there. Move it out of the worktree, or repair it by hand: $path"; return 1; }
  fi
  if [ "$kind" != project ]; then
    rc=0
    entry="$(_destroy_entry "$repo" "$path")" || rc=$?
    if [ "$rc" -eq 2 ] && [ "$kind" = gone ] && [ -n "$(reg_field "$role" folder_deleted)" ]; then entry=open rc=0; fi # by a purge that stopped, or destroy --worktrees
    case "$rc" in
      0) ;;
      2) _destroy_no "$role: git no longer knows its worktree $path, so nobody can say what it held. If nothing in it is missed, take the worker off the books: teamctl remove $role --team $TEAM"; return 1 ;;
      *) _destroy_no "$role: git cannot list the worktrees of $repo. Repair it by hand."; return 1 ;;
    esac
    if [ "$entry" = locked ]; then
      _destroy_no "$role: its worktree is locked. If it may go, unlock it: git -C \"$repo\" worktree unlock \"$path\""
      return 1
    fi
    own="$(_destroy_lane_gitdir "$common" "$path" "$kind")" ||
      { _destroy_no "$role: the git folder of its worktree cannot be read. $hand"; return 1; }
    if [ -n "$own" ]; then
      _destroy_store_empty "$own/modules" ||
        { _destroy_no "$role: the store of a submodule would go with it. If nothing in it is missed, delete that folder by hand, then run this again: $own/modules"; return 1; }
      stopped="$(_destroy_stopped "$own")"
      [ -z "$stopped" ] ||
        { _destroy_no "$role: a rebase or merge stopped half way in its worktree, and the changes it put aside are only in $stopped. Finish or abort it there, or, if nothing in it is missed, delete that by hand, then run this again."; return 1; }
    fi
    if [ "$kind" = gone ]; then head="${entry#open}" head="${head# }"; fi
  fi
  if [ -n "$head" ] && [ -z "$on" ]; then
    loose="$(_destroy_loose "$repo" "$main" "$head")" ||
      { _destroy_no "$role: git cannot count the commits of its detached HEAD $head. $hand"; return 1; }
  fi
  read -r changed ignored digest nested <<<"$files"
  case "$changed$ignored$nested" in *[!0-9]* | "") _destroy_no "$role: its files cannot be counted. $hand"; return 1 ;; esac
  case "$unmerged$loose" in *[!0-9]*) _destroy_no "$role: its commits cannot be counted. $hand"; return 1 ;; esac
  LANE_LOOK="$kind $changed $ignored $unmerged $loose ${tip:--} ${head:--}:${on:--}:$digest $nested"
}

# destroy_lane_get <role> <field number> — from the first look: 2 kind, 3 changed, 4 ignored, 5 unmerged, 6 loose, 7 tip, 9 repositories inside
destroy_lane_get() { printf '%s' "$DESTROY_LANES" | awk -v r="$1" -v n="$2" '$1 == r { print $n }'; }

# destroy_lane_same <role> — 0 when this lane is exactly as in the look that was compared
destroy_lane_same() {
  _destroy_lane_look "$1" || return 1
  [ "$1 $LANE_LOOK" = "$(printf '%s' "$DESTROY_LANES" | awk -v r="$1" '$1 == r')" ] || _destroy_no "$1 changed"
}

# destroy_look — takes the picture: sets DESTROY_LOOK and DESTROY_LANES, or DESTROY_WHY and 1. Changes nothing.
destroy_look() {
  local file role record live meta=absent
  DESTROY_LOOK="" DESTROY_LANES="" DESTROY_WHY="" DESTROY_RUNS=0
  _destroy_session_look || return 1
  if [ -e "$STATE_DIR/meta.json" ]; then
    meta="$(shasum -a 256 <"$STATE_DIR/meta.json" 2>/dev/null)" || { _destroy_no "$STATE_DIR/meta.json cannot be read."; return 1; }
  fi
  DESTROY_LOOK="meta $meta"$'\n'
  if [ -e "$STATE_DIR/agents" ] || [ -L "$STATE_DIR/agents" ]; then
    [ -d "$STATE_DIR/agents" ] && [ -r "$STATE_DIR/agents" ] && [ -x "$STATE_DIR/agents" ] ||
      { _destroy_no "the records of team '$TEAM' cannot be read: $STATE_DIR/agents"; return 1; }
    for file in "$STATE_DIR"/agents/*.json; do
      [ -e "$file" ] || [ -L "$file" ] || continue
      role="${file##*/}"
      role="${role%.json}"
      # updated_at alone is no change of the team
      record="$("$JQ_BIN" -ceS --arg r "$role" 'if type == "object" and .role == $r and ($r | test("^[A-Za-z0-9_-]+$"))
          and (.kind == "lead" or (.kind == "worker" and (.workdir | type) == "string" and (.workdir | startswith("/"))))
          and ([.workdir, .branch, .repo | strings | test("[[:cntrl:]]")] | any | not)
        then del(.updated_at) else error("not a record") end' "$file" 2>/dev/null)" ||
        { _destroy_no "$role: its record cannot be read, or names no worktree. Look at it by hand: $file"; return 1; }
      DESTROY_LOOK="$DESTROY_LOOK$record"$'\n'
      case "$record" in *'"kind":"worker"'*) ;; *) continue ;; esac
      _destroy_lane_look "$role" || return 1
      DESTROY_LANES="$DESTROY_LANES$role $LANE_LOOK"$'\n'
    done
  fi
  if live="$(destroy_live_process)"; then
    _destroy_no "team '$TEAM' still runs ($live), though tmux does not show its session. Only a stopped team is deleted: end that process yourself ($(destroy_way_out "$live"))."
    return 1
  fi
  # After a crash the record says running and its process is gone. One that says running and names none tells nothing.
  for role in $(reg_list); do
    [ "$(reg_field "$role" state)" = running ] || continue
    if ! [[ "$(reg_field "$role" pane_pid)" =~ ^[1-9][0-9]*$ ]]; then
      _destroy_no "$role: its record says it runs and names no process, so nobody can say whether it ended. Make sure that it did, then mark the team as stopped and run this again: teamctl destroy --team $TEAM --yes."
      return 1
    fi
  done
  DESTROY_LOOK="$DESTROY_LOOK$DESTROY_LANES"
}

# destroy_first_look — before the report and the question. Dies (1) when the team runs or cannot be read.
destroy_first_look() {
  destroy_look && return 0
  if [ "$DESTROY_RUNS" -eq 1 ]; then
    die "$DESTROY_WHY Nothing was deleted. Stop it first, then run this again:
  teamctl destroy --team $TEAM"
  fi
  die "$DESTROY_WHY Nothing was deleted."
}

# destroy_second_look — under the lock, before anything goes. Dies (65), lock released, unless the team is
# exactly what the first look saw.
destroy_second_look() {
  local before="$DESTROY_LOOK" lanes="$DESTROY_LANES" what
  if destroy_look; then
    [ "$DESTROY_LOOK" != "$before" ] || return 0
    what="$(printf '%s' "$lanes" | { grep -vxF -- "${DESTROY_LANES:- }" || true; } | cut -d' ' -f1 | tr '\n' ' ')"
    DESTROY_WHY="Team '$TEAM' changed since the first look${what:+: ${what% }}."
  fi
  lock_release 2>/dev/null || true
  die "$DESTROY_WHY Nothing was deleted. Run the command again to see it as it is now." 65
}

# destroy_watch_end — a rotation's watch outlives a session that crashed or was killed. Ended the way a plain
# destroy ends it (rotate_worker_start_cancel), for every conversation and not only the recorded one. Dies when it cannot be.
destroy_watch_end() {
  local dir watch bad=""
  for dir in "$STATE_DIR"/run/*/rotation-start "$STATE_DIR"/run/*/rotation-start/*; do
    [ -d "$dir" ] || continue
    if [ ! -r "$dir" ] || [ ! -x "$dir" ]; then bad="$dir"; fi
  done
  for watch in "$STATE_DIR"/run/*/rotation-start/*/watch; do
    [ -e "$watch" ] || [ -L "$watch" ] || continue
    /bin/rm -f "$watch" 2>/dev/null || bad="$watch"
  done
  [ -n "$bad" ] || return 0
  lock_release 2>/dev/null || true
  die "the watch of a rotation cannot be ended: $bad. Nothing was deleted. Delete that file by hand, then run this again." 65
}

# destroy_stop_at <role> <roles whose folder is already deleted> — a lane changed while the others went, or git refused
# to delete it. Dies (65). No branch and no record is deleted before the last folder is.
destroy_stop_at() {
  lock_release 2>/dev/null || true
  if [ -z "${2// /}" ]; then die "$DESTROY_WHY. No other teammate was touched. Run the command again to see it as it is now." 65; fi
  die "stopped at $1: $DESTROY_WHY. Already deleted:$2 (the worktree; every branch and record is still there). Run the command again to see what is left." 65
}
