#!/bin/zsh
set -e
cd "$(dirname "$0")/.."

last=$(git tag --list 'v[0-9]*' --sort=-v:refname --merged HEAD | head -1)
if [[ -n "$last" ]]; then
  range="$last..HEAD"
else
  last=v1.0.0
  range=HEAD
fi

subjects=$(git log --no-merges --format=%s $range)
if [[ -z "$subjects" ]]; then
  exit 0
fi

parts=(${(s:.:)${last#v}})
major=${parts[1]:-0}
minor=${parts[2]:-0}
patch=${parts[3]:-0}

if echo "$subjects" | grep -qvE '^(fix|chore|docs|ci|test|refactor|style|perf|build)(\([^)]*\))?!?:'; then
  minor=$((minor + 1))
  patch=0
else
  patch=$((patch + 1))
fi

echo "$major.$minor.$patch"
