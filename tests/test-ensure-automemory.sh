#!/usr/bin/env bash
# ensure-automemory.sh — the one script in the plugin that edits a file somebody else owns.
#
# Three properties are worth a test each: it writes the routing once and is a no-op afterwards,
# it never overwrites a value it did not write, and it never lets two repositories with the same
# basename share one memory directory.

set -u
# shellcheck source-path=SCRIPTDIR source=./lib.sh
. "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

#: Run the script directly (it takes a directory, not a payload) and capture both streams.
run_ensure() {
  set +e
  "$SCRIPTS/ensure-automemory.sh" "$1" >"$SANDBOX/stdout" 2>"$SANDBOX/stderr"
  HOOK_STATUS=$?
  set -e
  HOOK_STDOUT="$(cat "$SANDBOX/stdout")"
  HOOK_STDERR="$(cat "$SANDBOX/stderr")"
}

settings_value() {
  jq -r '.autoMemoryDirectory // empty' "$1/.claude/settings.local.json" 2>/dev/null
}

test_routes_a_fresh_project() {
  populated_vault
  git_project api
  run_ensure "$PROJECT"

  assert_equals "$HOOK_STATUS" 0 "exit status"
  assert_equals "$HOOK_STDOUT" "$VAULT/memory/auto/api" "routed directory"
  assert_equals "$(settings_value "$PROJECT")" "$VAULT/memory/auto/api" "settings value"
  assert_file_exists "$VAULT/memory/auto/api/.memvault-project"
  assert_equals "$(cat "$VAULT/memory/auto/api/.memvault-project")" "$(real_path "$PROJECT")" "claim file"
  # The one-session lag is a surprise unless it is said out loud the moment routing is written.
  assert_contains "$HOOK_STDERR" "takes effect from the next session" "stderr"
}

# The script runs on every single SessionStart. A second run must change nothing on disk and say
# nothing, or the vault gathers a diff per session and the log gathers a line per session.
test_second_run_is_a_no_op() {
  local before after
  populated_vault
  git_project api
  run_ensure "$PROJECT"
  before="$(cat "$PROJECT/.claude/settings.local.json")"

  run_ensure "$PROJECT"
  after="$(cat "$PROJECT/.claude/settings.local.json")"

  assert_equals "$after" "$before" "settings file"
  assert_empty "$HOOK_STDERR" "stderr"
  assert_equals "$HOOK_STDOUT" "$VAULT/memory/auto/api" "routed directory"
}

# settings.local.json is the user's file and usually already has things in it.
test_preserves_other_settings() {
  populated_vault
  git_project api
  mkdir -p "$PROJECT/.claude"
  printf '{"permissions":{"allow":["Bash(ls:*)"]}}\n' >"$PROJECT/.claude/settings.local.json"

  run_ensure "$PROJECT"

  assert_equals "$(settings_value "$PROJECT")" "$VAULT/memory/auto/api" "settings value"
  assert_equals "$(jq -r '.permissions.allow[0]' "$PROJECT/.claude/settings.local.json")" \
    "Bash(ls:*)" "pre-existing key"
}

# Somebody pointed auto-memory somewhere deliberately. A plugin that overwrites that is a plugin
# nobody can override, so the value stands and the script reports what it found instead.
test_refuses_a_value_it_did_not_write() {
  populated_vault
  git_project api
  mkdir -p "$PROJECT/.claude"
  printf '{"autoMemoryDirectory":"/somewhere/else"}\n' >"$PROJECT/.claude/settings.local.json"

  run_ensure "$PROJECT"

  assert_equals "$(settings_value "$PROJECT")" "/somewhere/else" "settings value"
  assert_equals "$HOOK_STDOUT" "/somewhere/else" "reported directory"
  assert_contains "$HOOK_STDERR" "did not write" "stderr"
}

# Two repositories called `api` are ordinary — one at work, one at home. Merging their memories
# would be silent and unrecoverable, so the second claimant gets its own directory.
test_same_name_repositories_do_not_share_memory() {
  local first second
  populated_vault
  git_project api
  first="$PROJECT"
  run_ensure "$first"
  assert_equals "$HOOK_STDOUT" "$VAULT/memory/auto/api" "first project"

  git_project "other/api"
  second="$PROJECT"
  run_ensure "$second"

  assert_contains "$HOOK_STDOUT" "$VAULT/memory/auto/api-" "second project"
  assert_contains "$HOOK_STDERR" "is claimed by" "stderr"
  assert_equals "$(cat "$HOOK_STDOUT/.memvault-project")" "$(real_path "$second")" "claim file"
  # And the first project's memory is untouched by the newcomer.
  assert_equals "$(cat "$VAULT/memory/auto/api/.memvault-project")" "$(real_path "$first")" "first claim file"
}

# A directory that is not a repository still deserves memory, but its identity is weaker — say
# so rather than pretending the name means as much as a git root does.
test_non_repository_falls_back_to_the_directory_name() {
  populated_vault
  mkdir -p "$SANDBOX/loose-notes"

  run_ensure "$SANDBOX/loose-notes"

  assert_equals "$HOOK_STDOUT" "$VAULT/memory/auto/loose-notes" "routed directory"
  assert_contains "$HOOK_STDERR" "not a git repository" "stderr"
}

test_unconfigured_plugin_writes_nothing() {
  git_project api
  run_ensure "$PROJECT"

  assert_equals "$HOOK_STATUS" 0 "exit status"
  assert_empty "$HOOK_STDOUT" "stdout"
  assert_contains "$HOOK_STDERR" "vault_dir" "stderr"
  [ -f "$PROJECT/.claude/settings.local.json" ] && fail "settings file was written anyway"
  return 0
}

# A scope file is how a vault says "these projects are mine". Without this gate the hook claims
# every directory a session opens in — including a work checkout opened with the personal config,
# whose memory would then route into a personal vault. That happened once, on 2026-08-14.
test_project_outside_the_scope_is_refused() {
  populated_vault
  git_project work-api
  printf '%s\n' "$HOME/somewhere-else" >"$VAULT/.memvault-automemory-scope"
  run_ensure "$PROJECT"

  assert_equals "$HOOK_STATUS" 0 "exit status"
  assert_empty "$HOOK_STDOUT" "stdout"
  assert_contains "$HOOK_STDERR" "outside the vault" "stderr"
  [ -f "$PROJECT/.claude/settings.local.json" ] && fail "settings file was written anyway"
  [ -d "$VAULT/memory/auto/work-api" ] && fail "memory directory was created anyway"
  rm -f "$VAULT/.memvault-automemory-scope"
  return 0
}

test_project_inside_the_scope_is_routed() {
  populated_vault
  git_project in-scope-api
  printf '# comment\n\n%s\n' "$(dirname "$PROJECT")" >"$VAULT/.memvault-automemory-scope"
  run_ensure "$PROJECT"

  assert_equals "$HOOK_STDOUT" "$VAULT/memory/auto/in-scope-api" "routed directory"
  rm -f "$VAULT/.memvault-automemory-scope"
  return 0
}

run_test "routes a fresh project" test_routes_a_fresh_project
run_test "second run is a no-op" test_second_run_is_a_no_op
run_test "preserves other settings" test_preserves_other_settings
run_test "refuses a value it did not write" test_refuses_a_value_it_did_not_write
run_test "same-name repositories do not share memory" test_same_name_repositories_do_not_share_memory
run_test "non-repository falls back to the directory name" test_non_repository_falls_back_to_the_directory_name
run_test "unconfigured plugin writes nothing" test_unconfigured_plugin_writes_nothing
run_test "project outside the scope is refused" test_project_outside_the_scope_is_refused
run_test "project inside the scope is routed" test_project_inside_the_scope_is_routed

summary "ensure-automemory"
