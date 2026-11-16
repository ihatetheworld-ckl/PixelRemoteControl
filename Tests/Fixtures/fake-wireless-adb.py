#!/usr/bin/env python3
"""Wireless ADB test double. All addresses/codes are synthetic; no network access."""
import json
from pathlib import Path
import sys
import time

root = Path(__file__).resolve().parent
config = json.loads((root / "config.json").read_text())
args = sys.argv[1:]
with (root / "commands.jsonl").open("a") as log:
    log.write(json.dumps(args) + "\n")
if args[0] == "pair":
    code = sys.stdin.readline()
    (root / "stdin.txt").write_text(code)
    time.sleep(config.get("delay", 0))
    if config.get("pair_failure"):
        print("authentication failed: " + code.strip())
        sys.exit(1)
    print("Successfully paired to " + args[1])
elif args[0] == "connect":
    print(("failed to connect to " if config.get("connect_failure") else "connected to ") + args[1])
elif args == ["devices", "-l"]:
    print("List of devices attached")
    if config.get("device", "endpoint") == "endpoint":
        print("192.0.2.10:37000 device product:fixture model:Fixture_Pixel device:fixture")
    elif config["device"] == "mdns":
        print("adb-fixture._adb-tls-connect._tcp device model:Fixture_Pixel")
elif args == ["mdns", "services"]:
    print("List of discovered mdns services")
    if config.get("mdns", True):
        print("adb-fixture _adb-tls-connect._tcp 192.0.2.10:37000")
elif args == ["-s", "192.0.2.10:37000", "get-state"]:
    print(config.get("state", "device"))
elif args == ["-s", "192.0.2.10:37000", "shell", "getprop", "ro.product.model"]:
    print("Fixture Pixel")
else:
    print("Unexpected fixture invocation", args, file=sys.stderr)
    sys.exit(2)
