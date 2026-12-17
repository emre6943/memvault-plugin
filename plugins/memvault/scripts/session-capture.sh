#!/usr/bin/env bash
# SessionEnd and Stop hook: queue this session for a session note.
#
# It queues rather than summarises. `memvault capture --enqueue` writes one small file naming the
# session and its transcript, and makes sure a single detached runner is waiting; the runner
# summarises queued sessions with one model call each once things go quiet, writes the notes into
# the vault the session's project routes to, commits and pushes. The hook itself returns in a
# fraction of a second.
#
# Registered on Stop as well as SessionEnd because SessionEnd never fires for a session that
# crashed or whose terminal was killed. A Stop enqueue is cheap and idempotent — it refreshes the
# same queue entry every turn — and the engine waits for a quiet window before summarising a
# session that has not ended, so a live session is not summarised turn by turn.
#
# The payload is passed through untouched on stdin: the engine reads `session_id`,
# `transcript_path`, `cwd` and `hook_event_name` from it.
#
# Two exits that are not failures. Inside the summariser's own `claude` process
# (MEMVAULT_CAPTURE_CHILD is set) the hook does nothing, so capture never captures itself. And an
# unconfigured plugin warns and exits, like every other hook here. The exit status is always 0.

set -u

[ -z "${MEMVAULT_CAPTURE_CHILD:-}" ] || exit 0

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source-path=SCRIPTDIR source=./common.sh
. "$SCRIPT_DIR/common.sh"

payload="$(cat 2>/dev/null || true)"

if [ -z "$(memvault_vault_dir)" ]; then
  memvault_warn_unconfigured
  exit 0
fi

printf '%s' "$payload" | memvault_run capture --enqueue >/dev/null 2>&1
case "$?" in
  0) ;;
  127)
    memvault_warn "\`memvault\` is not on PATH for hooks, so this session was not queued for a" \
      "session note. Install it with \`uv tool install \"memvault-cli[semantic]\"\`, or set" \
      "MEMVAULT_BIN to its full path."
    ;;
  *)
    memvault_warn "\`memvault capture --enqueue\` failed — this session gets no session note" \
      "unless it is captured by hand: \`memvault capture --transcript <path>\`."
    ;;
esac

exit 0
