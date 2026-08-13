#!/usr/bin/env bash
# Shared by every hook script in this plugin. Sourced, never executed.
#
# Three facts shape everything in here.
#
# A hook environment is a third environment, after a terminal and a scheduler. It inherits
# whatever launched the harness, which on a desktop login is frequently not a login shell: PATH
# can be missing `~/.local/bin` and the Homebrew prefixes, so `memvault` is "not found" on a
# machine where it plainly is installed. Every script therefore builds its own PATH before it
# looks for the binary.
#
# `${user_config.*}` is not available to us. Claude Code has rejected that substitution inside
# shell-form hook commands since v2.1.207 as injection protection, so the vault directory reaches
# a script only through the environment, as `CLAUDE_PLUGIN_OPTION_VAULT_DIR`.
#
# A SessionStart hook must never block a session from starting. Every failure in here is a line
# on stderr and an exit status of 0.

# Anything this plugin remembers between sessions lives here. `CLAUDE_PLUGIN_DATA` is the
# harness's per-plugin state directory; `CLAUDE_PLUGIN_ROOT` deliberately is not used for state,
# because it is the install cache and moves on every plugin update.
memvault_data_dir() {
  local base="${CLAUDE_PLUGIN_DATA:-}"
  if [ -z "$base" ]; then
    base="${XDG_STATE_HOME:-$HOME/.local/state}/memvault-plugin"
  fi
  printf '%s\n' "$base"
}

# Where the vault is, or empty when the plugin was never configured.
memvault_vault_dir() {
  printf '%s\n' "${CLAUDE_PLUGIN_OPTION_VAULT_DIR:-}"
}

memvault_warn() {
  printf 'memvault-plugin: %s\n' "$*" >&2
}

# Say the plugin is not usable, loudly, in the words that name the fix. Callers exit 0 after
# this: a misconfigured plugin is a thing to fix, not a reason to stop a session.
memvault_warn_unconfigured() {
  memvault_warn "no vault directory configured. Set it with \`/plugin\` → memvault →" \
    "vault_dir (it lands in the environment as CLAUDE_PLUGIN_OPTION_VAULT_DIR)."
}

# Put the usual per-user install locations on PATH, without displacing anything already there —
# a test's stub, or a deliberately chosen build, must keep winning.
memvault_extend_path() {
  local extra
  for extra in "$HOME/.local/bin" /opt/homebrew/bin /usr/local/bin; do
    case ":$PATH:" in
      *":$extra:"*) ;;
      *) [ -d "$extra" ] && PATH="$PATH:$extra" ;;
    esac
  done
  export PATH
}

# The engine binary to call, or empty when it cannot be found. `MEMVAULT_BIN` overrides, which is
# how a test points the scripts at a stub and how somebody with a checkout points them at it.
memvault_bin() {
  local bin="${MEMVAULT_BIN:-memvault}"
  if command -v "$bin" >/dev/null 2>&1; then
    printf '%s\n' "$bin"
    return 0
  fi
  memvault_extend_path
  if command -v "$bin" >/dev/null 2>&1; then
    printf '%s\n' "$bin"
    return 0
  fi
  return 1
}

# Run the engine, exiting 127 when it could not be found so a caller can tell "not installed"
# from "the command failed" and say the useful thing in each case.
#
# Which vault it acts on: the CLI selects one by name and this plugin knows a directory, so a
# single-vault config — the ordinary case — is served by saying nothing and letting
# `default_vault` decide. A multi-vault user names theirs in `MEMVAULT_VAULT`.
memvault_run() {
  local bin
  bin="$(memvault_bin)" || return 127
  if [ -n "${MEMVAULT_VAULT:-}" ]; then
    "$bin" --vault "$MEMVAULT_VAULT" "$@"
  else
    "$bin" "$@"
  fi
}

# Read one string field out of a hook's stdin payload.
#
# `jq` when it is there, a regex when it is not. The fallback only ever reads `session_id` and
# `cwd` — flat, short, unescaped strings — so its narrowness is a fair trade against making a
# hook depend on a binary the user may not have.
memvault_json_field() {
  local payload="$1" field="$2"
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$payload" | jq -r --arg f "$field" '.[$f] // empty' 2>/dev/null
    return 0
  fi
  printf '%s' "$payload" |
    tr -d '\n' |
    grep -oE "\"$field\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" |
    head -1 |
    sed -E "s/.*:[[:space:]]*\"([^\"]*)\"$/\1/"
}

# Escape a blob of text into a JSON string body (no surrounding quotes).
memvault_json_escape() {
  if command -v jq >/dev/null 2>&1; then
    jq -Rs '.' | sed -e 's/^"//' -e 's/"$//'
    return 0
  fi
  sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\t/\\t/g' -e 's/\r//g' |
    awk 'BEGIN { ORS = "" } { printf "%s\\n", $0 }'
}

# Where this plugin records the `autoMemoryDirectory` value it wrote for one settings file. The
# record is what makes "did we write this?" answerable, and its modification time is when the
# routing was established — which is what lets the divergence check know it should have taken
# effect by now.
memvault_automemory_record() {
  printf '%s\n' "$(memvault_data_dir)/automemory/$(memvault_path_hash "$1")"
}

# Where auto-memory lands when nothing routes it: the harness's own per-project directory.
# Reconstructed rather than read, because no command reports it. Used only to notice that
# routing did not take, so an encoding that drifts costs a warning, never a wrong write.
memvault_default_memory_dir() {
  local project_dir="$1" encoded
  encoded="$(printf '%s' "$project_dir" | sed 's/[^A-Za-z0-9]/-/g')"
  printf '%s\n' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/$encoded/memory"
}

# A short, stable suffix for an absolute path, used to keep two same-named repositories apart.
memvault_path_hash() {
  local value="$1"
  if command -v shasum >/dev/null 2>&1; then
    printf '%s' "$value" | shasum -a 256 | cut -c1-8
  elif command -v sha256sum >/dev/null 2>&1; then
    printf '%s' "$value" | sha256sum | cut -c1-8
  else
    printf '%s' "$value" | cksum | tr -d ' ' | cut -c1-8
  fi
}
