#!/usr/bin/env bash
# Report whether session capture is healthy: queue depth, the oldest queued session, held
# sessions with their reasons, the last successful flush, and whether a runner is waiting.
#
# Usage: capture-doctor.sh [--check]
#
# Reports only; it never repairs, so `--check` and no flag do the same thing — the flag exists
# for the same convention every vault script follows. Status lines use the fixed-width column
# (`OK`, `PENDING`, `STALE`, `STUCK`, `MISSING`), each problem line ending in its remedy. Exits
# non-zero when capture has a problem a human needs to act on.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source-path=SCRIPTDIR source=./common.sh
. "$SCRIPT_DIR/common.sh"

case "${1:-}" in
  "" | --check) ;;
  -h | --help)
    sed -n '2,10p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 0
    ;;
  *)
    printf 'usage: %s [--check]\n' "$(basename "$0")" >&2
    exit 2
    ;;
esac

set +e
memvault_run capture --status
status=$?
set -e

case "$status" in
  0) exit 0 ;;
  127)
    printf '%-8s %s\n' "MISSING" "\`memvault\` not found — install it with \`uv tool install \"memvault-cli[semantic]\"\` or set MEMVAULT_BIN"
    exit 1
    ;;
  *) exit "$status" ;;
esac
