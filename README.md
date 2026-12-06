# Game Boy Video

Turns a video file into a Game Boy Color ROM that plays it with sound.

* Picture: 160x96 (16:9 letterboxed on the 160x144 screen) in color: every picture has 8 palettes of
  4 colors and each 8x8 tile uses one of them. Ordered dithering, 15 pictures a second.
* Sound: 16384 Hz, 15 levels.
* ROM: MBC5, up to 8 MB. The 4:09 test video fills 485 of the 512 banks.
* Needs a Game Boy Color or Game Boy Advance (or an emulator in GBC mode). It uses the Color's
  double speed mode, its second VRAM bank and HBlank DMA. On an original Game Boy it shows a message
  saying so. For the original Game Boy there is a separate ROM, see below.
* When the video ends it starts again.
* Picture shape (`--fit`, on both consoles and on the website): `letterbox` (the default, black
  bars), `stretch` (the whole video squeezed onto the whole 160x144 screen) or `zoom` (the whole
  screen at the right proportions, the sides cut off). See "Full screen" below.

## Buttons
| Button | |
|---|---|
| Start or A | pause / resume |
| B | start over |
| Left / Right | skip back / ahead about 5 s (hold to keep skipping; Left more than 2 s into a section goes to its start) |
| Up / Down | skip ahead / back 30 s |
| Select | show or hide the time bar (`▶ 01:23 / 04:09`), which also shows while paused and after a skip |

Skipping works through restart points: every ~5 s (at most 127 of them) the encoder sends a whole
picture (both pictures K and K+1 on the original Game Boy, one per VRAM buffer), and writes a table
of them at `$3800` in bank 0: video bank and address, sound position, time. Both players read only
this table and the data, so the code in bank 0 is the same for every video.

## Website
`web/index.html` converts an MP4 into either ROM in the browser, in an early-Material-Design page:
the frames are grabbed from a `<video>` element, the sound decoded and filtered with Web Audio, and
JavaScript ports of `encode_color.py` and `encode_dmg.py` run in a Web Worker. The page holds bank 0
of each player; it writes the restart-point table, ROM size and checksums itself. Rebuild it after
changing the players with

    # web/template.html -> web/index.html; any build of each player will do
    python3 tools/build_web.py Goodfellas.gbc Goodfellas_full.gbc Goodfellas_DMG.gb Goodfellas_DMG_full.gb

Downloads are a .zip with the ROM inside (the page's download allowlist has no .gb/.gbc).

`build_web.py` also writes `docs/`: the page with a web app manifest, an offline cache
(`web/sw.js`) and icons. Served by GitHub Pages (Settings > Pages > Deploy from a branch, this
branch, folder `/docs`) it can be installed as an app from Chrome or Edge, and then works offline.
A downloaded copy of `index.html` opened from disk still works, but browsers only offer to install
pages served over HTTPS.

## Building
Needs Python 3 with numpy, ffmpeg and [RGBDS](https://rgbds.gbdev.io/) (0.9+).

    ./build.sh Goodfellas.mp4                 # -> Goodfellas.gbc (8 MB)
    ./build.sh movie.mp4 movie.gbc --rom-mb 4 # smaller ROM, lower picture quality
    ./build.sh movie.mp4 movie.gbc --fit zoom # full screen (or --fit stretch)

`build/preview.mp4` shows what the Game Boy will show, with the same 4-bit sound.
`tools/encode_color.py` encodes it (`tools/encode.py` holds the shared sound and tile code).
`./rebuild.sh` re-assembles the code without encoding the video again.
`python3 tools/color_mockup.py movie.mp4 build/preview.mp4 out.png` makes still frames comparing the grey
ROM with a Game Boy Color mock-up (8 palettes of 4 colors, one per 8x8 tile).
`tools/atari_mockup.py` takes the same arguments and makes an Atari 2600 mock-up (40 playfield
blocks across, 2 colors per row).

Encoder options (`tools/encode.py`):

| Option | Default | |
|---|---|---|
| `--fit F` | letterbox | `letterbox`, `stretch` or `zoom` |
| `--period P` | 4 (5 full screen) | screen refreshes per picture: 4 = 15 fps, 5 = 12 fps (3 = 20 fps can make the decoder late) |
| `--rom-mb MB` | 8 | ROM size; the picture budget is whatever the sound leaves |
| `--thr T` | 0.15 | smallest change to a tile worth sending |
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

## Full screen
`--fit stretch` and `--fit zoom` assemble both players with `FULL` defined (the encoders write it
into `config.inc`). The picture is 160x144, 360 tiles, which uses every background tile, so:

* The top 180 tiles are read with `$8000` addressing and the bottom 180 with `$8800` addressing:
  LCDC bit 4 is switched off after line 71 and on again in VBlank.
* The time bar is drawn with 6 sprites in a 3x5 font, two characters to a sprite, white with a black
  outline (`src/osd_sprite.inc`).
* Color: 12 pictures a second. A picture is copied in 3 HBlank DMA runs (128, 128 and 104 blocks)
  in 3 refreshes, its palette attributes (at most 36 per VBlank) wait in WRAM bank 2. A restart
  point is sent over two pictures, top half then bottom half.
* Original Game Boy: VRAM holds only one copy, so new tiles appear on screen as they arrive, 72 a
  refresh, from a queue (a picture may add only what the queue can send before the next one).

On both consoles the VBlank work (attribute writes, the time bar) stops before the screen starts
drawing again: VRAM can't be written while a line is drawn.

## How it works (Color version)
* **Video data.** A full picture is 240 tiles of 16 bytes (3840 bytes), too much to store every
  picture of a 4-minute video in 8 MB. Each picture only stores the tiles that changed:
  per group of 8 tiles, one byte says which ones are new, followed by their data. The encoder has a byte
  budget per picture (what the ROM has room for) plus a reservoir, so after a scene cut it can redraw
  the whole screen at once. Otherwise it sends the tiles that differ most from what is on screen.
* **Color.** Each picture's 8 palettes are refined from the previous picture's and move only a little
  between pictures, except at scene cuts. That way tiles that aren't redrawn keep looking right.
  A record holds the palettes, the BG map attribute changes (which palette each tile uses) and the new tiles.
* **Decoding.** The main loop overwrites the changed tiles in a WRAM buffer once the last picture has been
  copied out of it. It copies the palettes and attribute changes to WRAM and keeps the sound ring topped up.
* **Getting it on screen.** The VBlank interrupt hands the finished buffer to HBlank DMA, which copies it
  into the hidden VRAM bank 16 bytes per scanline over two screen refreshes. The BG map at $9800 shows
  tiles from VRAM bank 0 and the map at $9C00 shows bank 1. Flipping LCDC bit 3 swaps the two
  pictures in an instant, so you never see a half-drawn picture. The new palettes are loaded in the
  same VBlank. The VBlank interrupt writes the attribute changes into the hidden map, up to 64 per refresh.
* **Sound.** This is the same method as the Fake-music jukebox. Channel 3 outputs a constant level. A timer
  interrupt writes the master volume NR50 for every sample, so the volume *is* the waveform. Left
  and right (1-8 each) are set separately, which gives 15 levels. The sound is compressed for loudness and noise-shaped.
  Two samples are packed per byte. The main loop keeps a 256-byte ring in WRAM topped up from the ROM, so
  no interrupt ever switches ROM banks.
* Sound and picture both run off the console's clock (16384 Hz and 59.73/4 Hz), so they stay in sync
  to the end.

The video and the built ROM are not committed, because they are copyrighted.
