#!/usr/bin/env bash
# shellcheck disable=SC2034  # SCRIPTS, VAULT, PROJECT and HOOK_* are read by the sourcing files
# Test harness for the hook scripts. Sourced by each test file.
#
# Everything happens inside a `mktemp -d` sandbox: HOME, the Claude config directory, the plugin
# data directory and the vault are all created there and thrown away afterwards. The engine is
# never invoked — `MEMVAULT_BIN` points at a stub that records its argv — so a test run cannot
# ingest, index, or commit anything, in a real vault or anywhere else.
#
# The hooks are shell scripts a harness feeds on stdin, so they are tested the way they are
# used: a synthesized payload piped in, stdout and stderr captured apart, and assertions against
# exactly what a harness would read.
#
# Each test body runs in a subshell under `set -e`, so the first failed assertion ends that test
# instead of cascading into confusing follow-on failures. Failures are counted through a file
# because a subshell cannot increment its parent's variable.

set -u

PLUGIN_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../plugins/memvault" && pwd)"
SCRIPTS="$PLUGIN_ROOT/scripts"

TESTS_RUN=0
FAIL_FILE="$(mktemp)"
trap 'rm -f "$FAIL_FILE"' EXIT

# --------------------------------------------------------------------------------------
# Sandbox
# --------------------------------------------------------------------------------------

#: Create an isolated world for one test and point every environment variable the scripts read
#: at it. HOME is redirected too, so a script that fell back to `$HOME/.local/state` still lands
#: inside the sandbox rather than in the real user's state directory.
new_sandbox() {
  SANDBOX="$(mktemp -d)"
  export HOME="$SANDBOX/home"
  export CLAUDE_CONFIG_DIR="$SANDBOX/home/.claude"
  export CLAUDE_PLUGIN_DATA="$SANDBOX/plugin-data"
  export MEMVAULT_BIN="$SANDBOX/bin/memvault"
  unset MEMVAULT_VAULT || true
  unset CLAUDE_PLUGIN_OPTION_VAULT_DIR || true
  mkdir -p "$HOME" "$CLAUDE_CONFIG_DIR" "$CLAUDE_PLUGIN_DATA" "$SANDBOX/bin"
  install_engine_stub 0
}

drop_sandbox() {
  if [ -n "${SANDBOX:-}" ] && [ -d "$SANDBOX" ]; then
    rm -rf "$SANDBOX"
  fi
  SANDBOX=""
}

#: A stand-in for the engine that records how it was called and exits with the code given. The
#: recording is the assertion surface: "the hook asked for an enqueue" is a line in this log.
install_engine_stub() {
  local exit_code="$1"
  cat >"$SANDBOX/bin/memvault" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$SANDBOX/engine-calls.log"
exit $exit_code
EOF
  chmod +x "$SANDBOX/bin/memvault"
}

#: Make the engine unfindable, the way a machine that never installed it looks to a hook.
uninstall_engine() {
  rm -f "$SANDBOX/bin/memvault"
  export MEMVAULT_BIN="$SANDBOX/bin/memvault-not-installed"
}

engine_calls() {
  cat "$SANDBOX/engine-calls.log" 2>/dev/null || true
}

# --------------------------------------------------------------------------------------
# Fixtures
# --------------------------------------------------------------------------------------

#: A vault with something in every corner the brief reads from: drops waiting, one held for
#: review, a reflection note with a headline, and reminders on both sides of today. Sets `VAULT`
#: rather than printing it: the fixture exports the plugin's vault_dir, and an export made inside
#: a command substitution would be thrown away with that subshell.
populated_vault() {
  local vault="$SANDBOX/vault" today
  today="$(date +%Y-%m-%d)"
  mkdir -p "$vault/inbox" "$vault/transcripts" "$vault/notes" "$vault/repos" \
    "$vault/reflections/2026" "$vault/memory/auto"
  printf 'a drop\n' >"$vault/inbox/2026-08-12-note.md"
  printf 'another drop\n' >"$vault/inbox/2026-08-12-other.md"
  printf 'could not classify\n' >"$vault/inbox/2026-08-12-bad.md.needs-review"
  printf '# What the week concluded\n\nBody.\n' >"$vault/reflections/2026/2026-08-09-reflection.md"
  {
    printf '# Reminders\n\n'
    printf -- '- **due: 2020-01-01** — chase the roof quotations\n'
    printf -- '- **due: %s** — today: confirm the transfer\n' "$today"
    printf -- '- **due: 2999-12-31** — far-future thing nobody needs yet\n'
  } >"$vault/reminders.md"
  export CLAUDE_PLUGIN_OPTION_VAULT_DIR="$vault"
  VAULT="$vault"
}

#: A git repository to run a session in. Its basename is the project name routing derives.
#: Sets `PROJECT`, for the same reason `populated_vault` sets `VAULT`.
git_project() {
  local dir="$SANDBOX/$1"
  mkdir -p "$dir"
  git -C "$dir" init -q -b main
  git -C "$dir" config user.email test@example.invalid
  git -C "$dir" config user.name Test
  PROJECT="$dir"
}

#: A path with every symlink resolved. `git rev-parse --show-toplevel` reports the canonical
#: root, and on macOS the temporary directory these tests live in is reached through one — so a
#: claim file records `/private/var/...` where the fixture said `/var/...`.
real_path() {
  (cd -- "$1" && pwd -P)
}

#: What a harness sends a SessionStart hook.
session_start_payload() {
  printf '{"session_id":"%s","transcript_path":"%s/transcript.jsonl","cwd":"%s","hook_event_name":"SessionStart","source":"startup"}' \
    "$1" "$SANDBOX" "$2"
}

#: What a harness sends a SessionEnd hook.
session_end_payload() {
  printf '{"session_id":"%s","transcript_path":"%s/transcript.jsonl","cwd":"%s","hook_event_name":"SessionEnd","reason":"clear"}' \
    "$1" "$SANDBOX" "$2"
}

#: Run a hook script against a payload, capturing the two streams apart, the way a harness sees
#: them: stdout is protocol, stderr is for the human reading the log.
run_hook() {
  local script="$1" payload="$2"
  set +e
  printf '%s' "$payload" | "$script" >"$SANDBOX/stdout" 2>"$SANDBOX/stderr"
  HOOK_STATUS=$?
  set -e
  HOOK_STDOUT="$(cat "$SANDBOX/stdout")"
  HOOK_STDERR="$(cat "$SANDBOX/stderr")"
}

# --------------------------------------------------------------------------------------
# Assertions
# --------------------------------------------------------------------------------------

fail() {
  printf 'x\n' >>"$FAIL_FILE"
  printf '  FAIL %s\n       %s\n' "${CURRENT_TEST:-?}" "$*" >&2
  return 1
}

assert_equals() {
  [ "$1" = "$2" ] || fail "expected ${3:-value} to be [$2], got [$1]"
}

assert_contains() {
  case "$1" in
    *"$2"*) return 0 ;;
    *) fail "expected ${3:-output} to contain [$2], got [$1]" ;;
  esac
}

assert_not_contains() {
  case "$1" in
    *"$2"*) fail "expected ${3:-output} NOT to contain [$2], got [$1]" ;;
    *) return 0 ;;
  esac
}

assert_empty() {
  [ -z "$1" ] || fail "expected ${2:-output} to be empty, got [$1]"
}

assert_file_exists() {
  [ -f "$1" ] || fail "expected file $1 to exist"
}

#: The additionalContext a SessionStart hook handed back, or a failure if stdout was not the
#: documented shape. Every SessionStart assertion reads through here, so a malformed envelope
#: fails the test rather than being parsed past.
brief_from_stdout() {
  local event
  printf '%s' "$HOOK_STDOUT" | jq -e . >/dev/null 2>&1 ||
    fail "stdout is not valid JSON: [$HOOK_STDOUT]"
  event="$(printf '%s' "$HOOK_STDOUT" | jq -r '.hookSpecificOutput.hookEventName')"
  [ "$event" = "SessionStart" ] || fail "hookEventName was [$event]"
  printf '%s' "$HOOK_STDOUT" | jq -r '.hookSpecificOutput.additionalContext'
}

#: Run one named test: fresh sandbox, body in a subshell that stops at the first failure, then
#: the sandbox goes away whether it passed or not.
run_test() {
  local name="$1" body="$2"
  CURRENT_TEST="$name"
  TESTS_RUN=$((TESTS_RUN + 1))
  new_sandbox
  # Deliberately not `if (set -e; "$body")`: a subshell in an `if` condition runs with errexit
  # suppressed, so every assertion after the first failure would run anyway and bury the real
  # one under its consequences.
  (set -e; "$body")
  local status=$?
  if [ "$status" -eq 0 ]; then
    printf '  ok   %s\n' "$name"
  fi
  drop_sandbox
}

summary() {
  local failures
  failures="$(wc -l <"$FAIL_FILE" | tr -d ' ')"
  printf '%s: %d test(s), %s failure(s)\n' "$1" "$TESTS_RUN" "$failures"
  [ "$failures" -eq 0 ]
}
