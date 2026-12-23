#!/usr/bin/env bash
# SessionStart hook: announce the session, route this project's auto-memory, and hand the
# session a short brief about the vault.
#
# Reads the hook payload on stdin, writes one `hookSpecificOutput` JSON object on stdout, and
# says everything else on stderr. Always exits 0 — a memory plugin that can stop a session from
# starting is worse than one that occasionally says nothing.
#
# The brief is pointers, not content: how many drops are waiting, what the last reflection
# concluded, which reminders are due, where this project's memory lives. Anything worth reading
# in full is reached with `/recall`, which is what the vault is indexed for. The hook output cap
# is 10k characters and this stays far under it by construction.
#
# The active-session marker written here is half of a pair. Idle-triggered ingestion waits for
# quiet, and SessionEnd alone cannot tell "the last session ended" from "one of three ended", so
# a run would fire into a live session. SessionStart marks, SessionEnd clears, and the runner
# waits for the marker directory to empty.

set -u

# Inside session capture's own summarising `claude` process: no brief, no session marker. That
# process is a one-shot child of the engine, and announcing it would hold up the very pass that
# spawned it.
[ -z "${MEMVAULT_CAPTURE_CHILD:-}" ] || exit 0

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source-path=SCRIPTDIR source=./common.sh
. "$SCRIPT_DIR/common.sh"

#: How much of the brief may reach the session. The documented hook cap is 10k characters; the
#: brief is a page at most, and this is a guard against a pathological vault, not a budget.
BRIEF_MAX_CHARS=9000

#: How many due reminders the brief carries, and how much of each line. Enough to recognise the
#: reminder, never enough to be the reminder.
REMINDER_LIMIT=5
REMINDER_CHARS=140

payload="$(cat 2>/dev/null || true)"
session_id="$(memvault_json_field "$payload" session_id)"
cwd="$(memvault_json_field "$payload" cwd)"
[ -n "$cwd" ] || cwd="$PWD"
[ -n "$session_id" ] || session_id="unknown"

vault_dir="$(memvault_vault_dir)"
if [ -z "$vault_dir" ]; then
  memvault_warn_unconfigured
  exit 0
fi
if [ ! -d "$vault_dir" ]; then
  memvault_warn "vault directory $vault_dir does not exist — nothing to brief from." \
    "Create it with \`memvault init $vault_dir\`, or point vault_dir at the right place."
  exit 0
fi

# ---------------------------------------------------------------------------------------
# Announce the session to the engine
# ---------------------------------------------------------------------------------------

# The same call also re-spawns a debounce runner when one is owed: a lid closed mid-wait kills
# the runner and leaves the request behind, and the next session starting is the earliest
# anything is in a position to notice.
memvault_run ingest --session-start "$session_id" >/dev/null 2>&1
case "$?" in
  0) ;;
  127)
    memvault_warn "\`memvault\` is not on PATH for hooks. Install it with" \
      "\`uv tool install \"memvault-cli[semantic]\"\`, or set MEMVAULT_BIN to its full path."
    ;;
  *)
    memvault_warn "\`memvault ingest --session-start\` failed; ingestion falls back to its" \
      "scheduled run. Run it by hand to see why."
    ;;
esac

# ---------------------------------------------------------------------------------------
# Route auto-memory, then check that routing actually took
# ---------------------------------------------------------------------------------------

memory_dir=""
[ -x "$SCRIPT_DIR/ensure-automemory.sh" ] && memory_dir="$("$SCRIPT_DIR/ensure-automemory.sh" "$cwd")"

# The per-project `autoMemoryDirectory` behaviour is pinned to what the shipped binary does,
# with no stability contract behind it, so it is checked rather than trusted: once routing has
# been in place for a session, anything still landing in the harness's own directory means the
# key stopped being honoured — and a memory plugin quietly writing memories somewhere else is
# the failure worth shouting about.
check_divergence() {
  local settings="$cwd/.claude/settings.local.json" record fallback
  record="$(memvault_automemory_record "$settings")"
  [ -f "$record" ] || return 0
  fallback="$(memvault_default_memory_dir "$cwd")"
  [ -d "$fallback" ] || return 0
  if find "$fallback" -type f -newer "$record" -print -quit 2>/dev/null | grep -q .; then
    memvault_warn "auto-memory is still being written under $fallback even though $settings" \
      "routes it to $memory_dir. Check whether this Claude Code version still honours the key," \
      "and move those files into the vault before the two copies diverge."
  fi
}
check_divergence

# ---------------------------------------------------------------------------------------
# The brief
# ---------------------------------------------------------------------------------------

# The backticks in these lines are Markdown for the reader of the brief, not command
# substitution — every string here is single-quoted on purpose.
# shellcheck disable=SC2016
inbox_line() {
  local inbox="$vault_dir/inbox" drops held
  if [ ! -d "$inbox" ]; then
    printf -- '- inbox: missing at %s — run `memvault doctor`\n' "$inbox"
    return 0
  fi
  drops="$(find "$inbox" -type f ! -path '*/.*' ! -name '*.needs-review' 2>/dev/null | wc -l | tr -d ' ')"
  held="$(find "$inbox" -type f ! -path '*/.*' -name '*.needs-review' 2>/dev/null | wc -l | tr -d ' ')"
  if [ "$drops" = "0" ] && [ "$held" = "0" ]; then
    printf -- '- inbox: empty, which is the healthy state\n'
    return 0
  fi
  printf -- '- inbox: %s drop(s) waiting to be filed' "$drops"
  [ "$held" = "0" ] || printf -- ', %s held for review (read the .needs-review marker beside each)' "$held"
  printf -- '\n'
}

reflection_line() {
  local dir="$vault_dir/reflections" latest headline
  [ -d "$dir" ] || return 0
  latest="$(find "$dir" -type f -name '*.md' 2>/dev/null | sort | tail -1)"
  [ -n "$latest" ] || return 0
  headline="$(grep -m1 '^# ' "$latest" 2>/dev/null | sed 's/^#[[:space:]]*//')"
  printf -- '- last reflection: %s' "${latest#"$vault_dir"/}"
  [ -z "$headline" ] || printf -- ' — %s' "$headline"
  printf -- '\n'
}

reminder_lines() {
  local file="$vault_dir/reminders.md" today
  [ -f "$file" ] || return 0
  today="$(date +%Y-%m-%d)"
  awk -v today="$today" -v limit="$REMINDER_LIMIT" -v width="$REMINDER_CHARS" '
    shown >= limit { exit }
    match($0, /due:[[:space:]]*[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/) {
      due = substr($0, RSTART, RLENGTH)
      sub(/due:[[:space:]]*/, "", due)
      if (due > today) next
      line = $0
      gsub(/\*\*/, "", line)
      # The date is already its own column, so the bullet, the `due:` label and whatever
      # separator follows it come off in one pattern. One pattern rather than a character walk:
      # the separator in a hand-written reminder is as often an em dash as a hyphen, and
      # stepping through a multi-byte character one byte at a time makes awk give up entirely.
      sub(/^[^A-Za-z0-9]*due:[[:space:]]*[0-9-]+[^A-Za-z0-9]*/, "", line)
      if (length(line) > width) line = substr(line, 1, width - 3) "..."
      printf "- due %s: %s\n", due, line
      shown++
    }
  ' "$file"
}

# Recent session notes for this project, from `memvault context`. The engine routes the working
# directory through the vault allowlists and prints nothing for a project no vault claims, and it
# caps the block itself (`--budget`), so this only relays it.
CONTEXT_BUDGET_TOKENS=700
session_context="$(memvault_run context --cwd "$cwd" --budget "$CONTEXT_BUDGET_TOKENS" 2>/dev/null || true)"

# What the engine wants a starting session to know about capture, at most two lines: a problem a
# person must act on, and that this project gets no session notes. Silence when all is well. The
# same call asks for a sync, so notes written elsewhere arrive while the session is young.
capture_lines() {
  local report
  report="$(memvault_run capture --session-start --cwd "$cwd" 2>/dev/null)" || return 0
  [ -z "$report" ] || printf '%s\n' "$report" | sed 's/^/- /'
}

# shellcheck disable=SC2016
build_brief() {
  local reminders
  printf 'MemVault — the vault at %s is memory: plain Markdown in git, files are truth, the index is disposable.\n' "$vault_dir"
  inbox_line
  reflection_line
  reminders="$(reminder_lines)"
  if [ -n "$reminders" ]; then
    printf -- '- reminders due today or earlier (reminders.md — open it before other work):\n'
    printf '%s\n' "$reminders" | sed 's/^/  /'
  fi
  [ -z "$memory_dir" ] || printf -- '- auto-memory for this project: %s\n' "$memory_dir"
  capture_lines
  printf -- '- search the vault before answering from memory: the `/recall` skill, or the memvault MCP `recall` tool. Both return cited paths to open.\n'
  printf -- '- anything worth remembering later belongs in the inbox (`write_inbox`), not only in this conversation.\n'
  if [ -n "$session_context" ]; then
    printf '\n%s\n' "$session_context"
  fi
}

brief="$(build_brief)"
if [ "${#brief}" -gt "$BRIEF_MAX_CHARS" ]; then
  brief="${brief:0:$BRIEF_MAX_CHARS}
(brief truncated — run \`memvault doctor\` for the full picture)"
fi

printf '{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"%s"}}\n' \
  "$(printf '%s' "$brief" | memvault_json_escape)"
exit 0
