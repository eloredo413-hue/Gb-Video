#!/bin/sh
# Build a Game Boy Color video ROM.
#   ./build.sh VIDEO.mp4 [OUT.gbc] [encode.py options...]
# Needs: python3 + numpy, ffmpeg, RGBDS (rgbasm/rgblink/rgbfix) on PATH.
set -e
cd "$(dirname "$0")"
VIDEO="$1"; OUT="${2:-$(basename "${VIDEO%.*}").gbc}"
shift; [ $# -gt 0 ] && shift
B=build_color
mkdir -p "$B"
python3 tools/encode_color.py "$VIDEO" "$B" "$@"
rgbasm -I "$B/" -o "$B/main.o" src/main.asm
rgblink -n "$B/main.sym" -o "$B/code.gb" "$B/main.o"
head -c 16384 "$B/code.gb" > "$OUT"
cat "$B/data.bin" >> "$OUT"
rgbfix -v -C -p 0xFF -m MBC5 -t "GB VIDEO" "$OUT"
ls -l "$OUT"
