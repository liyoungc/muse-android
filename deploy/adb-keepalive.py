#!/usr/bin/env python3
"""Keep adb connected to an Android phone over the tailnet.

1. If PHONE_IP:5555 is already a "device", do nothing.
2. Otherwise try `adb connect PHONE_IP:5555`.
3. If that fails (e.g. the phone rebooted, which resets `adb tcpip 5555`), find the
   phone's Wireless-debugging port ourselves: Tailscale does not carry the mDNS
   announcement the phone makes on Wi-Fi, but if the tailnet ACL lets this server open
   any TCP port on the phone, so scan its high ports, `adb connect` each open one
   (this server's adb key must already be paired, so the TLS port accepts us), switch that
   connection to `adb tcpip 5555`, and reconnect on 5555.
   The scan runs at most once every SCAN_INTERVAL seconds.

Prerequisite on the phone: Wireless debugging must be switched on (Android may turn it
off after a reboot or when Wi-Fi changes). Nothing on this side can turn it back on.

Env: PHONE_IP (required), ADB (default: adb on PATH), STATE_DIR (default: ~/ws-scrcpy-app).
FORCE_SCAN=1 skips steps 1-2 and the rate limit (for testing).
"""
import asyncio
import os
import subprocess
import sys
import time

ADB = os.environ.get("ADB", "adb")
PHONE = os.environ.get("PHONE_IP") or sys.exit("PHONE_IP is not set")
STATE_DIR = os.environ.get("STATE_DIR", os.path.expanduser("~/ws-scrcpy-app"))
FIXED = f"{PHONE}:5555"
PORT_RANGE = range(30000, 65536)  # Android picks the TLS port from the ephemeral range
CONCURRENCY = 400
CONNECT_TIMEOUT = 2.0
SCAN_INTERVAL = 300
STAMP = os.path.join(STATE_DIR, ".adb-keepalive-lastscan")
# ws-scrcpy's device tracker remembers every serial adb ever showed (even ones we only
# probed and disconnected) as red "offline" rows until it restarts. Touch this file when
# we probed other ports; the systemd unit's ExecStartPost restarts ws-scrcpy if it exists.
DIRTY = os.path.join(STATE_DIR, ".tracker-dirty")


def adb(*args, timeout=15):
    try:
        r = subprocess.run([ADB, *args], capture_output=True, text=True, timeout=timeout)
        return (r.stdout + r.stderr).strip()
    except subprocess.TimeoutExpired:
        return "timeout"


def state(serial):
    return adb("-s", serial, "get-state", timeout=8)


async def open_ports():
    sem = asyncio.Semaphore(CONCURRENCY)
    found = []

    async def probe(port):
        async with sem:
            try:
                _, w = await asyncio.wait_for(asyncio.open_connection(PHONE, port), CONNECT_TIMEOUT)
                w.close()
                found.append(port)
            except (OSError, asyncio.TimeoutError):
                pass

    await asyncio.gather(*(probe(p) for p in PORT_RANGE))
    return sorted(found)


def log(msg):
    print(msg, flush=True)


def main():
    force = os.environ.get("FORCE_SCAN") == "1"
    if not force:
        if state(FIXED) == "device":
            return 0
        adb("disconnect", FIXED)
        out = adb("connect", FIXED)
        if state(FIXED) == "device":
            log(f"reconnected {FIXED}: {out}")
            return 0
        try:
            if time.time() - os.path.getmtime(STAMP) < SCAN_INTERVAL:
                log(f"{FIXED} down; last scan was < {SCAN_INTERVAL}s ago, waiting")
                return 1
        except FileNotFoundError:
            pass
    with open(STAMP, "w"):
        pass

    t0 = time.time()
    ports = [p for p in asyncio.run(open_ports()) if p != 5555]
    log(f"scan {PHONE}: open ports {ports} ({time.time() - t0:.0f}s)")
    if ports:
        with open(DIRTY, "w"):
            pass
    for port in ports:
        serial = f"{PHONE}:{port}"
        out = adb("connect", serial)
        if state(serial) != "device":
            log(f"{serial}: not an adb connect port ({out})")
            adb("disconnect", serial)
            continue
        log(f"{serial}: connected, switching to tcpip 5555")
        log(adb("-s", serial, "tcpip", "5555"))
        time.sleep(4)
        adb("disconnect", serial)
        for _ in range(5):
            adb("connect", FIXED)
            if state(FIXED) == "device":
                log(f"recovered {FIXED} via wireless-debugging port {port}")
                return 0
            time.sleep(2)
        log(f"tcpip 5555 did not come up after using port {port}")
        return 1
    log("no wireless-debugging port found (is Wireless debugging on, and is the phone online?)")
    return 1


if __name__ == "__main__":
    sys.exit(main())
