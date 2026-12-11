#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
生成占位图标 <module>/res/icon-<module>.png（纯标准库，不依赖 Pillow）。

用法:
    python3 tools/gen_icon.py                    # 用 config.json.js 里的 module
    python3 tools/gen_icon.py mymodule 128       # 指定模块名和尺寸

换成自己的图标时，直接覆盖 res/icon-<module>.png 即可，
尺寸建议 128x128 或 256x256 的 PNG（带透明通道更好看）。
"""

import json
import os
import struct
import sys
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))


def png_bytes(width, height, pixel_fn):
    raw = bytearray()
    for y in range(height):
        raw.append(0)  # filter type 0
        for x in range(width):
            raw.extend(pixel_fn(x, y))
    compressed = zlib.compress(bytes(raw), 9)

    def chunk(tag, data):
        return (
            struct.pack(">I", len(data))
            + tag
            + data
            + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        )

    header = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)  # 8bit RGBA
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", header)
        + chunk(b"IDAT", compressed)
        + chunk(b"IEND", b"")
    )


def make_icon(size):
    """画一个圆角方块 + 中间的对勾，作为占位图标。"""
    radius = size * 0.22
    ring = max(1.0, size * 0.035)

    def inside_round_rect(x, y, inset):
        left, top = inset, inset
        right, bottom = size - inset, size - inset
        cx = min(max(x, left + radius), right - radius)
        cy = min(max(y, top + radius), bottom - radius)
        dx, dy = x - cx, y - cy
        return (dx * dx + dy * dy) <= radius * radius

    def check_alpha(x, y):
        # 对勾：两条线段 (0.28,0.52)-(0.45,0.68) 和 (0.45,0.68)-(0.74,0.34)
        pts = [
            (0.28 * size, 0.52 * size, 0.45 * size, 0.68 * size),
            (0.45 * size, 0.68 * size, 0.74 * size, 0.34 * size),
        ]
        best = 1e9
        for x1, y1, x2, y2 in pts:
            vx, vy = x2 - x1, y2 - y1
            wx, wy = x - x1, y - y1
            t = 0.0 if (vx * vx + vy * vy) == 0 else (wx * vx + wy * vy) / (vx * vx + vy * vy)
            t = min(1.0, max(0.0, t))
            px, py = x1 + t * vx, y1 + t * vy
            d = ((x - px) ** 2 + (y - py) ** 2) ** 0.5
            best = min(best, d)
        return best <= size * 0.055

    def pixel(x, y):
        cx = x + 0.5
        cy = y + 0.5
        if not inside_round_rect(cx, cy, ring):
            return (0, 0, 0, 0)
        # 底色：深青蓝
        r, g, b, a = 0x18, 0x5A, 0x73, 255
        if check_alpha(cx, cy):
            r, g, b = 0x6F, 0xE3, 0xFF
        return (r, g, b, a)

    return png_bytes(size, size, pixel)


def main():
    module = None
    size = 128
    if len(sys.argv) > 1:
        module = sys.argv[1]
    if len(sys.argv) > 2:
        size = int(sys.argv[2])
    if not module:
        conf_path = os.path.join(ROOT, "config.json.js")
        with open(conf_path, "r", encoding="utf-8") as f:
            module = json.load(f)["module"]

    out_dir = os.path.join(ROOT, module, "res")
    os.makedirs(out_dir, exist_ok=True)
    out = os.path.join(out_dir, "icon-%s.png" % module)
    with open(out, "wb") as f:
        f.write(make_icon(size))
    print("生成图标: %s (%dx%d, %d bytes)" % (out, size, size, os.path.getsize(out)))


if __name__ == "__main__":
    main()
