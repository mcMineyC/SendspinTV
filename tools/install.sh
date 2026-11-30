#!/bin/sh
# Copy the appliance to the Apple TV and restart its UI.
#   tools/install.sh <ip> [dir]   dir holds SendspinTV.frappliance (default: build/,
#                                 or e.g. where a downloaded release was unpacked)
set -e
IP="$1"; [ -n "$IP" ] || { echo "usage: $0 <ip> [dir containing SendspinTV.frappliance]" >&2; exit 1; }
SRC=""
if [ -n "$2" ]; then SRC="$(cd "$2" && pwd)"; fi
cd "$(dirname "$0")/.."
SRC="${SRC:-build}"
NAME=SendspinTV
[ -d "$SRC/$NAME.frappliance" ] || { echo "no $NAME.frappliance in $SRC" >&2; exit 1; }
KEY=com.apple.frontrow.appliance.sendspintv
DEST=/Applications/AppleTV.app/Appliances
COPYFILE_DISABLE=1 tar -C "$SRC" -cf - $NAME.frappliance | tools/atv.sh "$IP" "
  set -e
  mkdir -p $DEST && rm -rf $DEST/$NAME.frappliance && tar -C $DEST -xf - 
  chown -R root:wheel $DEST/$NAME.frappliance
  B=$DEST/$NAME.frappliance
  if [ -f \$B/AppIcon.png ]; then
    cp \$B/AppIcon.png /Applications/AppleTV.app/$KEY@720p.png
    cp \$B/AppIcon.png /Applications/AppleTV.app/$KEY@1080p.png
    mkdir -p /var/mobile/Library/Caches/AppleTV/MainMenu
    cp \$B/AppIcon.png /var/mobile/Library/Caches/AppleTV/MainMenu/$KEY@720.png
    cp \$B/AppIcon.png /var/mobile/Library/Caches/AppleTV/MainMenu/$KEY@1080.png
    chown -R mobile:mobile /var/mobile/Library/Caches/AppleTV/MainMenu
  fi
  rm -f /var/mobile/Library/Caches/SendspinTV.boot
  killall AppleTV 2>/dev/null || true
  echo installed
"
