#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/mac"
LIBUSB_ROOT="$("$ROOT/scripts/build-libusb.sh")"
export ASC_LIBUSB_ROOT="$LIBUSB_ROOT"
swift_build() {
  if [[ "${SWIFT_BUILD_DISABLE_SANDBOX:-0}" == 1 ]]; then
    swift build --disable-sandbox "$@"
  else
    swift build "$@"
  fi
}
swift_build -c release -debug-info-format none --product SideCarHost
BIN="$(swift_build -c release --show-bin-path)"
OUTPUT="$ROOT/mac/build/v0.11/AndroidSideCar.app"
STAGING="$(mktemp -d "${TMPDIR:-/private/tmp}/sidecar-build.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
APP="$STAGING/AndroidSideCar.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$ROOT/design/AndroidSideCar.icns" "$APP/Contents/Resources/AndroidSideCar.icns"
cp "$BIN/SideCarHost" "$APP/Contents/MacOS/AndroidSideCar"
cp -X "$LIBUSB_ROOT/lib/libusb-1.0.0.dylib" "$APP/Contents/Frameworks/"
cp "$ROOT/licenses/libusb-COPYING" "$APP/Contents/Resources/"
USB_LINK="$(otool -L "$APP/Contents/MacOS/AndroidSideCar" | awk '/libusb-1.0.0.dylib/ {print $1; exit}')"
[[ -n "$USB_LINK" ]] || { echo "Could not locate libusb dependency." >&2; exit 1; }
install_name_tool -change "$USB_LINK" "@rpath/libusb-1.0.0.dylib" "$APP/Contents/MacOS/AndroidSideCar"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/AndroidSideCar"
install_name_tool -id "@rpath/libusb-1.0.0.dylib" "$APP/Contents/Frameworks/libusb-1.0.0.dylib"
codesign --force --sign - "$APP/Contents/Frameworks/libusb-1.0.0.dylib"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>dev.androidsidecar.host.v011</string>
  <key>CFBundleName</key><string>AndroidSideCar v0.11</string>
  <key>CFBundleDisplayName</key><string>AndroidSideCar v0.11</string>
  <key>CFBundleIconFile</key><string>AndroidSideCar</string>
  <key>CFBundleExecutable</key><string>AndroidSideCar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.11.0</string>
  <key>CFBundleVersion</key><string>11</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSScreenCaptureUsageDescription</key><string>Stream the virtual display to your Android tablet.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Connect to your tablet on the local network when wireless streaming is enabled.</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
# File-provider folders can attach FinderInfo, which strict codesign rejects.
xattr -d com.apple.FinderInfo "$APP" 2>/dev/null || true
codesign --force --sign - --identifier dev.androidsidecar.host.v011 "$APP"
codesign --verify --strict "$APP"
mkdir -p "$OUTPUT"
ditto --norsrc --noextattr --noqtn "$APP" "$OUTPUT"
xattr -d com.apple.FinderInfo "$OUTPUT" 2>/dev/null || true
echo "Built $OUTPUT"
