#!/bin/bash
# safe-git-push.sh — push the current branch, refuse if it's main/master/develop.
# Usage: safe-git-push.sh <repo-dir>
set -euo pipefail

repo="${1:?repo dir required}"
cd "$repo"

branch="$(git rev-parse --abbrev-ref HEAD)"
case "$branch" in
  main|master|develop|release|release/*|prod|production)
    echo "REFUSED: safe-git-push will not push protected branch '$branch'" >&2
    exit 2
    ;;
  HEAD|"")
    echo "REFUSED: detached HEAD or empty branch name" >&2
    exit 2
    ;;
esac

if ! git config --get remote.origin.url >/dev/null; then
  echo "REFUSED: no remote 'origin' configured in $repo" >&2
  exit 2
fi

# Never force-push even if args tried to add it.
for arg in "$@"; do
  case "$arg" in
    -f|--force|--force-with-lease|--force-with-lease=*)
      echo "REFUSED: force push flag '$arg' not allowed" >&2
      exit 2
      ;;
  esac
done

echo "Pushing $branch to origin..." >&2
exec git push -u origin "$branch"
