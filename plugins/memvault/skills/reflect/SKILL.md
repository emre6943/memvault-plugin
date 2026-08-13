---
name: reflect
description: Session reflection for any project. Audits the working repo's own context files (CLAUDE.md, AGENTS.md, agents, doc drift) and writes durable memory about the project into your vault (repos/<name>/ learnings, quirks, reflect-log, adhoc notes). Use when a session had something worth remembering — fixes, decisions, surprises, drift, or finished work. Project-agnostic and polyglot (TS / Python / Rust / Go / Flutter).
---

# /reflect

Audit the working repo against its own context files, capture what changed since the last
reflection, and update **both layers of memory** in one pass:

1. **In-repo** — fix `CLAUDE.md` / `AGENTS.md` / agent drift, surgically, and write
   `.claude/reflect-state.md`.
2. **The vault** — write `repos/<project>/adhoc/<date>-<slug>.md`, append to `learnings.md`,
   `quirks.md` and `reflect-log.md`.

User context for this run (optional): `$ARGUMENTS`

> This is not `memvault reflect`. That is the engine's weekly curation pass over filed
> material; this is a session-scoped audit of the repo you are working in. They write to
> different places and neither replaces the other.

---

## Phase 0 — Locate the vault

The vault is the directory the plugin was configured with. Find it, in this order:

1. `$CLAUDE_PLUGIN_OPTION_VAULT_DIR`, when it is set in the environment.
2. The vault path stated in this session's MemVault brief.
3. `memvault doctor`, which prints `vault '<name>' at <path>`.

If none of those answer, stop and say so: this skill writes memory, and writing it into a
guessed directory is worse than not writing it.

## Phase 1 — Identify the project

The project name is the **basename of the git root** of the current working directory
(`git rev-parse --show-toplevel`). That is the same rule the plugin uses to route auto-memory,
so both layers land under the same name.

Not a git repository? Use the directory's own basename and say so in the summary — memory for a
directory nothing versions is memory with no history behind it.

The **workspace root** is the project's own root, not the directory you happen to be in. In a
monorepo, a session in `services/api/src` reflects on the whole repo; sub-packages are inside it.

If `<vault>/repos/<project>/` does not exist, **bootstrap it**: create `learnings.md`,
`quirks.md`, `reflect-log.md` and `adhoc/`, each with a one-line heading naming the project.
Note "bootstrapped repos/<project>/" in the summary.

## Phase 2 — Load reflection state

Read `<repo-root>/.claude/reflect-state.md` if it exists. Extract the last commit, the last
reflection date, and the outstanding issues (carry them forward, but verify each against the
current state — some will have been resolved since).

No file means this is the **first reflection** for this project. Say so: the first run produces
a baseline rather than a delta.

## Phase 3 — Detect session shape

Ask **one** question:

> "What's this reflection for?
>  1. Adhoc — give a short slug (e.g. `fix-postgres-port`)
>  2. State-only — just bump the state file, no narrative"

If `$ARGUMENTS` obviously contains a slug, infer adhoc mode without asking.

State-only mode skips most of Phase 7 — only the state file and a one-line `reflect-log.md`
entry are written.

## Phase 4 — Core audit (always runs)

### 4.1 Git delta

```bash
git rev-parse --short HEAD
git log <last-commit>..HEAD --oneline --stat   # or `git log -20 --oneline --stat` on a first run
git status --short
```

Categorise the changed files (server, frontend, mobile, config, database, docs, scripts, tests,
other) and note anything uncommitted.

### 4.2 Walk every context file

From the current directory **up** to the workspace root, read every `CLAUDE.md` and `AGENTS.md`.
Cross-check their claims against reality:

- **Commands** — every command mentioned exists in `package.json` scripts, `pyproject.toml`,
  `Cargo.toml`, `Makefile`, `pubspec.yaml`, or as a script file. Flag missing or renamed.
- **File-tree mentions** — every directory or key file mentioned still exists.
- **Versions** — pinned versions in prose still match the manifests. Flag major bumps.
- **Services and ports** — cross-check against `docker-compose*.yml`.
- **MCP servers** — cross-check any list against the project's MCP config.
- **Deploy target** — cross-check against `Dockerfile*`, CI workflows, deploy configs.

**Auto-fix rule:** the deepest (repo-level) context file gets scoped, surgical fixes — replace
the exact line or row, never rewrite the file. Higher-level files are only auto-fixed when the
change is clearly cross-cutting; otherwise surface them as "needs human review".

### 4.3 Audit `.claude/agents/` (if present)

For each agent file: do referenced paths still exist, are referenced MCP servers still
configured, does the description still match the architecture? Flag mismatches and **surface
rather than edit** — agents are too sensitive to silent rewrites.

### 4.4 New TODOs

In the files changed since the last reflection, list TODO/FIXME/XXX/HACK markers that are **new**
in this delta. Not every marker in the repo.

## Phase 5 — Stack checks

For each signal present, run the check and surface failures. Failures never block the
reflection — they become outstanding issues.

| Signal | Check |
|---|---|
| `package.json` / `tsconfig.json` | typecheck, lint, tests (whichever scripts exist) |
| `pyproject.toml` | `ruff check .`, `mypy`, `pytest` (whichever are configured) |
| `Cargo.toml` | `cargo check`, `cargo clippy --all-targets` |
| `pubspec.yaml` | `flutter analyze` |
| `go.mod` | `go vet ./...`, `go test ./...` |
| `.env.example` | env vars named in the context files still match the file |

## Phase 6 — Extras hook

Walk from the current directory up to the workspace root. For every `.claude/reflect-extras.md`
found, read it and execute its instructions as extra audit steps, workspace-level first. That
file is where a project keeps the deep checks this generic skill cannot know about.

## Phase 7 — Synthesise, then apply

Before writing anything, print the plan:

```
IN-REPO updates (will be applied):
- <path>: <surgical change>

VAULT updates (will be applied):
- <path>: <change>

OUTSTANDING ISSUES (carried forward):
- <issue>

NEEDS HUMAN REVIEW (surfaced, not auto-fixed):
- <issue>
```

Then apply the **vault** updates first, and the in-repo state file last, so a crash mid-run
leaves a state file that still points at the previous run and a re-run is safe.

### 7.1 Adhoc note (adhoc mode)

`<vault>/repos/<project>/adhoc/<YYYY-MM-DD>-<slug>.md`:

```markdown
# <YYYY-MM-DD> — <slug>

**Project:** <name>
**Branch:** <branch>
**Commits:** <range>

## What happened
<1-3 sentences>

## What I did
- <step or change>

## What I learned
- <takeaway>

## Follow-ups
- [ ] <item>
```

### 7.2 `learnings.md` (when there is a real one)

```markdown
## YYYY-MM-DD — <one-line summary>
- Context: adhoc:<slug>
- Takeaway: <what is now known>
```

### 7.3 `quirks.md` (when something surprised you)

```markdown
## <short title>
- Symptom: <what looks wrong>
- Cause: <what is actually happening>
- First seen: YYYY-MM-DD (adhoc:<slug>)
```

If the gotcha is repo-truth — anyone working on this repo would benefit — promote it to the
repo's own `CLAUDE.md` instead of, or as well as, writing it here.

### 7.4 `reflect-log.md` (every run)

Newest entries on top:

```markdown
## YYYY-MM-DD — <one-line summary>
- Commits: <a>..<b> (<N> commits)
- Trigger: adhoc:<slug> | state-only
- In-repo updates: <files>
- Vault updates: <files>
- Deferred: <items left outstanding>
```

For a state-only run with no commits, one line is the whole entry.

### 7.5 Commit the vault

Everything this run wrote under `<vault>/repos/<project>/` is committed **here**, in the vault
repo, because nothing else commits it — and curated memory left uncommitted is both unbacked-up
and in the way of the engine's own passes, which refuse to run over a dirty tree.

1. Read the diff first (`git -C <vault> status --short`, `git -C <vault> diff -- repos/`).
   Never blanket-commit.
2. **Verify append-only.** `learnings.md`, `quirks.md` and `reflect-log.md` only ever grow. A
   diff that removes lines from one of them is a bug in whatever wrote it: surface it and stop.
3. One commit per project directory, so the history reads per project.
4. Show the proposed message and commit on approval. Pushing is the vault's own business — this
   skill does not push, and the engine never does either.

Anything in the vault that is not this run's curated memory is not yours to commit. Say so and
leave it.

### 7.6 Auto-memory

The plugin routes this project's auto-memory into `<vault>/memory/auto/<project>/` through
`.claude/settings.local.json`. If that directory has uncommitted changes, commit them in their
own commit — never mixed with curated memory or with code.

If the SessionStart hook warned about divergence, deal with it now rather than carrying it: it
means memories are still being written outside the vault.

## Phase 8 — In-repo updates (last)

1. Surgical edits to `CLAUDE.md` / `AGENTS.md` per 4.2.
2. Agent files only on explicit approval.
3. **Write `<repo-root>/.claude/reflect-state.md` last:**

```markdown
# Reflection State (managed by /reflect)

Do NOT edit manually.

## Last Reflection
- Date: YYYY-MM-DD
- Commit: <short-sha> (note any uncommitted changes)
- Branch: <branch>
- Trigger: adhoc:<slug> | state-only

## Outstanding Issues
- [ ] <actionable item carried from prior runs and still unresolved>
- [ ] <new item from this run>
```

**Anti-bloat rules.** Prune before writing: verify each carried issue against the repo and drop
what is done. Re-route misfiled state — topic knowledge belongs in the vault, date-gated
follow-ups belong in the vault's `reminders.md`, session history belongs in `reflect-log.md`.
A reflect-state past ~50 lines is a signal something is filed in the wrong place.

## Phase 9 — Summary

```
## Reflection — YYYY-MM-DD
Project: <name>  ·  Branch: <branch>  ·  Trigger: <trigger>

### Found drift
- <bullet>

### Fixed in-repo
- <file>: <change>

### Wrote to the vault
- <file>: <change>

### Outstanding (in .claude/reflect-state.md)
- [ ] <item>

### Needs human review (not auto-fixed)
- <item>
```

---

## When the working directory is the vault itself

The audit still applies — a vault has its own `CLAUDE.md`, and it drifts like anything else —
but there is no separate project layer. Write adhoc notes and learnings under
`repos/<vault-name>/`, apply in-repo fixes to the vault's own files, and keep the state file at
`<vault>/.claude/reflect-state.md`.

## Notes for the executor

- **Never destructive.** `learnings.md`, `quirks.md`, `reflect-log.md` are append-only. Context
  file edits are surgical, one section at a time. Agent files are surface-don't-edit by default.
- **Never skip the synthesis.** Always show what you intend to write before writing it.
- **Empty entries are noise.** Don't append "no learnings this session". Skip the section.
- **Dates are `YYYY-MM-DD`**, and one run uses one date across every file it touches.
- **Prefer surgical edits** over rewriting a file that already exists.
- Follow the repo's own commit conventions — read `git log --oneline` before writing a message.
- If `$ARGUMENTS` carries free-form notes about the session, they are hints about what to
  capture. Use them in the synthesis.
