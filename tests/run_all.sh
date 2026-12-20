#!/usr/bin/env bash
# Every check GitHub runs on a pull request, for running them yourself first: bash tests/run_all.sh
set -e
cd "$(dirname "$0")/.."
echo "== addon: every Lua file compiles"
for f in PatternBroker/*.lua; do luac5.1 -p "$f"; done
echo "== addon: loads and works outside the game"
lua5.1 tests/lua/test_addon.lua
echo "== Python: compiles"
python3 -m py_compile companion/pattern_broker_companion.py cloud/cloud_update.py
echo "== engine, cloud and companion tests"
python3 -m pytest -q tests
echo "== phone app: the page's script parses"
sed -n '/<script>/,/<\/script>/p' site/index.html | sed '1d;$d' > /tmp/pattern-broker-app.js
node --check /tmp/pattern-broker-app.js
echo "== phone app: every tab in a browser"
node tests/app/smoke.js
echo "All checks passed."
