#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

DEVELOPER_DIR="$(xcode-select -p)"
TESTING_PLUGIN="$DEVELOPER_DIR/usr/lib/swift/host/plugins/testing"
PLUGIN_SERVER="$DEVELOPER_DIR/usr/bin/swift-plugin-server"

if [[ -d "$TESTING_PLUGIN" && -x "$PLUGIN_SERVER" ]]; then
    swift test -Xswiftc -external-plugin-path -Xswiftc "$TESTING_PLUGIN#$PLUGIN_SERVER"
else
    swift test
fi
