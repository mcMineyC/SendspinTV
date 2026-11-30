#!/bin/sh
# Install, wait for the app to load again, and leave the box on the main menu.
IP="$1"; cd "$(dirname "$0")/.."
tools/atv.sh "$IP" ': > /var/mobile/Library/Logs/SendspinTV.log; touch /var/mobile/Library/Caches/ssdebug' || exit 1
tools/install.sh "$IP" || exit 1
n=0; until tools/atv.sh "$IP" 'grep -q "debug channel" /var/mobile/Library/Logs/SendspinTV.log' 2>/dev/null || [ $n -ge 30 ]; do n=$((n+1)); sleep 4; done
sleep 6; echo ready
