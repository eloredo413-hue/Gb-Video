#!/usr/bin/env python3
"""Make web/index.html (the in-browser converter) from web/template.html.

usage: build_web.py COLOR_ROM COLOR_FULL_ROM DMG_ROM DMG_FULL_ROM

Embeds bank 0 (the player code) of a built Game Boy Color ROM and of a built
original Game Boy ROM, letterboxed and full screen (--fit stretch or zoom). The page writes the restart-point index at $3800, the
ROM size and the checksums itself, so any build of each player will do.
"""
import base64
import os
import sys

here = os.path.dirname(os.path.abspath(__file__))
web = os.path.join(here, "..", "web")


def bank0(path):
    b = bytearray(open(path, "rb").read()[:0x4000])
    b[0x3800:0x4000] = bytes(0x800)            # the index belongs to the video
    return base64.b64encode(bytes(b)).decode()


page = open(os.path.join(web, "template.html")).read()
for key, path in zip(["GBC", "GBC_FULL", "DMG", "DMG_FULL"], sys.argv[1:5]):
    page = page.replace(f"@@CODE_{key}@@", bank0(path))
open(os.path.join(web, "index.html"), "w").write(page)
print("wrote web/index.html")

# docs/: the same page with its app manifest, offline cache and icons, ready for
# GitHub Pages (Settings > Pages > deploy from the branch, folder /docs), where
# Chrome and Edge offer to install it as an app
import shutil
docs = os.path.join(here, "..", "docs")
os.makedirs(os.path.join(docs, "icons"), exist_ok=True)
for f in ["index.html", "manifest.webmanifest", "sw.js"]:
    shutil.copy(os.path.join(web, f), os.path.join(docs, f))
for f in os.listdir(os.path.join(web, "icons")):
    shutil.copy(os.path.join(web, "icons", f), os.path.join(docs, "icons", f))
open(os.path.join(docs, ".nojekyll"), "w").close()
print("wrote docs/")
