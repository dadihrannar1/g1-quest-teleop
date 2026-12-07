#!/usr/bin/env bash
# Start/stop the teleimager v2.0.8 head-camera server on the G1's PC2 over SSH.
#   ./pc2_camera.sh start | stop | status | log
# PC2 setup (2026-11-18): conda env `teleimager208` (~/programs/miniconda3), checkout
# ~/unitree/teleimager-v2.0.8, config + certs in ~/.config/teleimager/. Unitree's factory
# teleimager v1.6 (env `teleimager`, ~/unitree/teleimager) is left untouched.
set -euo pipefail
# Cable address if the robot network is reachable, else PC2's Wi-Fi address from lab.env.
if [[ -z "${PC2:-}" ]]; then
  if ping -c1 -W1 192.168.123.164 >/dev/null 2>&1; then PC2=unitree@192.168.123.164
  else
    lab="$(dirname "$0")/lab.env"
    [[ -z "${PC2_WIFI:-}" && -f "$lab" ]] && source "$lab"
    PC2=unitree@${PC2_WIFI:?PC2 Wi-Fi address not set; copy lab.env.example to lab.env and fill it in}
  fi
fi

remote() { ssh -o BatchMode=yes -o ConnectTimeout=5 "$PC2" bash -s -- "$@"; }

# Runs on PC2. The server is found by process name (the kernel cuts it to 15 characters)
# and then checked for our env in its command line. Matching the command line alone
# (pgrep -f) would also match this very shell, whose script contains the same text.
read -r -d '' PC2_SCRIPT <<'EOF' || true
ENV=teleimager208
SERVER=$HOME/programs/miniconda3/envs/$ENV/bin/teleimager-server
LOG=/tmp/teleimager-server.log
pids() {
  for p in $(pgrep -u "$USER" -x teleimager-serv); do
    tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null | grep -q "envs/$ENV/" && echo "$p"
  done
}
ports() { ss -ltn | grep -E ':60000|:60001|:55555' || true; }
case "$1" in
  start)
    if [ -n "$(pids)" ]; then echo "already running (pid $(pids | tr '\n' ' '))"; exit 0; fi
    cd ~
    setsid nohup "$SERVER" > "$LOG" 2>&1 < /dev/null &
    sleep 8
    if [ -n "$(pids)" ]; then echo "started (pid $(pids | tr '\n' ' '))"; ports
    else echo "failed to start; last log lines:"; tail -n 20 "$LOG"; exit 1; fi
    ;;
  stop)
    P=$(pids); [ -z "$P" ] && { echo "not running"; exit 0; }
    kill -INT $P
    for i in $(seq 20); do [ -z "$(pids)" ] && { echo "stopped ($P)"; exit 0; }; sleep 0.5; done
    kill -TERM $P 2>/dev/null; echo "stopped ($P, SIGTERM after 10 s)"
    ;;
  status)
    P=$(pids | tr '\n' ' ')
    if [ -n "$P" ]; then echo "running (pid $P)"; else echo "not running"; fi
    ports
    ;;
  log)
    tail -n 40 "$LOG"
    ;;
esac
EOF

case "${1:-status}" in
  start|stop|status|log) remote "${1:-status}" <<< "$PC2_SCRIPT" ;;
  *) echo "usage: $0 start|stop|status|log" >&2; exit 2 ;;
esac
