#!/usr/bin/env bash
# session-start.sh, driven by synthesized SessionStart payloads.
#
# What matters here is what the two streams carry. A harness parses stdout, so a stray warning
# printed there is a broken session brief; a human reads stderr, so a silent misconfiguration is
# a plugin that does nothing and never says why.

set -u
# shellcheck source-path=SCRIPTDIR source=./lib.sh
. "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# The whole brief the plugin exists to inject: what is waiting, what was concluded, what is due,
# and where this project's memory goes. Everything is a pointer to a path — never the content.
test_brief_reports_the_vault_state() {
  local brief
  populated_vault
  git_project api
  run_hook "$SCRIPTS/session-start.sh" "$(session_start_payload sess-1 "$PROJECT")"

  assert_equals "$HOOK_STATUS" 0 "exit status"
  brief="$(brief_from_stdout)"
  assert_contains "$brief" "$VAULT" "brief"
  assert_contains "$brief" "2 drop(s) waiting" "inbox line"
  assert_contains "$brief" "1 held for review" "held-for-review line"
  assert_contains "$brief" "reflections/2026/2026-08-09-reflection.md" "reflection pointer"
  assert_contains "$brief" "What the week concluded" "reflection headline"
  # The reminder arrives with its bullet, its `due:` label and an em dash in front of it. The
  # date is its own column in the brief, and awk on a multi-byte separator is where this line
  # broke once, so the exact rendering is asserted rather than a substring of it.
  assert_contains "$brief" "due 2020-01-01: chase the roof quotations" "overdue reminder"
  assert_contains "$brief" "confirm the transfer" "reminder due today"
  assert_contains "$brief" "memory/auto/api" "auto-memory pointer"
  assert_contains "$brief" "/recall" "retrieval pointer"
}

# A reminder dated in the future is not due, and a brief that surfaced everything would train
# the reader to skip the section.
test_undue_reminders_stay_out_of_the_brief() {
  local brief
  populated_vault
  git_project api
  run_hook "$SCRIPTS/session-start.sh" "$(session_start_payload sess-1 "$PROJECT")"

  brief="$(brief_from_stdout)"
  assert_not_contains "$brief" "far-future thing" "brief"
}

# The documented hook output cap is 10k characters, and a vault is somebody else's data: it can
# always produce a longer line than expected, so the cap is enforced here rather than assumed.
test_brief_stays_under_the_hook_cap() {
  local brief
  populated_vault
  git_project api
  # A reflection whose headline is a whole essay. Reminders are already clipped line by line, so
  # the headline is where an unbounded string actually reaches the brief.
  printf '# %s\n' "$(head -c 20000 </dev/zero | tr '\0' 'x')" \
    >"$VAULT/reflections/2026/2026-08-10-reflection.md"
  run_hook "$SCRIPTS/session-start.sh" "$(session_start_payload sess-1 "$PROJECT")"

  brief="$(brief_from_stdout)"
  [ "${#brief}" -lt 10000 ] || fail "brief was ${#brief} chars, over the 10k hook cap"
  assert_contains "$brief" "brief truncated" "brief"
}

# Half of the active-session pair. Without this call the debounce runner cannot tell a quiet
# machine from three live sessions, and would ingest into the middle of one.
test_marks_the_session_active() {
  populated_vault
  git_project api
  run_hook "$SCRIPTS/session-start.sh" "$(session_start_payload sess-42 "$PROJECT")"

  assert_contains "$(engine_calls)" "ingest --session-start sess-42" "engine call"
}

# The plugin was installed but never given a vault. This must be loud and harmless: a session
# that refuses to start because a memory plugin is unconfigured is a worse outcome than no brief.
test_unconfigured_plugin_fails_loud_and_exits_zero() {
  git_project api
  run_hook "$SCRIPTS/session-start.sh" "$(session_start_payload sess-1 "$PROJECT")"

  assert_equals "$HOOK_STATUS" 0 "exit status"
  assert_empty "$HOOK_STDOUT" "stdout"
  assert_contains "$HOOK_STDERR" "vault_dir" "stderr"
  assert_empty "$(engine_calls)" "engine calls"
}

# A vault_dir pointing at nothing — a typo, or a directory that moved.
test_missing_vault_directory_is_named() {
  export CLAUDE_PLUGIN_OPTION_VAULT_DIR="$SANDBOX/not-a-vault"
  git_project api
  run_hook "$SCRIPTS/session-start.sh" "$(session_start_payload sess-1 "$PROJECT")"

  assert_equals "$HOOK_STATUS" 0 "exit status"
  assert_empty "$HOOK_STDOUT" "stdout"
  assert_contains "$HOOK_STDERR" "does not exist" "stderr"
  assert_contains "$HOOK_STDERR" "memvault init" "stderr"
}

# Hook environments do not inherit a login shell's PATH, so "installed" and "findable from a
# hook" are different facts. The brief must survive the engine being unreachable — the vault is
# files, and reading them needs no binary.
test_brief_survives_an_unreachable_engine() {
  local brief
  populated_vault
  git_project api
  uninstall_engine
  run_hook "$SCRIPTS/session-start.sh" "$(session_start_payload sess-1 "$PROJECT")"

  assert_equals "$HOOK_STATUS" 0 "exit status"
  brief="$(brief_from_stdout)"
  assert_contains "$brief" "2 drop(s) waiting" "brief"
  assert_contains "$HOOK_STDERR" "not on PATH" "stderr"
}

# The auto-memory routing is pinned to behaviour verified against one Claude Code build, with no
# stability contract behind it. If a later build stops honouring the key, memories keep being
# written — just somewhere else — and nothing would say so without this check.
test_divergent_auto_memory_warns() {
  local record fallback
  populated_vault
  git_project api

  # First session: routing is established.
  run_hook "$SCRIPTS/session-start.sh" "$(session_start_payload sess-1 "$PROJECT")"
  record="$CLAUDE_PLUGIN_DATA/automemory/$(printf '%s' "$PROJECT/.claude/settings.local.json" | shasum -a 256 | cut -c1-8)"
  assert_file_exists "$record"
  touch -t 202001010000 "$record"

  # Since then, the harness wrote a memory file in its own directory anyway.
  fallback="$CLAUDE_CONFIG_DIR/projects/$(printf '%s' "$PROJECT" | sed 's/[^A-Za-z0-9]/-/g')/memory"
  mkdir -p "$fallback"
  printf 'a fact\n' >"$fallback/MEMORY.md"

  run_hook "$SCRIPTS/session-start.sh" "$(session_start_payload sess-2 "$PROJECT")"
  assert_contains "$HOOK_STDERR" "still being written" "stderr"
}

# The mirror of the test above: an ordinary second session, with routing in place and nothing
# landing in the old directory, must stay quiet. A warning that fires every time is ignored.
test_routed_auto_memory_is_quiet() {
  populated_vault
  git_project api
  run_hook "$SCRIPTS/session-start.sh" "$(session_start_payload sess-1 "$PROJECT")"
  run_hook "$SCRIPTS/session-start.sh" "$(session_start_payload sess-2 "$PROJECT")"

  assert_not_contains "$HOOK_STDERR" "still being written" "stderr"
}

run_test "brief reports the vault state" test_brief_reports_the_vault_state
run_test "undue reminders stay out of the brief" test_undue_reminders_stay_out_of_the_brief
run_test "brief stays under the hook cap" test_brief_stays_under_the_hook_cap
run_test "marks the session active" test_marks_the_session_active
run_test "unconfigured plugin fails loud, exits 0" test_unconfigured_plugin_fails_loud_and_exits_zero
run_test "missing vault directory is named" test_missing_vault_directory_is_named
run_test "brief survives an unreachable engine" test_brief_survives_an_unreachable_engine
run_test "divergent auto-memory warns" test_divergent_auto_memory_warns
run_test "routed auto-memory is quiet" test_routed_auto_memory_is_quiet

summary "session-start"
