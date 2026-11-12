#!/usr/bin/env python3
"""Generate original test patterns, encode real H.264, and wrap in scrcpy 5.0.1 framing."""
from pathlib import Path
import re
import struct
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
start_code = b"\x00\x00\x00\x01"


def make_stream(width, height, pts_offset=0):
    with tempfile.TemporaryDirectory(prefix="pixelmirror-fixture-") as directory:
        raw = Path(directory) / "pattern.h264"
        subprocess.run([
            "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
            f"testsrc2=size={width}x{height}:rate=30", "-frames:v", "60", "-c:v", "libx264",
            "-preset", "veryfast", "-pix_fmt", "yuv420p", "-g", "30", "-bf", "0",
            "-x264-params", "aud=1:repeat-headers=1", "-f", "h264", str(raw)
        ], check=True)
        units = [part for part in re.split(b"\x00\x00\x00?\x01", raw.read_bytes()) if part]
    access_units, current = [], []
    for unit in units:
        if (unit[0] & 31) == 9 and current:
            access_units.append(current)
            current = []
        current.append(unit)
    if current:
        access_units.append(current)
    wire = bytearray(b"h264" + struct.pack(">III", 0x80000000, width, height))
    frames = 0
    for group in access_units:
        config = b"".join(start_code + u for u in group if (u[0] & 31) in (7, 8))
        if config:
            wire += struct.pack(">QI", 1 << 62, len(config)) + config
        media = [u for u in group if (u[0] & 31) not in (7, 8)]
        if not any((u[0] & 31) in (1, 5) for u in media):
            continue
        payload = b"".join(start_code + u for u in media)
        flags = (1 << 61) if any((u[0] & 31) == 5 for u in media) else 0
        wire += struct.pack(">QI", flags | (pts_offset + frames * 1_000_000 // 30), len(payload)) + payload
        frames += 1
    assert frames == 60, frames
    return wire


portrait = make_stream(320, 640)
landscape = make_stream(640, 320, 2_000_000)
fixtures = root / "Tests/Fixtures"
(fixtures / "real_h264_v5_0_1.bin").write_bytes(portrait)
(fixtures / "real_h264_rotation_v5_0_1.bin").write_bytes(portrait + landscape[4:])
print(f"Generated portrait: 60 frames, {len(portrait)} bytes; rotation: 120 frames, {len(portrait + landscape[4:])} bytes")
