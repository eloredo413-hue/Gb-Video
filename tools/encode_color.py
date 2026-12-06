#!/usr/bin/env python3
"""Turn a video file into Game Boy Color *color* video + audio (src/main.asm).

usage: encode_color.py VIDEO BUILD_DIR [--fit F] [--period P] [--rom-mb MB] [--seconds S]

--fit letterbox (default): 160x96 between black bars, the video's sides cropped
      to 5:3. stretch: the whole video squeezed onto the full 160x144 screen.
      zoom: the full screen at the right proportions, sides cut off.
      stretch and zoom build the FULL player (360 tiles, 12 fps by default).

Picture: 160x96 (240 tiles). Every picture has 8 palettes of 4 colors
(RGB555) and each tile uses one of them (its BG map attribute). Palettes are
refined from the previous picture's, so they change smoothly and unchanged
tiles keep looking right. Palette 0 color 0 is black (the letterbox).

Video stream, one record per picture, a record never crosses a ROM bank:
  $00, 64 bytes of palettes,
       N (2 bytes), N x (map address low, high, attribute): BG map attribute changes for
          the map this picture will be shown on (at most 64 x P),
       then for each group of 8 tiles: a byte with a bit per tile (bit 7 first;
          1 = new) followed by 16 bytes per new tile.
  $01  rest of the bank unused, continue at the next bank
  $02  end of the video
Audio as in encode.py (16384 Hz, 4-bit, NR50).
"""
import argparse
import os
import subprocess

import numpy as np

import encode as enc

W, H, TW, TH, NTILES = enc.W, enc.H, enc.TW, enc.TH, enc.NTILES
NPAL = 8
TOP_ROW = 3                   # picture rows 3..14 of the BG map
ATTR_PER_VBLANK = 40
FULL = False
PAL_STEP = 3 / 31            # most a palette color moves per picture, except at a scene cut
BAYER = np.tile(enc.BAYER4, (8 // 4, 8 // 4)).reshape(1, 64)        # the same in every tile
DITHER = 0.16
rng = np.random.default_rng(1)


def set_fit(fit):
    """letterbox: 160x96 (the original player); stretch/zoom: 160x144 (FULL)."""
    global H, TH, NTILES, TOP_ROW, ATTR_PER_VBLANK, FULL, FIT, MAX_TILES, KEY_COST
    FIT = fit
    FULL = fit != "letterbox"
    H = 144 if FULL else 96
    TH, NTILES = H // 8, TW * H // 8
    TOP_ROW = 0 if FULL else 3
    ATTR_PER_VBLANK = 36 if FULL else 40            # what fits in a VBlank beside the sound interrupts
    MAX_TILES = 240                     # new tiles per picture the decoder has time for
    KEY_COST = 19 * NTILES + (3 * NTILES if FULL else 0)   # extra bytes a restart point costs


def scale_filter(fit, w, h):
    if fit == "stretch":
        return f"scale={w}:{h}:flags=lanczos"
    return f"scale={w}:{h}:flags=lanczos:force_original_aspect_ratio=increase,crop={w}:{h}"


def read_frames(path, period, seconds):
    fps = f"{enc.CPU_HZ}/{enc.FRAME_DOTS * period}"
    vf = f"fps={fps},{scale_filter(FIT, W, H)},setsar=1,unsharp=3:3:0.6:3:3:0"
    cmd = ["ffmpeg", "-v", "error", "-i", path] + (["-t", str(seconds)] if seconds else [])
    cmd += ["-vf", vf, "-pix_fmt", "rgb24", "-f", "rawvideo", "-"]
    raw = subprocess.run(cmd, check=True, stdout=subprocess.PIPE).stdout
    return np.frombuffer(raw, np.uint8).reshape(-1, H, W, 3)


def level(frames):
    """Stretch brightness like the grey version; a little extra saturation."""
    lum = frames[::7].astype(np.float32) @ [0.3, 0.59, 0.11]
    lo, hi = np.percentile(lum, [1, 99.5])
    return lo, hi


def prep(frame, lo, hi):
    f = frame.astype(np.float32)
    y = f @ np.array([0.3, 0.59, 0.11], np.float32)
    f = y[..., None] + (f - y[..., None]) * 1.25
    f = np.clip((f - lo) / max(hi - lo, 1), 0, 1) ** 0.85
    return f.reshape(TH, 8, TW, 8, 3).transpose(0, 2, 1, 3, 4).reshape(NTILES, 64, 3)


def q555(c):
    return np.round(np.clip(c, 0, 1) * 31) / 31


def fit_palettes(T, pals, cut, iters=3):
    """T: (240, 64, 3) target tiles. Refine pals (8, 4, 3) by alternating
    tile->palette assignment and per-palette k-means. Outside scene cuts the
    colors only move a little, so tiles that are not redrawn stay right."""
    old = pals.copy()
    pals = pals.copy()
    flat = T.reshape(-1, 3)
    for _ in range(iters):
        d = ((T[:, None, :, None, :] - pals[None, :, None, :, :]) ** 2).sum(-1).min(-1).sum(-1)
        assign = d.argmin(1)
        for p in range(NPAL):
            px = T[assign == p].reshape(-1, 3)
            if len(px) < 16:                          # unused: reseed from the worst-fitting tile
                worst = d.min(1).argmax()
                px = T[worst]
                assign[worst] = p
            c = pals[p].copy()
            for _ in range(3):
                a = ((px[:, None] - c[None]) ** 2).sum(-1).argmin(1)
                for j in range(4):
                    if (a == j).any():
                        c[j] = px[a == j].mean(0)
                    else:
                        c[j] = px[rng.integers(len(px))]
            pals[p] = c
        if not FULL:
            pals[0, 0] = 0                            # palette 0 colour 0: black, for the letterbox
            pals[0, 3] = 1                            # ... and colour 3 white, for the time bar
    if not cut:
        pals = old + np.clip(pals - old, -PAL_STEP, PAL_STEP)
    return q555(pals)


def dither_with(T, pal):
    """Indices (n, 64) of tiles T (n, 64, 3) in palette pal (n, 4, 3)."""
    x = T + (BAYER[:len(T), :, None] if len(T) == NTILES else 0) * DITHER
    return ((x[:, :, None, :] - pal[:, None, :, :]) ** 2).sum(-1).argmin(-1).astype(np.uint8)


def blur_rgb(t):
    """(n, 64, 3) -> blurred (n, 8, 8, 3) inside each tile."""
    t = t.reshape(-1, 8, 8, 3)
    p = np.pad(t, ((0, 0), (1, 1), (1, 1), (0, 0)), mode="edge")
    return sum(p[:, dy:dy + 8, dx:dx + 8] for dy in range(3) for dx in range(3)) / 9


def tile_bytes(idx):
    t = idx.reshape(8, 8)
    lo = np.packbits(t & 1, axis=1)[:, 0]
    hi = np.packbits(t >> 1, axis=1)[:, 0]
    return np.stack([lo, hi], 1).reshape(16).tobytes()


def pal_bytes(pals):
    out = bytearray()
    for c in (pals * 31).round().astype(int).reshape(-1, 3):
        v = c[0] | c[1] << 5 | c[2] << 10
        out += bytes([v & 255, v >> 8])
    return bytes(out)


def map_addr(side, i):
    r, c = divmod(i, TW)
    return (0x9800 if side == 0 else 0x9C00) + (TOP_ROW + r) * 32 + c


def encode(frames, lo, hi, period, budget, thr, interval):
    idx = np.zeros((NTILES, 64), np.uint8)            # WRAM tile buffer (indices)
    attr = np.zeros(NTILES, np.uint8)                 # palette per tile, latest
    map_attr = [np.zeros(NTILES, np.uint8), np.zeros(NTILES, np.uint8)]
    real_map = [m.copy() for m in map_attr]            # the maps when played without seeking
    pals = np.zeros((NPAL, 4, 3))
    for p in range(NPAL):
        pals[p] = np.linspace(0, 1, 4)[:, None]
    attr_cap = ATTR_PER_VBLANK * period - ATTR_PER_VBLANK // 3   # (the swap leaves less room in its VBlank)
    credit, records, shown = 0.0, [], []
    prev = None
    for k, frame in enumerate(frames):
        T = prep(frame, lo, hi)
        cut = prev is None or np.abs(T - prev).mean() > 0.12
        prev = T
        side = 1 - k % 2                               # VRAM bank / map: the first picture goes to bank 1
        pals = fit_palettes(T, pals, cut)
        Tb = blur_rgb(T)
        cur = blur_rgb(pals[attr[:, None], idx])       # what unchanged tiles look like now
        err_cur = ((cur - Tb) ** 2).sum((1, 2, 3))
        # best version of every tile
        allp = np.stack([dither_with(T, np.repeat(pals[p][None], NTILES, 0)) for p in range(NPAL)], 1)
        errs = np.stack([((blur_rgb(pals[p][allp[:, p]]) - Tb) ** 2).sum((1, 2, 3)) for p in range(NPAL)], 1)
        best = errs.argmin(1)
        gain = err_cur - errs[np.arange(NTILES), best]

        credit = min(credit + budget, 3 * 16 * NTILES)
        fixed = 1 + 64 + 2 + NTILES // 8
        if k % interval == 0:
            # restart point: every attribute of both maps, every tile (FULL: the
            # top half now and the rest next picture, so the decoder keeps up)
            map_attr = [np.full(NTILES, 255, np.uint8), np.full(NTILES, 255, np.uint8)]
            forced = np.arange(NTILES // 2) if FULL else np.arange(NTILES)
            gain[forced] = np.inf
            unsent = np.ones(NTILES, bool)
            credit = max(credit, 0)
        elif FULL and k % interval == 1:
            gain[unsent] = np.inf
        changed_attr = set(np.nonzero(attr != map_attr[side])[0])   # carried over from last picture
        new_attr = 0
        sent = []
        spend = fixed + 3 * len(changed_attr)
        for i in np.argsort(-gain):
            if gain[i] <= thr or len(sent) >= (NTILES // 2 if FULL and k % interval < 2 else MAX_TILES):
                break
            if gain[i] == np.inf:                            # restart point: its best palette
                attr[i] = best[i]
                idx[i] = allp[i, best[i]]
                sent.append(i)
                continue
            p = best[i]
            extra = 0
            if p != attr[i]:
                needs = p != map_attr[side][i] and i not in changed_attr
                if new_attr >= attr_cap or (needs and len(changed_attr) >= attr_cap):
                    p = attr[i]                              # keep its palette
                    if errs[i, p] >= err_cur[i]:
                        continue
                else:
                    extra = 3 if needs else 0
            if spend + 16 + extra > credit:
                break
            spend += 16 + extra
            if p != attr[i]:
                new_attr += 1
                attr[i] = p
                if p != map_attr[side][i]:
                    changed_attr.add(i)
                else:
                    changed_attr.discard(i)
            idx[i] = allp[i, p]
            sent.append(i)
        # entries: every tile whose attribute differs from this map's
        entries = [i for i in range(NTILES) if attr[i] != map_attr[side][i]]
        deferred = []
        if len(entries) > attr_cap:
            # restart points: real changes first, then the tiles sent now;
            # the others stay unknown and go with this map's next pictures
            fresh = set(sent)
            entries.sort(key=lambda i: (attr[i] == real_map[side][i], i not in fresh))
            entries, deferred = entries[:attr_cap], entries[attr_cap:]
        map_attr[side] = attr.copy()
        map_attr[side][deferred] = 255
        real_map[side][entries] = attr[entries]

        rec = bytearray([0]) + pal_bytes(pals) + bytes([len(entries) & 255, len(entries) >> 8])
        for i in entries:
            a = map_addr(side, i)
            rec += bytes([a & 255, a >> 8, int(attr[i]) | side << 3])
        mask = np.zeros(NTILES, bool)
        mask[sent] = True
        if k % interval == 0:
            unsent = ~mask
        bits = np.packbits(mask)
        for g in range(NTILES // 8):
            rec.append(bits[g])
            for i in range(g * 8, g * 8 + 8):
                if mask[i]:
                    rec += tile_bytes(idx[i])
        credit -= len(rec) - (KEY_COST if k % interval == 0 else 0)
        records.append(bytes(rec))
        shown.append(pals[attr[:, None], idx].reshape(TH, TW, 8, 8, 3).transpose(0, 2, 1, 3, 4).reshape(H, W, 3))
        if k % 500 == 0:
            print(f"  picture {k}/{len(frames)}: {len(sent)} tiles, {len(entries)} attributes, {len(rec)} bytes")
    return records, shown


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("video")
    ap.add_argument("build")
    ap.add_argument("--fit", choices=["letterbox", "stretch", "zoom"], default="letterbox")
    ap.add_argument("--period", type=int, default=0, help="screen refreshes per picture (4 = 15 fps, 5 = 12 fps; "
                    "default 4, or 5 full screen)")
    ap.add_argument("--rom-mb", type=int, default=8)
    ap.add_argument("--seconds", type=float, default=0)
    ap.add_argument("--thr", type=float, default=0.15)
    ap.add_argument("--no-preview", action="store_true")
    ap.add_argument("--budget", type=float, default=0, help="bytes per picture (default: what fits)")
    a = ap.parse_args()
    set_fit(a.fit)
    a.period = a.period or (5 if FULL else 4)
    assert not FULL or a.period >= 5, "the full screen takes 3 refreshes to copy and 2 to decode"
    os.makedirs(a.build, exist_ok=True)

    print(f"audio: {enc.AUDIO_RATE} Hz, 4-bit")
    codes = enc.to_4bit(enc.read_audio(a.video, a.seconds))
    codes = np.concatenate([codes, np.full(enc.AUDIO_RATE * 2, enc.LEVELS // 2, np.uint8)])
    if len(codes) % 2:
        codes = np.append(codes, enc.LEVELS // 2)
    audio = (codes[0::2] << 4 | codes[1::2]).astype(np.uint8).tobytes()
    audio_banks = -(-len(audio) // enc.BANK)

    print("reading video...")
    frames = read_frames(a.video, a.period, a.seconds)
    lo, hi = level(frames)
    space = (a.rom_mb << 20) - enc.BANK * (1 + audio_banks)
    pic_s = a.period * enc.FRAME_DOTS / enc.CPU_HZ
    interval = enc.key_interval(len(frames), pic_s)
    nkeys = -(-len(frames) // interval)
    budget = a.budget or (space * 0.97 - nkeys * KEY_COST) / len(frames)
    for attempt in range(4):
        print(f"video: {len(frames)} pictures at {enc.CPU_HZ / enc.FRAME_DOTS / a.period:.2f} fps, "
              f"{budget:.0f} bytes each on average")
        records, shown = encode(frames, lo, hi, a.period, budget, a.thr, interval)
        offsets = []
        video = enc.pack_banks(records, offsets)
        total = 1 + audio_banks + -(-len(video) // enc.BANK)
        room = (a.rom_mb << 20) - enc.BANK * (1 + audio_banks)
        if a.budget or (len(video) <= room and (attempt or len(video) > room * 0.96)):
            break
        # off target: scale the budget by the room left (the bank ends waste a little)
        budget *= room * 0.985 / len(video)
        print(f"  {total} banks: trying again")
    assert total * enc.BANK <= a.rom_mb << 20, f"too big: {total} banks"
    print(f"{total} of {(a.rom_mb << 20) // enc.BANK} banks used")

    data = bytearray(audio) + b"\x00" * (audio_banks * enc.BANK - len(audio)) + video
    open(os.path.join(a.build, "data.bin"), "wb").write(data)
    vbank = 1 + audio_banks
    entries = []
    for k in range(0, len(frames), interval):
        vb, va = divmod(offsets[k], enc.BANK)
        sample = int(k * pic_s * enc.AUDIO_RATE) & ~1
        ab, aa = divmod(sample // 2, enc.BANK)
        entries.append([(vbank + vb) & 255, (vbank + vb) >> 8, va & 255, 0x40 | va >> 8,
                        (1 + ab) & 255, (1 + ab) >> 8, aa & 255, 0x40 | aa >> 8, 1 - k % 2]
                       + enc.time_bytes(k * pic_s))
    open(os.path.join(a.build, "index.bin"), "wb").write(
        enc.index_block(vbank, len(entries), len(frames) * pic_s, interval, entries))
    with open(os.path.join(a.build, "config.inc"), "w") as f:
        f.write("DEF AUDIO_BANK EQU 1\n")
        f.write(f"DEF VIDEO_BANK EQU {1 + audio_banks}\n")
        f.write(f"DEF PERIOD EQU {a.period}\n")
        f.write(f"DEF TIMER_TMA EQU {256 - enc.TIMER_N}\n")
        f.write(f"DEF NR50_CENTER EQU ${enc.nr50(enc.LEVELS // 2):02X}\n")
        f.write(f"DEF ATTR_PER_VBLANK EQU {ATTR_PER_VBLANK}\n")
        if FULL:
            f.write("DEF FULL EQU 1\n")
        f.write(f"DEF PIC_FRAC EQU {round(pic_s * 65536)}\n")
        f.write("MACRO NR50_LUTS\n")
        for lut in ([enc.nr50(b >> 4) for b in range(256)], [enc.nr50(b & 15) for b in range(256)]):
            for i in range(0, 256, 16):
                f.write("    db " + ",".join(f"${v:02X}" for v in lut[i:i + 16]) + "\n")
        f.write("ENDM\n")
    if not a.no_preview:
        print("writing preview...")
        import wave
        wav = os.path.join(a.build, "preview.wav")
        pcm = ((codes.astype(np.float32) / (enc.LEVELS - 1) * 2 - 1) * 20000).astype("<i2")
        with wave.open(wav, "wb") as w:
            w.setnchannels(1); w.setsampwidth(2); w.setframerate(enc.AUDIO_RATE); w.writeframes(pcm.tobytes())
        fps = f"{enc.CPU_HZ}/{enc.FRAME_DOTS * a.period}"
        p = subprocess.Popen(["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24",
                              "-s", f"{W}x{H}", "-r", fps, "-i", "-", "-i", wav,
                              "-vf", f"pad=160:144:0:{TOP_ROW * 8},scale=480:432:flags=neighbor",
                              "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "18",
                              "-c:a", "aac", "-shortest", os.path.join(a.build, "preview.mp4")],
                             stdin=subprocess.PIPE)
        for s in shown:
            p.stdin.write((s * 255).round().astype(np.uint8).tobytes())
        p.stdin.close()
        p.wait()
        os.remove(wav)


if __name__ == "__main__":
    main()
