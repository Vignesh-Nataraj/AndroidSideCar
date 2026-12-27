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
APP="$ROOT/mac/build/v0.7/AndroidSideCar.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/design/AndroidSideCar.icns" "$APP/Contents/Resources/AndroidSideCar.icns"
cp "$BIN/SideCarHost" "$APP/Contents/MacOS/AndroidSideCar"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>dev.androidsidecar.host.v07</string>
  <key>CFBundleName</key><string>AndroidSideCar v0.7</string>
  <key>CFBundleDisplayName</key><string>AndroidSideCar v0.7</string>
  <key>CFBundleIconFile</key><string>AndroidSideCar</string>
  <key>CFBundleExecutable</key><string>AndroidSideCar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.7.0</string>
  <key>CFBundleVersion</key><string>7</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSScreenCaptureUsageDescription</key><string>Stream the virtual display to your Android tablet.</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
# File-provider folders can attach FinderInfo, which strict codesign rejects.
xattr -d com.apple.FinderInfo "$APP" 2>/dev/null || true
codesign --force --sign - --identifier dev.androidsidecar.host.v07 "$APP"
echo "Built $APP"
