#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-release}"
APP="$ROOT/dist/轻邮.app"

cd "$ROOT"
if [[ "$CONFIG" == "release" ]]; then
    swift build -c release --arch arm64 --arch x86_64
    BIN="$ROOT/.build/out/Products/Release/QingMail"
else
    swift build -c "$CONFIG"
    BIN="$ROOT/.build/$CONFIG/QingMail"
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/QingMail"
cp "$ROOT/scripts/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/dist/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

if [[ -n "${QINGMAIL_MICROSOFT_CLIENT_ID:-}" ]]; then
    plutil -replace QingMailMicrosoftClientID \
        -string "$QINGMAIL_MICROSOFT_CLIENT_ID" \
        "$APP/Contents/Info.plist"
fi

codesign --force --deep --sign - "$APP" >/dev/null
echo "$APP"
