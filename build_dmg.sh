#!/bin/sh
# Build a video ROM for the original Game Boy (also runs on Color and Advance).
#   ./build_dmg.sh VIDEO.mp4 [OUT.gb] [encode_dmg.py options...]
set -e
cd "$(dirname "$0")"
VIDEO="$1"; OUT="${2:-$(basename "${VIDEO%.*}")_DMG.gb}"
shift; [ $# -gt 0 ] && shift
B=build_dmg
mkdir -p "$B"
python3 tools/encode_dmg.py "$VIDEO" "$B" "$@"
rgbasm -I "$B/" -o "$B/dmg.o" src/dmg.asm
rgblink -n "$B/dmg.sym" -o "$B/code.gb" "$B/dmg.o"
head -c 16384 "$B/code.gb" > "$OUT"
cat "$B/data.bin" >> "$OUT"
rgbfix -v -p 0xFF -m MBC5 -t "GB VIDEO" "$OUT"
ls -l "$OUT"
