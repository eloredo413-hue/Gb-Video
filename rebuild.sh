#!/bin/sh
# Re-assemble without re-encoding the video (uses build_color/data.bin).
set -e
cd "$(dirname "$0")"
OUT="${1:-Goodfellas.gbc}"
rgbasm -I build_color/ -o build_color/main.o src/main.asm
rgblink -n build_color/main.sym -o build_color/code.gb build_color/main.o
head -c 16384 build_color/code.gb > "$OUT"
cat build_color/data.bin >> "$OUT"
rgbfix -v -C -p 0xFF -m MBC5 -t "GB VIDEO" "$OUT"
