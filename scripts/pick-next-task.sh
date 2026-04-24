#!/bin/bash
# pick-next-task.sh — pick the top-priority pending task from tasks.md
# Emits shell-safe KEY=VALUE lines for the selected task. No output if queue empty.
# Exit codes: 0 = task picked, 1 = no pending tasks, 2 = parse error.
set -euo pipefail

TASKS_FILE="${TASKS_FILE:-$(dirname "$0")/../tasks.md}"

python3 - "$TASKS_FILE" <<'PY'
import re
import shlex
import sys
from pathlib import Path

path = Path(sys.argv[1])
if not path.exists():
    print(f"pick-next-task: {path} not found", file=sys.stderr)
    sys.exit(2)

text = path.read_text()

# Extract the "## pending" section up to the next "##" header.
m = re.search(r"^##\s+pending\s*\n(.*?)(?=^##\s|\Z)", text, re.MULTILINE | re.DOTALL)
if not m:
    sys.exit(1)
section = m.group(1)

# Split into task blocks. A task starts with "- [ ] id:" or "- [ ] id: "
blocks = re.split(r"(?m)^(?=- \[ \] id:)", section)
tasks = []
for b in blocks:
    b = b.strip()
    if not b.startswith("- [ ] id:"):
        continue

    # First line: "- [ ] id: <id>"
    lines = b.splitlines()
    first = lines[0]
    m_id = re.match(r"- \[ \] id:\s*(\S+)", first)
    if not m_id:
        continue
    task = {"id": m_id.group(1)}

    # Remaining lines: "  key: value" or "  key: |" for block scalars.
    i = 1
    while i < len(lines):
        line = lines[i]
        if not line.strip():
            i += 1
            continue
        m_kv = re.match(r"\s+([a-zA-Z_]+):\s*(.*)$", line)
        if not m_kv:
            i += 1
            continue
        key, val = m_kv.group(1), m_kv.group(2)
        if val == "|":
            # block scalar: take following lines that are more indented
            buf = []
            i += 1
            base_indent = None
            while i < len(lines):
                nxt = lines[i]
                if not nxt.strip():
                    buf.append("")
                    i += 1
                    continue
                lead = len(nxt) - len(nxt.lstrip())
                if base_indent is None:
                    base_indent = lead
                if lead < base_indent and nxt.strip():
                    break
                buf.append(nxt[base_indent:] if base_indent else nxt.lstrip())
                i += 1
            task[key] = "\n".join(buf).rstrip()
        else:
            task[key] = val.strip()
            i += 1
    tasks.append(task)

if not tasks:
    sys.exit(1)

# Sort: lowest priority number first (P0 < P1 < P2 < ...), then file order (stable).
def prio_key(t):
    p = t.get("priority", "P9")
    m = re.match(r"P(\d+)", p)
    return int(m.group(1)) if m else 9

tasks.sort(key=prio_key)
t = tasks[0]

# Emit as KEY=VALUE with shell-safe quoting.
def emit(key, val):
    print(f"TASK_{key.upper()}={shlex.quote(val)}")

emit("ID", t.get("id", ""))
emit("PRIORITY", t.get("priority", "P9"))
emit("COMPLEXITY", t.get("complexity", "normal"))
emit("ULTRATHINK", t.get("ultrathink", "false"))
emit("REPO", t.get("repo", ""))
emit("BRANCH", t.get("branch", ""))
emit("TEST", t.get("test", ""))
emit("GOAL", t.get("goal", ""))
emit("NOTE", t.get("note", ""))
PY
