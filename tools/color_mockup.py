#!/usr/bin/env python3
"""Side-by-side still frames: the grey ROM output vs. a Game Boy Color mock-up.

usage: color_mockup.py VIDEO PREVIEW.mp4 OUT.png [SECONDS ...]

PREVIEW.mp4 is build/preview.mp4 from encode.py (what the ROM shows).
The color frames follow the Color's limits: 8 palettes of 4 colors (RGB555),
one palette per 8x8 tile, ordered dithering inside the tile's palette.
Palettes are found by alternating k-means: palettes from the tiles that
use them, then each tile picks the palette that fits it best.
"""
import subprocess
import sys

import numpy as np
from PIL import Image, ImageDraw

BAYER4 = (np.array([[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]) / 16 + 1 / 32) - 0.5
rng = np.random.default_rng(0)


def frame(path, t, vf=None):
    cmd = ["ffmpeg", "-v", "error", "-ss", str(t), "-i", path, "-frames:v", "1"]
    if vf:
        cmd += ["-vf", vf]
    raw = subprocess.run(cmd + ["-f", "image2pipe", "-vcodec", "png", "-"],
                         check=True, stdout=subprocess.PIPE).stdout
    import io
    return Image.open(io.BytesIO(raw)).convert("RGB")


def kmeans(x, k, it=12):
    c = x[rng.choice(len(x), k, replace=len(x) < k)].astype(float)
    for _ in range(it):
        a = ((x[:, None] - c[None]) ** 2).sum(-1).argmin(1)
        for j in range(k):
            if (a == j).any():
                c[j] = x[a == j].mean(0)
    return c, a


def color(img):
    f = np.clip(np.asarray(img, float) / 255 * 1.1, 0, 1)
    tiles = f.reshape(12, 8, 20, 8, 3).transpose(0, 2, 1, 3, 4).reshape(240, 64, 3)
    _, assign = kmeans(tiles.mean(1), 8)
    for _ in range(5):
        pals = []
        for p in range(8):
            px = tiles[assign == p].reshape(-1, 3)
            if len(px) < 4:
                px = tiles.reshape(-1, 3)[rng.choice(240 * 64, 64)]
            pals.append(np.round(np.clip(kmeans(px, 4)[0], 0, 1) * 31) / 31)   # RGB555
        pals = np.array(pals)
        err = ((tiles[:, None, :, None] - pals[None, :, None]) ** 2).sum(-1).min(-1).sum(-1)
        assign = err.argmin(1)
    thr = np.tile(BAYER4, (24, 40))[..., None] * 0.18
    out = np.zeros((96, 160, 3))
    for t in range(240):
        r, c = divmod(t, 20)
        ys, xs = slice(r * 8, r * 8 + 8), slice(c * 8, c * 8 + 8)
        pal = pals[assign[t]]
        i = (((f[ys, xs] + thr[ys, xs])[:, :, None] - pal[None, None]) ** 2).sum(-1).argmin(-1)
        out[ys, xs] = pal[i]
    return out


def screen(a):
    s = np.zeros((144, 160, 3))
    s[24:120] = a
    return Image.fromarray((s * 255).astype(np.uint8)).resize((480, 432), Image.NEAREST)


def main():
    video, preview, out = sys.argv[1:4]
    times = [float(t) for t in sys.argv[4:]] or [12, 45, 95, 150, 205, 235]
    cols, pad, lab = 3, 16, 28
    cellw, cellh = 2 * 480 + pad, 432 + lab
    rows = -(-len(times) // cols)
    im = Image.new("RGB", (cols * (cellw + pad) + pad, rows * (cellh + pad) + pad), (24, 24, 24))
    d = ImageDraw.Draw(im)
    for n, t in enumerate(times):
        x, y = pad + (n % cols) * (cellw + pad), pad + (n // cols) * (cellh + pad)
        src = frame(video, t, "scale=171:96:flags=lanczos,crop=160:96,unsharp=3:3:0.6:3:3:0")
        im.paste(frame(preview, t), (x, y + lab))
        im.paste(screen(color(src)), (x + 480 + pad, y + lab))
        d.text((x, y + 6), f"{int(t) // 60}:{int(t) % 60:02d}  current ROM (grey)", fill=(220, 220, 220))
        d.text((x + 480 + pad, y + 6), "color mock-up (still frame)", fill=(220, 220, 220))
    im.save(out)


if __name__ == "__main__":
    main()
