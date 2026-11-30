#!/bin/sh
# End-to-end test of the Sendspin core on the Mac against a real server.
#   tools/mac/e2e.sh <venv> <audio file> [seconds] [extra sstest stdin commands file]
# <venv> has `sendspin` (and aiosendspin) installed. Logs go to build/mac/e2e/.
set -e
cd "$(dirname "$0")/../.."
VENV="$1"; AUDIO="$2"; SECS="${3:-40}"; CMDS="$4"
OUT=build/mac/e2e; mkdir -p "$OUT"; rm -f "$OUT"/*.log
STORE="$OUT/store.json"
if [ -n "$CMDS" ]; then
  SS_NAME="SendspinTV Test" build/mac/sstest "$STORE" "$SECS" < "$CMDS" > "$OUT/client.log" 2>&1 &
else
  SS_NAME="SendspinTV Test" build/mac/sstest "$STORE" "$SECS" < /dev/null > "$OUT/client.log" 2>&1 &
fi
CLIENT=$!
sleep 1
"$VENV/bin/sendspin" serve "$AUDIO" --port 8937 --name "Lab Server" --client ws://127.0.0.1:8928/sendspin > "$OUT/server.log" 2>&1 &
SERVER=$!
wait $CLIENT || true
kill $SERVER 2>/dev/null || true
wait $SERVER 2>/dev/null || true
echo "logs in $OUT"
