#!/bin/sh
# Re-assemble without re-encoding the video (uses build/data.bin).
set -e
cd "$(dirname "$0")"
OUT="${1:-Goodfellas.gbc}"
rgbasm -I build/ -o build/main.o src/main.asm
rgblink -n build/main.sym -o build/code.gb build/main.o
head -c 16384 build/code.gb > "$OUT"
cat build/data.bin >> "$OUT"
rgbfix -v -C -p 0xFF -m MBC5 -t "GB VIDEO" "$OUT"
