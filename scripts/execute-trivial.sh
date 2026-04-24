#!/bin/bash
# execute-trivial.sh — one-shot Sonnet invocation for trivial tasks. No plan.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

: "${TASK_ID:?}"; : "${TASK_REPO:?}"; : "${TASK_BRANCH:?}"
: "${TASK_GOAL:?}"; : "${TASK_TEST:=npm test}"; : "${TASK_NOTE:=}"

TS=$(date -u +%Y%m%d-%H%M%S)
LOG="logs/${TASK_ID}-trivial-${TS}.jsonl"

PROMPT=$(cat <<EOF
You are in TRIVIAL mode. Follow CLAUDE.md strictly. One-shot execution, no Plan.md.

Task:
  id: ${TASK_ID}
  repo: ${TASK_REPO}
  branch: ${TASK_BRANCH}
  test: ${TASK_TEST}
  goal: |
    ${TASK_GOAL}
  note: |
    ${TASK_NOTE}

Steps:
1. cd to repo. Fetch origin/main (read-only). Create branch ${TASK_BRANCH} from origin/main if it does not exist (git checkout -b ${TASK_BRANCH} origin/main). Otherwise git switch ${TASK_BRANCH}.
2. Make the change described in goal. Keep diff minimal. Do not wander.
3. Run: ${TASK_TEST}. If not green, write state/needs-human.md with last 50 lines of output and STOP. Do NOT commit.
4. If green: git add only the files you changed, git commit with a conventional message.
5. ./scripts/safe-git-push.sh ${TASK_REPO}.
6. Update tasks.md: remove the task from "## pending", add it under "## done" as "- [x] id:${TASK_ID} ($(date -u +%Y-%m-%d))".
7. STOP.
EOF
)

export CLAUDE_MODE=trivial
exec claude -p "$PROMPT" \
  --model claude-sonnet-4-6 \
  --permission-mode acceptEdits \
  --output-format stream-json \
  --verbose \
  --max-turns 25 \
  --add-dir "$TASK_REPO" \
  > "$LOG" 2>&1
