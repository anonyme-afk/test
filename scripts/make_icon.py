"""Generates the 1024x1024 app icon with no image library and no font.

Design: a full-bleed near-black square (iOS applies its own corner mask, so
the artwork must be opaque edge to edge), a mint chevron pointing right, and an
underscore bar. Antialiasing is analytic: each pixel measures its distance to
the glyph and is blended over one pixel of transition, which is both correct
and fast enough to run in a second or two.

Run from the repository root: python3 -I scripts/make_icon.py
"""

from __future__ import annotations

import math
import struct
import zlib
from pathlib import Path

SIZE = 1024

BACKGROUND = (0x12, 0x15, 0x1A)
ACCENT = (0x5C, 0xCC, 0xAE)

# Glyph geometry, in icon coordinates.
CHEVRON = ((300.0, 316.0, 566.0, 512.0), (566.0, 512.0, 300.0, 708.0))
CHEVRON_WEIGHT = 58.0
BAR = (628.0, 664.0, 768.0, 702.0)


def segment_distance(px: float, py: float, ax: float, ay: float, bx: float, by: float) -> float:
    dx, dy = bx - ax, by - ay
    length_squared = dx * dx + dy * dy
    if length_squared == 0.0:
        return math.hypot(px - ax, py - ay)
    t = ((px - ax) * dx + (py - ay) * dy) / length_squared
    t = 0.0 if t < 0.0 else (1.0 if t > 1.0 else t)
    return math.hypot(px - (ax + t * dx), py - (ay + t * dy))


def box_distance(px: float, py: float, x0: float, y0: float, x1: float, y1: float) -> float:
    """Signed distance to an axis-aligned box: negative inside."""
    cx, cy = (x0 + x1) / 2.0, (y0 + y1) / 2.0
    hx, hy = (x1 - x0) / 2.0, (y1 - y0) / 2.0
    qx = abs(px - cx) - hx
    qy = abs(py - cy) - hy
    outside = math.hypot(max(qx, 0.0), max(qy, 0.0))
    inside = min(max(qx, qy), 0.0)
    return outside + inside


def glyph_distance(x: float, y: float) -> float:
    """Distance to the glyph edge, in pixels. Negative inside the glyph."""
    stroke = min(
        segment_distance(x, y, *segment) for segment in CHEVRON
    ) - CHEVRON_WEIGHT / 2.0
    bar = box_distance(x, y, BAR[0], BAR[1], BAR[2], BAR[3])
    return min(stroke, bar)


def coverage(distance: float) -> float:
    """One-pixel analytic antialiasing."""
    if distance <= -0.5:
        return 1.0
    if distance >= 0.5:
        return 0.0
    return 0.5 - distance


def render() -> bytes:
    rows = bytearray()
    for pixel_y in range(SIZE):
        rows.append(0)  # PNG filter type: none
        y = pixel_y + 0.5
        for pixel_x in range(SIZE):
            x = pixel_x + 0.5
            alpha = coverage(glyph_distance(x, y))
            if alpha <= 0.0:
                rgb = BACKGROUND
            elif alpha >= 1.0:
                rgb = ACCENT
            else:
                rgb = (
                    round(BACKGROUND[0] + (ACCENT[0] - BACKGROUND[0]) * alpha),
                    round(BACKGROUND[1] + (ACCENT[1] - BACKGROUND[1]) * alpha),
                    round(BACKGROUND[2] + (ACCENT[2] - BACKGROUND[2]) * alpha),
                )
            rows.extend((rgb[0], rgb[1], rgb[2], 255))
    return bytes(rows)


def chunk(kind: bytes, data: bytes) -> bytes:
    return (
        struct.pack(">I", len(data))
        + kind
        + data
        + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    )


def main() -> int:
    target = Path("App/Assets.xcassets/AppIcon.appiconset/icon-1024.png")
    target.parent.mkdir(parents=True, exist_ok=True)

    header = struct.pack(">IIBBBBB", SIZE, SIZE, 8, 6, 0, 0, 0)
    png = (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", header)
        + chunk(b"IDAT", zlib.compress(render(), 9))
        + chunk(b"IEND", b"")
    )
    target.write_bytes(png)
    print(f"wrote {target} ({target.stat().st_size} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
