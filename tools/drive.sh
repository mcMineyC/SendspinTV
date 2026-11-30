#!/bin/sh
# Drive the app over SSH (development aid; needs the debug flag file on the box).
#   tools/drive.sh <ip> <out.jpg|-> 'key 4' 'key 5' 'wait 2' snap
# Actions: 1 Menu, 3 Up, 4 Down, 5 Select, 6 Left, 7 Right, 10 Play/Pause.
# Runs the commands, waits for them to finish, prints new log lines, and if the
# batch contains "snap" copies the screenshot to <out.jpg>.
IP="$1"; OUT="$2"; shift 2
cd "$(dirname "$0")/.."
CMDS=$(printf '%s\n' "$@")
tools/atv.sh "$IP" "
  C=/var/mobile/Library/Caches; L=/var/mobile/Library/Logs/SendspinTV.log
  touch \$C/ssdebug; n=\$(wc -l < \$L 2>/dev/null || echo 0)
  rm -f \$C/sscmd.done
  printf '%s\n' '$CMDS' > \$C/sscmd.tmp && mv \$C/sscmd.tmp \$C/sscmd
  i=0; until [ -f \$C/sscmd.done ] || [ \$i -ge 300 ]; do sleep 0.2; i=\$((i+1)); done
  [ -f \$C/sscmd.done ] || echo 'TIMEOUT waiting for app (is it running with the debug flag?)'
  tail -n +\$((n+1)) \$L
" >&2
case "$CMDS" in *snap*) [ "$OUT" != "-" ] && tools/atv.sh "$IP" 'cat /var/mobile/Library/Caches/sssnap.jpg' > "$OUT";; esac
