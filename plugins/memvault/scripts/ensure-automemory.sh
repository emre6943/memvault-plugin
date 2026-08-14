#!/usr/bin/env bash
# Route this project's auto-memory into the vault, once, idempotently.
#
# Usage: ensure-automemory.sh <project-directory>
# Prints the routed memory directory on stdout, nothing at all when it could not route.
# Every explanation goes to stderr; the exit status is always 0, because this runs inside
# SessionStart and nothing here is worth refusing to start a session over.
#
# Why per-project and not the global setting: `autoMemoryDirectory` in the user's own
# settings.json is used verbatim — one flat directory shared by every project, verified against
# the shipped binary — and the checked-in `.claude/settings.json` is ignored for this key
# entirely. The only place a per-project value is honoured is `.claude/settings.local.json`,
# which is why a hook writes it rather than the plugin shipping a settings file.
#
# Two things this script refuses to do. It never overwrites an `autoMemoryDirectory` it did not
# write — a value somebody set by hand outranks a plugin's opinion. And it never lets two
# repositories share a memory directory: `~/work/api` and `~/side/api` both want `memory/auto/api`,
# so the directory records the absolute git root that claimed it and a second claimant gets a
# path-hash-suffixed sibling instead of a silent merge.
#
# One-session lag, unavoidable: settings were already read when this hook runs, so the FIRST
# session in a project still writes auto-memory wherever it was going before. Routing takes
# effect from the second session, and the divergence check in session-start.sh is what notices
# when it never does.

set -u

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source-path=SCRIPTDIR source=./common.sh
. "$SCRIPT_DIR/common.sh"

#: File inside a routed memory directory naming the absolute git root that owns it.
CLAIM_FILE=".memvault-project"
#: Optional file at the vault root limiting which projects may be claimed (one path prefix
#: per line). Absent or empty means every project is in scope.
SCOPE_FILE=".memvault-automemory-scope"

project_dir="${1:-$PWD}"
vault_dir="$(memvault_vault_dir)"

if [ -z "$vault_dir" ]; then
  memvault_warn_unconfigured
  exit 0
fi
if [ ! -d "$vault_dir" ]; then
  memvault_warn "vault directory $vault_dir does not exist — auto-memory not routed."
  exit 0
fi
if [ ! -d "$project_dir" ]; then
  memvault_warn "project directory $project_dir does not exist — auto-memory not routed."
  exit 0
fi

# The project's identity is its repository, not the directory the session happens to start in:
# a session opened in `api/src` and one opened in `api/` are the same project's memory.
project_root="$(git -C "$project_dir" rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$project_root" ]; then
  # Not a repository. The directory itself is the best available identity, and saying so is
  # better than inventing one, because a non-repo project's memory is not backed by anything.
  project_root="$(cd -- "$project_dir" && pwd)"
  memvault_warn "$project_root is not a git repository — using the directory name as the project."
fi
project_name="$(basename "$project_root")"

# Scope gate. Without it this hook claims every directory a session is ever opened in — including
# repositories that belong to a different life (a work checkout opened with the personal config),
# whose memory then routes into a personal vault it has no business being in. When the vault
# carries a scope file, only projects underneath one of its prefixes are claimed; without one the
# behaviour is unchanged, which is what a single-vault adopter wants.
#
# Format: one absolute path prefix per line, `#` comments and blank lines ignored.
scope_file="$vault_dir/$SCOPE_FILE"
if [ -s "$scope_file" ]; then
  in_scope=0
  # Both sides are resolved before comparing. `git rev-parse --show-toplevel` reports a path with
  # symlinks already resolved, so a prefix written the way a human refers to the directory
  # (`/tmp/...`, or anything reached through a symlinked home) would never match the string it is
  # compared against, and the project would be refused with no way to tell why.
  project_real="$(cd -- "$project_root" 2>/dev/null && pwd -P || printf '%s' "$project_root")"
  while IFS= read -r prefix || [ -n "$prefix" ]; do
    case "$prefix" in '' | '#'*) continue ;; esac
    prefix="${prefix%/}"
    prefix="$(cd -- "$prefix" 2>/dev/null && pwd -P || printf '%s' "$prefix")"
    case "$project_real/" in "$prefix"/*) in_scope=1; break ;; esac
  done <"$scope_file"
  if [ "$in_scope" -eq 0 ]; then
    memvault_warn "$project_root is outside the vault's auto-memory scope ($SCOPE_FILE)" \
      "— not routed, and nothing was written to this project."
    exit 0
  fi
fi

auto_root="$vault_dir/memory/auto"
memory_dir="$auto_root/$project_name"

# Collision: this name is already claimed by a different repository. Give the newcomer a
# distinct, stable directory rather than merging two projects' memories into one.
if [ -f "$memory_dir/$CLAIM_FILE" ]; then
  claimed_by="$(head -1 "$memory_dir/$CLAIM_FILE" 2>/dev/null || true)"
  if [ -n "$claimed_by" ] && [ "$claimed_by" != "$project_root" ]; then
    suffix="$(memvault_path_hash "$project_root")"
    memory_dir="$auto_root/$project_name-$suffix"
    memvault_warn "memory/auto/$project_name is claimed by $claimed_by;" \
      "$project_root gets $(basename "$memory_dir") instead."
  fi
fi

if ! mkdir -p "$memory_dir" 2>/dev/null; then
  memvault_warn "could not create $memory_dir — auto-memory not routed."
  exit 0
fi
if [ ! -f "$memory_dir/$CLAIM_FILE" ]; then
  printf '%s\n' "$project_root" >"$memory_dir/$CLAIM_FILE" 2>/dev/null || true
fi

settings="$project_dir/.claude/settings.local.json"
record="$(memvault_automemory_record "$settings")"
record_dir="$(dirname "$record")"

# Read the current value of the key, empty when the file or the key is absent.
read_setting() {
  [ -f "$settings" ] || return 0
  if command -v jq >/dev/null 2>&1; then
    jq -r '.autoMemoryDirectory // empty' "$settings" 2>/dev/null
    return 0
  fi
  python3 - "$settings" <<'PY' 2>/dev/null
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as handle:
        print(json.load(handle).get("autoMemoryDirectory", ""))
except Exception:
    pass
PY
}

# Write the key, preserving everything else in the file. jq first, Python second (the engine is
# a Python tool, so an interpreter is present wherever it is installed), and a refusal third —
# hand-editing somebody's JSON with sed is how a settings file gets corrupted.
write_setting() {
  local value="$1" tmp
  mkdir -p "$(dirname "$settings")" 2>/dev/null || return 1
  [ -f "$settings" ] || printf '{}\n' >"$settings" || return 1
  tmp="$settings.memvault.tmp"
  if command -v jq >/dev/null 2>&1; then
    jq --arg dir "$value" '.autoMemoryDirectory = $dir' "$settings" >"$tmp" 2>/dev/null &&
      mv "$tmp" "$settings" && return 0
    rm -f "$tmp"
    return 1
  fi
  python3 - "$settings" "$value" <<'PY' 2>/dev/null && return 0
import json, sys
path, value = sys.argv[1], sys.argv[2]
try:
    with open(path, encoding="utf-8") as handle:
        data = json.load(handle)
except Exception:
    data = {}
if not isinstance(data, dict):
    raise SystemExit(1)
data["autoMemoryDirectory"] = value
with open(path, "w", encoding="utf-8") as handle:
    json.dump(data, handle, indent=2)
    handle.write("\n")
PY
  return 1
}

current="$(read_setting)"
previous=""
[ -f "$record" ] && previous="$(head -1 "$record" 2>/dev/null || true)"

if [ "$current" = "$memory_dir" ]; then
  # Already routed. Keep the ownership record honest for a vault that was routed by an older
  # install, or by a copy of this plugin whose data directory has since been cleared.
  if [ "$previous" != "$memory_dir" ]; then
    mkdir -p "$record_dir" 2>/dev/null && printf '%s\n' "$memory_dir" >"$record" 2>/dev/null || true
  fi
  printf '%s\n' "$memory_dir"
  exit 0
fi

if [ -n "$current" ] && [ "$current" != "$previous" ]; then
  memvault_warn "$settings already routes auto-memory to $current, which this plugin did not" \
    "write — leaving it alone. Delete the key to let the plugin manage it."
  printf '%s\n' "$current"
  exit 0
fi

if ! write_setting "$memory_dir"; then
  memvault_warn "could not write autoMemoryDirectory into $settings" \
    "(needs jq or python3) — auto-memory not routed."
  exit 0
fi

mkdir -p "$record_dir" 2>/dev/null && printf '%s\n' "$memory_dir" >"$record" 2>/dev/null || true
memvault_warn "routed auto-memory for $project_name → $memory_dir." \
  "It takes effect from the next session in this project; this one still writes where it did before."
printf '%s\n' "$memory_dir"
exit 0
