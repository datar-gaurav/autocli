#!/bin/bash
# plan.sh — planner mode. Opus produces state/Plan.md for the selected task.
# Env vars: TASK_ID, TASK_REPO, TASK_BRANCH, TASK_TEST, TASK_GOAL, TASK_NOTE,
#           TASK_COMPLEXITY, TASK_ULTRATHINK, TASK_PRIORITY
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

: "${TASK_ID:?}"; : "${TASK_REPO:?}"; : "${TASK_BRANCH:?}"
: "${TASK_GOAL:?}"; : "${TASK_COMPLEXITY:=normal}"; : "${TASK_ULTRATHINK:=false}"
: "${TASK_TEST:=npm test}"; : "${TASK_NOTE:=}"; : "${TASK_PRIORITY:=P2}"

TS=$(date -u +%Y%m%d-%H%M%S)
LOG="logs/${TASK_ID}-plan-${TS}.jsonl"

ULTRA_LINE=""
if [ "$TASK_ULTRATHINK" = "true" ] && [ "$TASK_COMPLEXITY" = "complex" ]; then
  ULTRA_LINE="ultrathink. "
fi

PROMPT=$(cat <<EOF
You are in PLANNER mode. ${ULTRA_LINE}Follow CLAUDE.md strictly.

Task:
  id: ${TASK_ID}
  priority: ${TASK_PRIORITY}
  complexity: ${TASK_COMPLEXITY}
  repo: ${TASK_REPO}
  branch: ${TASK_BRANCH}
  test: ${TASK_TEST}
  goal: |
    ${TASK_GOAL}
  note: |
    ${TASK_NOTE}

Produce state/Plan.md per the schema in CLAUDE.md. Update tasks.md: move the
task from "## pending" to "## in_progress" with annotation "(plan at state/Plan.md)".
Write the task id to state/active.txt.

Do NOT execute any subtasks. Do NOT modify files in ${TASK_REPO}. Do NOT run tests.
When Plan.md + tasks.md + state/active.txt are written, STOP.
EOF
)

export CLAUDE_MODE=planner
exec claude -p "$PROMPT" \
  --model claude-opus-4-7 \
  --permission-mode acceptEdits \
  --output-format stream-json \
  --verbose \
  --max-turns 15 \
  --add-dir "$TASK_REPO" \
  > "$LOG" 2>&1
