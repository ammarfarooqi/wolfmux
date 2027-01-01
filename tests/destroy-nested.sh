#!/bin/bash
# destroy-nested.sh — what `teamctl destroy --purge` makes of a git repository inside a lane: it goes with the lane
# only when it is clean and wholly on a remote. The made-up team and its helpers are in destroy-team.inc.
. "$(dirname "$0")/destroy-team.inc"

echo "== a repository inside a working copy"
git init -q -b main "$WORK/seed"; echo lib >"$WORK/seed/lib.c"; echo '*.o' >"$WORK/seed/.gitignore"
git -C "$WORK/seed" add -A; git -C "$WORK/seed" commit -qm lib
git clone -q --bare "$WORK/seed" "$WORK/remote.git"
# clone_in <folder>: a clone whose remote is a network address. Nothing ever connects to it.
clone_in() { git clone -q "$WORK/remote.git" "$1" 2>/dev/null && git -C "$1" remote set-url origin https://example.invalid/r.git; }
fresh_nest() { NEST="$BE/target/lib"; /bin/rm -rf "$NEST"; /bin/mkdir -p "$BE/target"; clone_in "$NEST"; }
new_team nest
stop_team
export NEST
for dir in target .build/checkouts .venv/src vendor; do # a build folder, two ignored ones, one that git sees
  NEST="$BE/$dir/lib"
  for how in "an uncommitted file|echo x >>lib.c" "an untracked file|echo x >new.c" "a stash|echo x >>lib.c; git stash -q" \
    "a commit on no remote|git commit -q --allow-empty -m mine" "a branch on no remote|git checkout -q -b side; git commit -q --allow-empty -m mine; git checkout -q main" \
    "a tag on no remote|git checkout -q --detach; git commit -q --allow-empty -m mine; git tag t; git checkout -q main" \
    "a detached HEAD on no remote|git checkout -q --detach; git commit -q --allow-empty -m mine" "no remote|git remote remove origin" \
    "a remote inside the lane|git clone -q --bare . \"$BE/target/r.git\"; git remote set-url origin \"$BE/target/r.git\"" \
    "a worktree of its own|git worktree add -q \"$WORK/wt\"" "a .git file|mv .git ../g; echo gitdir: ../g >.git" \
    "a filter in its config|git config filter.own.clean cat" "a broken .git|/bin/rm -f .git/HEAD"; do
    /bin/rm -rf "$BE/target/r.git" "$WORK/wt" "$(dirname "$NEST")/g"
    case "$dir:$how" in target:* | *:"a commit on"* | *:"an untracked"* | *:"a broken"*) ;; *) continue ;; esac
    /bin/rm -rf "$NEST"; /bin/mkdir -p "$(dirname "$NEST")"; clone_in "$NEST"
    (cd "$NEST" && eval "${how#*|}") >/dev/null 2>&1
    purge
    refused "$dir/lib with ${how%%|*}" "be: .*repository.*$dir/lib"
  done
  /bin/rm -rf "$BE/target/r.git" "$WORK/wt" "$(dirname "$NEST")/g"
  /bin/rm -rf "$NEST"; clone_in "$NEST"
done
NEST="$BE/target/lib"
REMOTE="$WORK/remote.git"; export REMOTE
for how in "a remote that is a folder|not a network address|git remote set-url origin \"$REMOTE\"" \
  "a remote that is a file address|not a network address|git remote set-url origin \"file://$REMOTE\"" \
  "a remote that git rewrites to a folder|not a network address|git config url.\"$REMOTE\".insteadOf https://example.invalid/r.git" \
  "a push address that is a folder|not a network address|git remote set-url --push origin \"$REMOTE\"" \
  "a remote helper|not a network address|git remote set-url origin ext::https://example.invalid/r.git" \
  "a second remote that is a folder, its name another spelling of origin|not a network address (Origin)|git remote add Origin \"$REMOTE\"" \
  "a second remote that is a folder and fetches into the branches of origin|not a network address (bak)|git remote add bak \"$REMOTE\"; git config remote.bak.fetch +refs/heads/*:refs/remotes/origin/*" \
  "a rebase that stopped half way with the changes it put aside|stopped|git commit -q --allow-empty -m two; git update-ref refs/remotes/origin/main HEAD; echo mine >>lib.c; git rebase -q --autostash -x false HEAD~1" \
  "a patch series that stopped half way|stopped|/bin/mkdir .git/rebase-apply" \
  "a merge that put changes aside|stopped|git rev-parse HEAD >.git/MERGE_AUTOSTASH" \
  "the store of a submodule that was taken out|by hand|/bin/mkdir -p .git/modules/old && echo x >.git/modules/old/HEAD"; do
  fresh_nest
  (cd "$NEST" && eval "${how#*|*|}") >/dev/null 2>&1
  text="${how#*|}"; text="${text%%|*}"
  purge
  refused "target/lib with ${how%%|*}" "be: .*$text"
done
fresh_nest
(cd "$NEST" && git config remote.origin/x.url https://example.invalid/x.git && git config remote.origin/x.fetch "+refs/heads/*:refs/remotes/origin/x/*")
ask
check "target/lib with two network remotes, one named inside the other: not refused" '[ "$RC" -eq 1 ] && nothing_gone && printf "%s" "$OUT" | grep -qE "[0-9] git repositor(y|ies) inside"'
fresh_nest; /bin/rm -rf "$NEST"; git clone -q --shared "$WORK/seed" "$NEST" 2>/dev/null
purge
refused "target/lib as a clone --shared of a folder" "be: .*repository.*target/lib"
for url in "git@example.invalid:team/r.git" "ssh://git@example.invalid/r.git" "git://example.invalid/r.git"; do
  fresh_nest; git -C "$NEST" remote set-url origin "$url"
  ask
  check "target/lib with the network address $url: not refused" '[ "$RC" -eq 1 ] && nothing_gone && printf "%s" "$OUT" | grep -qE "[0-9] git repositor(y|ies) inside"'
done
# git status of the outer one would run the filter of the inner one
fresh_nest
printf '#!/bin/sh\necho ran >>"%s/filter-ran"\ncat\n' "$WORK" >"$WORK/filter"; /bin/chmod +x "$WORK/filter"
for sub in a m z; do
  clone_in "$NEST/$sub"
  git -C "$NEST/$sub" config filter.x.clean "$WORK/filter"; echo '*.c filter=x' >"$NEST/$sub/.git/info/attributes"
  git -C "$NEST" add "$sub" 2>/dev/null
done
git -C "$NEST" commit -qm links; git -C "$NEST" update-ref refs/remotes/origin/main HEAD
for sub in a m z; do touch -t 203001010101 "$NEST/$sub/lib.c"; done
/bin/rm -f "$WORK/filter-ran"
purge
refused "a repository whose submodules have a filter in their own config" "be: .*repository.*target/lib"
check "and no such filter was run on the way to that answer" '[ ! -e "$WORK/filter-ran" ]'
fresh_nest; git -C "$NEST" remote set-url origin "$WORK/remote.git"
(cd "$BE/target/lib" && git -c protocol.file.allow=always submodule add -q "$WORK/remote.git" sub && git commit -qm sub && git push -q origin main) >/dev/null 2>&1
purge
refused "a checked-out submodule" "be: .*repository.*target/lib"
for dir in target .build/checkouts .venv/src vendor; do # all four again: a failing run above made another team
  [ -d "$BE/$dir/lib/.git" ] || { /bin/mkdir -p "$BE/$dir"; clone_in "$BE/$dir/lib"; }
done
fresh_nest
# its own config must start nothing: git status asks a file monitor
printf '#!/bin/sh\necho ran >>"%s/ran"\ncat\n' "$WORK" >"$WORK/program"; /bin/chmod +x "$WORK/program"
(cd "$BE/target/lib" && git config core.fsmonitor "$WORK/program" && touch -t 203001010101 lib.c && echo x >lib.o)
ask
check "clean clones in all four folders: allowed, and counted in one line" \
  '[ "$RC" -eq 1 ] && nothing_gone && printf "%s" "$OUT" | grep "4 git repositories" | grep -q "last fetch" && printf "%s" "$OUT" | grep -q "2 git-ignored files" && printf "%s" "$OUT" | grep " be " | grep -q "nothing to lose"'
check "the config of such a repository starts no program" '[ ! -e "$WORK/ran" ]'
raced "a commit in a repository inside" 'cd "$BE/target/lib" && git commit -q --allow-empty -m mine' 'git -C "$BE/target/lib" reset -q --hard HEAD~1'
purge
check "and the team goes" all_gone

echo
echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
