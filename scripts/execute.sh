#!/bin/bash
# execute.sh — executor mode. Sonnet does the first unchecked subtask in Plan.md.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [ ! -f state/Plan.md ]; then
  echo "execute.sh: state/Plan.md missing" >&2
  exit 2
fi

# Extract repo path from Plan.md frontmatter so we can --add-dir it.
REPO=$(awk '/^---$/{f=!f;next} f && /^repo:/{print $2; exit}' state/Plan.md || true)
if [ -z "$REPO" ]; then
  echo "execute.sh: could not parse 'repo:' from Plan.md frontmatter" >&2
  exit 2
fi

TASK_ID=$(awk '/^---$/{f=!f;next} f && /^task_id:/{print $2; exit}' state/Plan.md || echo unknown)
TS=$(date -u +%Y%m%d-%H%M%S)
LOG="logs/${TASK_ID}-exec-${TS}.jsonl"

# Decide how many subtasks to allow in this invocation. Default: one.
CONTINUE_FLAG=""
if [ "${CLAUDE_CONTINUE:-0}" = "1" ]; then
  CONTINUE_FLAG="You may do multiple subtasks sequentially until Plan.md is fully checked or you must STOP per CLAUDE.md."
else
  CONTINUE_FLAG="Do exactly ONE subtask, then STOP."
fi

PROMPT=$(cat <<EOF
You are in EXECUTOR mode. Follow CLAUDE.md strictly.

Read state/Plan.md. Find the first subtask that is "[ ]" or "[~]".
${CONTINUE_FLAG}

Constraints:
- You may read ONLY files listed in the Context allowlist of Plan.md (plus Plan.md and tasks.md themselves).
- If anything is ambiguous or outside the allowlist is needed, write state/needs-human.md and STOP.
- On success, flip "[ ]" to "[x]" in Plan.md for the subtask you completed.
- Never push to main. All pushes go through ./scripts/safe-git-push.sh.
EOF
)

export CLAUDE_MODE=executor
exec claude -p "$PROMPT" \
  --model claude-sonnet-4-6 \
  --permission-mode acceptEdits \
  --output-format stream-json \
  --verbose \
  --max-turns 25 \
  --add-dir "$REPO" \
  > "$LOG" 2>&1
