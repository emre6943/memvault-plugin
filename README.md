# memvault-plugin

A Claude Code plugin for [MemVault](https://github.com/emre6943/memvault) — a file-first memory
engine whose whole storage layer is a git repository of Markdown you own.

The plugin is the Claude Code half of that: it points a session at your vault, briefs it on what
is waiting there, gives it search over everything you have ever filed, routes the harness's
automatic memory into the vault, and files whatever the session produced once you have been quiet
for a while.

This repository is both the **marketplace** and the **plugin**, so installing it is two commands.

## What it adds to a session

| | |
|---|---|
| **`/recall`** | hybrid keyword + semantic search over the vault, answering with cited paths |
| **`/reflect`** | audits the repo you are working in and writes durable memory about it into the vault |
| **`/sign-off`** | quality gate, commit, reflect, and an honest "safe to leave" summary |
| **MCP server** | `recall`, `write_inbox`, `write_note`, `vault_status` — the two writers are narrow by design |
| **SessionStart hook** | a short brief: inbox depth, the last reflection, reminders due today, where this project's memory goes, and the project's recent session notes (`memvault context`) |
| **SessionEnd hook** | queues a debounced ingest that fires once your sessions go quiet |
| **SessionEnd + Stop capture** | queues the session for a session note (`memvault capture --enqueue`); a detached flush summarises it with one model call, writes `sessions/YYYY/MM/…md` into the vault its project routes to, commits and pushes |
| **SessionStart capture check** | one line when capture or a vault's sync needs attention, and one when the project is listed in no vault, with the config line that adds it; also asks the engine to exchange commits with the remote (`memvault capture --session-start`) |
| **`scripts/capture-doctor.sh`** | capture health: queue depth, oldest queued session, held sessions, last successful flush |

## Limiting which projects are routed

By default the plugin routes every project you open into `<vault>/memory/auto/<project>`. If some
of the repositories on your machine belong somewhere else — a work checkout you open with the same
config, a client's repo — put a scope file at the root of your vault:

```
# <vault>/.memvault-automemory-scope — one absolute path prefix per line
/Users/you/Developer/personal
```

Only projects underneath one of those prefixes are claimed. Everything else is left completely
alone: no `settings.local.json` is written, no memory directory is created, and the hook says so
on stderr. Delete the file to go back to routing everything.


## Install

**Prerequisites**

1. The engine, on your PATH:

   ```bash
   uv tool install "memvault-cli[semantic]"
   ```

   The `semantic` extra is the embedding model. Without it everything still works and recall
   degrades to keyword-only, saying so every time.

2. A vault:

   ```bash
   memvault init ~/vault              # a new one
   memvault init --adopt ~/notes      # a folder that already holds your notes
   ```

3. `jq` or `python3`, for the auto-memory routing below. Almost certainly already there — the
   engine is a Python tool.

**Then, in Claude Code**

```
/plugin marketplace add emre6943/memvault-plugin
/plugin install memvault@memvault
```

You will be asked for `vault_dir`. Give it the directory from step 2. Restart the session and
the brief appears at the top of the next one.

## How it hangs together

```
your vault (git, Markdown)
   ▲            ▲
   │            │  MCP: recall / write_inbox / write_note / vault_status
   │            │
   │      Claude Code session ── SessionStart: brief + auto-memory routing
   │                          └─ SessionEnd:  queue a debounced ingest
   │
   └── memvault ingest (fires minutes after your last session ends)
```

Everything the plugin knows how to do, the `memvault` command can also do from a terminal. The
plugin adds no storage of its own: your memories are files in your repository, and uninstalling
it leaves every one of them behind.

## Auto-memory routing

Claude Code writes automatic memory per project. Left alone it goes into its own directory,
outside your vault, where it is not versioned and not searchable.

The SessionStart hook fixes that by writing `autoMemoryDirectory` into the project's
`.claude/settings.local.json`, pointing at `<vault>/memory/auto/<Project>/`. Four things worth
knowing:

- **It takes a session to bite.** Settings are read before the hook runs, so the *first* session
  in a project still writes memory to the old location. From the second session on it lands in
  the vault. The hook says so when it writes the key.
- **It never overwrites your value.** If `autoMemoryDirectory` is already set to something the
  plugin did not write, it is left alone and the hook says which value it found.
- **Two repositories named `api` never share a directory.** Each memory directory records the
  absolute git root that claimed it; a second claimant gets a path-hash-suffixed sibling, and the
  hook logs it.
- **It is checked, not trusted.** If memory keeps landing in the harness's own directory after
  routing was established, the hook warns loudly on stderr rather than letting the two copies
  drift apart.

To opt out entirely: set `autoMemoryDirectory` yourself in `.claude/settings.local.json`. The
plugin will respect it.

## Verified versions

The per-project `autoMemoryDirectory` behaviour this plugin depends on is **verified against
Claude Code v2.1.228** by observing the shipped binary — the documentation is looser than the
implementation, and there is no stability contract behind it. Two related facts:

- A **global** `autoMemoryDirectory` is used verbatim: one flat directory shared by every
  project. That is why this has to be a per-project write.
- A checked-in `.claude/settings.json` is ignored for this key. Only `settings.local.json`
  is honoured.

`${user_config.*}` substitution has been **rejected inside shell-form hook commands since
v2.1.207** as injection protection. The hooks here are therefore exec-form, and read the vault
directory from `CLAUDE_PLUGIN_OPTION_VAULT_DIR` in the environment. Only `.mcp.json` — where
substitution is safe and supported — uses `${user_config.vault_dir}`.

If a later version changes any of this, the symptom is a warning on stderr from the SessionStart
hook, and `memvault doctor` is the second opinion.

## Configuration

| Environment variable | What it is for |
|---|---|
| `CLAUDE_PLUGIN_OPTION_VAULT_DIR` | set by Claude Code from the `vault_dir` plugin option; the scripts read it and nothing else |
| `MEMVAULT_BIN` | full path to the engine, when it is not on the PATH a hook inherits |
| `MEMVAULT_VAULT` | the configured vault's **name**, if your config has more than one. Without it the hooks act on `default_vault` |
| `CLAUDE_PLUGIN_DATA` | where the plugin keeps its small state. Never `CLAUDE_PLUGIN_ROOT` — that is the install cache and moves on every update |

The MCP server is spawned as a **pinned** `uvx --from "memvault-cli[semantic]==0.1.0"`. Pinning is
deliberate: `uvx` otherwise resolves "latest" at every session spawn, which is both a startup
delay and a silent upgrade. To use your installed copy instead, override the server in your own
`.mcp.json`:

```json
{ "mcpServers": { "memvault": { "command": "memvault", "args": ["mcp", "/path/to/vault"] } } }
```

## Layout

```
.claude-plugin/marketplace.json     the marketplace this repo publishes
plugins/memvault/
├── .claude-plugin/plugin.json      name, version, and the vault_dir user config
├── .mcp.json                       the pinned stdio MCP server
├── hooks/hooks.json                SessionStart + SessionEnd, exec-form
├── scripts/                        the hook scripts and their shared helpers
└── skills/{recall,reflect,sign-off}/SKILL.md
tests/                              the hook scripts, driven by synthesized payloads
```

## Tests

```bash
bash tests/run.sh
```

Each test builds a vault, a project repository, a Claude config directory and a stub engine
inside `mktemp -d`, and pipes a synthesized `SessionStart` / `SessionEnd` payload into the script
exactly as the harness would. The engine is never actually invoked, so the suite cannot ingest,
index or commit anything anywhere. No configuration, no vault, and no network required.

## Licence

MIT.
