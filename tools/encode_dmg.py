#!/usr/bin/env python3
"""Turn a video file into data for the original Game Boy player (src/dmg.asm).

usage: encode_dmg.py VIDEO BUILD_DIR [--fit F] [--period P] [--rom-mb MB] [--seconds S]

--fit letterbox (default): 160x72, top and bottom of a 16:9 video cropped.
      stretch: the whole video squeezed onto the full 160x144 screen.
      zoom: the full screen at the right proportions, sides cut off.
      stretch and zoom build the FULL player: one copy of the 360-tile
      picture, tiles change on screen as they arrive.

Writes BUILD_DIR/data.bin (ROM banks 1..), BUILD_DIR/config.inc and
BUILD_DIR/preview.mp4.

The original Game Boy has no DMA into video memory and one VRAM bank, so:
  * The picture is 160x72 (20x9 = 180 tiles), small enough that two copies
    fit in VRAM: the shown picture and the one being drawn.
  * The CPU copies 8 bytes in each HBlank: half a tile per scanline, up to
    72 tiles per screen refresh. A new picture every P refreshes.
  * Sound is one NR50 value per scanline: 154 per refresh, 9198 Hz.

Stream: one record per screen refresh, a record never crosses a ROM bank:
  flags   bit 0: show the picture that was just finished (swap buffers)
          bit 1: rest of this bank unused, continue at the next bank
          bit 2: end of the video
  K       tiles in this record (0..72)
  154     NR50 values: scanlines 144..153, then 0..143
  K x 18  VRAM address (low, high) and 16 bytes of tile data
Each picture is coded against what is in its buffer (the picture before the
previous one), except at restart points: pictures K and K+1 are sent whole
every few seconds, so the player can jump to record K*P (index.bin, $3800).
"""
import argparse
import os
import subprocess

import numpy as np

import encode as enc

W, H = 160, 72
TW, TH = W // 8, H // 8
NTILES = TW * TH                       # 180
LINES = 154
TILES_PER_REFRESH = 72                 # 144 scanlines, 8 bytes each
RATE_EXACT = LINES * enc.CPU_HZ / enc.FRAME_DOTS   # 9198.04 Hz
RATE = round(RATE_EXACT)
BUF_ADDR = (0x8C30, 0x8010)            # picture k goes to buffer k % 2: B ($9C00 map), A ($9800 map)
FULL, FIT = False, "letterbox"
TILE_VRAM = 0x8180                     # FULL: tile i at TILE_VRAM + 16 i


def set_fit(fit):
    global H, TH, NTILES, FULL, FIT
    FIT, FULL = fit, fit != "letterbox"
    H = 144 if FULL else 72
    TH, NTILES = H // 8, TW * H // 8


def read_frames(path, period, seconds):
    fps = f"{enc.CPU_HZ}/{enc.FRAME_DOTS * period}"
    from encode_color import scale_filter
    vf = f"fps={fps},{scale_filter(FIT, W, H)},setsar=1,unsharp=3:3:0.6:3:3:0"
    cmd = ["ffmpeg", "-v", "error", "-i", path] + (["-t", str(seconds)] if seconds else [])
    cmd += ["-vf", vf, "-pix_fmt", "gray", "-f", "rawvideo", "-"]
    raw = subprocess.run(cmd, check=True, stdout=subprocess.PIPE).stdout
    return np.frombuffer(raw, np.uint8).reshape(-1, H, W)


def dither(frames):
    lo, hi = np.percentile(frames[::7], [1, 99.5])
    f = np.clip((frames.astype(np.float32) - lo) / max(hi - lo, 1), 0, 1) ** 0.85
    thr = np.tile(enc.BAYER4, (H // 4, W // 4))
    v = f * 3
    base = np.floor(v)
    return np.clip(base + (v - base > thr), 0, 3).astype(np.uint8)


def tiles_of(img):
    return img.reshape(TH, 8, TW, 8).transpose(0, 2, 1, 3).reshape(NTILES, 8, 8)


def untile(t):
    return t.reshape(TH, TW, 8, 8).transpose(0, 2, 1, 3).reshape(H, W)


def encode(shades, period, budget, thr, interval):
    """Per picture: the list of (address, 16 bytes) to write, and what will be shown."""
    bufs = [np.zeros((NTILES, 8, 8), np.uint8) for _ in range(2)]   # VRAM starts black
    cap = min(NTILES, period * TILES_PER_REFRESH)
    credit, pictures, shown = 0.0, [], []
    for k, img in enumerate(shades):
        tgt, ref = tiles_of(img), bufs[k % 2]
        err = ((enc.blur(tgt) - enc.blur(ref)) ** 2).sum((1, 2)) + 0.03 * (tgt != ref).sum((1, 2))
        credit = min(credit + budget, 18 * NTILES * 2.5)
        n = int(min(cap, max(credit, 0) // 18))
        if k % interval in (0, 1):                     # restart point: whole pictures
            pick, credit = range(NTILES), max(credit, 0) + 18 * NTILES
        else:
            pick = sorted(i for i in np.argsort(-err)[:n] if err[i] > thr)
        writes = []
        for i in pick:
            ref[i] = tgt[i]
            writes.append((BUF_ADDR[k % 2] + 16 * int(i), enc.tile_bytes(tgt[i])))
        credit -= 18 * len(writes)
        pictures.append(writes)
        shown.append(ref.copy())
    return pictures, shown


def encode_full(shades, period, budget, thr, interval):
    """FULL: one copy on screen. Each picture's writes join a queue that the
    records empty at 72 tiles a refresh; a picture may only add what the
    queue can send before the next one (a restart point sends all 360 and
    spills over: the queue is empty again long before the next one)."""
    ref = np.zeros((NTILES, 8, 8), np.uint8)
    queue = 0                                      # writes still waiting at the start of a picture
    per = period * TILES_PER_REFRESH
    credit, pictures, shown = 0.0, [], []
    for k, img in enumerate(shades):
        tgt = tiles_of(img)
        err = ((enc.blur(tgt) - enc.blur(ref)) ** 2).sum((1, 2)) + 0.03 * (tgt != ref).sum((1, 2))
        credit = min(credit + budget, 18 * NTILES * 2.5)
        if k % interval == 0:
            assert queue == 0
            pick, credit = range(NTILES), max(credit, 0) + 18 * NTILES
        else:
            n = int(min(per - queue, max(credit, 0) // 18))
            pick = sorted(i for i in np.argsort(-err)[:max(n, 0)] if err[i] > thr)
        writes = []
        for i in pick:
            ref[i] = tgt[i]
            writes.append((TILE_VRAM + 16 * int(i), enc.tile_bytes(tgt[i])))
        credit -= 18 * len(writes)
        queue = max(0, queue + len(writes) - per)
        pictures.append(writes)
        shown.append(ref.copy())
    return pictures, shown


def records_full(pictures, period, nr50_bytes):
    out, queue = [], []
    for k, writes in enumerate(pictures + [[]] * 2):
        queue += writes
        for j in range(period):
            r = k * period + j
            chunk, queue = queue[:TILES_PER_REFRESH], queue[TILES_PER_REFRESH:]
            rec = bytearray([0, len(chunk)]) + nr50_bytes[r * LINES:(r + 1) * LINES]
            for addr, data in chunk:
                rec += bytes([addr & 255, addr >> 8]) + data
            if chunk:
                rec += b"\0\0"                         # the player reads a next address after each tile
            out.append(bytes(rec))
    return out


def records(pictures, period, nr50_bytes):
    """One record per screen refresh. Picture k is drawn during refreshes
    kP..kP+P-1 and shown from refresh (k+1)P."""
    out = []
    pics = pictures + [[]]                              # one more period to show the last
    for k, writes in enumerate(pics):
        for j in range(period):
            r = k * period + j
            chunk = writes[j * TILES_PER_REFRESH:(j + 1) * TILES_PER_REFRESH]
            flags = 1 if (j == 0 and k > 0) else 0
            rec = bytearray([flags, len(chunk)])
            rec += nr50_bytes[r * LINES:(r + 1) * LINES]
            for addr, data in chunk:
                rec += bytes([addr & 255, addr >> 8]) + data
            if chunk:
                rec += b"\0\0"                         # the player reads a next address after each tile
            out.append(bytes(rec))
    return out


def pack(recs, offsets):
    out = bytearray()
    for rec in recs:
        room = enc.BANK - len(out) % enc.BANK
        if len(rec) + 1 > room:
            out += b"\x02" + b"\xff" * (room - 1)
        offsets.append(len(out))
        out += rec
    out += b"\x04"
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("video")
    ap.add_argument("build")
    ap.add_argument("--fit", choices=["letterbox", "stretch", "zoom"], default="letterbox")
    ap.add_argument("--period", type=int, default=4, help="screen refreshes per picture (3 = 20 fps, 4 = 15 fps)")
    ap.add_argument("--rom-mb", type=int, default=8)
    ap.add_argument("--seconds", type=float, default=0)
    ap.add_argument("--thr", type=float, default=0.4)
    ap.add_argument("--no-preview", action="store_true")
    a = ap.parse_args()
    assert a.period >= 3, "at 72 tiles per refresh, a full picture (180 tiles) needs 3 refreshes"
    os.makedirs(a.build, exist_ok=True)
    set_fit(a.fit)

    print("reading video...")
    shades = dither(read_frames(a.video, a.period, a.seconds))
    npics = len(shades)
    nrec = (npics + (3 if FULL else 1)) * a.period
    delay = 2 if FULL else a.period       # refreshes from a picture's data to it being seen

    enc.AUDIO_RATE = RATE
    print(f"audio: {RATE_EXACT:.1f} Hz (one sample per scanline), 4-bit")
    codes = enc.to_4bit(enc.read_audio(a.video, a.seconds))
    # the picture shows one period after it was drawn: delay the sound to match
    codes = np.concatenate([np.full(delay * LINES, enc.LEVELS // 2, np.uint8), codes])
    codes = np.concatenate([codes, np.full(max(0, nrec * LINES - len(codes)), enc.LEVELS // 2, np.uint8)])
    nr50 = bytes(enc.nr50(int(c)) for c in codes)

    space = (a.rom_mb << 20) - enc.BANK - nrec * (2 + LINES)
    refresh_s = enc.FRAME_DOTS / enc.CPU_HZ
    interval = enc.key_interval(npics, a.period * refresh_s)
    nkeys = -(-npics // interval)
    budget = (space * 0.95 - nkeys * (1 if FULL else 2) * 18 * NTILES) / npics
    print(f"video: {npics} pictures at {enc.CPU_HZ / enc.FRAME_DOTS / a.period:.2f} fps, "
          f"~{budget / 18:.0f} of {NTILES} tiles each on average")
    if FULL:
        pictures, shown = encode_full(shades, a.period, budget, a.thr, interval)
        recs = records_full(pictures, a.period, nr50)
    else:
        pictures, shown = encode(shades, a.period, budget, a.thr, interval)
        recs = records(pictures, a.period, nr50)
    offsets = []
    data = pack(recs, offsets)
    entries = []
    for k in range(0, npics, interval):
        b, ad = divmod(offsets[k * a.period], enc.BANK)
        # show the buffer picture k is not drawn into (FULL: the one map)
        lcdc = 0x93 if FULL else 0x91 if k % 2 == 0 else 0x89
        entries.append([(1 + b) & 255, (1 + b) >> 8, ad & 255, 0x40 | ad >> 8, lcdc, 0, 0, 0, 0]
                       + enc.time_bytes(k * a.period * refresh_s))
    open(os.path.join(a.build, "index.bin"), "wb").write(
        enc.index_block(1, len(entries), npics * a.period * refresh_s, interval * a.period, entries))
    banks = 1 + -(-len(data) // enc.BANK)
    assert banks * enc.BANK <= a.rom_mb << 20, f"too big: {banks} banks"
    errs = [np.abs(enc.blur(tiles_of(s)) - enc.blur(t)).mean() for s, t in zip(shades, shown)]
    print(f"mean error {np.mean(errs):.3f} shade, worst 1% {np.percentile(errs, 99):.3f}; "
          f"{banks} of {(a.rom_mb << 20) // enc.BANK} banks used")
    open(os.path.join(a.build, "data.bin"), "wb").write(data)
    with open(os.path.join(a.build, "config.inc"), "w") as f:
        f.write(f"DEF NR50_CENTER EQU ${enc.nr50(enc.LEVELS // 2):02X}\n")
        if FULL:
            f.write("DEF FULL EQU 1\n")

    if not a.no_preview:
        print("writing preview...")
        lut = (enc.SHADES * 255 // 31).astype(np.uint8)
        import wave
        wav = os.path.join(a.build, "preview.wav")
        pcm = ((codes[delay * LINES:].astype(np.float32) / (enc.LEVELS - 1) * 2 - 1) * 20000).astype("<i2")
        with wave.open(wav, "wb") as w:
            w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE); w.writeframes(pcm.tobytes())
        fps = f"{enc.CPU_HZ}/{enc.FRAME_DOTS * a.period}"
        p = subprocess.Popen(["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "gray",
                              "-s", f"{W}x{H}", "-r", fps, "-i", "-", "-i", wav,
                              "-vf", f"pad=160:144:0:{0 if FULL else 36},scale=480:432:flags=neighbor",
                              "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "18",
                              "-c:a", "aac", "-shortest", os.path.join(a.build, "preview.mp4")],
                             stdin=subprocess.PIPE)
        for t in shown:
            p.stdin.write(lut[untile(t)].tobytes())
        p.stdin.close()
        p.wait()
        os.remove(wav)


if __name__ == "__main__":
    main()
