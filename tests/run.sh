#!/usr/bin/env bash
# Run every hook-script test file and report once.
#
# Nothing here needs the engine, a config, or a vault: each file builds its world in a temporary
# directory and points the scripts at a stub. `bash tests/run.sh` is safe on any machine.

set -u

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
failed=0

for file in "$HERE"/test-*.sh; do
  printf '%s\n' "$(basename "$file")"
  bash "$file" || failed=1
  printf '\n'
done

if [ "$failed" -ne 0 ]; then
  printf 'FAILED\n' >&2
  exit 1
fi
printf 'all green\n'
