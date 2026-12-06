#!/usr/bin/env python3
"""Turn a video file into Game Boy Color video + audio data.

usage: encode.py VIDEO BUILD_DIR [--period P] [--rom-mb MB] [--seconds S]

Writes:
  BUILD_DIR/data.bin     banks 1.. of the ROM (audio first, then video)
  BUILD_DIR/config.inc   constants for src/main.asm
  BUILD_DIR/preview.mp4  what the Game Boy will show (with the 4-bit audio)

Picture: 160x96 pixels (20x12 tiles), 4 shades, ordered dithering.
A new picture is shown every P screen refreshes (P=3: 19.9 fps).

Video stream, one record per picture, a record never crosses a ROM bank:
  $00, then for each group of 8 tiles: one byte with a bit per tile (bit 7
       first; 1 = new, 0 = unchanged) followed by 16 bytes per new tile.
  $01            the rest of this bank is unused, continue at the next bank
  $02            end of the video
The encoder has a fixed byte budget per picture (from the ROM size) and a
reservoir, so after a scene cut it can redraw the whole screen; otherwise
it sends the tiles that differ most from what is on screen.

Audio: Channel 3 outputs a constant level and a timer interrupt writes the
master volume NR50 for every sample, so the volume is the waveform. Left and
right (1..8 each) are set separately, giving 15 levels. 16384 Hz, two 4-bit
samples per byte, high nibble first.
"""
import argparse
import os
import subprocess

import numpy as np

W, H = 160, 96
TW, TH = W // 8, H // 8
NTILES = TW * TH                  # 240
BANK = 0x4000
CPU_HZ = 4194304
FRAME_DOTS = 70224                # one screen refresh
TIMER_N = 32                      # timer ticks per sample
AUDIO_RATE = 524288 // TIMER_N    # double-speed timer: 524288 Hz / 32 = 16384 Hz
LEVELS = 15
SHADES = np.array([0, 11, 21, 31])  # GBC palette (5-bit grey) for shades 0..3

BAYER4 = np.array([[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]) / 16 + 1 / 32


def ffprobe_duration(path):
    out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration",
                          "-of", "csv=p=0", path], check=True, capture_output=True, text=True)
    return float(out.stdout)


def read_frames(path, period, seconds):
    fps = f"{CPU_HZ}/{FRAME_DOTS * period}"
    vf = (f"fps={fps},scale=171:96:flags=lanczos,crop=160:96,"
          "unsharp=3:3:0.6:3:3:0")
    cmd = ["ffmpeg", "-v", "error", "-i", path]
    if seconds:
        cmd += ["-t", str(seconds)]
    cmd += ["-vf", vf, "-pix_fmt", "gray", "-f", "rawvideo", "-"]
    raw = subprocess.run(cmd, check=True, stdout=subprocess.PIPE).stdout
    return np.frombuffer(raw, np.uint8).reshape(-1, H, W)


def read_audio(path, seconds):
    cmd = ["ffmpeg", "-v", "error", "-i", path]
    if seconds:
        cmd += ["-t", str(seconds)]
    cmd += ["-ac", "1", "-af", f"highpass=f=60,lowpass=f={int(AUDIO_RATE * 0.45)}",
            "-ar", str(AUDIO_RATE), "-f", "f32le", "-"]
    raw = subprocess.run(cmd, check=True, stdout=subprocess.PIPE).stdout
    return np.frombuffer(raw, np.float32).astype(np.float64)


def compress(x, rate, thr_db=-20, ratio=3.0):
    """Turn quiet parts up (dialogue) so everything is audible at 4 bits."""
    blk = max(1, int(rate * 0.01))
    n = len(x) // blk
    rms = np.sqrt((x[:n * blk].reshape(n, blk) ** 2).mean(1) + 1e-12)
    env = np.empty(n)
    e = rms[0]
    for i, r in enumerate(rms):
        e = r if r > e else e * 0.97 + r * 0.03
        env[i] = e
    lvl = 20 * np.log10(env / np.percentile(env, 95) + 1e-9)
    gain_db = (np.where(lvl > thr_db, (thr_db - lvl) * (1 - 1 / ratio), 0)
               - thr_db * (1 - 1 / ratio))
    gain_db = np.minimum(gain_db, 18)        # don't blow up near-silence
    gain = np.interp(np.arange(len(x)), np.arange(n) * blk + blk / 2, 10 ** (gain_db / 20))
    return x * gain


def to_4bit(x):
    x = compress(x - x.mean(), AUDIO_RATE)
    peak = np.percentile(np.abs(x), 99.5) or 1.0
    x = np.tanh(1.6 * x / peak) / np.tanh(1.6)
    x = (x + 1) * (LEVELS - 1) / 2
    out = np.empty(len(x), np.uint8)
    err = 0.0
    for i, v in enumerate(x):                # noise-shaped rounding
        w = v - err * 0.9
        q = min(LEVELS - 1, max(0, int(round(w))))
        err = q - w
        out[i] = q
    return out


def nr50(code):
    s = code + 2
    left, right = (s + 1) // 2, s // 2
    return (left - 1) << 4 | (right - 1)


def dither(frames):
    """Grey 0..255 -> shades 0..3 with a 4x4 ordered dither (stable over time)."""
    lo, hi = np.percentile(frames[::7], [1, 99.5])
    f = np.clip((frames.astype(np.float32) - lo) / max(hi - lo, 1), 0, 1) ** 0.85
    thr = np.tile(BAYER4, (H // 4, W // 4))
    v = f * 3
    base = np.floor(v)
    return np.clip(base + (v - base > thr), 0, 3).astype(np.uint8)


def tiles_of(img):
    """96x160 shades -> (240, 8, 8)."""
    return img.reshape(TH, 8, TW, 8).transpose(0, 2, 1, 3).reshape(NTILES, 8, 8)


def tile_bytes(t):
    lo = np.packbits(t & 1, axis=1)[:, 0]
    hi = np.packbits(t >> 1, axis=1)[:, 0]
    return np.stack([lo, hi], 1).reshape(16).tobytes()


def blur(t):
    """Box blur inside each tile (tiles, 8, 8) so dither patterns compare by brightness."""
    p = np.pad(t.astype(np.float32), ((0, 0), (1, 1), (1, 1)), mode="edge")
    return sum(p[:, dy:dy + 8, dx:dx + 8] for dy in range(3) for dx in range(3)) / 9


def encode_video(shades, budget_per_frame, max_reservoir, thr):
    """Returns the list of records and the frames as they will be shown."""
    cur = np.zeros((NTILES, 8, 8), np.uint8)     # VRAM starts black
    records, shown = [], []
    credit = 0.0
    for img in shades:
        tgt = tiles_of(img)
        err = ((blur(tgt) - blur(cur)) ** 2).sum((1, 2)) + 0.03 * (tgt != cur).sum((1, 2))
        credit = min(credit + budget_per_frame, max_reservoir)
        can = int((credit - 31) // 16)
        order = np.argsort(-err)
        pick = [i for i in order[:max(can, 0)] if err[i] > thr]
        mask = np.zeros(NTILES, bool)
        mask[pick] = True
        rec = bytearray([0])
        bits = np.packbits(mask)
        for g in range(NTILES // 8):            # bitmap byte, then its new tiles
            rec.append(bits[g])
            for i in range(g * 8, g * 8 + 8):
                if mask[i]:
                    rec += tile_bytes(tgt[i])
                    cur[i] = tgt[i]
        credit -= len(rec)
        records.append(bytes(rec))
        shown.append(cur.copy())
    return records, shown


def pack_banks(records, offsets=None):
    """offsets, if given, gets where each record starts."""
    out = bytearray()
    for rec in records:
        room = BANK - len(out) % BANK
        if len(rec) + 1 > room:               # keep 1 byte for the $01/$02 marker
            out += b"\x01" + b"\x00" * (room - 1)
        if offsets is not None:
            offsets.append(len(out))
        out += rec
    out += b"\x02"
    return out


def untile(t):
    return t.reshape(TH, TW, 8, 8).transpose(0, 2, 1, 3).reshape(H, W)


def write_preview(path, shown, period, codes, build):
    lut = (SHADES * 255 // 31).astype(np.uint8)
    wav = os.path.join(build, "preview.wav")
    pcm = ((codes.astype(np.float32) / (LEVELS - 1) * 2 - 1) * 20000).astype("<i2")
    import wave
    with wave.open(wav, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(AUDIO_RATE)
        w.writeframes(pcm.tobytes())
    fps = f"{CPU_HZ}/{FRAME_DOTS * period}"
    p = subprocess.Popen(["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "gray",
                          "-s", f"{W}x{H}", "-r", fps, "-i", "-", "-i", wav,
                          "-vf", "pad=160:144:0:24,scale=480:432:flags=neighbor",
                          "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "18",
                          "-c:a", "aac", "-shortest", path], stdin=subprocess.PIPE)
    for t in shown:
        p.stdin.write(lut[untile(t)].tobytes())
    p.stdin.close()
    p.wait()
    os.remove(wav)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("video")
    ap.add_argument("build")
    ap.add_argument("--period", type=int, default=3, help="screen refreshes per picture (2-8)")
    ap.add_argument("--rom-mb", type=int, default=8)
    ap.add_argument("--seconds", type=float, default=0, help="only the first S seconds")
    ap.add_argument("--no-preview", action="store_true")
    ap.add_argument("--thr", type=float, default=0.4, help="smallest tile change worth sending")
    a = ap.parse_args()
    os.makedirs(a.build, exist_ok=True)

    secs = a.seconds or ffprobe_duration(a.video)
    print(f"audio: {AUDIO_RATE} Hz, 4-bit")
    codes = to_4bit(read_audio(a.video, a.seconds))
    codes = np.concatenate([codes, np.full(AUDIO_RATE * 2, LEVELS // 2, np.uint8)])  # 2 s tail
    if len(codes) % 2:
        codes = np.append(codes, LEVELS // 2)
    audio = (codes[0::2] << 4 | codes[1::2]).astype(np.uint8).tobytes()
    audio_banks = -(-len(audio) // BANK)

    print("reading video...")
    frames = read_frames(a.video, a.period, a.seconds)
    shades = dither(frames)
    nframes = len(shades)
    video_space = (a.rom_mb << 20) - BANK * (1 + audio_banks)
    budget = video_space * 0.965 / nframes          # margin for bank padding
    print(f"video: {nframes} pictures at {CPU_HZ / FRAME_DOTS / a.period:.2f} fps, "
          f"{budget:.0f} bytes each on average (~{(budget - 31) / 16:.0f} of 240 tiles)")
    records, shown = encode_video(shades, budget, 31 + 16 * NTILES * 2.5, a.thr)
    video = pack_banks(records)
    video_banks = -(-len(video) // BANK)
    total_banks = 1 + audio_banks + video_banks
    assert total_banks * BANK <= a.rom_mb << 20, f"too big: {total_banks} banks"

    # quality report: how far the shown picture is from the wanted one
    errs = [np.abs(blur(tiles_of(s)) - blur(t)).mean() for s, t in zip(shades, shown)]
    print(f"mean error {np.mean(errs):.3f} shade, worst 1% {np.percentile(errs, 99):.3f}; "
          f"{total_banks} of {(a.rom_mb << 20) // BANK} banks used")

    data = bytearray(audio) + b"\x00" * (audio_banks * BANK - len(audio)) + video
    open(os.path.join(a.build, "data.bin"), "wb").write(data)
    lut_hi = [nr50(b >> 4) for b in range(256)]
    lut_lo = [nr50(b & 15) for b in range(256)]
    with open(os.path.join(a.build, "config.inc"), "w") as f:
        f.write(f"DEF AUDIO_BANK EQU 1\n")
        f.write(f"DEF VIDEO_BANK EQU {1 + audio_banks}\n")
        f.write(f"DEF PERIOD EQU {a.period}\n")
        f.write(f"DEF TIMER_TMA EQU {256 - TIMER_N}\n")
        f.write(f"DEF NR50_CENTER EQU ${nr50(LEVELS // 2):02X}\n")
        f.write("MACRO GREY_PALETTE\n")
        for s in SHADES:
            c = int(s) | int(s) << 5 | int(s) << 10
            f.write(f"    db ${c & 255:02X}, ${c >> 8:02X}\n")
        f.write("ENDM\n")
        f.write("MACRO NR50_LUTS\n")
        for lut in (lut_hi, lut_lo):
            for i in range(0, 256, 16):
                f.write("    db " + ",".join(f"${v:02X}" for v in lut[i:i + 16]) + "\n")
        f.write("ENDM\n")
    if not a.no_preview:
        print("writing preview...")
        write_preview(os.path.join(a.build, "preview.mp4"), shown, a.period, codes, a.build)


if __name__ == "__main__":
    main()


def bcd(n):
    return (n // 10) << 4 | n % 10


def key_interval(npics, seconds_per_pic):
    """Pictures between restart points: about every 5 s, at most 127 of them."""
    return max(round(5 / seconds_per_pic), -(-npics // 127))


def index_block(video_bank, nkeys, total_s, interval, entries):
    """The table the players read at $3800 (see src/main.asm, src/dmg.asm)."""
    m, sec = divmod(int(total_s), 60)
    m = min(m, 99)
    out = bytearray([video_bank & 255, video_bank >> 8, nkeys, bcd(m), bcd(sec),
                     interval & 255, interval >> 8]).ljust(16, b"\0")
    for e in entries:
        out += bytes(e).ljust(16, b"\0")
    assert len(out) <= 0x800
    return bytes(out)


def time_bytes(t):
    """min, sec (BCD) and the fraction of a second (16 bits) of time t."""
    m, sec = divmod(int(t), 60)
    f = int((t - int(t)) * 65536)
    return [bcd(min(m, 99)), bcd(sec), f & 255, f >> 8]
