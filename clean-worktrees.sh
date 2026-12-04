#!/bin/bash
# Usage: clean-worktrees.sh [--yes] <repo>...
#        clean-worktrees.sh --list <repo>...
# Default: removes the worktrees in <repo>-worktrees/ whose branch was merged: its remote branch is
# gone, or it is pushed and contained in origin's default branch. Worktrees with local changes and
# branches never pushed are kept. Branches themselves are kept.
# --list: prints every linked worktree of each repo, one per line: repo<TAB>dir<TAB>branch<TAB>state,
# and removes nothing.
mode=clean
case "$1" in
  --yes) mode=yes; shift ;;
  --list) mode=list; shift ;;
esac

# state of a worktree: "kept: …" when it must stay, otherwise why it can go
state_of() { # repo dir branch base
  local upstream
  upstream=$(git -C "$1" for-each-ref --format='%(upstream:short)|%(upstream:track)' "refs/heads/$3")
  if [ -n "$(git -C "$2" status --porcelain 2>/dev/null)" ]; then
    echo "kept: local changes"
  elif [ -z "$3" ]; then
    echo "kept: detached HEAD"
  elif [ "${upstream#*|}" = "[gone]" ]; then
    echo "merged (remote branch deleted)"
  elif [ -n "${upstream%%|*}" ] && git -C "$1" merge-base --is-ancestor "$3" "$4"; then
    echo "merged into $4"
  else
    echo "kept: not merged"
  fi
}

todo=()
for repo in "$@"; do
  git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || continue
  [ $mode = list ] || [ -d "$repo-worktrees" ] || continue
  git -C "$repo" fetch --prune --quiet origin 2>/dev/null
  base=$(git -C "$repo" symbolic-ref --quiet --short refs/remotes/origin/HEAD || echo origin/main)
  if [ $mode = list ]; then
    main=$(git -C "$repo" rev-parse --show-toplevel)
    git -C "$repo" worktree list --porcelain | sed -n 's/^worktree //p' | while IFS= read -r dir; do
      [ "$dir" = "$main" ] && continue
      branch=$(git -C "$dir" branch --show-current 2>/dev/null)
      printf '%s\t%s\t%s\t%s\n' "$repo" "$dir" "${branch:-?}" "$(state_of "$repo" "$dir" "$branch" "$base")"
    done
    continue
  fi
  for dir in "$repo-worktrees"/*/; do
    dir=${dir%/}
    branch=$(git -C "$dir" branch --show-current 2>/dev/null) || continue
    state=$(state_of "$repo" "$dir" "$branch" "$base")
    printf '%-60s %s\n' "$dir" "$state"
    [ "${state#kept}" = "$state" ] && todo+=("$repo|$dir")
  done
done
[ $mode = list ] && exit 0
if [ ${#todo[@]} -eq 0 ]; then
  echo "Nothing to remove."
  exit 0
fi
if [ $mode = clean ]; then
  read -r -p "Remove the ${#todo[@]} merged worktree(s)? [y/N] " answer
  [ "$answer" = "y" ] || [ "$answer" = "Y" ] || exit 0
fi
for entry in "${todo[@]}"; do
  git -C "${entry%%|*}" worktree remove "${entry#*|}" && echo "removed ${entry#*|}"
  git -C "${entry%%|*}" worktree prune
done
