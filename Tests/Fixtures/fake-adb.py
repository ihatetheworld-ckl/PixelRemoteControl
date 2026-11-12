#!/usr/bin/env python3
"""Hermetic transport test double. Never invokes real adb or accesses a phone."""
import json
from pathlib import Path
import socket
import sys

root = Path(__file__).resolve().parent
config = json.loads((root / "config.json").read_text())
args = sys.argv[1:]
with (root / "commands.jsonl").open("a") as log:
    log.write(json.dumps(args) + "\n")
if args[:2] == ["-s", "fixture-pixel"]:
    args = args[2:]
if args[0] == "push":
    print("1 file pushed")
elif args[0] == "reverse":
    if "--remove" in args:
        pass
    elif config["forward"]:
        print("reverse unsupported in this fixture", file=sys.stderr)
        sys.exit(1)
    else:
        (root / "port").write_text(args[-1].split(":")[1])
elif args[0] == "forward":
    if "--remove" not in args:
        with socket.socket() as temporary:
            temporary.bind(("127.0.0.1", 0))
            port = temporary.getsockname()[1]
        (root / "port").write_text(str(port))
        print(port)
elif args[0] == "shell" and "app_process" in " ".join(args[1:]):
    port = int((root / "port").read_text())
    if config["forward"]:
        with socket.socket() as listener:
            listener.bind(("127.0.0.1", port))
            listener.listen(2)
            video, _ = listener.accept()
            video.sendall(b"\0")
            control, _ = listener.accept()
    else:
        video = socket.create_connection(("127.0.0.1", port), timeout=3)
        control = socket.create_connection(("127.0.0.1", port), timeout=3)
    video.sendall(b"Fixture Pixel".ljust(64, b"\0"))
    video.sendall(Path(config["fixture"]).read_bytes())
    control.settimeout(5)
    with (root / "control.bin").open("wb") as output:
        while True:
            data = control.recv(4096)
            if not data:
                break
            output.write(data)
            output.flush()
    video.close()
    control.close()
elif args[:3] == ["shell", "rm", "-f"]:
    pass
else:
    print("Unexpected fake adb invocation", args, file=sys.stderr)
    sys.exit(2)
