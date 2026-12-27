#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$HOME/Applications/AndroidSideCar v0.7.app"
if [[ ! -d "$APP" ]]; then
  APP="$ROOT/mac/build/v0.7/AndroidSideCar.app"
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
"$ADB" reverse tcp:47821 tcp:47821
"$ADB" reverse tcp:47824 tcp:47824
open "$APP"
"$ADB" shell am start -n dev.androidsidecar.viewer/.ViewerActivity
echo "Click Start display in AndroidSideCar on the Mac."
