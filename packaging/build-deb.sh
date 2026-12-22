#!/bin/bash
# Build the app and pack it as a .deb.
#   packaging/build-deb.sh <version>      e.g. 1.2.0 or v1.2.0-beta1  -> out/SendspinTV_<version>.deb
# Needs macOS with Xcode or its Command Line Tools, and ldid (brew install ldid). Fetches the iOS SDK if missing.
# Install on the Apple TV:  dpkg -i SendspinTV_<version>.deb      Remove:  dpkg -r com.sendspintv
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
V="${1:-}"; V="${V#v}"
[[ "$V" =~ ^[0-9]+(\.[0-9]+)*(-[A-Za-z0-9.]+)?$ ]] || { echo "usage: $0 <version>, like 1.2.0 or 1.2.0-beta1" >&2; exit 1; }
DEB_VERSION="${V/-/~}"                 # "~" sorts before the final release in dpkg

W="$ROOT/out/deb"; S="$W/root"; C="$W/control"
rm -rf "$W"; mkdir -p "$S" "$C"

sh tools/setup-sdk.sh
make

A="$S/Applications/AppleTV.app"; KEY=com.apple.frontrow.appliance.sendspintv
APP="$A/Appliances/SendspinTV.frappliance"
mkdir -p "$A/Appliances"
cp -R build/SendspinTV.frappliance "$A/Appliances/"
for k in CFBundleVersion CFBundleShortVersionString; do
  /usr/libexec/PlistBuddy -c "Set :$k ${V%%-*}" "$APP/Info.plist"
done
cp Resources/AppIcon.png "$A/$KEY@720p.png"
cp Resources/AppIcon.png "$A/$KEY@1080p.png"

find "$S" -type d -exec chmod 755 {} +
find "$S" -type f -exec chmod 644 {} +
chmod 755 "$APP/SendspinTV"

sed -e "s/@VERSION@/$DEB_VERSION/" -e "s/@SIZE@/$(du -sk "$S" | cut -f1)/" packaging/debian/control.in > "$C/control"
for f in postinst postrm; do install -m 755 "packaging/debian/$f" "$C/$f"; done
chmod 644 "$C/control"

# A .deb is an ar archive of these three members, in this order. gzip: the box has dpkg 1.18.
pack() { COPYFILE_DISABLE=1 tar --format ustar --uid 0 --gid 0 --uname root --gname wheel -C "$1" -czf "$2" .; }
pack "$C" "$W/control.tar.gz"
pack "$S" "$W/data.tar.gz"
echo 2.0 > "$W/debian-binary"
OUT="$ROOT/out/SendspinTV_$V.deb"
rm -f "$OUT"
(cd "$W" && ar -qcS "$OUT" debian-binary control.tar.gz data.tar.gz)
echo "built $OUT"
