#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$HOME/Applications/AndroidSideCar v0.11.app"
if [[ ! -d "$APP" ]]; then
  APP="$ROOT/mac/build/v0.11/AndroidSideCar.app"
fi
APK="$ROOT/android/app/build/outputs/apk/debug/app-debug.apk"
if command -v adb >/dev/null 2>&1; then
  ADB="$(command -v adb)"
elif [[ -x "${ANDROID_HOME:-$HOME/Library/Android/sdk}/platform-tools/adb" ]]; then
  ADB="${ANDROID_HOME:-$HOME/Library/Android/sdk}/platform-tools/adb"
else
  echo "adb was not found. Install Android platform-tools or add adb to PATH." >&2
  exit 1
fi
[[ -d "$APP" ]] || { echo "Run ./scripts/build-mac.sh first." >&2; exit 1; }
[[ -f "$APK" ]] || { echo "Run ./scripts/build-android.sh first." >&2; exit 1; }
# adb rejects ambiguous, offline and unauthorized devices.
"$ADB" get-state >/dev/null
"$ADB" install -r "$APK"
open "$APP"
echo "Click Start display on the Mac. The app manages USB forwarding."
