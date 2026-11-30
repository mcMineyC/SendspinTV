#!/bin/sh
# Scripted end-to-end test: tools/mac/lab_server.py against build/mac/sstest.
#   tools/mac/lab.sh <venv>
# The client sends controller commands at fixed times (pause, play, next, seek).
# Logs: build/mac/lab/{client,server}.log
set -e
cd "$(dirname "$0")/../.."
VENV="$1"
OUT=build/mac/lab; mkdir -p "$OUT"; rm -f "$OUT"/*
STORE="$OUT/store.json"
TOKEN=$(SS_TOKEN=1 build/mac/sstest "$STORE" 2>/dev/null | awk '/^TOKEN /{print $2}')
( sleep 6; echo "cmd pause"; sleep 1; echo "cmd play"; sleep 1; echo "cmd next"; sleep 1; echo "seek 5000"; sleep 1; echo "vol 70"; sleep 60 ) |
  SS_DEBUG=1 SS_NAME="SendspinTV Lab" build/mac/sstest "$STORE" 52 > "$OUT/client.log" 2>&1 &
CLIENT=$!
sleep 1
"$VENV/bin/python" tools/mac/lab_server.py ws://127.0.0.1:8928/sendspin "$TOKEN" 50 > "$OUT/server.log" 2>&1 &
SERVER=$!
wait $CLIENT || true
kill $SERVER 2>/dev/null || true
echo "logs in $OUT"
