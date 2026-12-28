#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION=1.0.30
SHA256=fea36f34f9156400209595e300840767ab1a385ede1dc7ee893015aea9c6dbaf
CACHE="$ROOT/.cache/libusb-$VERSION-macos14"
PREFIX="$CACHE/install"
if [[ -f "$PREFIX/lib/libusb-1.0.0.dylib" ]]; then
  echo "$PREFIX"
  exit 0
fi
mkdir -p "$CACHE"
ARCHIVE="$CACHE/libusb.tar.bz2"
curl --fail --location --silent --show-error "https://github.com/libusb/libusb/releases/download/v$VERSION/libusb-$VERSION.tar.bz2" -o "$ARCHIVE"
echo "$SHA256  $ARCHIVE" | shasum -a 256 -c - >&2
tar -xjf "$ARCHIVE" -C "$CACHE"
cd "$CACHE/libusb-$VERSION"
ac_cv_func_pipe2=no MACOSX_DEPLOYMENT_TARGET=14.0 CFLAGS="-O2 -mmacosx-version-min=14.0" LDFLAGS="-mmacosx-version-min=14.0" \
  ./configure --disable-dependency-tracking --prefix="$PREFIX" >&2
make -j "$(sysctl -n hw.logicalcpu)" >&2
make install >&2
echo "$PREFIX"
