# Autonomous Claude Code Task Runner — Design

## 1. Goals

Run specific updates across multiple repos without user attention. An external AI
orchestration tool can trigger shell scripts on a schedule; those scripts invoke
Claude Code, which picks up queued tasks, plans them, executes them, and closes
them out — all within the constraints of the Claude Pro plan (per-session + weekly
limits). Token consumption must be aggressively minimized.

Explicit requirements from the user:

1. Tasks are queued in a file. No interactive input.
2. Opus plans (with optional `ultrathink`). Sonnet executes.
3. Ultra-minimal tokens on execution.
4. When a session limit approaches, compact state into a file and resume after
   the reset window with minimal token cost.
5. Push policy: may push to task branch, never to `main` / protected branches.
6. Priority per task, and `ultrathink` is a per-task flag (small tasks bypass it).
7. "Done" = green tests + commit (+ push to the task branch).
8. External orchestrator fires roughly every 5 hours.

## 2. Guiding design decisions

1. **Three invocation modes, not one long session.** Each `claude` call does one
   unit of work and exits. State lives on disk. This avoids fragile
   session-resumption across rate-limit boundaries.
2. **Files are the source of truth, not conversation history.** Claude reloads
   only what it needs per invocation — no cumulative context bloat, no expensive
   re-exploration.
3. **External orchestrator handles scheduling; Claude handles one turn of work.**
   Cooldowns, retries, cron logic live in shell scripts. Claude is a pure function
   of its inputs (tasks.md, Plan.md, env).
4. **Subtask-level checkpointing, not token-counting.** Claude cannot reliably
   introspect remaining session budget. Instead, `state/Plan.md` is updated after
   each subtask so a process killed mid-flight resumes from the last completed
   subtask on the next invocation — zero data loss.
5. **One task = one branch.** Isolates failures. Orchestrator decides when to
   merge (user does it manually, by default — the runner never touches main).
6. **Every-5-hour cadence aligns with Pro's session reset window.** Simplifies
   budget gating: one invocation per window, mtime of the last log file is the
   gate.

## 3. High-level architecture

```
┌─────────────────────────────────────────────────────────────────┐
│ External orchestrator (user's AI tool / cron)                   │
│   fires scripts/run.sh on a cadence (~every 5h)                 │
└─────────────────────┬───────────────────────────────────────────┘
                      │
                      ▼
          ┌───────────────────────┐
          │  scripts/run.sh        │
          │  ─ safety gates        │
          │  ─ session-reset gate  │
          │  ─ weekly budget gate  │
          │  ─ dispatch            │
          └────────┬──────────────┘
                   │
        ┌──────────┼─────────────────────┬────────────────────────┐
        │          │                     │                        │
        ▼          ▼                     ▼                        ▼
  plan exists?  plan fully [x]?   no plan, pick task       no task → exit 0
        │          │                     │
        ▼          ▼                     ├─ trivial → execute-trivial.sh
  execute.sh   finalize.sh               ├─ normal  → plan.sh (Opus)
  (Sonnet,     (Sonnet,                  └─ complex → plan.sh (Opus + ultrathink)
   1 subtask)   crash-recovery)
```

Every script above invokes `claude` at most once, with `--output-format stream-json`
logged to `logs/<task-id>-<mode>-<timestamp>.jsonl`.

## 4. Model routing

| Mode | Model | Extended thinking | Typical cost |
|---|---|---|---|
| Planner | `claude-opus-4-7` | `ultrathink` iff `complexity=complex && ultrathink=true` | Expensive (Opus ~5× weekly on Pro); runs ~1×/task |
| Executor | `claude-sonnet-4-6` | none | Cheap; runs ~N×/task (one per subtask) |
| Trivial | `claude-sonnet-4-6` | none | Cheap; runs 1×/task, no planning phase |
| Finalize | `claude-sonnet-4-6` | none | Cheap; runs 0–1×/task (only on crash recovery) |

Rationale:
- Opus only for planning (where deep reasoning pays off) and only when `ultrathink`
  is explicitly requested for the task. Small tasks plan with Opus without
  ultrathink; trivial tasks skip Opus entirely.
- Sonnet for every turn of execution — plans are prescriptive enough that Sonnet
  just follows them.

## 5. Task queue format (`tasks.md`)

Human-editable, greppable, one file for the whole queue:

```markdown
## pending

- [ ] id: <unique-id>
  priority: P0 | P1 | P2
  complexity: trivial | normal | complex
  ultrathink: true | false           # honored iff complexity == complex
  repo: <absolute path>
  branch: <task branch, NEVER protected>
  test: <test command, run from repo root>
  goal: |
    <what to do, 1-5 lines>
  note: |
    <optional constraints / context>

## in_progress

- [~] id: <id>  (plan at state/Plan.md)

## done

- [x] id: <id> (YYYY-MM-DD)
```

**Picking rule:** among `## pending` entries, lowest P-number first (P0 < P1 < P2);
ties broken by file order. `scripts/pick-next-task.sh` parses this and emits
shell-safe `TASK_*` env vars for the dispatcher.

**Field defaults** (so minimal task entries work):
- `priority`: `P9` (lowest)
- `complexity`: `normal`
- `ultrathink`: `false`
- `test`: `npm test`
- `note`: empty

## 6. Plan file format (`state/Plan.md`)

The planner (Opus) emits this. Executor and finalize read and update it.

```markdown
---
plan_version: 1
task_id: <id>
priority: <P0|P1|P2>
complexity: <trivial|normal|complex>
repo: <absolute path>
branch: <task branch>
test: <test command>
---

# Plan: <id>

## Context allowlist (executor may read ONLY these)
- <path>:<start-end>
- <path>:<start-end>

## Subtasks
1. [ ] Verify current branch is <branch>, not main.
2. [ ] <subtask>
...
N-1. [ ] Run `<test>` — must be green.
N.   [ ] Commit "<conventional message>", push via `./scripts/safe-git-push.sh <repo>`,
         mark task done in tasks.md.

## Scratch state
(key=value lines appended by executor)
```

Design points:

- **Context allowlist** is the hard boundary for the executor. It cannot read
  outside it without escalating via `state/needs-human.md`. This stops
  exploration drift, which is the biggest token sink.
- **Final two subtasks are fixed**: test-green and commit+push+close. This makes
  "done = green tests + commit" enforceable.
- **Subtask checklist is the checkpoint.** Every successful subtask flips
  `[ ]` → `[x]` before the invocation exits. A killed invocation leaves the
  checklist in a consistent state.
- **Scratch state** holds mutable variables (git shas, generated identifiers,
  discovered file paths) so a resuming invocation doesn't have to rediscover them.

## 7. Execution flow

### 7.1 Cold start (no active plan)

1. Orchestrator fires `scripts/run.sh`.
2. `run.sh` passes safety gates, reads `tasks.md`, picks top pending task.
3. Depending on `complexity`:
   - `trivial` → `execute-trivial.sh` (Sonnet one-shot).
   - `normal` / `complex` → `plan.sh` (Opus, ± ultrathink).
4. `plan.sh` writes `state/Plan.md`, `state/active.txt`, and flips the task in
   `tasks.md` from `## pending` to `## in_progress`. Exits without executing.

### 7.2 Warm start (plan exists, subtasks pending)

1. Orchestrator fires `scripts/run.sh`.
2. `state/Plan.md` exists with at least one `[ ]` subtask.
3. `run.sh` dispatches to `execute.sh`.
4. `execute.sh` (Sonnet) reads Plan.md, finds first `[ ]` subtask, does ONLY that
   one, flips to `[x]`, exits.
5. Repeats over subsequent scheduler firings until all subtasks are `[x]`. The
   last subtask is always the commit+push+close step, so on that run the task
   closes itself out.

By default one invocation = one subtask. Setting `CLAUDE_CONTINUE=1` loosens this
to "continue until done or must-stop," used when the orchestrator knows it has
full session budget available (e.g., a fresh 5h window with a simple task).

### 7.3 Finalize (crash recovery only)

If all subtasks are `[x]` but `state/Plan.md` still exists (e.g., executor
crashed between test-pass and tasks.md update), `run.sh` dispatches to
`finalize.sh`, which re-runs tests, commits any leftovers, pushes, moves the
task to `## done`, archives the plan to `plans/archive/<id>-<ts>.md`, and clears
`state/active.txt`.

### 7.4 Trivial flow

`execute-trivial.sh` (Sonnet, one invocation) does the whole thing:
1. `cd` to repo, create branch from `origin/main`.
2. Make the change per `goal`.
3. Run `test`.
4. If green: commit, push via `safe-git-push.sh`, mark task done in tasks.md.
5. If red: write `state/needs-human.md`, do not commit.

No `Plan.md` is created; the task moves directly from `## pending` to `## done`
(or `state/needs-human.md` is written).

## 8. Session-limit and budget handling

### 8.1 Pro plan constraints

- Rolling 5-hour session window (~45 messages on Pro).
- Weekly limit, with Opus counting roughly 5× Sonnet.

### 8.2 Strategy

1. **Cadence aligns to session window.** Orchestrator fires every ~5h. One
   invocation per window = one "burn." No mid-session rate-limit crossing in
   the common case.
2. **Session-reset gate in run.sh.** Before dispatching, `run.sh` checks
   `logs/` for any file with mtime within the last `MIN_GAP_MIN` minutes
   (default 290 = 4h50m). If found, skip — the session hasn't reset.
3. **Weekly budget gate.** Count log files in the last 7 days; if over
   `BUDGET_WEEKLY` (default 40), skip. Crude but effective for a v1.
4. **Subtask-level checkpoints handle the rare edge case** where a single
   subtask eats the session: the next run just resumes from the next unchecked
   subtask.
5. **Per-invocation `--max-turns`** caps turn count:
   - Planner: 15
   - Executor: 25
   - Trivial: 25
   - Finalize: 15
6. **No in-Claude self-introspection of token budget.** Too unreliable; we don't
   try. The orchestrator owns scheduling decisions.

### 8.3 "Compaction into Plan.md"

The user's original requirement was "compact context into Plan.md at 99% session
usage." The v1 design satisfies this implicitly: `Plan.md` IS the compacted
state, maintained incrementally. There is no costly end-of-session compaction
step. On resumption, the next invocation reads Plan.md (small, flat Markdown)
and continues. If Plan.md grows unwieldy (long `Scratch state` section), a
future `scripts/compact.sh` can run a tiny Sonnet invocation to re-summarize it —
not included in v1.

## 9. Safety model

### 9.1 Push policy (never to protected branches)

Defense in depth:

1. **CLAUDE.md hard rule:** all pushes go through `scripts/safe-git-push.sh`.
   Never call `git push` directly.
2. **`.claude/settings.json` denylist:** `Bash(git push*)` is denied. Claude
   cannot call raw `git push`.
3. **`safe-git-push.sh` refuses:**
   - Protected branches: `main`, `master`, `develop`, `release`, `release/*`,
     `prod`, `production`.
   - Any force flag: `-f`, `--force`, `--force-with-lease`.
   - Detached HEAD.
   - Missing `origin` remote.
4. **Plan.md pre-flight subtask #1 is always:** "Verify current branch is
   `<branch>`, not main." This catches branch-confusion before any change is
   made.

### 9.2 Destructive ops denylist

Settings.json denies: `git push*`, `git push --force*`, `git push -f*`,
`git reset --hard*`, `git clean -fd*`, `git clean -f*`, `git rebase*`,
`git commit --amend*`, `git commit --no-verify*`, `rm -rf*`, `rm -r *`,
`rm -f *`, `sudo*`, `curl *| sh*`, `curl *| bash*`, `wget *| sh*`,
`npm publish*`.

Also denied: `WebFetch`, `WebSearch`, `Agent` (subagents — expensive, ungoverned).

### 9.3 Escalation (`state/needs-human.md`)

Single-file global halt switch. Any mode may write it. `run.sh` checks for it
first and exits immediately if present. Human clears it by reading the file,
resolving the issue, and `rm state/needs-human.md`.

Triggers:
- Test failure.
- Ambiguous goal.
- File needed outside Context allowlist.
- Permission denied for a Bash command.
- Merge conflict or unexpected repo state.
- Current branch == protected when plan expected otherwise.

### 9.4 Concurrency guard

`state/run.lock/` directory (atomic mkdir) with cleanup via bash trap. Prevents
two `run.sh` invocations clobbering each other if the orchestrator fires twice.

### 9.5 "Done" definition

A task is considered done only when ALL of:
- All subtasks in Plan.md are `[x]` (or trivial path completed).
- Test command exited 0 in the same invocation.
- Commit was made.
- Push succeeded via `safe-git-push.sh`.
- Task moved to `## done` in tasks.md.

If any step fails, `state/needs-human.md` is written and no further state
changes happen.

## 10. Token-minimization contract

Encoded in `CLAUDE.md` and enforced by example:

| Rule | Mechanism |
|---|---|
| No subagents | `.claude/settings.json` denies `Agent`; CLAUDE.md rule |
| No exploratory reads | Context allowlist in Plan.md; escalation if insufficient |
| No web access | `WebFetch` / `WebSearch` denied |
| Line-ranged reads | Plan specifies `path:start-end`; CLAUDE.md rule |
| Edit over Write | CLAUDE.md rule |
| No end-of-turn summaries | CLAUDE.md rule |
| One subtask per invocation (default) | executor prompt |
| `--max-turns` caps | per-mode wrapper |
| No redundant file exploration at plan resume | Plan.md is self-contained |
| Opus only in planner | dispatch logic |
| Ultrathink only when flagged | planner prompt conditional |

## 11. File layout

```
runtime_scripts/
├── CLAUDE.md                 # Protocol — loaded every invocation
├── README.md                 # Human-facing quick start
├── docs/
│   └── design.md             # This document
├── tasks.md                  # Queue (human-edited)
├── .gitignore                # Ignores logs/, state transient files
├── .claude/
│   └── settings.json         # Permission allowlist / denylist
├── scripts/
│   ├── run.sh                # Orchestrator entry point
│   ├── pick-next-task.sh     # Parse tasks.md, emit top-priority task
│   ├── plan.sh               # Opus planner invocation
│   ├── execute.sh            # Sonnet executor invocation
│   ├── execute-trivial.sh    # Sonnet one-shot for trivial tasks
│   ├── finalize.sh           # Crash-recovery closeout
│   ├── safe-git-push.sh      # Push wrapper, refuses protected branches
│   └── dryrun.sh             # Plan-only for sanity-checking a task
├── state/
│   ├── README.md             # State-file reference
│   ├── active.txt            # Current task id (or empty)         [gitignored]
│   ├── Plan.md               # Live plan + checkpoint             [gitignored]
│   ├── needs-human.md        # Escalation signal — halts runs      [gitignored]
│   └── run.lock/             # Concurrency guard                   [gitignored]
├── plans/
│   └── archive/              # Completed plans, kept for audit
└── logs/                     # Per-invocation JSONL logs          [gitignored]
```

## 12. Prompt structure per mode

All mode prompts are constructed by shell wrappers. Each wrapper:
- Sets `CLAUDE_MODE=<mode>` env var.
- Passes `--model`, `--permission-mode acceptEdits`, `--output-format stream-json`,
  `--verbose`, `--max-turns <cap>`, `--add-dir <target-repo>`.
- Writes stdout+stderr to `logs/<task-id>-<mode>-<ts>.jsonl`.
- `exec`s Claude so the shell process is replaced (clean exit codes).

### 12.1 Planner prompt skeleton

```
You are in PLANNER mode. [ultrathink. ]Follow CLAUDE.md strictly.

Task:
  id: <TASK_ID>
  priority: <TASK_PRIORITY>
  complexity: <TASK_COMPLEXITY>
  repo: <TASK_REPO>
  branch: <TASK_BRANCH>
  test: <TASK_TEST>
  goal: | <TASK_GOAL>
  note: | <TASK_NOTE>

Produce state/Plan.md per schema. Move task in tasks.md from pending to in_progress.
Write state/active.txt. Do NOT execute any subtasks. STOP.
```

`[ultrathink. ]` is injected iff `complexity=complex && ultrathink=true`.

### 12.2 Executor prompt skeleton

```
You are in EXECUTOR mode. Follow CLAUDE.md strictly.

Read state/Plan.md. Find the first [ ] or [~] subtask.
<Do exactly ONE subtask, then STOP | You may do multiple subtasks sequentially>.

Constraints:
- Read ONLY files in the Context allowlist.
- On ambiguity or out-of-scope need, write state/needs-human.md and STOP.
- Flip [ ] → [x] on success.
- Never push to main. Use ./scripts/safe-git-push.sh.
```

### 12.3 Trivial prompt skeleton

```
You are in TRIVIAL mode. Follow CLAUDE.md strictly. One-shot execution.

Task: <fields as in planner>

Steps:
1. cd to repo. Branch from origin/main.
2. Make the change.
3. Run test. If red → needs-human.md, STOP. Do NOT commit.
4. If green: commit + safe-git-push.sh + mark done in tasks.md.
5. STOP.
```

### 12.4 Finalize prompt skeleton

```
You are in FINALIZE mode. All subtasks are [x] but task not closed (crash recovery).

1. Verify all [x]. If any [ ]/[~], STOP (don't switch modes).
2. cd to repo, verify branch.
3. Re-run test. If red → needs-human.md, STOP.
4. Commit any uncommitted changes.
5. safe-git-push.sh.
6. Move task to ## done in tasks.md.
7. mv state/Plan.md plans/archive/<id>-<ts>.md. Clear state/active.txt.
8. STOP.
```

## 13. Orchestrator integration

The user's orchestration tool fires one command on schedule:

```bash
/Users/gaurav/Coding/git/runtime_scripts/scripts/run.sh
```

`run.sh` is idempotent and self-gating — firing more often than every 5h is
harmless (it no-ops). This gives the orchestrator flexibility: fire hourly,
every 30 min, whatever. Extra fires cost almost nothing (mtime check + exit).

Environment overrides:
- `MIN_GAP_MIN`: minutes to wait since last log (default 290).
- `BUDGET_WEEKLY`: max runs per 7 days (default 40).
- `CLAUDE_CONTINUE=1`: executor does as many subtasks as fit in one call.

## 14. Failure modes and recovery

| Symptom | Cause | Recovery |
|---|---|---|
| Repeated no-op from run.sh | Session-reset gate, or `needs-human.md` | Wait, or read + remove needs-human.md |
| Plan.md has a `[~]` subtask | Executor started a subtask and died before checkpointing | Next run resumes it; no action needed |
| Tests fail on finalize | Regression slipped in earlier subtask | Read needs-human.md, fix in repo, delete needs-human.md |
| Push rejected by safe-git-push | Branch is protected, or force flag leaked in | Investigate — likely a planning bug. Fix Plan.md and delete needs-human.md |
| Task stuck forever | Plan wrong, context allowlist insufficient | Edit Plan.md by hand (allowlist, subtask), remove needs-human.md |
| Need to abandon a task | User decision | `rm state/Plan.md state/active.txt`, move task in tasks.md back to pending or to done, `rm -f state/needs-human.md` |
| Concurrent runs | Orchestrator fired twice | `run.lock/` prevents it; second run exits immediately |

## 15. Weekly burn sanity check

Assumptions for a typical week:
- 33 invocations (every 5h × 7 days).
- ~5 tasks queued, mix of complexity.
  - 2 trivial: 2 Sonnet runs total.
  - 2 normal: 2 Opus (no ultrathink) + ~8 Sonnet runs.
  - 1 complex: 1 Opus (ultrathink) + ~6 Sonnet runs.

Totals:
- Opus: ~3 runs / week, one of them ultrathink.
- Sonnet: ~16 runs × ~15–25 turns each.

This should fit within Pro weekly for someone who isn't also using Claude Code
heavily for interactive work in the same week. If interactive use also happens,
`BUDGET_WEEKLY` needs to be lowered, or the orchestrator needs to skip runs on
days the user is active.

## 16. What was deliberately left out of v1

- **`ccusage`-based budget accounting.** v1 uses log-file counts as a proxy.
  Fine-grained token accounting can come later.
- **PR opening after push.** Not in "done" definition per user requirement.
  Easy to add later (gh CLI permission + an extra subtask).
- **Batched planning** (plan N tasks in one Opus call). Adds staleness risk;
  skipped for v1.
- **Plan compaction.** Plan.md stays readable for the task sizes we expect. If
  needed, a tiny `compact.sh` can re-summarize `Scratch state`.
- **Multi-agent coordination.** One task at a time, period.
- **Slack / email notifications on needs-human.** Log file is the only signal;
  user's orchestration tool can watch for needs-human.md file creation if they
  want push notifications.

## 17. Extension points

If the design needs to grow:

- **Per-repo test inference:** fall back to repo's `package.json` `test` script
  (or similar) when task `test` is unset. Done.
- **Task tags:** add `tags: [refactor, bugfix]` for grouping / filtering.
- **Plan templates:** pre-canned plan skeletons for recurring patterns (dep
  bumps, adding a healthcheck, etc.).
- **PR automation:** after push, `gh pr create` with a body derived from the
  commit. Gate behind `open_pr: true` on the task.
- **Rollback path:** on regression detection, auto-revert the task's commit on
  its branch. Requires a post-push signal (CI status, etc.).
- **Multi-runner:** separate queues per repo to parallelize, with per-queue
  locks.

Implement only when the pain is real.
