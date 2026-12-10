#!/usr/bin/env bash
set -euo pipefail

# Reproduces fs_/fonts/{Georgia,ScheherazadeNew,GeorgiaScheherazade}
# and fs_/dictionaries/{EN-EN,EN-TR,TR-EN} on any macOS machine.
EMU_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="${CROSSPOINT_DIR:-$(cd "$EMU_DIR/.." && pwd)/crosspoint-reader}"
FONTS="$ROOT/fs_/fonts"
DICTS="$ROOT/fs_/dictionaries"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "==> [1/3] Installing Georgia + Scheherazade New fonts"
mkdir -p "$FONTS/Georgia" "$FONTS/ScheherazadeNew" "$FONTS/GeorgiaScheherazade"
cp "/System/Library/Fonts/Supplemental/Georgia.ttf"             "$FONTS/Georgia/Georgia-Regular.ttf"
cp "/System/Library/Fonts/Supplemental/Georgia Bold.ttf"        "$FONTS/Georgia/Georgia-Bold.ttf"
cp "/System/Library/Fonts/Supplemental/Georgia Italic.ttf"      "$FONTS/Georgia/Georgia-Italic.ttf"
cp "/System/Library/Fonts/Supplemental/Georgia Bold Italic.ttf" "$FONTS/Georgia/Georgia-BoldItalic.ttf"

curl -fsSL "https://github.com/google/fonts/raw/main/ofl/scheherazadenew/ScheherazadeNew-Regular.ttf" -o "$FONTS/ScheherazadeNew/ScheherazadeNew-Regular.ttf"
curl -fsSL "https://github.com/google/fonts/raw/main/ofl/scheherazadenew/ScheherazadeNew-Bold.ttf"    -o "$FONTS/ScheherazadeNew/ScheherazadeNew-Bold.ttf"

echo "==> [2/3] Merging Georgia (Latin/Turkish) + Scheherazade New (Arabic/Quran)"
uv run --with fonttools python - "$FONTS" "$TMP" <<'PY'
import os, sys
from fontTools.merge import Merger
from fontTools.ttLib import TTFont

fonts_dir, tmp_dir = sys.argv[1], sys.argv[2]
drop_lat = {"GSUB", "GPOS", "GDEF", "DSIG", "hdmx", "LTSH", "VDMX", "fpgm", "prep", "cvt ", "gasp", "meta"}
drop_ar  = {"DSIG", "fpgm", "prep", "cvt ", "gasp", "meta", "JSTF", "Silt", "Silf", "Feat", "Glat", "Gloc", "Sill"}

styles = [
    ("Regular",    f"{fonts_dir}/Georgia/Georgia-Regular.ttf",    f"{fonts_dir}/ScheherazadeNew/ScheherazadeNew-Regular.ttf", 400, 0x0040, 0),
    ("Bold",       f"{fonts_dir}/Georgia/Georgia-Bold.ttf",       f"{fonts_dir}/ScheherazadeNew/ScheherazadeNew-Bold.ttf",    700, 0x0020, 1),
    ("Italic",     f"{fonts_dir}/Georgia/Georgia-Italic.ttf",     f"{fonts_dir}/ScheherazadeNew/ScheherazadeNew-Regular.ttf", 400, 0x0001, 2),
    ("BoldItalic", f"{fonts_dir}/Georgia/Georgia-BoldItalic.ttf", f"{fonts_dir}/ScheherazadeNew/ScheherazadeNew-Bold.ttf",    700, 0x0021, 3),
]

for style_name, lat_path, ar_path, weight, fs_sel, mac_style in styles:
    fl, fa = TTFont(lat_path), TTFont(ar_path)
    for t in list(fl.keys()):
        if t in drop_lat: del fl[t]
    for t in list(fa.keys()):
        if t in drop_ar:  del fa[t]
    for fnt in (fl, fa):
        glyf = fnt["glyf"]
        for gname in fnt.getGlyphOrder():
            gl = glyf[gname]
            if gl.isComposite():
                if hasattr(gl, "program"): del gl.program
            elif gl.numberOfContours > 0 and hasattr(gl, "program"):
                gl.program.fromBytecode(b"")
    p1, p2 = f"{tmp_dir}/lat_{style_name}.ttf", f"{tmp_dir}/ar_{style_name}.ttf"
    fl.save(p1); fa.save(p2)
    out = Merger().merge([p1, p2])
    family = "Georgia Scheherazade"
    subfamily = {"Regular": "Regular", "Bold": "Bold", "Italic": "Italic", "BoldItalic": "Bold Italic"}[style_name]
    ps_name = f"GeorgiaScheherazade-{style_name}"
    full_name = f"{family} {subfamily}" if style_name != "Regular" else family
    nt = out["name"]
    nt.names = [r for r in nt.names if r.nameID not in (1, 2, 3, 4, 6, 16, 17)]
    for pid, eid, lid in [(3, 1, 0x409), (1, 0, 0)]:
        nt.setName(family, 1, pid, eid, lid)
        nt.setName(subfamily, 2, pid, eid, lid)
        nt.setName(ps_name, 3, pid, eid, lid)
        nt.setName(full_name, 4, pid, eid, lid)
        nt.setName(ps_name, 6, pid, eid, lid)
    out["OS/2"].usWeightClass = weight
    out["OS/2"].fsSelection = (out["OS/2"].fsSelection & ~0x0061) | fs_sel
    out["head"].macStyle = mac_style
    out["hhea"].ascent, out["hhea"].descent, out["hhea"].lineGap = 2150, -750, 0
    out["OS/2"].sTypoAscender, out["OS/2"].sTypoDescender, out["OS/2"].sTypoLineGap = 2150, -750, 0
    out["OS/2"].usWinAscent, out["OS/2"].usWinDescent = 2500, 1100
    out.save(f"{fonts_dir}/GeorgiaScheherazade/GeorgiaScheherazade-{style_name}.ttf")
    print(f"  built GeorgiaScheherazade-{style_name}.ttf")
PY

echo "==> [3/3] Downloading StarDict dictionaries (EN-EN, EN-TR, TR-EN)"
BASE_URL="https://github.com/DanielGregorini/koreader-dicts/releases/download/v1.3.0"
for pair in "en-en:EN-EN" "en-tr:EN-TR" "tr-en:TR-EN"; do
  slug="${pair%%:*}"
  dest="$DICTS/${pair##*:}"
  mkdir -p "$dest"
  curl -fsSL "$BASE_URL/$slug.zip" -o "$TMP/$slug.zip"
  unzip -oqj "$TMP/$slug.zip" -d "$dest"
  echo "  installed $dest"
done

echo "Done! Fonts and dictionaries ready in $ROOT/fs_/"
