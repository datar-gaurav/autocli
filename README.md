# runtime_scripts

Autonomous Claude Code task runner for unattended repo updates. Queue tasks in
`tasks.md`, schedule `scripts/run.sh` to fire ~every 5 hours, and Claude will
plan + execute each task on its own branch, push it, and close the task out.

Full design rationale: [`docs/design.md`](docs/design.md). Protocol Claude
loads on every invocation: [`CLAUDE.md`](CLAUDE.md).

## How it works

```
your orchestrator  ──fires──>  scripts/run.sh
                                    │
                                    ├─ safety gates (needs-human.md, lockfile, session-reset)
                                    ├─ weekly budget gate
                                    │
                                    ├─ plan exists? ──yes──> execute.sh  (Sonnet, 1 subtask)
                                    │                    ──all done──> finalize.sh
                                    │
                                    └─ pick top task from tasks.md
                                          ├─ trivial  →  execute-trivial.sh  (Sonnet, one-shot)
                                          └─ normal/complex  →  plan.sh  (Opus ± ultrathink)
```

- **Planner (Opus)** writes `state/Plan.md` and moves the task to `in_progress`.
- **Executor (Sonnet)** does ONE unchecked subtask per invocation, flips `[ ]`→`[x]`, exits.
- **Finalize (Sonnet)** only runs for crash recovery; normally the plan's last subtask commits + pushes + closes.
- **Trivial (Sonnet)** skips planning entirely for simple changes.

`state/Plan.md` is the checkpoint — if any run dies mid-flight, the next run picks up from the first unchecked subtask.

## Adding a task

Edit `tasks.md` and add a block under `## pending`:

```
- [ ] id: fix-login-500
  priority: P0
  complexity: complex
  ultrathink: true
  repo: /Users/gaurav/Coding/git/goal-tracker
  branch: fix/login-500
  test: cd server && npm test
  goal: |
    Login returns 500 on empty body; return 400 with validation error.
  note: |
    Don't touch auth middleware.
```

Required fields: `id`, `repo`, `branch`, `goal`.
Optional (with defaults): `priority=P2`, `complexity=normal`, `ultrathink=false`, `test=npm test`, `note=`.

`branch` must NOT be `main`, `master`, `develop`, `release`, `release/*`, `prod`, or `production` — `safe-git-push.sh` refuses those.

## Scheduling

Point your orchestrator at:

```
/Users/gaurav/Coding/git/runtime_scripts/scripts/run.sh
```

Recommended cadence: every 5h (Pro session window). More frequent is fine —
`run.sh` no-ops if the session isn't reset yet (`MIN_GAP_MIN=290` default).

Env var overrides:
- `MIN_GAP_MIN` — minutes to wait after last run (default 290)
- `BUDGET_WEEKLY` — cap on runs per 7 days (default 40)

## Dry-running a plan

Before letting the runner loose on a new task:

```
scripts/dryrun.sh <task-id>
```

This invokes the planner in isolation, produces `state/Plan.md.dryrun`, and
restores any in-flight state. Read the dryrun plan and confirm it's sensible
before the next scheduled run.

## Escalation

If the runner encounters anything it can't handle — test failures, ambiguous
goals, files outside the Context allowlist — it writes `state/needs-human.md`
and halts. All future `run.sh` invocations no-op until that file is deleted.

To resume:
1. Read `state/needs-human.md`.
2. Fix the issue (in the target repo, or by editing `state/Plan.md`).
3. `rm state/needs-human.md`.

## Aborting a task

```
rm state/Plan.md state/active.txt
# move task back to ## pending (or to ## done) in tasks.md
rm -f state/needs-human.md
```

## Safety rails (see CLAUDE.md for full list)

- Pushes only via `scripts/safe-git-push.sh` — refuses main/master/develop/release/prod.
- No force-push, no `git reset --hard`, no `rm -rf`, no `git rebase`, no `commit --amend`.
- No commits if tests fail.
- No subagents (`Agent`/`Explore`), no `WebFetch`, no `WebSearch`.
- Ambiguous or out-of-scope situations → `state/needs-human.md` and STOP.

## Files

```
CLAUDE.md              # Protocol doc — Claude loads this every invocation
tasks.md               # Queue (you edit)
scripts/
  run.sh               # Orchestrator entry — the scheduler calls this
  plan.sh              # Opus planner
  execute.sh           # Sonnet executor
  execute-trivial.sh   # Sonnet one-shot for trivial tasks
  finalize.sh          # Crash-recovery closeout
  pick-next-task.sh    # Parse tasks.md, emit top-priority task as env vars
  safe-git-push.sh     # Push wrapper that refuses protected branches
  dryrun.sh            # Plan-only invocation for sanity checks
state/
  active.txt           # Current task id (or empty)
  Plan.md              # Live plan + checkpoint (gitignored)
  needs-human.md       # Escalation signal (gitignored) — halts all runs
  README.md            # State-file reference
plans/archive/         # Historical plans (kept after task completion)
logs/                  # Per-invocation JSONL logs (gitignored)
.claude/settings.json  # Permission allowlist/denylist
```
