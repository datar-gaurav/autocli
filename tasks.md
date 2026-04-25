# Task Queue

Edit this file to add work for the autonomous runner. The runner picks the
highest-priority task from `## pending` (lowest P-number first, file order for ties).

## Format

```
- [ ] id: <unique-id>
  priority: P0 | P1 | P2
  complexity: trivial | normal | complex
  ultrathink: true | false        # only honored if complexity == complex
  repo: <absolute path to target repo>
  branch: <task branch, must NOT be main/master/develop>
  test: <test command, run from repo root>
  goal: |
    <what to do, 1-5 lines>
  note: |
    <optional constraints / context>
```

Rules:
- `id` must be unique across the whole file.
- `branch` must not be a protected branch (main/master/develop/release*).
- `goal` should be specific enough that no follow-up questions are needed.
- Use `complexity: trivial` only for genuinely single-step changes (dep bumps,
  one-line config edits). Trivial tasks bypass the planner entirely.

## pending

<!-- Add new tasks here. Example:

- [ ] id: example-bump-react
  priority: P2
  complexity: trivial
  repo: /Users/gaurav/Coding/git/goal-tracker
  branch: chore/bump-react
  test: cd client && npm test
  goal: |
    Upgrade react and react-dom in client/package.json to ^19.0.0.
    Run npm install. Do not touch other deps.
  note: |
    If peer-dep conflicts arise, STOP — don't force-resolve.

-->

- [ ] id: generate-ai-quotes
  priority: P2
  complexity: trivial
  ultrathink: false
  repo: /Users/gaurav/Coding/git/sutra-os
  branch: ai-quotes
  test: npm test
  goal: |
    Generate 10 original quotes about artificial intelligence and append them to a file named quotes.md at the repository root. Ensure each quote is on its own line and properly quoted.

## in_progress

<!-- Runner moves tasks here with "(plan at state/Plan.md)" annotation. -->

## done

<!-- Runner moves tasks here with completion date. -->
