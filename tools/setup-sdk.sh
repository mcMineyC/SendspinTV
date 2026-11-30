#!/bin/sh
# Fetch the iOS 9.3 SDK from theos/sdks and patch it so the current Xcode linker
# accepts it for armv7 (iOS 8) builds. Result: vendor/sdk/iPhoneOS9.3.sdk
#   tools/setup-sdk.sh [dest-dir]       (default: vendor/sdk)
set -e
cd "$(dirname "$0")/.."
DEST="${1:-vendor/sdk}"
SDK=iPhoneOS9.3.sdk
if [ -d "$DEST/$SDK" ]; then echo "$DEST/$SDK already exists"; exit 0; fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
git clone -q --depth 1 --filter=blob:none --sparse https://github.com/theos/sdks.git "$TMP/sdks"
git -C "$TMP/sdks" sparse-checkout set "$SDK"

mkdir -p "$DEST"
cp -R "$TMP/sdks/$SDK" "$DEST/"
cd "$DEST/$SDK"
# 1. The stubs list i386/x86_64 next to the arm slices; the modern linker rejects them for iOS.
find . -name '*.tbd' -print0 | xargs -0 perl -pi -e \
  'if (/^\s*(- )?archs:/) { s/,\s*i386//g; s/,\s*x86_64//g; s/i386,\s*//g; s/x86_64,\s*//g; }'
# 2. libSystem re-exports liblaunch, which has no stub in this SDK.
perl -pi -e 's{/usr/lib/system/liblaunch.dylib,\s*}{}' usr/lib/libSystem.tbd
echo "SDK ready: $DEST/$SDK"
