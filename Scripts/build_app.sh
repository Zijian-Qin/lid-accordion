#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

CONFIG="${CONFIG:-release}"
APP_NAME="手风琴"
APP="$ROOT/build/$APP_NAME.app"

if [ ! -f "$ROOT/Resources/AppIcon.icns" ] && [ -f "$ROOT/Scripts/make_icon.py" ]; then
  python3 "$ROOT/Scripts/make_icon.py"
fi

swift build -c "$CONFIG" --product LidAccordion
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/LidAccordion" "$APP/Contents/MacOS/LidAccordion"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
  cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi
printf 'APPL????' > "$APP/Contents/PkgInfo"

codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $APP"
