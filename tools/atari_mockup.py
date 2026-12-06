#!/usr/bin/env python3
"""Still frames: the Game Boy ROM output next to an Atari 2600 mock-up.

usage: atari_mockup.py VIDEO PREVIEW.mp4 OUT.png [SECONDS ...]

The 2600 has no frame buffer; video on it is usually drawn with the
playfield: 40 blocks across the screen (each 4 color clocks wide), with the
playfield and background colors changed on every scanline. So each row of the
mock-up is 40 blocks in just two colors picked from the NTSC palette (128
colors, approximated here). Rows are 2 scanlines tall; a 16:9 picture
letterboxed in the 192 visible lines gives 72 rows.
"""
import io
import subprocess
import sys

import numpy as np
from PIL import Image, ImageDraw

ROWS, COLS = 72, 40


def ntsc_palette():
    """Approximate 2600 NTSC palette: 16 hues x 8 lumas."""
    pal = []
    for hue in range(16):
        for lum in range(8):
            y = 0.06 + lum * 0.13
            if hue == 0:
                i = q = 0.0
            else:
                a = np.radians((hue - 1) * 25 + 180)
                s = 0.22 * (1 - abs(lum - 3.5) / 6)
                i, q = s * np.cos(a), s * np.sin(a)
            rgb = [y + 0.956 * i + 0.621 * q, y - 0.272 * i - 0.647 * q, y - 1.106 * i + 1.703 * q]
            pal.append(np.clip(rgb, 0, 1))
    return np.array(pal)


PAL = ntsc_palette()


def frame(path, t, vf=None):
    cmd = ["ffmpeg", "-v", "error", "-ss", str(t), "-i", path, "-frames:v", "1"]
    if vf:
        cmd += ["-vf", vf]
    raw = subprocess.run(cmd + ["-f", "image2pipe", "-vcodec", "png", "-"],
                         check=True, stdout=subprocess.PIPE).stdout
    return Image.open(io.BytesIO(raw)).convert("RGB")


def atari(img):
    """img: 40x72 RGB -> 40x72 RGB in two palette colors per row."""
    f = np.asarray(img, float) / 255
    lo, hi = np.percentile(f @ [0.3, 0.59, 0.11], [1, 99.5])      # same stretch as the GB encoder
    f = np.clip((f - lo) / max(hi - lo, 1e-3), 0, 1) ** 0.85
    out = np.zeros_like(f)
    for r in range(ROWS):
        row = f[r]
        lum = row @ [0.3, 0.59, 0.11]
        cut = np.median(lum)
        dark, light = row[lum <= cut].mean(0), row[lum > cut].mean(0) if (lum > cut).any() else row.mean(0)
        for _ in range(4):                      # 2-means in color
            d = ((row[:, None] - np.stack([dark, light])[None]) ** 2).sum(-1).argmin(1)
            if (d == 0).any():
                dark = row[d == 0].mean(0)
            if (d == 1).any():
                light = row[d == 1].mean(0)
        c = PAL[[((PAL - x) ** 2).sum(1).argmin() for x in (dark, light)]]
        d = ((row[:, None] - c[None]) ** 2).sum(-1).argmin(1)
        out[r] = c[d]
    return out


def tv(a):
    """40x72 blocks -> 160x192 screen (letterboxed) -> 480x360 at 4:3."""
    s = np.zeros((192, 160, 3))
    s[24:168] = np.repeat(np.repeat(a, 2, 0), 4, 1)
    return Image.fromarray((s * 255).astype(np.uint8)).resize((480, 360), Image.NEAREST)


def main():
    video, preview, out = sys.argv[1:4]
    times = [float(t) for t in sys.argv[4:]] or [12, 45, 95, 150, 205, 235]
    cols, pad, lab = 2, 16, 28
    cellw, cellh = 2 * 480 + pad, 432 + lab
    rows = -(-len(times) // cols)
    im = Image.new("RGB", (cols * (cellw + pad) + pad, rows * (cellh + pad) + pad), (24, 24, 24))
    d = ImageDraw.Draw(im)
    for n, t in enumerate(times):
        x, y = pad + (n % cols) * (cellw + pad), pad + (n // cols) * (cellh + pad)
        im.paste(frame(preview, t), (x, y + lab))
        src = frame(video, t, f"scale={COLS}:{ROWS}:flags=area")
        im.paste(tv(atari(src)), (x + 480 + pad, y + lab + 36))
        d.text((x, y + 6), f"{int(t) // 60}:{int(t) % 60:02d}  Game Boy Color ROM", fill=(220, 220, 220))
        d.text((x + 480 + pad, y + 6), "Atari 2600 mock-up (40 blocks, 2 colors per row)",
               fill=(220, 220, 220))
    im.save(out)


if __name__ == "__main__":
    main()
