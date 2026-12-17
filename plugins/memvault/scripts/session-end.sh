#!/usr/bin/env bash
# SessionEnd hook: clear this session's active marker and ask for an ingest a few quiet minutes
# from now.
#
# It asks rather than runs. An ingest at the end of every session would fire while three other
# sessions are still going, and would pay a classification pass for a session that produced one
# drop. `--enqueue` touches a queue marker and makes sure a single detached runner is waiting;
# the runner ingests once the last session has been closed for the debounce window. The nightly
# scheduled pass stays as the safety net for the case where the runner did not survive.
#
# This hook produces no output for the session — it has already ended. Failures are stderr
# lines, and the exit status is always 0: a memory pass is never worth failing a session's
# teardown over, and the queue marker means an unserviced request is picked up later rather
# than lost.

set -u

# Inside session capture's own summarising `claude` process: nothing to clear, nothing to queue.
[ -z "${MEMVAULT_CAPTURE_CHILD:-}" ] || exit 0

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source-path=SCRIPTDIR source=./common.sh
. "$SCRIPT_DIR/common.sh"

payload="$(cat 2>/dev/null || true)"
session_id="$(memvault_json_field "$payload" session_id)"
[ -n "$session_id" ] || session_id="unknown"

vault_dir="$(memvault_vault_dir)"
if [ -z "$vault_dir" ]; then
  memvault_warn_unconfigured
  exit 0
fi

# One call does both halves: `--session` clears the marker this session's SessionStart wrote, so
# the runner stops waiting on a session that has ended, and `--enqueue` records that an ingest
# is owed. Splitting them would leave a window where the marker is gone and nothing is queued.
memvault_run ingest --enqueue --session "$session_id" >/dev/null 2>&1
case "$?" in
  0) ;;
  127)
    memvault_warn "\`memvault\` is not on PATH for hooks, so nothing was queued. Install it with" \
      "\`uv tool install \"memvault-cli[semantic]\"\`, or set MEMVAULT_BIN to its full path."
    ;;
  *)
    memvault_warn "\`memvault ingest --enqueue\` failed — this session's material stays in the" \
      "inbox until the next pass. Run \`memvault ingest\` by hand to see why."
    ;;
esac

exit 0
