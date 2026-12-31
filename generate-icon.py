#!/usr/bin/env python3
"""Generate AURA macOS AppIcon.icns directly in pure Python (no external tools or packages)."""
import math
import struct
import sys
import zlib
from pathlib import Path


def encode_png(width: int, height: int, rgba: bytearray) -> bytes:
    def chunk(kind: bytes, data: bytes) -> bytes:
        return (
            struct.pack(">I", len(data))
            + kind
            + data
            + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
        )

    raw = bytearray()
    stride = width * 4
    for y in range(height):
        raw.append(0)
        raw.extend(rgba[y * stride : (y + 1) * stride])

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", ihdr)
        + chunk(b"IDAT", zlib.compress(bytes(raw), 6))
        + chunk(b"IEND", b"")
    )


def rounded_rect_sdf(px: float, py: float, cx: float, cy: float, hx: float, hy: float, r: float) -> float:
    dx = abs(px - cx) - (hx - r)
    dy = abs(py - cy) - (hy - r)
    out = math.hypot(max(dx, 0.0), max(dy, 0.0))
    inside = min(max(dx, dy), 0.0)
    return out + inside - r


def render_icon(size: int) -> bytearray:
    buf = bytearray(size * size * 4)
    pad = size * 0.095
    half = (size - 2 * pad) * 0.5
    radius = half * 0.44
    cx = cy = size * 0.5

    bars = [
        (0.50, 0.50, 0.042, 0.255),
        (0.34, 0.50, 0.042, 0.145),
        (0.66, 0.50, 0.042, 0.145),
        (0.19, 0.50, 0.042, 0.068),
        (0.81, 0.50, 0.042, 0.068),
    ]
    bar_specs = [
        (bx * size, by * size, bw * size, bh * size, bw * size * 0.85)
        for bx, by, bw, bh in bars
    ]

    for y in range(size):
        py = y + 0.5
        t_y = y / float(size)
        # Deep luminous obsidian-navy base with subtle top specular Liquid Glass sheen
        sheen = max(0.0, 1.0 - t_y * 2.1) ** 2.2 * 38.0
        bg_r = min(255, int(20 + (12 - 20) * t_y + sheen * 0.9))
        bg_g = min(255, int(28 + (16 - 28) * t_y + sheen * 1.0))
        bg_b = min(255, int(46 + (28 - 46) * t_y + sheen * 1.15))
        row_off = y * size * 4
        for x in range(size):
            px = x + 0.5
            d = rounded_rect_sdf(px, py, cx, cy, half, half, radius)
            if d > 1.2:
                continue
            alpha = max(0.0, min(1.0, 0.5 - d))

            # Subtle inner specular glass rim
            rim = 0.0
            if -size * 0.018 < d < 0.0:
                rim_t = 1.0 - abs(d + size * 0.006) / (size * 0.012)
                rim = max(0.0, rim_t) * (0.34 if t_y < 0.5 else 0.14)

            t_x = x / float(size)
            fg_r = int(184 + (128 - 184) * t_x)
            fg_g = int(234 + (186 - 234) * t_x)
            fg_b = int(208 + (255 - 208) * t_x)

            bar_cov = 0.0
            glow = 0.0
            for bx, by, bw, bh, br in bar_specs:
                bd = rounded_rect_sdf(px, py, bx, by, bw, bh, br)
                if bd < 1.2:
                    c = max(0.0, min(1.0, 0.5 - bd))
                    if c > bar_cov:
                        bar_cov = c
                if bd < size * 0.055:
                    g_val = max(0.0, 1.0 - max(0.0, bd) / (size * 0.055)) ** 2.5 * 0.22
                    if g_val > glow:
                        glow = g_val

            r = int(min(255, bg_r + (fg_r - bg_r) * glow + rim * 210))
            g = int(min(255, bg_g + (fg_g - bg_g) * glow + rim * 230))
            b = int(min(255, bg_b + (fg_b - bg_b) * glow + rim * 255))

            r = int(r * (1.0 - bar_cov) + fg_r * bar_cov)
            g = int(g * (1.0 - bar_cov) + fg_g * bar_cov)
            b = int(b * (1.0 - bar_cov) + fg_b * bar_cov)
            a = int(round(alpha * 255))

            idx = row_off + x * 4
            buf[idx] = r
            buf[idx + 1] = g
            buf[idx + 2] = b
            buf[idx + 3] = a
    return buf


def downsample_half(src: bytearray, size: int) -> bytearray:
    out_size = size // 2
    dst = bytearray(out_size * out_size * 4)
    stride = size * 4
    for y in range(out_size):
        sy = y * 2
        row0 = sy * stride
        row1 = (sy + 1) * stride
        drow = y * out_size * 4
        for x in range(out_size):
            sx = x * 8
            i0 = row0 + sx
            i1 = row0 + sx + 4
            i2 = row1 + sx
            i3 = row1 + sx + 4
            di = drow + x * 4
            for c in range(4):
                dst[di + c] = (src[i0 + c] + src[i1 + c] + src[i2 + c] + src[i3 + c] + 2) >> 2
    return dst


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("Usage: generate-icon.py <output.icns>")
    out_icns = Path(sys.argv[1]).resolve()
    out_icns.parent.mkdir(parents=True, exist_ok=True)

    # Render 1024px master and box-filter down to all standard macOS icon sizes.
    levels: dict[int, bytearray] = {1024: render_icon(1024)}
    for sz in (512, 256, 128, 64, 32, 16):
        levels[sz] = downsample_half(levels[sz * 2], sz * 2)

    pngs = {sz: encode_png(sz, sz, rgba) for sz, rgba in levels.items()}

    # Standard Apple ICNS PNG icon type codes
    entries = [
        (b"icp4", 16),   # 16x16
        (b"ic11", 32),   # 16x16@2x
        (b"icp5", 32),   # 32x32
        (b"ic12", 64),   # 32x32@2x
        (b"ic07", 128),  # 128x128
        (b"ic13", 256),  # 128x128@2x
        (b"ic08", 256),  # 256x256
        (b"ic14", 512),  # 256x256@2x
        (b"ic09", 512),  # 512x512
        (b"ic10", 1024), # 512x512@2x
    ]

    body = bytearray()
    for code, sz in entries:
        data = pngs[sz]
        body.extend(code)
        body.extend(struct.pack(">I", len(data) + 8))
        body.extend(data)

    icns = b"icns" + struct.pack(">I", len(body) + 8) + bytes(body)
    out_icns.write_bytes(icns)
    print(f"Generated icon: {out_icns} ({len(icns)} bytes)")


if __name__ == "__main__":
    main()
