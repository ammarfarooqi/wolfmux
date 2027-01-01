#!/bin/bash
# destroy-lanes.sh — what `teamctl destroy --purge` makes of a single lane: what it deletes itself, a lane that
# must not go, a lane that is gone in whole or in part. Repositories inside a lane: destroy-nested.sh. The made-up team and its helpers are in destroy-team.inc.
. "$(dirname "$0")/destroy-team.inc"

echo "== what the purge itself does to one lane is no change of another"
new_team own1
stop_team
git -C "$BE" checkout -q --detach "$FE_BR"
ask
check "detached on a commit that only a teammate's branch holds: the first look says it is work" \
  '[ "$RC" -eq 1 ] && nothing_gone && printf "%s" "$OUT" | grep -A3 " be " | grep -q "1 commit on a detached HEAD"'
purge
check "and the purge takes the whole team" all_gone
new_team own2
stop_team
git -C "$BE" checkout -q --detach; git -C "$BE" commit -q --allow-empty -m "be: loose"
/bin/rm -rf "$BE"
ask
check "a missing lane with a detached HEAD: its commit is work" \
  '[ "$RC" -eq 1 ] && [ -d "$FE" ] && printf "%s" "$OUT" | grep -A3 " be " | grep -q "1 commit on a detached HEAD"'
purge
check "and the purge takes the whole team, missing lane and all" all_gone

echo "== a missing lane that git knows under another spelling, or not at all"
new_team spelled
stop_team
ln -s "$WOLFMUX_DATA" "$WORK/linked"
git -C "$BE" checkout -q --detach; git -C "$BE" commit -q --allow-empty -m "be: loose"
/bin/rm -rf "$BE"
jq --arg p "$WORK/linked${BE#"$WOLFMUX_DATA"}" '.workdir = $p' "$STATE/agents/be.json" >"$TMPDIR/r" && cat "$TMPDIR/r" >"$STATE/agents/be.json"
ask
check "the record goes through a symlink: the commit of its detached HEAD is still found" \
  '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -A3 " be " | grep -q "1 commit on a detached HEAD"'
git -C "$PROJECT" worktree prune
purge
check "git no longer lists it: refused, nothing changed, and the text names the way out" \
  '[ "$RC" -eq 1 ] && [ "$BEFORE" = "$AFTER" ] && lock_free && printf "%s" "$OUT" | grep -q "teamctl remove be --team $T"'
teamctl remove be --team "$T" --yes --force >/dev/null 2>&1
purge
check "that way out works" all_gone


echo "== a lane that must not go"
new_team kept
stop_team
git -C "$PROJECT" worktree lock "$BE"
purge
refused "a lane that is locked (git worktree lock)" "be: .*locked" keep
git -C "$PROJECT" worktree unlock "$BE"
REAL_GIT="$(command -v git)"; export REAL_GIT
/bin/mkdir -p "$WORK/shim"
printf '#!/bin/bash\ncase " $* " in *" worktree remove "*/be-*) echo "fatal: made up" >&2; exit 128 ;; esac\nexec "$REAL_GIT" "$@"\n' >"$WORK/shim/git"
/bin/chmod +x "$WORK/shim/git"
OUT="$(PATH="$WORK/shim:$PATH" GIT_BIN="$WORK/shim/git" teamctl destroy --team "$T" --purge --force 2>&1 </dev/null)"; RC=$?
check "git refuses to remove a lane: it stops there and deletes nothing by another way" \
  '[ "$RC" -eq 65 ] && [ -f "$BE/file.txt" ] && [ -f "$STATE/agents/be.json" ] && lock_free && printf "%s" "$OUT" | grep -q "made up"'
purge
check "and the next run finishes" all_gone
new_team other
stop_team
teamctl start fable --team default --no-attach --skip-beads >/dev/null 2>&1
teamctl policy auto-reclaim off --team default >/dev/null 2>&1
teamctl spawn w glm53 --team default --no-kickoff >/dev/null 2>&1
teamctl destroy --team default --yes >/dev/null 2>&1
FIRST="$(dirname "$(dirname "$STATE")")"
jq --arg p "$BE" '.workdir = $p' "$FIRST/agents/w.json" >"$TMPDIR/r" && cat "$TMPDIR/r" >"$FIRST/agents/w.json"
OUT="$(teamctl destroy --team default --purge --force 2>&1 </dev/null)"; RC=$?
check "the first team with a record that names a lane of another team: refused" \
  '[ "$RC" -eq 1 ] && nothing_gone && [ -f "$FIRST/agents/w.json" ] && printf "%s" "$OUT" | grep -q "w: .*another team"'

echo "== a lane whose folder \`destroy --worktrees\` deleted: its branch and record are kept, and git forgets the folder"
new_team parted
git -C "$BE" commit -q --allow-empty -m "be: kept on its branch"
teamctl destroy --team "$T" --worktrees --yes >/dev/null 2>&1
check "setup: the folder is gone, the branch and the record are kept" \
  '[ ! -e "$BE" ] && [ -f "$STATE/agents/be.json" ] && git -C "$PROJECT" show-ref --verify -q "refs/heads/$BE_BR" && ! git -C "$PROJECT" worktree list | grep -qF "$BE"'
ask
check "its commit still counts as work at risk, and nothing goes without an answer" \
  '[ "$RC" -eq 1 ] && [ -f "$STATE/agents/be.json" ] && git -C "$PROJECT" show-ref --verify -q "refs/heads/$BE_BR" && printf "%s" "$OUT" | grep -q "be: kept on its branch"'
purge
check "and the purge takes the whole team" all_gone
new_team loosened
git -C "$BE" commit -q --allow-empty -m "be: on its branch"
git -C "$BE" checkout -q --detach; git -C "$BE" commit -q --allow-empty -m "be: on no branch"
teamctl destroy --team "$T" --worktrees --yes >/dev/null 2>&1
OUT="$(teamctl destroy --team "$T" --purge --force 2>&1 </dev/null)"; RC=$?
check "a lane deleted while it sat on a commit that no branch holds is still refused" \
  '[ "$RC" -eq 1 ] && [ -e "$STATE/agents" ] && { [ -d "$BE" ] || printf "%s" "$OUT" | grep -q "be: .*nobody can say what it held"; }'

echo "== the store of a submodule in the lane's own git folder"
new_team store
stop_team
STORE="$(git -C "$BE" rev-parse --absolute-git-dir)/modules"
/bin/mkdir -p "$STORE"
ask
check "an empty one is nothing" '[ "$RC" -eq 1 ] && nothing_gone && printf "%s" "$OUT" | grep " be " | grep -q "nothing to lose"'
/bin/mkdir -p "$STORE/old"; echo x >"$STORE/old/HEAD"
purge
refused "one that holds something" "be: .*$STORE"
/bin/rm -rf "$BE"
purge
check "the same when the folder of the lane is gone: git worktree prune would delete it" \
  '[ "$RC" -eq 1 ] && [ "$BEFORE" = "$AFTER" ] && [ -f "$STORE/old/HEAD" ] && lock_free && printf "%s" "$OUT" | grep -qF "be: " && printf "%s" "$OUT" | grep -qF "$STORE"'
/bin/rm -rf "$STORE"
purge
check "and with the store deleted by hand, the team goes" all_gone

# git worktree prune deletes the entry of every worktree whose folder is gone, also of one that is not this team's
new_team stranger
stop_team
OTHER="$WORK/other-tree"
git -C "$PROJECT" worktree add -q --detach "$OTHER"
OTHER_STORE="$(git -C "$OTHER" rev-parse --absolute-git-dir)/modules/old"
/bin/mkdir -p "$OTHER_STORE"; echo x >"$OTHER_STORE/HEAD"
/bin/rm -rf "$OTHER"
purge
check "a worktree of somebody else whose folder is gone: the team goes, and that store stays" 'all_gone && [ -f "$OTHER_STORE/HEAD" ]'
/bin/rm -rf "$OTHER_STORE"; git -C "$PROJECT" worktree prune
new_team moved
stop_team
git -C "$PROJECT" worktree add -q --detach "$OTHER"
git -C "$OTHER" commit -q --allow-empty -m "theirs, on no branch"; THEIRS="$(git -C "$OTHER" rev-parse HEAD)"
/bin/mv "$OTHER" "$WORK/moved-away"
/bin/rm -rf "$BE"
purge
/bin/mv "$WORK/moved-away" "$OTHER"
check "a lane that is gone, beside a worktree of somebody else that is moved away: the team goes" all_gone
check "and git still knows that worktree and the commit only it holds" \
  '[ "$(git -C "$OTHER" rev-parse HEAD)" = "$THEIRS" ] && git -C "$PROJECT" worktree list | grep -q other-tree && ! git -C "$PROJECT" fsck --unreachable --no-reflogs 2>/dev/null | grep -q "$THEIRS"'
git -C "$PROJECT" worktree remove --force "$OTHER"
new_team linkgone
stop_team
/bin/rm -rf "$BE"
jq --arg p "$WORK/linked${BE#"$WOLFMUX_DATA"}" '.workdir = $p' "$STATE/agents/be.json" >"$TMPDIR/r" && cat "$TMPDIR/r" >"$STATE/agents/be.json"
purge
check "a lane that is gone and recorded through a symlink: git's entry for it goes too" 'all_gone && ! git -C "$PROJECT" worktree list | grep -qF "$BE"'

echo "== work that only a stopped rebase or merge holds"
new_team stopped
stop_team
echo mine >>"$BE/file.txt"; git -C "$BE" commit -qam "be: one"; echo aside >>"$BE/file.txt"
git -C "$BE" rebase -q --autostash -x false HEAD~1 >/dev/null 2>&1
check "setup: git status shows nothing, and the change is put aside" '[ -z "$(git -C "$BE" status --porcelain)" ] && [ -f "$(git -C "$BE" rev-parse --absolute-git-dir)/rebase-merge/autostash" ]'
purge
refused "a rebase of the lane that stopped half way" "be: .*stopped.*rebase-merge" keep
ENTRY="$(git -C "$BE" rev-parse --absolute-git-dir)"
/bin/mv "$BE" "$WORK/be.away"
purge
check "the same when the folder of the lane is gone" '[ "$RC" -eq 1 ] && [ "$BEFORE" = "$AFTER" ] && lock_free && [ -d "$ENTRY/rebase-merge" ] && printf "%s" "$OUT" | grep -qF "$ENTRY/rebase-merge"'
/bin/mv "$WORK/be.away" "$BE"
git -C "$BE" rebase --abort >/dev/null 2>&1; git -C "$BE" checkout -q -- .
for left in rebase-apply MERGE_AUTOSTASH; do
  /bin/mkdir "$ENTRY/$left"
  purge
  refused "$left in the git folder of the lane" "be: .*stopped.*$left" keep
  /bin/rm -rf "$ENTRY/$left"
done
purge
check "and with none of them the team goes" all_gone

echo "== the mark of a deleted folder is set only when git deleted it"
new_team mark
stop_team
OUT="$(PATH="$WORK/shim:$PATH" GIT_BIN="$WORK/shim/git" teamctl destroy --team "$T" --purge --force 2>&1 </dev/null)"; RC=$?
check "git did not delete the lane: no mark on its record" '[ "$RC" -eq 65 ] && [ -d "$BE" ] && [ -z "$(jq -r ".folder_deleted // empty" "$STATE/agents/be.json")" ]'
/bin/rm -rf "$BE"; git -C "$PROJECT" worktree prune
purge
check "so a folder that went by hand later is not taken for one that held nothing" \
  '[ "$RC" -eq 1 ] && [ "$BEFORE" = "$AFTER" ] && printf "%s" "$OUT" | grep -q "be: .*nobody can say what it held"'
new_team again
git -C "$BE" commit -q --allow-empty -m "be: kept on its branch"
teamctl destroy --team "$T" --worktrees --yes >/dev/null 2>&1
MARK="$(jq -r .folder_deleted "$STATE/agents/be.json")"; export MARK
git -C "$PROJECT" worktree add -q "$BE" "$BE_BR" 2>/dev/null
teamctl start fable --team "$T" --no-attach --skip-beads >/dev/null 2>&1
OUT="$(teamctl restart be --team "$T" 2>&1 </dev/null)"; RC=$?
check "a worker that runs in its folder again loses the mark" '[ "$MARK" = 1 ] && [ "$RC" -eq 0 ] && [ -z "$(jq -r ".folder_deleted // empty" "$STATE/agents/be.json")" ]'
teamctl destroy --team "$T" --yes >/dev/null 2>&1

echo "== a lane that git deletes only in part"
new_team partial
stop_team
/bin/mkdir -p "$BE/closed"; echo x >"$BE/closed/x"; /bin/chmod a-w "$BE/closed"
OUT="$(teamctl destroy --team "$T" --purge --force 2>&1 </dev/null)"; RC=$?
check "it stops, and says that the lane is partly deleted" \
  '[ "$RC" -eq 65 ] && [ -f "$BE/closed/x" ] && [ -f "$STATE/agents/be.json" ] && lock_free && printf "%s" "$OUT" | grep -q "partly deleted"'
purge
check "the next run changes nothing and names the way out" \
  '[ "$RC" -eq 1 ] && [ "$BEFORE" = "$AFTER" ] && lock_free && printf "%s" "$OUT" | grep -qF "chmod -R u+w \"$BE\"" && printf "%s" "$OUT" | grep -qF "rm -rf \"$BE\""'
/bin/chmod -R u+w "$BE"; /bin/rm -rf "$BE"
purge
check "and after it the team goes" all_gone

echo
echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
