#!/usr/bin/env python
"""Open and close the G1's Inspire hands through the DDS bridge (no Quest needed).

Needs the hand bridge running in another terminal (./run.sh hands --network-interface=eno1).
Sends the same angle-only commands (mode 1) that xr_teleoperate sends, so no speed or force
setting in the hands is changed. Angles are ramped in small steps rather than jumped.
Thumb rotation stays where it is; the four fingers close before the thumb bends, as in
the vendor example, so the thumb does not hit the fingers.

At the end, any finger that is stuck short of its target while drawing current is told to
hold where it is, so it stops pushing against whatever blocks it.

Inspire angle scale: 0 = closed, 1000 = open.
Order: pinky, ring, middle, index, thumb bend, thumb rotation.

    ./run.sh handtest --network-interface=eno1 [--side l|r|both] [--cycles 2]
    ./run.sh handtest --network-interface=eno1 --side r --fingers index --ramp 3
    ./run.sh handtest --network-interface=eno1 --side r --hold     # stop all pushing, no motion
"""
import argparse
import sys
import time

from unitree_sdk2py.core.channel import ChannelFactoryInitialize, ChannelPublisher, ChannelSubscriber
from inspire_sdkpy import inspire_dds, inspire_hand_defaut

RATE_HZ = 50
NAMES = ["pinky", "ring", "middle", "index", "thumb_bend", "thumb_rot"]
FINGERS = {"pinky": 0, "ring": 1, "middle": 2, "index": 3, "thumb": 4}
STUCK_ANGLE = 100     # further than this from the command counts as not reached
STUCK_CURRENT = 100   # mA; a motor drawing this while not moving is pushing on something


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--network-interface", required=True)
    p.add_argument("--side", choices=["l", "r", "both"], default="both")
    p.add_argument("--cycles", type=int, default=2)
    p.add_argument("--ramp", type=float, default=1.5, help="seconds per open/close movement")
    p.add_argument("--fingers", default="pinky,ring,middle,index,thumb",
                   help="comma list of fingers to move: pinky,ring,middle,index,thumb")
    p.add_argument("--hold", action="store_true", help="command every joint to its measured angle and exit")
    args = p.parse_args()
    sides = ["l", "r"] if args.side == "both" else [args.side]
    try:
        moving = sorted({FINGERS[f.strip()] for f in args.fingers.split(",") if f.strip()})
    except KeyError as e:
        p.error(f"unknown finger {e}; choose from {', '.join(FINGERS)}")
    fingers4 = [j for j in moving if j < 4]
    thumb = 4 in moving

    ChannelFactoryInitialize(0, args.network_interface)
    pubs, subs, latest = {}, {}, {}
    for s in sides:
        pubs[s] = ChannelPublisher(f"rt/inspire_hand/ctrl/{s}", inspire_dds.inspire_hand_ctrl)
        pubs[s].Init()
        subs[s] = ChannelSubscriber(f"rt/inspire_hand/state/{s}", inspire_dds.inspire_hand_state)
        subs[s].Init(lambda m, s=s: latest.__setitem__(s, (time.time(), list(m.angle_act), list(m.current))), 10)

    def read_state(s, timeout=3.0):
        """Return (angles, currents) from the first state message that arrives after this call."""
        t0, end = time.time(), time.time() + timeout
        while time.time() < end:
            got = latest.get(s)
            if got is not None and got[0] >= t0:
                return got[1], got[2]
            time.sleep(0.02)
        return None

    def show(s, label, st):
        if st is None:
            print(f"[{s}] {label:<14} no state")
            return
        ang, cur = st
        line = " ".join(f"{n}={a}" for n, a in zip(NAMES, ang))
        busy = [f"{n}={c}mA" for n, c in zip(NAMES, cur) if c > STUCK_CURRENT]
        print(f"[{s}] {label:<14} {line}" + (f"   current: {' '.join(busy)}" if busy else ""))

    def send(targets):
        for s in sides:
            cmd = inspire_hand_defaut.get_inspire_hand_ctrl()
            cmd.angle_set = [int(round(v)) for v in targets[s]]
            cmd.mode = 0b0001
            pubs[s].Write(cmd)

    current = {}
    for s in sides:
        st = read_state(s)
        if st is None:
            print(f"No state from hand '{s}'. Is the bridge running? (./run.sh hands --network-interface=...)")
            return 1
        current[s] = [float(v) for v in st[0]]
        show(s, "start", st)

    def hold_stuck(all_joints=False):
        """Re-command joints to their measured angle: all of them, or only the stuck ones."""
        held = False
        for s in sides:
            st = read_state(s, 1.0)
            if st is None:
                continue
            ang, cur = st
            for j in range(6):
                stuck = abs(ang[j] - current[s][j]) > STUCK_ANGLE and cur[j] > STUCK_CURRENT
                if all_joints or stuck:
                    if stuck:
                        print(f"[{s}] {NAMES[j]} stuck at {ang[j]} (commanded {int(current[s][j])}, "
                              f"{cur[j]} mA): now holding at {ang[j]}")
                    current[s][j] = float(ang[j])
                    held = True
        if held:
            for _ in range(5):
                send(current)
                time.sleep(0.05)

    if args.hold:
        hold_stuck(all_joints=True)
        time.sleep(0.5)
        for s in sides:
            show(s, "holding", read_state(s, 1.0))
        return 0

    def move(goal_by_joint, label):
        """Ramp the given joints (index -> angle) from the current command to the goal."""
        goal_by_joint = {j: g for j, g in goal_by_joint.items() if j in moving}
        if not goal_by_joint:
            return
        start = {s: list(current[s]) for s in sides}
        steps = max(1, int(args.ramp * RATE_HZ))
        for k in range(1, steps + 1):
            a = k / steps
            for s in sides:
                for j, g in goal_by_joint.items():
                    current[s][j] = start[s][j] + (g - start[s][j]) * a
            send(current)
            time.sleep(1.0 / RATE_HZ)
        time.sleep(0.5)
        for s in sides:
            show(s, label, read_state(s, 1.0))

    opened = {j: 1000 for j in fingers4}
    closed = {j: 0 for j in fingers4}
    try:
        for c in range(args.cycles):
            print(f"--- cycle {c + 1}/{args.cycles}")
            move({4: 1000}, "thumb open")
            move(opened, "open")
            time.sleep(0.5)
            move(closed, "fingers closed")
            move({4: 0}, "fist")
            time.sleep(0.5)
        move({4: 1000}, "thumb open")
        move(opened, "open")
        print("done: hands left open")
    except KeyboardInterrupt:
        print("interrupted")
    hold_stuck()
    return 0


if __name__ == "__main__":
    sys.exit(main())
