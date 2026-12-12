#!/usr/bin/env bash
# Runs every Rex suite: each *.test.sh here (throwaway Rex servers), then the bun
# tests here, if any. Exits non-zero if any suite failed.
# Run: bash ~/.config/rex/tests/run.sh   (ONLY=t03 reaches every shell suite)
set -uo pipefail
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
shopt -s nullglob
failed=()

for suite in "$DIR"/*.test.sh; do
  printf '== %s\n' "${suite##*/}"
  bash "$suite" || failed+=("${suite##*/}")
  echo
done

ts=("$DIR"/*.test.ts)
if ((${#ts[@]})); then
  printf '== bun test\n'
  # From the repo root, where the bun suites' own commands run.
  (cd "$DIR/../.." && bun test "${ts[@]}") || failed+=("bun test")
  echo
fi

if ((${#failed[@]})); then
  printf 'failed: %s\n' "${failed[*]}"
  exit 1
fi
echo "all suites passed"
