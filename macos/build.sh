#!/bin/bash
# Build Tower Backups (app + desktop widget), zip it into dist/, and with
# --install copy it to ~/Applications and launch it so macOS registers the widget.
set -euo pipefail
cd "$(dirname "$0")"

if [ ! -f Config/Local.xcconfig ]; then
  echo "Config/Local.xcconfig is missing: copy Config/Local.xcconfig.example and set TOWER_HOST." >&2
  exit 1
fi
command -v xcodegen >/dev/null || { echo "xcodegen is missing: brew install xcodegen" >&2; exit 1; }

xcodegen generate --quiet
xcodebuild -project TowerBackups.xcodeproj -scheme TowerBackups -configuration Release \
  -derivedDataPath build -destination "platform=macOS,arch=$(uname -m)" CODE_SIGN_IDENTITY=- -quiet build
APP=build/Build/Products/Release/TowerBackups.app

host=$(/usr/libexec/PlistBuddy -c 'Print :TowerHost' "$APP/Contents/PlugIns/TowerBackupsWidget.appex/Contents/Info.plist")
[ -n "$host" ] && [ "$host" != "tower.example.ts.net" ] || { echo "TOWER_HOST is not set in Config/Local.xcconfig" >&2; exit 1; }

version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
mkdir -p dist
rm -f "dist/TowerBackups-$version.zip"
ditto -c -k --keepParent "$APP" "dist/TowerBackups-$version.zip"
echo "Built dist/TowerBackups-$version.zip for $host"

if [ "${1:-}" = "--install" ]; then
  osascript -e 'tell application id "local.tower.backups" to quit' 2>/dev/null || true
  rm -rf ~/Applications/TowerBackups.app
  mkdir -p ~/Applications
  ditto "$APP" ~/Applications/TowerBackups.app
  pkill -x TowerBackupsWidget 2>/dev/null || true
  open ~/Applications/TowerBackups.app
  echo "Installed ~/Applications/TowerBackups.app"
fi
