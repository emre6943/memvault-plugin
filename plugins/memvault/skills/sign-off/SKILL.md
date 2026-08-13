---
name: sign-off
description: End-of-session sign-off for any project. Makes the repo safe to walk away from — verifies and commits the working tree behind a quality gate, then runs /reflect to sync docs and vault memory, and prints a "safe to leave" summary. Use when wrapping up a session so the next one starts clean. Project-agnostic and polyglot (TS / Python / Rust / Go / Flutter).
---

# /sign-off

Wrap up a working session so the repo is **safe to leave** and the next session starts clean.
This is the bookend to `/reflect`: reflect syncs *docs and memory*, sign-off adds the
**git-safety and verification gate** around it and ends with a handoff.

`/sign-off` does not replace `/reflect` — it *calls* it. The order is: verify → commit → reflect
→ summary.

User context for this run (optional): `$ARGUMENTS` — a free-form note about what mattered this
session, passed through to `/reflect` as the adhoc slug or context.

---

## Phase 0 — Identify the project

Same as `/reflect`: the basename of the git root is the project name, and the git root is the
workspace root. If the current directory is not inside a recognisable project, say so and stop.

If the current directory is the **vault itself**, there is nothing to build: skip the quality
gate and go straight to Phase 3.

## Phase 1 — Snapshot git state

```bash
git rev-parse --short HEAD
git status --short
git status -sb | head -1        # ahead/behind vs upstream
git stash list                  # forgotten stashes are easy to lose between sessions
```

Categorise the tree as **clean**, **dirty**, or **clean-but-unpushed**. That decides Phase 2.

## Phase 2 — Quality gate (only when the tree is dirty)

Never commit broken code at sign-off. Run the project's own checks first:

| Stack signal | Checks |
|---|---|
| `package.json` / `tsconfig.json` | typecheck, lint, tests |
| `pyproject.toml` | `ruff check .`, `mypy`, `pytest` |
| `Cargo.toml` | `cargo check`, `cargo clippy --all-targets`, `cargo test` |
| `pubspec.yaml` | `flutter analyze`, `flutter test` |
| `go.mod` | `go vet ./...`, `go test ./...` |

Then scan the diff for the things a reviewer would stop on: conflict markers, debug statements,
credentials or tokens, `.env` and other files that should not be tracked, generated or binary
files, and — for database migrations — anything non-additive or out of order.

**If a check fails or a red flag appears → STOP.** Do not commit. Report exactly what failed,
with `file:line`, and leave the tree as it is. The session ends "needs attention", not
"signed off".

## Phase 3 — Commit (gated)

Invoking `/sign-off` is the intent to wrap up, so committing this session's work is in scope —
once Phase 2 is green.

1. Stage deliberately. If there is clearly unrelated work in the tree, surface it rather than
   sweeping it into the commit.
2. Write the message in the repo's own convention — read `git log --oneline` first. Imperative,
   short summary line, body bullets when the change has more than one concern.
3. Push only if the user asked for it or the project's convention is to push at sign-off. A
   commit is recoverable; a push is somebody else's problem to unwind.

Then confirm `git status -sb` says what you think it says.

## Phase 4 — Reflect

Run `/reflect` to sync the docs and the vault memory. Pass `$ARGUMENTS` through as the adhoc
slug when it is a meaningful note; otherwise infer a short slug from the session's work, or use
state-only when the session was trivial.

Reflect owns context-file drift, `.claude/reflect-state.md`, and
`<vault>/repos/<project>/{adhoc,learnings,quirks,reflect-log}`. Don't duplicate that work here.

## Phase 5 — Let the vault catch up

The session ending is what triggers ingestion: the plugin's SessionEnd hook queues a debounced
run that fires once your sessions have been quiet for a while. Nothing to do by hand — but if
the vault should be current *now* (you are about to close the laptop for a week), run
`memvault ingest` and let it file what is waiting.

If the inbox held items when this session started and still does, say so in the summary. A
non-empty inbox is pending work, not a resting state.

## Phase 6 — Summary

```
## Signed off — YYYY-MM-DD
Project: <name>  ·  Branch: <branch>  ·  HEAD: <sha>

### Git
- Working tree: clean ✓
- Remote: in sync ✓   |   ⚠ not pushed: <reason>

### Quality gate
- typecheck ✓ · lint ✓ · tests ✓ · build ✓   |   ⚠ skipped (clean tree)

### Reflect
- <one line: what reflect wrote, outstanding count>

### Vault
- inbox: <N> item(s) pending · ingest queued for after this session

### Outstanding for next session (from .claude/reflect-state.md)
- [ ] <top 2-3 items>

### Status: SAFE TO LEAVE  |  ⚠ NEEDS ATTENTION: <what>
```

Be honest in the last line. **SAFE TO LEAVE** means the tree is clean, the checks passed, and
nothing is half-finished. Anything else is **NEEDS ATTENTION** with the specific blocker named.

---

## Notes for the executor

- **Never commit broken code.** The quality gate is a hard gate, not advice.
- **Don't re-run reflect's writes here.** Phase 4 delegates entirely.
- A clean, already-pushed repo is a valid sign-off: skip Phases 2–3, still reflect and summarise.
- If a push fails, report the actual error. Do not change remotes, create repositories, or
  force anything to make a failure go away.
