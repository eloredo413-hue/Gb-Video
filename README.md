# Game Boy Video

Turns a video file into a Game Boy Color ROM that plays it with sound.

* Picture: 160x96 (16:9 letterboxed on the 160x144 screen) in 4 shades of grey, ordered dithering,
  about 20 pictures a second.
* Sound: 16384 Hz, 15 levels.
* ROM: MBC5, up to 8 MB. The 4:09 test video fills 485 of the 512 banks.
* Needs a Game Boy Color or Game Boy Advance (or an emulator in GBC mode). It uses the Color's
  double speed mode, its second VRAM bank and HBlank DMA. On an original Game Boy it shows a message
  saying so. For the original Game Boy there is a separate ROM, see below.
* When the video ends it starts again.

## Building
Needs Python 3 with numpy, ffmpeg and [RGBDS](https://rgbds.gbdev.io/) (0.9+).

    ./build.sh Goodfellas.mp4                 # -> Goodfellas.gbc (8 MB)
    ./build.sh movie.mp4 movie.gbc --rom-mb 4 # smaller ROM, lower picture quality

`build/preview.mp4` shows what the Game Boy will show, with the same 4-bit sound.
`./rebuild.sh` re-assembles the code without encoding the video again.
`python3 tools/color_mockup.py movie.mp4 build/preview.mp4 out.png` makes still frames comparing the grey
ROM with a Game Boy Color mock-up (8 palettes of 4 colors, one per 8x8 tile).
`tools/atari_mockup.py` takes the same arguments and makes an Atari 2600 mock-up (40 playfield
blocks across, 2 colors per row).

Encoder options (`tools/encode.py`):

| Option | Default | |
|---|---|---|
| `--period P` | 3 | screen refreshes per picture: 2 = 30 fps, 3 = 20 fps, 4 = 15 fps |
| `--rom-mb MB` | 8 | ROM size; the picture budget is whatever the sound leaves |
| `--thr T` | 0.4 | smallest change to a tile worth sending |
| `--seconds S` | all | only encode the first S seconds |

## Original Game Boy version
    ./build_dmg.sh Goodfellas.mp4             # -> Goodfellas_DMG.gb (8 MB), runs on every model

160x72 picture (a wider crop), 15 pictures a second, 9198 Hz sound. The original has no DMA into
video memory and only one VRAM bank, so `src/dmg.asm` works differently: there are no interrupts and
one loop follows the screen line by line. On every scanline it writes one sound sample to NR50. In
the HBlank of every visible line it copies 8 bytes into VRAM, which is half a tile per line and up to 72 tiles
per screen refresh. The 180-tile picture is small enough for two copies to fit in VRAM. One uses
`$8000` addressing with map `$9800` and the other `$8800` addressing with map `$9C00`. Flipping LCDC
bits 3 and 4 in VBlank swaps them. The data is one record per screen refresh, holding its 154 sound
samples and up to 72 tiles (`tools/encode_dmg.py`).

## How it works (Color version)
* **Video data.** A full picture is 240 tiles of 16 bytes (3840 bytes), too much to store every
  picture of a 4-minute video in 8 MB. Each picture only stores the tiles that changed:
  per group of 8 tiles, one byte says which ones are new, followed by their data. The encoder has a byte
  budget per picture (what the ROM has room for) plus a reservoir, so after a scene cut it can redraw
  the whole screen at once. Otherwise it sends the tiles that differ most from what is on screen.
* **Decoding.** The main loop builds the next picture in one of two WRAM buffers: each tile is
  either new data from the ROM or a copy of the same tile in the other buffer (the previous picture).
* **Getting it on screen.** The VBlank interrupt hands the finished buffer to HBlank DMA, which copies it
  into the hidden VRAM bank 16 bytes per scanline over two screen refreshes. The BG map at $9800 shows
  tiles from VRAM bank 0 and the map at $9C00 shows bank 1. Flipping LCDC bit 3 swaps the two
  pictures in an instant, so you never see a half-drawn picture.
* **Sound.** This is the same method as the Fake-music jukebox. Channel 3 outputs a constant level. A timer
  interrupt writes the master volume NR50 for every sample, so the volume *is* the waveform. Left
  and right (1-8 each) are set separately, which gives 15 levels. The sound is compressed for loudness and noise-shaped.
  Two samples are packed per byte. The VBlank interrupt keeps a 256-byte ring in WRAM topped up from the ROM, so the
  timer interrupt never has to switch ROM banks.
* Sound and picture both run off the console's clock (16384 Hz and 59.73/3 Hz), so they stay in sync
  to the end.

The video and the built ROM are not committed, because they are copyrighted.
