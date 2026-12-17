#!/bin/sh
cd "$(dirname "$0")" || exit 1
[ "$(./greet Ada)" = "Hello, Ada!" ] || { echo "FAIL: plain greeting"; exit 1; }
[ "$(./greet --shout Ada)" = "HELLO, ADA!" ] || { echo "FAIL: --shout"; exit 1; }
echo "ok: 2 tests"
