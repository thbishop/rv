#!/usr/bin/env bash
# Run headless GitHub PR E2E against tiny public PRs (octocat/Hello-World).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

if ! command -v gh >/dev/null 2>&1; then
  echo "gh CLI required" >&2
  exit 1
fi
if ! command -v nvim >/dev/null 2>&1; then
  echo "nvim required" >&2
  exit 1
fi

echo "gh: $(gh api user --jq .login 2>/dev/null || echo '(unauthenticated?)')"
echo "nvim: $(nvim --version | head -1)"
echo "root: $ROOT"

echo "== :Rv smoke =="
# -u NONE skips plugin/*.lua; either use NORC + --cmd rtp, or NONE + runtime.
nvim --headless -u NORC --cmd "set rtp+=${ROOT}" -c "Rv targets" -c "qa!"
nvim --headless -u NONE \
  -c "set rtp+=${ROOT}" \
  -c "runtime! plugin/rv.lua" \
  -c "Rv targets" \
  -c "qa!"

echo "== github e2e =="
nvim --headless -u NONE \
  -c "set rtp+=${ROOT}" \
  -l "${ROOT}/tests/manual/test_e2e_github.lua"
