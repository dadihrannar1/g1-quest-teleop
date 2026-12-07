# Quest 3 teleop for the Unitree G1

Control the G1's arms and Inspire RH56E2 hands from a Meta Quest 3 while watching through
the robot's head camera. Built on Unitree's
[xr_teleoperate](https://github.com/unitreerobotics/xr_teleoperate) (commit `7e5026e`), run in
Docker so nothing touches the Isaac Sim installs on this workstation.

Full write-up (what was changed, why, problems and fixes, how to undo everything; private):
[G1 Quest 3 teleop: setup log](https://claude.ai/artifact/RfBUV2q5CsQF8ge8Aez6SL)

## Session (teleop runs on the robot's PC2, no cable needed)

The robot hangs on the gantry, someone holds the remote, and the Quest and this PC are on the same
Wi-Fi as the robot's PC2. PC2's Wi-Fi address goes in `lab.env` (copy `lab.env.example`; in our lab,
a filled-in copy is on PC2 in `~/quest_teleop/lab.env`).

```bash
./onrobot.sh camera start      # after each robot power-up
./onrobot.sh hands             # terminal 1, keep running
./onrobot.sh teleop            # terminal 2; arms rise slowly to the initial pose
```

1. Quest browser: the address `onrobot.sh` prints (`https://<PC2_WIFI>:8012/?ws=wss://<PC2_WIFI>:8012`)
   → Virtual Reality, controllers down. Retry if it says "Websocket session is missing".
2. Wait for `websocket is connected` in terminal 2 and the camera image in the headset.
3. Operator in the initial pose (upper arms down, elbows at 90°, forearms forward), then press `r`.
4. Finish: arms near the initial pose, press `q`, then damping on the remote.

**Emergency:** L2 + B on the remote (damping), then `./onrobot.sh kill`. Never `q` or
Ctrl+C while an arm is caught: both drive the arms home.

Never run teleop on this PC and on PC2 at the same time.

**With the legs (walking):** `./onrobot.sh walk` instead of `teleop` runs xr_teleoperate's
`--motion` mode. Unitree's own controller keeps balance and walks; teleop only commands the
arms and hands. The robot stands on the floor in Regular mode (R1+X), in the gantry harness as a
fall catch, and a second person walks it with the remote. Never use `teleop` (gantry mode) on a
standing robot: it switches the balance controller off. L2 + B here makes the whole robot go limp.

- Gantry teleop leaves the robot in debug mode; restart the robot before walking. `./onrobot.sh mode`
  shows the mode, and `walk` refuses to start in debug mode.
- Heavy hands held far forward tip the robot over, so walk mode caps the forward reach of the hand
  targets at 0.32 m from the pelvis (initial pose ≈ 0.25 m, arms straight out ≈ 0.40 m). Tune it with
  `ARM_MAX_REACH=0.30 ./onrobot.sh walk`; `ARM_MAX_REACH=0` disables it.
- In walk mode the arm channel also holds the waist stiff, so Unitree's controller cannot bend the
  waist to counterbalance.

After changing anything here, `./onrobot.sh update` copies the files to PC2 and rebuilds its image.

## Files

| File | Purpose |
| --- | --- |
| `Dockerfile` / `Dockerfile.pc2` | Teleop image for this PC (x86) / for PC2 (ARM, built on PC2 in `~/quest_teleop`) |
| `run.sh` | Start a container on the current machine: teleop (default), `hands`, `handtest`, `shell` |
| `onrobot.sh` | Run `camera`, `hands`, `handtest`, `teleop`, `walk`, `kill`, `mode`, `update` on PC2 over SSH |
| `check_mode.py` | Read-only check: debug mode or Unitree's motion controller active |
| `inspire_hands.py` | Modbus-to-DDS bridge for the two hands (wraps inspire_hand_ws, pins DDS to one NIC) |
| `hand_test.py` | Open/close the hands without the Quest (`--fingers`, `--hold`) |
| `pc2_camera.sh` | Start/stop/status/log of the head-camera server (teleimager v2.0.8) on PC2 |
| `lab.env.example` | Template for `lab.env` (not in git): PC2's Wi-Fi address |
| `patches/gentle_start.patch` | Slow start for the arms in Unitree's arm controller (`ARM_GENTLE_START=0` disables) |
| `patches/walk_reach_limit.patch` | Forward reach cap for the hands in walk mode (`ARM_MAX_REACH`) |
| `certs/` | Self-signed TLS cert for the Quest browser (also copied to PC2) |
| `source/` | Copy of the code inside the image, for reading (see below); not in git, not used by the build |

## Reading the code

`source/` holds the code that runs inside the image, copied out with `docker cp`:

| Folder | What it is |
| --- | --- |
| `source/xr_teleoperate` | Unitree's teleop program at `7e5026e` with its submodules (televuer, teleimager, dex-retargeting) and our two patches applied |
| `source/unitree_sdk2_python` | Unitree's Python SDK: DDS publish/subscribe, message types, the motion switcher |
| `source/inspire_hand_sdk` | Modbus driver for the hands, used by `inspire_hands.py` |

Open it with `code source/xr_teleoperate`. It is a git repository, so `git diff` there shows exactly
what we changed in Unitree's code (our lines are marked `[quest_teleop]`).

`source/` is not in this repository (400 MB). After building the image, recreate it with:

```bash
mkdir -p source && c=$(docker create quest-teleop:7e5026e)
docker cp $c:/opt/xr_teleoperate source/xr_teleoperate
docker cp $c:/opt/unitree_sdk2_python source/unitree_sdk2_python
docker cp $c:/opt/inspire_hand_ws/inspire_hand_sdk source/inspire_hand_sdk
docker rm $c
```

### Where the data goes

```
Quest browser (WebXR)
  │  head, wrist and finger poses over port 8012
  ▼
televuer.py               web server (Vuer); receives the poses
tv_wrapper.py             converts them to the robot's frame: wrist poses relative to the
                          robot's waist (x forward, y left, z up), 25 finger points per hand
  ▼
teleop_hand_and_arm.py    main loop, 30 times a second
  ├─ arms:  robot_arm_ik.py         inverse kinematics: two wrist poses → 14 arm joint angles
  │         robot_arm.py            own thread, 250 times a second: sends the angles to the motors
  │                                 (rt/lowcmd in gantry mode, rt/arm_sdk in walk mode)
  └─ hands: robot_hand_inspire.py   own process: finger points → 6 values per hand (dex-retargeting)
                                    → DDS topics rt/inspire_hand/ctrl/l and /r
                                    → inspire_hands.py (our bridge) → Modbus TCP → the hands

Camera: teleimager server on PC2 → WebRTC (port 60001) straight to the Quest, not through teleop
```

### Reading order

Paths are inside `source/xr_teleoperate/teleop/`; line numbers are for this copy.

| | File | What to look at |
| --- | --- | --- |
| 1 | `teleop_hand_and_arm.py` | The whole program in 600 lines. Options (line 76), setup: camera, Quest server, gantry or walk mode (106–260), the `r`/`q` keys (53), main loop (299): read the Quest (329), reach limit (380), IK (386), send to the arms (389). Go home on exit (554) |
| 2 | `televuer/src/televuer/tv_wrapper.py` | `get_tele_data` (284): the frame conversions. Line 117: the robot's waist is taken to be 0.15 m behind and 0.45 m below your head, so the hand targets depend on where your hands are relative to your head |
| 3 | `robot_control/robot_arm_ik.py` | `G1_29_ArmIK` (18): loads the URDF from `assets/g1/`, locks every joint except the arms (43), then sets up an optimisation solved by IPOPT (142–178). It minimises wrist position error ×50, rotation error, joints far from zero ×0.02 and change from the last solution ×0.1. `solve_ik` (253) |
| 4 | `robot_control/robot_arm.py` | `G1_29_ArmController` (80): gains (87–91), the 250 Hz loop `_ctrl_motor_state` (209), our gentle start (126–206), go home (271). Motor numbers: `G1_29_JointIndex` (363) |
| 5 | `robot_control/robot_hand_inspire.py` | `Inspire_Controller_FTP` (166): the retargeting and scaling to 0–1000 (270–317) |
| 6 | `utils/motion_switcher.py` | How gantry mode switches off Unitree's controller (`Enter_Debug_Mode`, line 15) |

`hand_test.py` in this folder is the shortest example of commanding the robot over DDS.

### Changing the code

Editing `source/` does not change what runs; the image has its own copy. To make a change stick:

1. Edit in `source/xr_teleoperate` and mark the lines with `[quest_teleop]`.
2. Save it as a patch, one patch per upstream file, e.g.
   `git -C source/xr_teleoperate diff -- teleop/teleop_hand_and_arm.py > patches/walk_reach_limit.patch`
   (a change to a file without a patch goes in a new `patches/<name>.patch`).
3. Rebuild both images (below).

## With a cable instead (fallback)

The robot network has no DHCP, so the NIC on the cable needs a static address such as
`192.168.123.222/24` (no gateway); bring its profile up again after every robot power-up.

```bash
source lab.env
./run.sh hands --network-interface=eno1
./run.sh --input-mode=hand --arm=G1_29 --ee=inspire_ftp --network-interface=eno1 --img-server-ip=$PC2_WIFI
```

Quest page: `https://<this PC's Wi-Fi address>:8012/?ws=wss://<this PC's Wi-Fi address>:8012`. The camera
address stays PC2's Wi-Fi address, because the Quest fetches the video straight from PC2.

## Rebuilding

```bash
docker build -t quest-teleop:7e5026e .   # this PC
./onrobot.sh update                      # PC2: copies the files from this folder and rebuilds there
```

Both images apply every file in `patches/` on top of Unitree's code.
