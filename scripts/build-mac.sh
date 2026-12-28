#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/mac"
swift_build() {
  if [[ "${SWIFT_BUILD_DISABLE_SANDBOX:-0}" == 1 ]]; then
    swift build --disable-sandbox "$@"
  else
    swift build "$@"
  fi
}
swift_build -c release -debug-info-format none --product SideCarHost
BIN="$(swift_build -c release --show-bin-path)"
OUTPUT="$ROOT/mac/build/v0.10/AndroidSideCar.app"
STAGING="$(mktemp -d "${TMPDIR:-/private/tmp}/sidecar-build.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
APP="$STAGING/AndroidSideCar.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/design/AndroidSideCar.icns" "$APP/Contents/Resources/AndroidSideCar.icns"
cp "$BIN/SideCarHost" "$APP/Contents/MacOS/AndroidSideCar"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>dev.androidsidecar.host.v010</string>
  <key>CFBundleName</key><string>AndroidSideCar v0.10</string>
  <key>CFBundleDisplayName</key><string>AndroidSideCar v0.10</string>
  <key>CFBundleIconFile</key><string>AndroidSideCar</string>
  <key>CFBundleExecutable</key><string>AndroidSideCar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.10.0</string>
  <key>CFBundleVersion</key><string>10</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSScreenCaptureUsageDescription</key><string>Stream the virtual display to your Android tablet.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Connect to your tablet on the local network when wireless streaming is enabled.</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
# File-provider folders can attach FinderInfo, which strict codesign rejects.
xattr -d com.apple.FinderInfo "$APP" 2>/dev/null || true
codesign --force --sign - --identifier dev.androidsidecar.host.v010 "$APP"
codesign --verify --strict "$APP"
mkdir -p "$OUTPUT"
ditto --norsrc --noextattr --noqtn "$APP" "$OUTPUT"
xattr -d com.apple.FinderInfo "$OUTPUT" 2>/dev/null || true
echo "Built $OUTPUT"
