#!/usr/bin/env bash
# session-capture.sh, capture-doctor.sh, and the capture parts of session-start.sh.
#
# The engine is a stub throughout (see lib.sh). These tests pin the contract between hook and
# engine: the payload reaches `capture --enqueue` unchanged on stdin, the hook never fails a
# session, the summariser's own process is never captured, and the brief relays the engine's
# session context and capture health without inventing either.

set -u
# shellcheck source-path=SCRIPTDIR source=./lib.sh
. "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

#: An engine stub that also saves what it read on stdin, and answers `context` and
#: `capture --session-start` and `--status` the way the real engine would. CAPTURE_STATUS sets the status exit code.
install_capture_stub() {
  local status_code="${1:-0}"
  cat >"$SANDBOX/bin/memvault" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$SANDBOX/engine-calls.log"
case "\$*" in
  *"capture --enqueue"*) cat > "$SANDBOX/enqueue-stdin" ;;
  *"context --cwd"*) printf 'Recent sessions for api (session notes in the vault):\n- 2026-12-15 — Fixed the parser (sessions/2026/12/2026-12-15-fixed-abcd1234.md)\n' ;;
  *"capture --session-start"*)
    [ "$status_code" -eq 0 ] || printf 'session capture needs attention: 1 session(s) held\nno session notes for project api\n'
    exit 0
    ;;
  *"capture --status"*)
    if [ "$status_code" -ne 0 ]; then
      printf 'STALE    capture queue: 3 session(s), oldest 1600m — run memvault capture --flush\n'
      printf 'OK       last successful flush: 2h ago\n'
      exit "$status_code"
    fi
    printf 'OK       capture queue: 0 session(s)\n'
    ;;
esac
exit 0
EOF
  chmod +x "$SANDBOX/bin/memvault"
}

test_session_end_payload_reaches_the_engine_unchanged() {
  local payload
  populated_vault
  git_project api
  install_capture_stub
  payload="$(session_end_payload sess-7 "$PROJECT")"
  run_hook "$SCRIPTS/session-capture.sh" "$payload"

  assert_equals "$HOOK_STATUS" 0 "exit status"
  assert_empty "$HOOK_STDOUT" "stdout"
  assert_contains "$(engine_calls)" "capture --enqueue" "engine call"
  assert_equals "$(cat "$SANDBOX/enqueue-stdin")" "$payload" "stdin passed to the engine"
}

# Stop fires every turn; the hook must be as cheap and as quiet there as at SessionEnd.
test_stop_payload_is_queued_too() {
  populated_vault
  git_project api
  install_capture_stub
  run_hook "$SCRIPTS/session-capture.sh" \
    "{\"session_id\":\"s1\",\"transcript_path\":\"$SANDBOX/t.jsonl\",\"cwd\":\"$PROJECT\",\"hook_event_name\":\"Stop\"}"

  assert_equals "$HOOK_STATUS" 0 "exit status"
  assert_empty "$HOOK_STDOUT" "stdout"
  assert_contains "$(cat "$SANDBOX/enqueue-stdin")" '"hook_event_name":"Stop"' "stdin"
}

# The summariser is a `claude` process the engine starts with MEMVAULT_CAPTURE_CHILD set. Every
# hook must stand down for it, or capture would queue its own summarising call.
test_the_capture_child_is_never_captured() {
  populated_vault
  git_project api
  install_capture_stub
  export MEMVAULT_CAPTURE_CHILD=1
  run_hook "$SCRIPTS/session-capture.sh" "$(session_end_payload sess-1 "$PROJECT")"
  run_hook "$SCRIPTS/session-end.sh" "$(session_end_payload sess-1 "$PROJECT")"
  run_hook "$SCRIPTS/session-start.sh" "$(session_start_payload sess-1 "$PROJECT")"
  unset MEMVAULT_CAPTURE_CHILD

  assert_empty "$(engine_calls)" "engine calls"
  assert_empty "$HOOK_STDOUT" "session-start stdout"
}

test_engine_failure_is_reported_not_propagated() {
  populated_vault
  git_project api
  install_engine_stub 1
  run_hook "$SCRIPTS/session-capture.sh" "$(session_end_payload sess-1 "$PROJECT")"

  assert_equals "$HOOK_STATUS" 0 "exit status"
  assert_contains "$HOOK_STDERR" "capture --enqueue" "stderr"
}

test_unreachable_engine_names_the_fix() {
  populated_vault
  git_project api
  uninstall_engine
  run_hook "$SCRIPTS/session-capture.sh" "$(session_end_payload sess-1 "$PROJECT")"

  assert_equals "$HOOK_STATUS" 0 "exit status"
  assert_contains "$HOOK_STDERR" "MEMVAULT_BIN" "stderr"
}

test_unconfigured_plugin_exits_zero() {
  git_project api
  install_capture_stub
  run_hook "$SCRIPTS/session-capture.sh" "$(session_end_payload sess-1 "$PROJECT")"

  assert_equals "$HOOK_STATUS" 0 "exit status"
  assert_contains "$HOOK_STDERR" "vault_dir" "stderr"
  assert_empty "$(engine_calls)" "engine calls"
}

test_brief_carries_recent_session_context() {
  local brief
  populated_vault
  git_project api
  install_capture_stub
  run_hook "$SCRIPTS/session-start.sh" "$(session_start_payload sess-1 "$PROJECT")"

  brief="$(brief_from_stdout)"
  assert_contains "$(engine_calls)" "context --cwd $PROJECT --budget" "engine call"
  assert_contains "$brief" "Recent sessions for api" "brief"
  assert_contains "$brief" "sessions/2026/12/2026-12-15-fixed-abcd1234.md" "brief"
  assert_not_contains "$brief" "session capture needs attention" "brief"
}

test_brief_flags_unhealthy_capture() {
  local brief
  populated_vault
  git_project api
  install_capture_stub 1
  run_hook "$SCRIPTS/session-start.sh" "$(session_start_payload sess-1 "$PROJECT")"

  brief="$(brief_from_stdout)"
  assert_contains "$brief" "- session capture needs attention: 1 session(s) held" "brief"
  assert_contains "$brief" "- no session notes for project api" "brief"
  assert_contains "$(engine_calls)" "capture --session-start --cwd $PROJECT" "engine call"
}

# An engine from before `--session-start` rejects it. Its usage text is not news for a session.
test_brief_ignores_an_engine_that_lacks_the_flag() {
  populated_vault
  git_project api
  install_engine_stub 2
  run_hook "$SCRIPTS/session-start.sh" "$(session_start_payload sess-1 "$PROJECT")"

  assert_equals "$HOOK_STATUS" 0 "exit status"
  assert_not_contains "$(brief_from_stdout)" "usage" "brief"
}

test_doctor_relays_engine_status() {
  populated_vault
  install_capture_stub 1
  set +e
  "$SCRIPTS/capture-doctor.sh" --check >"$SANDBOX/stdout" 2>&1
  local status=$?
  set -e
  assert_equals "$status" 1 "exit status"
  assert_contains "$(cat "$SANDBOX/stdout")" "STALE" "doctor output"

  install_capture_stub 0
  "$SCRIPTS/capture-doctor.sh" >"$SANDBOX/stdout" 2>&1
  assert_contains "$(cat "$SANDBOX/stdout")" "OK" "doctor output"
}

test_doctor_without_engine_says_missing() {
  populated_vault
  uninstall_engine
  set +e
  "$SCRIPTS/capture-doctor.sh" >"$SANDBOX/stdout" 2>&1
  local status=$?
  set -e
  assert_equals "$status" 1 "exit status"
  assert_contains "$(cat "$SANDBOX/stdout")" "MISSING" "doctor output"
}

run_test "SessionEnd payload reaches the engine unchanged" test_session_end_payload_reaches_the_engine_unchanged
run_test "Stop payload is queued too" test_stop_payload_is_queued_too
run_test "the capture child is never captured" test_the_capture_child_is_never_captured
run_test "engine failure is reported, not propagated" test_engine_failure_is_reported_not_propagated
run_test "unreachable engine names the fix" test_unreachable_engine_names_the_fix
run_test "unconfigured plugin exits 0" test_unconfigured_plugin_exits_zero
run_test "brief carries recent session context" test_brief_carries_recent_session_context
run_test "brief flags unhealthy capture" test_brief_flags_unhealthy_capture
run_test "brief ignores an engine that lacks the flag" test_brief_ignores_an_engine_that_lacks_the_flag
run_test "doctor relays engine status" test_doctor_relays_engine_status
run_test "doctor without engine says MISSING" test_doctor_without_engine_says_missing

summary "session-capture"
