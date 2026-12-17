#!/bin/bash
# leakcheck.sh FILE...  fails (exit 1) when any file holds a name or path that must not show.
# Text files are grepped. Binary files (mp4, gif) are grepped through `strings` for metadata.
set -u
pat='/Users/[^d]|@[a-z0-9-]+\.(com|ai|io)'
bad=0
for f in "$@"; do
  if file "$f" | grep -qiE 'text|json'; then hits="$(grep -inE "$pat" "$f" | head -5)"
  else hits="$(strings "$f" | grep -iE "$pat" | head -5)"; fi
  if [ -n "$hits" ]; then echo "LEAK in $f:"; echo "$hits"; bad=1; else echo "clean: $f"; fi
done
exit $bad
