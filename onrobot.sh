#!/usr/bin/env bash
# Run the teleop stack ON the G1's PC2 over SSH, so no cable to the robot is needed.
# Works from any computer on the same Wi-Fi as PC2 with SSH access to PC2.
#   ./onrobot.sh camera start|stop|status|log   # head-camera server (teleimager)
#   ./onrobot.sh hands                          # Inspire hand bridge, keep it running
#   ./onrobot.sh handtest [hand_test.py args]   # open/close the hands
#   ./onrobot.sh teleop [extra teleop args]     # arm + hand teleop, balance OFF (robot on the gantry!)
#   ./onrobot.sh walk [extra teleop args]       # same with --motion: Unitree's controller balances/walks
#   ./onrobot.sh kill                           # stop teleop at once, no go-home move
#   ./onrobot.sh mode                           # debug mode (after gantry teleop) or motion controller on
#   ./onrobot.sh update                         # copy this folder's files to PC2 and rebuild its image
# Quest page: https://<PC2 Wi-Fi IP>:8012/?ws=wss://<PC2 Wi-Fi IP>:8012
# PC2's Wi-Fi address comes from lab.env (copy lab.env.example); PC2_WIFI=... overrides it.
# Gantry teleop leaves the robot in debug mode; restart the robot before using `walk`.
# Walk mode caps forward hand reach at ARM_MAX_REACH m (default 0.32), e.g. ARM_MAX_REACH=0.35 ./onrobot.sh walk
set -euo pipefail
cd "$(dirname "$0")"
[[ -z "${PC2_WIFI:-}" && -f lab.env ]] && source lab.env
if [[ -z "${PC2_WIFI:-}" && "${1:-}" =~ ^(camera|mode|hands|handtest|teleop|walk|kill|update)$ ]]; then
  echo "error: PC2's Wi-Fi address is not set; copy lab.env.example to lab.env and fill it in" >&2
  exit 1
fi
PC2_WIFI=${PC2_WIFI:-}
HOST=unitree@$PC2_WIFI
TELEOP_ARGS=(--input-mode=hand --arm=G1_29 --ee=inspire_ftp --network-interface=eth0 --img-server-ip=$PC2_WIFI)

# Gentle-start settings set here are forwarded to the robot.
envs=""
for v in ARM_GENTLE_START ARM_SLOW_SPEED ARM_SLOW_TIME ARM_RAMP_TIME ARM_MAX_REACH; do
  [[ -n "${!v:-}" ]] && envs+="$v=${!v} "
done

on_pc2() { ssh -t -o ConnectTimeout=5 "$HOST" "cd ~/quest_teleop && $envs$*"; }

# Never drive the robot from two computers at once (two arm or hand command streams).
not_running_here() {
  if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "$1"; then
    echo "error: '$1' is running on this computer; stop it before starting it on the robot" >&2
    exit 1
  fi
}

# Read-only query of Unitree's motion switcher on PC2 (exit 0 = controller on, 3 = debug mode).
check_mode() {
  ssh -o ConnectTimeout=5 "$HOST" 'docker run --rm --network host -v ~/quest_teleop/check_mode.py:/check_mode.py:ro \
    --entrypoint python quest-teleop:7e5026e /check_mode.py eth0 2>/dev/null | tail -1; exit ${PIPESTATUS[0]}'
}

# Teleop needs the camera server (it fetches the camera config at start), and the server
# does not start on boot; start it if needed ("already running" otherwise).
ensure_camera() { PC2=$HOST ./pc2_camera.sh start | head -1; }

case "${1:-}" in
  camera)   shift; PC2=$HOST exec ./pc2_camera.sh "$@" ;;
  mode)     check_mode ;;
  hands)    shift; not_running_here hands; on_pc2 ./run.sh hands --network-interface=eth0 "$@" ;;
  handtest) shift; on_pc2 ./run.sh handtest --network-interface=eth0 "$@" ;;
  teleop)   shift; not_running_here teleop
            for a in "$@"; do [[ "$a" == --motion ]] && { echo "use './onrobot.sh walk' for --motion" >&2; exit 2; }; done
            echo "GANTRY MODE: teleop switches off the balance controller; the robot must hang on the gantry."
            ensure_camera
            echo "Quest: https://$PC2_WIFI:8012/?ws=wss://$PC2_WIFI:8012"
            on_pc2 ./run.sh "${TELEOP_ARGS[@]}" "$@" ;;
  walk)     shift; not_running_here teleop
            if ! check_mode; then
              echo "error: walk mode needs Unitree's motion controller. Restart the robot, stand it up with" >&2
              echo "       the remote and select Regular mode (R1+X), then run this again." >&2
              exit 1
            fi
            echo "WALK MODE (--motion): Unitree's controller keeps balance; robot standing in Regular mode (R1+X)."
            ensure_camera
            echo "Quest: https://$PC2_WIFI:8012/?ws=wss://$PC2_WIFI:8012"
            on_pc2 ./run.sh "${TELEOP_ARGS[@]}" --motion "$@" ;;
  kill)     ssh -o ConnectTimeout=5 "$HOST" 'docker kill teleop' ;;
  update)   # build files plus lab.env; certs/ and data/ stay as they are on PC2
            lab=(); [[ -f lab.env ]] && lab=(lab.env)
            tar czf - Dockerfile.pc2 .dockerignore run.sh inspire_hands.py hand_test.py check_mode.py \
                pc2_camera.sh onrobot.sh README.md lab.env.example "${lab[@]}" patches \
              | ssh -o ConnectTimeout=5 "$HOST" 'cd ~/quest_teleop && tar xzf - \
                  && docker build -q -f Dockerfile.pc2 -t quest-teleop:7e5026e . && echo "PC2 image rebuilt"' ;;
  *)        sed -n '2,15p' "$0"; exit 2 ;;
esac
