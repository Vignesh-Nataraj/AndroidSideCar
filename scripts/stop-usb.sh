#!/bin/bash
set -euo pipefail
if command -v adb >/dev/null 2>&1; then
  ADB="$(command -v adb)"
else
  ADB="${ANDROID_HOME:-$HOME/Library/Android/sdk}/platform-tools/adb"
fi
"$ADB" shell am force-stop dev.androidsidecar.viewer
"$ADB" reverse --remove tcp:47821
"$ADB" reverse --remove tcp:47824 || true
echo "USB viewer stopped. Click Stop in the Mac app to remove the display."
