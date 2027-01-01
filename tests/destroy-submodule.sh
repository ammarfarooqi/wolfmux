#!/bin/bash
# destroy-submodule.sh — files in the folder of a submodule that is not checked out. `git worktree add` leaves that folder empty,
# and git status says nothing about what is put there. destroy --purge, remove, the sweep of finished lanes and
# destroy --worktrees count such files as unsaved work and name them.
. "$(dirname "$0")/destroy-team.inc"

# repositories to put inside a lane
git init -q -b main "$WORK/seed"; echo lib >"$WORK/seed/lib.c"; echo '*.o' >"$WORK/seed/.gitignore"
git -C "$WORK/seed" add -A; git -C "$WORK/seed" commit -qm lib
git clone -q --bare "$WORK/seed" "$WORK/remote.git"
# clone_in <folder>: a clone whose remote is a network address. Nothing ever connects to it.
clone_in() { /bin/rm -rf "$1"; /bin/mkdir -p "$(dirname "$1")"; git clone -q "$WORK/remote.git" "$1" 2>/dev/null && git -C "$1" remote set-url origin https://example.invalid/r.git; }
# work_in <folder>: a clone with a commit that was never pushed and a new file
work_in() { clone_in "$1" && git -C "$1" commit -q --allow-empty -m mine && echo new >"$1/new.c"; }
work_there() { [ -f "$1/new.c" ] && [ "$(git -C "$1" log -1 --format=%s)" = mine ]; }
run() { OUT="$(teamctl "$@" --team "$T" 2>&1 </dev/null)"; RC=$?; }
says() { printf '%s' "$OUT" | grep -q -- "$1"; }
# lib <shell code>: with the libraries of teamctl and this team
lib() {
  (cd "$PROJECT" && WOLFMUX_TEAM="$T" bash -c 'set -euo pipefail
    for m in provider-env common registry tmuxctl worktree disk reclaim destroy-plan beads policy approvals agents views dashboard doctor brand notify layout guard store; do . "$WOLFMUX_HOME/lib/$m.sh"; done
    load_project; eval "$1"' _ "$1")
}

git config --file "$GIT_CONFIG_GLOBAL" protocol.file.allow always
git submodule --quiet add "$WORK/seed" vendor/lib
git submodule --quiet add "$WORK/seed" dist # a name that is build output elsewhere
# ext has a submodule mid, and that one has a submodule inner
git clone -q "$WORK/seed" "$WORK/mid" && git -C "$WORK/mid" submodule --quiet add "$WORK/seed" inner && git -C "$WORK/mid" commit -qm inner
git clone -q "$WORK/seed" "$WORK/ext" && git -C "$WORK/ext" submodule --quiet add "$WORK/mid" mid && git -C "$WORK/ext" commit -qm mid
git submodule --quiet add "$WORK/ext" ext
git commit -qm "three submodules"
new_team sub
teamctl policy auto-reclaim off --team "$T" >/dev/null 2>&1
stop_team
ODD=$'odd\nname.txt'
fill() { /bin/mkdir -p "$BE/vendor/lib/deep"; echo note >"$BE/vendor/lib/notes.txt"; echo KEY=1 >"$BE/vendor/lib/.env"; echo d >"$BE/vendor/lib/deep/$ODD"; }
there() { [ -f "$BE/vendor/lib/notes.txt" ] && [ -f "$BE/vendor/lib/.env" ] && [ -f "$BE/vendor/lib/deep/$ODD" ]; }
named() { says 'vendor/lib/notes.txt' && says 'vendor/lib/.env' && says 'vendor/lib/deep/odd?name.txt'; }
# <role's changed files as the look of destroy --purge counts them> and the digest of the lane
look() { lib 'SESSION="$(session_name_for_project)"; destroy_look >/dev/null 2>&1 || true; echo "$(destroy_lane_get be 3) $(destroy_lane_get be 8)"' 2>/dev/null; }
count() { OUT="$(lib 'disk_work_dirty_count "$(reg_field be workdir)"' 2>&1)"; }
sweep() { OUT="$(lib 'reclaim_local be && echo may-go || echo "stays: $RECLAIM_WHY"' 2>&1)"; }
worktrees() { OUT="$(lib 'wt_remove_if_clean be "$(reg_field be workdir)" && echo gone || echo "kept: $WT_KEPT_WHY"' 2>&1)"; }

echo "== an empty folder holds nothing"
check "the folder is there, empty, and git status is silent" '[ -d "$BE/vendor/lib" ] && [ -z "$(ls -A "$BE/vendor/lib")" ] && [ -z "$(git -C "$BE" status --porcelain)" ]'
EMPTY="$(look)"
check "the look: nothing unsaved" '[ "${EMPTY%% *}" = 0 ]'
count; check "remove: nothing unsaved" '[ "$OUT" = 0 ]'
sweep; check "the sweep: nothing unsaved" '! says "dirty"'

echo "== files in it"
fill
check "git status is silent about them" '[ -z "$(git -C "$BE" status --porcelain --ignored)" ]'
FULL="$(look)"
check "the look counts each" '[ "${FULL%% *}" = 3 ]'
echo other >>"$BE/vendor/lib/notes.txt"
check "one that changed makes another look" '[ "${FULL#* }" != "${EMPTY#* }" ] && [ "$(look)" != "$FULL" ]'
run remove be; check "remove without --force keeps them" '[ "$RC" -ne 0 ] && there && [ -f "$STATE/agents/be.json" ]'
check "remove counts and names each" 'named && says "3 uncommitted files"'
sweep; check "the sweep of finished lanes keeps them and names each" 'says "stays: dirty: 3 uncommitted files" && named'
worktrees; check "destroy --worktrees keeps them and names each" 'says "kept: " && named && there'

echo "== what is in it beside plain files"
/bin/rm -rf "$BE/vendor/lib/"* "$BE/vendor/lib/.env"
clone_in "$BE/vendor/lib/clone"; work_in "$BE/vendor/lib/clone"
run destroy --purge --force; check "destroy --purge refuses a clone with work in it" '[ "$RC" -ne 0 ] && says "vendor/lib/clone" && work_there "$BE/vendor/lib/clone"'
run remove be; check "remove keeps the clone and names it" '[ "$RC" -ne 0 ] && says "vendor/lib/clone" && work_there "$BE/vendor/lib/clone"'
sweep; check "the sweep keeps it and names it" 'says "stays: dirty: .*vendor/lib/clone"'
worktrees; check "destroy --worktrees keeps it and names it" 'says "kept: .*vendor/lib/clone" && work_there "$BE/vendor/lib/clone"'
/bin/rm -rf "$BE/vendor/lib/clone"
/bin/mkdir "$BE/vendor/lib/.git"; echo x >"$BE/vendor/lib/f"
count; check "a .git that is no repository hides nothing" '[ "$OUT" != 0 ]'
/bin/rm -rf "$BE/vendor/lib/.git" "$BE/vendor/lib/f"
/bin/mkdir "$BE/vendor/lib/shut"; echo x >"$BE/vendor/lib/shut/f"; /bin/chmod 000 "$BE/vendor/lib/shut"
run destroy --purge --force; check "a folder in it that cannot be read is refused" '[ "$RC" -ne 0 ] && says shut && nothing_gone'
run remove be; check "remove keeps that one too" '[ "$RC" -ne 0 ] && says shut && [ -d "$BE/vendor/lib/shut" ]'
sweep; check "the sweep too" 'says "stays: .*shut"'
worktrees; check "destroy --worktrees too" 'says "kept: .*shut"'
/bin/chmod 755 "$BE/vendor/lib/shut"; /bin/rm -rf "$BE/vendor/lib/shut"
ln -s "$WORK/seed" "$BE/vendor/lib/link"; count; check "a link in it is one thing, and is not followed" '[ "$OUT" = 1 ]'; /bin/rm "$BE/vendor/lib/link"

echo "== a locale that this machine does not have"
export LC_ALL=xx_XX.none
OUT="$(lib '_destroy_silent "$(reg_field be workdir)" names 2>&1' 2>/dev/null)"; check "a warning of perl is no file" '[ -z "$OUT" ]'
count; check "remove: nothing unsaved" '[ "$(printf "%s" "$OUT" | tail -n 1)" = 0 ]'
sweep; check "the sweep: nothing unsaved" '! says "dirty"'
unset LC_ALL

echo "== a submodule inside a submodule"
keeps() { # <file>: in a folder inside ext that is not checked out
  echo note >"$BE/$1"
  check "git status is silent about $1" '[ -z "$(git -C "$BE" status --porcelain)" ]'
  sweep; check "the sweep keeps $1 and names it" "says 'stays: .*$1'"
  worktrees; check "destroy --worktrees keeps $1 and names it" "says 'kept: .*$1' && [ -f '$BE/$1' ]"
  run destroy --purge --force; check "destroy --purge refuses $1" "[ \"\$RC\" -ne 0 ] && says ext && [ -f '$BE/$1' ]"
  run remove be; check "remove keeps $1 and names it" "[ \"\$RC\" -ne 0 ] && says '$1' && [ -f '$BE/$1' ]"
  /bin/rm -f "$BE/$1"
}
git -C "$BE" submodule --quiet update --init ext
count; check "ext checked out and clean holds nothing" '[ "$OUT" = 0 ] && [ -d "$BE/ext/mid" ] && [ ! -e "$BE/ext/mid/.git" ]'
keeps ext/mid/f.txt
git -C "$BE/ext" submodule --quiet update --init mid
count; check "mid checked out too and clean holds nothing" '[ "$OUT" = 0 ] && [ -e "$BE/ext/mid/.git" ] && [ -d "$BE/ext/mid/inner" ]'
keeps ext/mid/inner/f.txt
git -C "$BE" submodule --quiet deinit -f ext; /bin/rm -rf "$(git -C "$BE" rev-parse --absolute-git-dir)/modules"

echo "== destroy --worktrees, the command"
fill
run destroy --worktrees --yes; check "it keeps the lane and names each" 'there && named && says "KEPT"'

echo "== destroy --purge"
run remove fe --force --yes # only be is left, so nothing else can stop the purge
ask; check "without --force it is stopped" '[ "$RC" -ne 0 ] && there && [ -f "$STATE/agents/be.json" ]'
check "and names each file" 'named && says "3 uncommitted files"'
run destroy --purge --force --yes; check "--force says what goes, and takes it" '[ "$RC" -eq 0 ] && named && [ ! -e "$BE" ]'

printf '\n%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
