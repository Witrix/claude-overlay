#!/bin/zsh
set -e
cd "$(dirname "$0")"
APP=ClaudeOverlay.app
TMP=$(mktemp -d)/$APP
REPO=$(cd .. && pwd)
COMMIT=$(git -C "$REPO" rev-parse HEAD)
mkdir -p $TMP/Contents/MacOS $TMP/Contents/Resources
cp icon/AppIcon.icns $TMP/Contents/Resources/
cp ../clean-worktrees.sh $TMP/Contents/Resources/
swiftc -O -swift-version 5 -target arm64-apple-macos14 main.swift -o $TMP/Contents/MacOS/ClaudeOverlay
cat > $TMP/Contents/Info.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>ClaudeOverlay</string>
  <key>CFBundleIdentifier</key><string>local.claude-overlay</string>
  <key>CFBundleExecutable</key><string>ClaudeOverlay</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>ClaudeOverlayRepo</key><string>$REPO</string>
  <key>ClaudeOverlayCommit</key><string>$COMMIT</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict>
</plist>
EOF
codesign --force -s - $TMP
rm -rf $APP
mv $TMP $APP
echo "Built $(pwd)/$APP"
