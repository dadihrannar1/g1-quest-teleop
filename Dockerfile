# Host side of Unitree's xr_teleoperate (Quest 3 -> G1), kept in a container so it
# never touches the Isaac Sim / Isaac Lab Pythons on this machine.
# Follows the install steps in xr_teleoperate's README_zh-CN.md (the English README
# leaves out the dex-retargeting and requirements.txt steps).
FROM condaforge/miniforge3:24.11.3-0

# 7e5026e pins teleimager v2.0.8; PC2 must run the same teleimager version.
ARG XR_TELEOP_COMMIT=7e5026e
ARG UNITREE_SDK2_PY_COMMIT=814556d

# libgl1/libglib2.0-0: runtime libs for the (non-headless) opencv-python televuer pulls in.
RUN apt-get update \
 && apt-get install -y --no-install-recommends git libgl1 libglib2.0-0 \
 && rm -rf /var/lib/apt/lists/*

# Same base env as Unitree's README; conda only exists inside this image.
# libjpeg-turbo is the system lib behind teleimager 2.x's PyTurboJPEG.
RUN mamba create -y -n tv -c conda-forge python=3.10 pinocchio=3.1.0 numpy=1.26.4 libjpeg-turbo \
 && mamba clean -afy
ENV PATH=/opt/conda/envs/tv/bin:$PATH

# Keep numpy at the version pinocchio and torch were built against for every pip step.
# vuer 0.0.60 asks for params-proto>=2.13.0 with no upper bound, but params-proto 3.x
# (Jan 2026) dropped `Flag`, which vuer.server imports; 2.13.2 was current at vuer's release.
RUN printf 'numpy==1.26.4\nparams-proto==2.13.2\n' > /opt/pip-constraints.txt
ENV PIP_CONSTRAINT=/opt/pip-constraints.txt PIP_NO_CACHE_DIR=1

# Full clones, so the submodule commits pinned by XR_TELEOP_COMMIT can be checked out.
RUN git clone https://github.com/unitreerobotics/xr_teleoperate.git /opt/xr_teleoperate \
 && cd /opt/xr_teleoperate \
 && git checkout ${XR_TELEOP_COMMIT} \
 && git submodule update --init

WORKDIR /opt/xr_teleoperate/teleop
RUN cd teleimager && pip install -e . \
 && cd ../televuer && pip install -e .

# dex-retargeting: CPU torch instead of the multi-GB CUDA wheel, and --no-deps so pip's
# "pin" package can't shadow the conda pinocchio 3.1.0.
RUN pip install torch==2.3.0 --index-url https://download.pytorch.org/whl/cpu \
 && cd robot_control/dex-retargeting && pip install -e . --no-deps \
 && pip install "pytransform3d>=3.5.0" "nlopt>=2.6.1,<2.8.0" "trimesh>=4.4.0" \
                "anytree>=2.12.0" "pyyaml>=6.0.0" "lxml>=5.2.2" \
 && pip install -r /opt/xr_teleoperate/requirements.txt

RUN git clone https://github.com/unitreerobotics/unitree_sdk2_python.git /opt/unitree_sdk2_python \
 && cd /opt/unitree_sdk2_python \
 && git checkout ${UNITREE_SDK2_PY_COMMIT} \
 && pip install -e .

# Inspire hands over Ethernet (the G1's RH56E2 at 192.168.123.210/.211, Modbus TCP :6000):
# inspire_hand_ws is the Modbus->DDS bridge Unitree's FTP-hand docs point to, and
# xr_teleoperate's --ee=inspire_ftp imports its DDS types. The package __init__ also imports
# its Qt panel, hence PyQt5/pyqtgraph and the Qt runtime libs. --no-deps skips its
# cyclonedds/numpy pins (already satisfied) and the multi-GB requirements.txt (a ROS venv dump).
ARG INSPIRE_HAND_WS_COMMIT=fc754900caaaa82c9b59fb12c1b79ebfd1c1a0e7
RUN apt-get update \
 && apt-get install -y --no-install-recommends libfontconfig1 libfreetype6 libxkbcommon0 \
                    libegl1 libdbus-1-3 \
 && rm -rf /var/lib/apt/lists/*
RUN mkdir /opt/inspire_hand_ws && cd /opt/inspire_hand_ws \
 && git init -q && git remote add origin https://github.com/NaCl-1374/inspire_hand_ws.git \
 && git fetch -q --depth 1 origin ${INSPIRE_HAND_WS_COMMIT} && git checkout -q FETCH_HEAD \
 && rm -f venv_x86.tar.xz \
 && cd inspire_hand_sdk && pip install -e . --no-deps \
 && pip install "pymodbus==3.6.9" pyserial PyQt5 pyqtgraph colorcet

RUN python -c "import pinocchio, casadi; from pinocchio import casadi as cpin; \
import dex_retargeting, televuer, unitree_sdk2py, sshkeyboard, rerun, meshcat, torch; \
from teleimager.client import TeleImageClient; \
from inspire_sdkpy import inspire_dds, inspire_sdk, inspire_hand_defaut; \
print('imports ok: pinocchio', pinocchio.__version__, 'torch', torch.__version__)"

# The container runs as the host user (see run.sh); the IK writes its model cache here.
RUN chmod -R a+rwX /opt/xr_teleoperate/teleop
ENV HOME=/tmp \
    XR_TELEOP_CERT=/certs/cert.pem \
    XR_TELEOP_KEY=/certs/key.pem

COPY inspire_hands.py hand_test.py /opt/quest_teleop/

# Our patches to Unitree's code (patches/): gentle_start.patch = slow arm start: after launch,
# after 'r' and on exit the arms move at ARM_SLOW_SPEED rad/s for ARM_SLOW_TIME s, then
# ramp up to upstream's limit over ARM_RAMP_TIME s. ARM_GENTLE_START=0 restores upstream.
# walk_reach_limit.patch = with --motion, cap how far forward the hands go (ARM_MAX_REACH m,
# default 0.32, pelvis frame; 0 disables), because heavy hands held far forward tip the robot.
COPY patches/ /opt/quest_teleop/patches/
RUN cd /opt/xr_teleoperate && for p in /opt/quest_teleop/patches/*.patch; do git apply "$p" || exit 1; done \
 && python -c "import ast; [ast.parse(open(f).read()) for f in ('teleop/robot_control/robot_arm.py', 'teleop/teleop_hand_and_arm.py')]"

ENTRYPOINT ["python", "teleop_hand_and_arm.py"]
