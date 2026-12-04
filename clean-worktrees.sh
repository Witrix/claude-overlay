#!/bin/bash
# Usage: clean-worktrees.sh [--yes] <repo>...
# Removes the worktrees in <repo>-worktrees/ whose branch was merged: its remote branch is gone,
# or it is pushed and contained in origin's default branch. Worktrees with local changes and
# branches never pushed are kept. Branches themselves are kept.
yes=0
[ "$1" = "--yes" ] && { yes=1; shift; }
todo=()
for repo in "$@"; do
  [ -d "$repo-worktrees" ] || continue
  git -C "$repo" fetch --prune --quiet origin 2>/dev/null
  base=$(git -C "$repo" symbolic-ref --quiet --short refs/remotes/origin/HEAD || echo origin/main)
  for dir in "$repo-worktrees"/*/; do
    dir=${dir%/}
    branch=$(git -C "$dir" branch --show-current 2>/dev/null) || continue
    upstream=$(git -C "$repo" for-each-ref --format='%(upstream:short)|%(upstream:track)' "refs/heads/$branch")
    if [ -n "$(git -C "$dir" status --porcelain)" ]; then
      state="kept: local changes"
    elif [ "${upstream#*|}" = "[gone]" ]; then
      state="merged (remote branch deleted)"
    elif [ -n "${upstream%%|*}" ] && git -C "$repo" merge-base --is-ancestor "$branch" "$base"; then
      state="merged into $base"
    else
      state="kept: not merged"
    fi
    printf '%-60s %s\n' "$dir" "$state"
    [ "${state#kept}" = "$state" ] && todo+=("$repo|$dir")
  done
done
if [ ${#todo[@]} -eq 0 ]; then
  echo "Nothing to remove."
  exit 0
fi
if [ $yes -eq 0 ]; then
  read -r -p "Remove the ${#todo[@]} merged worktree(s)? [y/N] " answer
  [ "$answer" = "y" ] || [ "$answer" = "Y" ] || exit 0
fi
for entry in "${todo[@]}"; do
  git -C "${entry%%|*}" worktree remove "${entry#*|}" && echo "removed ${entry#*|}"
  git -C "${entry%%|*}" worktree prune
done
