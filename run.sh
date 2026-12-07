#!/usr/bin/env bash
# Run xr_teleoperate in Docker.
#   ./run.sh --input-mode=hand --arm=G1_29 --ee=inspire_dfx --network-interface=<robot NIC>
#   ./run.sh hands --network-interface=<robot NIC>   # Inspire hand DDS bridge, keep it running
#   ./run.sh handtest --network-interface=<robot NIC> # open/close the hands (bridge must run)
#   ./run.sh shell        # bash inside the container (e.g. for televuer's example tests)
# Other arguments are passed straight to teleop_hand_and_arm.py.
set -euo pipefail
cd "$(dirname "$0")"
IMAGE=quest-teleop:7e5026e

# Self-signed cert for the Quest browser (the Pico/Quest variant from Unitree's README).
if [[ ! -f certs/cert.pem ]]; then
  mkdir -p certs
  openssl req -x509 -nodes -days 365 -newkey rsa:2048 -subj "/CN=xr-teleoperate" \
    -keyout certs/key.pem -out certs/cert.pem
fi
mkdir -p data

# The robot network has no DHCP; if the cable was re-plugged or the robot power-cycled,
# NetworkManager may have fallen back to another profile on that NIC.
for arg in "$@"; do
  if [[ "$arg" == --network-interface=* ]]; then
    nic=${arg#*=}
    if ! ip -4 -o addr show dev "$nic" 2>/dev/null | grep -q ' 192\.168\.123\.'; then
      echo "error: $nic has no 192.168.123.x address; bring up its static robot-network profile (nmcli connection up ...)" >&2
      exit 1
    fi
  fi
done

# Container names: only one of each can run at a time, and `docker kill teleop` stops the
# teleop program at once (no go-home move), e.g. after L2+B on the remote.
entry=(--name teleop)
if [[ "${1:-}" == "shell" ]]; then
  shift
  entry=(--entrypoint bash)
elif [[ "${1:-}" == "hands" ]]; then
  shift
  entry=(--name hands --entrypoint python)
  set -- /opt/quest_teleop/inspire_hands.py "$@"
elif [[ "${1:-}" == "handtest" ]]; then
  shift
  entry=(--name handtest --entrypoint python)
  set -- /opt/quest_teleop/hand_test.py "$@"
fi

# On the robot's PC2 (aarch64), keep teleop off CPUs 0-2, which teleimager pins itself to.
cpus=()
if [[ "$(uname -m)" == "aarch64" ]]; then
  cpus=(--cpuset-cpus=3-7)
fi

# Gentle-start settings (patches/gentle_start.patch) are passed through when set, e.g.
#   ARM_SLOW_SPEED=0.3 ./run.sh ...      ARM_GENTLE_START=0 ./run.sh ...   (upstream behaviour)
# Host networking: CycloneDDS discovery needs multicast on the robot NIC, and the Quest
# connects to the Vuer server on port 8012 of this PC.
exec docker run --rm -it --network host \
  --user "$(id -u):$(id -g)" \
  -e ARM_GENTLE_START -e ARM_SLOW_SPEED -e ARM_SLOW_TIME -e ARM_RAMP_TIME -e ARM_MAX_REACH \
  -v "$PWD/certs:/certs:ro" \
  -v "$PWD/data:/opt/xr_teleoperate/teleop/utils/data" \
  "${cpus[@]}" "${entry[@]}" "$IMAGE" "$@"
