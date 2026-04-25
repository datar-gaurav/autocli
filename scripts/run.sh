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

# ---- 2. Usage-limit gate ----
# Only pause when a previous run actually hit the Pro plan usage limit.
# state/usage-limit.txt is touched by dispatch() on detection; it ages out
# after MIN_GAP_MIN minutes, after which runs resume automatically.
MIN_GAP_MIN="${MIN_GAP_MIN:-290}"   # 4h50m default
if [ -f "state/usage-limit.txt" ] && [ -n "$(find state/usage-limit.txt -mmin -"$MIN_GAP_MIN" 2>/dev/null)" ]; then
  log "usage limit cooldown active (hit within last ${MIN_GAP_MIN}m) — skipping"
  exit 0
fi

# ---- 3. Weekly budget gate (soft) ----
# Count JSONL log files in last 7 days. If above BUDGET_WEEKLY, pause.
BUDGET_WEEKLY="${BUDGET_WEEKLY:-40}"
if [ -d logs ]; then
  weekly=$(find logs -maxdepth 1 -name "*.jsonl" -mtime -7 2>/dev/null | wc -l | tr -d ' ')
  if [ "$weekly" -ge "$BUDGET_WEEKLY" ]; then
    log "weekly budget hit ($weekly >= $BUDGET_WEEKLY runs) — skipping"
    exit 0
  fi
fi

# ---- dispatch: run a mode script, detect usage-limit exits ----
# Using a wrapper instead of exec so the EXIT trap above cleans the lock,
# and so we can inspect the JSONL log for usage-limit signals.
dispatch() {
  "$@"
  local exit_code=$?
  local latest_log
  latest_log=$(find logs -maxdepth 1 -name "*.jsonl" -newer "$LOCK" 2>/dev/null | sort -r | head -1)
  if [ -n "$latest_log" ] && grep -qi "usage.limit\|rate.limit\|too.many.requests\|overloaded" "$latest_log" 2>/dev/null; then
    log "usage limit detected — starting ${MIN_GAP_MIN}m cooldown"
    touch state/usage-limit.txt
  fi
  return "$exit_code"
}

# ---- 4. Dispatch ----

if [ -f "state/Plan.md" ]; then
  if grep -Eq '\[ \]|\[~\]' state/Plan.md; then
    log "plan has unchecked subtasks → execute"
    dispatch scripts/execute.sh
  else
    log "plan fully checked → finalize"
    dispatch scripts/finalize.sh
  fi
  exit $?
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
    dispatch scripts/execute-trivial.sh
    ;;
  normal)
    dispatch scripts/plan.sh
    ;;
  complex)
    dispatch scripts/plan.sh
    ;;
  *)
    log "unknown complexity '$TASK_COMPLEXITY' — skipping"
    exit 0
    ;;
esac
