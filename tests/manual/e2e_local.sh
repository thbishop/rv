#!/usr/bin/env bash
# Prepare a tiny local git repo and run headless rv E2E.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
FIXDIR="/tmp/rv-e2e-local-$$"

cleanup() {
  rm -rf "$FIXDIR"
}
trap cleanup EXIT

mkdir -p "$FIXDIR"
git -C "$FIXDIR" init -q
git -C "$FIXDIR" config user.email "rv-e2e@example.com"
git -C "$FIXDIR" config user.name "rv e2e"
printf 'line one\nline two\n' >"$FIXDIR/changed.txt"
git -C "$FIXDIR" add changed.txt
git -C "$FIXDIR" commit -q -m first
printf 'line one\nline two changed\nline three\n' >"$FIXDIR/changed.txt"
git -C "$FIXDIR" add changed.txt
git -C "$FIXDIR" commit -q -m second

# Lua test also creates its own fixture; shell fixture validates git layout for humans.
echo "shell fixture: $FIXDIR"
git -C "$FIXDIR" log --oneline

nvim --headless -u NONE \
  -c "set rtp+=${ROOT}" \
  -l "${ROOT}/tests/manual/test_e2e_local.lua"
