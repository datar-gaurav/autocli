#!/bin/bash
# finalize.sh — all subtasks [x] but task not closed (e.g. crash recovery).
# Re-runs tests, commits any leftover changes, pushes, moves task to ## done,
# archives Plan.md.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [ ! -f state/Plan.md ]; then
  echo "finalize.sh: state/Plan.md missing" >&2
  exit 2
fi

REPO=$(awk '/^---$/{f=!f;next} f && /^repo:/{print $2; exit}' state/Plan.md)
TASK_ID=$(awk '/^---$/{f=!f;next} f && /^task_id:/{print $2; exit}' state/Plan.md)
TS=$(date -u +%Y%m%d-%H%M%S)
LOG="logs/${TASK_ID}-final-${TS}.jsonl"

PROMPT=$(cat <<'EOF'
You are in FINALIZE mode. Follow CLAUDE.md strictly.

All subtasks in state/Plan.md are marked [x] but the task may not be closed out
(possible crash between test-pass and tasks.md update). Do ONLY these steps:

1. Verify all subtasks in state/Plan.md are [x]. If any are [ ] or [~], STOP and exit (do NOT switch modes).
2. cd to repo from Plan.md frontmatter. Verify current branch matches branch from frontmatter (not main).
3. Re-run the test command from frontmatter. If it fails, write state/needs-human.md with the last 50 lines of output and STOP.
4. If there are uncommitted changes, commit with a conventional message matching the plan's last subtask wording.
5. Push via ./scripts/safe-git-push.sh <repo>.
6. Update tasks.md: remove the task from "## in_progress", add to "## done" with today's date (format "- [x] id:<id> (YYYY-MM-DD)").
7. Archive the plan: `mv state/Plan.md plans/archive/<task-id>-<UTC timestamp>.md`. Truncate state/active.txt to empty.
8. STOP.
EOF
)

export CLAUDE_MODE=finalize
exec claude -p "$PROMPT" \
  --model claude-sonnet-4-6 \
  --permission-mode acceptEdits \
  --output-format stream-json \
  --verbose \
  --max-turns 15 \
  --add-dir "$REPO" \
  > "$LOG" 2>&1
