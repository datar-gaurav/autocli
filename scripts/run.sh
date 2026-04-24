#!/bin/bash
# run.sh — orchestrator entry point. Fires once (every ~5h from external scheduler).
# Decides what to do and dispatches to the right mode script.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

log() { echo "[run.sh $(date -u +%FT%TZ)] $*" >&2; }

# ---- 1. Safety gates ----

if [ -f "state/needs-human.md" ]; then
  log "state/needs-human.md exists — halted. Delete it to resume."
  exit 0
fi

LOCK="state/run.lock"
if ! mkdir "$LOCK" 2>/dev/null; then
  log "another run holds $LOCK — skipping"
  exit 0
fi
trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT

# ---- 2. Session-reset gate ----
# Pro plan has a rolling 5h session. If we completed a run less than
# MIN_GAP_MIN ago, skip — odds are the session hasn't reset.
MIN_GAP_MIN="${MIN_GAP_MIN:-290}"   # 4h50m default
if [ -d logs ] && [ -n "$(find logs -type f -mmin -"$MIN_GAP_MIN" 2>/dev/null | head -1)" ]; then
  log "session not yet reset (log file within last ${MIN_GAP_MIN}m) — skipping"
  exit 0
fi

# ---- 3. Weekly budget gate (soft) ----
# Count log files in last 7 days. If above BUDGET_WEEKLY, pause.
BUDGET_WEEKLY="${BUDGET_WEEKLY:-40}"
if [ -d logs ]; then
  weekly=$(find logs -type f -mtime -7 2>/dev/null | wc -l | tr -d ' ')
  if [ "$weekly" -ge "$BUDGET_WEEKLY" ]; then
    log "weekly budget hit ($weekly >= $BUDGET_WEEKLY runs) — skipping"
    exit 0
  fi
fi

# ---- 4. Dispatch ----

if [ -f "state/Plan.md" ]; then
  if grep -Eq '\[ \]|\[~\]' state/Plan.md; then
    log "plan has unchecked subtasks → execute"
    exec scripts/execute.sh
  else
    log "plan fully checked → finalize"
    exec scripts/finalize.sh
  fi
fi

# No active plan. Pick next task.
if ! task_env=$(scripts/pick-next-task.sh); then
  log "queue empty — nothing to do"
  exit 0
fi

# eval the KEY=VALUE lines, then export them for the mode script.
while IFS= read -r line; do
  [ -z "$line" ] && continue
  eval "$line"
  export "${line%%=*}"
done <<< "$task_env"

log "picked task $TASK_ID (priority=$TASK_PRIORITY complexity=$TASK_COMPLEXITY)"

case "$TASK_COMPLEXITY" in
  trivial)
    exec scripts/execute-trivial.sh
    ;;
  normal)
    exec scripts/plan.sh
    ;;
  complex)
    exec scripts/plan.sh
    ;;
  *)
    log "unknown complexity '$TASK_COMPLEXITY' — skipping"
    exit 0
    ;;
esac
