#!/bin/bash
# Builds the site and publishes it to the gh-pages branch, which GitHub Pages serves.
# Run from a clean checkout of main:  site/deploy/publish.sh
# Each publish replaces the generated branch if its remote revision has not changed.
set -euo pipefail
set +x

SITE_DIR="$(cd "$(dirname "$0")/.." && pwd)"
node "$SITE_DIR/deploy/check-screenshots.mjs"
node "$SITE_DIR/deploy/sync-released-version.mjs" --check
REPO_DIR="$(cd "$SITE_DIR/.." && pwd)"
REMOTE_URL="$(git -C "$REPO_DIR" remote get-url origin)"
SOURCE_SHA="$(git -C "$REPO_DIR" rev-parse --short HEAD)"
PAGES_REF=refs/heads/gh-pages
PUBLISH_NAME='Ammar Farooqi'
PUBLISH_EMAIL=18566821+ammarfarooqi@users.noreply.github.com

publish_git() (
  # Pass checkout helpers through Git's process config without exposing their values in arguments.
  first_index="${GIT_CONFIG_COUNT:-0}"
  index="$first_index"
  while IFS= read -r -d '' helper; do
    if [ "$index" = "$first_index" ]; then
      export "GIT_CONFIG_KEY_$index=credential.helper" "GIT_CONFIG_VALUE_$index="
      index=$((index + 1))
    fi
    export "GIT_CONFIG_KEY_$index=credential.helper" "GIT_CONFIG_VALUE_$index=$helper"
    index=$((index + 1))
  done < <(git -C "$REPO_DIR" config --local --null --get-all credential.helper)
  export GIT_CONFIG_COUNT="$index"
  git "$@"
)

if [ -n "$(git -C "$REPO_DIR" status --porcelain -- site docs config/wolfmux)" ]; then
  echo "publish: uncommitted changes under site/, docs/ or config/wolfmux; commit them first" >&2
  exit 1
fi

if ! REMOTE_HEAD="$(publish_git ls-remote --refs "$REMOTE_URL" "$PAGES_REF" 2>/dev/null)"; then
  echo 'publish: could not read gh-pages from origin. Check the configured credential helper and repository access.' >&2
  exit 1
fi
EXPECTED_SHA="${REMOTE_HEAD%%$'\t'*}"

bash "$SITE_DIR/deploy/build-release.sh"
node "$SITE_DIR/deploy/check-publish-content.mjs"

cd "$SITE_DIR/dist"
trap 'rm -rf -- "$SITE_DIR/dist/.git"' EXIT
rm -rf .git
git init -q -b gh-pages
git add -A
GIT_AUTHOR_NAME="$PUBLISH_NAME" GIT_AUTHOR_EMAIL="$PUBLISH_EMAIL" \
  GIT_COMMITTER_NAME="$PUBLISH_NAME" GIT_COMMITTER_EMAIL="$PUBLISH_EMAIL" \
  git commit -q -m "site: built from $SOURCE_SHA"
if ! publish_git push -q --force-with-lease="$PAGES_REF:$EXPECTED_SHA" "$REMOTE_URL" "$PAGES_REF:$PAGES_REF" >/dev/null 2>&1; then
  echo 'publish: could not push gh-pages with the expected remote revision. Check whether the branch changed or access was denied.' >&2
  exit 1
fi
echo "publish: gh-pages now holds the site built from $SOURCE_SHA"
