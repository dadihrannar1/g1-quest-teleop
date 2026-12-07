#!/usr/bin/env python
"""Read-only: report whether Unitree's motion controller is active or the robot is in debug mode.

Exit code 0 = motion controller active (walk mode possible), 3 = debug mode, 1 = no answer.
Gantry-mode teleop releases the controller (debug mode) and does not restore it; restart the robot.
"""
import sys
from unitree_sdk2py.core.channel import ChannelFactoryInitialize
from unitree_sdk2py.comm.motion_switcher.motion_switcher_client import MotionSwitcherClient

ChannelFactoryInitialize(0, sys.argv[1] if len(sys.argv) > 1 else "eth0")
msc = MotionSwitcherClient()
msc.SetTimeout(2.0)
msc.Init()
status, result = msc.CheckMode()
if status != 0 or result is None:
    print(f"no answer from the motion switcher (status {status})")
    sys.exit(1)
if not result.get("name"):
    print("debug mode: Unitree's motion controller is off (gantry teleop ran since the robot started)")
    sys.exit(3)
print(f"motion controller active: {result.get('name')}")
