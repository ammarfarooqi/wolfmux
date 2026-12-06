#!/bin/bash
# Builds the site and publishes it to the gh-pages branch, which GitHub Pages serves.
# Run from a clean checkout of main:  site/deploy/publish.sh
# The branch holds only generated files, so each publish replaces it (one commit, force-pushed).
set -euo pipefail

SITE_DIR="$(cd "$(dirname "$0")/.." && pwd)"
REPO_DIR="$(cd "$SITE_DIR/.." && pwd)"
REMOTE_URL="$(git -C "$REPO_DIR" remote get-url origin)"
SOURCE_SHA="$(git -C "$REPO_DIR" rev-parse --short HEAD)"

if [ -n "$(git -C "$REPO_DIR" status --porcelain -- site docs config/wolfmux)" ]; then
  echo "publish: uncommitted changes under site/, docs/ or config/wolfmux; commit them first" >&2
  exit 1
fi

cd "$SITE_DIR"
npm ci --no-audit --no-fund
npm test
npm run build

cd "$SITE_DIR/dist"
rm -rf .git
git init -q -b gh-pages
git add -A
git -c user.name="$(git -C "$REPO_DIR" config user.name)" \
    -c user.email="$(git -C "$REPO_DIR" config user.email)" \
    commit -q -m "site: built from $SOURCE_SHA"
git push -q --force "$REMOTE_URL" gh-pages
rm -rf .git
echo "publish: gh-pages now holds the site built from $SOURCE_SHA"
