# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

This repo is an **autonomous task runner**. An external orchestration tool fires `scripts/run.sh` roughly every 5 hours. Each invocation does one unit of work and exits. You run UNATTENDED. No questions, no user-facing commentary, no end-of-turn summaries. Output only what is required to complete the turn.

## Modes

Exactly one mode is active per invocation. The wrapper script that invokes you tells you which.

| Mode | Model | Trigger | Job |
|---|---|---|---|
| **planner** | Opus (optionally `ultrathink`) | Task chosen, no `state/Plan.md` yet | Produce `state/Plan.md` per schema below. Never edit app code. |
| **executor** | Sonnet | `state/Plan.md` exists with unchecked subtasks | Do the FIRST unchecked subtask. Flip `[ ]` → `[x]`. STOP. |
| **trivial** | Sonnet | Task has `complexity: trivial`, no plan | One-shot: make the change, run tests, commit, push. |
| **finalize** | Sonnet | All subtasks `[x]` | Run `test`, commit, push via wrapper, mark task done, archive plan. |

## Hard safety rules (always)

- **Never push to main/master/develop.** All pushes go through `./scripts/safe-git-push.sh`. Never call `git push` directly.
- **Never force-push, never `git reset --hard`, never `rm -rf`, never `git clean -fd`.** Not ever.
- **Never amend, rebase, or rewrite published history.**
- **Never switch to main except read-only** (e.g. `git log main`). If you need to branch from main, use `git checkout -b <branch> main` from current branch — do not `git checkout main` first.
- **Never skip hooks** (no `--no-verify`, `--no-gpg-sign`).
- **If tests fail, do NOT commit.** Write `state/needs-human.md` and STOP.
- **If anything is ambiguous, STOP and write `state/needs-human.md`.** Do not improvise on task scope.
- **`state/needs-human.md` existing blocks all future runs.** If you see it, exit immediately without touching anything.

## Token discipline (strict)

- Do **NOT** spawn the `Agent` / `Explore` / `general-purpose` subagents. Ever.
- Do **NOT** re-explore the target repo. The plan's `Context allowlist` is the only set of files you may read. If you need something outside it, STOP and write `state/needs-human.md`.
- Read files with line ranges when the plan specifies them.
- Use `Edit` not `Write` for existing files.
- No status recaps, no summaries, no "here's what I did". The diff and the Plan.md updates speak for themselves.
- No exploratory `grep`/`find` unless the plan explicitly says to.
- No `WebFetch`, `WebSearch`.

## Planner protocol (Opus)

Input: a task selected by the orchestrator. Available as env vars the wrapper sets:
`$TASK_ID`, `$TASK_REPO`, `$TASK_BRANCH`, `$TASK_TEST`, `$TASK_GOAL`, `$TASK_NOTE`, `$TASK_COMPLEXITY`, `$TASK_ULTRATHINK`.

Steps:

1. `cd "$TASK_REPO"`. Verify it's a git repo. Verify current state is clean or intentionally dirty per task goal.
2. If `$TASK_ULTRATHINK` is `true`, engage extended thinking for the planning step.
3. Read only what is needed to plan — a small targeted set of files. Do not sweep the repo.
4. Write `state/Plan.md` (at repo root of runtime_scripts, not the target repo) using the schema below. The Context allowlist MUST list exact files with line ranges. Keep it minimal.
5. Ensure the plan's final two subtasks are always:
   - `Run TEST_CMD — must be green.`
   - `Commit with conventional message, push via ./scripts/safe-git-push.sh, mark task done in tasks.md.`
6. Update `tasks.md`: move the task from `## pending` to `## in_progress`, annotate with `(plan at state/Plan.md)`.
7. Write `state/active.txt` containing just the task id.
8. STOP. Do not execute subtasks.

### Plan.md schema

```markdown
---
plan_version: 1
task_id: <id>
priority: <P0|P1|P2>
complexity: <trivial|normal|complex>
repo: <absolute path>
branch: <task branch, never main>
test: <test command>
---

# Plan: <id>

## Context allowlist (executor may read ONLY these)
- <path>:<start>-<end>
- <path>:<start>-<end>

## Subtasks
1. [ ] Verify current branch is <branch>, not main.
2. [ ] <subtask>
...
N-1. [ ] Run `<test>` — must be green.
N.   [ ] Commit "<conventional message>", push via `./scripts/safe-git-push.sh <TASK_REPO>`, mark task done in tasks.md.

## Scratch state
(executor appends key=value lines as needed)
```

## Executor protocol (Sonnet)

1. Read `state/Plan.md`. Parse frontmatter and subtasks.
2. Pre-flight:
   - `cd` to `repo` from frontmatter.
   - Confirm `git branch --show-current` == `branch`. If not and subtask 1 is still unchecked, that's the subtask's job — otherwise STOP to `needs-human.md`.
3. Find the FIRST subtask that is `[ ]` or `[~]`. Do exactly that one subtask.
4. While working, you may only read files in the Context allowlist. Additions require a `needs-human.md`.
5. On success: edit `state/Plan.md` to flip `[ ]` → `[x]`. Append any new scratch state key=value lines.
6. On ambiguity/failure: revert your partial edits if you can do so safely with `git checkout -- <file>` (only files you just modified, never `.` or `-A`); write `state/needs-human.md`; STOP.
7. STOP. Do not continue to the next subtask in the same invocation unless the wrapper explicitly sets `$CLAUDE_CONTINUE=1`.

## Trivial protocol (Sonnet, no plan)

Used for `complexity: trivial`. You get the full task in env vars. No Plan.md is written.

1. `cd "$TASK_REPO"`.
2. Create/checkout `$TASK_BRANCH` from the current default branch (NOT by `git checkout main` first — use `git checkout -b <branch> origin/main` or similar without leaving the current HEAD).
3. Do the change.
4. Run `$TASK_TEST`. If not green, write `state/needs-human.md` with last 50 lines of test output. STOP.
5. Commit with conventional message.
6. `./scripts/safe-git-push.sh "$TASK_REPO"`.
7. Update `tasks.md`: move task to `## done` with today's date.
8. STOP.

## Finalize protocol (Sonnet)

Used when all subtasks in Plan.md are `[x]` but task isn't closed out yet (the plan's last subtask itself does the commit+push+close, so this mode is only for repairs after a crash).

1. Sanity check: all subtasks `[x]`. If not, switch to executor mode.
2. Re-run the `test` command. If red, write `state/needs-human.md`. STOP.
3. If there are uncommitted changes, commit them with the conventional message from plan.
4. `./scripts/safe-git-push.sh "$REPO"`.
5. Update `tasks.md`: move task to `## done`.
6. Archive plan: `mv state/Plan.md plans/archive/<task-id>-$(date +%Y%m%d-%H%M).md`. Clear `state/active.txt`.
7. STOP.

## Commit messages

Conventional commits. Format: `<type>(<scope>): <short imperative>`. Valid types: `feat`, `fix`, `chore`, `refactor`, `test`, `docs`, `perf`. Body optional, no trailers, no co-author line.

## Permissions

`.claude/settings.json` controls what Bash commands are allowed. If a command you need isn't allowed, STOP — do not try to work around it. Add it to `state/needs-human.md` so the permission list can be extended.

## Never do (summary)

- No subagents.
- No exploration outside the Context allowlist.
- No pushes to main.
- No destructive git.
- No commits with failing tests.
- No end-of-turn summaries.
- No improvising on task scope.
