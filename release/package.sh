#!/bin/zsh
set -e
cd "$(dirname "$0")/.."
VERSION=$1
if [[ ! "$VERSION" =~ '^[0-9]+(\.[0-9]+)*$' ]]; then
  echo "usage: RELEASE_SIGNING_KEY=<private key> release/package.sh 1.2.3" >&2
  exit 1
fi
if [[ -z "$RELEASE_SIGNING_KEY" ]]; then
  echo "RELEASE_SIGNING_KEY is not set" >&2
  exit 1
fi

rm -rf dist
mkdir -p dist/stage/linux dist/stage/windows

VERSION=$VERSION ./macos/build.sh
ditto -c -k --keepParent macos/ClaudeOverlay.app dist/ClaudeOverlay.zip

sed "s/^VERSION = \"dev\"\$/VERSION = \"$VERSION\"/" linux/claude_overlay.py > dist/stage/linux/claude_overlay.py
grep -q "^VERSION = \"$VERSION\"\$" dist/stage/linux/claude_overlay.py
cp clean-worktrees.sh dist/stage/
chmod 755 dist/stage/linux/claude_overlay.py dist/stage/clean-worktrees.sh
COPYFILE_DISABLE=1 tar -czf dist/claude-overlay-linux.tar.gz -C dist/stage linux/claude_overlay.py clean-worktrees.sh
cp windows/claude_overlay.py windows/icon.ico dist/stage/windows/
COPYFILE_DISABLE=1 tar -czf dist/claude-overlay-windows.tar.gz -C dist/stage windows/claude_overlay.py windows/icon.ico linux/claude_overlay.py clean-worktrees.sh
rm -rf dist/stage

swift release/sign.swift dist/ClaudeOverlay.zip dist/claude-overlay-linux.tar.gz dist/claude-overlay-windows.tar.gz
ls -l dist
