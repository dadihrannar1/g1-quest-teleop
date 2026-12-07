#!/usr/bin/env python
"""DDS bridge for the G1's two Inspire hands (RH56E2, Modbus TCP on port 6000).

Publishes rt/inspire_hand/state/{l,r} and rt/inspire_hand/touch/{l,r} and applies
rt/inspire_hand/ctrl/{l,r}, which is what xr_teleoperate's `--ee=inspire_ftp` talks to.

This is inspire_hand_ws's example/Headless_driver_double.py with one change: DDS is bound
to the robot NIC. ModbusDataHandler's own `network` argument is inverted upstream, so it
is ignored; each process initializes the channel factory itself and passes initDDS=False.
At startup the driver only clears the hands' error flags; it moves them only when a ctrl
message arrives.

    ./run.sh hands --network-interface=eno1
"""
import argparse
import multiprocessing as mp
import sys
import time


def worker(ip, side, iface):
    from unitree_sdk2py.core.channel import ChannelFactoryInitialize
    from inspire_sdkpy import inspire_sdk

    ChannelFactoryInitialize(0, iface)
    handler = inspire_sdk.ModbusDataHandler(ip=ip, LR=side, device_id=1, initDDS=False)
    print(f"[{side}] {ip}: bridging to DDS on {iface}", flush=True)
    n, t0, last = 0, time.perf_counter(), time.perf_counter()
    while True:
        handler.read()
        n += 1
        time.sleep(0.001)
        now = time.perf_counter()
        if now - last >= 10:
            print(f"[{side}] {ip}: {n / (now - t0):.1f} Hz state rate", flush=True)
            last = now


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--network-interface", required=True, help="robot NIC, e.g. eno1")
    p.add_argument("--left-ip", default="192.168.123.210")
    p.add_argument("--right-ip", default="192.168.123.211")
    args = p.parse_args()

    ctx = mp.get_context("spawn")
    procs = [ctx.Process(target=worker, args=(args.right_ip, "r", args.network_interface), daemon=True),
             ctx.Process(target=worker, args=(args.left_ip, "l", args.network_interface), daemon=True)]
    for proc in procs:
        proc.start()
        time.sleep(0.6)
    try:
        while all(proc.is_alive() for proc in procs):
            time.sleep(0.5)
        print("a hand process exited; stopping", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 0
    finally:
        for proc in procs:
            proc.terminate()


if __name__ == "__main__":
    sys.exit(main())
