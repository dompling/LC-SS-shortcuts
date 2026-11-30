#!/bin/sh
# Preview the cost of merging upstream LiveContainer without touching the worktree.
#
# Usage: scripts/check-upstream.sh [remote] [branch]
#   scripts/check-upstream.sh                 # upstream/main
#   UPSTREAM_URL=... scripts/check-upstream.sh upstream main
#
# Exit status: 0 when the merge is clean, 1 when it reports conflicted paths.

set -eu

remote="${1:-upstream}"
branch="${2:-main}"
repo_url="${UPSTREAM_URL:-https://github.com/LiveContainer/LiveContainer.git}"

cd "$(git rev-parse --show-toplevel)"

if ! git remote get-url "$remote" >/dev/null 2>&1; then
    echo "adding remote '$remote' -> $repo_url"
    git remote add "$remote" "$repo_url"
fi

echo "fetching $remote/$branch ..."
git fetch --quiet "$remote" "$branch"
upstream_ref="$remote/$branch"

base=$(git merge-base HEAD "$upstream_ref")
ahead=$(git rev-list --count "$base..HEAD")
behind=$(git rev-list --count "$base..$upstream_ref")

echo
echo "base     : $base"
echo "diverged : ahead=$ahead behind=$behind"

if [ "$behind" -eq 0 ]; then
    echo "upstream : already contained in HEAD"
else
    echo "upstream : $behind commit(s) to absorb"
fi

echo
echo "== upstream files we currently modify =="
git diff --diff-filter=M --name-status "$base" HEAD -- \
    LiveContainer LiveContainerSwiftUI LaunchAppExtension TweakLoader LiveProcess ShareExtension |
    cat

echo
echo "== patch size =="
git diff --stat "$base" HEAD -- \
    LiveContainer LiveContainerSwiftUI LaunchAppExtension TweakLoader LiveProcess ShareExtension |
    tail -n 1

echo
echo "== merge preview (no worktree changes) =="
out=$(git merge-tree --write-tree --name-only --no-messages HEAD "$upstream_ref" || true)
tree=$(printf '%s\n' "$out" | head -n 1)
paths=$(printf '%s\n' "$out" | tail -n +2 | sed '/^$/d')

if [ -z "$paths" ]; then
    echo "clean: no conflicted paths (tree $tree)"
    exit 0
fi

echo "conflicted paths:"
printf '%s\n' "$paths"
exit 1
