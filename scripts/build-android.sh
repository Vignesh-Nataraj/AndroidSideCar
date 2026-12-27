#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/android"
./gradlew assembleDebug
echo "Built $ROOT/android/app/build/outputs/apk/debug/app-debug.apk"
