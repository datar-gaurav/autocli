#!/bin/bash
# dryrun.sh — plan-only for a specific task id. Does NOT execute subtasks.
# Writes state/Plan.md.dryrun instead of state/Plan.md so you can inspect it.
# Usage: dryrun.sh <task-id>
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

id="${1:?task id required}"

# Pull the task out of tasks.md by id. Temporarily rewrite tasks.md to only
# contain this one task in ## pending, run pick-next-task on a temp copy.
tmp_tasks=$(mktemp)
trap 'rm -f "$tmp_tasks"' EXIT

python3 - "$id" "$tmp_tasks" <<'PY'
import re
import sys
from pathlib import Path

task_id = sys.argv[1]
out = Path(sys.argv[2])
text = Path("tasks.md").read_text()

m = re.search(r"^##\s+\w+\s*\n(.*?)(?=^##\s|\Z)", text, re.MULTILINE | re.DOTALL)
# Search ALL sections for the task
blocks = re.split(r"(?m)^(?=- \[[ x~]\] id:)", text)
hit = None
for b in blocks:
    m_id = re.match(r"- \[[ x~]\] id:\s*(\S+)", b.strip())
    if m_id and m_id.group(1) == task_id:
        # normalize status to pending for the dryrun picker
        hit = re.sub(r"^- \[[ x~]\]", "- [ ]", b.strip(), count=1)
        break

if not hit:
    print(f"dryrun: task '{task_id}' not found in tasks.md", file=sys.stderr)
    sys.exit(3)

out.write_text(f"## pending\n\n{hit}\n")
PY

TASKS_FILE="$tmp_tasks" task_env=$(scripts/pick-next-task.sh)
eval "$task_env"

echo "=== dryrun: planning task $TASK_ID ===" >&2
echo "  complexity: $TASK_COMPLEXITY  ultrathink: $TASK_ULTRATHINK  priority: $TASK_PRIORITY" >&2

# Backup any existing Plan.md so we don't clobber in-flight work.
if [ -f state/Plan.md ]; then
  mv state/Plan.md "state/Plan.md.backup-$(date +%s)"
fi
if [ -f state/active.txt ]; then
  mv state/active.txt "state/active.txt.backup-$(date +%s)"
fi

# Run planner. It will write state/Plan.md.
scripts/plan.sh

# Move output aside so a real run can still pick things up cleanly.
if [ -f state/Plan.md ]; then
  mv state/Plan.md state/Plan.md.dryrun
  echo "=== dryrun complete: plan at state/Plan.md.dryrun ===" >&2
fi
if [ -f state/active.txt ]; then
  rm state/active.txt
fi

# Restore most-recent backups if present
latest_plan=$(ls -t state/Plan.md.backup-* 2>/dev/null | head -1 || true)
latest_active=$(ls -t state/active.txt.backup-* 2>/dev/null | head -1 || true)
[ -n "$latest_plan" ] && mv "$latest_plan" state/Plan.md
[ -n "$latest_active" ] && mv "$latest_active" state/active.txt

# Also revert any edits dryrun made to tasks.md. Warn if tasks.md was modified.
if ! git diff --quiet tasks.md 2>/dev/null; then
  echo "WARN: tasks.md was modified by dryrun. Reverting." >&2
  git checkout -- tasks.md
fi
