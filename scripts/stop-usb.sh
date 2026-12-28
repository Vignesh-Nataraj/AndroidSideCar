#!/bin/bash
set -euo pipefail
if command -v adb >/dev/null 2>&1; then
  ADB="$(command -v adb)"
else
  ADB="${ANDROID_HOME:-$HOME/Library/Android/sdk}/platform-tools/adb"
fi
"$ADB" shell am force-stop dev.androidsidecar.viewer
echo "USB viewer stopped. Quit the Mac app to release its USB forwarding."
