#!/bin/sh
# Re-assemble the original Game Boy ROM without encoding the video again.
set -e
cd "$(dirname "$0")"
OUT="${1:-Goodfellas_DMG.gb}"
rgbasm -I build_dmg/ -o build_dmg/dmg.o src/dmg.asm
rgblink -n build_dmg/dmg.sym -o build_dmg/code.gb build_dmg/dmg.o
head -c 16384 build_dmg/code.gb > "$OUT"
cat build_dmg/data.bin >> "$OUT"
rgbfix -v -p 0xFF -m MBC5 -t "GB VIDEO" "$OUT"
