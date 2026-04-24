# state/

Runtime state for the autonomous runner. Managed by scripts + Claude — don't hand-edit
while a run is in progress.

## Files

| File | Purpose | Lifetime |
|---|---|---|
| `active.txt` | Currently active task id (or empty) | Cleared on task completion |
| `Plan.md` | Live plan + progress for the active task | Written by planner, updated by executor, archived on completion |
| `needs-human.md` | Escalation signal — existence BLOCKS all runs | Deleted by human after resolution |
| `run.lock/` | Concurrency guard (directory = atomic mkdir) | Auto-cleaned by run.sh trap |

## Resuming after `needs-human.md`

1. Read `needs-human.md` — it contains task id, context, and what blocked the runner.
2. Fix the underlying issue (in the target repo or by editing `state/Plan.md`).
3. Delete `state/needs-human.md`.
4. Next scheduled run picks up from the first unchecked subtask in `Plan.md`.

## Aborting the active task

If you want to cancel mid-flight:

```
rm state/Plan.md
rm state/active.txt
# move the task in ../tasks.md from ## in_progress back to ## pending (or to ## done if abandoning)
# optionally delete state/needs-human.md if present
```

The target repo's branch is left as-is — clean it up manually if desired.
