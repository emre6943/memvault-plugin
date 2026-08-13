#!/usr/bin/env bash
# session-end.sh, driven by synthesized SessionEnd payloads.
#
# The hook has one job and two failure modes worth being sure about: it must ask for a debounced
# ingest and clear its own session marker in the same call, and it must never turn a problem of
# its own into a failed session teardown.

set -u
# shellcheck source-path=SCRIPTDIR source=./lib.sh
. "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# Both halves in one call. Splitting them would leave a window where the session's marker is
# gone and nothing is queued, and a runner waking in that window ingests nothing and exits.
test_enqueues_and_clears_the_session() {
  local calls
  populated_vault
  git_project api
  run_hook "$SCRIPTS/session-end.sh" "$(session_end_payload sess-42 "$PROJECT")"

  assert_equals "$HOOK_STATUS" 0 "exit status"
  calls="$(engine_calls)"
  assert_contains "$calls" "ingest --enqueue --session sess-42" "engine call"
}

# SessionEnd output reaches nobody — the session is over — so anything on stdout is noise in a
# log at best and a parse error at worst.
test_says_nothing_on_stdout() {
  populated_vault
  git_project api
  run_hook "$SCRIPTS/session-end.sh" "$(session_end_payload sess-1 "$PROJECT")"

  assert_empty "$HOOK_STDOUT" "stdout"
}

# A payload with no session id still has to queue the ingest: the drop this session left in the
# inbox is the reason the hook exists, and it does not stop being worth filing.
test_missing_session_id_still_enqueues() {
  populated_vault
  git_project api
  run_hook "$SCRIPTS/session-end.sh" '{"hook_event_name":"SessionEnd","reason":"clear"}'

  assert_equals "$HOOK_STATUS" 0 "exit status"
  assert_contains "$(engine_calls)" "ingest --enqueue --session unknown" "engine call"
}

test_unconfigured_plugin_fails_loud_and_exits_zero() {
  git_project api
  run_hook "$SCRIPTS/session-end.sh" "$(session_end_payload sess-1 "$PROJECT")"

  assert_equals "$HOOK_STATUS" 0 "exit status"
  assert_contains "$HOOK_STDERR" "vault_dir" "stderr"
  assert_empty "$(engine_calls)" "engine calls"
}

# Installed for the user, invisible to a hook: the PATH a hook inherits is not a login shell's.
# The message has to name the fix, because the symptom — memory silently never updating — gives
# no hint on its own.
test_unreachable_engine_names_the_fix() {
  populated_vault
  git_project api
  uninstall_engine
  run_hook "$SCRIPTS/session-end.sh" "$(session_end_payload sess-1 "$PROJECT")"

  assert_equals "$HOOK_STATUS" 0 "exit status"
  assert_contains "$HOOK_STDERR" "not on PATH" "stderr"
  assert_contains "$HOOK_STDERR" "MEMVAULT_BIN" "stderr"
}

# A failing engine — a dirty guard, a broken config — is reported, not propagated. The queue
# marker is the engine's own business; the hook's contract is to exit 0.
test_engine_failure_is_reported_not_propagated() {
  populated_vault
  git_project api
  install_engine_stub 1
  run_hook "$SCRIPTS/session-end.sh" "$(session_end_payload sess-1 "$PROJECT")"

  assert_equals "$HOOK_STATUS" 0 "exit status"
  assert_contains "$HOOK_STDERR" "failed" "stderr"
}

run_test "enqueues and clears the session" test_enqueues_and_clears_the_session
run_test "says nothing on stdout" test_says_nothing_on_stdout
run_test "missing session id still enqueues" test_missing_session_id_still_enqueues
run_test "unconfigured plugin fails loud, exits 0" test_unconfigured_plugin_fails_loud_and_exits_zero
run_test "unreachable engine names the fix" test_unreachable_engine_names_the_fix
run_test "engine failure is reported, not propagated" test_engine_failure_is_reported_not_propagated

summary "session-end"
