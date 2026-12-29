#!/bin/bash
set -euo pipefail

SITE_DIR="$(cd "$(dirname "$0")/.." && pwd)"
REPO_DIR="$(cd "$SITE_DIR/.." && pwd)"
TAG="v$(cat "$SITE_DIR/RELEASED_VERSION")"
REF="refs/tags/$TAG"

if ! git -C "$REPO_DIR" rev-parse --verify --quiet "$REF^{commit}" >/dev/null; then
  printf 'Release tag %s is missing or unreadable. Fetch it with git fetch origin tag %s.\n' "$TAG" "$TAG" >&2
  exit 1
fi

mkdir -p "$SITE_DIR/.preview"
DOCS_DIR="$(mktemp -d "$SITE_DIR/.preview/release-docs.XXXXXX")"
trap 'rm -rf "$DOCS_DIR"' EXIT
if ! git -C "$REPO_DIR" archive "$REF" -- docs config/wolfmux/README.md config/wolfmux/TEAM_PROTOCOL.md |
  tar -xf - -C "$DOCS_DIR"; then
  printf 'Could not extract the documentation from release tag %s.\n' "$TAG" >&2
  exit 1
fi

cd "$SITE_DIR"
export WOLFMUX_RELEASE_DOCS_DIR="$DOCS_DIR"
npm ci --no-audit --no-fund
npm test
npm run build
